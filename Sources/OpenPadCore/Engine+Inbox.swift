import Foundation

// v0.3: import inbox, real loop length, library bars fix.
// Return true when the command was handled.
// Uses only stable engine API: command(loadToPad/preview), library, cfg.root, ui, viewBank, rescanLibrary().
extension Engine {
    func laneBCommand(_ cmd: String, _ m: JSON) -> Bool {
        let inbox = library.inbox, id = m["id"] as? String ?? ""
        switch cmd {
        case "inboxAdd":
            let paths = (m["paths"] as? [String]) ?? (m["path"] as? String).map { [$0] } ?? []
            let (files, skipped) = Inbox.expand(paths)
            let ids = inbox.add(files)
            let more = skipped > 0 ? " (\(skipped) more left out: \(Inbox.maxAdd) at a time)" : ""
            if (m["toast"] as? Bool) == true || skipped > 0 { laneBToast(ids.isEmpty ? "Nothing new to add\(more)" : "Added \(ids.count) to the Inbox\(more)") }
            ui?.event(["kind": "inbox", "added": ids.count, "ids": ids])
            pushLibrary(); analyseInbox()
        case "inboxRename":
            if inbox.rename(id, m["name"] as? String ?? "") { pushLibrary() }
        case "inboxSetKind":
            guard let e = inbox.entry(id) else { return true }
            let k = m["kind"] as? String ?? "sound"
            for p in [e.path] + (e.copy.map { [$0] } ?? []) {   // assigned: the pad's copy gets it too
                LoopMeta.shared.setFix(p, kind: .some(["sound", "loop", "stem"].contains(k) ? k : "sound")); reresolve(p)
            }
        case "setBars", "setBpm":
            let e = inbox.entry(id)
            guard let path = (m["path"] as? String) ?? e?.path else { return true }
            for p in [path] + (e?.copy.map { [$0] } ?? []) {   // assigned inbox row: fix the pad's copy too
                if cmd == "setBars" {
                    let b = (m["bars"] as? NSNumber)?.intValue   // null / 0 = clear the fix
                    LoopMeta.shared.setFix(p, bars: .some(b.flatMap { [1, 2, 4, 8, 16].contains($0) ? $0 : nil }))
                } else {
                    let v = (m["bpm"] as? NSNumber)?.doubleValue
                    LoopMeta.shared.setFix(p, bpm: .some(v.flatMap { (40...300).contains($0) ? $0 : nil }))
                }
                reresolve(p)
            }
        case "inboxAssign":
            guard let pad = m["pad"] as? Int, pad >= 0 else { laneBToast("Pick a pad first"); return true }
            guard let e = inbox.entry(id), let copy = importCopy(e) else { return true }   // one file: copied right here
            var load: JSON = ["cmd": "loadToPad", "bank": m["bank"] ?? viewBank, "pad": pad, "path": copy]
            if let d = m["device"] { load["device"] = d }   // loadToPad learns `device`
            command(load)
            inbox.markAssigned(id, copy: copy)
            pushLibrary(); rescanLibrary()
        case "inboxImportAll":   // copies on the library queue (can be hundreds of files), then one save + one rescan
            let todo = inbox.entries, folder = Inbox.real(laneBLibraryFolder)
            let kinds = Dictionary(uniqueKeysWithValues: todo.map { ($0.id, inbox.item($0.id)?.kind) })
            library.q.async { [weak self] in
                var done = Set<String>(), n = 0, failed: [String] = []
                for e in todo {
                    if e.status == "new" {
                        do { _ = try Engine.copyToLibrary(e, folder: folder, kind: kinds[e.id] ?? nil); n += 1 }
                        catch { failed.append((e.path as NSString).lastPathComponent); continue }
                    }
                    done.insert(e.id)
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.library.inbox.remove(ids: done)
                    var t = n == 0 ? "Inbox: nothing new to import" : "Imported \(n) into the library"
                    if !failed.isEmpty { t += " · \(failed.count) couldn't be copied (\(failed.prefix(3).joined(separator: ", ")))" }
                    self.laneBToast(t); self.pushLibrary(); self.rescanLibrary()
                }
            }
        case "inboxRemove": inbox.remove(id); pushLibrary()
        case "inboxClear": inbox.clear(); pushLibrary()
        case "inboxPreview":
            if let e = inbox.entry(id) {
                let p = FileManager.default.fileExists(atPath: e.path) ? e.path : (e.copy ?? e.path)
                command(["cmd": "preview", "path": p])
            }
        default: return false
        }
        return true
    }

    /// Library folder from config (same rule as the engine's own scan).
    var laneBLibraryFolder: String { (cfg.root["library"] as? JSON)?["folder"] as? String ?? Library.defaultFolder }

    /// Copy an inbox file into the library folder (or reuse its earlier copy / a file already inside the folder).
    /// Carries the user's fixes, the analysis and the inbox kind over to the copy. nil = failed (toast shown).
    func importCopy(_ e: Inbox.Entry) -> String? {
        do { return try Engine.copyToLibrary(e, folder: Inbox.real(laneBLibraryFolder), kind: library.inbox.item(e.id)?.kind) }
        catch { laneBToast("Couldn't copy \((e.path as NSString).lastPathComponent): \(error.localizedDescription)"); return nil }
    }

    /// Any thread. Reuses an earlier copy / a file already in the folder; else copies (no overwrite) and carries fixes + kind.
    static func copyToLibrary(_ e: Inbox.Entry, folder: String, kind: String?) throws -> String {
        let fm = FileManager.default
        if let c = e.copy, fm.fileExists(atPath: c) { return c }
        if e.path.hasPrefix(folder + "/") { return e.path }   // already in the library
        guard fm.fileExists(atPath: e.path) else { throw CocoaError(.fileNoSuchFile) }
        let copy = try Inbox.copyIn(e.path, folder: folder, name: e.name)
        LoopMeta.shared.transfer(from: e.path, to: copy)
        if let kind { LoopMeta.shared.setFix(copy, kind: .some(kind)) }   // keep the inbox's kind even if the new name says otherwise
        return copy
    }

    /// Analyse inbox files off the main thread, then push the library again.
    func analyseInbox() {
        let inbox = library.inbox, todo = inbox.needsAnalysis
        guard !todo.isEmpty else { return }
        inbox.inFlight.formUnion(todo)
        for batch in stride(from: 0, to: todo.count, by: 20).map({ Array(todo[$0..<min(todo.count, $0 + 20)]) }) {   // show progress every 20
            library.q.async { [weak self] in
                var done: [(String, Library.Item?)] = []
                for p in batch {
                    let u = URL(fileURLWithPath: p)
                    var it = Library.resolved(u, analyse: true, autoKind: true); it?.peaks = Library.peaks(u, bins: 32); done.append((p, it))
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    for (p, it) in done { inbox.inFlight.remove(p); if let it { inbox.setInfo(p, it) } else { inbox.setFailed(p) } }
                    self.pushLibrary()
                }
            }
        }
    }

    /// After a fix: update the library row and the inbox row for this path, then push.
    func reresolve(_ path: String) {
        library.refresh(path: path)
        if let e = library.inbox.entries.first(where: { $0.path == path }), let old = library.inbox.item(e.id),
           var it = Library.resolved(URL(fileURLWithPath: path), analyse: false, autoKind: true) { it.peaks = old.peaks; library.inbox.setInfo(path, it) }
        pushLibrary()
    }

    func pushLibrary() { ui?.library(libraryJSON(library.json)) }
    /// Library json + v0.7 extras (aliases, auto-tag status, saved searches).
    func libraryJSON(_ lib: JSON) -> JSON { var j = lib; libraryExtras(&j); return j }
    func laneBToast(_ s: String) { ui?.event(["kind": "toast", "text": s]); log("toast: \(s)") }
}

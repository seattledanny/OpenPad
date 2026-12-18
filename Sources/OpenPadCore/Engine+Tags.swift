import Foundation

// LEAD owns this file (v0.7): sound tags in the files, the `_tags.json` index, auto-tag wiring, saved searches, load a search onto a bank.
// Tag I/O = Tags.swift / TagIndex.swift, auto-tag = AutoTag.swift.
extension Engine {
    func tagsCommand(_ cmd: String, _ m: JSON, _ dev: String) -> Bool {
        switch cmd {
        case "tagSet":
            guard let path = m["path"] as? String, let patch = m["patch"] as? JSON else { log("tags: tagSet without path/patch"); return true }
            guard tagWritable(path) else {
                ui?.event(["kind": "tagged", "path": path, "ok": false, "error": "Only files inside the sounds folder can be tagged"]); return true
            }
            TagStore.shared.update(path, folder: libraryFolder, { $0.applyUser(patch) }) { [weak self] t, err in
                guard let self else { return }
                if let t, err == nil { self.tagsChanged(path, t) }   // a failed write never shows as saved
                var ev: JSON = ["kind": "tagged", "path": path, "ok": err == nil && t != nil]
                if let err { ev["error"] = err.localizedDescription; log("tags: write FAILED \(path): \(err.localizedDescription)") }
                else if t == nil { ev["error"] = "Couldn't read the file's tags"; log("tags: tagSet read FAILED \(path)") }
                self.ui?.event(ev)
            }
        case "tagAuto":
            guard let path = m["path"] as? String else { return true }
            guard tagWritable(path) else { toast("Only files inside the sounds folder can be tagged"); return true }
            autotagger.enqueue([path], force: true); autotagger.kick(); pushLibrarySoon()
        case "autotagNow": autotagger.kick()
        case "savedSearch":
            var l = cfg.root["library"] as? JSON ?? [:], saved = l["saved"] as? [JSON] ?? []
            let name = String((m["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !name.isEmpty else { return true }
            saved.removeAll { ($0["name"] as? String)?.lowercased() == name.lowercased() }
            if (m["op"] as? String) != "remove" {
                var s: JSON = ["name": name, "q": String((m["q"] as? String ?? "").prefix(200))]
                if let c = m["chip"] as? String, !c.isEmpty { s["chip"] = String(c.prefix(40)) }
                saved.append(s); if saved.count > 24 { saved.removeFirst(saved.count - 24) }
            }
            l["saved"] = saved; cfg.set("library", l); pushLibrary()
        case "loadBank":
            let paths = (m["paths"] as? [String] ?? []).prefix(cfg.profile(dev)?.slots ?? 16)
            let b = m["bank"] as? Int ?? viewBank(dev)
            guard !paths.isEmpty, b >= 1, b <= cfg.banks(dev).count else { return true }
            let ok = paths.enumerated().filter { library.item(path: $0.element) != nil }
            guard !ok.isEmpty else { toast("None of those sounds could be read"); return true }
            // Undo = only the slots this load touches (later edits on other pads stay).
            bankSnapshot = (dev, b, ok.map { ($0.offset, cfg.pad(b, $0.offset, device: dev)) })
            for (i, p) in ok { loadToPad(b, i, p, device: dev) }
            ledSent.removeAll(); dirty()
            ui?.event(["kind": "bankLoaded", "bank": b, "count": ok.count, "device": dev])
            toast(ok.count == paths.count ? "Loaded \(ok.count) on bank \(b)" : "Loaded \(ok.count) of \(paths.count) on bank \(b)")
        case "undoLoadBank":
            guard let s = bankSnapshot else { toast("Nothing to undo"); return true }
            bankSnapshot = nil
            guard cfg.deviceIds.contains(s.device), s.bank <= cfg.banks(s.device).count else { toast("That bank isn't there any more"); return true }
            for (i, p) in s.pads {
                let key = Config.key(s.device, s.bank, i); audio.stop(key); forget(key)
                cfg.clear(s.bank, i, device: s.device)
                if let ty = p["type"] as? String, ty != "empty" { cfg.setType(s.bank, i, ty, device: s.device); cfg.setPad(s.bank, i, p, device: s.device) }
            }
            preload(); ledSent.removeAll(); dirty(); toast("Bank \(s.bank) put back")
        default: return false
        }
        return true
    }

    /// Only real files inside the library folder (never the app's built-in sounds, never the user's music elsewhere).
    func tagWritable(_ path: String) -> Bool {
        guard !library.fallback else { return false }
        let f = Inbox.real(libraryFolder), p = Inbox.real(path)
        return p.hasPrefix(f + "/") && !p.hasPrefix(Inbox.real(Paths.resources.path) + "/") && TagIO.canWrite(URL(fileURLWithPath: p))
    }

    func makeAutoTagger() -> AutoTagger {
        refreshTaggerEnv()
        let env = taggerEnv
        return AutoTagger(
            settings: { env.get().0 },     // called off main: a locked copy, refreshed on main (refreshTaggerEnv)
            folder: { env.get().1 },
            info: { [weak self] path in
                // Called off main by the tagger: read the list on main (items is main-thread state).
                var r: (kind: String, dur: Double, bpm: Double?, key: String?)?
                let get = { if let it = self?.library.items.first(where: { $0.path == path }) { r = (it.kind, it.dur, it.bpm, it.key.flatMap(Keys.name)) } }
                if Thread.isMainThread { get() } else { DispatchQueue.main.sync(execute: get) }
                return r
            },
            onTags: { [weak self] path, t in self?.tagsChanged(path, t) },
            onStatus: { [weak self] _ in self?.pushLibrarySoon() })
    }

    /// Settings + folder for the tagger, computed on MAIN (config + library are main-thread state). Call after a scan / folder change.
    func refreshTaggerEnv() {
        var st = AutoTagger.Settings()
        let a = cfg.root["autotag"] as? JSON ?? [:]
        st.enabled = (a["enabled"] as? Bool ?? false) && !library.fallback
        if let u = a["url"] as? String, !u.isEmpty { st.url = u }
        st.token = a["token"] as? String ?? ""
        taggerEnv.set(st, Inbox.real(libraryFolder))
    }

    /// A file's tags changed (editor or auto-tag): list row, index (saved within 1 s), page (within 0.3 s).
    func tagsChanged(_ raw: String, _ t: SoundTags) {
        // The tagger works on real paths (/private/var/…); the list may hold the same file by another spelling.
        let path = library.items.contains { $0.path == raw } ? raw
            : library.items.first { Inbox.real($0.path) == raw }?.path ?? raw
        library.setTags(path, t)
        library.index?.set(path, t)
        indexSaveWork?.cancel()
        let idx = library.index   // this folder's index, even if the folder changes within the second
        let w = DispatchWorkItem { idx?.save() }
        indexSaveWork = w; library.q.asyncAfter(deadline: .now() + 1, execute: w)
        pushLibrarySoon()
    }

    func pushLibrarySoon() {
        guard libPushWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.libPushWork = nil; self?.pushLibrary() }
        libPushWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    /// After a scan settles: queue every file that still needs auto-tagging.
    func afterScan() {
        refreshTaggerEnv()
        guard !library.fallback else { return }
        // The tagger itself skips anything outside the folder / not writable (no file-system calls here on main).
        let todo = library.items.filter { it in it.tags.map { $0.needsAuto } ?? true }.map(\.path)
        if !todo.isEmpty { autotagger.enqueue(todo); autotagger.kick() }
    }

    /// Extra library fields for the page (§6).
    func libraryExtras(_ j: inout JSON) {
        j["aliases"] = library.index?.aliases ?? [:]
        j["autotag"] = autotagger.status
        j["saved"] = (cfg.root["library"] as? JSON)?["saved"] as? [JSON] ?? []
    }
}

/// Locked copy of what the tagger needs from the engine (read on its queues, written on main).
final class TaggerEnv {
    private let lock = NSLock()
    private var s = AutoTagger.Settings(enabled: false), f = ""
    func set(_ st: AutoTagger.Settings, _ folder: String) { lock.lock(); s = st; f = folder; lock.unlock() }
    func get() -> (AutoTagger.Settings, String) { lock.lock(); defer { lock.unlock() }; return (s, f) }
}

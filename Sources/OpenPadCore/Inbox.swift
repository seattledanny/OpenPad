import Foundation

/// The import Inbox (v0.3 §4): files the user dropped, waiting to be sorted. Persists in Support/inbox.json.
/// Files are only read here; they are copied into the library folder on assign / import all. Never deletes anything.
public final class Inbox {
    struct Entry: Codable {
        var id: String, path: String, name: String, status: String   // "new" | "assigned"
        var copy: String?                                            // library copy once assigned
    }
    private(set) var entries: [Entry] = []
    private var info: [String: Library.Item] = [:]   // path → analysed item (main thread only)
    private var failed: Set<String> = []              // couldn't read (not audio / damaged)
    var inFlight: Set<String> = []                    // being analysed now
    private(set) var skipped = 0                      // files left out of the last add (over maxAdd)
    static let maxAdd = 500
    var url: URL { Paths.support.appendingPathComponent("inbox.json") }

    init() {
        guard let d = try? Data(contentsOf: url) else { return }
        if let e = try? JSONDecoder().decode([Entry].self, from: d) { entries = e } else { Inbox.keepBad(url) }
    }
    func save() {
        do { try JSONEncoder().encode(entries).write(to: url, options: .atomic) } catch { log("inbox.json: save FAILED \(error.localizedDescription)") }
    }
    /// A file we can't read is set aside as "<name>.bad-<time>" (never overwritten by an empty list).
    static func keepBad(_ u: URL) {
        let bad = u.deletingPathExtension().appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: u, to: bad); log("\(u.lastPathComponent): unreadable, kept as \(bad.lastPathComponent)")
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
    func item(_ id: String) -> Library.Item? { entry(id).flatMap { info[$0.path] } }
    var needsAnalysis: [String] { entries.map(\.path).filter { info[$0] == nil && !failed.contains($0) && !inFlight.contains($0) } }
    func setInfo(_ path: String, _ it: Library.Item) { info[path] = it; failed.remove(path) }
    func setFailed(_ path: String) { failed.insert(path) }

    /// Audio files from the dropped paths (folders: down to 2 levels of subfolders), skipping ones already listed.
    /// Returns (files, skipped over the limit).
    static func expand(_ paths: [String]) -> ([String], Int) {
        var out: [String] = [], seen = Set<String>(), skipped = 0
        func add(_ raw: String) {
            let p = Inbox.real(raw)   // one file = one path everywhere
            guard Library.exts.contains((p as NSString).pathExtension.lowercased()), !seen.contains(p) else { return }
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &dir), !dir.boolValue else { return }   // a folder named "x.wav"
            guard out.count < maxAdd else { skipped += 1; return }
            seen.insert(p); out.append(p)
        }
        for p in paths {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &dir) else { continue }
            if !dir.boolValue { add(p); continue }
            guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: p), includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var visited = 0
            for case let u as URL in en {
                visited += 1; if visited > 20_000 { break }
                if en.level > 3 { en.skipDescendants(); continue }   // level 1 = in the folder, 3 = two subfolders down
                add(u.path)
            }
        }
        return (out.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, skipped)
    }

    /// Adds new entries (status "new"); returns their ids. Paths already in the list are skipped.
    func add(_ files: [String]) -> [String] {
        let have = Set(entries.map(\.path)); var ids: [String] = []
        for p in files where !have.contains(p) {
            let id = String(UUID().uuidString.prefix(8)).lowercased()
            let base = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            let spaced = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            entries.append(Entry(id: id, path: p, name: spaced.prefix(1).uppercased() + spaced.dropFirst(), status: "new"))
            ids.append(id)
        }
        if !ids.isEmpty { save() }
        return ids
    }
    func rename(_ id: String, _ name: String) -> Bool {
        let clean = Inbox.cleanName(name); guard !clean.isEmpty, let k = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[k].name = clean; save(); return true
    }
    func remove(_ id: String) { entries.removeAll { $0.id == id }; save() }
    func remove(ids: Set<String>) { guard !ids.isEmpty else { return }; entries.removeAll { ids.contains($0.id) }; save() }
    func clear() { entries.removeAll(); save() }
    func markAssigned(_ id: String, copy: String) {
        guard let k = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[k].status = "assigned"; entries[k].copy = copy; save()
    }

    /// Real path (realpath(3): keeps /private, unlike resolvingSymlinksInPath) so one file = one path everywhere.
    static func real(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return (p as NSString).standardizingPath }
        defer { free(r) }; return String(cString: r)
    }

    /// File-name safe: no slashes / colons / control chars, trimmed, no leading dot.
    static func cleanName(_ s: String) -> String {
        var t = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
        for c in ["/", ":", "\\"] { t = t.replacingOccurrences(of: c, with: "-") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix(".") { t.removeFirst() }
        return String(t.prefix(120))
    }

    /// Copy `src` into `folder` as "<name>.<ext>"; never overwrites ("<name> 2.<ext>", " 3", …). Returns the new path.
    static func copyIn(_ src: String, folder: String, name: String) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let ext = (src as NSString).pathExtension, base = cleanName(name).isEmpty ? ((src as NSString).lastPathComponent as NSString).deletingPathExtension : cleanName(name)
        func path(_ n: Int) -> String { (folder as NSString).appendingPathComponent((n == 1 ? base : "\(base) \(n)") + (ext.isEmpty ? "" : ".\(ext)")) }
        var n = 1; while fm.fileExists(atPath: path(n)) { n += 1 }
        try fm.copyItem(atPath: src, toPath: path(n))
        return path(n)
    }

    func json(_ lib: Library) -> [JSON] {
        entries.map { e in
            var j: JSON = ["id": e.id, "path": e.path, "name": e.name, "status": e.status, "missing": !FileManager.default.fileExists(atPath: e.path)]
            if let c = e.copy { j["copy"] = c }
            if let it = info[e.path] {
                let ij = it.json
                for k in ["kind", "dur", "bpm", "bars", "bpmFrom", "barsFrom", "wholeBars", "conf", "peaks", "key", "keyN", "camelot", "keyFrom", "file"] { j[k] = ij[k] }
                j["analysed"] = true
            } else {
                j["kind"] = "sound"; j["analysed"] = false
                if failed.contains(e.path) { j["error"] = FileManager.default.fileExists(atPath: e.path) ? "Can't read this file" : "File not found" }
                for k in ["dur", "bpm", "bars", "bpmFrom", "barsFrom", "key", "keyN", "camelot", "keyFrom"] { j[k] = NSNull() }
                j["wholeBars"] = true; j["conf"] = 0; j["peaks"] = [Double]()
            }
            return j
        }
    }
}

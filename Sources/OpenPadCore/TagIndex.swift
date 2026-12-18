import Foundation

/// `_tags.json` in the library folder = the fast index of the tags inside the files.
/// schema 2: {schema, updated, aliases, items:[{file (relative), name, folder, type, source, publisher, said, tags, use, kind, origin,
/// auto, user, status, size, mtime, ino, v, known}]}. Reads a v1 file (keeps its aliases; its items are re-read from the files once).
/// Thread-safe: every call may come from any thread (one NSLock inside; save() snapshots under the lock and writes outside it).
public final class TagIndex {
    /// Generic words only. A user's own shortcuts (game or show names...) live in the library's `_tags.json` "aliases" and win over these.
    public static let defaultAliases: [String: String] = [
        "airhorn": "air horn", "horn": "air horn", "clap": "applause", "claps": "applause", "drum roll": "drumroll",
        "giveaway": "raffle", "record scratch": "scratch", "boo": "crowd boo",
    ]

    /// Reuse key = size + mtime (ms) + file number (inode). The inode changes on every TagIO.write (replaceItemAt), so a same-length
    /// edit with the mtime put back is never served stale.
    struct Key: Equatable { var size: Int64; var mtime: Int64; var ino: Int64 }
    struct Entry { var tags: SoundTags; var key: Key }

    public let folder: String
    let url: URL
    let lock = NSLock()
    let saveQ = DispatchQueue(label: "openpad.tagindex.save")   // saves run one at a time, in call order
    var entries: [String: Entry] = [:]       // key = path relative to the folder
    var _aliases: [String: String] = [:]

    public init(folder: String) {
        self.folder = (folder as NSString).standardizingPath
        url = URL(fileURLWithPath: self.folder).appendingPathComponent("_tags.json")
        var al = TagIndex.defaultAliases
        if let d = try? Data(contentsOf: url), let j = try? JSONSerialization.jsonObject(with: d) as? JSON {
            if let a = j["aliases"] as? [String: Any] { for (k, v) in a { if let v = v as? String { al[k.lowercased()] = v } } }
            if (j["schema"] as? NSNumber)?.intValue == 2, let items = j["items"] as? [JSON] {
                for it in items {
                    guard let f = it["file"] as? String, let size = (it["size"] as? NSNumber)?.int64Value,
                          let mt = (it["mtime"] as? NSNumber)?.int64Value, let ino = (it["ino"] as? NSNumber)?.int64Value else { continue }
                    entries[f] = Entry(tags: TagIndex.tags(fromEntry: it), key: Key(size: size, mtime: mt, ino: ino))
                }
            }
        }
        _aliases = al
        TagIndex.sweepTemps(self.folder)
    }

    /// Hidden `.<name>.openpad-XXXXXXXX.tmp` (or the older .mf3d-) files left by a crash mid-write (TagIO.write) and older than 10 min → removed.
    static func sweepTemps(_ folder: String) {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: folder) else { return }
        let cutoff = Date().addingTimeInterval(-600)
        while let r = en.nextObject() as? String {
            let name = (r as NSString).lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".tmp"), name.range(of: #"\.(openpad|mf3d)-[0-9A-F]{8}\.tmp$"#, options: .regularExpression) != nil else { continue }
            let p = folder + "/" + r
            if let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, m < cutoff {
                do { try fm.removeItem(atPath: p); log("tags: removed stale temp \(r)") } catch { log("tags: can't remove stale temp \(r): \(error)") }
            }
        }
    }

    /// File's aliases + defaults for keys it lacks.
    public var aliases: [String: String] { lock.lock(); defer { lock.unlock() }; return _aliases }

    func rel(_ path: String) -> String? {
        let p = (path as NSString).standardizingPath
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : nil
    }
    static func stat(_ path: String) -> Key? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let s = (a[.size] as? NSNumber)?.int64Value, let m = a[.modificationDate] as? Date,
              let ino = (a[.systemFileNumber] as? NSNumber)?.int64Value else { return nil }
        return Key(size: s, mtime: Int64((m.timeIntervalSince1970 * 1000).rounded()), ino: ino)
    }

    /// Tags for each path, reusing index entries whose size+mtime match (no file read), else TagIO.read. Any thread.
    public func tags(for paths: [String]) -> [String: SoundTags] {
        var out: [String: SoundTags] = [:]
        for p in paths {
            guard let k0 = TagIndex.stat(p) else { continue }
            let r = rel(p)
            if let r {
                lock.lock(); let e = entries[r]; lock.unlock()
                if let e, e.key == k0 { out[p] = e.tags; continue }
            }
            guard let t = TagIO.read(URL(fileURLWithPath: p)) else { continue }
            out[p] = t
            // cache only if the file didn't change while we read it (else the next call reads it again)
            if let r, TagIndex.stat(p) == k0 { lock.lock(); entries[r] = Entry(tags: t, key: k0); lock.unlock() }
        }
        return out
    }

    /// After a write: remember the new tags with the file's current size + mtime.
    public func set(_ path: String, _ t: SoundTags) {
        guard let r = rel(path), let k = TagIndex.stat(path) else { return }
        lock.lock(); entries[r] = Entry(tags: t, key: k); lock.unlock()
    }

    /// Atomic write of `_tags.json` (schema 2). Entries whose file is gone are dropped. Never call for the built-in fallback folder.
    public func save() {
        saveQ.sync { saveNow() }
    }
    func saveNow() {
        if folder.contains(".app/Contents/") { log("_tags.json: not saved inside an app bundle"); return }
        lock.lock(); let snap = entries; let al = _aliases; lock.unlock()
        var items: [JSON] = []
        let fm = FileManager.default
        for (r, e) in snap.sorted(by: { $0.key < $1.key }) {
            guard fm.fileExists(atPath: folder + "/" + r) else { continue }
            items.append(TagIndex.entryJSON(r, e))
        }
        let j: JSON = ["schema": 2, "updated": SoundTags.iso.string(from: Date()), "aliases": al, "items": items]
        do {
            let d = try JSONSerialization.data(withJSONObject: j, options: [.sortedKeys, .withoutEscapingSlashes])
            try d.write(to: url, options: .atomic)
        } catch { log("_tags.json: save FAILED \(error.localizedDescription)") }
    }

    static func entryJSON(_ r: String, _ e: Entry) -> JSON {
        let t = e.tags
        func n(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }
        let dir = (r as NSString).deletingLastPathComponent
        var j: JSON = ["file": r, "name": n(t.name), "folder": dir, "type": n(t.type), "source": n(t.source), "publisher": n(t.publisher),
                       "said": n(t.said), "tags": t.tags, "use": t.use, "kind": t.extra["kind"] ?? NSNull(),
                       "origin": t.origin ?? NSNull(), "auto": t.auto.sorted(), "user": t.user.sorted(), "status": t.status,
                       "size": e.key.size, "mtime": e.key.mtime, "ino": e.key.ino, "v": t.version, "known": t.known]
        if !t.extra.isEmpty, JSONSerialization.isValidJSONObject(t.extra) { j["extra"] = t.extra }
        return j
    }
    static func tags(fromEntry j: JSON) -> SoundTags {
        var t = SoundTags()
        for k in SoundTags.strFields { if let s = j[k] as? String { t.setStr(k, s) } }
        t.tags = (j["tags"] as? [Any])?.compactMap { $0 as? String } ?? []
        t.use = (j["use"] as? [Any])?.compactMap { $0 as? String } ?? []
        if let o = j["origin"], !(o is NSNull) { t.origin = o }
        t.auto = Set((j["auto"] as? [Any])?.compactMap { $0 as? String } ?? [])
        t.user = Set((j["user"] as? [Any])?.compactMap { $0 as? String } ?? [])
        if let s = j["status"] as? [String: Any] { for (k, v) in s { if let v = v as? String { t.status[k] = v } } }
        t.version = (j["v"] as? NSNumber)?.intValue ?? 0
        if let k = j["known"] as? [String: Any] { for (a, b) in k { if let b = b as? String { t.known[a] = b } } }
        if let x = j["extra"] as? JSON { t.extra = x }
        return t
    }
}

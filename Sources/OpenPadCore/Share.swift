import Foundation

/// v0.8 sharing: one `.openpad` file = a zip (macOS `ditto`) with
///   manifest.json   {"schema":1, "format":"openpad", "kind", "name", "item": "<kind>.json", "sounds": [...], "hasSounds", "app", "created"}
///   <kind>.json     the device / mapping / layout
///   sounds/...      only when the user ticked "Include sounds" (layouts)
/// Opening checks every file stays inside a fresh temp folder (no links, no "..", size caps) before anything is read.
public enum Share {
    public enum Failure: Error, CustomStringConvertible {
        case notOpenPad(String), tooBig, unzip(String), bad([String])
        public var description: String {
            switch self {
            case .notOpenPad(let s): return "Not an OpenPad file: \(s)"
            case .tooBig: return "File is too big"
            case .unzip(let s): return "Couldn't open the file: \(s)"
            case .bad(let e): return "File has problems: " + e.prefix(3).joined(separator: "; ")
            }
        }
    }
    public static let ext = "openpad"
    static let maxZip: Int = 600_000_000, maxUnpacked: Int = 1_200_000_000, maxFiles = 600

    /// "sounds/a.wav" style path: relative, one level under `dir`, no "..", no hidden names.
    public static func safeRelative(_ p: String, under dir: String) -> Bool {
        let parts = p.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == dir, let f = parts.last, !f.isEmpty, !f.hasPrefix("."), f != "..", !p.contains("\\") else { return false }
        return true
    }

    /// Short file name safe for a zip and any disk.
    static func cleanFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        var x = String(s.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
        while x.hasPrefix(".") { x.removeFirst() }
        return String((x.isEmpty ? "sound" : x).suffix(120))
    }

    // MARK: export

    /// Write `item` as a .openpad file at `to`. Layouts: `includeSounds` copies each sound's file (from `soundPath(id)`)
    /// into sounds/ and marks it included. Returns warnings (e.g. a sound file that couldn't be found).
    @discardableResult
    public static func export(kind: String, item: JSON, includeSounds: Bool, soundPath: (String) -> String? = { _ in nil },
                              to: URL, appVersion: String = versionLabel) throws -> [String] {
        let errs = Store.validate(kind, itemForValidate(kind, item))
        guard errs.isEmpty else { throw Failure.bad(errs) }
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("openpad-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        var j = item, warn: [String] = [], files: [String] = []
        j["schema"] = Store.schema; j["kind"] = kind
        for k in ["created", "modified"] { j.removeValue(forKey: k) }
        if kind == "layout" {
            var sounds = j["sounds"] as? JSON ?? [:], used = Set<String>()
            if includeSounds { try fm.createDirectory(at: stage.appendingPathComponent("sounds"), withIntermediateDirectories: true) }
            for sid in sounds.keys.sorted() {
                guard var s = sounds[sid] as? JSON else { continue }
                s.removeValue(forKey: "path"); s["included"] = false
                for k in ["origin", "local"] { s.removeValue(forKey: k) }   // paths on this Mac never leave it
                if includeSounds, s["builtin"] == nil {
                    if let src = soundPath(sid), fm.fileExists(atPath: src) {
                        var name = cleanFileName(URL(fileURLWithPath: src).lastPathComponent), n = 2
                        let stem = (name as NSString).deletingPathExtension, e = (name as NSString).pathExtension
                        while used.contains(name.lowercased()) { name = "\(stem) \(n).\(e)"; n += 1 }
                        used.insert(name.lowercased())
                        try fm.copyItem(at: URL(fileURLWithPath: src), to: stage.appendingPathComponent("sounds/\(name)"))
                        s["included"] = true; s["path"] = "sounds/\(name)"; files.append("sounds/\(name)")
                    } else { warn.append("\(s["name"] as? String ?? sid): file not found, not included") }
                }
                sounds[sid] = s
            }
            j["sounds"] = sounds
        }
        j.removeValue(forKey: "_local")
        let itemName = "\(kind).json"
        let manifest: JSON = ["schema": 1, "format": "openpad", "kind": kind, "name": j["name"] as? String ?? "", "item": itemName,
                              "sounds": files, "hasSounds": !files.isEmpty, "app": "OpenPad \(appVersion)", "created": Store.now()]
        try write(j, stage.appendingPathComponent(itemName))
        try write(manifest, stage.appendingPathComponent("manifest.json"))
        let tmpZip = to.deletingLastPathComponent().appendingPathComponent(".\(to.lastPathComponent)-\(UUID().uuidString.prefix(8))")
        do {
            try run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", stage.path, tmpZip.path])
            let size = (try? fm.attributesOfItem(atPath: tmpZip.path)[.size] as? Int) ?? 0
            if size > maxZip { throw Failure.tooBig }   // OpenPad wouldn't open it again
            if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: tmpZip) } else { try fm.moveItem(at: tmpZip, to: to) }
        } catch { try? fm.removeItem(at: tmpZip); throw error }
        return warn
    }

    /// Devices are validated as profiles; the store's schema/kind keys don't matter there.
    static func itemForValidate(_ kind: String, _ j: JSON) -> JSON { var x = j; x["kind"] = kind; return x }

    static func write(_ j: JSON, _ u: URL) throws {
        let d = try JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: u, options: .atomic)
    }

    // MARK: open

    /// An opened .openpad file (unpacked in a temp folder). Call `close()` when done.
    public struct Package {
        public let dir: URL, manifest: JSON, kind: String, item: JSON
        public var name: String { item["name"] as? String ?? manifest["name"] as? String ?? "" }
        /// Included sound files by sound id (only ones that really exist inside the package).
        public var includedSounds: [String: URL] {
            var r: [String: URL] = [:]
            for (sid, v) in item["sounds"] as? JSON ?? [:] {
                guard let s = v as? JSON, s["included"] as? Bool == true, let p = s["path"] as? String, Share.safeRelative(p, under: "sounds") else { continue }
                let u = dir.appendingPathComponent(p)
                if FileManager.default.fileExists(atPath: u.path) { r[sid] = u }
            }
            return r
        }
        public func close() { try? FileManager.default.removeItem(at: dir) }
    }

    public static func open(_ url: URL) throws -> Package {
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size > 0 else { throw Failure.notOpenPad("empty or missing") }
        guard size <= maxZip else { throw Failure.tooBig }
        // Zip magic "PK\3\4" before handing it to ditto.
        guard let h = try? FileHandle(forReadingFrom: url) else { throw Failure.notOpenPad("can't read") }
        let magic = try? h.read(upToCount: 4); try? h.close()
        guard magic == Data([0x50, 0x4B, 0x03, 0x04]) else { throw Failure.notOpenPad("not a zip") }
        try checkEntries(url)   // names, links, sizes: before anything is unpacked
        let dir = fm.temporaryDirectory.appendingPathComponent("openpad-import-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try run("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", url.path, dir.path])
            try checkTree(dir)
            guard let mj = Store.readJSON(dir.appendingPathComponent("manifest.json")), mj["format"] as? String == "openpad" else {
                throw Failure.notOpenPad("no manifest.json") }
            let kind = mj["kind"] as? String ?? ""
            guard Store.kinds.contains(kind) else { throw Failure.notOpenPad("unknown kind \(kind)") }
            if let s = mj["schema"] as? Int, s > Store.schema { throw Failure.bad(["made by a newer OpenPad; update OpenPad"]) }
            let itemName = mj["item"] as? String ?? "\(kind).json"
            guard itemName == "\(kind).json", let item = Store.readJSON(dir.appendingPathComponent(itemName)) else { throw Failure.notOpenPad("item file missing") }
            let errs = Store.validate(kind, itemForValidate(kind, item))
            guard errs.isEmpty else { throw Failure.bad(errs) }
            return Package(dir: dir, manifest: mj, kind: kind, item: item)
        } catch {
            try? fm.removeItem(at: dir); throw error
        }
    }

    /// Read the zip's central directory (no unpacking): every name relative with no "..", no links, no zip64,
    /// at most maxFiles entries and maxUnpacked bytes in total. ditto only runs when this passes.
    static func checkEntries(_ url: URL) throws {
        guard let d = try? Data(contentsOf: url, options: .alwaysMapped), d.count >= 22 else { throw Failure.notOpenPad("too short") }
        func u16(_ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // End of central directory: last 22 bytes + up to 64 KB comment.
        var eocd = -1
        for o in stride(from: d.count - 22, through: max(0, d.count - 22 - 65_535), by: -1) where u32(o) == 0x06054b50 { eocd = o; break }
        guard eocd >= 0 else { throw Failure.notOpenPad("no zip directory") }
        let n = u16(eocd + 10), cdSize = u32(eocd + 12), cdOff = u32(eocd + 16)
        guard n <= maxFiles else { throw Failure.tooBig }
        guard n != 0xFFFF, cdOff != 0xFFFF_FFFF, cdOff + cdSize <= eocd else { throw Failure.bad(["zip64 or broken zip directory"]) }
        var o = cdOff, total = 0
        for _ in 0..<n {
            guard o + 46 <= d.count, u32(o) == 0x02014b50 else { throw Failure.bad(["broken zip directory"]) }
            let made = u16(o + 4) >> 8, size = u32(o + 24), nl = u16(o + 28), el = u16(o + 30), cl = u16(o + 32), attr = u32(o + 38)
            guard o + 46 + nl <= d.count, size != 0xFFFF_FFFF else { throw Failure.bad(["broken zip entry"]) }
            let name = String(decoding: d[(d.startIndex + o + 46)..<(d.startIndex + o + 46 + nl)], as: UTF8.self)
            let mode = attr >> 16
            if made == 3, mode & 0o170000 == 0o120000 { throw Failure.bad(["contains a link"]) }   // made on Unix + symlink
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            if name.hasPrefix("/") || name.contains("\\") || name.contains("\0") || parts.contains("..") || name.hasPrefix("~") {
                throw Failure.bad(["path outside the package"]) }
            total += size
            if total > maxUnpacked { throw Failure.tooBig }
            o += 46 + nl + el + cl
        }
    }

    /// Every entry: a plain file or folder, inside `dir`, within the caps. Links or odd entries = reject the whole file.
    static func checkTree(_ dir: URL) throws {
        let fm = FileManager.default, root = dir.resolvingSymlinksInPath().path + "/"
        var listErr = false
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey],
                                     options: [], errorHandler: { _, _ in listErr = true; return false }) else { throw Failure.unzip("can't list") }
        var total = 0, count = 0
        for case let u as URL in en {
            let v = try u.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            if v.isSymbolicLink == true { throw Failure.bad(["contains a link"]) }
            guard v.isRegularFile == true || v.isDirectory == true else { throw Failure.bad(["odd entry \(u.lastPathComponent)"]) }
            guard u.resolvingSymlinksInPath().path.hasPrefix(root) else { throw Failure.bad(["path outside the package"]) }
            count += 1; total += v.fileSize ?? 0
            if count > maxFiles || total > maxUnpacked { throw Failure.tooBig }
        }
        if listErr { throw Failure.unzip("couldn't read every file") }
    }

    static func run(_ tool: String, _ args: [String], timeout: Double = 120) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        let err = Pipe(); p.standardError = err; p.standardOutput = FileHandle.nullDevice
        var errData = Data(); let lock = NSLock()
        err.fileHandleForReading.readabilityHandler = { h in let x = h.availableData; lock.lock(); if errData.count < 8192 { errData.append(x) }; lock.unlock() }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); _ = done.wait(timeout: .now() + 2)
            err.fileHandleForReading.readabilityHandler = nil; throw Failure.unzip("took too long") }
        err.fileHandleForReading.readabilityHandler = nil
        if p.terminationStatus != 0 {
            lock.lock(); let msg = String(data: errData, encoding: .utf8) ?? ""; lock.unlock()
            throw Failure.unzip(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).description)
        }
    }

    // MARK: sound matching (layouts without sounds)

    /// A sound in the receiver's library.
    public struct Candidate {
        public let path: String, name: String, file: String, dur: Double, tags: [String], source: String?, bpm: Double?
        public init(path: String, name: String, file: String, dur: Double, tags: [String] = [], source: String? = nil, bpm: Double? = nil) {
            self.path = path; self.name = name; self.file = file; self.dur = dur; self.tags = tags; self.source = source; self.bpm = bpm
        }
    }
    public struct Match { public let sound: String, name: String; public let path: String?; public let score: Int; public let how: String }

    static func norm(_ s: String) -> String {
        let x = (s as NSString).deletingPathExtension.lowercased()
        return x.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    static func words(_ s: String) -> Set<String> {
        Set((s as NSString).deletingPathExtension.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 })
    }

    /// Best library file for each sound of a layout. Included sounds and built-ins are not matched here.
    /// Score: same file name 100 · same name 85 · shared tags/words up to 60 · length within 10% +10 · BPM equal +10. Match ≥ 50.
    public static func match(layout: JSON, in lib: [Candidate]) -> [Match] {
        var out: [Match] = []
        for (sid, v) in (layout["sounds"] as? JSON ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let s = v as? JSON, s["included"] as? Bool != true, s["builtin"] == nil else { continue }
            let name = s["name"] as? String ?? sid, file = s["file"] as? String ?? ""
            let dur = (s["dur"] as? NSNumber)?.doubleValue, bpm = (s["bpm"] as? NSNumber)?.doubleValue
            let tags = Set((s["tags"] as? [String] ?? []).map { $0.lowercased() }).union(words(name))
            var best: (Candidate, Int, String)?
            for c in lib {
                var sc = 0, how = ""
                if !file.isEmpty, c.file.lowercased() == file.lowercased() { sc = 100; how = "file name" }
                else if norm(c.name) == norm(name) || norm(c.file) == norm(name) { sc = 85; how = "name" }
                else {
                    let ct = Set(c.tags.map { $0.lowercased() }).union(words(c.name))
                    let shared = tags.intersection(ct).count, all = tags.union(ct).count
                    if shared > 0, all > 0 { sc = Int((60.0 * Double(shared) / Double(all)).rounded()) + min(15, shared * 5); how = "tags" }
                }
                guard sc > 0 else { continue }
                if let d = dur, d > 0, abs(c.dur - d) / d <= 0.1 { sc += 10 }
                if let b = bpm, let cb = c.bpm, abs(b - cb) < 0.5 { sc += 10 }
                if best == nil || sc > best!.1 { best = (c, sc, how) }
            }
            if let b = best, b.1 >= 50 { out.append(Match(sound: sid, name: name, path: b.0.path, score: b.1, how: b.2)) }
            else { out.append(Match(sound: sid, name: name, path: nil, score: best?.1 ?? 0, how: "missing")) }
        }
        return out
    }

    // MARK: import

    public struct ImportResult {
        public let kind: String, id: String, name: String
        public var warnings: [String] = []
        public var matches: [Match] = []        // layouts: matched / missing per sound
        public var copiedSounds: [String: String] = [:]   // sound id → where its included file was saved
    }

    /// Save an opened package into the store. Layout sounds: included files are copied to
    /// <soundsDir>/<layout name>/ (soundsDir = the library folder's "Imported"), the rest matched in `lib`.
    /// The saved layout keeps sound ids; `ImportResult` says which file each one uses (also stored in the layout's sounds as "local").
    public static func importPackage(_ pkg: Package, lib: [Candidate], soundsDir: URL) throws -> ImportResult {
        var item = pkg.item
        var copied: [String: String] = [:]
        var matches: [Match] = []
        let fm = FileManager.default
        var made: [URL] = []   // files this import wrote (removed again if it fails)
        if pkg.kind == "layout" {
            // A stranger's paths never point at files on this Mac.
            var sounds = item["sounds"] as? JSON ?? [:]
            for (k, v) in sounds { if var x = v as? JSON { x.removeValue(forKey: "origin"); x.removeValue(forKey: "local"); sounds[k] = x } }
            item["sounds"] = sounds
            let inc = pkg.includedSounds.filter { Library.exts.contains($0.value.pathExtension.lowercased()) }
            if !inc.isEmpty {
                let dst = soundsDir.appendingPathComponent(cleanFileName(Store.slug(pkg.name)), isDirectory: true)
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
                for (sid, src) in inc {
                    var u = dst.appendingPathComponent(src.lastPathComponent), n = 2
                    let stem = src.deletingPathExtension().lastPathComponent, e = src.pathExtension
                    // Same file already there (imported before) = reuse it; different file with that name = new name.
                    while fm.fileExists(atPath: u.path), !fm.contentsEqual(atPath: u.path, andPath: src.path) {
                        u = dst.appendingPathComponent("\(stem) \(n).\(e)"); n += 1 }
                    if !fm.fileExists(atPath: u.path) {
                        do { try fm.copyItem(at: src, to: u); made.append(u) } catch { made.forEach { try? fm.removeItem(at: $0) }; throw error } }
                    copied[sid] = u.path
                }
            }
            matches = match(layout: item, in: lib)
            sounds = item["sounds"] as? JSON ?? [:]
            for (sid, path) in copied { if var s = sounds[sid] as? JSON { s["local"] = path; sounds[sid] = s } }
            for m in matches { if var s = sounds[m.sound] as? JSON { s["local"] = m.path.map { $0 as Any } ?? NSNull(); sounds[m.sound] = s } }
            item["sounds"] = sounds
        }
        if pkg.kind == "device" {
            item["verified"] = false   // only this user's own test can confirm it on their hardware
            // Never replace a shipped or existing controller: a clashing id gets a new one.
            let taken = Set(Profiles.load().keys).union(Store.list("device").compactMap { $0["id"] as? String })
            var id = item["id"] as? String ?? Store.slug(item["name"] as? String ?? "device"), n = 2
            let stem = String(id.prefix(34))
            while taken.contains(id) { id = "\(stem)-\(n)"; n += 1 }
            item["id"] = id
        }
        let (id, errs) = Store.write(pkg.kind, item)
        guard let id else { made.forEach { try? fm.removeItem(at: $0) }; throw Failure.bad(errs) }
        var r = ImportResult(kind: pkg.kind, id: id, name: item["name"] as? String ?? id)
        r.matches = matches; r.copiedSounds = copied
        let missing = matches.filter { $0.path == nil }.count
        if missing > 0 { r.warnings.append("\(missing) sound\(missing == 1 ? "" : "s") not found in your library") }
        return r
    }

    /// For applying a stored layout: sound id → local file. Order: "local" (set at import / fixed by the user),
    /// built-in sound, then the original path when the layout was saved on this Mac ("origin").
    public static func resolver(for layout: JSON) -> (String) -> String? {
        let sounds = layout["sounds"] as? JSON ?? [:]
        return { sid in
            guard let s = sounds[sid] as? JSON else { return nil }
            if let l = s["local"] as? String, FileManager.default.fileExists(atPath: l) { return l }
            if let b = s["builtin"] as? String, Store.safeBuiltin(b) { return b }
            if let o = s["origin"] as? String, FileManager.default.fileExists(atPath: o) { return o }
            return nil
        }
    }
}

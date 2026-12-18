import Foundation

/// v0.8 saved things (PLAN-openpad-mappings-sharing):
///   device  = the hardware (a profile JSON; Profile.swift)
///   mapping = what the extra buttons and knobs do for this user (a device's `sides` + `controls`)
///   layout  = sounds on pads, colors, banks, per-pad settings (a device's `banks`)
/// Files: Support/mappings/<id>.json, Support/layouts/<id>.json, Support/devices/<id>.json (+ Learn's Support/profiles/).
/// Every file: {"schema": 1, "kind": ..., "name": ..., "created": ..., "modified": ...}. Readable JSON, sorted keys.
public enum Store {
    public static let kinds = ["device", "mapping", "layout"]
    public static let schema = 1

    public static func dir(_ kind: String) -> URL {
        let name = ["device": "devices", "mapping": "mappings", "layout": "layouts"][kind] ?? "other"
        let u = Paths.support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var trash: URL {
        let u = Paths.support.appendingPathComponent("trash", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// "My MF3D — party!" → "my-mf3d-party". Never empty, never a path.
    public static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US")).lowercased()
        var out = "", dash = false
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) && ch.isASCII { out.unicodeScalars.append(ch); dash = false }
            else if !dash && !out.isEmpty { out += "-"; dash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return String((out.isEmpty ? "untitled" : out).prefix(40))
    }
    /// Ids are file names: same rule as profile ids.
    public static func validId(_ id: String) -> Bool { id.range(of: "^[a-z0-9][a-z0-9-]{0,40}$", options: .regularExpression) != nil }

    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    // MARK: validate

    /// Errors in a saved item (empty = good). Shapes match schemas/*.schema.json.
    public static func validate(_ kind: String, _ j: JSON) -> [String] {
        var e: [String] = []
        if let s = j["schema"] as? Int, s > schema { e.append("schema \(s) is newer than this OpenPad (\(schema)); update OpenPad") }
        if let k = j["kind"] as? String, k != kind { e.append("kind: expected \(kind), got \(k)") }
        switch kind {
        case "device":
            e += Profile.validate(j)
        case "mapping":
            if (j["device"] as? String ?? "").isEmpty { e.append("mapping: device (profile id) missing") }
            if let s = j["sides"], !(s is JSON) { e.append("mapping: sides must be an object") }
            if let c = j["controls"], !(c is JSON) { e.append("mapping: controls must be an object") }
            for (k, v) in j["sides"] as? JSON ?? [:] where !k.hasPrefix("_") {
                guard let s = v as? JSON else { e.append("sides.\(k): object"); continue }
                if let job = s["job"] as? String, !sideJobs.contains(job) { e.append("sides.\(k).job: \(job) unknown") }
            }
            for (k, v) in j["controls"] as? JSON ?? [:] where !k.hasPrefix("_") {
                guard let c = v as? JSON else { e.append("controls.\(k): object"); continue }
                if let job = c["job"] as? String, !controlJobs.contains(job) { e.append("controls.\(k).job: \(job) unknown") }
            }
        case "layout":
            let g = j["grid"] as? JSON ?? [:], r = g["rows"] as? Int ?? 0, c = g["cols"] as? Int ?? 0
            if !(1...16).contains(r) || !(1...16).contains(c) || r * c > Profile.maxSlots { e.append("layout: grid rows x cols up to \(Profile.maxSlots)") }
            guard let banks = j["banks"] as? [JSON], (1...5).contains(banks.count) else { e.append("layout: 1-5 banks"); break }
            let sounds = j["sounds"] as? JSON ?? [:]
            for (bi, b) in banks.enumerated() {
                guard let pads = b["pads"] as? [JSON], pads.count == r * c else { e.append("banks[\(bi)]: need \(r * c) pads"); continue }
                for (pi, p) in pads.enumerated() {
                    if let sid = p["sound"] as? String, sounds[sid] == nil { e.append("banks[\(bi)].pads[\(pi)]: sound \(sid) not in sounds") }
                    if let f = p["file"] as? String, f.hasPrefix("/") || f.hasPrefix("~") || f.contains("..") { e.append("banks[\(bi)].pads[\(pi)]: no file paths in a layout") }
                }
            }
            for (sid, v) in sounds {
                guard let s = v as? JSON else { e.append("sounds.\(sid): object"); continue }
                if let p = s["path"] as? String, !Share.safeRelative(p, under: "sounds") { e.append("sounds.\(sid).path: must be sounds/<file>") }
                if let b = s["builtin"], !((b as? String).map(safeBuiltin) ?? false) { e.append("sounds.\(sid).builtin: must be samples/<file>") }
            }
        default: e.append("kind: device, mapping or layout")
        }
        return e
    }
    /// A built-in sound: "samples/<file>" inside the app, nothing else.
    public static func safeBuiltin(_ b: String) -> Bool { Share.safeRelative(b, under: "samples") }
    public static let sideJobs: Set<String> = ["shift", "stopAll", "tapTempo", "bankNext", "midi", "tilt", "none"]
    public static let controlJobs: Set<String> = ["masterVolume", "padVolume", "midi", "none"]   // bankVolume: later

    // MARK: files

    public static func url(_ kind: String, _ id: String) -> URL? {
        guard kinds.contains(kind), validId(id) else { return nil }
        return dir(kind).appendingPathComponent("\(id).json")
    }

    /// Saved items of a kind: [{id, name, device, created, modified, verified?}] sorted by name.
    public static func list(_ kind: String) -> [JSON] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir(kind), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { f -> JSON? in
            guard let j = readJSON(f) else { return nil }
            var r: JSON = ["id": f.deletingPathExtension().lastPathComponent, "name": j["name"] as? String ?? f.deletingPathExtension().lastPathComponent]
            for k in ["device", "created", "modified", "author", "verified"] { if let v = j[k] { r[k] = v } }
            if kind == "layout" { r["hasSounds"] = ((j["sounds"] as? JSON) ?? [:]).values.contains { ($0 as? JSON)?["included"] as? Bool == true } }
            return r
        }.sorted { ($0["name"] as? String ?? "").localizedCaseInsensitiveCompare($1["name"] as? String ?? "") == .orderedAscending }
    }

    public static func read(_ kind: String, _ id: String) -> JSON? { url(kind, id).flatMap(readJSON) }

    static func readJSON(_ u: URL) -> JSON? {
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
        guard size < 4_000_000, let d = try? Data(contentsOf: u) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? JSON
    }

    /// Write an item. id nil = from its name (a new name never overwrites: "-2", "-3"...). Returns (id, errors).
    @discardableResult
    public static func write(_ kind: String, _ item: JSON, id want: String? = nil, overwrite: Bool = false) -> (String?, [String]) {
        var j = item
        j["schema"] = schema; j["kind"] = kind
        if (j["name"] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty { j["name"] = kind == "layout" ? "Untitled layout" : "Untitled" }
        if kind == "device", j["id"] == nil { j["id"] = slug(j["name"] as? String ?? "device") }
        let errs = validate(kind, j)
        guard errs.isEmpty else { return (nil, errs) }
        var id = want ?? (kind == "device" ? (j["id"] as? String ?? "") : slug(j["name"] as? String ?? ""))
        guard validId(id), let base = url(kind, id) else { return (nil, ["id: lower-case letters, digits and - only"]) }
        var u = base
        if !overwrite {
            var n = 2; let stem = id
            while FileManager.default.fileExists(atPath: u.path) { id = "\(stem.prefix(36))-\(n)"; u = dir(kind).appendingPathComponent("\(id).json"); n += 1 }
        }
        if kind == "device" { j["id"] = id }
        let t = now()
        if overwrite, let old = readJSON(u)?["created"] { j["created"] = old }   // a re-save keeps its first date
        if j["created"] == nil { j["created"] = t }
        j["modified"] = t
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else { return (nil, ["not JSON"]) }
        do { try d.write(to: u, options: .atomic) } catch { return (nil, ["write failed: \(error.localizedDescription)"]) }
        return (id, [])
    }

    /// New display name; the file keeps its id (links to it stay good).
    public static func rename(_ kind: String, _ id: String, to name: String) -> Bool {
        guard var j = read(kind, id), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        j["name"] = name
        return write(kind, j, id: id, overwrite: true).1.isEmpty
    }

    /// Delete = move to Support/trash (the user can get it back by hand). Never a hard delete.
    public static func delete(_ kind: String, _ id: String) -> Bool {
        guard let u = url(kind, id), FileManager.default.fileExists(atPath: u.path) else { return false }
        let dst = trash.appendingPathComponent("\(kind)-\(id)-\(Int(Date().timeIntervalSince1970 * 1000)).json")
        return (try? FileManager.default.moveItem(at: u, to: dst)) != nil
    }
}

// MARK: - snapshots and apply (Config)

extension Config {
    /// The device's current mapping (extra buttons + knobs) as a mapping item.
    public func mappingSnapshot(_ d: String?, name: String) -> JSON {
        let dv = dev(d)
        return ["kind": "mapping", "name": name, "device": dv["profile"] as? String ?? "",
                "sides": dv["sides"] as? JSON ?? [:], "controls": dv["controls"] as? JSON ?? [:]]
    }

    /// Apply a mapping to a device. Only keys the device's profile has are used. Returns warnings.
    @discardableResult
    public func applyMapping(_ m: JSON, device d: String?) -> [String] {
        var warn: [String] = []
        guard let p = profile(d) else { return ["no controller"] }
        if let want = m["device"] as? String, want != p.id { warn.append("Made for \(want), used on \(p.name)") }
        let sideKeys = Set(p.sides.map(\.key)), ctlKeys = Set(p.controls.map(\.key))
        var sides = sides(d), ctls = dev(d)["controls"] as? JSON ?? [:], skipped = 0
        for (k, v) in m["sides"] as? JSON ?? [:] { if sideKeys.contains(k), let s = v as? JSON { sides[k] = s } else { skipped += 1 } }
        for (k, v) in m["controls"] as? JSON ?? [:] { if ctlKeys.contains(k), let c = v as? JSON { ctls[k] = c } else { skipped += 1 } }
        if skipped > 0 { warn.append("\(skipped) button\(skipped == 1 ? "" : "s") or knob\(skipped == 1 ? "" : "s") not on this controller, skipped") }
        mutateDevice(d) { $0["sides"] = sides; $0["controls"] = ctls }
        return warn
    }

    /// Remember the mapping used with this profile (plugging the controller in loads it again).
    public func setLastMapping(profile pid: String, _ id: String?) {
        var u = root["ui"] as? JSON ?? [:], lm = u["lastMapping"] as? JSON ?? [:]
        lm[pid] = id; u["lastMapping"] = lm; set("ui", u)
    }
    public func lastMapping(profile pid: String) -> String? { ((root["ui"] as? JSON)?["lastMapping"] as? JSON)?[pid] as? String }

    /// The device's banks as a layout item. Sound files become sound ids; `info(path)` adds name/tags/length/BPM/key.
    /// Built-in sounds (relative paths inside the app) stay as they are: every OpenPad has them.
    public func layoutSnapshot(_ d: String?, name: String, info: (String) -> JSON? = { _ in nil }) -> JSON {
        let p = profile(d)
        var sounds: JSON = [:], byPath: [String: String] = [:], banksOut: [JSON] = []
        for b in banks(d) {
            var bb = b
            bb["pads"] = (b["pads"] as? [JSON] ?? []).map { pad -> JSON in
                var x = pad
                if pad["type"] as? String != "sound", let f = pad["file"] as? String, f.hasPrefix("/") || f.hasPrefix("~") { x.removeValue(forKey: "file") }   // left over from a cleared pad: never a path in a layout
                guard pad["type"] as? String == "sound", let f = pad["file"] as? String, !f.isEmpty else { return x }
                x.removeValue(forKey: "file")
                let full = fileURL(f)?.standardizedFileURL.path ?? f
                if let sid = byPath[full] { x["sound"] = sid; return x }
                let sid = "s\(byPath.count + 1)"; byPath[full] = sid; x["sound"] = sid
                let fileName = URL(fileURLWithPath: full).lastPathComponent
                var s: JSON = ["name": (fileName as NSString).deletingPathExtension, "file": fileName, "included": false]
                if !f.hasPrefix("/") && !f.hasPrefix("~") { s["builtin"] = f }   // e.g. samples/airhorn.wav
                else { s["origin"] = full }   // this Mac only: Share.export strips it
                if let i = info(full) { for (k, v) in i where !(v is NSNull) { s[k] = v } }
                sounds[sid] = s
                return x
            }
            banksOut.append(bb)
        }
        return ["kind": "layout", "name": name, "device": p?.id ?? "", "grid": ["rows": p?.rows ?? 4, "cols": p?.cols ?? 4],
                "banks": banksOut, "sounds": sounds]
    }

    /// Put a layout on a device. `resolve(soundId)` = the local file for that sound (nil = missing: the pad keeps its
    /// settings with an empty file, so the user can pick one). Pad count differs: extra pads dropped, missing ones empty.
    @discardableResult
    public func applyLayout(_ l: JSON, device d: String?, resolve: (String) -> String?) -> [String] {
        guard let p = profile(d) else { return ["no controller"] }
        var warn: [String] = []
        let g = l["grid"] as? JSON ?? [:], lr = g["rows"] as? Int ?? p.rows, lc = g["cols"] as? Int ?? p.cols
        let src = l["banks"] as? [JSON] ?? []
        if src.count > p.bankCount { warn.append("Layout has \(src.count) banks, \(p.name) has \(p.bankCount): extra banks left out") }
        var dropped = 0, missing = 0
        var out: [JSON] = []
        for n in 1...p.bankCount {
            guard n <= src.count else { out.append(Config.emptyBank(n, slots: p.slots)); continue }
            var b = src[n - 1]; b["n"] = n
            let pads = b["pads"] as? [JSON] ?? []
            var dst = Array(repeating: Config.emptyPad(), count: p.slots)
            for (i, pad) in pads.enumerated() {
                // Same row/col when the grids differ; off-grid pads are dropped.
                let r = i / max(1, lc), c = i % max(1, lc)
                guard r < p.rows, c < p.cols else { if pad["type"] as? String != "empty" { dropped += 1 }; continue }
                var x = pad
                if let v = (x["volume"] as? NSNumber)?.doubleValue { x["volume"] = max(0, min(100, v)) }
                if let f = x["file"] as? String, f.hasPrefix("/") || f.hasPrefix("~") || f.contains("..") { x["file"] = "" }
                if let sid = x.removeValue(forKey: "sound") as? String {
                    if let path = resolve(sid) { x["file"] = path } else { x["file"] = ""; missing += 1 }
                }
                dst[r * p.cols + c] = x
            }
            b["pads"] = dst; out.append(b)
        }
        if lr * lc != p.slots { warn.append("Layout is \(lr)x\(lc), \(p.name) is \(p.rows)x\(p.cols)") }
        if dropped > 0 { warn.append("\(dropped) pad\(dropped == 1 ? "" : "s") didn't fit and were left out") }
        if missing > 0 { warn.append("\(missing) pad\(missing == 1 ? " has" : "s have") no sound yet") }
        mutateDevice(d) { $0["banks"] = out }
        return warn
    }

}

// MARK: - what's loaded + unsaved changes (piece E)

extension Config {
    /// Stable short hash of any JSON value (FNV-1a 64 over sorted-key JSON). Same input = same hash on every launch.
    static func hash(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject([v]),
              let d = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys]) else { return "" }
        var h: UInt64 = 0xcbf29ce484222325
        for b in d { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }
    func padHashes(_ d: String?) -> [String] { banks(d).flatMap { ($0["pads"] as? [JSON] ?? []).map { Config.hash($0) } } }
    /// Re-mark some pads as saved (e.g. a sound picked for an imported layout) without touching other unsaved edits.
    func markPadsSaved(_ idx: [Int], device d: String?) {
        var all = loadedAll(), rec = loaded(d)
        guard var x = rec["layout"] as? JSON, var base = x["pads"] as? [String] else { return }
        let now = padHashes(d)
        for i in idx where i < base.count && i < now.count { base[i] = now[i] }
        x["pads"] = base; rec["layout"] = x; all[id(d)] = rec
        var u = root["ui"] as? JSON ?? [:]; u["loaded"] = all; set("ui", u)
    }
    func bankMetaHash(_ d: String?) -> String { Config.hash(banks(d).map { b -> JSON in var x = b; x.removeValue(forKey: "pads"); return x }) }
    func mappingHash(_ d: String?) -> String { let s = mappingSnapshot(d, name: ""); return Config.hash([s["sides"] ?? [:], s["controls"] ?? [:]]) }

    private func loadedAll() -> JSON { (root["ui"] as? JSON)?["loaded"] as? JSON ?? [:] }
    func loaded(_ d: String?) -> JSON { loadedAll()[id(d)] as? JSON ?? [:] }

    /// Remember that `what` (layout / mapping) `id` is now on the device, as it is right now (= no unsaved changes).
    /// id nil = nothing loaded any more.
    public func markLoaded(_ what: String, id sid: String?, name: String?, device d: String?) {
        var all = loadedAll(), rec = loaded(d)
        if let sid {
            var x: JSON = ["id": sid, "name": name ?? sid]
            if what == "layout" { x["pads"] = padHashes(d); x["meta"] = bankMetaHash(d) } else { x["hash"] = mappingHash(d) }
            rec[what] = x
        } else { rec.removeValue(forKey: what) }
        all[id(d)] = rec
        var u = root["ui"] as? JSON ?? [:]; u["loaded"] = all; set("ui", u)
    }

    /// Pads that differ from the loaded layout (nil = no layout loaded).
    public func changedPads(_ d: String?) -> Int? {
        guard let x = loaded(d)["layout"] as? JSON, let base = x["pads"] as? [String] else { return nil }
        let now = padHashes(d)
        var n = abs(now.count - base.count)
        for (a, b) in zip(now, base) where a != b || a.isEmpty { n += 1 }   // a hash that failed = unsaved, never "clean"
        return n
    }

    /// Mapping on the device differs from the loaded one. With no record, compare with the saved file `fallback`.
    public func mappingDirty(_ d: String?, fallback: JSON? = nil) -> Bool {
        let cur = mappingHash(d)
        if cur.isEmpty { return true }   // can't compare = never "clean" (auto-load asks instead of overwriting)
        if let h = (loaded(d)["mapping"] as? JSON)?["hash"] as? String { return h.isEmpty || h != cur }
        guard let f = fallback else { return false }
        let fh = Config.hash([f["sides"] ?? [:], f["controls"] ?? [:]])
        return fh.isEmpty || fh != cur
    }

    /// For the page: {layout: {id, name, dirty, changedPads}, mapping: {id, name, dirty, autoload}}.
    public func storeState(_ d: String?) -> JSON {
        let rec = loaded(d), lay = rec["layout"] as? JSON, map = rec["mapping"] as? JSON
        let ch = changedPads(d) ?? 0
        let layDirty = lay != nil && (ch > 0 || (lay?["meta"] as? String) != bankMetaHash(d))
        let pid = profile(d)?.id
        let last = pid.flatMap { lastMapping(profile: $0) }
        return [
            "layout": ["id": lay?["id"] ?? NSNull(), "name": lay?["name"] ?? NSNull(), "dirty": layDirty, "changedPads": ch] as JSON,
            "mapping": ["id": map?["id"] ?? NSNull(), "name": map?["name"] ?? NSNull(), "dirty": map != nil && mappingDirty(d),
                        "autoload": map?["id"] as? String != nil && map?["id"] as? String == last, "lastMapping": last ?? NSNull()] as JSON,
        ]
    }

    /// The mapping a device file ships with: the shipped setup's sides for that controller, else "send MIDI" on every button.
    public func defaultMapping(_ d: String?) -> JSON? {
        guard let p = profile(d) else { return nil }
        if let dj = Store.readJSON(Paths.resources.appendingPathComponent("default-config.json")),
           let dv = (dj["devices"] as? [JSON])?.first(where: { $0["profile"] as? String == p.id }) {
            return ["kind": "mapping", "name": "Default", "device": p.id, "sides": dv["sides"] as? JSON ?? [:], "controls": dv["controls"] as? JSON ?? [:]]
        }
        var sides: JSON = [:]
        for s in p.sides { sides[s.key] = ["job": "midi", "name": s.label, "press": "Tap", "what": "Sends MIDI on OpenPad Out"] }
        return ["kind": "mapping", "name": "Default", "device": p.id, "sides": sides, "controls": [:] as JSON]
    }
}

import Foundation

/// A controller profile. Every controller specific lives in the JSON, not in code:
/// pad messages, bank switching, bank bar order, side buttons, LED protocol, port names.
public struct Profile {
    public struct Msg: Equatable { public let ch: Int; public let note: Int?; public let cc: Int? }
    public struct Select { public let ch: Int; public let note: Int?; public let cc: Int?; public let bank: Int }
    public struct Side { public let key: String; public let ch: Int; public let note: Int?; public let cc: Int?; public let label: String }
    /// v0.8: knobs, faders, encoders, extra buttons (what they do = the user's mapping, not the profile).
    public struct Control { public let key: String; public let kind: String; public let ch: Int; public let note: Int?; public let cc: Int?; public let label: String }

    public let raw: JSON
    public let id: String, name: String, maker: String, learned: Bool
    /// v0.8: confirmed on real hardware (false = "untested" in the app). Old files: = learned.
    public let verified: Bool
    public let sources: [String]
    public let controls: [Control]
    public let match: [String]
    public let rows: Int, cols: Int
    public let pads: [Msg?]                // nil = a slot Learn skipped (no message)
    public let bankCount: Int
    public let bankMode: String            // noteOffset | app | none
    public let offset: Int
    public let select: [Select]            // listed left → right as held
    public let fwBank: [Int]               // app bank n uses firmware range fwBank[n-1] (absent = no flip)
    public let sides: [Side]
    public let ledType: String             // mf3d | noteVelocity | none
    public let ring: Bool
    public let colorCh: Int, brightCh: Int
    public let brightOff: Int, brightDim: Int, brightBright: Int
    public let ledCh: Int?                 // noteVelocity: fixed channel, nil = the pad's own channel ("same")
    public let offVelocity: Int
    public let palette: [String: Int]
    public let view: String                // mf3d | grid
    public let outNotes: String            // "pad" = pad note + offset*(appBank-1) (MF3D, v0.2 formula); "grid" = 36 + 16*(bank-1) + slot
    /// v0.9 Lights: optional tilt sensor CCs (value 0-127, `center` = level). nil = no tilt in this device file.
    public let tiltX: Msg?, tiltY: Msg?, tiltCenter: Int
    /// v0.9 Lights: most LED messages sent per 30 Hz tick while a light show runs (led.maxPerTick, default 48).
    public let ledMaxPerTick: Int

    public static let maxSlots = 16
    public var slots: Int { rows * cols }

    private var lookup: [Int: (Int, Int)] = [:]      // msgKey → (app bank, slot)
    private var slotLookup: [Int: Int] = [:]         // msgKey of bank-1 message → slot (app / none modes)

    static func msgKey(ch: Int, note: Int?, cc: Int?) -> Int { (ch & 0xF) * 1000 + (note.map { $0 } ?? (500 + (cc ?? 0))) }

    public init?(_ j: JSON) {
        guard Profile.validate(j).isEmpty else { return nil }
        raw = j
        id = j["id"] as! String
        name = j["name"] as? String ?? id
        maker = j["maker"] as? String ?? ""
        learned = j["learned"] as? Bool ?? false
        verified = j["verified"] as? Bool ?? learned
        sources = (j["sources"] as? [Any] ?? []).compactMap { $0 as? String }
        controls = (j["controls"] as? [JSON] ?? []).compactMap { c in
            guard let k = c["key"] as? String else { return nil }
            return Control(key: k, kind: c["kind"] as? String ?? "knob", ch: c["ch"] as? Int ?? 1, note: c["note"] as? Int, cc: c["cc"] as? Int, label: c["label"] as? String ?? k)
        }
        var m = j["match"] as? [String] ?? []
        if id == "mf3d", ProcessInfo.processInfo.environment["OPENPAD_SIM"] != nil { m.append(TestPorts.sim) }
        match = m
        let g = j["grid"] as? JSON ?? [:]
        rows = g["rows"] as? Int ?? 4; cols = g["cols"] as? Int ?? 4
        pads = (j["pads"] as? [Any] ?? []).map { x in (x as? JSON).map { Msg(ch: $0["ch"] as? Int ?? 1, note: $0["note"] as? Int, cc: $0["cc"] as? Int) } }
        let b = j["banks"] as? JSON ?? [:]
        bankMode = b["mode"] as? String ?? "none"
        bankCount = bankMode == "none" ? 1 : max(1, b["count"] as? Int ?? 1)
        offset = b["offset"] as? Int ?? 0
        select = (b["select"] as? [JSON] ?? []).map { Select(ch: $0["ch"] as? Int ?? 1, note: $0["note"] as? Int, cc: $0["cc"] as? Int, bank: $0["bank"] as? Int ?? 1) }
        if let fw = b["fwBank"] as? [Int], fw.count == bankCount { fwBank = fw } else { fwBank = Array(1...bankCount) }
        sides = (j["sides"] as? [JSON] ?? []).compactMap { s in
            guard let k = s["key"] as? String else { return nil }
            return Side(key: k, ch: s["ch"] as? Int ?? 1, note: s["note"] as? Int, cc: s["cc"] as? Int, label: s["label"] as? String ?? k)
        }
        let l = j["led"] as? JSON ?? [:]
        ledType = l["type"] as? String ?? "none"
        ring = l["ring"] as? Bool ?? false
        colorCh = l["colorCh"] as? Int ?? 3; brightCh = l["brightCh"] as? Int ?? 4
        let br = l["bright"] as? JSON ?? [:]
        brightOff = br["off"] as? Int ?? 18; brightDim = br["dim"] as? Int ?? 22; brightBright = br["bright"] as? Int ?? 33
        ledCh = l["ch"] as? Int
        offVelocity = l["offVelocity"] as? Int ?? 0
        palette = (l["palette"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
        view = (j["view"] as? JSON)?["kind"] as? String ?? "grid"
        outNotes = j["outNotes"] as? String ?? "grid"
        let tl = j["tilt"] as? JSON ?? [:]
        func tiltMsg(_ k: String) -> Msg? { (tl[k] as? JSON).flatMap { t in (t["cc"] as? Int).map { Msg(ch: t["ch"] as? Int ?? 1, note: nil, cc: $0) } } }
        tiltX = tiltMsg("x"); tiltY = tiltMsg("y"); tiltCenter = tl["center"] as? Int ?? 64
        ledMaxPerTick = max(4, min(512, l["maxPerTick"] as? Int ?? 48))
        for (i, p) in pads.enumerated() {
            guard let p else { continue }
            slotLookup[Profile.msgKey(ch: p.ch, note: p.note, cc: p.cc)] = i
            if bankMode == "noteOffset" {
                for n in 1...bankCount {
                    let o = offset * (fwBank[n - 1] - 1)
                    lookup[Profile.msgKey(ch: p.ch, note: p.note.map { $0 + o }, cc: p.cc.map { $0 + o })] = (n, i)
                }
            }
        }
    }

    /// Errors in a profile JSON (empty = good). Used by Learn before it writes anything.
    public static func validate(_ j: JSON) -> [String] {
        var e: [String] = []
        let id = j["id"] as? String ?? ""
        if id.isEmpty || id.range(of: "^[a-z0-9][a-z0-9-]{0,40}$", options: .regularExpression) == nil { e.append("id: lower-case letters, digits and - only") }
        let g = j["grid"] as? JSON ?? [:], r = g["rows"] as? Int ?? 0, c = g["cols"] as? Int ?? 0
        if !(1...16).contains(r) || !(1...16).contains(c) { e.append("grid: rows and cols 1-16") }
        else if r * c > Profile.maxSlots { e.append("Up to \(Profile.maxSlots) pads for now") }   // v0.3 cap: out notes 36+16*(bank-1)+slot never overlap
        let raw = j["pads"] as? [Any] ?? []
        if raw.count != r * c { e.append("pads: need \(r * c) (rows x cols), got \(raw.count)") }
        var seen = Set<Int>()
        let pads = raw.compactMap { $0 as? JSON }
        if pads.isEmpty { e.append("pads: at least one pad learned") }
        for (i, x) in raw.enumerated() {
            if x is NSNull { continue }   // skipped slot
            guard let p = x as? JSON else { e.append("pads[\(i)]: {ch, note} or {ch, cc} or null"); continue }
            guard let ch = p["ch"] as? Int, (1...16).contains(ch) else { e.append("pads[\(i)]: ch 1-16"); continue }
            let note = p["note"] as? Int, cc = p["cc"] as? Int
            guard (note ?? cc).map({ (0...127).contains($0) }) == true, (note == nil) != (cc == nil) else { e.append("pads[\(i)]: one of note or cc, 0-127"); continue }
            if !seen.insert(msgKey(ch: ch, note: note, cc: cc)).inserted { e.append("pads[\(i)]: same message as another pad") }
        }
        if let m = j["match"] as? [String], m.contains(where: { !$0.isEmpty }) {} else { e.append("match: at least one port name") }
        let b = j["banks"] as? JSON ?? [:], mode = b["mode"] as? String ?? "none"
        if !["noteOffset", "app", "none"].contains(mode) { e.append("banks.mode: noteOffset, app or none") }
        let count = mode == "none" ? 1 : (b["count"] as? Int ?? 1)
        if !(1...5).contains(count) { e.append("banks.count: 1-5") }   // grid out notes stay ≤ 127
        if let fw = b["fwBank"] as? [Int], fw.count != count || Set(fw) != Set(1...max(1, count)) { e.append("banks.fwBank: a 1...\(count) order") }
        if mode == "noteOffset" {
            let o = b["offset"] as? Int ?? 0
            if o <= 0 { e.append("banks.offset: > 0 for noteOffset") }
            let top = pads.compactMap { ($0["note"] as? Int) ?? ($0["cc"] as? Int) }.max() ?? 0
            if top + o * (count - 1) > 127 { e.append("banks: last bank goes past note 127") }
        }
        if let cs = j["controls"] {
            guard let list = cs as? [JSON] else { e.append("controls: a list"); return e }
            var keys = Set<String>()
            for (i, c) in list.enumerated() {
                guard let k = c["key"] as? String, !k.isEmpty, keys.insert(k).inserted else { e.append("controls[\(i)]: key missing or used twice"); continue }
                if !["knob", "fader", "encoder", "button"].contains(c["kind"] as? String ?? "") { e.append("controls[\(i)]: kind knob, fader, encoder or button") }
                guard let ch = c["ch"] as? Int, (1...16).contains(ch) else { e.append("controls[\(i)]: ch 1-16"); continue }
                let note = c["note"] as? Int, cc = c["cc"] as? Int
                if (note == nil) == (cc == nil) || !((note ?? cc).map { (0...127).contains($0) } ?? false) { e.append("controls[\(i)]: one of note or cc, 0-127") }
                else if seen.contains(msgKey(ch: ch, note: note, cc: cc)) { e.append("controls[\(i)]: same message as a pad") }
                else if (j["sides"] as? [JSON] ?? []).contains(where: { ($0["ch"] as? Int) == ch && (($0["note"] as? Int) != nil ? ($0["note"] as? Int) == note : ($0["cc"] as? Int) == cc) }) {
                    e.append("controls[\(i)]: same message as a side button") }
            }
        }
        if let src = j["sources"], !(src is [String]) { e.append("sources: a list of links") }
        let lt = (j["led"] as? JSON)?["type"] as? String ?? "none"
        if !["mf3d", "noteVelocity", "none"].contains(lt) { e.append("led.type: mf3d, noteVelocity or none") }
        if let t = j["tilt"] {   // v0.9 Lights (optional)
            guard let tj = t as? JSON else { e.append("tilt: {x, y}"); return e }
            for k in ["x", "y"] {
                guard let a = tj[k] else { continue }
                guard let aj = a as? JSON, let ch = aj["ch"] as? Int, (1...16).contains(ch), let cc = aj["cc"] as? Int, (0...127).contains(cc) else {
                    e.append("tilt.\(k): {ch 1-16, cc 0-127}"); continue }
                if seen.contains(msgKey(ch: ch, note: nil, cc: cc)) { e.append("tilt.\(k): same message as a pad") }
                let other = (j["sides"] as? [JSON] ?? []) + (j["controls"] as? [JSON] ?? []) + ((j["banks"] as? JSON)?["select"] as? [JSON] ?? [])
                if other.contains(where: { ($0["ch"] as? Int) == ch && ($0["cc"] as? Int) == cc }) { e.append("tilt.\(k): same CC as a side button, control or bank select") }
            }
            if let c = tj["center"], !((c as? Int).map { (1...126).contains($0) } ?? false) { e.append("tilt.center: 1-126") }
        }
        return e
    }

    /// Hardware message for app bank n, slot i (what the controller sends, and where its LED lives).
    public func hwMsg(bank n: Int, slot i: Int) -> Msg? {
        guard i >= 0, i < pads.count, n >= 1, n <= bankCount, let p = pads[i] else { return nil }
        guard bankMode == "noteOffset" else { return p }
        let o = offset * (fwBank[n - 1] - 1)
        return Msg(ch: p.ch, note: p.note.map { $0 + o }, cc: p.cc.map { $0 + o })
    }

    /// v0.9: which tilt axis this CC is ("x" / "y"), nil = not tilt.
    public func tiltAxis(ch: Int, cc: Int?) -> String? {
        guard let cc else { return nil }
        if let t = tiltX, t.ch == ch, t.cc == cc { return "x" }
        if let t = tiltY, t.ch == ch, t.cc == cc { return "y" }
        return nil
    }

    public func control(ch: Int, note: Int?, cc: Int?) -> Control? {
        controls.first { $0.ch == ch && ((note != nil && $0.note == note) || (cc != nil && $0.cc == cc)) }
    }

    /// Incoming message → (app bank, slot). Bank is nil in app / none modes (= the device's current bank).
    public func resolve(ch: Int, note: Int?, cc: Int?) -> (bank: Int?, slot: Int)? {
        let k = Profile.msgKey(ch: ch, note: note, cc: cc)
        if bankMode == "noteOffset" { return lookup[k].map { (Optional($0.0), $0.1) } }
        return slotLookup[k].map { (nil, $0) }
    }

    /// Bank select message → app bank.
    public func bankFor(ch: Int, note: Int?, cc: Int?) -> Int? {
        select.first { $0.ch == ch && ((note != nil && $0.note == note) || (cc != nil && $0.cc == cc)) }?.bank
    }

    public func side(ch: Int, note: Int?, cc: Int?) -> Side? {
        sides.first { $0.ch == ch && ((note != nil && $0.note == note) || (cc != nil && $0.cc == cc)) }
    }

    /// App bank on each bar, left → right as held.
    public var barOrder: [Int] { select.isEmpty ? Array(1...bankCount) : select.map(\.bank) }

    /// "OpenPad Out" note (before the device's outBase channel shift).
    public func outNote(bank n: Int, slot i: Int) -> Int {
        if outNotes == "pad", i < pads.count, let note = pads[i]?.note { return note + offset * (n - 1) }
        return min(127, 36 + 16 * (n - 1) + i)
    }
}

/// Shipped profiles (Resources/profiles) + learned ones (Support/profiles). User copy wins.
public enum Profiles {
    public static var userDir: URL { Paths.support.appendingPathComponent("profiles", isDirectory: true) }
    public static var shippedDir: URL { Paths.resources.appendingPathComponent("profiles", isDirectory: true) }

    public static func load() -> [String: Profile] {
        var out: [String: Profile] = [:]
        for dir in [shippedDir, userDir, Store.dir("device")] {   // v0.8: imported devices live in Support/devices
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "json" && !f.lastPathComponent.hasSuffix(".schema.json") {
                guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? JSON else { log("profile: unreadable \(f.path)"); continue }
                guard let p = Profile(j) else { log("profile: invalid \(f.lastPathComponent): \(Profile.validate(j).joined(separator: "; "))"); continue }
                out[p.id] = p
            }
        }
        log("profiles: \(out.keys.sorted().joined(separator: ", "))")
        return out
    }

    /// Validate + write a learned profile. Returns (path, errors).
    public static func save(_ j: JSON) -> (URL?, [String]) {
        let errs = Profile.validate(j)
        guard errs.isEmpty, let id = j["id"] as? String else { return (nil, errs) }
        try? FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        let u = userDir.appendingPathComponent("\(id).json")
        var w = j; w["learned"] = true; if w["schema"] == nil { w["schema"] = 1 }
        guard let d = try? JSONSerialization.data(withJSONObject: w, options: [.prettyPrinted, .sortedKeys]) else { return (nil, ["not JSON"]) }
        do { try d.write(to: u, options: .atomic) } catch { return (nil, ["write failed: \(error.localizedDescription)"]) }
        return (u, [])
    }
}

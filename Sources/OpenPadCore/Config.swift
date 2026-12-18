import Foundation

public typealias JSON = [String: Any]

/// The app's whole setup, kept as plain JSON so the page and the file share one shape.
/// Saved to ~/Library/Application Support/OpenPad/config.json (first run copies Resources/default-config.json).
/// Schema 2: `devices[]`, each with its own banks, sides, outBase, ledMap, ledLevels.
public final class Config {
    public private(set) var root: JSON = [:]
    public private(set) var profiles: [String: Profile] = [:]
    private var saveWork: DispatchWorkItem?

    init() { profiles = Profiles.load(); load() }

    func reloadProfiles() { profiles = Profiles.load(); ensureDevices(); save() }

    func load() {
        if let d = try? Data(contentsOf: Paths.config), let j = try? JSONSerialization.jsonObject(with: d) as? JSON {
            switch j["schema"] as? Int {
            case 2:
                root = j; ensureDevices(); log("config: loaded \(Paths.config.path)"); return
            case 1:
                // Keep the old file next to the new one, then move banks/sides/controller/led into devices[0].
                let bak = Paths.support.appendingPathComponent("config-schema1-backup-\(Int(Date().timeIntervalSince1970 * 1000)).json")
                root = migrate1(j); ensureDevices()
                do { try FileManager.default.copyItem(at: Paths.config, to: bak); saveNow(); log("config: schema 1 → 2, backup \(bak.lastPathComponent)") }
                catch { log("config: schema 1 backup FAILED (\(error.localizedDescription)); migrated in memory only, old file untouched") }
                return
            default: break
            }
        }
        if FileManager.default.fileExists(atPath: Paths.config.path) {
            // Unreadable or unknown: keep a copy, never silently lose the user's setup.
            let bak = Paths.support.appendingPathComponent("config-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: Paths.config, to: bak); log("config: unreadable, moved to \(bak.lastPathComponent)")
        }
        root = Config.defaults(); ensureDevices(); saveNow(); log("config: fresh from defaults")
    }

    static func defaults() -> JSON {
        let u = Paths.resources.appendingPathComponent("default-config.json")
        guard let d = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: d) as? JSON else {
            fatalError("default-config.json missing at \(u.path)")
        }
        return j
    }

    /// Schema 1 → 2. Pads, choke groups, volumes and sides move as they are (no bank re-order).
    func migrate1(_ old: JSON) -> JSON {
        var r = old
        let pal = profiles["mf3d"]?.palette ?? [:]
        var ledMap: JSON = [:]
        for (k, v) in old["led"] as? JSON ?? [:] { if let n = (v as? NSNumber)?.intValue, !k.hasPrefix("_"), pal[k] != n { ledMap[k] = n } }
        let dev: JSON = ["id": "mf3d", "profile": "mf3d", "name": profiles["mf3d"]?.name ?? "Midi Fighter 3D", "outBase": 0,
                         "banks": old["banks"] as? [JSON] ?? [], "sides": old["sides"] as? JSON ?? [:], "ledMap": ledMap]
        for k in ["banks", "sides", "controller", "led"] { r.removeValue(forKey: k) }
        r["schema"] = 2; r["devices"] = [dev]
        var u = r["ui"] as? JSON ?? [:]; u["device"] = "mf3d"; r["ui"] = u
        return r
    }

    /// Every device has banks.count banks of rows*cols pads (pads the profile adds are empty; never drops a set-up pad).
    private func ensureDevices() {
        var ds = root["devices"] as? [JSON] ?? []
        if ds.isEmpty { ds = (Config.defaults()["devices"] as? [JSON]) ?? [] }
        for k in ds.indices {
            guard let p = profiles[ds[k]["profile"] as? String ?? ""] else { continue }
            var banks = ds[k]["banks"] as? [JSON] ?? []
            while banks.count < p.bankCount { banks.append(Config.emptyBank(banks.count + 1, slots: p.slots)) }
            for b in banks.indices {
                var pads = banks[b]["pads"] as? [JSON] ?? []
                while pads.count < p.slots { pads.append(Config.emptyPad()) }
                banks[b]["pads"] = pads
            }
            ds[k]["banks"] = banks
        }
        root["devices"] = ds
    }

    static func emptyPad() -> JSON { ["type": "empty", "name": "Empty", "color": "off", "anim": "Solid", "idle": 0] }
    static func emptyBank(_ n: Int, slots: Int) -> JSON {
        let colors = ["gold", "purple", "amber", "cyan", "pink", "lime", "blue", "red"]
        return ["n": n, "name": "Bank \(n)", "color": colors[(n - 1) % colors.count], "pads": Array(repeating: emptyPad(), count: slots)]
    }

    // MARK: devices
    public var devices: [JSON] { root["devices"] as? [JSON] ?? [] }
    public var deviceIds: [String] { devices.compactMap { $0["id"] as? String } }
    /// The device the page shows (ui.device), else the first.
    public var viewId: String {
        if let v = (root["ui"] as? JSON)?["device"] as? String, deviceIds.contains(v) { return v }
        return deviceIds.first ?? "mf3d"
    }
    func id(_ d: String?) -> String { d.flatMap { deviceIds.contains($0) ? $0 : nil } ?? viewId }
    func dev(_ d: String?) -> JSON { let i = id(d); return devices.first { $0["id"] as? String == i } ?? [:] }
    public func profile(_ d: String?) -> Profile? { profiles[dev(d)["profile"] as? String ?? ""] }
    func outBase(_ d: String?) -> Int { dev(d)["outBase"] as? Int ?? 0 }
    func deviceName(_ d: String?) -> String { dev(d)["name"] as? String ?? profile(d)?.name ?? id(d) }

    /// Internal pad key "<device>/<bank>-<slot>" (also the Audio key).
    public static func key(_ d: String, _ b: Int, _ i: Int) -> String { "\(d)/\(b)-\(i)" }
    public static func parse(_ key: String) -> (String, Int, Int)? {
        let s = key.split(separator: "/", maxSplits: 1)
        guard s.count == 2 else { return nil }
        let a = s[1].split(separator: "-").compactMap { Int($0) }
        return a.count == 2 ? (String(s[0]), a[0], a[1]) : nil
    }

    // MARK: access (no device = the viewed device)
    var midiOut: JSON { root["midiOut"] as? JSON ?? [:] }
    var portName: String { midiOut["portName"] as? String ?? "OpenPad Out" }
    var djChannel: Int { midiOut["djChannel"] as? Int ?? 1 }
    var lightsChannel: Int { midiOut["lightsChannel"] as? Int ?? 2 }
    var sideChannel: Int { midiOut["sideChannel"] as? Int ?? 3 }
    var djApp: String { root["djApp"] as? String ?? "serato" }
    var audio: JSON { root["audio"] as? JSON ?? [:] }
    var link: JSON { root["link"] as? JSON ?? [:] }
    var quantum: Double { (link["quantum"] as? NSNumber)?.doubleValue ?? 4 }
    func banks(_ d: String?) -> [JSON] { dev(d)["banks"] as? [JSON] ?? [] }
    func sides(_ d: String?) -> [String: JSON] { dev(d)["sides"] as? [String: JSON] ?? [:] }
    var banks: [JSON] { banks(nil) }
    var sides: [String: JSON] { sides(nil) }

    public func pad(_ bank: Int, _ i: Int, device d: String? = nil) -> JSON {
        let bs = banks(d)
        guard bank >= 1, bank <= bs.count, let p = bs[bank - 1]["pads"] as? [JSON], i >= 0, i < p.count else { return ["type": "empty"] }
        return p[i]
    }
    /// "OpenPad Out" note of a pad (v0.2 name; = outNote of the viewed device).
    public func hwNote(_ bank: Int, _ i: Int) -> Int { outNote(nil, bank, i) }
    public func outNote(_ d: String?, _ bank: Int, _ i: Int) -> Int { profile(d)?.outNote(bank: bank, slot: i) ?? (36 + 16 * (bank - 1) + i) }

    /// Colour name → LED velocity: Color check result (ledMap) wins over the profile palette.
    func palette(_ d: String?) -> [String: Int] {
        var p = profile(d)?.palette ?? [:]
        for (k, v) in dev(d)["ledMap"] as? JSON ?? [:] { if let n = (v as? NSNumber)?.intValue { p[k] = n } }
        return p
    }
    func velocity(for color: String, device d: String? = nil) -> Int { palette(d)[color] ?? 0 }
    /// (off, dim, bright) brightness velocities (mf3d ch4 18-33).
    func ledLevels(_ d: String?) -> (off: Int, dim: Int, bright: Int) {
        let p = profile(d), l = dev(d)["ledLevels"] as? JSON ?? [:]
        return (p?.brightOff ?? 18, l["dim"] as? Int ?? p?.brightDim ?? 22, l["bright"] as? Int ?? p?.brightBright ?? 33)
    }

    // MARK: edits
    func setPad(_ bank: Int, _ i: Int, _ patch: JSON, device d: String? = nil) {
        mutatePad(d, bank, i) { p in for (k, v) in patch { if v is NSNull { p.removeValue(forKey: k) } else { p[k] = v } } }
    }
    func replacePad(_ d: String?, _ bank: Int, _ i: Int, _ pad: JSON) { mutatePad(d, bank, i) { $0 = pad } }
    func setType(_ bank: Int, _ i: Int, _ type: String, device d: String? = nil) {
        mutatePad(d, bank, i) { p in
            let name = (p["type"] as? String) == "empty" ? "New pad" : (p["name"] as? String ?? "New pad")
            var c = p["color"] as? String ?? "off"; if c == "off" { c = ["sound": "gold", "dj": "cyan", "lights": "amber", "key": "white", "stop": "red"][type] ?? "off" }
            var n: JSON = ["type": type, "name": type == "empty" ? "Empty" : name, "color": type == "empty" ? "off" : c, "anim": "Solid", "idle": type == "empty" ? 0 : 35]
            switch type {
            case "sound": n.merge(["file": "", "play": "One-shot", "startOn": "Now", "stopOn": "Bar", "loopBars": 0, "volume": 80, "anim": "Flash on hit"]) { $1 }
            case "dj": n.merge(["press": "Hold", "deck": "Both", "dj": ["serato": ["action": "Sampler slot 1"], "djay": ["action": "Sampler slot 1"]]]) { $1 }
            case "lights": n.merge(["look": "Candle Light", "press": "Latch", "memo": ""]) { $1 }
            case "key": n.merge(["keys": [String](), "app": "Serato DJ Pro", "press": "Tap"]) { $1 }
            default: break
            }
            p = n
        }
    }
    func clear(_ bank: Int, _ i: Int, device d: String? = nil) { setType(bank, i, "empty", device: d) }
    func setSide(_ key: String, _ patch: JSON, device d: String? = nil) {
        var s = sides(d); var x = s[key] ?? [:]; for (k, v) in patch { x[k] = v }; s[key] = x
        mutateDevice(d) { $0["sides"] = s }
    }
    func set(_ key: String, _ v: Any) { root[key] = v; save() }
    /// Whole setup at once (self-tests put the shipped setup back).
    func replaceRoot(_ r: JSON) { root = r; ensureDevices(); save() }
    func setAudio(uid: String, channels: [Int]) {
        var a = audio; a["deviceUID"] = uid; a["channels"] = channels; root["audio"] = a; save()
    }
    func setLinkEnabled(_ on: Bool) { var l = link; l["enabled"] = on; root["link"] = l; save() }
    func setViewDevice(_ d: String) { guard deviceIds.contains(d) else { return }; var u = root["ui"] as? JSON ?? [:]; u["device"] = d; set("ui", u) }
    func setLedColor(_ d: String?, _ color: String, _ v: Int) {
        mutateDevice(d) { var m = $0["ledMap"] as? JSON ?? [:]; m[color] = max(0, min(127, v)); $0["ledMap"] = m }
    }
    func setLedLevels(_ d: String?, dim: Int, bright: Int) {
        let lo = profile(d)?.brightOff ?? 18, hi = 33
        mutateDevice(d) { $0["ledLevels"] = ["dim": max(lo, min(hi, dim)), "bright": max(lo, min(hi, bright))] }
    }

    /// New device from a profile: new banks, empty pads, next free outBase (0, 3, 6...). Returns its id.
    func addDevice(profile pid: String) -> String? {
        guard let p = profiles[pid] else { return nil }
        var id = pid, n = 2
        while deviceIds.contains(id) { id = "\(pid)-\(n)"; n += 1 }
        let used = Set(devices.compactMap { $0["outBase"] as? Int })
        var base = 0; while used.contains(base) { base += 3 }
        var sides: JSON = [:]
        for s in p.sides { sides[s.key] = ["job": "midi", "name": s.label, "press": "Tap", "what": "Sends MIDI on OpenPad Out"] }
        let d: JSON = ["id": id, "profile": pid, "name": p.name, "outBase": base,
                       "banks": (1...p.bankCount).map { Config.emptyBank($0, slots: p.slots) }, "sides": sides, "ledMap": [:] as JSON]
        root["devices"] = devices + [d]; save()
        return id
    }
    func removeDevice(_ d: String) {
        guard deviceIds.count > 1, deviceIds.contains(d) else { return }
        root["devices"] = devices.filter { $0["id"] as? String != d }
        if var u = root["ui"] as? JSON, u["device"] as? String == d { u["device"] = deviceIds.first; root["ui"] = u }
        save()
    }

    func mutateDevice(_ d: String?, _ f: (inout JSON) -> Void) {
        let i = id(d); var ds = devices
        guard let k = ds.firstIndex(where: { $0["id"] as? String == i }) else { return }
        f(&ds[k]); root["devices"] = ds; save()
    }
    private func mutatePad(_ d: String?, _ bank: Int, _ i: Int, _ f: (inout JSON) -> Void) {
        mutateDevice(d) { dv in
            var bs = dv["banks"] as? [JSON] ?? []
            guard bank >= 1, bank <= bs.count, var pads = bs[bank - 1]["pads"] as? [JSON], i >= 0, i < pads.count else { return }
            f(&pads[i]); bs[bank - 1]["pads"] = pads; dv["banks"] = bs
        }
    }

    // MARK: save (debounced, atomic)
    func save() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }
    public func saveNow() {
        guard let d = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else { log("config: encode FAILED"); return }
        do { try d.write(to: Paths.config, options: .atomic) } catch { log("config: save FAILED \(error)") }
    }

    /// Resolve a pad's file: relative = inside Resources, absolute = as is.
    func fileURL(_ s: String) -> URL? {
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("/") { return URL(fileURLWithPath: s) }
        if s.hasPrefix("~") { return URL(fileURLWithPath: (s as NSString).expandingTildeInPath) }
        return Paths.resources.appendingPathComponent(s)
    }
}

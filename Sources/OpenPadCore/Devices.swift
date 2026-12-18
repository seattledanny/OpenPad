import Foundation

// v0.3: devices. Up to 2 controllers at once, each with its own profile, banks, hardware bank and outBase.
extension Engine {
    static let maxDevices = 2

    func midiMatches() -> [MIDIDeviceMatch] {
        cfg.deviceIds.compactMap { id in cfg.profile(id).map { MIDIDeviceMatch(id: id, match: $0.match) } }
    }
    /// Devices or profiles changed: re-match ports, repaint every LED.
    func refreshDevices() { midi.setDevices(midiMatches()); ledSent.removeAll(); dirty() }

    /// Device commands. True = handled.
    func laneACommand(_ cmd: String, _ m: JSON, _ dev: String) -> Bool {
        switch cmd {
        case "device":
            if let d = m["device"] as? String, cfg.deviceIds.contains(d) { cfg.setViewDevice(d); dirty() }
        case "addDevice":
            guard let pid = m["profile"] as? String else { return true }
            _ = addDevice(profile: pid)
        case "removeDevice":
            guard let d = m["device"] as? String else { return true }
            removeDevice(d)
        case "movePad":
            guard let f = m["from"] as? JSON, let t = m["to"] as? JSON else { return true }
            movePad(from: f, to: t, copy: m["copy"] as? Bool ?? false)
        case "ledTest": ledTest(dev)
        case "ledShow": ledShow(dev, velocities: (m["velocities"] as? [Any] ?? []).map { ($0 as? NSNumber)?.intValue ?? 0 },
                                bright: (m["bright"] as? NSNumber)?.intValue ?? 100)
        case "ledShowEnd": ledShowEnd()
        case "setLedColor":
            guard let c = m["color"] as? String, let v = (m["velocity"] as? NSNumber)?.intValue else { return true }
            cfg.setLedColor(dev, c, v); ledSent[dev] = nil; dirty()
        case "setLedLevels":
            let lv = cfg.ledLevels(dev)
            cfg.setLedLevels(dev, dim: (m["dim"] as? NSNumber)?.intValue ?? lv.dim, bright: (m["bright"] as? NSNumber)?.intValue ?? lv.bright)
            ledSent[dev] = nil; dirty()
        case "learnStart": learnStart()
        case "learnProbe": learnProbe(m)
        case "learnSave": learnSave(m)
        case "learnStop": learnStop()
        default: return false
        }
        return true
    }

    @discardableResult func addDevice(profile pid: String) -> String? {
        guard cfg.profiles[pid] != nil else { toast("No controller profile '\(pid)'"); return nil }
        guard cfg.deviceIds.count < Engine.maxDevices else { toast("Up to \(Engine.maxDevices) controllers at once"); return nil }
        guard let id = cfg.addDevice(profile: pid) else { return nil }
        cfg.setViewDevice(id)
        refreshDevices(); preload()
        toast("Added \(cfg.deviceName(id))")
        return id
    }

    func removeDevice(_ d: String) {
        guard cfg.deviceIds.contains(d) else { return }
        guard cfg.deviceIds.count > 1 else { toast("Keep at least one controller"); return }
        for k in audio.playing.union(audio.queued) where k.hasPrefix(d + "/") { audio.stop(k) }
        for k in djToggled.union(djOn).union(latched) where k.hasPrefix(d + "/") { forget(k) }
        hwBanks[d] = nil; viewBanks[d] = nil; ledSent[d] = nil
        pressed = pressed.filter { !$0.hasPrefix(d + "/") }; pressedType = pressedType.filter { !$0.key.hasPrefix(d + "/") }
        for (k, w) in sideHold where k.hasPrefix(d + "/") { w.cancel(); sideHold[k] = nil }
        if ledTestRun?.device == d { ledTestRun = nil }
        if ledShowRun?.device == d { ledShowRun = nil }
        let name = cfg.deviceName(d)
        cfg.removeDevice(d)
        refreshDevices(); toast("Removed \(name)")
    }

    /// Move a pad's whole setup. Target full = swap. copy = target gets a copy, source stays. Works across devices.
    func movePad(from f: JSON, to t: JSON, copy: Bool) {
        let fd = cfg.id(f["device"] as? String), td = cfg.id(t["device"] as? String)
        let fb = f["bank"] as? Int ?? viewBank(fd), tb = t["bank"] as? Int ?? viewBank(td)
        guard let fi = f["pad"] as? Int, let ti = t["pad"] as? Int else { return }
        let ok: (String, Int, Int) -> Bool = { d, b, i in b >= 1 && b <= self.cfg.banks(d).count && i >= 0 && i < ((self.cfg.banks(d)[b - 1]["pads"] as? [JSON])?.count ?? 0) }
        guard ok(fd, fb, fi), ok(td, tb, ti), !(fd == td && fb == tb && fi == ti) else { return }
        let fk = Config.key(fd, fb, fi), tk = Config.key(td, tb, ti)
        for k in [fk, tk] { audio.stop(k); forget(k) }
        let a = cfg.pad(fb, fi, device: fd), b = cfg.pad(tb, ti, device: td)
        cfg.replacePad(td, tb, ti, a)
        if !copy { cfg.replacePad(fd, fb, fi, (b["type"] as? String ?? "empty") == "empty" ? Config.emptyPad() : b) }
        ledSent.removeAll(); dirty()
        let what = copy ? "Copied" : ((b["type"] as? String ?? "empty") == "empty" ? "Moved" : "Swapped")
        toast("\(what) \(a["name"] as? String ?? "pad") → pad \(ti + 1)")
    }

    /// devices[] for the page.
    func devicesState() -> [JSON] {
        cfg.deviceIds.map { id in
            let p = cfg.profile(id), d = cfg.dev(id), lv = cfg.ledLevels(id)
            return [
                "id": id, "name": cfg.deviceName(id), "profile": d["profile"] as? String ?? "",
                "connected": midi.connected(id), "port": midi.controllerName(id),
                "grid": ["rows": p?.rows ?? 4, "cols": p?.cols ?? 4], "view": p?.view ?? "grid",
                "led": p?.ledType ?? "none", "ring": p?.ring ?? false, "tilt": p?.tiltX != nil || p?.tiltY != nil,
                "banks": p?.bankCount ?? cfg.banks(id).count, "bankMode": p?.bankMode ?? "none",
                "sides": (p?.sides ?? []).map { ["key": $0.key, "label": $0.label] as JSON },
                "learned": p?.learned ?? false, "hwBank": hwBank(id), "viewBank": viewBank(id),
                "barOrder": p?.barOrder ?? [1, 2, 3, 4],
                "palette": cfg.palette(id), "ledLevels": ["off": lv.off, "dim": lv.dim, "bright": lv.bright],
                "outBase": cfg.outBase(id), "missingProfile": p == nil,
                "verified": p?.verified ?? false, "sources": p?.sources ?? [], "profileName": p?.name ?? "", "knobs": p?.controls.count ?? 0,
            ] as JSON
        }
    }

    /// cfg.root with the VIEWED device's banks / sides / legacy controller shim on top (projection rule).
    func projectedConfig() -> JSON {
        var c = cfg.root
        let id = cfg.viewId, d = cfg.dev(id)
        c["banks"] = d["banks"] ?? []
        c["sides"] = d["sides"] ?? [:] as JSON
        c["led"] = cfg.palette(id)
        c["phrase"] = phraseCfg   // v0.6: filled in
        if let p = cfg.profile(id), p.view == "mf3d" {
            var sideNotes: JSON = [:]
            for s in p.sides { sideNotes[s.key] = s.note ?? s.cc ?? 0 }
            c["controller"] = ["notes": p.pads.map { $0?.note ?? $0?.cc ?? 0 }, "bankBars": p.select.map { $0.note ?? $0.cc ?? 0 },
                               "sideNotes": sideNotes, "padChannel": p.pads.compactMap { $0 }.first?.ch ?? 3, "sysChannel": p.select.first?.ch ?? 4,
                               "match": p.match] as JSON
        } else { c.removeValue(forKey: "controller") }
        return c
    }
}

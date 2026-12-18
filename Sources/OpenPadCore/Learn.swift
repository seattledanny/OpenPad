import Foundation

// v0.3: Learn controller. Listen to every MIDI source, probe LEDs, save a user profile.
extension Engine {
    func learnStart() {
        midi.learning = true
        ui?.event(["kind": "learnSources", "sources": midi.learnSources])
        dirty()
    }

    func learnStop() { midi.learning = false; ledSent.removeAll(); dirty() }

    /// Every message while learning (no rate limit; the page dedups).
    func learnMessage(_ source: String, _ m: MIDIMsg) {
        let type = m.kind == .noteOn ? "on" : m.kind == .noteOff ? "off" : "cc"
        ui?.event(["kind": "learn", "source": source, "type": type, "ch": m.channel, "d1": m.d1, "d2": m.d2])
    }

    /// Send one message to the destination named like the source: does it light?
    func learnProbe(_ m: JSON) {
        guard let src = m["source"] as? String, let ch = m["ch"] as? Int, (1...16).contains(ch) else { toast("Probe: pick a source first"); return }
        let msg: MIDIMsg
        if let n = m["note"] as? Int { msg = .on(ch, n & 0x7F, ((m["velocity"] as? Int) ?? 127) & 0x7F) }
        else if let c = m["cc"] as? Int { msg = .cc(ch, c & 0x7F, ((m["value"] as? Int) ?? 127) & 0x7F) }
        else { toast("Probe: note or cc needed"); return }
        if !midi.toPort(named: src, [msg]) { toast("\(src) has no MIDI input to light") }
        log("learn: probe \(msg) → \(src)")
    }

    /// Validate + write ~/Library/Application Support/OpenPad/profiles/<id>.json, reload, optionally add the device.
    func learnSave(_ m: JSON) {
        guard var p = m["profile"] as? JSON else { ui?.event(["kind": "learnError", "text": "No profile to save"]); return }
        if p["schema"] == nil { p["schema"] = 1 }
        let (url, errs) = Profiles.save(p)
        guard let url, let id = p["id"] as? String else {
            ui?.event(["kind": "learnError", "text": errs.first { $0.hasPrefix("Up to") } ?? ("Not saved: " + errs.joined(separator: "; ")), "errors": errs]); return
        }
        cfg.reloadProfiles()
        var added: String?
        if (m["addDevice"] as? Bool) == true {
            if let have = cfg.devices.first(where: { $0["profile"] as? String == id })?["id"] as? String { added = have; cfg.setViewDevice(have) }
            else { added = addDevice(profile: id) }
        }
        refreshDevices()
        ui?.event(["kind": "learnSaved", "ok": true, "id": id, "path": url.path, "device": added ?? NSNull()])
        toast("Saved controller profile \(id)")
    }
}

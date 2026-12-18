import Foundation

/// v0.4: djay Pro 6 OSC. Clock source setting, section actions, drop countdown ring effect.
extension Engine {
    static let clockDefaults: JSON = ["source": "auto", "oscPort": 10000, "oscOffsetMs": 0, "dropFx": false,
                                      "dropFxSections": ["Drop"], "sectionActions": [:] as JSON]
    /// config.clock with every key filled in.
    /// Self-tests (OPENPAD_SIM) default to Link so a djay running on the same Mac can't move their clock.
    var clockCfg: JSON {
        if let c = clockCache { return c }
        var d = Engine.clockDefaults
        if ProcessInfo.processInfo.environment["OPENPAD_SIM"] != nil { d["source"] = "link" }
        let c = d.merging(cfg.root["clock"] as? JSON ?? [:]) { $1 }
        clockCache = c; return c
    }
    func setClockCfg(_ patch: JSON) { var c = clockCfg; c.merge(patch) { $1 }; cfg.set("clock", c); clockCache = nil }

    var oscPort: UInt16 { UInt16(max(1024, min(65535, (clockCfg["oscPort"] as? NSNumber)?.intValue ?? 10000))) }

    /// Wire the clock once (Engine.init).
    func setUpClock() {
        link.onJump = { [weak self] d in self?.clockJumped(d) }
        link.djay.onEvents = { [weak self] evs, live in self?.djayEvents(evs, live: live) }
        applyClockCfg(reopen: true)
    }

    /// Mode, offset, socket open/closed from config.clock.
    func applyClockCfg(reopen: Bool) {
        let c = clockCfg, mode = ["link", "djay", "auto"].contains(c["source"] as? String ?? "") ? c["source"] as! String : "auto"
        link.mode = mode
        link.djay.offsetMs = max(-100, min(100, (c["oscOffsetMs"] as? NSNumber)?.doubleValue ?? 0))
        if mode == "link" { link.djay.close() }
        else if reopen || !link.djay.listening || link.djay.port != oscPort {
            if let err = link.djay.listen(port: oscPort) { toast("djay OSC: \(err)") }
        }
        link.refresh(); dirty()
    }

    /// Page commands for v0.4. Returns true if handled.
    func clockCommand(_ cmd: String, _ m: JSON) -> Bool {
        switch cmd {
        case "clock":
            let s = m["source"] as? String ?? "auto"
            guard ["link", "djay", "auto"].contains(s) else { return true }
            setClockCfg(["source": s]); applyClockCfg(reopen: false)
        case "clockSet":
            var patch = m["patch"] as? JSON ?? [:]
            // Bad types are dropped, never saved.
            if patch["oscPort"] != nil { patch["oscPort"] = (patch["oscPort"] as? NSNumber).map { max(1024, min(65535, $0.intValue)) } }
            if patch["oscOffsetMs"] != nil { patch["oscOffsetMs"] = (patch["oscOffsetMs"] as? NSNumber).map { max(-100, min(100, $0.doubleValue.rounded())) } }
            if patch["dropFx"] != nil { patch["dropFx"] = patch["dropFx"] as? Bool }
            if patch["dropFxSections"] != nil { patch["dropFxSections"] = (patch["dropFxSections"] as? [String]).map { Array($0.prefix(24)) } }
            patch = patch.filter { ["oscPort", "oscOffsetMs", "dropFx", "dropFxSections"].contains($0.key) }
            let portChanged = patch["oscPort"] != nil && (patch["oscPort"] as? Int) != Int(oscPort)
            setClockCfg(patch); applyClockCfg(reopen: portChanged)
        case "sectionAction":
            guard let s = m["section"] as? String, !s.isEmpty else { return true }
            var a = clockCfg["sectionActions"] as? JSON ?? [:]
            if let k = m["pad"] as? String, Config.parse(k) != nil { a[s] = k } else { a.removeValue(forKey: s) }
            setClockCfg(["sectionActions": a]); dirty()
        default: return false
        }
        return true
    }

    /// The engine beat jumped (seek, deck switch, source switch, loop end): loops hand over at the next bar on the new grid.
    func clockJumped(_ d: Double) {
        if abs(d) > 0.05 { audio.resync() }
        dirty()
    }

    /// De-duped deck events (main queue).
    func djayEvents(_ evs: [DjayEvent], live: Int?) {
        var changed = false
        for ev in evs {
            switch ev {
            case .section(let d, let now, _) where d == live:
                changed = true
                guard let now, now != lastSection[d] else { break }
                let first = lastSection[d] == nil
                lastSection[d] = now
                // Only while the live deck plays, and never on the first sighting (connecting mid-Drop doesn't fire the Drop pad).
                if !first, link.djay.deck(d)?.playing == true { sectionChanged(now) }
            case .section(let d, let now, _): lastSection[d] = now; changed = true
            case .track, .playing, .bpm, .loop: changed = true
            default: break
            }
        }
        if changed { dirty() }
    }

    /// Live deck entered a new section: optional pad action + optional ring flash.
    func sectionChanged(_ s: String) {
        midiLog("djay → <b>\(esc(s))</b>")
        let c = clockCfg
        if c["dropFx"] as? Bool == true, (c["dropFxSections"] as? [String] ?? ["Drop"]).contains(s) { flashAt = link.nowMicros }
        guard let key = (c["sectionActions"] as? JSON)?[s] as? String, let (d, b, i) = Config.parse(key), cfg.deviceIds.contains(d) else { return }
        let p = cfg.pad(b, i, device: d)
        guard ["lights", "dj", "sound"].contains(p["type"] as? String ?? "") else { return }
        sectionFired.append((s, key))
        padDown(b, i, device: d, source: "djay \(s)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.padUp(b, i, device: d) }
        let t = "\(s) → \(p["name"] as? String ?? "pad")"   // above the Now strip, not over the pads
        ui?.event(["kind": "toast", "text": t, "pos": "bottom"]); log("toast: \(t)")
    }

    /// Downbeat flash level 0..1 (fades over one beat).
    var flashLevel: Double {
        guard let at = flashAt else { return 0 }
        let beats = Double(link.nowMicros - at) / 1_000_000 * max(20, link.bpm) / 60
        return beats < 0 || beats >= 1 ? 0 : exp(-beats * 3) * (1 - beats)
    }
    /// Engine tick: end the flash, retry a busy OSC port every ~5 s.
    func clockTick(_ n: Int) {
        if let at = flashAt, Double(link.nowMicros - at) / 1_000_000 > 2 { flashAt = nil }
        if n % 30 == 0 { clockCache = nil }   // pick up a config replaced from outside (self-tests, restore)
        if n % 150 == 0, link.mode != "link", !link.djay.listening { link.djay.listen(port: oscPort); dirty() }
    }

    /// Countdown ring effect for idle pads: nil = off now. Beat Pulse style: kick = exp(-f*6).
    /// 4-3 bars out = every beat, 2 bars = every ½ beat, last bar = every ¼ beat, brighter as it nears.
    func dropRingLevel() -> Double? {
        let c = clockCfg
        guard c["dropFx"] as? Bool == true, link.source == "djay", let l = link.djay.liveDeck, let k = link.djay.deck(l), k.playing,
              let next = k.upcoming, (c["dropFxSections"] as? [String] ?? ["Drop"]).contains(next), let tb = link.djay.trackBeat(deck: l) else { return nil }
        let cd = DjayClock.countdown(trackBeat: tb, quantum: cfg.quantum, lastChange: link.djay.lastChange(deck: l))
        guard cd.bars <= 4, cd.bars >= 1 else { return nil }
        let div = cd.bars >= 3 ? 1.0 : cd.bars == 2 ? 2.0 : 4.0
        let x = tb * div, f = x - floor(x)
        let ramp = 0.45 + 0.55 * Double(4 - cd.bars) / 3
        return exp(-f * 6) * ramp
    }

    /// Live deck's smoothed track beat (app snapshots wait on it).
    public var djayTrackBeat: Double? { link.djay.liveDeck.flatMap { link.djay.trackBeat(deck: $0) } }

    /// live.djay.
    func djayLive() -> JSON {
        var j = link.djay.snapshot(mode: link.mode)
        let c = clockCfg, fxOn = c["dropFx"] as? Bool == true, fxS = c["dropFxSections"] as? [String] ?? ["Drop"]
        if var s = j["section"] as? JSON { s["fx"] = fxOn && fxS.contains(s["next"] as? String ?? ""); j["section"] = s }
        j["flash"] = round3(flashLevel)
        j["stale"] = link.djayStale   // source djay but nothing arriving
        return j
    }
}

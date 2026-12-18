import Foundation

// v0.3: LED drivers (mf3d / noteVelocity / none), LED test sweep, Color check (ledShow, setLedColor, setLedLevels).
// Every device's protocol comes from its profile `led` block. Sends only what changed (ledSent cache per device).
extension Engine {
    static let ledTestSeconds = 8.0
    static let ledTestFps = 8.0
    static let ledShowSeconds = 60.0

    /// One LED target: where (hardware msg), what colour velocity, how bright (mf3d brightness velocity), on (noteVelocity).
    struct LedFrame { let msg: Profile.Msg; let vel: Int; let bri: Int; let on: Bool }

    func updateLEDs() {
        if let t = ledTestRun, Date() > t.until { ledTestRun = nil; ledSent[t.device] = nil; dirty() }
        if let s = ledShowRun, Date() > s.until { ledShowEnd() }
        lightsExpire()
        for d in cfg.deviceIds where midi.connected(d) { if let p = cfg.profile(d), p.ledType != "none" { send(d, p, frames(d, p)) } }
    }

    /// Sweep colours: every distinct palette velocity > 0 (ledMap applied), low → high = a rainbow on the MF3D.
    func sweepColors(_ d: String) -> [Int] { Array(Set(cfg.palette(d).values.filter { $0 > 0 })).sorted() }

    func frames(_ d: String, _ p: Profile) -> [LedFrame] {
        let lv = cfg.ledLevels(d), hw = hwBank(d)
        // LED test: moving rainbow across the hardware's current bank, ~8 steps a second.
        if let t = ledTestRun, t.device == d {
            let cols = sweepColors(d), step = Int(Date().timeIntervalSince(t.start) * Engine.ledTestFps)
            guard !cols.isEmpty else { return [] }
            return (0..<p.slots).compactMap { i in p.hwMsg(bank: hw, slot: i).map { LedFrame(msg: $0, vel: cols[(i + step) % cols.count], bri: lv.bright, on: true) } }
        }
        // Color check: exactly these velocities.
        if let s = ledShowRun, s.device == d {
            let bri = lv.off + Int((Double(33 - lv.off) * Double(max(0, min(100, s.bright))) / 100).rounded())
            return (0..<p.slots).compactMap { i in p.hwMsg(bank: hw, slot: i).map {
                LedFrame(msg: $0, vel: i < s.velocities.count ? max(0, min(127, s.velocities[i])) : 0, bri: bri, on: true) } }
        }
        // Normal: loaded = dim, playing/on = bright (or pulse), queued = half-beat blink, stopping = 1/8-beat flicker out.
        let frac = link.position().frac, beat = link.beatNow(), pal = cfg.palette(d), stopping = audio.stopping
        let banks = p.bankMode == "noteOffset" ? Array(1...p.bankCount) : [hw]   // same notes every bank: only the live one
        let white = pal["white"] ?? 0, pulseLo = (lv.dim + lv.bright) / 2
        let ring = dropRingLevel(), flash = flashLevel        // v0.4 drop countdown + downbeat flash (off by default)
        let phr = ring == nil && flash <= 0.04 ? phraseRingFrame(slots: p.slots) : nil   // v0.6 phrase rings (off by default)
        let pic = lightsPicture()                             // v0.9 Lights tab show (nil = none running)
        let keep = (cfg.root["lights"] as? JSON)?["keepPlaying"] as? Bool ?? true
        func lvl(_ x: Double) -> Int { lv.off + Int((Double(lv.bright - lv.off) * max(0, min(1, x))).rounded()) }
        var out: [LedFrame] = []
        for b in banks {
            for i in 0..<p.slots {
                guard let msg = p.hwMsg(bank: b, slot: i) else { continue }
                let pad = cfg.pad(b, i, device: d), key = Config.key(d, b, i)
                let color = pad["color"] as? String ?? "off", type = pad["type"] as? String ?? "empty"
                let off = color == "off" || type == "empty"
                var bri = off ? lv.off : (type == "dj" ? max(lv.off, lv.dim - 1) : lv.dim), on = !off
                if !off {
                    let lit = audio.playing.contains(key) || djToggled.contains(key) || djOn.contains(key) || latched.contains(key)
                    if b == hw, lit {
                        switch pad["anim"] as? String {
                        case "Pulse to beat": bri = pulseLo + Int((Double(lv.bright - pulseLo) * pow(1 - frac, 2)).rounded())
                        case "Breathe": bri = pulseLo + Int((Double(lv.bright - pulseLo) * 0.5 * (1 + cos(beat * .pi))).rounded())
                        default: bri = lv.bright
                        }
                    } else if lit { bri = lv.bright }
                    if audio.queued.contains(key) { let up = frac < 0.5; bri = up ? lv.bright : max(lv.off, lv.dim - 2); on = up }
                    if stopping[key] != nil { let up = Int(floor(beat * 8)) % 2 == 0; bri = up ? lv.bright : lv.off; on = up }
                    if pressed.contains(key) { bri = lv.bright; on = true }
                }
                var vel = off ? white : max(1, pal[color] ?? 0)
                if b == hw {
                    let busy = audio.playing.contains(key) || audio.queued.contains(key) || djToggled.contains(key) || djOn.contains(key)
                        || latched.contains(key) || pressed.contains(key)
                    // White only while the pulse is brighter than the pad's own idle glow: between kicks it shows its colour.
                    if let ring, !busy { let r = lvl(ring); if r > (on ? bri : lv.off) { vel = white; bri = r; on = true } }
                    // v0.6 phrase rings (off by default): idle pads fill up through the phrase, flash on its downbeat. Drop countdown wins.
                    if !busy, let ph = phr?(i) {
                        let r = lvl(ph); if r > (on ? bri : lv.off) { vel = white; bri = r; on = true } }
                    if flash > 0.04 { let r = lvl(flash); if r >= bri || !on { vel = white; bri = max(bri, r); on = true } }   // every ring, busy too
                }
                if let s = sliceLed(d, b, i) {   // v0.5 slice mode wins: slice pads step down in brightness, held pad blinks white
                    vel = s.color == "off" ? white : max(1, pal[s.color] ?? white); bri = s.on ? lvl(s.level) : lv.off; on = s.on
                } else if b == hw, let pic, !(keep && lightsBusy(key)) {   // v0.9 light show (sound first: busy pads stay normal)
                    out.append(lightsFrame(p, slot: i, msg: msg, pic: pic, pal: pal, lv: lv)); continue
                }
                out.append(LedFrame(msg: msg, vel: vel, bri: bri, on: on))
            }
        }
        return out
    }

    /// Driver: turn frames into MIDI for this device's LED type, sending only changes.
    func send(_ d: String, _ p: Profile, _ fs: [LedFrame]) {
        var sent = ledSent[d] ?? [:], msgs: [MIDIMsg] = []
        // v0.9: while a light show runs, at most led.maxPerTick messages a tick, starting at a moving pad so every pad
        // gets its turn. What doesn't fit is sent next tick (ledSent only records what went out).
        let cap = lightsPic != nil ? p.ledMaxPerTick : Int.max
        var order = Array(fs.indices)
        let start = fs.isEmpty ? 0 : (ledRot[d] ?? 0) % fs.count
        if cap < Int.max, !fs.isEmpty { order = Array(order[start...] + order[..<start]) }
        var stoppedAt: Int?
        for (n, f) in order.map({ fs[$0] }).enumerated() {
            if msgs.count + 2 > cap { stoppedAt = (start + n) % fs.count; break }   // next tick goes on from here
            let k = Profile.msgKey(ch: f.msg.ch, note: f.msg.note, cc: f.msg.cc)
            switch p.ledType {
            case "mf3d":
                guard let n = f.msg.note else { continue }   // mf3d rings live on notes
                if let old = sent[k], old == (f.vel, f.bri) { continue }
                if sent[k]?.0 != f.vel { msgs.append(.on(p.colorCh, n, f.vel)) }
                msgs.append(.on(p.brightCh, n, f.bri))
                sent[k] = (f.vel, f.bri)
            case "noteVelocity":
                let v = f.on ? f.vel : p.offVelocity, ch = p.ledCh ?? f.msg.ch
                if sent[k]?.0 == v { continue }
                if let n = f.msg.note { msgs.append(.on(ch, n, v)) } else if let c = f.msg.cc { msgs.append(.cc(ch, c, v)) }
                sent[k] = (v, 0)
            default: break
            }
        }
        ledSent[d] = sent
        if cap < Int.max { ledRot[d] = stoppedAt ?? 0 }
        midi.toDevice(d, msgs)
    }

    // MARK: commands
    func ledTest(_ d: String) {
        guard let p = cfg.profile(d), p.ledType != "none" else { toast("This controller's lights can't be set from the computer"); return }
        guard !sweepColors(d).isEmpty else { toast("No LED colours in this controller's profile"); return }
        guard midi.connected(d) else { toast("\(cfg.deviceName(d)) is not connected"); return }
        ledShowRun = nil
        let now = Date(); ledTestRun = (d, now, now.addingTimeInterval(Engine.ledTestSeconds))
        ledSent[d] = nil; dirty()
        toast("LED test: colour sweep, \(Int(Engine.ledTestSeconds)) s")
    }

    func ledShow(_ d: String, velocities: [Int], bright: Int) {
        guard let p = cfg.profile(d), p.ledType != "none" else { toast("This controller's lights can't be set from the computer"); return }
        ledTestRun = nil
        ledShowRun = (d, velocities, bright, Date().addingTimeInterval(Engine.ledShowSeconds))
        ledSent[d] = nil; dirty()
    }

    /// Back to normal LEDs (also ends a running LED test).
    func ledShowEnd() {
        for d in [ledShowRun?.device, ledTestRun?.device].compactMap({ $0 }) { ledSent[d] = nil }
        ledShowRun = nil; ledTestRun = nil; dirty()
    }
}

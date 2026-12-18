import Foundation
import AVFoundation

// v0.5: HOLD TO SLICE. A tap triggers as always (no delay). Held past holdMs, a sliced pad undoes its press and
// the other pads of that device + bank play its slices. Hooks: padDown / padUp (first line), so every controller works.

/// Engine-side slice state. The lead declares one `var slice = SliceRuntime()` on Engine.
public struct SliceRuntime {
    /// A press on a sliced pad that may become a hold. What the pad was doing BEFORE the press, so the hold can undo the press.
    struct Hold { let work: DispatchWorkItem; let busy: Bool; let stopAt: Int64? }
    /// Slice mode on one device + bank.
    struct Active {
        let device: String, bank: Int, slot: Int, padKey: String, color: String
        let set: SliceSet, marks: [Double], cuts: [AVAudioPCMBuffer]
        let slotMap: [Int: Int]          // slot → slice index (held slot skipped, slots past `count` absent)
        let slots: Int
        var ducked: Bool
    }
    /// The one slice voice ("<padKey>#s").
    struct Voice { let key: String, slice: Int, slot: Int?, at: Int64?, start: Int64, end: Int64, gate: Bool }
    struct Source { let sig: String; let buf: AVAudioPCMBuffer }

    var holds: [String: Hold] = [:]          // pad key → pending hold timer
    var active: Active?
    var voice: Voice?
    var pressedSlices: [String: Int] = [:]   // pad key pressed as a slice pad → slice index (-1 = unused slot); its release is ours
    var cache: [String: Source] = [:]        // pad key → rendered slice source (latest signature only)
    var warming: [String: String] = [:]      // pad key → signature being rendered off main
    /// Onset fractions (0..1 of the kept region) for `by: "hits"`, per pad key. editInfo fills it; nil = grid.
    var onsets: [String: [(at: Double, strength: Double)]] = [:]
    var lastSourceMs: Double?                // last synchronous render time (log + self-check)
    public init() {}
}

extension Engine {
    static let sliceHoldMs = 300.0
    var sliceHoldSeconds: Double {
        let ms = ((cfg.root["slice"] as? JSON)?["holdMs"] as? NSNumber)?.doubleValue ?? Engine.sliceHoldMs
        return max(100, min(1000, ms)) / 1000
    }
    static func voiceKey(_ padKey: String) -> String { padKey + "#s" }

    /// The pad's slice settings (nil = not a sliced sound pad).
    func sliceSet(_ p: JSON) -> SliceSet? {
        guard p["type"] as? String == "sound", let e = p["edit"] as? JSON else { return nil }
        let s = SliceSet(json: e["slices"] as? JSON)
        return s.on ? s : nil
    }

    // MARK: hooks
    /// Called FIRST in padDown. true = handled (skip the normal path).
    func sliceDown(_ dev: String, _ b: Int, _ i: Int) -> Bool {
        let key = Config.key(dev, b, i)
        if let a = slice.active, a.device == dev, a.bank == b {
            ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": true])
            if i == a.slot { sliceEnd(); return true }   // held pad down again = its release was lost (unplug): mode off
            guard let k = a.slotMap[i] else { slice.pressedSlices[key] = -1; return true }   // past `count`: nothing
            slice.pressedSlices[key] = k
            slicePlay(a.padKey, k, a.cuts[k], startOn: a.set.startOn, gate: a.set.mode == "gate", slot: i)
            dirty()
            return true
        }
        // Not a slice pad press. Only sliced sound pads get the hold timer; everything else: untouched, zero cost.
        guard slice.active == nil, slice.holds[key] == nil, let _ = sliceSet(cfg.pad(b, i, device: dev)) else { return false }
        let busy = audio.playing.contains(key) || audio.queued.contains(key)
        let w = DispatchWorkItem { [weak self] in self?.sliceHoldFired(dev, b, i) }
        slice.holds[key] = SliceRuntime.Hold(work: w, busy: busy, stopAt: audio.stopping[key])
        DispatchQueue.main.asyncAfter(deadline: .now() + sliceHoldSeconds, execute: w)
        DispatchQueue.main.async { [weak self] in self?.sliceWarm(dev, b, i) }   // after the normal action
        return false   // the normal action runs right away
    }

    /// Called FIRST in padUp. true = handled (skip the normal path).
    func sliceUp(_ dev: String, _ b: Int, _ i: Int) -> Bool {
        let key = Config.key(dev, b, i)
        if let h = slice.holds.removeValue(forKey: key) { h.work.cancel(); return false }   // a tap
        if let a = slice.active, a.padKey == key {   // held pad released: slice mode off
            sliceEnd()
            pressed.remove(key); pressedType.removeValue(forKey: key)
            ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": false])
            dirty(); return true
        }
        if let k = slice.pressedSlices.removeValue(forKey: key) {
            if let v = slice.voice, v.gate, v.slot == i, v.slice == k, v.key.hasPrefix(dev + "/") {
                audio.stopSoft(v.key, ms: 8); slice.voice = nil
            }
            ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": false])
            dirty(); return true
        }
        return false
    }

    /// Hold time passed with the pad still down: undo the press, then slice mode.
    func sliceHoldFired(_ dev: String, _ b: Int, _ i: Int) {
        let key = Config.key(dev, b, i)
        guard let h = slice.holds.removeValue(forKey: key), slice.active == nil, pressed.contains(key) else { return }
        let p = cfg.pad(b, i, device: dev)
        guard let set = sliceSet(p) else { return }
        // Build everything first: if slicing can't happen, the press stays as it was.
        let marks = Slicer.marks(set, onsets: slice.onsets[key])
        guard let src = sliceSource(dev, b, i, sync: true), case let rs = Slicer.ranges(marks, frames: Int(src.frameLength)), rs.count == set.count else {
            toast("\(p["name"] as? String ?? "Pad"): can't slice this sound"); return }
        let cuts = rs.enumerated().map { Slicer.cut(src, $0.element, reverse: set.reverse.contains($0.offset)) }
        // Undo what the down did, where it still can be undone.
        let lead = audio.latency + 0.04
        if !h.busy {
            if audio.playing.contains(key) || audio.queued.contains(key) { audio.stop(key) }   // queued loop start / one-shot that started
        } else if let old = h.stopAt {
            // The press cancelled a queued stop: queue it again (if its line is still ahead).
            if audio.stopping[key] == nil, audio.playing.contains(key), old > link.nowMicros + Int64(lead * 1_000_000) { audio.stop(key, atMicros: old) }
        } else if audio.stopping[key] != nil {
            audio.cancelStop(key)   // the press queued a stop
        }
        let slots = cfg.profile(dev)?.slots ?? 16
        var map: [Int: Int] = [:], k = 0
        for s in 0..<slots where s != i && k < set.count { map[s] = k; k += 1 }
        let ducked = audio.playing.contains(key)
        if ducked { audio.duck(key, on: true) }
        slice.active = SliceRuntime.Active(device: dev, bank: b, slot: i, padKey: key, color: p["color"] as? String ?? "white",
                                           set: set, marks: marks, cuts: cuts, slotMap: map, slots: slots, ducked: ducked)
        log("slice: mode on \(key), \(set.count) slices (\(set.mode), start \(set.startOn))")
        dirty()
    }

    /// Slice mode off: gate slice stops, ducked loop back, LEDs back. A one-shot slice rings out.
    /// Lead: also call on controller disconnect (the held pad's release never comes).
    func sliceEnd() {
        guard let a = slice.active else { return }
        if let v = slice.voice, v.gate { audio.stopSoft(v.key, ms: 8); slice.voice = nil }
        if a.ducked { audio.duck(a.padKey, on: false) }
        slice.active = nil
        log("slice: mode off \(a.padKey)")
    }

    /// One slice on the pad's voice ("<padKey>#s"); a new slice cuts the last. Quantised to startOn.
    func slicePlay(_ padKey: String, _ k: Int, _ buf: AVAudioPCMBuffer, startOn: String, gate: Bool, slot: Int?) {
        let lead = audio.latency + 0.02
        let at: Int64? = { switch startOn {
            case "Beat": return link.nextBoundary(every: 1, lead: lead).micros
            case "1/8": return link.nextBoundary(every: 0.5, lead: lead).micros
            default: return nil } }()
        let vk = Engine.voiceKey(padKey)
        let vol = Float(((Config.parse(padKey).map { cfg.pad($0.1, $0.2, device: $0.0) })?["volume"] as? NSNumber)?.doubleValue ?? 80) / 100
        guard audio.play(vk, buffer: buf, volume: vol, at: at) else { log("slice: \(vk) slice \(k) couldn't play (audio not running?)"); return }
        let start = at ?? link.nowMicros
        slice.voice = SliceRuntime.Voice(key: vk, slice: k, slot: slot, at: at, start: start,
                                         end: start + Int64(Double(buf.frameLength) / buf.format.sampleRate * 1_000_000), gate: gate)
    }

    // MARK: slice source (cached, warmed off main)
    /// Cache signature: file + edit (minus slices) + tempo (loops only). nil = no file.
    func sliceSig(_ p: JSON) -> (sig: String, url: URL, loop: Bool, bars: Int)? {
        guard let url = cfg.fileURL(p["file"] as? String ?? "") else { return nil }
        let bars = p["loopBars"] as? Int ?? 0
        var e = p["edit"] as? JSON ?? [:]; e.removeValue(forKey: "slices")
        let ej = (try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let tempo = bars > 0 ? String(format: "%.1f/%g", link.bpm, cfg.quantum) : "-"
        return ("\(url.path)|\(bars)|\(tempo)|\(ej)", url, bars > 0, bars)
    }

    /// Kept beats on the clock for a loop: max(1, round((trimEnd − trimStart) · bars · quantum)).
    static func keptBeats(_ e: PadEdit, bars: Int, quantum: Double) -> Double {
        max(1, ((e.trimEnd - e.trimStart) * Double(bars) * quantum).rounded())
    }

    /// The render the slicer cuts from: loops = Render.loopNoChop at the current tempo, one-shots = Render.oneShot. Pure.
    static func sliceRender(_ src: AVAudioPCMBuffer, _ e: PadEdit, loop: Bool, bars: Int, bpm: Double, quantum: Double) -> AVAudioPCMBuffer? {
        loop ? Render.loopNoChop(src, e, beats: keptBeats(e, bars: bars, quantum: quantum), bpm: bpm, quantum: quantum) : Render.oneShot(src, e)
    }

    /// Cached source, or (sync) render it now on main and log the time.
    func sliceSource(_ dev: String, _ b: Int, _ i: Int, sync: Bool) -> AVAudioPCMBuffer? {
        let key = Config.key(dev, b, i), p = cfg.pad(b, i, device: dev)
        guard let s = sliceSig(p) else { return nil }
        if let c = slice.cache[key], c.sig == s.sig { return c.buf }
        guard sync, let src = audio.buffer(s.url) else { return nil }
        let t0 = Date()
        guard let out = Engine.sliceRender(src, PadEdit(json: p["edit"] as? JSON), loop: s.loop, bars: s.bars, bpm: link.bpm, quantum: cfg.quantum) else { return nil }
        let ms = Date().timeIntervalSince(t0) * 1000
        slice.lastSourceMs = ms
        log(String(format: "slice: rendered %@ source on main in %.0f ms (no cache yet)", key, ms))
        slice.cache[key] = SliceRuntime.Source(sig: s.sig, buf: out)
        return out
    }

    /// Render the slice source off main if it isn't cached for the current file / edit / tempo. Lead calls it on load / edit / tempo settle.
    func sliceWarm(_ dev: String, _ b: Int, _ i: Int) {
        let key = Config.key(dev, b, i), p = cfg.pad(b, i, device: dev)
        guard sliceSet(p) != nil, let s = sliceSig(p), slice.cache[key]?.sig != s.sig, slice.warming[key] != s.sig else { return }
        let e = PadEdit(json: p["edit"] as? JSON), bpm = link.bpm, q = cfg.quantum, url = s.url, sig = s.sig
        slice.warming[key] = sig
        audio.renderAsync({ [audio] () -> AVAudioPCMBuffer? in
            guard let src = audio.buffer(url) else { return nil }
            return Engine.sliceRender(src, e, loop: s.loop, bars: s.bars, bpm: bpm, quantum: q)
        }, done: { [weak self] out in
            guard let self else { return }
            if self.slice.warming[key] == sig { self.slice.warming.removeValue(forKey: key) }
            if out == nil { log("slice: warm render failed for \(key) (\(url.lastPathComponent))") }
            if let out, let now = self.sliceSig(self.cfg.pad(b, i, device: dev)), now.sig == sig { self.slice.cache[key] = SliceRuntime.Source(sig: sig, buf: out) }
        })
    }

    /// Warm every sliced pad (all devices). Cheap when all are cached.
    func sliceWarmAll() {
        for (d, b, i, p) in allPads() where sliceSet(p) != nil { sliceWarm(d, b, i) }
        let live = Set(allPads().compactMap { d, b, i, p in sliceSet(p) != nil ? Config.key(d, b, i) : nil })
        for k in slice.cache.keys where !live.contains(k) { slice.cache.removeValue(forKey: k) }
    }

    // MARK: LEDs, live state, commands
    /// LED override while slice mode is on for this device + bank (nil = normal). level 0..1 between off and bright.
    func sliceLed(_ dev: String, _ b: Int, _ i: Int) -> (color: String, level: Double, on: Bool)? {
        guard let a = slice.active, a.device == dev, a.bank == b else { return nil }
        if i == a.slot { let up = Int(floor(link.beatNow() * 2)) % 2 == 0; return ("white", up ? 1 : 0, up) }   // blink on 1/8 notes
        guard let k = a.slotMap[i] else { return ("off", 0, false) }
        let now = link.nowMicros
        if let v = slice.voice, v.key == Engine.voiceKey(a.padKey), v.slice == k, now < v.end {
            if now >= v.start && now < v.start + 60_000 { return ("white", 1, true) }   // hit flash
            return (a.color, 1, true)
        }
        let level = a.set.count > 1 ? 1 - 0.65 * Double(k) / Double(a.set.count - 1) : 1
        return (a.color, level, true)
    }

    /// Live state piece (nil = slice mode off). "slots": one entry per slot, slice index or null (held pad / unused).
    func sliceLive() -> JSON? {
        guard let a = slice.active else { return nil }
        let slots: [Any] = (0..<a.slots).map { s in a.slotMap[s].map { $0 as Any } ?? NSNull() }
        var playing: [Int] = []
        if let v = slice.voice, v.key == Engine.voiceKey(a.padKey), link.nowMicros < v.end { playing.append(v.slice) }
        return ["device": a.device, "bank": a.bank, "pad": a.slot, "count": a.set.count, "slots": slots, "playing": playing]
    }

    /// "slicePlay" {bank, pad, slice} (editor play button, always Now) · "sliceStop". true = handled.
    func sliceCommand(_ cmd: String, _ m: JSON) -> Bool {
        switch cmd {
        case "slicePlay":
            let dev = cfg.id(m["device"] as? String), b = m["bank"] as? Int ?? viewBank(dev), i = m["pad"] as? Int ?? -1, k = m["slice"] as? Int ?? -1
            let p = cfg.pad(b, i, device: dev), key = Config.key(dev, b, i)
            guard let set = sliceSet(p) else { toast("This pad has no slices"); return true }
            guard k >= 0, k < set.count, let src = sliceSource(dev, b, i, sync: true) else { return true }
            let rs = Slicer.ranges(Slicer.marks(set, onsets: slice.onsets[key]), frames: Int(src.frameLength))
            guard k < rs.count else { return true }
            slicePlay(key, k, Slicer.cut(src, rs[k], reverse: set.reverse.contains(k)), startOn: "Now", gate: false, slot: nil)
            dirty(); return true
        case "sliceStop":
            if let v = slice.voice { audio.stopSoft(v.key, ms: 8); slice.voice = nil }
            dirty(); return true
        default: return false
        }
    }
}

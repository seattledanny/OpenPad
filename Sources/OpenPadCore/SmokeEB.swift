import Foundation
import AVFoundation

// v0.5: slicer + hold-to-slice checks. `openpad-test eb` runs it alone; Smoke.run calls runEB(e) after the merge.
extension Smoke {
    /// `openpad-test eb`: own temp Support folder + engine, then the slicer checks.
    public static func runEB() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " \(getpid())", 1)
        let tmp = NSTemporaryDirectory() + "openpad-test-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        print("OpenPad slicer + hold checks \(versionLabel)")
        let e = Engine()
        spin(0.5)
        runEB(e)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    static func runEB(_ e: Engine) {
        runEBUnits()
        runEBEngine(e)
    }

    /// Pure parts: SliceSet, marks, ranges, cut.
    static func runEBUnits() {
        // SliceSet json + validation
        var s = SliceSet(json: ["count": 8, "by": "hits", "mode": "gate", "startOn": "1/8", "reverse": [3, 7, 9, -1], "marks": [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7]])
        check(s.count == 8 && s.by == "hits" && s.mode == "gate" && s.startOn == "1/8" && s.reverse == [3, 7] && s.marks.count == 8 && s.on,
              "SliceSet parses every key (reverse out of range dropped)")
        check(SliceSet(json: s.json) == s, "SliceSet json round-trip")
        check(!SliceSet(json: ["count": 5]).on && !SliceSet(json: nil).on && SliceSet(json: ["count": 15]).count == 15, "count not 4/8/15 → off")
        s = SliceSet(json: ["count": 4, "marks": [0, 0.5, 0.25, 0.75]])
        let bad2 = SliceSet(json: ["count": 4, "marks": [0.1, 0.2, 0.3, 0.4]]), bad3 = SliceSet(json: ["count": 4, "marks": [0, 0.2, 0.4]])
        let bad4 = SliceSet(json: ["count": 4, "marks": [0, 0.2, 0.4, 1.0]])
        check(s.marks.isEmpty && bad2.marks.isEmpty && bad3.marks.isEmpty && bad4.marks.isEmpty, "bad marks dropped (unsorted / not 0 first / wrong count / ≥ 1)")
        let def = SliceSet(json: ["count": 4, "by": "x", "mode": "y", "startOn": "Bar"])
        check(def.by == "grid" && def.mode == "oneshot" && def.startOn == "Now", "bad values → defaults")

        // grid marks
        check(Slicer.gridMarks(count: 4) == [0, 0.25, 0.5, 0.75], "grid 4 = quarters")
        check(Slicer.gridMarks(count: 8) == (0..<8).map { Double($0) / 8 }, "grid 8 = eighths")
        let g15 = Slicer.gridMarks(count: 15)
        check(g15.count == 15 && g15.last == 14.0 / 16 && g15[1] == 1.0 / 16, "grid 15 = 16ths, last slice covers the last two")

        // hit marks
        let on: [(at: Double, strength: Double)] = [(0.5, 0.9), (0.52, 0.95), (0.25, 0.8), (0.75, 0.7), (0.9, 0.2), (0.02, 1.0), (0.3, 0.6)]
        let h4 = Slicer.hitMarks(count: 4, onsets: on)   // gap 1/8: 0.52 (strongest), then 0.5 too close, 0.25, 0.75; 0.02 too close to 0
        check(h4 == [0, 0.25, 0.52, 0.75], "hits 4: strongest, ≥ 1/8 apart, not next to 0 → \(h4)")
        let h8 = Slicer.hitMarks(count: 8, onsets: [(0.5, 1)])
        check(h8.count == 8 && h8.first == 0 && h8.contains(0.5) && zip(h8, h8.dropFirst()).allSatisfy { $0 < $1 } && Set(h8).isSubset(of: Set(Slicer.gridMarks(count: 8) + [0.5])),
              "hits 8 with 1 hit: filled from the grid, sorted → \(h8)")
        let h15 = Slicer.hitMarks(count: 15, onsets: [])
        check(h15.count == 15 && zip(h15, h15.dropFirst()).allSatisfy { $0 < $1 }, "hits 15 with no hits: 15 sorted marks")
        let user = SliceSet(json: ["count": 4, "by": "hits", "marks": [0, 0.1, 0.2, 0.3]])
        check(Slicer.marks(user, onsets: on) == [0, 0.1, 0.2, 0.3], "marks: user's win over hits")
        check(Slicer.marks(SliceSet(json: ["count": 4, "by": "hits"]), onsets: on) == h4, "marks: by hits when onsets given")
        check(Slicer.marks(SliceSet(json: ["count": 4, "by": "hits"]), onsets: nil) == Slicer.gridMarks(count: 4), "marks: hits without onsets → grid")

        // ranges: sample-exact, every frame once
        var cover = true
        for (m, n) in [(g15, 44_101), (Slicer.gridMarks(count: 8), 88_200), (h4, 12_345), ([0, 0.3333333, 0.6666667], 7)] {
            let r = Slicer.ranges(m, frames: n)
            cover = cover && r.count == m.count && r.first?.lowerBound == 0 && r.last?.upperBound == n
                && zip(r, r.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound } && r.map(\.count).reduce(0, +) == n
                && zip(r, m).allSatisfy { $0.lowerBound == Int(($1 * Double(n)).rounded()) }
        }
        check(cover, "ranges: start = round(mark·frames), cover every frame exactly once")

        // cut: exact frames, reverse mirrored (inside the fades)
        let sr = 44_100.0, fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 10_000)!; b.frameLength = 10_000
        for c in 0..<2 { for k in 0..<10_000 { b.floatChannelData![c][k] = Float(k % 997) / 997 - 0.5 + Float(c) * 0.01 } }
        let r = 2_000..<6_000, f = Slicer.cut(b, r, reverse: false), rv = Slicer.cut(b, r, reverse: true)
        let fi = Int(sr * 0.001), fo = Int(sr * 0.003)
        var same = true, mirror = true
        for c in 0..<2 { for k in fi..<(4_000 - fo) {
            if f.floatChannelData![c][k] != b.floatChannelData![c][2_000 + k] { same = false }
            if rv.floatChannelData![c][k] != b.floatChannelData![c][5_999 - k] { mirror = false }
        } }
        check(f.frameLength == 4_000 && rv.frameLength == 4_000, "cut = exact frames (\(f.frameLength))")
        check(same && mirror, "cut copies the range; reverse = mirrored (ignoring the 1/3 ms fades)")
        check(abs(f.floatChannelData![0][0]) < 1e-6 && abs(f.floatChannelData![0][3_999]) < 1e-6, "cut starts and ends at zero (fades)")
        check(b.floatChannelData![0][2_000] == Float(2_000 % 997) / 997 - 0.5, "cut leaves the source untouched")
    }

    /// Engine: hold vs tap, slot map, quantised slice starts, gate, undo, duck, LEDs, live, commands.
    static func runEBEngine(_ e: Engine) {
        let d = "mf3d", loopKey = Config.key(d, 2, 0), shotKey = Config.key(d, 1, 4), clapKey = Config.key(d, 1, 9)
        if !e.audio.engine.isRunning { e.audio.setOutput(uid: "", channels: [1, 2]) }
        check(e.audio.engine.isRunning, "audio engine running")
        e.link.enabled = true
        func down(_ b: Int, _ i: Int) { e.padDown(b, i, device: d) }
        func up(_ b: Int, _ i: Int) { e.padUp(b, i, device: d) }
        func slices(_ b: Int, _ i: Int, _ j: JSON?) { e.cfg.setPad(b, i, ["edit": j.map { ["slices": $0] as JSON } ?? NSNull()], device: d) }
        let hold = e.sliceHoldSeconds + 0.15
        /// Voice start on the beat grid (every 1 = beat, 0.5 = 1/8): next boundary, within ±1 ms.
        func onGrid(_ at: Int64?, every: Double, pressedAt: Int64) -> (ok: Bool, err: Int64) {
            guard let at else { return (false, -1) }
            let bpm = e.link.bpm, beat = e.link.beatNow() + Double(at - e.link.nowMicros) / 1_000_000 * bpm / 60
            let t = (beat / every).rounded() * every, err = abs(e.link.micros(atBeat: t) - at)
            let step = Int64(every * 60 / bpm * 1_000_000) + Int64((e.audio.latency + 0.05) * 1_000_000)
            return (err <= 1_000 && at > pressedAt && at - pressedAt <= step, err)
        }

        // 1. pads without slices: no timer, normal action (zero added latency)
        down(1, 9)
        check(e.slice.holds.isEmpty && e.audio.playing.contains(clapKey), "pad without slices: plays now, no hold timer")
        up(1, 9); e.audio.stop(clapKey)

        // 2. warm the loop's slice source off main
        slices(2, 0, ["count": 8, "mode": "oneshot", "startOn": "Now"])
        e.sliceWarm(d, 2, 0)
        check(e.slice.warming[loopKey] != nil, "warm: render started off main")
        for _ in 0..<100 where e.slice.cache[loopKey] == nil { spin(0.05) }
        check(e.slice.cache[loopKey] != nil && e.slice.warming[loopKey] == nil, "warm: slice source cached")

        // 3. tap = normal (loop count-in), no slice mode
        waitEarlyInBar(e)
        down(2, 0); spin(0.1); up(2, 0); spin(e.sliceHoldSeconds + 0.1)
        check(e.slice.active == nil && e.slice.holds.isEmpty, "tap 100 ms: no slice mode")
        check(e.audio.queued.contains(loopKey) || e.audio.playing.contains(loopKey), "tap: normal action ran (loop counting in)")
        e.audio.stop(loopKey); spin(0.05)

        // 4. hold = slice mode, the queued loop start is undone
        waitEarlyInBar(e)
        down(2, 0)
        check(e.audio.queued.contains(loopKey), "hold: the down's normal action ran right away")
        spin(hold)
        let a = e.slice.active
        check(a?.padKey == loopKey && a?.set.count == 8, "hold \(Int(hold * 1000)) ms → slice mode (8 slices)")
        check(!e.audio.queued.contains(loopKey) && !e.audio.playing.contains(loopKey), "hold: queued loop start undone")
        check(a?.slotMap == Dictionary(uniqueKeysWithValues: (1...8).map { ($0, $0 - 1) }), "slot map: slots 1-8 → slices 0-7, held pad skipped")
        let src = e.slice.cache[loopKey]?.buf
        check(a.map { $0.cuts.map { Int($0.frameLength) }.reduce(0, +) } == src.map { Int($0.frameLength) }, "the 8 cuts add up to the rendered loop, sample-exact")
        // LEDs
        let held = e.sliceLed(d, 2, 0), s0 = e.sliceLed(d, 2, 1), s7 = e.sliceLed(d, 2, 8), unused = e.sliceLed(d, 2, 12)
        check(held?.color == "white", "LED: held pad = white blink (\(held.map { "\($0)" } ?? "nil"))")
        check(s0?.color == "purple" && s0?.level == 1 && s7.map { abs($0.level - 0.35) < 1e-9 } == true, "LED: slice 0 = pad colour 1.0 … last = 0.35")
        check(unused?.on == false && e.sliceLed(d, 1, 1) == nil, "LED: unused slot off; other bank normal (nil)")
        let live = e.sliceLive()
        let lslots = live?["slots"] as? [Any]
        check(live?["count"] as? Int == 8 && live?["pad"] as? Int == 0 && lslots?.count == 16 && lslots?[0] is NSNull && lslots?[1] as? Int == 0,
              "sliceLive: device/bank/pad/count + slots (held = null)")
        // slice press, Now
        let t0 = e.link.nowMicros
        down(2, 3)
        let v = e.slice.voice
        check(v?.key == loopKey + "#s" && v?.slice == 2 && v?.at == nil && (v?.start ?? 0) >= t0, "slice pad 4 → slice 2 on \"\(loopKey)#s\", Now")
        check((e.sliceLive()?["playing"] as? [Int]) == [2], "sliceLive playing = [2]")
        down(2, 12); up(2, 12)
        check(e.slice.voice?.slice == 2, "slot past count does nothing")
        up(2, 3)
        check(e.slice.voice != nil, "one-shot slice keeps playing after release")
        // other bank, same device: normal
        down(1, 9)
        check(e.audio.playing.contains(clapKey), "other bank during slice mode: normal")
        up(1, 9); e.audio.stop(clapKey)
        up(2, 0)
        check(e.slice.active == nil && !e.pressed.contains(loopKey) && e.sliceLed(d, 2, 1) == nil, "held pad released → slice mode off, LEDs back")
        check(e.slice.voice != nil && !e.audio.playing.contains(loopKey), "one-shot slice rings out; loop stays off")
        _ = e.sliceCommand("sliceStop", [:])

        // 5. count 15, gate, Beat
        slices(2, 0, ["count": 15, "mode": "gate", "startOn": "Beat", "reverse": [14]])
        down(2, 0); spin(hold)
        check(e.slice.active?.slotMap.count == 15 && e.slice.active?.slotMap[0] == nil && e.slice.active?.slotMap[15] == 14, "count 15: 15 slots, held pad skipped")
        check(e.slice.lastSourceMs == nil || e.slice.cache[loopKey] != nil, "slice source reused from cache (edit.slices doesn't re-render)")
        var p0 = e.link.nowMicros
        down(2, 6)
        var g = onGrid(e.slice.voice?.at, every: 1, pressedAt: p0)
        check(e.slice.voice?.slice == 5 && g.ok, "startOn Beat: slice starts on the next beat (±\(g.err) µs)")
        up(2, 6)
        check(e.slice.voice == nil && e.slice.pressedSlices.isEmpty, "gate: release stops the slice")
        down(2, 8)
        check(e.slice.voice?.slice == 7 && e.slice.voice?.gate == true, "gate slice playing while held")
        up(2, 0)
        check(e.slice.active == nil && e.slice.voice == nil, "held release → mode off, gate slice stopped")
        up(2, 8)
        check(e.slice.pressedSlices.isEmpty && !e.audio.playing.contains(Config.key(d, 2, 8)), "late slice-pad release consumed (normal path not run)")

        // 6. 1/8
        slices(2, 0, ["count": 4, "startOn": "1/8"])
        down(2, 0); spin(hold)
        p0 = e.link.nowMicros
        down(2, 2)
        g = onGrid(e.slice.voice?.at, every: 0.5, pressedAt: p0)
        check(e.slice.voice?.slice == 1 && g.ok, "startOn 1/8: slice starts on the next 1/8 (±\(g.err) µs)")
        up(2, 2)
        down(2, 0)   // a second down on the held pad = its release was lost (unplug): mode off
        check(e.slice.active == nil, "held pad pressed again (lost release) → slice mode off, never stuck")
        up(2, 0); _ = e.sliceCommand("sliceStop", [:])
        check(!e.pressed.contains(loopKey) && !e.audio.queued.contains(loopKey) && !e.audio.playing.contains(loopKey), "… and its release does nothing more")

        // 7. loop already playing: press queues the stop → hold undoes it, loop ducked, back on release
        down(2, 0); up(2, 0)
        for _ in 0..<120 where !(e.audio.playing.contains(loopKey) && !e.audio.queued.contains(loopKey)) { spin(0.05) }
        check(e.audio.playing.contains(loopKey) && !e.audio.queued.contains(loopKey), "loop playing")
        waitEarlyInBar(e)
        down(2, 0)
        check(e.audio.stopping[loopKey] != nil, "press on the playing loop queues its stop (normal)")
        spin(hold)
        check(e.slice.active != nil && e.audio.stopping[loopKey] == nil && e.audio.playing.contains(loopKey), "hold: queued stop cancelled, loop keeps running")
        check(e.slice.active?.ducked == true, "loop ducked while slice mode is on")
        up(2, 0); spin(0.1)
        check(e.slice.active == nil && e.audio.playing.contains(loopKey) && (e.audio.players[loopKey]?.volume ?? 0) > 0, "release: loop back (volume restored)")
        e.audio.stop(loopKey)

        // 8. one-shot pad: slices Render.oneShot; the started one-shot is stopped; hits from onsets
        slices(1, 4, ["count": 4, "by": "hits"])
        let on: [(at: Double, strength: Double)] = [(0.4, 1), (0.7, 0.5)]
        e.slice.onsets[shotKey] = on
        down(1, 4)
        check(e.audio.playing.contains(shotKey), "one-shot plays on the down")
        spin(hold)
        let sa = e.slice.active
        check(sa?.padKey == shotKey && !e.audio.playing.contains(shotKey), "hold on a one-shot: slice mode, the one-shot stopped")
        check(sa?.marks == Slicer.hitMarks(count: 4, onsets: on), "by hits: marks from the onsets (\(sa?.marks ?? []))")
        let shotFrames = e.cfg.fileURL("samples/laser.wav").flatMap { e.audio.buffer($0) }.map { Int($0.frameLength) }
        check(sa.map { $0.cuts.map { Int($0.frameLength) }.reduce(0, +) } == shotFrames, "one-shot slices cover the whole Render.oneShot buffer")
        up(1, 4)
        check(e.slice.active == nil, "released")

        // 9. commands
        check(e.sliceCommand("slicePlay", ["device": d, "bank": 1, "pad": 4, "slice": 3]) && e.slice.voice?.slice == 3 && e.slice.voice?.key == shotKey + "#s",
              "slicePlay {bank,pad,slice} plays that slice now")
        check(e.sliceCommand("sliceStop", [:]) && e.slice.voice == nil, "sliceStop")
        check(!e.sliceCommand("nope", [:]), "other commands not handled")

        // 10. holdMs config (100...1000)
        e.cfg.set("slice", ["holdMs": 50]); let lo = e.sliceHoldSeconds
        e.cfg.set("slice", ["holdMs": 5000]); let hi = e.sliceHoldSeconds
        e.cfg.set("slice", ["holdMs": 450]); let mid = e.sliceHoldSeconds
        check(lo == 0.1 && hi == 1.0 && mid == 0.45, "slice.holdMs clamps to 100...1000 (\(lo), \(hi), \(mid))")
        e.cfg.set("slice", [:] as JSON)
        slices(2, 0, nil); slices(1, 4, nil)
        e.sliceWarmAll()
        check(e.slice.cache.isEmpty, "sliceWarmAll drops sources of pads that no longer slice")
        e.audio.stopAll()
    }
}

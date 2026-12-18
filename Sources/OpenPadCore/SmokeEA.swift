import Foundation
import AVFoundation

/// v0.5 checks: PadEdit, Chop, Render. Pure DSP on in-memory test signals (no engine, no files).
extension Smoke {
    /// `openpad-test ea`. Also callable from Smoke.run (returns 1 if any edit DSP check failed).
    @discardableResult public static func runEA() -> Int32 {
        let before = fails
        print("── v0.5 (edit DSP) ──")
        let sr = 44100.0

        // ── test signals ──
        func buf(_ n: Int, chs: Int = 2, _ f: (Int, Int) -> Float) -> AVAudioPCMBuffer {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: AVAudioChannelCount(chs))!
            let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
            b.frameLength = AVAudioFrameCount(n)
            for c in 0..<chs { for i in 0..<n { b.floatChannelData![c][i] = f(c, i) } }
            return b
        }
        func sine(_ hz: Double, _ n: Int, amp: Float = 0.5) -> AVAudioPCMBuffer {
            buf(n) { _, i in amp * Float(sin(2 * .pi * hz * Double(i) / sr)) }
        }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: seed >> 11) % 2_000_000) / 2_000_000 - 0.5 }
        func ch(_ b: AVAudioPCMBuffer, _ c: Int = 0) -> UnsafeMutablePointer<Float> { b.floatChannelData![c] }
        func same(_ a: AVAudioPCMBuffer, _ b: AVAudioPCMBuffer) -> Bool {
            guard a.frameLength == b.frameLength, a.format.channelCount == b.format.channelCount else { return false }
            for c in 0..<Int(a.format.channelCount) where memcmp(ch(a, c), ch(b, c), Int(a.frameLength) * 4) != 0 { return false }
            return true
        }
        func copyOf(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer { buf(Int(b.frameLength), chs: Int(b.format.channelCount)) { c, i in b.floatChannelData![c][i] } }
        /// Frequency from rising zero crossings (linear interpolated) over [a, z).
        func freq(_ b: AVAudioPCMBuffer, _ a: Int, _ z: Int) -> Double {
            let x = ch(b); var first = -1.0, last = -1.0, count = 0
            for i in max(1, a)..<min(z, Int(b.frameLength)) where x[i - 1] < 0 && x[i] >= 0 {
                let t = Double(i - 1) + Double(-x[i - 1] / (x[i] - x[i - 1]))
                if first < 0 { first = t } else { count += 1 }; last = t
            }
            return count > 0 ? Double(count) * sr / (last - first) : 0
        }
        /// Pitch by autocorrelation over 4096 frames at `at` (60…1000 Hz, parabolic peak). Robust on harmonic-rich tones.
        func f0(_ b: AVAudioPCMBuffer, at: Int) -> Double {
            let x = ch(b), w = 4096, lo = Int(sr / 1000), hi = Int(sr / 60)
            guard at + w + hi <= Int(b.frameLength) else { return 0 }
            func r(_ lag: Int) -> Double { var s = 0.0; for i in at..<at + w { s += Double(x[i] * x[i + lag]) }; return s }
            let rs = (lo - 1...hi + 1).map { r($0) }
            let best = rs.max()!
            // first lag whose correlation is within 10% of the best = the fundamental (avoids octave-down picks)
            var k = 1; while k < rs.count - 1 && !(rs[k] >= 0.9 * best && rs[k] >= rs[k - 1] && rs[k] >= rs[k + 1]) { k += 1 }
            let a = rs[k - 1], m = rs[k], c = rs[k + 1], den = a - 2 * m + c
            let lag = Double(lo - 1 + k) + (den != 0 ? 0.5 * (a - c) / den : 0)
            return sr / lag
        }
        func rms(_ b: AVAudioPCMBuffer, _ a: Int, _ z: Int, c: Int = 0) -> Double {
            let x = ch(b, c); var s = 0.0; for i in a..<z { s += Double(x[i] * x[i]) }; return (s / Double(max(1, z - a))).squareRoot()
        }

        // ── 1. PadEdit defaults, clamps, json ──
        let d = PadEdit()
        check(d.isOriginal && d.json.isEmpty && !d.screwOn && d.semitones == 0 && d.timeFactor == 1 && PadEdit(json: nil) == d && PadEdit(json: [:]) == d,
              "PadEdit: defaults = original, empty json, 0 semitones, timeFactor 1")
        let wild: JSON = ["key": 40, "screw": 10, "trimStart": -1, "trimEnd": 3, "fadeIn": 9999, "fadeOut": -5, "gain": 99,
                          "chopPattern": "nope", "slices": ["count": 8]]
        let w = PadEdit(json: wild)
        check(w.key == 12 && w.screw == 60 && w.trimStart == 0 && w.trimEnd == 1 && w.fadeIn == 2000 && w.fadeOut == 0 && w.gain == 12 && w.chopPattern == "stutter",
              "PadEdit: clamps key 12, screw 60, trim 0..1, fades 0..2000, gain +12, unknown pattern → stutter")
        let lo = PadEdit(json: ["key": -40, "screw": 200, "gain": -99])
        check(lo.key == -12 && lo.screw == 100 && lo.gain == -24 && !lo.screwOn, "PadEdit: clamps key -12, screw 100 (off), gain -24")
        let bad = PadEdit(json: ["key": "5", "formant": 1, "chop": "yes", "reverse": NSNull(), "screw": true, "gain": Double.nan, "trimStart": 0.6, "trimEnd": 0.4])
        check(bad == d, "PadEdit: bad types / NaN / trimEnd ≤ trimStart → defaults")
        let swiftBool = PadEdit(json: ["formant": true, "key": 3.4])
        check(swiftBool.formant && swiftBool.key == 3, "PadEdit: Bool accepted for flags, 3.4 semitones rounds to 3")
        let full = PadEdit(json: ["key": -7, "formant": true, "screw": 75, "chop": true, "chopPattern": "skip", "reverse": true,
                                  "trimStart": 0.25, "trimEnd": 0.75, "fadeIn": 10, "fadeOut": 20, "gain": -3.5])
        var rt = false
        if let data = try? JSONSerialization.data(withJSONObject: full.json), let back = try? JSONSerialization.jsonObject(with: data) as? JSON {
            rt = PadEdit(json: back) == full && back.count == 11
        }
        check(rt, "PadEdit: json round-trips through JSONSerialization (all 11 keys)")
        var one = PadEdit(); one.gain = -6
        check(one.json.count == 1 && (one.json["gain"] as? Double) == -6 && !one.isOriginal, "PadEdit: json holds only the non-default keys")
        var s75 = PadEdit(); s75.screw = 75; s75.key = 2
        check(s75.screwOn && s75.timeFactor == 2 && abs(s75.semitones - (2 + 12 * log2(0.75))) < 1e-9 && abs(12 * log2(0.75) + 4.98) < 0.01,
              "PadEdit: screw 75 → on, timeFactor 2, semitones = key + 12·log2(0.75) (−4.98)")
        let ip = PadEdit(json: ["screwIt": 1, "screw": 100, "key": 0])
        check(ip.isOriginal && ip.json.isEmpty, "PadEdit: explicit defaults + unknown keys → still original")

        // ── 2. untouched pad = bit-identical ──
        let bpm0 = 120.0, beats0 = 8.0
        let n0 = Int((beats0 * 60 / bpm0 * sr).rounded())
        let noise = buf(n0) { c, i in rnd() * (c == 0 ? 0.8 : 0.6) }
        let noiseCopy = copyOf(noise)
        if let l = Render.loop(noise, d, beats: beats0, bpm: bpm0, quantum: 4) {
            check(l !== noise && same(l, noise), "Render.loop: original pad at its own tempo = bit-identical copy (\(n0) frames)")
        } else { check(false, "Render.loop original returned nil") }
        check(Render.oneShot(noise, d) === noise, "Render.oneShot: original pad returns the buffer as-is")
        if let near = Render.loop(noise, d, beats: beats0, bpm: 120.03, quantum: 4) {   // ratio ≈ 0.99975 → copy path, padded/trimmed
            let k = Int(near.frameLength)
            check(k == Int((beats0 * 60 / 120.03 * sr).rounded()) && memcmp(ch(near), ch(noise), k * 4) == 0, "Render.loop: ratio ≈ 1 → copy path (exact length, same samples)")
        } else { check(false, "near-tempo loop nil") }

        // ── 3. exact frame counts: 3 tempos × key ±7 × screw ──
        let src4 = buf(Int(16 * 60 / 120.0 * sr)) { c, i in 0.4 * Float(sin(2 * .pi * 220 * Double(i) / sr)) + 0.2 * rnd() }
        var exact = 0, total = 0, doubled = true
        for bpm in [97.3, 124.0, 140.5] {
            for k in [-7, 0, 7] {
                for sc in [100, 75] {
                    var e = PadEdit(); e.key = k; e.screw = sc
                    let want = Int((16 * e.timeFactor * 60 / bpm * sr).rounded())
                    let got = Render.loop(src4, e, beats: 16, bpm: bpm, quantum: 4).map { Int($0.frameLength) }
                    total += 1; if got == want { exact += 1 }
                    if sc == 75, let g = got { let plain = Int((16 * 60 / bpm * sr).rounded()); if abs(g - 2 * plain) > 1 { doubled = false } }
                }
            }
        }
        check(exact == total, "Render.loop: exact frames at 97.3/124/140.5 BPM × key −7/0/+7 × screw off/75 (\(exact)/\(total))")
        check(doubled, "Render.loop: screw doubles the frames (half-time lock, ±1 frame rounding)")
        var ch3 = PadEdit(); ch3.chop = true; ch3.key = 3
        check(Render.loop(src4, ch3, beats: 6, bpm: 128, quantum: 4).map { Int($0.frameLength) } == Int((6 * 60 / 128.0 * sr).rounded()),
              "Render.loop: chopped 1.5-bar loop keeps the exact length")
        check(Render.loop(src4, d, beats: 0, bpm: 120, quantum: 4) == nil && Render.loop(src4, d, beats: 4, bpm: 0, quantum: 4) == nil,
              "Render.loop: 0 beats / 0 BPM → nil (no crash)")
        check(Render.loop(src4, d, beats: 16, bpm: 1e-9, quantum: 4) == nil && Render.loop(src4, d, beats: .infinity, bpm: 120, quantum: 4) == nil
              && Render.stretch(src4, toFrames: Int.max / 2, semitones: 0, formant: false) == nil,
              "Render: absurd length (tiny BPM, ∞ beats, huge frames) → nil, no overflow trap")

        // ── 4. prepare: reverse, trim, gain, fades; src untouched ──
        let ramp = buf(1000) { c, i in Float(i) / 1000 + Float(c) }
        let ramp0 = copyOf(ramp)
        var rv = PadEdit(); rv.reverse = true
        let r = Render.prepare(ramp, rv)
        var revOK = r !== ramp && r.frameLength == 1000
        for c in 0..<2 { for i in 0..<1000 where ch(r, c)[i] != ch(ramp, c)[999 - i] { revOK = false } }
        check(revOK, "Render.prepare: reverse = sample-exact mirror, both channels")
        var tr = PadEdit(); tr.trimStart = 0.25; tr.trimEnd = 0.75
        let t = Render.prepare(ramp, tr)
        var trimOK = t.frameLength == 500
        for i in 0..<500 where ch(t)[i] != ch(ramp)[250 + i] { trimOK = false }
        check(trimOK, "Render.prepare: trim 0.25…0.75 = frames 250..<750 exactly")
        var tvr = tr; tvr.reverse = true
        let tv = Render.prepare(ramp, tvr)
        check(tv.frameLength == 500 && ch(tv)[0] == ch(ramp)[749] && ch(tv)[499] == ch(ramp)[250], "Render.prepare: trim then reverse (plays 749 → 250)")
        let dc = buf(44100) { _, _ in 0.5 }
        var gn = PadEdit(); gn.gain = -6.0206
        let g = Render.prepare(dc, gn)
        check(abs(ch(g)[123] - 0.25) < 1e-4 && abs(ch(g, 1)[40000] - 0.25) < 1e-4, "Render.prepare: gain −6.02 dB halves the level")
        var fd = PadEdit(); fd.fadeIn = 10; fd.fadeOut = 100
        let f = Render.prepare(dc, fd)
        let fin = 441, fout = 4410, x = ch(f)
        check(x[0] == 0 && abs(x[fin / 2] - 0.25) < 0.01 && x[fin] == 0.5 && x[22050] == 0.5, "Render.prepare: 10 ms fade-in ramps 0 → full over 441 frames")
        check(x[44099] == 0 && abs(x[44100 - fout / 2] - 0.25) < 0.01 && x[44100 - fout - 1] == 0.5, "Render.prepare: 100 ms fade-out ramps full → 0 at the end")
        check(same(ramp, ramp0) && same(dc, buf(44100) { _, _ in 0.5 }) && same(noise, noiseCopy), "Render.prepare / loop: source buffers untouched")
        check(Render.prepare(ramp, d) !== ramp && same(Render.prepare(ramp, d), ramp), "Render.prepare: no edits → equal copy, new instance")

        // ── 5. pitch ──
        let a220 = sine(220, Int(2 * sr))
        var up = PadEdit(); up.key = 12
        if let p = Render.oneShot(a220, up) {
            let hz = freq(p, 8820, 79380)
            check(p.frameLength == a220.frameLength && abs(hz - 440) / 440 < 0.03, "Render.oneShot key +12: 220 Hz → \(String(format: "%.1f", hz)) Hz, same length")
        } else { check(false, "oneShot key +12 nil") }
        // loop with key +12 at a new tempo still lands on 440
        var up2 = PadEdit(); up2.key = 12
        if let p = Render.loop(a220, up2, beats: 4, bpm: 100, quantum: 4) {   // 2 s → 2.4 s
            let hz = freq(p, 8820, Int(p.frameLength) - 8820)
            check(abs(hz - 440) / 440 < 0.03, "Render.loop key +12 + stretch 2 → 2.4 s: \(String(format: "%.1f", hz)) Hz")
        } else { check(false, "loop key +12 nil") }
        if let p = Render.stretch(a220, toFrames: Int(a220.frameLength), semitones: -7, formant: false) {
            let hz = freq(p, 8820, 79380), want = 220 * pow(2, -7.0 / 12)
            check(abs(hz - want) / want < 0.03, "Render.stretch −7 semitones: \(String(format: "%.1f", hz)) Hz (want \(String(format: "%.1f", want)))")
        } else { check(false, "stretch −7 nil") }
        // formant flag: accepted, exact length, changes the result on a harmonic-rich tone
        let saw = buf(Int(2 * sr)) { _, i in
            var v: Float = 0; for h in 1...20 { v += Float(sin(2 * .pi * 150 * Double(h * i) / sr)) / Float(h) }; return 0.25 * v }
        let fOn = Render.stretch(saw, toFrames: Int(saw.frameLength), semitones: 5, formant: true)
        let fOff = Render.stretch(saw, toFrames: Int(saw.frameLength), semitones: 5, formant: false)
        if let fOn, let fOff {
            let hzOn = f0(fOn, at: 30000), hzOff = f0(fOff, at: 30000), want = 150 * pow(2, 5.0 / 12)
            check(fOn.frameLength == saw.frameLength && !same(fOn, fOff) && abs(hzOn - want) / want < 0.03 && abs(hzOff - want) / want < 0.03,
                  "Render.stretch formant on/off: both exact length + pitched to \(String(format: "%.0f", want)) Hz (\(String(format: "%.0f/%.0f", hzOn, hzOff))), outputs differ")
        } else { check(false, "formant stretch nil") }
        // one-shot screw = tape: length n/s, pitch × s
        var sc = PadEdit(); sc.screw = 75
        if let p = Render.oneShot(a220, sc) {
            let hz = freq(p, 8820, Int(p.frameLength) - 8820)
            check(Int(p.frameLength) == Int((Double(a220.frameLength) / 0.75).rounded()) && abs(hz - 165) / 165 < 0.01,
                  "Render.oneShot screw 75%: length n/0.75 = \(p.frameLength), 220 → \(String(format: "%.1f", hz)) Hz (tape)")
        } else { check(false, "oneShot screw nil") }
        // loop with screw: pitch = 220 · 0.75, time locked to 2×
        if let p = Render.loop(a220, sc, beats: 4, bpm: 120, quantum: 4) {
            let hz = freq(p, 8820, Int(p.frameLength) - 8820)
            check(Int(p.frameLength) == Int(4 * 2 * 0.5 * sr) && abs(hz - 165) / 165 < 0.03, "Render.loop screw 75%: 2× length, 220 → \(String(format: "%.1f", hz)) Hz")
        } else { check(false, "loop screw nil") }

        // ── 6. Chop ──
        // ramp per step: every 1/8 step has its own DC level so step copies are easy to see
        let bars = 2, barN = 8000, stepN = barN / 8
        let steps = buf(bars * barN) { _, i in Float(i / stepN + 1) / 100 }   // step g → level (g+1)/100
        let steps0 = copyOf(steps)
        for (id, _, pat) in Chop.presets {
            let o = Chop.apply(steps, bars: bars, pattern: id)
            var ok = o.frameLength == steps.frameLength
            let fade = Int((0.002 * sr).rounded())
            for bar in 0..<bars { for j in 0..<8 {
                let lo = bar * barN + j * stepN, mid = lo + stepN / 2
                let c = Array(pat)[j]
                if c == "-" {
                    for i in lo..<lo + stepN where ch(o)[i] != 0 || ch(o, 1)[i] != 0 { ok = false }
                } else {
                    let want = Float(bar * 8 + c.wholeNumberValue! + 1) / 100
                    for i in lo + fade..<lo + stepN - fade where ch(o)[i] != want { ok = false }   // body exact
                    if ch(o)[mid] != want { ok = false }
                    for i in lo..<lo + stepN where abs(ch(o)[i]) > want + 1e-6 { ok = false }   // fades only ever lower
                }
            } }
            check(ok, "Chop \(id) \"\(pat)\": length kept, '-' = silence, step k = source step of the same bar (2 ms edges)")
        }
        // seams: a jump gets a 2 ms fade, a continuous step does not
        let st = Chop.apply(steps, bars: bars, pattern: "stutter")   // 0 1 2 2 4 5 6 6
        let f88 = Int((0.002 * sr).rounded())
        check(ch(st)[stepN] == Float(2) / 100 && ch(st)[stepN - 1] == Float(1) / 100, "Chop: continuous seam (step 0 → 1) has no fade")
        check(ch(st)[3 * stepN] == 0 && ch(st)[3 * stepN - 1] == 0 && abs(ch(st)[3 * stepN + f88 / 2] - 0.015) < 0.001,
              "Chop: jump seam (step 2 → 2 again) fades out and back in over 2 ms")
        check(same(steps, steps0), "Chop.apply: source untouched")
        let sk = Chop.apply(steps, bars: bars, pattern: "skip")
        check(rms(sk, 2 * stepN, 3 * stepN) == 0 && rms(sk, 5 * stepN, 6 * stepN) == 0 && rms(sk, barN + 2 * stepN, barN + 3 * stepN) == 0,
              "Chop skip: silent steps 3 and 6 in every bar")
        // chop inside Render.loop: on vs off differ, same length
        var cp = PadEdit(); cp.chop = true; cp.chopPattern = "quarter"
        if let a = Render.loop(src4, cp, beats: 16, bpm: 124, quantum: 4), let b = Render.loop(src4, d, beats: 16, bpm: 124, quantum: 4),
           let nc = Render.loopNoChop(src4, cp, beats: 16, bpm: 124, quantum: 4) {
            let barF = 4 * 60 / 124.0 * sr
            let s2 = Int((barF / 8 * 2).rounded()), s3 = Int((barF / 8 * 3).rounded())
            // "01014545": step 2 = source step 0 of the same bar (body compare, fades excluded)
            var body = true
            for i in (s2 + 100)..<(s3 - 100) where ch(a)[i] != ch(nc)[i - s2] { body = false }
            check(a.frameLength == b.frameLength && !same(a, b) && same(nc, b), "Render.loop chop on: same length as off, audio differs, loopNoChop = unchopped loop")
            check(body, "Render.loop chop quarter: step 2 = step 0 of the clock bar (sample compare)")
        } else { check(false, "chop loop nil") }

        // ── 7. timings (4 bars, stereo, 44.1 kHz, 120 → 124 BPM) ──
        let bar4 = buf(Int(16 * 60 / 120.0 * sr)) { c, i in
            let beat = i % 22050
            let kick: Float = beat < 3000 ? Float(sin(2 * .pi * 60 * Double(beat) / sr)) * Float(1 - Double(beat) / 3000) : 0
            return 0.5 * kick + 0.2 * Float(sin(2 * .pi * (c == 0 ? 330 : 440) * Double(i) / sr)) + 0.05 * rnd()
        }
        func timed(_ what: String, _ e: PadEdit) {
            let t0 = Date()
            let out = Render.loop(bar4, e, beats: 16, bpm: 124, quantum: 4)
            let ms = Date().timeIntervalSince(t0) * 1000
            let want = Int((16 * e.timeFactor * 60 / 124 * sr).rounded())
            check(out.map { Int($0.frameLength) } == want && ms < 5000, String(format: "timing: 4-bar loop %@ → %d frames in %.0f ms (< 5 s)", what, want, ms))
        }
        var k3 = PadEdit(); k3.key = 3
        timed("key +3 (120→124)", k3)
        var sw = PadEdit(); sw.screw = 75
        timed("screw 75% (120→124, 8 bars)", sw)
        var it = PadEdit(); it.screw = 75; it.chop = true; it.chopPattern = "stutter"
        timed("Screw-it preset (screw 75 + stutter chop)", it)
        var k3f = k3; k3f.formant = true
        timed("key +3 formant", k3f)
        // thread safety smoke: 4 renders at once off the main thread
        let group = DispatchGroup(); var okCount = 0; let lk = NSLock()
        for i in 0..<4 {
            DispatchQueue.global().async(group: group) {
                var e = PadEdit(); e.key = i - 2; e.screw = i % 2 == 0 ? 80 : 100
                let o = Render.loop(src4, e, beats: 16, bpm: 125, quantum: 4)
                if o?.frameLength == AVAudioFrameCount((16 * e.timeFactor * 60 / 125 * sr).rounded()) { lk.lock(); okCount += 1; lk.unlock() }
            }
        }
        group.wait()
        check(okCount == 4, "Render: 4 parallel renders off main all exact (\(okCount)/4)")

        let n = fails - before
        print(n == 0 ? "Edit DSP: ALL PASS" : "Edit DSP: \(n) FAILED")
        return n == 0 ? 0 : 1
    }
}

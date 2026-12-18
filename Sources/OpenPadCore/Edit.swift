import Foundation
import AVFoundation
import CRubberBand

// v0.5 loop editor: the pad's non-destructive edit + the pure DSP that renders it.
// Nothing here touches Engine/Audio state or writes a file. Every function is safe off the main thread.

/// The pad's `edit`. Missing key = default = original.
public struct PadEdit: Equatable {
    public var key = 0, formant = false, screw = 100, chop = false, chopPattern = "stutter", reverse = false
    public var trimStart = 0.0, trimEnd = 1.0, fadeIn = 0.0, fadeOut = 0.0, gain = 0.0
    public init() {}

    /// Clamps every value to its range; a bad type (or NaN) falls back to the default. "slices" belongs to the slicer, ignored here.
    public init(json: JSON?) {
        guard let j = json else { return }
        func num(_ k: String) -> Double? {
            guard let v = j[k], !PadEdit.isBool(v) else { return nil }
            let d: Double? = (v as? NSNumber)?.doubleValue ?? (v as? Double) ?? (v as? Int).map(Double.init)
            guard let d, d.isFinite else { return nil }
            return d
        }
        func flag(_ k: String) -> Bool? {
            guard let v = j[k], PadEdit.isBool(v) else { return nil }
            return (v as? Bool) ?? (v as? NSNumber)?.boolValue
        }
        func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, x)) }
        if let k = num("key") { key = Int(clamp(k.rounded(), -12, 12)) }
        if let f = flag("formant") { formant = f }
        if let s = num("screw") { screw = Int(clamp(s.rounded(), 60, 100)) }
        if let c = flag("chop") { chop = c }
        if let p = j["chopPattern"] as? String, Chop.presets.contains(where: { $0.id == p }) { chopPattern = p }
        if let r = flag("reverse") { reverse = r }
        if let s = num("trimStart") { trimStart = clamp(s, 0, 1) }
        if let e = num("trimEnd") { trimEnd = clamp(e, 0, 1) }
        if trimEnd <= trimStart { trimStart = 0; trimEnd = 1 }   // impossible region → keep the whole file
        if let f = num("fadeIn") { fadeIn = clamp(f, 0, 2000) }
        if let f = num("fadeOut") { fadeOut = clamp(f, 0, 2000) }
        if let g = num("gain") { gain = clamp(g, -24, 12) }
    }

    /// Only the keys that differ from the default (an untouched pad has an empty edit → the lead drops it).
    public var json: JSON {
        let d = PadEdit()
        var j: JSON = [:]
        if key != d.key { j["key"] = key }
        if formant != d.formant { j["formant"] = formant }
        if screw != d.screw { j["screw"] = screw }
        if chop != d.chop { j["chop"] = chop }
        if chopPattern != d.chopPattern { j["chopPattern"] = chopPattern }
        if reverse != d.reverse { j["reverse"] = reverse }
        if trimStart != d.trimStart { j["trimStart"] = trimStart }
        if trimEnd != d.trimEnd { j["trimEnd"] = trimEnd }
        if fadeIn != d.fadeIn { j["fadeIn"] = fadeIn }
        if fadeOut != d.fadeOut { j["fadeOut"] = fadeOut }
        if gain != d.gain { j["gain"] = gain }
        return j
    }

    public var isOriginal: Bool { self == PadEdit() }
    public var screwOn: Bool { screw < 100 }
    /// Total pitch in semitones: key + tape drop 12·log2(screw/100) when screw is on.
    public var semitones: Double { Double(key) + (screwOn ? 12 * log2(Double(screw) / 100) : 0) }
    /// Loop length multiplier on the clock: 2 when screw is on (half-time lock), else 1.
    public var timeFactor: Double { screwOn ? 2 : 1 }
    /// Prepare (trim/reverse/gain/fades) has something to do.
    var preparesAnything: Bool { trimStart != 0 || trimEnd != 1 || reverse || gain != 0 || fadeIn > 0 || fadeOut > 0 }

    /// JSON true/false (NSNumber backed by CFBoolean, or a Swift Bool), as opposed to a number.
    static func isBool(_ v: Any) -> Bool {
        if v is Bool, !(v is Int), !(v is Double) { return true }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }
        return false
    }
}

public enum Chop {
    /// 8 steps per bar. Char per step: "0"..."7" = play that 1/8 of the CURRENT bar, "-" = silence. Repeats every bar.
    public static let presets: [(id: String, name: String, steps: String)] = [
        ("stutter", "Stutter", "01224566"),
        ("skip",    "Skip",    "01-34-67"),
        ("quarter", "Repeat 1/4", "01014545"),
    ]
    static let fadeSec = 0.002

    /// Apply to a buffer that is exactly `bars` bars long (frame 0 = bar start). 2 ms fades at the step edges. Pure.
    public static func apply(_ b: AVAudioPCMBuffer, bars: Int, pattern: String) -> AVAudioPCMBuffer {
        apply(b, barFrames: Double(b.frameLength) / Double(max(1, bars)), pattern: pattern)
    }

    /// Pattern from a preset id, or the steps string itself (8 chars of 0-7 / "-"). nil = not usable.
    static func steps(_ pattern: String) -> [Int?]? {
        let s = presets.first(where: { $0.id == pattern })?.steps ?? pattern
        let a = s.map { ch -> Int?? in ch == "-" ? .some(nil) : (ch.wholeNumberValue.flatMap { (0...7).contains($0) ? .some($0) : nil }) }
        guard a.count == 8, a.allSatisfy({ $0 != nil }) else { return nil }
        return a.map { $0! }
    }

    /// Bar length in (possibly fractional) frames; a partial last bar is chopped too (steps past the end = silence).
    /// Fades go only where the audio jumps (a step that just continues the source has no seam to hide).
    static func apply(_ b: AVAudioPCMBuffer, barFrames: Double, pattern: String) -> AVAudioPCMBuffer {
        let n = Int(b.frameLength), chs = Int(b.format.channelCount)
        guard let st = steps(pattern), barFrames >= 8, n > 0, let src = b.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(n)), let dst = out.floatChannelData
        else { return Render.copy(b) ?? b }
        out.frameLength = AVAudioFrameCount(n)
        let step = barFrames / 8
        func edge(_ g: Int) -> Int { min(n, Int((Double(g / 8) * barFrames + Double(g % 8) * step).rounded())) }
        // segments: (dst range, source global step or nil)
        var segs: [(lo: Int, hi: Int, srcStep: Int?)] = []
        var g = 0
        while edge(g) < n {
            let lo = edge(g), hi = edge(g + 1)
            segs.append((lo, hi, st[g % 8].map { (g / 8) * 8 + $0 }))
            g += 1
        }
        for s in segs {
            let len = s.hi - s.lo
            for c in 0..<chs {
                let d = dst[c] + s.lo
                guard let ss = s.srcStep else { d.update(repeating: 0, count: len); continue }
                let from = edge(ss), avail = max(0, min(len, n - from))
                if avail > 0 { d.update(from: src[c] + from, count: avail) }
                if avail < len { (d + avail).update(repeating: 0, count: len - avail) }
            }
        }
        // A seam needs a fade unless the next segment just continues the source (identity steps, or the loop wrap of an untouched end/start).
        let fade = max(1, Int((fadeSec * b.format.sampleRate).rounded()))
        let last = segs.count - 1
        func smooth(_ k: Int) -> Bool {   // seam between segment k-1 and k (k = 0 → the loop wrap)
            let cur = segs[k].srcStep, prev = segs[k == 0 ? last : k - 1].srcStep
            guard let cur, let prev else { return false }
            return k == 0 ? (cur == 0 && prev == last) : cur == prev + 1
        }
        for (k, s) in segs.enumerated() where s.srcStep != nil {
            let len = s.hi - s.lo, f = min(fade, len / 2)
            guard f > 0 else { continue }
            let fadeInHere = !smooth(k), fadeOutHere = !smooth(k == last ? 0 : k + 1)
            for c in 0..<chs {
                let d = dst[c] + s.lo
                if fadeInHere { for i in 0..<f { d[i] *= Float(i) / Float(f) } }
                if fadeOutHere { for i in 0..<f { d[len - 1 - i] *= Float(i) / Float(f) } }
            }
        }
        return out
    }
}

public enum Render {
    /// A fresh deep copy (standard float format). nil = not float PCM.
    static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let n = Int(b.frameLength)
        guard let s = b.floatChannelData, let o = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(max(1, n))),
              let d = o.floatChannelData else { return nil }
        o.frameLength = AVAudioFrameCount(n)
        for c in 0..<Int(b.format.channelCount) { d[c].update(from: s[c], count: n) }
        return o
    }

    /// Trim → reverse → gain → fades, at the original speed. Always a new buffer; src is never changed. Pure.
    public static func prepare(_ src: AVAudioPCMBuffer, _ e: PadEdit) -> AVAudioPCMBuffer {
        let n = Int(src.frameLength), chs = Int(src.format.channelCount), sr = src.format.sampleRate
        let a = max(0, min(n, Int((e.trimStart * Double(n)).rounded())))
        let z = max(a, min(n, Int((e.trimEnd * Double(n)).rounded())))
        let len = max(1, z - a)
        guard let s = src.floatChannelData, let out = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: AVAudioFrameCount(len)),
              let d = out.floatChannelData else { return copy(src) ?? src }
        out.frameLength = AVAudioFrameCount(len)
        let g = Float(pow(10, e.gain / 20))
        let fin = min(len, Int((e.fadeIn / 1000 * sr).rounded())), fout = min(len, Int((e.fadeOut / 1000 * sr).rounded()))
        for c in 0..<chs {
            let o = d[c]
            if z > a { o.update(from: s[c] + a, count: z - a) } else { o[0] = 0 }
            if e.reverse { var i = 0, j = len - 1; while i < j { let t = o[i]; o[i] = o[j]; o[j] = t; i += 1; j -= 1 } }
            if g != 1 { for i in 0..<len { o[i] *= g } }
            if fin > 0 { for i in 0..<fin { o[i] *= Float(i) / Float(fin) } }
            if fout > 0 { for i in 0..<fout { o[len - 1 - i] *= Float(i) / Float(fout) } }
        }
        return out
    }

    /// Rubber Band offline: exact output length `frames`, pitch in semitones, formant preserve on/off.
    /// Ratio ≈ 1 with no pitch change = plain copy (so an untouched pad is bit-identical).
    public static func stretch(_ src: AVAudioPCMBuffer, toFrames target: Int, semitones: Double, formant: Bool) -> AVAudioPCMBuffer? {
        let sr = src.format.sampleRate, chs = Int(src.format.channelCount), n = Int(src.frameLength)
        guard let inData = src.floatChannelData, n > 0, target > 0, Double(target) <= maxSeconds * sr, chs > 0, semitones.isFinite,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: AVAudioChannelCount(chs)),
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(target)), let o = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(target)
        let ratio = Double(target) / Double(n)
        if abs(ratio - 1) < 0.0005, abs(semitones) < 1e-9 {   // close enough: copy
            for c in 0..<chs {
                let k = min(n, target)
                o[c].update(from: inData[c], count: k)
                if k < target { (o[c] + k).update(repeating: 0, count: target - k) }
            }
            return out
        }
        var raw = RubberBandOptionProcessOffline.rawValue | RubberBandOptionEngineFiner.rawValue | RubberBandOptionPitchHighQuality.rawValue
        if formant { raw |= RubberBandOptionFormantPreserved.rawValue }
        let opts = Int32(bitPattern: UInt32(raw))
        guard let rb = rubberband_new(UInt32(sr), UInt32(chs), opts, ratio, pow(2, semitones / 12)) else { return nil }
        defer { rubberband_delete(rb) }
        let block = 4096, outBlock = block * 4
        rubberband_set_expected_input_duration(rb, UInt32(n))
        rubberband_set_max_process_size(rb, UInt32(block))
        let scratch = (0..<chs).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: outBlock) }
        defer { scratch.forEach { $0.deallocate() } }
        var ptrs = [UnsafePointer<Float>?](repeating: nil, count: chs)
        var outPtrs: [UnsafeMutablePointer<Float>?] = scratch.map { Optional($0) }
        var pos = 0
        while pos < n {   // study pass
            let len = min(block, n - pos)
            for c in 0..<chs { ptrs[c] = UnsafePointer(inData[c] + pos) }
            rubberband_study(rb, &ptrs, UInt32(len), pos + len >= n ? 1 : 0); pos += len
        }
        var written = 0
        func drain() {
            while true {
                let avail = Int(rubberband_available(rb)); if avail <= 0 { return }
                let got = Int(rubberband_retrieve(rb, &outPtrs, UInt32(min(avail, outBlock))))
                if got <= 0 { return }
                let keep = max(0, min(got, target - written))
                for c in 0..<chs where keep > 0 { (o[c] + written).update(from: scratch[c], count: keep) }
                written += got
            }
        }
        pos = 0
        while pos < n {   // process pass
            let len = min(block, n - pos)
            for c in 0..<chs { ptrs[c] = UnsafePointer(inData[c] + pos) }
            rubberband_process(rb, &ptrs, UInt32(len), pos + len >= n ? 1 : 0); pos += len
            drain()
        }
        drain()
        if written < target { for c in 0..<chs { (o[c] + written).update(repeating: 0, count: target - written) } }
        return out
    }

    /// Longest render we make (a 64-bar loop at 60 BPM, screwed, is ~8.5 min). Longer = nil, never an Int overflow trap.
    static let maxSeconds = 20.0 * 60

    /// Exact loop length in frames for `beats` kept beats at `bpm` (screw doubles it). nil = out of range.
    static func loopFrames(_ e: PadEdit, beats: Double, bpm: Double, sampleRate: Double) -> Int? {
        let sec = beats * e.timeFactor * 60 / bpm
        guard sec.isFinite, sec > 0, sec <= maxSeconds else { return nil }
        return Int((sec * sampleRate).rounded())
    }

    /// LOOP: prepare → stretch to beats × timeFactor at bpm with e.semitones (formant only if !screwOn) → chop if on.
    /// Output frames = round(beats·timeFactor·60/bpm·sr) exactly.
    public static func loop(_ src: AVAudioPCMBuffer, _ e: PadEdit, beats: Double, bpm: Double, quantum: Double) -> AVAudioPCMBuffer? {
        guard let b = loopNoChop(src, e, beats: beats, bpm: bpm, quantum: quantum) else { return nil }
        guard e.chop else { return b }
        let barFrames = max(1, quantum) * 60 / bpm * src.format.sampleRate   // a bar on the clock
        return Chop.apply(b, barFrames: barFrames, pattern: e.chopPattern)
    }

    /// Same as `loop` but never chopped (the slicer cuts from this).
    public static func loopNoChop(_ src: AVAudioPCMBuffer, _ e: PadEdit, beats: Double, bpm: Double, quantum: Double) -> AVAudioPCMBuffer? {
        guard beats > 0, bpm > 0, bpm.isFinite, beats.isFinite, src.frameLength > 0 else { return nil }
        guard let frames = loopFrames(e, beats: beats, bpm: bpm, sampleRate: src.format.sampleRate) else { return nil }
        let p = e.preparesAnything ? prepare(src, e) : src   // stretch never writes into its input
        return stretch(p, toFrames: frames, semitones: e.semitones, formant: e.formant && !e.screwOn)
    }

    /// ONE-SHOT: prepare → key via Rubber Band (time ratio 1) → screw = tape varispeed (length / s, pitch 12·log2 s,
    /// formants shift). Original buffer returned as-is when e.isOriginal.
    public static func oneShot(_ src: AVAudioPCMBuffer, _ e: PadEdit) -> AVAudioPCMBuffer? {
        if e.isOriginal { return src }
        guard src.frameLength > 0 else { return nil }
        var b = prepare(src, e)
        if e.key != 0 {
            guard let k = stretch(b, toFrames: Int(b.frameLength), semitones: Double(e.key), formant: e.formant && !e.screwOn) else { return nil }
            b = k
        }
        if e.screwOn { return varispeed(b, speed: Double(e.screw) / 100) }
        return b
    }

    /// Tape varispeed: read the buffer at `speed` (< 1 = slower + lower). Length = round(n / speed). Catmull-Rom cubic.
    static func varispeed(_ b: AVAudioPCMBuffer, speed s: Double) -> AVAudioPCMBuffer? {
        let n = Int(b.frameLength), chs = Int(b.format.channelCount)
        guard s > 0, n > 0, let src = b.floatChannelData else { return nil }
        let m = max(1, Int((Double(n) / s).rounded()))
        guard let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(m)), let dst = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(m)
        for c in 0..<chs {
            let x = src[c], y = dst[c]
            @inline(__always) func at(_ i: Int) -> Float { i < 0 || i >= n ? 0 : x[i] }
            for j in 0..<m {
                let t = Double(j) * s, i = Int(t), f = Float(t - Double(i))
                let p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2)
                let a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3
                let bb = p0 - 2.5 * p1 + 2 * p2 - 0.5 * p3
                let cc = -0.5 * p0 + 0.5 * p2
                y[j] = ((a * f + bb) * f + cc) * f + p1
            }
        }
        return out
    }
}

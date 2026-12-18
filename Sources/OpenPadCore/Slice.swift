import Foundation
import AVFoundation

// v0.5: the pad's slice settings + the pure slicer (marks, sample-exact ranges, cuts). No engine state here.

/// `pad.edit.slices`. count 0 = slicing off.
public struct SliceSet: Equatable {
    public var count = 0, by = "grid", marks: [Double] = [], mode = "oneshot", reverse: Set<Int> = [], startOn = "Now"
    public static let counts = [4, 8, 15]
    public static let startOns = ["Now", "Beat", "1/8"]

    public init() {}
    /// count not in [4,8,15] → 0 (off); marks kept only if valid (count entries, strictly rising, 0 first, all in [0,1)).
    public init(json: JSON?) {
        guard let j = json else { return }
        let c = (j["count"] as? NSNumber)?.intValue ?? 0
        count = SliceSet.counts.contains(c) ? c : 0
        if let s = j["by"] as? String, s == "hits" { by = "hits" }
        if let s = j["mode"] as? String, s == "gate" { mode = "gate" }
        if let s = j["startOn"] as? String, SliceSet.startOns.contains(s) { startOn = s }
        if let r = j["reverse"] as? [NSNumber] { reverse = Set(r.map(\.intValue).filter { $0 >= 0 && $0 < count }) }
        if let m = j["marks"] as? [NSNumber], SliceSet.validMarks(m.map(\.doubleValue), count: count) { marks = m.map(\.doubleValue) }
    }

    public static func validMarks(_ m: [Double], count: Int) -> Bool {
        guard count > 0, m.count == count, m.first == 0, m.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1 }) else { return false }
        return zip(m, m.dropFirst()).allSatisfy { $0 < $1 }
    }

    public var json: JSON {
        var j: JSON = ["count": count, "by": by, "mode": mode, "startOn": startOn]
        if !marks.isEmpty { j["marks"] = marks }
        if !reverse.isEmpty { j["reverse"] = reverse.sorted() }
        return j
    }
    public var on: Bool { count > 0 }
}

public enum Slicer {
    /// Grid: count equal parts of the kept region (15 → 16 equal parts, slice 15 covers the last two).
    public static func gridMarks(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        let parts = count == 15 ? 16 : count
        return (0..<count).map { Double($0) / Double(parts) }
    }

    /// Hits: the strongest `count-1` onsets at least 1/(2·count) apart (and from 0), plus 0.
    /// Fewer usable hits than slices → fill the biggest gaps with grid points. Always `count` marks, sorted.
    public static func hitMarks(count: Int, onsets: [(at: Double, strength: Double)]) -> [Double] {
        guard count > 0 else { return [] }
        let gap = 1 / (2 * Double(count))
        var marks: [Double] = [0]
        for o in onsets.filter({ $0.at.isFinite && $0.at > 0 && $0.at < 1 }).sorted(by: { $0.strength > $1.strength }) {
            if marks.count == count { break }
            if marks.allSatisfy({ abs($0 - o.at) >= gap }) { marks.append(o.at) }
        }
        marks.sort()
        let grid = gridMarks(count: count)
        while marks.count < count {
            // Biggest gap (the last one runs to 1.0), filled with the grid point nearest its middle.
            var best = 0, size = -1.0
            for k in 0..<marks.count {
                let end = k + 1 < marks.count ? marks[k + 1] : 1.0
                if end - marks[k] > size { size = end - marks[k]; best = k }
            }
            let a = marks[best], b = best + 1 < marks.count ? marks[best + 1] : 1.0, mid = (a + b) / 2
            let inside = grid.filter { $0 > a + 1e-9 && $0 < b - 1e-9 }
            marks.insert(inside.min(by: { abs($0 - mid) < abs($1 - mid) }) ?? mid, at: best + 1)
        }
        return marks
    }

    /// The marks in use: the user's (if valid) > by hits (if onsets given) > grid.
    public static func marks(_ s: SliceSet, onsets: [(at: Double, strength: Double)]?) -> [Double] {
        guard s.on else { return [] }
        if SliceSet.validMarks(s.marks, count: s.count) { return s.marks }
        if s.by == "hits", let o = onsets { return hitMarks(count: s.count, onsets: o) }
        return gridMarks(count: s.count)
    }

    /// Frame ranges in a rendered (no-chop) loop of `frames` frames: start = round(mark·frames), end = next start (last = frames).
    /// Sample-exact: the ranges cover every frame exactly once, in order.
    public static func ranges(_ marks: [Double], frames: Int) -> [Range<Int>] {
        guard !marks.isEmpty, frames > 0 else { return [] }
        var starts = marks.map { max(0, min(frames, Int(($0 * Double(frames)).rounded()))) }
        starts[0] = 0
        for k in 1..<starts.count { starts[k] = max(starts[k], starts[k - 1]) }   // never backwards
        return starts.indices.map { k in starts[k]..<(k + 1 < starts.count ? starts[k + 1] : frames) }
    }

    static let fadeInMs = 1.0, fadeOutMs = 3.0

    /// One slice as its own buffer (reversed if asked), 1 ms fade-in / 3 ms fade-out against clicks. Pure.
    public static func cut(_ b: AVAudioPCMBuffer, _ r: Range<Int>, reverse: Bool) -> AVAudioPCMBuffer {
        let total = Int(b.frameLength), lo = max(0, min(total, r.lowerBound)), hi = max(lo, min(total, r.upperBound)), n = hi - lo
        let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(max(1, n)))!
        out.frameLength = AVAudioFrameCount(n)
        guard n > 0, let src = b.floatChannelData, let dst = out.floatChannelData else { return out }
        let sr = b.format.sampleRate
        let fi = min(n / 2, Int(sr * fadeInMs / 1000)), fo = min(n / 2, Int(sr * fadeOutMs / 1000))
        for c in 0..<Int(b.format.channelCount) {
            let s = src[c] + lo, d = dst[c]
            if reverse { for k in 0..<n { d[k] = s[n - 1 - k] } } else { d.update(from: s, count: n) }
            for k in 0..<fi { d[k] *= Float(k) / Float(fi) }
            for k in 0..<fo { d[n - 1 - k] *= Float(k) / Float(fo) }
        }
        return out
    }
}

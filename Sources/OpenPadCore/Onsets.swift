import Foundation
import AVFoundation
import Accelerate

/// Transients (v0.5): spectral-flux peaks from `Analysis.onsetEnvelope`, adaptive threshold, ≥ 50 ms apart,
/// then each peak is pinned to the sample block where the energy jumps most (so times are ~1-2 ms, not one 6 ms frame).
public enum Onsets {
    static let minGap = 0.05      // s between onsets
    static let delta: Float = 0.06   // above the local mean (envelope is 0..1)

    /// at = seconds from the buffer start, strength 0..1 (1 = the strongest hit). Pure.
    public static func detect(_ b: AVAudioPCMBuffer) -> [(at: Double, strength: Double)] {
        guard let x = Analysis.mono(b) else { return [] }
        return detect(x, sr: b.format.sampleRate)
    }

    static func detect(_ x: [Float], sr: Double) -> [(at: Double, strength: Double)] {
        guard let (env, fr) = Analysis.onsetEnvelope(x, sr: sr) else { return [] }
        let hop = Int((sr / fr).rounded()), win = 1024   // must match onsetEnvelope
        let n = env.count, near = max(1, Int((0.017 * fr).rounded()))
        let before = max(1, Int((0.1 * fr).rounded())), after = max(1, Int((0.05 * fr).rounded()))
        var pre = [Float](repeating: 0, count: n + 1)
        for i in 0..<n { pre[i + 1] = pre[i] + env[i] }
        var peaks: [(i: Int, v: Float)] = []
        for i in 1..<max(1, n) {
            let v = env[i]
            guard v > 0 else { continue }
            let lo = max(0, i - near), hi = min(n - 1, i + near)
            var isMax = true
            for j in lo...hi where env[j] > v || (env[j] == v && j < i) { isMax = false; break }
            guard isMax else { continue }
            let a = max(0, i - before), z = min(n, i + after + 1)
            guard v >= (pre[z] - pre[a]) / Float(z - a) + delta else { continue }
            peaks.append((i, v))
        }
        // time-domain refinement: 64-sample blocks, biggest rise over the 4 blocks before
        let blk = 64
        func at(_ i: Int) -> Double {
            let s0 = max(0, i * hop - 6 * blk), s1 = min(x.count, i * hop + win)
            let nb = (s1 - s0) / blk
            guard nb > 5 else { return Double(i * hop + win / 2) / sr }
            // energy of the first difference: transients stand out, a low sine's ripple (kick tail, bass) doesn't
            let end = min(x.count - 1, s0 + nb * blk)   // dx[i] = x[s0+i+1] - x[s0+i]
            let dx = vDSP.subtract(x[(s0 + 1)...end], x[s0..<end])
            var e = [Float](repeating: 0, count: nb)
            dx.withUnsafeBufferPointer { p in for j in 0..<nb where (j + 1) * blk <= p.count { vDSP_svesq(p.baseAddress! + j * blk, 1, &e[j], vDSP_Length(blk)) } }
            var best = 0, bestD: Float = -1
            for j in 4..<nb {
                let d = e[j] - (e[j - 1] + e[j - 2] + e[j - 3] + e[j - 4]) / 4
                if d > bestD { bestD = d; best = j }
            }
            return Double(s0 + best * blk) / sr
        }
        var out: [(at: Double, strength: Double)] = []
        for p in peaks {
            let t = at(p.i), s = Double(min(1, p.v))
            if let last = out.last, t - last.at < minGap {
                if s > last.strength { out[out.count - 1] = (t, s) }   // keep the stronger of two close peaks
                continue
            }
            out.append((t, s))
        }
        return out
    }
}

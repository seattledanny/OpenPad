import Foundation
import Accelerate

/// Musical keys in djay's numbering (same as DjayState): 0...23. Even n = major, root C + n/2 semitones;
/// odd n = the relative minor of key n-1 (1 = Am, 3 = Bbm …). v0.5.
public enum Keys {
    public static func name(_ k: Int) -> String? { DjayState.keyName(k) }
    public static func camelot(_ k: Int) -> String? { DjayState.camelot(k) }
    public static func label(_ k: Int) -> String {
        guard let n = name(k), let c = camelot(k) else { return "-" }
        return "\(n) · \(c)"
    }

    /// Key number from a root (0 = C … 11 = B) and mode.
    static func key(root: Int, minor: Bool) -> Int {
        let r = ((root % 12) + 12) % 12
        return minor ? 2 * ((r + 3) % 12) + 1 : 2 * r
    }
    /// Tonic pitch class (0 = C) of key k.
    static func root(_ k: Int) -> Int { k % 2 == 0 ? k / 2 : (k / 2 + 9) % 12 }

    /// "Am", "A min", "A minor", "F#m", "Bb", "C major", "8A", "12B" → k; nil if not a key.
    public static func parse(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let first = t.first else { return nil }
        if first.isNumber {   // Camelot
            let up = t.uppercased()
            return (0..<24).first { camelot($0) == up }
        }
        let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        guard let base = letters[Character(first.uppercased())] else { return nil }
        var rest = Substring(t.dropFirst()), r = base
        if let a = rest.first, "#♯b♭".contains(a) { r += (a == "#" || a == "♯") ? 1 : -1; rest = rest.dropFirst() }
        let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
        switch mode {
        case "", "maj", "major": return key(root: r, minor: false)
        case "m", "min", "minor": return key(root: r, minor: true)
        default: return nil
        }
    }

    /// Same mode, root moved by `semis`.
    public static func transpose(_ k: Int, _ semis: Int) -> Int {
        let rel = k / 2   // relative-major root: moves with the root in both modes
        return 2 * (((rel + semis) % 12 + 12) % 12) + k % 2
    }

    /// Semitones (-6...+6) that move `from` onto the same Camelot number as `to`, keeping `from`'s mode
    /// (a minor loop on a major deck goes to the deck key's relative minor). A tritone (6) → -6.
    public static func matchSemis(from: Int, to: Int) -> Int {
        let d = ((to / 2 - from / 2) % 12 + 12) % 12   // both on their relative-major roots
        return d >= 6 ? d - 12 : d
    }
}

extension Analysis {
    public struct KeyResult { public let key: Int; public let conf: Double }   // conf 0..1

    /// Chroma (FFT, A4 = 440, semitone bands 82 Hz-1.2 kHz, log magnitude) summed over the file (loud frames count more), matched to
    /// 24 rotated key profiles. nil = unreadable / too short (< 1.5 s) / silent. Pure, safe off the main thread.
    public static func detectKey(_ url: URL, maxSeconds: Double = 64) -> KeyResult? {
        guard let a = readMono(url, maxSeconds: maxSeconds) else { return nil }
        return keyResult(a)
    }

    static func keyResult(_ a: Mono, profile: Int = keyProfile) -> KeyResult? {
        guard let c = chroma(a.x, sr: a.sr) else { return nil }
        return matchKey(c, profile: profile)
    }

    /// Key profiles, index 0 = tonic. [major, minor] per set.
    static let profiles: [(name: String, major: [Double], minor: [Double])] = [
        ("Krumhansl-Kessler", [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
                              [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]),
        ("Temperley",         [5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0],
                              [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0]),
    ]
    static let keyProfile = 0   // Krumhansl-Kessler: ties Temperley on the synth set (8/8), beat it on 40 tagged real tracks

    /// 12 pitch classes (0 = C), or nil if silent.
    static func chroma(_ x: [Float], sr: Double) -> [Double]? {
        let log2n = sr > 60_000 ? 15 : 14, win = 1 << log2n, half = win / 2, hop = win / 2
        guard sr >= 8000, x.count >= win / 4,   // bands reach 1.24 kHz: need Nyquist above that
              let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        // semitone bands E2 (82 Hz) … D#6 (1.24 kHz): 4 whole octaves, so every pitch class gets the same number of notes.
        // (Tried 65 Hz-4 kHz: kicks pile onto C and high harmonics push minor keys to major; this range scored best on real files.)
        // band value = the loudest bin within ±½ semitone (nearest bin if the band is narrower than one bin).
        let loM = 40, nb = 48
        let bands: [(lo: Int, hi: Int)] = (loM..<(loM + nb)).map { m in
            let f = 440 * pow(2, Double(m - 69) / 12), bw = Double(win) / sr
            let lo = Int((f * pow(2, -1.0 / 24) * bw).rounded(.up)), hi = Int((f * pow(2, 1.0 / 24) * bw).rounded(.down))
            let c = min(half - 1, max(1, Int((f * bw).rounded())))
            return lo <= hi ? (max(1, lo), min(half - 1, hi)) : (c, c)
        }
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: win, isHalfWindow: false)
        let scale = 4 / Float(win)   // full-scale sine ≈ 1
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var mag = [Float](repeating: 0, count: half), frame = [Float](repeating: 0, count: win)
        var out = [Double](repeating: 0, count: 12)
        let frames = x.count <= win ? 1 : (x.count - win) / hop + 1
        x.withUnsafeBufferPointer { xp in
            for t in 0..<frames {
                let s = t * hop, n = min(win, x.count - s)
                vDSP.fill(&frame, with: 0)
                frame.withUnsafeMutableBufferPointer { fp in
                    vDSP_vmul(xp.baseAddress! + s, 1, hann, 1, fp.baseAddress!, 1, vDSP_Length(n))
                }
                re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
                    var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &sc, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                    sc.imagp[0] = 0
                    mag.withUnsafeMutableBufferPointer { mp in vDSP_zvabs(&sc, 1, mp.baseAddress!, 1, vDSP_Length(half)) }
                } }
                for (i, bd) in bands.enumerated() {   // log compression: log(1 + 1000·|X|), loud frames weigh more
                    var v: Float = 0; for b in bd.lo...bd.hi { v = max(v, mag[b]) }
                    out[(i + loM) % 12] += Double(log(1 + 1000 * scale * v))
                }
            }
        }
        return out.max()! > 1e-6 ? out : nil
    }

    /// Pearson correlation of the chroma with the 24 rotated profiles. conf = best r, scaled down when the runner-up is close.
    static func matchKey(_ c: [Double], profile: Int = keyProfile) -> KeyResult? {
        let p = profiles[max(0, min(profiles.count - 1, profile))]
        func pearson(_ a: [Double], _ b: [Double]) -> Double {
            let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
            var num = 0.0, da = 0.0, db = 0.0
            for i in 0..<12 { num += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
            return da > 0 && db > 0 ? num / (da * db).squareRoot() : 0
        }
        var scores: [(k: Int, r: Double)] = []
        for root in 0..<12 {
            for minor in [false, true] {
                let prof = minor ? p.minor : p.major
                let rot = (0..<12).map { prof[((($0 - root) % 12) + 12) % 12] }   // rot[pc] = weight of pc in this key
                scores.append((Keys.key(root: root, minor: minor), pearson(c, rot)))
            }
        }
        scores.sort { $0.r > $1.r }
        let best = scores[0], gap = best.r - scores[1].r
        guard best.r > 0 else { return nil }
        let conf = max(0, min(1, best.r)) * min(1, 0.4 + gap * 6)
        return KeyResult(key: best.k, conf: conf)
    }
}

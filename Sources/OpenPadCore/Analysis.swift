import Foundation
import AVFoundation
import Accelerate

/// Tempo from the audio (v0.3): spectral-flux onset envelope → autocorrelation over 70-180 BPM,
/// refined on the 2- and 4-beat lags. Pure function, safe off the main thread.
public enum Analysis {
    public struct Result { public let bpm: Double; public let conf: Double; public let dur: Double }

    public static let minBpm = 70.0, maxBpm = 180.0

    /// nil = unreadable, too short (< 1.5 s) or silent.
    public static func detect(_ url: URL, maxSeconds: Double = 64) -> Result? {
        guard let a = readMono(url, maxSeconds: maxSeconds) else { return nil }
        return tempoResult(a)
    }

    /// Decoded audio for analysis: mono sum of the first `maxSeconds`. nil = unreadable or < 1.5 s.
    struct Mono { let x: [Float]; let sr: Double; let dur: Double }
    static func readMono(_ url: URL, maxSeconds: Double = 64) -> Mono? {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
        let sr = f.processingFormat.sampleRate, dur = Double(f.length) / sr
        guard dur >= 1.5 else { return nil }
        let want = AVAudioFrameCount(min(Double(f.length), maxSeconds * sr))
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: want),
              (try? f.read(into: buf, frameCount: want)) != nil else { return nil }
        guard let mono = mono(buf) else { return nil }
        return Mono(x: mono, sr: sr, dur: dur)
    }
    static func mono(_ buf: AVAudioPCMBuffer) -> [Float]? {
        guard let ch = buf.floatChannelData else { return nil }
        let len = Int(buf.frameLength), chans = Int(buf.format.channelCount)
        var mono = [Float](repeating: 0, count: len)
        for c in 0..<chans { mono = vDSP.add(mono, UnsafeBufferPointer(start: ch[c], count: len)) }
        return mono
    }
    static func tempoResult(_ a: Mono) -> Result? {
        guard let (env, fr) = onsetEnvelope(a.x, sr: a.sr) else { return nil }
        guard let (bpm, conf) = tempo(env, fps: fr) else { return nil }
        return Result(bpm: bpm, conf: conf, dur: a.dur)
    }

    /// Spectral flux of log magnitudes, ~172 frames/s, local mean removed, half-wave rectified.
    static func onsetEnvelope(_ x: [Float], sr: Double) -> ([Float], Double)? {
        let hop = max(64, Int((sr / 172.0).rounded())), log2n = 10, win = 1 << log2n, half = win / 2
        guard x.count > win * 4, let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: win, isHalfWindow: false)
        let frames = (x.count - win) / hop + 1
        var env = [Float](repeating: 0, count: frames)
        var prev = [Float](repeating: 0, count: half), cur = [Float](repeating: 0, count: half)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: win)
        x.withUnsafeBufferPointer { xp in
            for t in 0..<frames {
                vDSP.multiply(UnsafeBufferPointer(rebasing: xp[(t * hop)..<(t * hop + win)]), hann, result: &frame)
                re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
                    var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &sc, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                    sc.imagp[0] = 0   // packed Nyquist; drop it
                    cur.withUnsafeMutableBufferPointer { cp in vDSP_zvabs(&sc, 1, cp.baseAddress!, 1, vDSP_Length(half)) }
                } }
                // log compression: log(1 + 100·|X|)
                cur = vDSP.multiply(100, cur); cur = vDSP.add(1, cur)
                var n = Int32(half); cur.withUnsafeMutableBufferPointer { cp in vvlogf(cp.baseAddress!, cp.baseAddress!, &n) }
                let d = vDSP.threshold(vDSP.subtract(cur, prev), to: 0, with: .clampToThreshold)
                env[t] = t == 0 ? 0 : vDSP.sum(d)
                swap(&prev, &cur)
            }
        }
        let fr = sr / Double(hop)
        // remove the slow trend (0.4 s moving mean), keep positive peaks
        let w = max(3, Int(fr * 0.4)) | 1, h = w / 2
        var pre = [Float](repeating: 0, count: frames + 1)
        for i in 0..<frames { pre[i + 1] = pre[i] + env[i] }
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let a = max(0, i - h), b = min(frames, i + h + 1)
            out[i] = max(0, env[i] - (pre[b] - pre[a]) / Float(b - a))
        }
        let top = vDSP.maximum(out)
        guard top > 1e-6 else { return nil }
        return (vDSP.divide(out, top), fr)
    }

    /// Best beat period from the envelope's autocorrelation, with a gentle preference for ~120 BPM
    /// (log-normal, 1 octave). conf = autocorrelation at the beat lag / at lag 0.
    static func tempo(_ env: [Float], fps fr: Double) -> (Double, Double)? {
        let n = env.count
        let lMin = Int(floor(60 * fr / maxBpm)), lMax = Int(ceil(60 * fr / minBpm))
        guard n > lMax * 3 else { return nil }
        func ac(_ l: Int) -> Double {
            guard l >= 0, l < n - 1 else { return 0 }
            var s: Float = 0
            env.withUnsafeBufferPointer { p in vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + l, 1, &s, vDSP_Length(n - l)) }
            return Double(s) / Double(n - l)
        }
        let a0 = ac(0); guard a0 > 0 else { return nil }
        var best = -1.0, bestL = lMin
        var acs: [Int: Double] = [:]
        for l in (lMin - 1)...(lMax + 1) { acs[l] = ac(l) }
        for l in lMin...lMax {
            let v = acs[l]!, isPeak = v >= acs[l - 1]! && v >= acs[l + 1]!
            guard isPeak else { continue }
            let bpm = 60 * fr / Double(l), w = exp(-0.5 * pow(log2(bpm / 120), 2))
            let s = (v + 0.5 * ac(2 * l)) * w   // a real beat also repeats at 2 beats
            if s > best { best = s; bestL = l }
        }
        guard best > 0 else { return nil }
        // sub-frame peak position: parabolic fit at the widest multiple (4, 2, 1 beats) that fits in the file
        func refine(_ center: Double) -> Double {
            let c = Int(center.rounded())
            var m = c, mv = ac(c)
            for l in (c - 2)...(c + 2) where ac(l) > mv { mv = ac(l); m = l }
            let y0 = ac(m - 1), y1 = ac(m), y2 = ac(m + 1), den = y0 - 2 * y1 + y2
            return Double(m) + (abs(den) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (y0 - y2) / den)) : 0)
        }
        var lag = refine(Double(bestL))
        for k in [2.0, 4.0] where Int(lag * k) + 3 < n / 2 { lag = refine(lag * k) / k }
        let conf = max(0, min(1, acs[bestL]! / a0))
        return (60 * fr / lag, conf)
    }
}

/// library-meta.json (Support): per file path → audio analysis (valid for one mtime) + the user's fixes (kept).
final class LoopMeta {
    /// key / keyConf: audio key for the same mtime as bpm (keyConf set = key analysed, key nil = nothing found). uKey = the user's fix.
    struct Entry: Codable { var mtime: Double?; var bpm: Double?; var conf: Double?; var uBpm: Double?; var uBars: Int?; var uKind: String?
                            var key: Int?; var keyConf: Double?; var uKey: Int? }
    struct Fix { var bpm: Double?; var bars: Int?; var kind: String?; var key: Int? }

    static let shared = LoopMeta()
    private let lock = NSLock()
    private var map: [String: Entry] = [:]
    private var saveWork: DispatchWorkItem?
    var url: URL { Paths.support.appendingPathComponent("library-meta.json") }

    private let saveQ = DispatchQueue(label: "openpad.meta.save", qos: .utility)
    init() {
        guard let d = try? Data(contentsOf: url) else { return }
        if let m = try? JSONDecoder().decode([String: Entry].self, from: d) { map = m } else { Inbox.keepBad(url) }
    }

    static func mtime(_ path: String) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }

    /// Cached audio result if the file hasn't changed since it was analysed.
    func audio(_ path: String, dur: Double, mtime: Double) -> Analysis.Result? {
        lock.lock(); defer { lock.unlock() }
        guard let e = map[path], e.mtime == mtime, let b = e.bpm else { return nil }
        return Analysis.Result(bpm: b, conf: e.conf ?? 0, dur: dur)
    }
    /// True if this file version was analysed (even if nothing was found).
    func analysed(_ path: String, mtime: Double) -> Bool { lock.lock(); defer { lock.unlock() }; return map[path]?.mtime == mtime }

    func storeAudio(_ path: String, mtime: Double, _ r: Analysis.Result?) {
        lock.lock(); var e = map[path] ?? Entry()
        if e.mtime != mtime { e.key = nil; e.keyConf = nil }   // new file version: the old key is stale too
        e.mtime = mtime; e.bpm = r?.bpm; e.conf = r?.conf; map[path] = e; lock.unlock(); save()
    }
    /// Cached audio key for this file version (nil = not analysed yet, or nothing found).
    func key(_ path: String, mtime: Double) -> Analysis.KeyResult? {
        lock.lock(); defer { lock.unlock() }
        guard let e = map[path], e.mtime == mtime, let k = e.key else { return nil }
        return Analysis.KeyResult(key: k, conf: e.keyConf ?? 0)
    }
    func keyAnalysed(_ path: String, mtime: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }; return map[path].map { $0.mtime == mtime && $0.keyConf != nil } ?? false
    }
    /// Store a key result. Only for the version the tempo was stored for (call storeAudio first for a new mtime).
    func storeKey(_ path: String, mtime: Double, _ r: Analysis.KeyResult?) {
        lock.lock(); guard var e = map[path], e.mtime == mtime else { lock.unlock(); return }
        e.key = r?.key; e.keyConf = r?.conf ?? 0; map[path] = e; lock.unlock(); save()
    }
    func fix(_ path: String) -> Fix { lock.lock(); defer { lock.unlock() }; let e = map[path]; return Fix(bpm: e?.uBpm, bars: e?.uBars, kind: e?.uKind, key: e?.uKey) }

    /// Change the user's fixes. Pass `.some(nil)` to clear one.
    func setFix(_ path: String, bpm: Double?? = .none, bars: Int?? = .none, kind: String?? = .none, key: Int?? = .none) {
        lock.lock(); var e = map[path] ?? Entry()
        if let bpm { e.uBpm = bpm }; if let bars { e.uBars = bars }; if let kind { e.uKind = kind }
        if let key { e.uKey = key.flatMap { (0...23).contains($0) ? $0 : nil } }
        map[path] = e; lock.unlock(); save()
    }
    /// Copy everything known about `from` onto a copied file (new path, new mtime).
    func transfer(from: String, to: String) {
        let mt = LoopMeta.mtime(to), oldMt = LoopMeta.mtime(from)
        lock.lock()
        if var e = map[from] { if e.mtime != oldMt { e.bpm = nil; e.conf = nil; e.key = nil; e.keyConf = nil; e.mtime = nil } else { e.mtime = mt }; map[to] = e }
        lock.unlock(); save()
    }

    private func save() {
        lock.lock(); saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }; saveWork = w; lock.unlock()
        saveQ.asyncAfter(deadline: .now() + 0.5, execute: w)   // serial: an older snapshot never lands last
    }
    func saveNow() {
        lock.lock(); let m = map; saveWork?.cancel(); lock.unlock()
        do { try JSONEncoder().encode(m).write(to: url, options: .atomic) } catch { log("library-meta.json: save FAILED \(error.localizedDescription)") }
    }
}

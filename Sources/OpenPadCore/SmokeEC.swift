import Foundation
import AVFoundation

// v0.5: Keys, key detection, transients. `openpad-test ec`.
extension Smoke {
    @discardableResult public static func runEC() -> Int32 {
        let before = fails
        if ProcessInfo.processInfo.environment["OPENPAD_SUPPORT"] == nil {   // standalone: never touch the real library-meta.json
            let t = NSTemporaryDirectory() + "mf3d-ec-\(getpid())"
            try? FileManager.default.createDirectory(atPath: t, withIntermediateDirectories: true); setenv("OPENPAD_SUPPORT", t, 1)
        }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "mf3d-ec-audio-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        ecKeys()
        ecDetect(tmp)
        ecOnsets()
        ecReal()
        let n = fails - before
        print(n == 0 ? "EC ALL PASS" : "EC \(n) FAILED")
        return n == 0 ? 0 : 1
    }

    // MARK: Keys
    static func ecKeys() {
        var ok = true, bad: [String] = []
        for k in 0..<24 {
            guard let n = Keys.name(k), let c = Keys.camelot(k) else { ok = false; bad.append("\(k)"); continue }
            let minor = k % 2 == 1, root = minor ? String(n.dropLast()) : n
            let forms = [n, c, c.lowercased(), "\(root) \(minor ? "minor" : "major")", "\(root) \(minor ? "min" : "maj")", "\(root)\(minor ? "min" : "")"]
            for f in forms where Keys.parse(f) != k { ok = false; bad.append("\(f)→\(Keys.parse(f).map(String.init) ?? "nil")") }
        }
        check(ok, "Keys: all 24 round-trip name / Camelot / \"A minor\" / \"A min\" \(bad.prefix(4))")
        check(Keys.parse("8A") == 1 && Keys.parse("Am") == 1 && Keys.parse("A minor") == 1 && Keys.parse("12B") == 8 && Keys.parse("F#m") == 19
              && Keys.parse("Bb") == 20 && Keys.parse("A#") == 20 && Keys.parse("Bbm") == 3 && Keys.parse("C#m") == 9 && Keys.parse(" Db ") == 2,
              "Keys.parse: 8A, Am, A minor = 1 · 12B = E · F#m · Bb = A# · Bbm · C#m · Db")
        check([" ", "", "H", "13A", "0B", "Amx", "A minr", "loop"].allSatisfy { Keys.parse($0) == nil }, "Keys.parse: junk → nil")
        check(Keys.label(1) == "Am · 8A" && Keys.label(0) == "C · 8B" && Keys.label(24) == "-", "Keys.label: Am · 8A, C · 8B")
        let tr = Keys.transpose(0, 7) == 14 && Keys.transpose(1, 2) == 5 && Keys.transpose(1, -12) == 1 && Keys.transpose(14, -7) == 0
            && Keys.transpose(1, 7) == 15 && (0..<24).allSatisfy { k in (-12...12).allSatisfy { Keys.transpose(k, $0) % 2 == k % 2 } }
        check(tr, "Keys.transpose: C+7 = G, Am+2 = Bm, Am+7 = Em, mode kept")
        let table: [(String, String, Int)] = [("Am", "C", 0), ("Am", "Em", -5), ("C", "G", -5), ("C", "Am", 0), ("C", "F", 5), ("C", "F#", -6),
                                             ("Em", "Am", 5), ("Dm", "F", 0), ("C", "D", 2), ("G", "C", 5), ("Am", "G", -5), ("Am", "D", 2), ("F#m", "Am", 3)]
        var tbad: [String] = []
        for (a, b, want) in table {
            let got = Keys.matchSemis(from: Keys.parse(a)!, to: Keys.parse(b)!)
            if got != want { tbad.append("\(a)→\(b) \(got) want \(want)") }
        }
        let all = (0..<24).allSatisfy { f in (0..<24).allSatisfy { t in
            let s = Keys.matchSemis(from: f, to: t)
            return (-6...5).contains(s) && Keys.camelot(Keys.transpose(f, s))!.dropLast() == Keys.camelot(t)!.dropLast()
        } }
        check(tbad.isEmpty && all, "Keys.matchSemis: table of \(table.count) (Am→C 0, Am→Em -5, C→G -5, tritone -6) + all 576 land on the deck's number \(tbad)")

        // resolve order (lead, v0.5 merge): user > name > audio (conf ≥ 0.5)
        var it = Library.Item(path: "/x/a.wav", name: "A", file: "a.wav", dur: 8, kind: "loop", bpm: nil, bars: nil, peaks: [],
                              nameKind: "loop", nameBpm: nil, nameBars: nil, nameKey: Keys.parse("Dm"))
        var noName = Library.Item(path: "/x/c.wav", name: "C", file: "c.wav", dur: 8, kind: "loop", bpm: nil, bars: nil, peaks: [],
                                  nameKind: "loop", nameBpm: nil, nameBars: nil, nameKey: nil)
        noName.resolve(audio: nil, key: Analysis.KeyResult(key: 4, conf: 0.8), fix: LoopMeta.Fix())
        let na = (noName.key, noName.keyFrom)
        noName.resolve(audio: nil, key: Analysis.KeyResult(key: 4, conf: 0.3), fix: LoopMeta.Fix())
        check(na == (4, "audio") && noName.key == nil, "Item key: no name key → audio when sure (0.8), nothing when unsure (0.3)")
        it.resolve(audio: nil, key: Analysis.KeyResult(key: 4, conf: 0.8), fix: LoopMeta.Fix(key: 2))
        let u = (it.key, it.keyFrom)
        it.resolve(audio: nil, key: Analysis.KeyResult(key: 4, conf: 0.8), fix: LoopMeta.Fix())
        let a = (it.key, it.keyFrom)
        it.resolve(audio: nil, key: Analysis.KeyResult(key: 4, conf: 0.3), fix: LoopMeta.Fix())
        let n = (it.key, it.keyFrom), j = it.json
        check(u == (2, "user") && a == (Keys.parse("Dm"), "name") && n == (Keys.parse("Dm"), "name")
              && j["key"] as? String == "Dm" && j["keyN"] as? Int == 11 && j["camelot"] as? String == "7A" && j["keyFrom"] as? String == "name",
              "Item key: user > name > audio (file-name tags beat the audio guess); json key/keyN/camelot/keyFrom")
        var none = it; none.resolve(audio: nil, key: nil, fix: LoopMeta.Fix())
        let nj = Library.Item(path: "/x/b.wav", name: "B", file: "b.wav", dur: 8, kind: "loop", bpm: nil, bars: nil, peaks: [],
                              nameKind: "loop", nameBpm: nil, nameBars: nil, nameKey: nil).json
        check(nj["key"] is NSNull && nj["keyN"] is NSNull && nj["camelot"] is NSNull && nj["keyFrom"] is NSNull && none.keyFrom == "name",
              "Item key: no key anywhere → nulls in json")

        // LoopMeta: fix set / clear, key cache follows mtime
        let m = LoopMeta.shared, p = "/tmp/mf3d-ec-fake-\(getpid()).wav"
        m.setFix(p, key: .some(5)); let f1 = m.fix(p).key
        m.setFix(p, key: .some(99)); let f2 = m.fix(p).key
        m.setFix(p, key: .some(nil)); let f3 = m.fix(p).key
        m.storeAudio(p, mtime: 10, nil); m.storeKey(p, mtime: 10, Analysis.KeyResult(key: 7, conf: 0.9))
        let k1 = m.key(p, mtime: 10)?.key, an1 = m.keyAnalysed(p, mtime: 10)
        m.storeAudio(p, mtime: 11, nil); let k2 = m.key(p, mtime: 11), an2 = m.keyAnalysed(p, mtime: 11)
        m.storeKey(p, mtime: 11, nil); let an3 = m.keyAnalysed(p, mtime: 11)
        check(f1 == 5 && f2 == nil && f3 == nil && k1 == 7 && an1 && k2 == nil && !an2 && an3,
              "LoopMeta: setFix(key:) sets / rejects 99 / clears; key cache dropped on a new mtime; 'nothing found' still counts as analysed")
    }

    // MARK: key detection on synthesized chord loops
    /// I-IV-V-I (minor: i-iv-V-i), 2 s per chord: triad around middle C + bass root, harmonics 1-5, a soft hat every 8th.
    static func chordLoop(root: Int, minor: Bool, seconds: Double = 8, sr: Double = 44_100) -> [Float] {
        let n = Int(seconds * sr), third = minor ? 3 : 4
        let chords: [[Int]] = [[0, third, 7], [5, minor ? 8 : 9, 12], [7, 11, 14], [0, third, 7]]
        let tonic = 57 + (root + 3) % 12   // tonic MIDI 57-68
        var x = [Float](repeating: 0, count: n)
        var seed: UInt32 = 12345 &+ UInt32(root * 2 + (minor ? 1 : 0))
        func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) * 2 - 1 }
        let seg = n / 4
        for (ci, ch) in chords.enumerated() {
            let notes = ch.map { tonic + $0 } + [tonic - 24 + ch[0]]
            for (ni, m) in notes.enumerated() {
                let f = 440 * pow(2, Double(m - 69) / 12), amp = ni == 3 ? 0.35 : 0.2
                for i in 0..<seg {
                    let t = Double(i) / sr, envl = min(1, t / 0.01) * min(1, Double(seg - i) / sr / 0.05) * exp(-t * 0.6)
                    var s = 0.0
                    for h in 1...5 { s += sin(2 * .pi * f * Double(h) * t) / Double(h) }
                    x[ci * seg + i] += Float(amp * envl * s)
                }
            }
        }
        let hat = Int(0.25 * sr)
        for s in stride(from: 0, to: n, by: hat) { var prev: Float = 0
            for i in 0..<min(Int(0.04 * sr), n - s) { let w = noise(); x[s + i] += (w - prev) * 0.05 * Float(exp(-Double(i) / sr / 0.01)); prev = w } }
        let top = x.map(abs).max() ?? 1
        return top > 0 ? x.map { $0 / top * 0.6 } : x
    }

    static func writeWav(_ x: [Float], _ u: URL, sr: Double = 44_100, channels: Int = 1) -> Bool {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: AVAudioChannelCount(channels)),
              let f = try? AVAudioFile(forWriting: u, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count)) else { return false }
        b.frameLength = AVAudioFrameCount(x.count)
        for c in 0..<channels { x.withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: x.count) } }
        return (try? f.write(from: b)) != nil
    }

    static func ecDetect(_ tmp: URL) {
        let keys = ["C", "G", "Eb", "A", "Am", "Em", "F#m", "Cm"].map { Keys.parse($0)! }
        var right = Array(repeating: 0, count: Analysis.profiles.count), lines: [String] = [], confs: [Double] = []
        var firstURL: URL?
        for k in keys {
            let u = tmp.appendingPathComponent("chords_\(Keys.name(k)!).wav")
            guard writeWav(chordLoop(root: Keys.root(k), minor: k % 2 == 1), u) else { check(false, "write synth \(u.lastPathComponent)"); return }
            if firstURL == nil { firstURL = u }
            guard let a = Analysis.readMono(u), let c = Analysis.chroma(a.x, sr: a.sr) else { lines.append("\(Keys.name(k)!): nil"); continue }
            var got: [String] = []
            for p in Analysis.profiles.indices {
                let r = Analysis.matchKey(c, profile: p)
                if r?.key == k { right[p] += 1 }
                if p == Analysis.keyProfile { confs.append(r?.conf ?? 0) }
                got.append(r.map { Keys.name($0.key)! } ?? "nil")
            }
            lines.append("\(Keys.name(k)!)→\(got.joined(separator: "/"))")
        }
        let names = Analysis.profiles.map(\.name).joined(separator: " / ")
        print("  key synth (\(names)): \(lines.joined(separator: ", "))")
        print("  key synth score: " + Analysis.profiles.indices.map { "\(Analysis.profiles[$0].name) \(right[$0])/\(keys.count)" }.joined(separator: ", ")
              + "; conf (\(Analysis.profiles[Analysis.keyProfile].name)) \(confs.map { String(format: "%.2f", $0) }.joined(separator: " "))")
        let mine = right[Analysis.keyProfile]
        check(mine * 6 >= keys.count * 5, "detectKey: \(mine)/\(keys.count) synth I-IV-V-I loops exact (relative / fifth = wrong), \(Analysis.profiles[Analysis.keyProfile].name)")
        check(Analysis.detectKey(firstURL!)?.key == keys[0], "detectKey(url) = C on the C loop")

        // 64 s stereo file: time it (decode + chroma + match)
        let long = tmp.appendingPathComponent("long.wav")
        let loop = chordLoop(root: 7, minor: false)
        if writeWav(Array((0..<8).map { _ in loop }.joined()), long, channels: 2) {
            let t0 = Date(); let r = Analysis.detectKey(long); let ms = Int(Date().timeIntervalSince(t0) * 1000)
            check(r?.key == Keys.parse("G") && ms < 3000, "detectKey 64 s stereo 44.1 kHz: \(r.map { Keys.label($0.key) } ?? "nil") in \(ms) ms")
        } else { check(false, "write 64 s file") }

        // silence / too short → nil
        let sil = tmp.appendingPathComponent("silence.wav"), short = tmp.appendingPathComponent("short.wav")
        _ = writeWav([Float](repeating: 0, count: 44_100 * 3), sil); _ = writeWav(Array(loop.prefix(44_100)), short)
        check(Analysis.detectKey(sil) == nil && Analysis.detectKey(short) == nil && Analysis.detectKey(tmp.appendingPathComponent("nope.wav")) == nil,
              "detectKey: silent / 1 s / missing file → nil")

        // the library path: no key in the name → audio key; cached after the first look
        let named = tmp.appendingPathComponent("loop_120bpm.wav")
        try? FileManager.default.copyItem(at: firstURL!, to: named)
        let it = Library.resolved(named, analyse: true), mt = LoopMeta.mtime(named.path)
        let cached = LoopMeta.shared.keyAnalysed(named.path, mtime: mt), quick = Library.resolved(named, analyse: false)
        check(it?.key == 0 && it?.keyFrom == "audio" && cached && quick?.keyFrom == "audio",
              "Library.resolved: C loop, no key in the name → key \(it?.key.map(Keys.label) ?? "nil") from \(it?.keyFrom ?? "nil"), cached in library-meta")
    }

    // MARK: transients
    static func ecOnsets() {
        let sr = 44_100.0
        var seed: UInt32 = 777
        func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) * 2 - 1 }
        func buffer(_ x: [Float]) -> AVAudioPCMBuffer {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
            let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(x.count))!
            b.frameLength = AVAudioFrameCount(x.count)
            for c in 0..<2 { x.withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: x.count) } }
            return b
        }
        func score(_ want: [Double], _ got: [(at: Double, strength: Double)], tol: Double) -> (hit: Int, worst: Double, extra: Int) {
            var used = Set<Int>(), worst = 0.0, hit = 0
            for w in want {
                if let j = got.indices.filter({ !used.contains($0) }).min(by: { abs(got[$0].at - w) < abs(got[$1].at - w) }), abs(got[j].at - w) <= tol {
                    used.insert(j); hit += 1; worst = max(worst, abs(got[j].at - w))
                }
            }
            return (hit, worst, got.count - used.count)
        }

        // 1. clicks at uneven times and levels over a quiet noise floor
        var x = (0..<Int(8 * sr)).map { _ in noise() * 0.0005 }
        let gaps = [0.21, 0.37, 0.12, 0.5, 0.08, 0.29, 0.16, 0.44]
        var times: [Double] = [], t = 0.3, i = 0
        while t < 7.6 { times.append(t); t += gaps[i % gaps.count]; i += 1 }
        for (ci, ct) in times.enumerated() {
            let s = Int(ct * sr), amp = Float([1.0, 0.3, 0.6, 0.15, 0.8][ci % 5])
            for j in 0..<Int(0.004 * sr) { x[s + j] += noise() * amp * Float(exp(-Double(j) / sr / 0.001)) }
        }
        let t0 = Date(); let got = Onsets.detect(buffer(x)); let ms = Date().timeIntervalSince(t0) * 1000
        let r = score(times, got, tol: 0.010)
        check(r.hit == times.count && r.extra == 0,
              "Onsets: click track \(r.hit)/\(times.count) within 10 ms (worst \(String(format: "%.1f", r.worst * 1000)) ms), \(r.extra) extra, \(String(format: "%.0f", ms)) ms for 8 s")
        check(got.allSatisfy { (0...1).contains($0.strength) } && zip(got, got.dropFirst()).allSatisfy { $1.at - $0.at >= 0.05 }
              && got.max(by: { $0.strength < $1.strength })?.strength == 1, "Onsets: strength 0..1 (top = 1), ≥ 50 ms apart")

        // 2. drum-ish loop: 2 bars at 120, kick 1+3, snare 2+4, hats on 8ths (quiet), starts at 0.1 s
        var d = [Float](repeating: 0, count: Int(4.3 * sr))
        var hits: [Double] = []
        for e in 0..<16 {
            let at = 0.1 + Double(e) * 0.25, s = Int(at * sr); hits.append(at)
            var prev: Float = 0
            for j in 0..<Int(0.05 * sr) { let w = noise(); d[s + j] += (w - prev) * 0.12 * Float(exp(-Double(j) / sr / 0.012)); prev = w }   // hat
            guard e % 2 == 0 else { continue }
            if (e / 2) % 2 == 0 {   // kick: 150→50 Hz sweep
                var ph = 0.0
                for j in 0..<Int(0.35 * sr) { let tt = Double(j) / sr; ph += 2 * .pi * (50 + 100 * exp(-tt / 0.03)) / sr
                    d[s + j] += Float(sin(ph) * exp(-tt / 0.12) * 0.9) }
            } else {                // snare: noise + 190 Hz body
                for j in 0..<Int(0.2 * sr) { let tt = Double(j) / sr
                    d[s + j] += Float(exp(-tt / 0.05)) * (noise() * 0.45 + Float(sin(2 * .pi * 190 * tt)) * 0.35) }
            }
        }
        let dg = Onsets.detect(buffer(d)), dr = score(hits, dg, tol: 0.010)
        if dr.extra > 0 || dr.hit < hits.count { print("  drum onsets: " + dg.map { String(format: "%.3f/%.2f", $0.at, $0.strength) }.joined(separator: " ")) }
        check(dr.hit == hits.count && dr.extra == 0,
              "Onsets: drum loop \(dr.hit)/\(hits.count) hits within 10 ms (worst \(String(format: "%.1f", dr.worst * 1000)) ms), \(dr.extra) extra")
        check(Onsets.detect(buffer([Float](repeating: 0, count: Int(2 * sr)))).isEmpty, "Onsets: silence → none")
    }

    /// Info only (OPENPAD_EC_REAL=1): what detectKey says about a few real files in ~/Music/OpenPad Sounds (read only).
    static func ecReal() {
        guard ProcessInfo.processInfo.environment["OPENPAD_EC_REAL"] != nil else { return }
        let env = ProcessInfo.processInfo.environment, dir = env["OPENPAD_EC_DIR"] ?? Library.defaultFolder
        let urls = Library.files(in: URL(fileURLWithPath: dir)).prefix(Int(env["OPENPAD_EC_REAL"]!) ?? 6)
        var named = 0, exact = 0, near = 0, par = 0, sure = 0, sureExact = 0
        for u in urls {
            let t0 = Date(), r = Analysis.detectKey(u, maxSeconds: env["OPENPAD_EC_SECONDS"].flatMap(Double.init) ?? 64), ms = Int(Date().timeIntervalSince(t0) * 1000)
            let nk = Library.item(u, peaks: [])?.nameKey
            var tag = ""
            if let nk, let r {
                named += 1; let s = Keys.matchSemis(from: r.key, to: nk)
                if r.key == nk { exact += 1; tag = "exact" } else if Keys.root(r.key) == Keys.root(nk) { par += 1; tag = "parallel" } else if r.key / 2 == nk / 2 || abs(s) == 5 || (s == 0) { near += 1; tag = "near" } else { tag = "off" }
                if r.conf >= Library.minKeyConf { sure += 1; if r.key == nk { sureExact += 1 } }
            }
            print("  INFO real \(u.lastPathComponent.prefix(48)): \(r.map { "\(Keys.label($0.key)) conf \(String(format: "%.2f", $0.conf))" } ?? "nil") · name says \(nk.map(Keys.label) ?? "-") \(tag) · \(ms) ms")
        }
        if named > 0 { print("  INFO real: \(exact)/\(named) exact, \(near) relative/fifth, \(par) parallel; conf ≥ \(Library.minKeyConf): \(sureExact)/\(sure) exact") }
    }
}

import Foundation
import Darwin

// Self-checks for OSC parse/encode, the UDP receiver, and the djay deck state (fed the real capture).
extension Smoke {
    static func runDjayUnits() {
        func m(_ a: String, _ args: OSCArg...) -> OSCMessage { OSCMessage(address: a, args: args) }

        // 1. encode → parse round trip, one per tag (+ mixed + no args)
        let trips: [OSCMessage] = [
            m("/f", .float(0.5)), m("/f/neg", .float(-128.25)), m("/i", .int(-7)), m("/s", .string("Résumé")),
            m("/s/pad4", .string("abc")), m("/T", .bool(true)), m("/F", .bool(false)), m("/N", .none),
            m("/b", .blob(Data([1, 2, 3, 4, 5]))), m("/none"), m("/djay/turntable1/song/title", .string("x"), .float(1), .int(2), .bool(true), .none, .blob(Data())),
        ]
        for t in trips {
            let back = OSC.parse(OSC.encode(t))
            check(back == [t], "OSC round trip \(t.address) \(t.args.map { "\($0)" }.joined(separator: " ").prefix(40))")
        }
        // tags encode never makes: d h S I
        var raw = Data("/x\0\0,dhSI\0\0\0".utf8)
        withUnsafeBytes(of: (2.5).bitPattern.bigEndian) { raw.append(contentsOf: $0) }
        withUnsafeBytes(of: Int64(-5_000_000_000).bigEndian) { raw.append(contentsOf: $0) }
        raw.append(contentsOf: Array("hey\0".utf8))
        check(OSC.parse(raw) == [m("/x", .float(2.5), .int(-5_000_000_000), .string("hey"), .none)], "OSC parse d h S I")
        check(OSC.parse(Data("/e\0\0,\0\0\0".utf8)) == [m("/e")], "OSC type tag \",\" = no args")

        // 2. bundles (nested)
        func bundle(_ parts: [Data]) -> Data {
            var d = Data("#bundle\0".utf8); d.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
            for p in parts { withUnsafeBytes(of: UInt32(p.count).bigEndian) { d.append(contentsOf: $0) }; d.append(p) }
            return d
        }
        let a = m("/a", .float(1)), b = m("/b", .string("two")), c = m("/c")
        let nested = bundle([OSC.encode(a), bundle([OSC.encode(b), OSC.encode(c)])])
        check(OSC.parse(nested) == [a, b, c], "OSC nested #bundle → 3 messages in order")
        check(OSC.parse(bundle([])) == [], "OSC empty bundle → []")

        // 3. garbage never crashes; truncated → []
        let full = OSC.encode(m("/djay/turntable1/song/title", .string("Night Drive"), .float(128), .blob(Data([9, 9, 9]))))
        var truncOK = true
        for n in 0..<full.count where !OSC.parse(full.prefix(n)).isEmpty { truncOK = false }
        let nb = nested.prefix(nested.count - 4)
        check(truncOK && OSC.parse(nb).isEmpty && OSC.parse(Data()).isEmpty, "OSC every truncated prefix (\(full.count) cuts) + cut bundle → []")
        var rng = SystemRandomNumberGenerator(), parsed = 0
        let t0 = Date()
        for k in 0..<2000 {
            var d: Data
            switch k % 4 {
            case 0: d = Data((0..<Int.random(in: 0...96, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            case 1: d = Data("/r\0\0,".utf8) + Data((0..<Int.random(in: 0...40, using: &rng)).map { _ in [UInt8(ascii: "f"), UInt8(ascii: "s"), UInt8(ascii: "b"), 0, 0xFF][Int.random(in: 0...4, using: &rng)] })
            case 2: d = Data("#bundle\0".utf8) + Data((0..<Int.random(in: 0...64, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            default: d = nested; for _ in 0..<3 { d[Int.random(in: 0..<d.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            }
            parsed += OSC.parse(d).count
        }
        check(true, "OSC fuzz 2,000 random/mutated buffers, no crash (\(parsed) msgs parsed, \(Int(Date().timeIntervalSince(t0) * 1000)) ms)")

        // 4. keys
        let wantKeys = ["C", "Am", "Db", "Bbm", "D", "Bm", "Eb", "Cm", "E", "C#m", "F", "Dm", "F#", "Ebm", "G", "Em", "Ab", "Fm", "A", "F#m", "Bb", "Gm", "B", "G#m"]
        check((0..<24).map { DjayState.keyName($0) ?? "-" } == wantKeys && DjayState.keyName(-1) == nil && DjayState.keyName(24) == nil, "key names: all 24 + out of range → nil")
        let cam = [(0, "8B"), (1, "8A"), (4, "10B"), (11, "7A"), (3, "3A"), (14, "9B"), (12, "2B"), (23, "1A")]
        check(cam.allSatisfy { DjayState.camelot($0.0) == $0.1 } && DjayState.camelot(-1) == nil, "Camelot: C 8B, Am 8A, D 10B, Dm 7A, Bbm 3A, G 9B, F# 2B, G#m 1A")
        // every key and its relative share a number; a fifth up = +1
        check((0..<12).allSatisfy { DjayState.camelot($0 * 2)!.dropLast() == DjayState.camelot($0 * 2 + 1)!.dropLast() }, "Camelot: relative minor shares the number")

        // 5. unescape
        check(DjayState.unescape("Caf\\303\\251") == "Café", "unescape \\303\\251 → é")
        check(DjayState.unescape("a\\\\b") == "a\\b", "unescape \\\\ → one backslash")
        check(DjayState.unescape("plain") == "plain" && DjayState.unescape("end\\") == "end\\" && DjayState.unescape("\\9xx") == "\\9xx", "unescape leaves plain text + lone backslashes")
        check(DjayState.unescape("\\342\\200\\231") == "\u{2019}", "unescape 3-byte UTF-8 (’)")

        // 6. de-dupe + parsing rules
        let st = DjayState()
        let e1 = st.apply(m("/djay/turntable1/song/title", .string("Song"))), e2 = st.apply(m("/djay/turntable1/song/title", .string("Song")))
        check(e1 == [.track(deck: 1)] && e2.isEmpty, "de-dupe: same title twice → one .track")
        _ = st.apply(m("/djay/turntable1/playback/segment/type", .string("Drop")))
        let es = st.apply(m("/djay/turntable1/playback/segment/type"))
        check(es == [.section(deck: 1, now: nil, next: nil)] && st.deck(1)?.segment == nil, "empty segment (no args) → .section now nil")
        _ = st.apply(m("/djay/turntable1/loop/beats", .string("4")))
        check(st.deck(1)?.loopBeats == 4.0, "loop/beats string \"4\" → 4.0")
        let pl = st.apply(m("/djay/turntable2/playback/playing", .float(1))) + st.apply(m("/djay/turntable2/playback/playing", .float(1)))
        check(pl == [.playing(deck: 2, true)], "playing as float 1.0 → true, re-send = no event")
        check(st.apply(m("/djay/turntable1/playback/barPhase", .float(1))).isEmpty, "no .position for an unloaded deck")
        _ = st.apply(m("/djay/turntable1/song/loaded", .float(1))); _ = st.apply(m("/djay/turntable1/playback/bar", .float(3)))
        check(st.apply(m("/djay/turntable1/playback/barPhase", .float(2.5))) == [.position(deck: 1, trackBeat: 10.5)], ".position uses the latest bar (bar 3 + 2.5 = beat 10.5)")
        let before = st.messages
        check(st.apply(m("/djay/turntable9/song/title", .string("x"))).isEmpty && st.apply(m("/djay/mixer/turntable1/eq/low", .float(0.2))).isEmpty && st.messages == before + 2,
              "unknown/ignored addresses: no event, still counted")
        check(st.apply(m("/other/thing", .float(1))).isEmpty && st.messages == before + 2, "non-/djay address ignored, not counted")

        let nanEv = st.apply(m("/djay/turntable1/playback/bpm", .float(.nan))) + st.apply(m("/djay/turntable1/playback/bar", .float(.infinity)))
            + st.apply(m("/djay/turntable1/song/key", .float(-.infinity))) + st.apply(m("/djay/turntable1/song/title", .float(3)))
        check(nanEv.isEmpty && st.deck(1)?.bar == 3 && st.deck(1)?.title == "Song" && OSCArg.string("nan").number == nil,
              "NaN / inf / non-string title: ignored, no crash, no event")
        check(st.apply(m("/djay/turntable+1/song/title", .string("x"))).isEmpty && st.apply(m("/djay/turntable01/song/title", .string("x"))).isEmpty, "deck name must be turntable1-4 exactly")

        // 7. gain + pickLive
        func setup(_ pairs: [(String, OSCArg)]) -> DjayState {
            let s = DjayState(); for (a, v) in pairs { _ = s.apply(m(a, v)) }; return s
        }
        let both: [(String, OSCArg)] = [("/djay/turntable1/song/loaded", .float(1)), ("/djay/turntable2/song/loaded", .float(1)),
                                        ("/djay/turntable1/playback/playing", .float(1)), ("/djay/turntable2/playback/playing", .float(1))]
        let s1 = setup(both)
        check(s1.gain(1) == 1 && s1.gain(2) == 1 && s1.pickLive(current: 2) == 2 && s1.pickLive(current: 1) == 1, "center crossfader, both full → keep current")
        check(s1.pickLive(current: nil) == 1, "no current, tie → lowest deck")
        let s2 = setup(both + [("/djay/mixer/crossfader", .float(0.9))])
        check(abs(s2.gain(1) - 0.2) < 1e-9 && s2.gain(2) == 1 && s2.pickLive(current: 1) == 2, "crossfader 0.9 → deck 2 wins (gain 1 \(s2.gain(1)), 2 \(s2.gain(2)))")
        let s2b = setup(both + [("/djay/mixer/crossfader", .float(0.6))])
        check(s2b.pickLive(current: 1) == 1, "crossfader 0.6 (gain 0.8 vs 1.0, inside +0.3) → keep deck 1")
        let s3 = setup(both + [("/djay/turntable1/playback/playing", .float(0))])
        check(s3.pickLive(current: 1) == 2, "current stops → the other playing deck")
        let s4 = setup(both + [("/djay/turntable1/playback/playing", .float(0)), ("/djay/turntable2/playback/playing", .float(0))])
        check(s4.pickLive(current: 2) == 2 && s4.pickLive(current: nil) == nil, "nobody playing → keep last; nil if never")
        let s5 = setup(both + [("/djay/mixer/turntable2/lineFader", .float(0)), ("/djay/turntable1/playback/playing", .float(0))])
        check(s5.gain(2) == 0 && s5.pickLive(current: 1) == 1 && s5.pickLive(current: nil) == nil, "cueing deck (lineFader 0) never steals")
        let s6 = setup(both + [("/djay/mixer/crossfader", .float(0))])
        check(s6.gain(2) == 0 && s6.pickLive(current: 2) == 1, "crossfader hard left → deck 2 silent, deck 1 takes over")

        runDjayCapture()
        runOSCReceiverLive()
    }

    /// Feed the real djay Pro 6 capture (OPENPAD_DJAY_CAPTURE; skipped when missing) through encode → parse → DjayState.
    static func runDjayCapture() {
        let path = ProcessInfo.processInfo.environment["OPENPAD_DJAY_CAPTURE"]
            ?? FileManager.default.currentDirectoryPath + "/fixtures/djay-osc-capture.tsv"
        guard let raw = FileManager.default.contents(atPath: path) else { print("SKIP djay capture not found: \(path)"); return }
        let t0 = Date()
        let text = String(decoding: raw, as: UTF8.self)
        var rows: [OSCMessage] = []; rows.reserveCapacity(340_000)
        var bad = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard f.count == 4 else { bad += 1; continue }
            let tag = f[2].dropFirst(), json = f[3]
            var args: [OSCArg] = []
            if tag.isEmpty {
            } else if tag.allSatisfy({ $0 == "f" }) {
                args = json.dropFirst().dropLast().split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)).map(OSCArg.float) }
            } else if let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] {
                for (t, v) in zip(tag, arr) {
                    switch t {
                    case "s", "S": args.append(.string(v as? String ?? ""))
                    case "i", "h": args.append(.int((v as? NSNumber)?.intValue ?? 0))
                    case "T", "F": args.append(.bool(t == "T"))
                    default: args.append(.float((v as? NSNumber)?.doubleValue ?? 0))
                    }
                }
            }
            guard args.count == tag.count else { bad += 1; continue }
            rows.append(OSCMessage(address: String(f[1]), args: args))
        }
        let tRead = Date()

        let st = DjayState()
        var sections: [String] = [], lastNow: String?? = .none, sectionAt: [(Int, Double)] = []
        var live: Int? = nil, d1Started = false, liveBad: String? = nil, wire = 0
        for (k, r) in rows.enumerated() {
            let msgs = OSC.parse(OSC.encode(r)); wire += msgs.count     // through real bytes, like the socket path
            for msg in msgs {
                for e in st.apply(msg) {
                    if case .section(1, let now, _) = e {
                        let d = st.deck(1)!
                        sectionAt.append((d.bar, d.barPhase))
                        if lastNow != .some(now) { lastNow = .some(now); if let n = now { sections.append(n) } }
                    }
                    if case .playing(1, true) = e { d1Started = true }
                }
            }
            live = st.pickLive(current: live)
            if d1Started, live != 1, liveBad == nil {
                let d2 = st.deck(2)!
                liveBad = "row \(k + 1) \(r.address): live \(live.map(String.init) ?? "nil"), xf \(st.crossfader), gain1 \(st.gain(1)), gain2 \(st.gain(2)), d2 playing \(d2.playing)"
            }
        }
        let tApply = Date()
        let d1 = st.deck(1)!, d2 = st.deck(2)!
        check(bad == 0 && rows.count == 330_467 && wire == rows.count && st.messages == rows.count,
              "capture: \(rows.count) rows → \(st.messages) messages counted (bad rows \(bad))")
        check(!d1.title.isEmpty && !d1.artist.isEmpty && d1.songKey == 11 && d1.songBpm == 128,
              "capture deck 1: \(d1.title) / \(d1.artist) / key \(d1.songKey) \(DjayState.keyName(d1.songKey) ?? "-") \(DjayState.camelot(d1.songKey) ?? "-") / \(d1.songBpm) BPM")
        check(!d2.title.isEmpty && d2.songKey == 4 && DjayState.keyName(4) == "D",
              "capture deck 2: \(d2.title) / key \(d2.songKey) \(DjayState.keyName(d2.songKey) ?? "-") \(DjayState.camelot(d2.songKey) ?? "-")")
        let wantSec = ["Intro", "Chorus", "Drop", "Verse", "Chorus", "Verse", "Chorus", "Drop", "Groove", "Outro"]
        check(sections == wantSec, "capture deck 1 sections: \(sections.joined(separator: " → "))")
        let lines: Set<Int> = [1, 9, 17, 25, 33, 41, 49, 65, 73, 89, 97]
        let off = sectionAt.filter { !lines.contains($0.0) || $0.1 >= 0.05 }
        check(!sectionAt.isEmpty && off.isEmpty, "capture: all \(sectionAt.count) deck-1 section events on an 8-bar line, barPhase < 0.05 (bars \(Set(sectionAt.map { $0.0 }).sorted().map(String.init).joined(separator: ",")))\(off.isEmpty ? "" : " OFF: \(off)")")
        check(d1Started && liveBad == nil && live == 1, "capture: live deck stays 1 from deck 1 play to the end\(liveBad.map { " — FIRST MISS \($0)" } ?? "")")
        print(String(format: "     capture timing: read+build %.2f s, encode+parse+apply %.2f s", tRead.timeIntervalSince(t0), tApply.timeIntervalSince(tRead)))
    }

    /// Real UDP: 3 packets (one a bundle) to our port, a 2nd receiver on the same port must fail, stop/start re-binds.
    static func runOSCReceiverLive() {
        let port = UInt16(39000 + Int(getpid()) % 1000)
        let r = OSCReceiver(port: port), lock = NSLock()
        var got: [OSCMessage] = [], stamps: [Int64] = [], packets = 0
        r.onPackets = { ms, at in lock.lock(); got += ms; stamps.append(at); packets += 1; lock.unlock() }
        let err = r.start()
        check(err == nil, "OSCReceiver listens on 127.0.0.1:\(port) (\(err ?? "ok"))")
        guard err == nil else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var to = sockaddr_in(); to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); to.sin_family = sa_family_t(AF_INET)
        to.sin_port = port.bigEndian; to.sin_addr.s_addr = inet_addr("127.0.0.1")
        func send(_ d: Data) {
            _ = d.withUnsafeBytes { p in withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p.baseAddress, d.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
        }
        let a = OSCMessage(address: "/djay/turntable1/playback/bar", args: [.float(9)])
        let b = OSCMessage(address: "/djay/turntable1/loop/beats", args: [.string("4")])
        let c = OSCMessage(address: "/djay/turntable1/playback/segment/type", args: [])
        var bun = Data("#bundle\0".utf8); bun.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
        for p in [OSC.encode(b), OSC.encode(c)] { withUnsafeBytes(of: UInt32(p.count).bigEndian) { bun.append(contentsOf: $0) }; bun.append(p) }
        let sentAt = LinkClock.micros(fromHost: mach_absolute_time())
        send(OSC.encode(a)); send(Data("garbage!".utf8)); send(bun)
        for _ in 0..<100 { lock.lock(); let n = got.count; lock.unlock(); if n >= 3 { break }; usleep(10_000) }
        lock.lock(); let gotNow = got, st = stamps, pk = packets; lock.unlock()
        check(gotNow == [a, b, c] && pk == 2, "OSCReceiver got 3 messages over UDP (2 good packets + 1 garbage dropped)")
        check(st.allSatisfy { $0 >= sentAt && $0 - sentAt < 500_000 }, "OSCReceiver timestamps = Link µs at receive (+\(st.map { String($0 - sentAt) }.joined(separator: ", ")) µs)")
        let r2 = OSCReceiver(port: port), e2 = r2.start()
        check(e2 == "port \(port) is busy", "2nd receiver on the same port → \"\(e2 ?? "nil")\"")
        r.stop()
        let e3 = r2.start()
        check(e3 == nil, "after stop() the port is free again (\(e3 ?? "ok"))")
        r2.stop()
        let e4 = r.start(); r.stop()
        check(e4 == nil, "stopped receiver can start() again")
        close(fd)
    }
}

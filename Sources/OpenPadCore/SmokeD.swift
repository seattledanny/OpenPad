import Foundation
import CoreMIDI

// v0.4: end-to-end djay OSC checks. Replays the real djay Pro 6 capture over UDP into the
// Engine and checks the live state against what was sent.

/// Listens to "OpenPad Out" (+ test suffix) on its own client, so it never touches Smoke.run's SimPort.
final class OutTap {
    private var client = MIDIClientRef(), port = MIDIPortRef()
    private(set) var got: [(host: UInt64, msg: MIDIMsg)] = []
    init() {
        MIDIClientCreateWithBlock("OpenPad djay tap" as CFString, &client, nil)
        MIDIInputPortCreateWithProtocol(client, "djay-tap" as CFString, ._1_0, &port) { [weak self] l, _ in
            let m = SimPort.parse(l), h = mach_absolute_time(); DispatchQueue.main.async { self?.got += m.map { (h, $0) } } }
    }
    func connect() -> Bool {
        for i in 0..<MIDIGetNumberOfSources() { let s = MIDIGetSource(i); if MIDI.name(s) == TestPorts.out { MIDIPortConnectSource(port, s, nil); return true } }
        return false
    }
    func clear() { got.removeAll() }
    func close() { MIDIPortDispose(port); MIDIClientDispose(client) }
}

extension Smoke {
    static var djayCapturePath: String {
        ProcessInfo.processInfo.environment["OPENPAD_DJAY_CAPTURE"]
            ?? FileManager.default.currentDirectoryPath + "/fixtures/djay-osc-capture.tsv"
    }

    /// `openpad-test replay <port> <from> <to>`: only send the capture (for checking DjayReplay with tools/osc-listen.py).
    public static func replayOnly(port: UInt16, from: Double, to: Double) -> Int32 {
        let r = DjayReplay(path: djayCapturePath, port: port, from: from, to: to)
        if let err = r.loadError { print("FAILED: \(err)"); return 1 }
        print("replaying \(r.windowCount) packets (\(String(format: "%.1f-%.1f", from, to)) s) to 127.0.0.1:\(port)")
        r.start()
        while !r.done { usleep(50_000) }
        if let err = r.runError { print("FAILED: \(err)"); return 1 }
        let l = r.lateMs
        print(String(format: "DONE · sent %d · late p50 %.2f ms, p95 %.2f ms, max %.2f ms", r.sent, l.p50, l.p95, l.max))
        return r.sent > 0 ? 0 : 1
    }

    /// `openpad-test djay`: only the djay replay, the full window (~3.5 min).
    public static func runDjay() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " \(getpid())", 1)
        let tmp = NSTemporaryDirectory() + "openpad-test-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        print("OpenPad djay replay test \(versionLabel)")
        let e = Engine()
        spin(0.5)
        guard runDjayReplay(e, full: true) else { print("SKIPPED (nothing tested)"); return 1 }
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    /// false = skipped (built without the lead's clock).
    @discardableResult static func runDjayReplay(_ e: Engine, full: Bool) -> Bool {
        print("── djay OSC replay (\(full ? "full 53-255 s" : "short 66-92 s")) ──")
        func num(_ a: Any?) -> Double? { (a as? NSNumber)?.doubleValue }
        func int(_ a: Any?) -> Int? { (a as? NSNumber)?.intValue }
        func wrap4(_ x: Double) -> Double { var d = x.truncatingRemainder(dividingBy: 4); if d >= 2 { d -= 4 }; if d < -2 { d += 4 }; return d }
        func pct(_ s: [Double], _ p: Double) -> Double { s.isEmpty ? .nan : s[min(s.count - 1, Int(Double(s.count) * p))] }
        let bpm = 128.0, beatSec = 60 / bpm
        let (from, to) = full ? (53.0, 255.0) : (66.0, 92.0)
        let port = 39500 + Int(getpid()) % 400

        // lights pad for the section action (first "lights" pad of the viewed device)
        let dev = e.cfg.viewId
        var lightsPad: (b: Int, i: Int)?
        for b in 1...4 { for i in 0..<16 where lightsPad == nil && e.cfg.pad(b, i, device: dev)["type"] as? String == "lights" { lightsPad = (b, i) } }
        check(lightsPad != nil, "djay: default config has a lights pad for the section action")
        let lp = lightsPad ?? (3, 0)
        let padKey = Config.key(dev, lp.b, lp.i)
        let lightsCh = e.cfg.lightsChannel + e.cfg.outBase(dev), lightsNote = e.cfg.outNote(dev, lp.b, lp.i)

        // clock → djay on our own port; section action Drop → lights pad
        let oldPort = (e.cfg.root["clock"] as? JSON)?["oscPort"] ?? 10000
        e.command(["cmd": "clockSet", "patch": ["oscPort": port, "dropFx": true]])   // ring fx on: checked in (g)
        e.command(["cmd": "clock", "source": "djay"])
        e.command(["cmd": "sectionAction", "section": "Drop", "pad": padKey])
        spin(0.3)
        let ck = e.cfg.root["clock"] as? JSON ?? [:]
        check(ck["source"] as? String == "djay" && int(ck["oscPort"]) == port, "djay: config.clock source djay, oscPort \(port) (\(ck))")
        check(((ck["sectionActions"] as? JSON)?["Drop"] as? String) == padKey, "djay: sectionActions Drop → \(padKey)")
        let dj0 = e.liveState()["djay"] as? JSON ?? [:]
        check(dj0["listening"] as? Bool == true && (dj0["error"] == nil || dj0["error"] is NSNull),
              "djay: listening on \(port), no error (\(dj0["error"] ?? "nil"))")

        let tap = OutTap(); var tapOK = tap.connect(); for _ in 0..<20 where !tapOK { spin(0.1); tapOK = tap.connect() }
        check(tapOK, "djay: listening to \(TestPorts.out)")
        spin(0.2); tap.clear()

        let r = DjayReplay(path: djayCapturePath, port: UInt16(port), from: from, to: to)
        if let err = r.loadError {
            // The capture is a recording of your own djay Pro session (research: record djay's OSC output to a .tsv);
            // none ships with the repo, so without one these checks are skipped, not failed.
            print("SKIP djay replay: \(err) (record a djay OSC capture and set OPENPAD_DJAY_CAPTURE)")
            e.command(["cmd": "clock", "source": "link"]); e.command(["cmd": "sectionAction", "section": "Drop", "pad": NSNull()])
            e.command(["cmd": "clockSet", "patch": ["oscPort": oldPort, "dropFx": false]]); tap.close(); return true
        }

        struct S {   // one sample of the engine, ~every 10 ms
            var ct = 0.0, host: UInt64 = 0
            var phase = 0.0, beatNow = 0.0, source = "", clockBar = 0
            var live: Int?, title: String?, key: String?, camelot: String?, tbpm: Double?, playing: Bool?, bar: Int?, beat: Int?
            var now: String?, next: String?, nextBar: Int?, barsToNext: Int?, rate: Double?
            var d1 = DjayReplay.Deck1()
            var whiteRings = 0
        }
        var ss: [S] = []; ss.reserveCapacity(Int((to - from) * 110))
        var jumps2: String?
        r.start()
        while !r.done {
            spin(0.01)
            let lv = e.liveState(); let h = mach_absolute_time()
            let lk = lv["link"] as? JSON ?? [:], dj = lv["djay"] as? JSON ?? [:]
            let tr = dj["track"] as? JSON, sec = dj["section"] as? JSON
            var s = S()
            s.ct = r.captureTime(host: h); s.host = h
            s.phase = Double((int(lk["beat"]) ?? 1) - 1) + (num(lk["frac"]) ?? 0); s.clockBar = int(lk["bar"]) ?? 0
            s.beatNow = e.link.beatNow(); s.source = lk["source"] as? String ?? "?"
            s.live = int(dj["live"]); s.rate = num(dj["rate"])
            s.title = tr?["title"] as? String; s.key = tr?["key"] as? String; s.camelot = tr?["camelot"] as? String
            s.tbpm = num(tr?["bpm"]); s.playing = tr?["playing"] as? Bool; s.bar = int(tr?["bar"]); s.beat = int(tr?["beat"])
            s.now = sec?["now"] as? String; s.next = sec?["next"] as? String; s.nextBar = int(sec?["nextBar"]); s.barsToNext = int(sec?["barsToNext"])
            s.d1 = r.deck1
            if let pf = e.cfg.profile("mf3d") { let wv = e.cfg.palette("mf3d")["white"] ?? -1; s.whiteRings = e.frames("mf3d", pf).filter { $0.vel == wv && $0.on }.count }
            ss.append(s)
            if full, jumps2 == nil, s.ct >= 227 { jumps2 = String(describing: e.link.djay.jumps) }
        }
        spin(0.3)
        let l = r.lateMs
        check(r.runError == nil, "djay: replay sent without socket errors (\(r.runError ?? "ok"))")
        print(String(format: "  replay: %d packets, late p50 %.2f / p95 %.2f / max %.2f ms; %d samples", r.sent, l.p50, l.p95, l.max, ss.count))
        print("  lockStats \(String(describing: e.link.djay.lockStats)) · jumps \(String(describing: e.link.djay.jumps))")

        let playStart = ss.first { $0.d1.playing }?.ct ?? .infinity
        let settle = max(from, playStart) + 1.0                                    // α-β filter gets 1 s to lock
        let playing = ss.filter { $0.d1.playing && $0.ct >= settle }
        let inLoop0: (S) -> Bool = { $0.ct >= 100.0 && $0.ct < 104.0 }

        // (a) live deck, track, source, rate
        let liveBad = playing.filter { $0.live != 1 }.count
        check(!playing.isEmpty && liveBad == 0, "djay (a): live deck = 1 while deck 1 plays (\(liveBad) of \(playing.count) samples not)")
        let mid = playing.isEmpty ? S() : playing[playing.count / 2]
        check(!(mid.title ?? "").isEmpty && mid.key == "Dm" && mid.camelot == "7A" && mid.tbpm == 128.0,
              "djay (a): track title set · Dm · 7A · 128.0 (\(mid.title ?? "nil") · \(mid.key ?? "nil") · \(mid.camelot ?? "nil") · \(mid.tbpm ?? -1))")
        check(mid.source == "djay" && e.link.source == "djay", "djay (a): clock source djay (live \(mid.source), clock \(e.link.source))")
        let rates = playing.compactMap(\.rate).sorted()
        let rate = pct(rates, 0.5)
        check(rate >= 500 && rate <= 2000, String(format: "djay (a): msg rate %.0f/s (500-2000)", rate))

        // (b0) the 1-4 bar count follows djay's bar number (lead, after the b6 shots showed 1.1 at bar 15); skip ±0.1 beat around a bar line
        let barS = playing.filter { !inLoop0($0) && $0.bar != nil && $0.phase > 0.1 && $0.phase < 3.9 }
        let barBad = barS.filter { $0.clockBar != (($0.bar! - 1) % 4 + 4) % 4 + 1 }
        check(!barS.isEmpty && barBad.count <= barS.count / 200, "djay (b0): clock bar 1-4 = djay bar (\(barBad.count) of \(barS.count) off\(barBad.first.map { ", e.g. bar \($0.bar!) → \($0.clockBar)" } ?? ""))")

        // (g) pad-ring countdown (dropFx on): white kicks only in the 4 bars before a Drop line, none far from it
        let near = playing.filter { $0.next == "Drop" && ($0.barsToNext ?? 9) >= 1 && ($0.barsToNext ?? 9) <= 2 }
        let far = playing.filter { ($0.barsToNext ?? 0) >= 6 && !inLoop0($0) && $0.now != "Drop" }
        // Baseline = white rings with no effect (pads whose own colour is white, or the hardware's off/empty look): the effect adds 4+ on top.
        let base = far.map(\.whiteRings).min() ?? 0
        print("  rings: baseline white \(base), far max \(far.map(\.whiteRings).max() ?? 0), near max \(near.map(\.whiteRings).max() ?? 0)")
        let nearHits = near.filter { $0.whiteRings >= base + 4 }.count, farHits = far.filter { $0.whiteRings > base }.count
        check(!near.isEmpty && nearHits * 10 >= near.count, "djay (g): rings kick white (short flashes, ~20% of the time) in the last 2 bars before Drop (\(nearHits) of \(near.count) samples lit)")
        check(farHits <= far.count / 100, "djay (g): no ring pulse 6+ bars from a line (\(farHits) of \(far.count))")

        // (b) bar lock vs the last deck-1 position sent (extrapolated at 128 BPM to the sample time)
        func diff(_ s: S) -> Double {
            let ref = s.d1.barPhase + (s.d1.playing ? DjayReplay.seconds(Int64(bitPattern: s.host &- s.d1.host)) * bpm / 60 : 0)
            return wrap4(s.phase - ref)
        }
        let inLoop: (S) -> Bool = { $0.ct >= 100.0 && $0.ct < 103.0 }               // djay loop + realign: checked in (e)
        let lockS = playing.filter { !inLoop($0) }
        let ds = lockS.map { abs(diff($0)) }.sorted()
        let worst = ds.last ?? .nan, p50 = pct(ds, 0.5), p95 = pct(ds, 0.95)
        print(String(format: "  lock: p50 %.1f ms · p95 %.1f ms · max %.1f ms (%d samples, settle 1 s, loop 100-103 s left out)",
                     p50 * beatSec * 1000, p95 * beatSec * 1000, worst * beatSec * 1000, ds.count))
        check(!ds.isEmpty && worst < 1, String(format: "djay (b): engine bar phase within 1 beat of djay on every sample (max %.3f beat)", worst))
        check(!ds.isEmpty && p50 < 0.08, String(format: "djay (b): median lock < 0.08 beat (%.3f beat = %.1f ms)", p50, p50 * beatSec * 1000))

        // (c) countdown: each section change (now or next; bar 97 only changes next: Outro → upcoming Trim) lands where
        // the countdown said, with barsToNext 1 just before
        var changeBars: [Int: (ok: Bool, now: String)] = [:]
        var prev: S?
        for s in ss where s.live == 1 && s.ct >= max(from + 0.5, playStart) {
            defer { prev = s }
            guard let p = prev, p.now != nil, s.now != p.now || s.next != p.next, let bar = s.bar else { continue }
            let ok = p.nextBar == bar && (p.barsToNext ?? 9) <= 1   // 0 = "now" (½-beat grace)
            changeBars[bar] = (ok, s.now != p.now ? (s.now ?? "nil") : "")
            check(ok, "djay (c): \(p.now ?? "nil")/\(p.next ?? "nil") → \(s.now ?? "nil")/\(s.next ?? "nil") at bar \(bar): countdown said bar \(p.nextBar.map(String.init) ?? "nil"), barsToNext \(p.barsToNext.map(String.init) ?? "nil")")
        }
        let bars = ss.filter { $0.live == 1 && $0.ct >= settle }.compactMap(\.bar)
        let lo = bars.min() ?? 0, hi = bars.max() ?? 0
        for b in [9, 17, 25, 33, 41, 49, 65, 73, 89, 97] where lo < b && hi > b {
            check(changeBars[b]?.ok == true, "djay (c): section change seen on bar \(b) and the countdown held")
        }
        for b in [57, 81] where lo < b && hi > b {
            let one = ss.contains { $0.live == 1 && $0.bar == b - 1 && $0.barsToNext == 1 }
            print("INFO djay (c): bar \(b) = 8-bar line with no change (false alarm\(one ? ", countdown showed 1" : "")); \(changeBars[b] == nil ? "no change, OK" : "changed?")")
        }

        // (d) ticks: 4, 3, 2, 1 across the 4 bars before 17
        if lo < 13 && hi > 17 {
            let seen = (13...16).map { b in Set(ss.filter { $0.live == 1 && $0.bar == b }.compactMap(\.barsToNext)).sorted() }
            check(seen == [[4], [3], [2], [1]], "djay (d): barsToNext counts 4,3,2,1 on bars 13-16 (\(seen))")
        }

        // (e) full only: loop, deck 2 cueing, stop
        if full {
            func jumpsIn(_ a: Double, _ b: Double) -> [(Double, Double)] {
                var out: [(Double, Double)] = []
                let w = ss.filter { $0.ct >= a && $0.ct < b }
                for k in 1..<max(1, w.count) {
                    let dt = DjayReplay.seconds(Int64(bitPattern: w[k].host &- w[k - 1].host))
                    let j = (w[k].beatNow - w[k - 1].beatNow) - dt * bpm / 60
                    if abs(j) > 0.25 { out.append((w[k].ct, j)) }
                }
                return out
            }
            let lj = jumpsIn(100.0, 103.0)
            print("  loop 100-103 s jumps: \(lj.map { String(format: "%.2f s %+.2f beat", $0.0, $0.1) })")
            check(lj.count <= 1, "djay (e): 1-beat djay loop: engine jumps > 0.25 beat at most once (\(lj.count))")
            let after = ss.filter { $0.ct >= 103.0 && $0.ct < 108.0 && $0.d1.playing }.map { abs(diff($0)) }
            check(!after.isEmpty && (after.max() ?? 9) < 0.1, String(format: "djay (e): lock back within 0.1 beat after 103 s (max %.3f)", after.max() ?? .nan))
            let cue = ss.filter { $0.ct >= 227 && $0.ct < 249 }
            check(!cue.isEmpty && cue.allSatisfy { $0.live == 1 }, "djay (e): deck 2 cueing 227-249 s never changes the live deck")
            let cj = jumpsIn(227, 249)
            let jumps3 = String(describing: e.link.djay.jumps)
            check(cj.isEmpty, "djay (e): deck 2 cueing → 0 engine jumps (\(cj.map { String(format: "%.2f s %+.2f", $0.0, $0.1) }); djay.jumps at 227 s \(jumps2 ?? "-"), now \(jumps3))")
            let tail = ss.filter { $0.ct >= 252.5 }
            if let a = tail.first, let b = tail.last, b.ct - a.ct > 1 {
                let rate = (b.beatNow - a.beatNow) / DjayReplay.seconds(Int64(bitPattern: b.host &- a.host))
                check(abs(rate - bpm / 60) < 0.05 && b.source == "djay", String(format: "djay (e): deck 1 stopped → clock free-runs at 128 (%.3f beats/s, source %@)", rate, b.source))
                check(b.playing == false, "djay (e): live.djay.track.playing == false after the stop")
            } else { check(false, "djay (e): samples after the deck-1 stop") }
        }

        // (f) section action: one lights note per Drop change, nothing for other sections
        spin(0.3)
        let ons = tap.got.filter { $0.msg.kind == .noteOn && $0.msg.channel == lightsCh && $0.msg.d1 == lightsNote }
        let drops = [17, 65].filter { lo < $0 && hi > $0 }.count
        let dropSeen = changeBars.values.filter { $0.now == "Drop" }.count
        check(ons.count == drops && dropSeen == drops,
              "djay (f): section action Drop → \(padKey): \(ons.count) note(s) ch\(lightsCh) \(lightsNote) on \(TestPorts.out), want \(drops) (Drop changes seen \(dropSeen))")

        e.command(["cmd": "sectionAction", "section": "Drop", "pad": NSNull()])
        e.command(["cmd": "clock", "source": "link"]); e.command(["cmd": "clockSet", "patch": ["dropFx": false]])
        e.command(["cmd": "clockSet", "patch": ["oscPort": oldPort]])
        e.stopAll(); spin(0.2)
        check(e.link.source == "link" && (e.cfg.root["clock"] as? JSON)?["source"] as? String == "link"
              && ((e.cfg.root["clock"] as? JSON)?["sectionActions"] as? JSON)?["Drop"] == nil, "djay: reset to Link, Drop action cleared")
        tap.close()
        return true
    }
}

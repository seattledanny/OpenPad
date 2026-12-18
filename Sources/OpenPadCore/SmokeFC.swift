import Foundation

// v0.6: phrase checks against the engine.
//  - runFC(e): Link mode, inside Smoke.run (config + phraseSet, counters 4/8/16, Start on / Stop on Phrase, pad ph/phOf).
//  - runPhraseReplay(): `openpad-test phrase`, own engine, djay is the clock, the 12/8 capture replayed (bars 1-100).
// Uses only the public names: Phrase.count / nextLine, SectionLog, Clock.gridBeat(), DjayClock.sectionLog(deck:),
// Engine.phraseBars(_:), live.phrase, pad "ph" / "phOf" / "phrase", cmd phraseSet.
extension Smoke {
    // MARK: helpers
    static func fcNum(_ a: Any?) -> Double? { (a as? NSNumber)?.doubleValue }
    static func fcInt(_ a: Any?) -> Int? { (a as? NSNumber)?.intValue }
    /// Floor division / modulo that work for negative bars (Link can start below 0).
    static func fcDiv(_ a: Int, _ b: Int) -> Int { Int(floor(Double(a) / Double(b))) }
    static func fcMod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }
    /// Grid beat `x` sits on an N-bar line (bars 1, N+1, 2N+1 …).
    static func fcOnLine(_ x: Double, bars n: Int, quantum q: Double, tol: Double = 0.01) -> Bool {
        let k = x / (Double(n) * q); return abs(k - k.rounded()) * Double(n) * q < tol
    }
    static func fcPress(_ e: Engine, _ dev: String, _ b: Int, _ i: Int) {
        e.command(["cmd": "trigger", "device": dev, "bank": b, "pad": i, "down": true])
        e.command(["cmd": "trigger", "device": dev, "bank": b, "pad": i, "down": false])
    }

    /// Real section history of the deck 1 track in the 12/8 capture. Bar 57 and 81: 8-bar lines with no change.
    /// Bar 97 stays Outro (only the upcoming type changes → Trim), so it adds no mark.
    static let fcHistory: [(bar: Int, type: String)] = [(1, "Intro"), (9, "Chorus"), (17, "Drop"), (25, "Verse"), (33, "Chorus"),
                                                       (41, "Verse"), (49, "Chorus"), (65, "Drop"), (73, "Groove"), (89, "Outro")]
    static func fcHistoryType(_ bar: Int) -> String? { fcHistory.last { $0.bar <= bar }?.type }

    struct FCBlock: Equatable, CustomStringConvertible {
        var bar = 0, bars = 0, type: String?, state = "", cont = false
        var description: String { "\(bar) \(type ?? "-") \(state)\(cont ? " cont" : "")" }
        static func list(_ a: Any?) -> [FCBlock]? {
            guard let arr = a as? [JSON] else { return nil }
            return arr.map { FCBlock(bar: Smoke.fcInt($0["bar"]) ?? -1, bars: Smoke.fcInt($0["bars"]) ?? -1, type: $0["type"] as? String,
                                     state: $0["state"] as? String ?? "?", cont: $0["cont"] as? Bool ?? false) }
        }
    }

    // MARK: 1. engine checks, Link mode (called by Smoke.run)
    static func runFC(_ e: Engine) {
        print("── phrases on the engine (Link) ──")
        let q = e.cfg.quantum, dev = e.cfg.viewId
        func phrase() -> JSON { e.liveState()["phrase"] as? JSON ?? [:] }
        func cfgPhrase() -> JSON { (e.state()["config"] as? JSON)?["phrase"] as? JSON ?? [:] }
        func set(_ patch: JSON) { e.command(["cmd": "phraseSet", "patch": patch]) }

        // ── config + live.phrase basics ──
        let lv0 = e.liveState()
        let ph0 = lv0["phrase"] as? JSON
        check(ph0 != nil && JSONSerialization.isValidJSONObject(ph0!), "phrase: live.phrase present and valid JSON (\(ph0.map { "\($0.count) keys" } ?? "missing"))")
        let c0 = cfgPhrase()
        check(fcInt(c0["bars"]) == 8 && c0["rings"] as? Bool == false, "phrase: state.config.phrase defaults bars 8, rings false (\(c0))")
        check(fcInt(ph0?["bars"]) == 8 && ph0?["rings"] as? Bool == false, "phrase: live.phrase bars 8, rings false by default")
        set(["bars": 16]); spin(0.1)
        check(fcInt(cfgPhrase()["bars"]) == 16 && fcInt(phrase()["bars"]) == 16, "phraseSet {bars: 16} → config + live bars 16")
        check(fcInt((e.cfg.root["phrase"] as? JSON)?["bars"]) == 16, "phraseSet saved into config.phrase (root)")
        set(["bars": 5]); spin(0.05)
        check(fcInt(cfgPhrase()["bars"]) == 16, "phraseSet {bars: 5} dropped (still 16)")
        set(["bars": "x"]); spin(0.05)
        check(fcInt(cfgPhrase()["bars"]) == 16, "phraseSet {bars: \"x\"} dropped (still 16)")
        set(["bars": 5, "rings": true]); spin(0.05)
        check(fcInt(cfgPhrase()["bars"]) == 16 && cfgPhrase()["rings"] as? Bool == true && phrase()["rings"] as? Bool == true,
              "phraseSet {bars: 5, rings: true}: bad bars dropped, rings on (config + live)")
        set(["rings": "yes"]); spin(0.05)
        check(cfgPhrase()["rings"] as? Bool == true, "phraseSet {rings: \"yes\"} dropped (still true)")
        set(["bars": 8, "rings": false]); spin(0.1)
        check(fcInt(cfgPhrase()["bars"]) == 8 && cfgPhrase()["rings"] as? Bool == false && fcInt(phrase()["bars"]) == 8,
              "phraseSet {bars: 8, rings: false} → back to 8, rings off")

        // ── Link only: no sections ──
        let pl = phrase()
        check(pl["source"] as? String == "link" && e.link.source == "link", "phrase: source link (\(pl["source"] ?? "nil"))")
        check(pl["sections"] is NSNull, "phrase: Link → sections null (\(pl["sections"] ?? "missing"))")
        check(pl["hint"] as? String == "sections need djay", "phrase: Link → hint \"sections need djay\" (\(pl["hint"] ?? "nil"))")
        check((pl["next"] as? JSON)?["why"] as? String == "phrase", "phrase: Link → next.why phrase (\((pl["next"] as? JSON)?["why"] ?? "nil"))")

        // ── counters 4 / 8 / 16 vs Phrase.count on the grid ──
        for n in [4, 8, 16] {
            set(["bars": n]); spin(0.05)
            var bad: [String] = [], seen = 0, nextBad: [String] = []
            for _ in 0..<14 {
                let g0 = e.link.gridBeat(); let p = phrase(); let g1 = e.link.gridBeat()
                seen += 1
                let bar = fcInt(p["bar"]) ?? -99, beat = fcInt(p["beat"]) ?? -99, phr = fcInt(p["phrase"]) ?? -99, barNo = fcInt(p["barNo"]) ?? -99
                let ca = Phrase.count(gridBeat: g0.beat, bars: n, quantum: q), cb = Phrase.count(gridBeat: g1.beat, bars: n, quantum: q)
                let match = [ca, cb].contains { $0.bar == bar && $0.beat == beat && $0.phrase == phr && $0.barNo == barNo && $0.of == n }
                let selfOK = fcInt(p["bars"]) == n && (1...n).contains(bar) && (1...Int(q)).contains(beat)
                    && bar == fcMod(barNo - 1, n) + 1 && phr == fcDiv(barNo - 1, n) + 1
                    && (p["downbeat"] as? Bool) == (bar == 1 && beat == 1)
                if !(match && selfOK) { bad.append("live \(bar)/\(n) beat \(beat) phrase \(phr) barNo \(barNo) vs count \(ca.bar) beat \(ca.beat) phrase \(ca.phrase) barNo \(ca.barNo)") }
                // next: inBars = whole bars left counting this one (N − bar + 1, or a full phrase more when the lead crosses the line)
                let nx = p["next"] as? JSON ?? [:], inBars = fcInt(nx["inBars"]) ?? -1
                let want = n - bar + 1
                let inBar = Double(beat - 1) + (fcNum(p["frac"]) ?? 0)
                if !(inBars == want || (bar == n && inBar > q - 0.5 && inBars == want + n)) { nextBad.append("bar \(bar) inBars \(inBars) want \(want)") }
                if let nb = fcNum(nx["beat"]), !(fcOnLine(nb - g1.shift, bars: n, quantum: q) || fcOnLine(nb, bars: n, quantum: q)) { nextBad.append(String(format: "next.beat %.3f not on a %d-bar line (shift %.1f)", nb, n, g1.shift)) }
                spin(0.13)
            }
            check(bad.isEmpty, "phrase: \(n)-bar counter = Phrase.count on the Link grid, bar 1...\(n) (\(seen - bad.count) of \(seen) OK\(bad.first.map { "; e.g. \($0)" } ?? ""))")
            check(nextBad.isEmpty, "phrase: \(n)-bar next.inBars = bars left, next.beat on a line (\(nextBad.first ?? "all OK"))")
        }

        // ── wrap, live: 4-bar counter goes bar 4 → bar 1, phrase + 1, downbeat tick ──
        set(["bars": 4]); spin(0.05)
        let barSec = q * 60 / max(20, e.link.bpm)
        var waited = 0.0
        while fcInt(phrase()["bar"]) != 4 && waited < barSec * 5 + 1 { spin(0.05); waited += 0.05 }
        var wrapOK = false, downSeen = false, wrapInfo = "never reached bar 4"
        if fcInt(phrase()["bar"]) == 4 {
            var last = phrase(); var t = 0.0; wrapInfo = "no wrap seen"
            while t < barSec + 1 {
                spin(0.03); t += 0.03
                let p = phrase()
                if p["downbeat"] as? Bool == true { downSeen = true }
                if fcInt(last["bar"]) == 4 && fcInt(p["bar"]) == 1 {
                    wrapOK = fcInt(p["phrase"]) == (fcInt(last["phrase"]) ?? -9) + 1 && fcInt(p["barNo"]) == (fcInt(last["barNo"]) ?? -9) + 1
                    wrapInfo = "phrase \(last["phrase"] ?? "-") → \(p["phrase"] ?? "-"), barNo \(last["barNo"] ?? "-") → \(p["barNo"] ?? "-")"
                    for _ in 0..<10 where !downSeen { spin(0.02); if phrase()["downbeat"] as? Bool == true { downSeen = true } }
                    break
                }
                last = p
            }
        }
        check(wrapOK, "phrase: 4-bar counter wraps bar 4 → 1, phrase + 1, barNo + 1 (\(wrapInfo))")
        check(downSeen, "phrase: downbeat true on the phrase's first beat")
        set(["bars": 8]); spin(0.05)

        // ── test pads: a loop (4-11) and a one-shot (4-10) on the viewed device; restored after ──
        let lb = 4, lp = 11, sp = 10
        let lk = Config.key(dev, lb, lp), sk = Config.key(dev, lb, sp)
        let oldLoop = e.cfg.pad(lb, lp, device: dev), oldShot = e.cfg.pad(lb, sp, device: dev)
        e.command(["cmd": "setType", "device": dev, "bank": lb, "pad": lp, "type": "sound"])
        e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": lp, "patch": ["file": "samples/loop-drums.wav", "name": "Phrase loop", "loopBars": 4,
                                                                                    "play": "Toggle", "startOn": "Phrase", "stopOn": "Bar", "volume": 15]])
        e.command(["cmd": "setType", "device": dev, "bank": lb, "pad": sp, "type": "sound"])
        e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": sp, "patch": ["file": "samples/laser.wav", "name": "Phrase shot", "loopBars": 0,
                                                                                    "play": "One-shot", "startOn": "Phrase", "stopOn": "Bar", "volume": 15]])
        spin(0.6)   // preload
        func livePad(_ i: Int) -> JSON? { (e.liveState()["pads"] as? JSON)?["\(lb)-\(i)"] as? JSON }

        // Start on Phrase, loop: per-pad N (none = global 8, 4, 16)
        for (pb, n) in [(nil as Int?, 8), (4, 4), (16, 16)] {
            let pv: Any = pb.map { NSNumber(value: $0) as Any } ?? (NSNull() as Any)
            e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": lp, "patch": ["phraseBars": pv]])
            check(e.phraseBars(e.cfg.pad(lb, lp, device: dev)) == n, "phrase: Engine.phraseBars = \(n) (pad override \(pb.map(String.init) ?? "none"))")
            e.audio.stop(lk); spin(0.05)
            waitEarlyInBar(e)
            let g = e.link.gridBeat(), beatAtPress = e.link.beatNow()
            fcPress(e, dev, lb, lp)
            for _ in 0..<80 where e.audio.anchorBeat[lk] == nil { spin(0.05) }
            guard let a = e.audio.anchorBeat[lk] else { check(false, "phrase: loop with Start on Phrase (N \(n)) got a start beat"); continue }
            let g2 = e.link.gridBeat(), gb = a - g2.shift
            let want = Phrase.nextLine(after: g.beat, bars: n, quantum: q)
            check(abs(g2.shift - g.shift) < 1e-6, "phrase: grid shift steady over the press (\(g.shift) → \(g2.shift))")
            check(fcOnLine(gb, bars: n, quantum: q) && a > beatAtPress && abs(gb - want) < 0.01,
                  String(format: "phrase: Start on Phrase loop (N %d) → grid bar %d = next %d-bar line (anchor %.3f − shift %.1f = %.3f, want %.3f, pressed at %.3f)",
                         n, Int((gb / q).rounded()) + 1, n, a, g2.shift, gb, want, g.beat))
            let qe = livePad(lp)
            check(qe?["s"] as? String == "queued" && qe?["phrase"] as? Bool == true, "phrase: queued loop entry carries phrase: true (\(qe ?? [:]))")
            if let nw = (e.liveState()["now"] as? [JSON])?.first(where: { $0["device"] as? String == dev && fcInt($0["bank"]) == lb && fcInt($0["pad"]) == lp }) {
                check(nw["phrase"] as? Bool == true, "phrase: live.now entry carries phrase: true too")
            } else { check(false, "phrase: queued loop listed in live.now") }
            e.audio.stop(lk); spin(0.05)
        }

        // Start on Phrase, one-shot: startMicros on the next 8-bar line ±2 ms
        waitEarlyInBar(e)
        let gs = e.link.gridBeat()
        fcPress(e, dev, lb, sp); spin(0.05)
        if let st = e.audio.startMicros[sk] {
            let line = Phrase.nextLine(after: gs.beat, bars: 8, quantum: q), want = e.link.micros(atBeat: line + gs.shift)
            check(abs(st - want) <= 2000 && st > e.link.nowMicros,
                  "phrase: one-shot Start on Phrase → starts on the next 8-bar line (off by \(st - want) µs, in \(String(format: "%.2f", Double(st - e.link.nowMicros) / 1e6)) s)")
            check(livePad(sp)?["phrase"] as? Bool == true, "phrase: queued one-shot carries phrase: true")
        } else { check(false, "phrase: one-shot Start on Phrase has a start time (audio.startMicros)") }
        e.audio.stop(sk); spin(0.05)

        // playing loop: ph / phOf (pad N 4, then global 8), then Stop on Phrase
        e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": lp, "patch": ["startOn": "Bar", "stopOn": "Phrase", "phraseBars": 4]])
        waitEarlyInBar(e)
        fcPress(e, dev, lb, lp)
        for _ in 0..<Int((barSec + 2) / 0.05) where !(e.audio.playing.contains(lk) && !e.audio.queued.contains(lk)) { spin(0.05) }
        check(e.audio.playing.contains(lk) && !e.audio.queued.contains(lk), "phrase: test loop playing (Start on Bar)")
        spin(0.1)
        for n in [4, 8] {
            if n == 8 { e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": lp, "patch": ["phraseBars": NSNull()]]); spin(0.1) }
            var ok = 0, tries = 0, info = ""
            for _ in 0..<6 {
                let g0 = e.link.gridBeat(); let lv = e.liveState(); let g1 = e.link.gridBeat()
                let pe = (lv["pads"] as? JSON)?["\(lb)-\(lp)"] as? JSON ?? [:]
                let nw = (lv["now"] as? [JSON])?.first { $0["device"] as? String == dev && fcInt($0["bank"]) == lb && fcInt($0["pad"]) == lp } ?? [:]
                let p = fcInt(pe["ph"]) ?? -1, of = fcInt(pe["phOf"]) ?? -1
                let want = [Phrase.count(gridBeat: g0.beat, bars: n, quantum: q).bar, Phrase.count(gridBeat: g1.beat, bars: n, quantum: q).bar]
                tries += 1
                if of == n && (1...n).contains(p) && want.contains(p) && fcInt(nw["ph"]) == p && fcInt(nw["phOf"]) == of { ok += 1 } else { info = "ph \(p) phOf \(of), want \(want[0]) of \(n), now \(nw["ph"] ?? "-")/\(nw["phOf"] ?? "-")" }
                spin(0.15)
            }
            check(ok == tries, "phrase: playing loop live entry ph 1...\(n), phOf \(n) = pad N, in pads + now (\(ok) of \(tries)\(info.isEmpty ? "" : "; " + info))")
        }
        // Stop on Phrase (pad N = global 8): stopping[key] = µs of the next 8-bar line
        waitEarlyInBar(e)
        let gt = e.link.gridBeat()
        fcPress(e, dev, lb, lp); spin(0.02)
        if let su = e.audio.stopping[lk] {
            let line = Phrase.nextLine(after: gt.beat, bars: 8, quantum: q), want = e.link.micros(atBeat: line + gt.shift)
            check(abs(su - want) <= 2000, "phrase: Stop on Phrase → stop queued on the next 8-bar line (off by \(su - want) µs)")
            check(livePad(lp)?["s"] as? String == "stopping" && fcInt(livePad(lp)?["phOf"]) == 8, "phrase: stopping entry keeps ph / phOf (\(livePad(lp) ?? [:]))")
        } else { check(false, "phrase: Stop on Phrase queued a stop (audio.stopping)") }
        fcPress(e, dev, lb, lp); spin(0.02)
        check(e.audio.stopping[lk] == nil && e.audio.playing.contains(lk), "phrase: press again → phrase stop cancelled, still playing")
        e.audio.stop(lk); e.audio.stop(sk); spin(0.05)

        // restore
        e.cfg.replacePad(dev, lb, lp, oldLoop); e.cfg.replacePad(dev, lb, sp, oldShot)
        set(["bars": 8, "rings": false])
        e.ledSent.removeAll(); e.dirty(); spin(0.05)
    }

    // MARK: 2. `openpad-test phrase`: djay replay (bars 1-100 of deck 1)
    public static func runPhraseReplay() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " \(getpid())", 1)
        let tmp = NSTemporaryDirectory() + "openpad-test-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        print("OpenPad phrase replay test \(versionLabel)")
        let e = Engine()
        spin(0.5)
        fcReplay(e)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    static func fcReplay(_ e: Engine) {
        // Deck 1 loads at 53.8 s (bar 1, Intro), plays 56.4 s, bar 100 at 243.9 s. 1-beat djay loop 100.1-102.3 s.
        let (from, to) = (53.0, 245.0)
        print("── phrases on the djay replay (\(Int(from))-\(Int(to)) s, deck 1 bars 1-100, ~\(String(format: "%.1f", (to - from) / 60)) min) ──")
        let q = e.cfg.quantum, dev = e.cfg.viewId
        let port = 39100 + Int(getpid()) % 400
        let oldPort = (e.cfg.root["clock"] as? JSON)?["oscPort"] ?? 10000
        e.command(["cmd": "clockSet", "patch": ["oscPort": port]])
        e.command(["cmd": "clock", "source": "djay"])
        e.command(["cmd": "phraseSet", "patch": ["bars": 8]])
        spin(0.3)
        let lb = 4, lp = 11, lk = Config.key(dev, lb, lp)
        func reset() {
            e.audio.stop(lk)
            e.command(["cmd": "clear", "device": dev, "bank": lb, "pad": lp])
            e.command(["cmd": "phraseSet", "patch": ["bars": 8]])
            e.command(["cmd": "clock", "source": "link"]); e.command(["cmd": "clockSet", "patch": ["oscPort": oldPort]])
            e.stopAll(); spin(0.2)
        }
        guard e.link.djay.listening else { check(false, "phrase replay: djay clock listening on \(port) (\(e.link.djay.error ?? "no error"))"); reset(); return }

        // loop pad for Start on Phrase in djay mode
        e.command(["cmd": "setType", "device": dev, "bank": lb, "pad": lp, "type": "sound"])
        e.command(["cmd": "setPad", "device": dev, "bank": lb, "pad": lp, "patch": ["file": "samples/loop-drums.wav", "name": "Phrase loop", "loopBars": 4,
                                                                                    "play": "Toggle", "startOn": "Phrase", "stopOn": "Bar", "volume": 15]])
        spin(0.5)

        let r = DjayReplay(path: djayCapturePath, port: UInt16(port), from: from, to: to)
        if let err = r.loadError {
            print("SKIP phrase replay: \(err) (set OPENPAD_DJAY_CAPTURE)"); reset(); return
        }

        struct S {
            var ct = 0.0, n = 0, source = "", bar = 0, beat = 0, frac = 0.0, phrase = 0, barNo = 0, shift = 0.0
            var why: String?, nextBeat: Double?
            var hasSections = false, hint: String?
            var now: String?, next: String?, nextBar: Int?, inBars: Int?
            var blocks: [FCBlock]?
            var djBar: Int?, djNextBar: Int?, djBarsToNext: Int?
            var near = true     // within ½ beat of a bar line
        }
        var ss: [S] = []
        // N schedule: 8 until 120 s (bar ~34), 16 until 195 s (bar ~74), then 4. Presses: (time, N in force).
        var nSet = 8
        struct Press { let at: Double; var done = false; var pressed: (ct: Double, bar: Int, n: Int, shift: Double)? }
        var presses = [Press(at: 108), Press(at: 125), Press(at: 211)]   // bars ~27 (N 8), ~37.5 (N 16), ~82.5 (N 4)
        var pressChecks: [(ok: Bool, what: String)] = []

        r.start()
        let deadline = Date().addingTimeInterval((to - from) * 1.5 + 10)
        while !r.done {
            if Date() > deadline { r.stop(); check(false, "phrase replay: replay never finished (stopped after \(Int((to - from) * 1.5 + 10)) s)"); break }
            spin(0.1)
            let ct = r.captureTime()
            if ct >= 120, nSet == 8 { nSet = 16; e.command(["cmd": "phraseSet", "patch": ["bars": 16]]) }
            if ct >= 195, nSet == 16 { nSet = 4; e.command(["cmd": "phraseSet", "patch": ["bars": 4]]) }
            let g = e.link.gridBeat()
            let lv = e.liveState()
            let p = lv["phrase"] as? JSON ?? [:], dj = lv["djay"] as? JSON ?? [:]
            var s = S()
            s.ct = ct; s.n = fcInt(p["bars"]) ?? 0; s.source = p["source"] as? String ?? "?"
            s.bar = fcInt(p["bar"]) ?? -99; s.beat = fcInt(p["beat"]) ?? -99; s.frac = fcNum(p["frac"]) ?? 0
            s.phrase = fcInt(p["phrase"]) ?? -99; s.barNo = fcInt(p["barNo"]) ?? -99; s.shift = g.shift
            let nx = p["next"] as? JSON; s.why = nx?["why"] as? String; s.nextBeat = fcNum(nx?["beat"])
            s.hint = p["hint"] as? String
            if let sec = p["sections"] as? JSON {
                s.hasSections = true
                s.now = sec["now"] as? String; s.next = sec["next"] as? String; s.nextBar = fcInt(sec["nextBar"]); s.inBars = fcInt(sec["inBars"])
                s.blocks = FCBlock.list(sec["blocks"])
            }
            s.djBar = fcInt((dj["track"] as? JSON)?["bar"])
            if let ds = dj["section"] as? JSON { s.djNextBar = fcInt(ds["nextBar"]); s.djBarsToNext = fcInt(ds["barsToNext"]) }
            let inBar = Double(s.beat - 1) + s.frac
            s.near = inBar < 0.5 || inBar > q - 0.5 || (ct >= 99.5 && ct < 104.5)
            ss.append(s)

            // Start on Phrase presses: mid-bar only (no race with a line), then read the anchor once the render lands
            if let k = presses.firstIndex(where: { !$0.done }) {   // one press at a time (they share the pad)
                if presses[k].pressed == nil {
                    if ct >= presses[k].at, inBar > 1, inBar < q - 1, s.source == "djay" {
                        e.audio.stop(lk)
                        presses[k].pressed = (ct, s.barNo, s.n, g.shift)
                        fcPress(e, dev, lb, lp)
                    }
                } else if let pr = presses[k].pressed {
                    if let a = e.audio.anchorBeat[lk] {
                        let g2 = e.link.gridBeat(), gb = a - g2.shift, barF = gb / q + 1, bar = Int(barF.rounded())
                        let lineN = (fcDiv(pr.bar - 1, pr.n) + 1) * pr.n + 1, lineS = (fcDiv(pr.bar - 1, 8) + 1) * 8 + 1
                        let want = min(lineN, lineS), why = lineS <= lineN ? "section" : "phrase"
                        let ok = abs(barF - Double(bar)) < 0.01 && bar == want && (why == "phrase" || fcMod(bar - 1, 8) == 0)
                        pressChecks.append((ok, String(format: "phrase replay: Start on Phrase (djay, N %d) pressed at bar %d → starts on track bar %@ (want %d, %@ line; anchor %.3f − shift %.1f)",
                                                       pr.n, pr.bar, abs(barF - Double(bar)) < 0.01 ? "\(bar)" : String(format: "%.3f", barF), want, why, a, g2.shift)))
                        e.audio.stop(lk); presses[k].done = true
                    } else if ct - pr.ct > 4 {
                        pressChecks.append((false, "phrase replay: Start on Phrase (djay) pressed at bar \(pr.bar): loop never got a start beat"))
                        e.audio.stop(lk); presses[k].done = true
                    }
                }
            }
        }
        spin(0.3)
        check(r.runError == nil, "phrase replay: sent without socket errors (\(r.runError ?? "ok")) · \(r.sent) packets · \(ss.count) samples")
        for c in pressChecks { check(c.ok, c.what) }
        check(presses.allSatisfy(\.done), "phrase replay: all 3 Start on Phrase presses happened (\(presses.filter(\.done).count) of 3)")

        let play = ss.filter { $0.ct >= 57.5 && $0.ct < to - 0.3 && !($0.ct >= 99.5 && $0.ct < 104.5) }
        let calm = play.filter { !$0.near }
        func first<T>(_ xs: [T]) -> String { xs.first.map { "\($0)" } ?? "" }

        // source + sections present
        let srcBad = play.filter { $0.source != "djay" || !$0.hasSections || $0.hint != nil }
        check(!play.isEmpty && srcBad.isEmpty, "phrase replay: source djay, sections present, hint null while deck 1 plays (\(srcBad.count) of \(play.count) off\(srcBad.first.map { ", e.g. \(String(format: "%.1f", $0.ct)) s source \($0.source) sections \($0.hasSections) hint \($0.hint ?? "null")" } ?? ""))")

        // counter on the djay grid: barNo = djay track bar; bar/phrase wrap on N
        let barBad = calm.filter { $0.barNo != $0.djBar }
        check(!calm.isEmpty && barBad.count <= calm.count / 100, "phrase replay: phrase.barNo = djay track bar, ≤ 1% off allowed (\(barBad.count) of \(calm.count) off\(barBad.first.map { ", e.g. barNo \($0.barNo) vs \($0.djBar ?? -1)" } ?? ""))")
        let wrapBad = play.filter { $0.n <= 0 || $0.bar != fcMod($0.barNo - 1, $0.n) + 1 || $0.phrase != fcDiv($0.barNo - 1, $0.n) + 1 }
        check(wrapBad.isEmpty, "phrase replay: bar = ((barNo − 1) % N) + 1, phrase = (barNo − 1) / N + 1 for N 8/16/4 (\(wrapBad.count) off\(wrapBad.first.map { ", e.g. N \($0.n) barNo \($0.barNo) → bar \($0.bar) phrase \($0.phrase)" } ?? ""))")
        let ns = Set(play.map(\.n))
        check(ns == [8, 16, 4], "phrase replay: counter ran with N 8, 16 and 4 (\(ns.sorted()))")

        // sections now/next vs the real history, countdown = live.djay.section
        let nowBad = calm.filter { $0.now != fcHistoryType($0.barNo) }
        check(nowBad.isEmpty, "phrase replay: sections.now = the real section at every bar (\(nowBad.count) of \(calm.count) off\(nowBad.first.map { ", e.g. bar \($0.barNo) \($0.now ?? "nil") want \(fcHistoryType($0.barNo) ?? "nil")" } ?? ""))")
        let cdBad = calm.filter { $0.nextBar != $0.djNextBar || $0.inBars != $0.djBarsToNext }
        check(cdBad.isEmpty, "phrase replay: sections.nextBar / inBars = live.djay.section (\(cdBad.count) off\(cdBad.first.map { ", e.g. \($0.nextBar ?? -1)/\($0.inBars ?? -1) vs \($0.djNextBar ?? -1)/\($0.djBarsToNext ?? -1)" } ?? ""))")
        func at(_ bar: Int) -> [S] { calm.filter { $0.barNo == bar } }
        for (bar, now, next, nextBar) in [(12, "Chorus", "Drop", 17), (57, "Chorus", "Drop", 65), (60, "Chorus", "Drop", 65), (80, "Groove", "Outro", 81)] {
            let xs = at(bar), bad = xs.filter { $0.now != now || $0.next != next || $0.nextBar != nextBar }
            check(!xs.isEmpty && bad.isEmpty, "phrase replay: bar \(bar) → now \(now), next \(next) at bar \(nextBar) (\(xs.count) samples\(bad.first.map { "; got \($0.now ?? "nil") → \($0.next ?? "nil") at \($0.nextBar ?? -1)" } ?? ""))")
        }

        // blocks: 8 bars each on 1/9/17 … lines, in a row, past types = the real history
        var shapeBad: [String] = [], pastBad: [String] = []
        for s in calm {
            guard let bl = s.blocks, !bl.isEmpty else { shapeBad.append("bar \(s.barNo): no blocks"); continue }
            let shapeOK = bl.allSatisfy { $0.bars == 8 && fcMod($0.bar - 1, 8) == 0 } && zip(bl, bl.dropFirst()).allSatisfy { $1.bar == $0.bar + 8 }
                && bl.contains { $0.state == "now" && $0.bar <= s.barNo && s.barNo < $0.bar + 8 } && bl.first?.cont == false
            if !shapeOK { shapeBad.append("bar \(s.barNo): \(bl)") }
            for b in bl where b.state == "past" && b.type != fcHistoryType(b.bar) { pastBad.append("bar \(s.barNo): block \(b) want \(fcHistoryType(b.bar) ?? "nil")") }
        }
        check(!calm.isEmpty && shapeBad.isEmpty, "phrase replay: blocks are 8 bars on 1/9/17 … lines, in a row, current block \"now\" (\(shapeBad.count) off\(shapeBad.isEmpty ? "" : "; " + first(shapeBad)))")
        check(pastBad.isEmpty, "phrase replay: past blocks = the real history (\(pastBad.count) off\(pastBad.isEmpty ? "" : "; " + first(pastBad)))")
        let wantBlocks: [(Int, [String])] = [
            (12, ["1 Intro past", "9 Chorus now", "17 Drop next", "25 - unknown", "33 - unknown"]),
            (57, ["41 Verse past", "49 Chorus past", "57 Chorus now cont", "65 Drop next", "73 - unknown", "81 - unknown"]),
            (60, ["41 Verse past", "49 Chorus past", "57 Chorus now cont", "65 Drop next", "73 - unknown", "81 - unknown"]),
            (80, ["57 Chorus past", "65 Drop past", "73 Groove now", "81 Outro next", "89 - unknown", "97 - unknown"]),
        ]
        for (bar, want) in wantBlocks {
            let xs = at(bar), bad = xs.filter { ($0.blocks ?? []).map(\.description) != want }
            check(!xs.isEmpty && bad.isEmpty, "phrase replay: bar \(bar) blocks \(want) (\(xs.count) samples\(bad.first.map { "; got \(($0.blocks ?? []).map(\.description))" } ?? ""))")
        }

        // next.why: section line first when djay has an upcoming section (N 8, 16); N 4 = the 4-bar line unless it IS the section line
        var whyBad: [String] = [], lineBad: [String] = [], whyN: [Int: Int] = [:]
        for s in calm where s.next != nil && s.n > 0 {
            let want = s.n == 4 && fcMod(s.barNo - 1, 8) < 4 ? "phrase" : "section"
            if s.why != want { whyBad.append("N \(s.n) bar \(s.barNo): \(s.why ?? "nil") want \(want)") } else { whyN[s.n, default: 0] += 1 }
            if let nb = s.nextBeat {
                let gb = nb - s.shift, onEngine = fcOnLine(gb, bars: s.why == "section" ? 8 : s.n, quantum: q, tol: 0.05)
                let onGrid = fcOnLine(nb, bars: s.why == "section" ? 8 : s.n, quantum: q, tol: 0.05)
                if !(onEngine || onGrid) || (onEngine ? gb : nb) / q + 1 <= Double(s.barNo) { lineBad.append(String(format: "N %d bar %d why %@: next.beat %.2f (shift %.1f)", s.n, s.barNo, s.why ?? "nil", nb, s.shift)) }
            } else { lineBad.append("bar \(s.barNo): no next.beat") }
        }
        check(whyBad.isEmpty && whyN[16, default: 0] > 0 && whyN[8, default: 0] > 0, "phrase replay: next.why = section with an upcoming djay section (N 8: \(whyN[8] ?? 0), N 16: \(whyN[16] ?? 0) samples); N 4 = phrase before the section line (\(whyN[4] ?? 0)) (\(whyBad.count) off\(whyBad.isEmpty ? "" : "; " + first(whyBad)))")
        check(lineBad.isEmpty, "phrase replay: next.beat on a section line (why section) or an N-bar line (why phrase), ahead of now (\(lineBad.count) off\(lineBad.isEmpty ? "" : "; " + first(lineBad)))")

        // DjayClock's section log for deck 1 = the real history; bar 57 / 81 / 97 add nothing
        let lg = e.link.djay.sectionLog(deck: 1)
        let got = lg.marks.map { "\($0.bar) \($0.type)" }, want = fcHistory.map { "\($0.bar) \($0.type)" }
        check(got == want, "phrase replay: DjayClock section log deck 1 = \(want) (got \(got))")
        let typeBad = (1...100).filter { lg.type(at: $0) != fcHistoryType($0) }
        check(typeBad.isEmpty && !lg.knows(after: 100), "phrase replay: section log type(at:) bars 1-100 = history, nothing after bar 100 (\(typeBad.count) off\(typeBad.first.map { ", e.g. bar \($0)" } ?? ""))")

        reset()
        check(e.link.source == "link" && fcInt(((e.state()["config"] as? JSON)?["phrase"] as? JSON)?["bars"]) == 8, "phrase replay: reset to Link, N 8")
    }
}

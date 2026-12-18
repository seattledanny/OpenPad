import Foundation

/// v0.6 checks: Phrase counter, lines, target, SectionLog, timeline. Pure (no engine, no Link, no files).
extension Smoke {
    /// `openpad-test fa`. Also callable from Smoke.run (returns 1 if any phrase check failed).
    @discardableResult public static func runFA() -> Int32 {
        let before = fails
        print("── v0.6 (phrase core) ──")
        func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }
        func c(_ b: Double, _ n: Int = 8, _ q: Double = 4) -> Phrase.Count { Phrase.count(gridBeat: b, bars: n, quantum: q) }
        func pos(_ k: Phrase.Count) -> String { "bar \(k.bar)/\(k.of) beat \(k.beat) frac \(k.frac) phrase \(k.phrase) barNo \(k.barNo)" }

        // ── 1. bars() parsing ──
        check(Phrase.lengths == [4, 8, 16], "lengths = [4, 8, 16]")
        check(Phrase.bars(8) == 8 && Phrase.bars(4) == 4 && Phrase.bars(16) == 16, "bars(Int) 4/8/16")
        check(Phrase.bars(NSNumber(value: 16)) == 16 && Phrase.bars(8.0) == 8 && Phrase.bars("8") == 8 && Phrase.bars(" 4 ") == 4,
              "bars(NSNumber/Double/String)")
        check(Phrase.bars(nil) == nil && Phrase.bars(NSNull()) == nil && Phrase.bars(5) == nil && Phrase.bars(8.5) == nil
              && Phrase.bars("x") == nil && Phrase.bars(0) == nil && Phrase.bars(32) == nil && Phrase.bars([8]) == nil,
              "bars() rejects nil/null/5/8.5/'x'/0/32/array")
        if let j = try? JSONSerialization.jsonObject(with: Data(#"{"a":8,"b":16.0,"c":"4","d":12,"e":true}"#.utf8)) as? [String: Any] {
            check(Phrase.bars(j["a"]) == 8 && Phrase.bars(j["b"]) == 16 && Phrase.bars(j["c"]) == 4 && Phrase.bars(j["d"]) == nil && Phrase.bars(j["e"]) == nil,
                  "bars() from real JSONSerialization values")
        } else { check(false, "bars() JSON parse") }

        // ── 2. count() ──
        var k = c(0)
        check(k.bar == 1 && k.of == 8 && k.beat == 1 && k.frac == 0 && k.phrase == 1 && k.barNo == 1 && k.downbeat && k.progress == 0,
              "count(0, 8): bar 1 beat 1 phrase 1 downbeat (\(pos(k)))")
        k = c(1.5)
        check(k.bar == 1 && k.beat == 2 && near(k.frac, 0.5) && !k.downbeat && near(k.progress, 1.5 / 32), "count(1.5, 8): beat 2 frac .5 (\(pos(k)))")
        k = c(4)
        check(k.bar == 2 && k.beat == 1 && !k.downbeat && k.barNo == 2, "count(4, 8): bar 2 beat 1, not a phrase downbeat")
        k = c(31.5)
        check(k.bar == 8 && k.beat == 4 && k.phrase == 1 && k.barNo == 8 && near(k.progress, 31.5 / 32), "count(31.5, 8): last beat of phrase 1")
        k = c(32)
        check(k.bar == 1 && k.beat == 1 && k.phrase == 2 && k.barNo == 9 && k.downbeat, "count(32, 8): wrap bar 9 → bar 1 of phrase 2")
        k = c(31.9999999)
        check(k.bar == 1 && k.beat == 1 && k.phrase == 2 && k.frac == 0 && k.downbeat, "count(31.9999999, 8) counts as 32 (\(pos(k)))")
        k = c(31.999)
        check(k.bar == 8 && k.beat == 4 && near(k.frac, 0.999, 1e-9), "count(31.999, 8) still bar 8 beat 4 (no over-rounding)")
        k = c(15.25, 4)
        check(k.bar == 4 && k.of == 4 && k.beat == 4 && near(k.frac, 0.25) && k.phrase == 1 && k.barNo == 4, "count(15.25, 4): bar 4/4 beat 4")
        k = c(16, 4)
        check(k.bar == 1 && k.phrase == 2 && k.barNo == 5 && k.downbeat, "count(16, 4): phrase 2 starts at bar 5")
        k = c(63.75, 16)
        check(k.bar == 16 && k.of == 16 && k.beat == 4 && k.phrase == 1 && k.barNo == 16, "count(63.75, 16): bar 16/16")
        k = c(64, 16)
        check(k.bar == 1 && k.phrase == 2 && k.barNo == 17 && k.downbeat, "count(64, 16): phrase 2 at bar 17")
        k = c(130, 8)   // bar 33 beat 3
        check(k.barNo == 33 && k.bar == 1 && k.beat == 3 && k.phrase == 5, "count(130, 8): bar 33 = bar 1 of phrase 5, beat 3")
        k = c(-1)
        check(k.bar == 8 && k.beat == 4 && k.phrase == 0 && k.barNo == 0 && k.frac == 0, "count(-1, 8): bar 8 beat 4 of phrase 0 (\(pos(k)))")
        k = c(-0.25)
        check(k.bar == 8 && k.beat == 4 && near(k.frac, 0.75) && k.phrase == 0, "count(-0.25, 8): frac .75 in beat 4 bar 8 phrase 0")
        k = c(-32)
        check(k.bar == 1 && k.beat == 1 && k.phrase == 0 && k.barNo == -7 && k.downbeat, "count(-32, 8): downbeat of phrase 0")
        k = c(-33)
        check(k.bar == 8 && k.beat == 4 && k.phrase == -1, "count(-33, 8): phrase -1 bar 8 beat 4")
        k = c(-4.0000001)
        check(k.bar == 8 && k.beat == 1 && k.frac == 0 && k.barNo == 0, "count(-4.0000001, 8) counts as -4 (bar 8 beat 1)")
        k = c(4.5, 8, 3)   // 3/4: bar 2 beat 2
        check(k.bar == 2 && k.beat == 2 && near(k.frac, 0.5) && near(k.progress, 4.5 / 24), "count(4.5, 8, q 3): bar 2 beat 2")
        var progOK = true, prevP = -1.0
        for i in 0..<128 { let p = c(Double(i) * 0.25).progress; if !(p >= 0 && p < 1) || (i % 128 != 0 && p <= prevP) { progOK = false }; prevP = p }
        check(progOK, "progress in 0..<1 and rising through phrase 1")
        check(Phrase.Count(bar: 1, of: 8, beat: 1, frac: 0, phrase: 1, barNo: 1, progress: 0) == c(0), "Count Equatable")

        // ── 3. nextLine() ──
        check(Phrase.nextLine(after: 0.5, bars: 8, quantum: 4) == 32, "nextLine(0.5, 8) = 32 (bar 9)")
        check(Phrase.nextLine(after: 32, bars: 8, quantum: 4) == 64, "nextLine(32, 8) = 64 (on a line → the next one)")
        check(Phrase.nextLine(after: 31.9999999, bars: 8, quantum: 4) == 64, "nextLine(31.9999999, 8) = 64 (counts as on the line)")
        check(Phrase.nextLine(after: 31.9, bars: 8, quantum: 4) == 32, "nextLine(31.9, 8) = 32")
        check(Phrase.nextLine(after: 0.5, bars: 4, quantum: 4) == 16, "nextLine(0.5, 4) = 16 (bar 5)")
        check(Phrase.nextLine(after: 0.5, bars: 16, quantum: 4) == 64, "nextLine(0.5, 16) = 64 (bar 17)")
        check(Phrase.nextLine(after: 0, bars: 8, quantum: 4) == 32, "nextLine(0, 8) = 32 (strictly after)")
        check(Phrase.nextLine(after: -5, bars: 8, quantum: 4) == 0, "nextLine(-5, 8) = 0 (negative beats)")
        check(Phrase.nextLine(after: -32, bars: 8, quantum: 4) == 0, "nextLine(-32, 8) = 0")

        // ── 4. target() ──
        var t = Phrase.target(after: 10, bars: 8, quantum: 4, section: nil)
        check(t.beat == 32 && t.why == "phrase", "target no section → N-line 32 phrase")
        t = Phrase.target(after: 10, bars: 16, quantum: 4, section: 32)
        check(t.beat == 32 && t.why == "section", "target section 32 before 16-bar line 64 → section wins")
        t = Phrase.target(after: 10, bars: 8, quantum: 4, section: 32)
        check(t.beat == 32 && t.why == "section", "target section ON the N-line → section")
        t = Phrase.target(after: 10, bars: 8, quantum: 4, section: 64)
        check(t.beat == 32 && t.why == "phrase", "target section after the N-line → phrase")
        t = Phrase.target(after: 10, bars: 8, quantum: 4, section: 8)
        check(t.beat == 32 && t.why == "phrase", "target section ≤ b ignored")
        t = Phrase.target(after: 10, bars: 8, quantum: 4, section: 10)
        check(t.beat == 32 && t.why == "phrase", "target section == b ignored")
        t = Phrase.target(after: 31.9999995, bars: 8, quantum: 4, section: 32)
        check(t.beat == 64 && t.why == "phrase", "target b within 1e-6 of a section line = on it (ignored, like nextLine)")
        k = c(.nan); let k2 = c(.infinity), k3 = c(1e300)
        check(k.bar == 1 && k.phrase == 1 && k2.of == 8 && k3.of == 8 && Phrase.nextLine(after: .nan, bars: 8, quantum: 4) == 32,
              "non-finite / huge beats don't trap")
        check(Phrase.timeline(log: SectionLog(), bar: Int.max, now: nil, next: nil, nextBar: nil, before: Int.max, after: Int.max).count == 129,
              "timeline clamps huge bar/before/after (no overflow)")
        t = Phrase.target(after: 10, bars: 4, quantum: 4, section: 12)
        check(t.beat == 12 && t.why == "section", "target 4-bar line 16, section 12 → section")

        // ── 5. SectionLog ──
        var log = SectionLog()
        check(log.marks.isEmpty && log.type(at: 1) == nil && !log.knows(after: 0), "SectionLog empty")
        log.note(bar: 1, type: "Intro"); log.note(bar: 9, type: "Chorus")
        check(log.marks.count == 2 && log.type(at: 1) == "Intro" && log.type(at: 8) == "Intro" && log.type(at: 9) == "Chorus" && log.type(at: 500) == "Chorus",
              "note + type(at:)")
        check(log.type(at: 0) == nil, "type(at:) before the first mark = nil")
        log.note(bar: 12, type: "Chorus")
        check(log.marks.count == 2, "same type as in force → not added")
        log.note(bar: 13, type: nil); log.note(bar: 13, type: "")
        check(log.marks.count == 2, "nil / empty type ignored")
        log.note(bar: 9, type: "Drop")
        check(log.marks.count == 2 && log.type(at: 9) == "Drop", "mark at the same bar replaces it (latest wins)")
        log.note(bar: 5, type: "Build")
        check(log.marks.map { $0.bar } == [1, 5, 9] && log.type(at: 6) == "Build", "out-of-order note stays sorted")
        check(log.knows(after: 8) && !log.knows(after: 9) && !log.knows(after: 50), "knows(after:)")
        var log2 = SectionLog(); log2.note(bar: 1, type: "Intro"); log2.note(bar: 5, type: "Build"); log2.note(bar: 9, type: "Drop")
        check(log == log2, "SectionLog Equatable by value")
        log2.note(bar: 9, type: "Verse")
        check(log != log2, "SectionLog != after a change")
        log.reset()
        check(log.marks.isEmpty && log == SectionLog(), "reset()")
        for i in 0..<300 { log.note(bar: i * 8 + 1, type: i % 2 == 0 ? "A" : "B") }
        check(log.marks.count == SectionLog.cap && log.marks.first?.bar == 44 * 8 + 1 && log.marks.last?.bar == 299 * 8 + 1,
              "cap 256 marks, oldest dropped (\(log.marks.count), first \(log.marks.first?.bar ?? -1))")

        // ── 6. timeline() on the 12/8 capture (deck 1 track) ──
        let capture: [(Int, String)] = [(1, "Intro"), (9, "Chorus"), (17, "Drop"), (25, "Verse"), (33, "Chorus"), (41, "Verse"),
                                        (49, "Chorus"), (57, "Chorus"), (65, "Drop"), (73, "Groove"), (81, "Groove"), (89, "Outro"), (97, "Outro")]
        func played(to bar: Int) -> SectionLog { var l = SectionLog(); for (b, ty) in capture where b <= bar { l.note(bar: b, type: ty) }; return l }
        let full = played(to: 97)
        check(full.marks.map { $0.bar } == [1, 9, 17, 25, 33, 41, 49, 65, 73, 89], "capture log: no mark at 57/81/97 (16-bar sections, Outro→Trim)")
        func desc(_ bl: [PhraseBlock]) -> String { bl.map { "\($0.bar):\($0.type ?? "-")/\($0.state)\($0.cont ? "+" : "")" }.joined(separator: " ") }
        func blk(_ bar: Int, _ type: String?, _ state: String, _ cont: Bool = false) -> PhraseBlock { PhraseBlock(bar: bar, bars: 8, type: type, state: state, cont: cont) }

        var tl = Phrase.timeline(log: played(to: 12), bar: 12, now: "Chorus", next: "Drop", nextBar: 17)
        check(tl == [blk(1, "Intro", "past"), blk(9, "Chorus", "now"), blk(17, "Drop", "next"), blk(25, nil, "unknown"), blk(33, nil, "unknown")],
              "timeline bar 12: [1 Intro past] 9 Chorus now, 17 Drop next, 25 unknown (\(desc(tl)))")
        check(tl.first?.cont == false, "first block cont false")

        tl = Phrase.timeline(log: played(to: 60), bar: 60, now: "Chorus", next: "Drop", nextBar: 65)
        check(tl == [blk(41, "Verse", "past"), blk(49, "Chorus", "past"), blk(57, "Chorus", "now", true), blk(65, "Drop", "next"),
                     blk(73, nil, "unknown"), blk(81, nil, "unknown")],
              "timeline bar 60: 49 Chorus past, 57 Chorus now cont, 65 Drop next (\(desc(tl)))")

        tl = Phrase.timeline(log: played(to: 80), bar: 80, now: "Groove", next: "Outro", nextBar: 81)
        check(tl == [blk(57, "Chorus", "past"), blk(65, "Drop", "past"), blk(73, "Groove", "now"), blk(81, "Outro", "next"),
                     blk(89, nil, "unknown"), blk(97, nil, "unknown")],
              "timeline bar 80: 73 Groove now, 81 Outro next (prediction) (\(desc(tl)))")
        check(tl.first?.cont == false, "first block cont false even when it continues an earlier section (57 Chorus)")

        tl = Phrase.timeline(log: played(to: 84), bar: 84, now: "Groove", next: "Outro", nextBar: 89)
        check(tl.map { $0.state } == ["past", "past", "now", "next", "unknown", "unknown"] && tl[2].type == "Groove" && tl[2].cont && tl[3].type == "Outro",
              "timeline bar 84 (countdown extended): 81 Groove now cont, 89 Outro next (\(desc(tl)))")

        tl = Phrase.timeline(log: full, bar: 20, now: "Drop", next: "Verse", nextBar: 25)
        check(tl == [blk(1, "Intro", "past"), blk(9, "Chorus", "past"), blk(17, "Drop", "now"), blk(25, "Verse", "next"),
                     blk(33, "Chorus", "seen"), blk(41, "Verse", "seen")],
              "timeline seek back to bar 20 after 97: future blocks seen with real types (\(desc(tl)))")
        tl = Phrase.timeline(log: full, bar: 44, now: "Verse", next: nil, nextBar: nil)
        check(tl.map { $0.state } == ["past", "past", "now", "seen", "seen", "seen"] && tl[3].type == "Chorus" && tl[4].type == "Chorus" && tl[4].cont && tl[5].type == "Drop",
              "timeline next nil after seek: future = seen (49 Chorus, 57 Chorus cont, 65 Drop) (\(desc(tl)))")
        tl = Phrase.timeline(log: played(to: 44), bar: 44, now: "Verse", next: nil, nextBar: nil)
        check(tl.suffix(3).allSatisfy { $0.state == "unknown" && $0.type == nil && !$0.cont }, "timeline next nil, nothing seen: future unknown")

        // grace: we crossed bar 17's line but djay's section message hasn't landed (countdown says nextBar 17 = this block)
        tl = Phrase.timeline(log: played(to: 16), bar: 17, now: "Chorus", next: "Drop", nextBar: 17)
        check(tl[2].bar == 17 && tl[2].type == "Drop" && tl[2].state == "now" && tl[3].state == "unknown", "timeline grace: current block = next type (\(desc(tl)))")
        tl = Phrase.timeline(log: SectionLog(), bar: 3, now: nil, next: nil, nextBar: nil)
        check(tl.count == 4 && tl[0].bar == 1 && tl[0].state == "now" && tl[0].type == nil, "timeline empty log, no djay info: 4 blocks, none before bar 1")
        tl = Phrase.timeline(log: played(to: 12), bar: 12, now: nil, next: "Drop", nextBar: 17)
        check(tl[1].type == "Chorus", "timeline now nil → current type from log")

        // limits
        tl = Phrase.timeline(log: full, bar: 1, now: "Intro", next: "Chorus", nextBar: 9)
        check(tl.count == 4 && tl[0].bar == 1 && tl[0].state == "now", "timeline at bar 1: no blocks before bar 1")
        tl = Phrase.timeline(log: full, bar: 9, now: "Chorus", next: "Drop", nextBar: 17)
        check(tl.map { $0.bar } == [1, 9, 17, 25, 33], "timeline at bar 9: only 1 block before")
        tl = Phrase.timeline(log: full, bar: 60, now: "Chorus", next: "Drop", nextBar: 65, before: 0, after: 1)
        check(tl.map { $0.bar } == [57, 65] && tl[0].cont == false, "timeline before 0 after 1 (first block cont false)")
        tl = Phrase.timeline(log: full, bar: 60, now: "Chorus", next: "Drop", nextBar: 65, before: 5, after: 5)
        check(tl.count == 11 && tl.first?.bar == 17 && tl.last?.bar == 97, "timeline before 5 after 5 = 11 blocks")
        tl = Phrase.timeline(log: full, bar: 70, now: "Drop", next: "Groove", nextBar: 73, line: 4)
        check(tl.allSatisfy { $0.bars == 4 } && tl.map { $0.bar } == [61, 65, 69, 73, 77, 81] && tl[3].state == "next",
              "timeline line 4: 4-bar blocks (\(desc(tl)))")

        // json
        let jb = blk(25, nil, "unknown").json, jt = blk(57, "Chorus", "now", true).json
        check(jb["type"] is NSNull && jb["bar"] as? Int == 25 && jb["bars"] as? Int == 8 && jb["state"] as? String == "unknown" && jb["cont"] as? Bool == false,
              "PhraseBlock.json unknown type = NSNull")
        check(jt["type"] as? String == "Chorus" && jt["cont"] as? Bool == true && JSONSerialization.isValidJSONObject(jt) && JSONSerialization.isValidJSONObject(jb),
              "PhraseBlock.json valid JSON")

        let n = fails - before
        print(n == 0 ? "Phrase: ALL PASS" : "Phrase: \(n) FAILED")
        return n == 0 ? 0 : 1
    }
}

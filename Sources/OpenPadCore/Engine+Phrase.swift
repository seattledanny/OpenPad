import Foundation

/// v0.6: bar counter + phrases. Counter on the clock's bar grid (4/8/16 bars, default 8, per-pad override),
/// Start on / Stop on Phrase, live.phrase (counter, next target, djay section timeline), optional phrase rings.
extension Engine {
    static let phraseDefaults: JSON = ["bars": 8, "rings": false]

    /// config.phrase with every key filled in (bad values → defaults).
    var phraseCfg: JSON {
        let c = cfg.root["phrase"] as? JSON ?? [:]
        return ["bars": Phrase.bars(c["bars"]) ?? 8, "rings": c["rings"] as? Bool ?? false]
    }
    var phraseGlobal: Int { phraseCfg["bars"] as? Int ?? 8 }
    /// The pad's phrase length: its override, else the global one.
    func phraseBars(_ p: JSON) -> Int { Phrase.bars(p["phraseBars"]) ?? phraseGlobal }

    /// Start on / Stop on Phrase target for a pad, after now + lead.
    func phraseTarget(_ p: JSON, lead: Double) -> (beat: Double, micros: Int64, why: String) {
        link.phraseTarget(bars: phraseBars(p), lead: lead)
    }

    /// `phraseSet` {patch: {bars?, rings?}}. Returns true if handled.
    func phraseCommand(_ cmd: String, _ m: JSON) -> Bool {
        guard cmd == "phraseSet" else { return false }
        let patch = m["patch"] as? JSON ?? [:]
        var c = phraseCfg
        if patch["bars"] != nil, let n = Phrase.bars(patch["bars"]) { c["bars"] = n }
        if let r = patch["rings"] as? Bool { c["rings"] = r }
        cfg.set("phrase", c); ledSent.removeAll(); dirty()
        return true
    }

    /// Counter for one pad's N at the grid beat (live pads).
    func phraseCount(_ n: Int, _ g: (beat: Double, shift: Double, next: String?, djay: Bool)) -> Phrase.Count { Phrase.count(gridBeat: g.beat, bars: n, quantum: cfg.quantum) }

    /// live.phrase.
    func phraseLive(_ g: (beat: Double, shift: Double, next: String?, djay: Bool)) -> JSON {
        let n = phraseGlobal, q = cfg.quantum, c = phraseCount(n, g)
        var j: JSON = ["bars": n, "source": link.source, "bar": c.bar, "beat": c.beat, "frac": round3(c.frac),
                       "phrase": c.phrase, "barNo": c.barNo, "downbeat": c.downbeat, "rings": phraseCfg["rings"] as? Bool ?? false]
        let t = link.phraseTarget(bars: n, lead: 0, grid: g)
        let beatsLeft = t.beat - g.shift - g.beat
        j["next"] = ["beat": round3(t.beat), "inBeats": max(1, Int(ceil(beatsLeft - 1e-6))),
                     "inBars": max(1, Int(((t.beat - g.shift) / q).rounded()) + 1 - c.barNo), "why": t.why] as JSON
        var sections: JSON? = nil
        if link.source == "djay", let l = link.djay.liveDeck, let k = link.djay.deck(l), k.loaded, let now = k.segment,
           let tb = link.djay.trackBeat(deck: l) {
            let bar = Int(floor(tb / q + 1e-6)) + 1
            let cd = DjayClock.countdown(trackBeat: tb, quantum: q, lastChange: link.djay.lastChange(deck: l))
            let next = k.upcoming
            let blocks = Phrase.timeline(log: link.djay.sectionLog(deck: l), bar: bar, now: now, next: next, nextBar: next == nil ? nil : cd.nextBar)
            sections = ["now": now, "next": next ?? NSNull(), "nextBar": next == nil ? NSNull() : cd.nextBar,
                        "inBars": next == nil ? NSNull() : cd.bars, "inBeats": next == nil ? NSNull() : cd.beats,
                        "blocks": blocks.map { $0.json }] as JSON
        }
        j["sections"] = sections ?? NSNull()
        j["hint"] = sections == nil ? "sections need djay" : NSNull()
        return j
    }

    /// Phrase rings, once per LED frame: slot → level 0..1 for an idle pad (nil = leave it alone).
    /// nil = rings off (config.phrase.rings false by default).
    func phraseRingFrame(slots: Int) -> ((Int) -> Double?)? {
        let pc = phraseCfg
        guard pc["rings"] as? Bool == true else { return nil }
        let c = phraseCount(pc["bars"] as? Int ?? 8, link.grid()), q = cfg.quantum
        if c.bar == 1 && c.beat == 1 { let f = exp(-c.frac * 4); return { _ in f } }   // phrase downbeat: every idle ring flashes
        let done = (Double(c.bar - 1) + (Double(c.beat - 1) + c.frac) / q) / Double(c.of)
        let fill = Int(ceil(Double(max(1, slots)) * done - 1e-9))
        return { $0 < fill ? 0.55 : nil }
    }
}

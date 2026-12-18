import Foundation

/// The engine's one beat clock : Ableton Link or djay OSC, or Auto (djay while its OSC is arriving
/// with a live deck, else Link). Same API LinkClock had, so Start on / Stop on / bar counter / loops don't care which.
/// Engine beat = source beat + `off`; on a source switch `off` is picked (whole bars) so the beat moves ≤ ±2 beats.
final class Clock {
    let link: LinkClock
    let djay: DjayClock
    let quantum: Double
    /// "link" | "djay" | "auto"
    var mode = "link"
    /// Active source now: "link" | "djay".
    private(set) var source = "link"
    private var off = 0.0
    private let lock = NSLock()
    /// Engine beat jumped by Δ beats (main queue). Engine → Audio.resync().
    var onJump: ((Double) -> Void)?

    init(bpm: Double, quantum: Double) {
        link = LinkClock(bpm: bpm, quantum: quantum)
        djay = DjayClock(quantum: quantum)
        self.quantum = quantum
        djay.onJump = { [weak self] d in if self?.isDjay == true { self?.jumped(d) } }   // a djay jump only matters while djay drives
    }

    private func jumped(_ d: Double) {
        if Thread.isMainThread { onJump?(d) } else { DispatchQueue.main.async { [weak self] in self?.onJump?(d) } }
    }

    /// Engine tick: pick the source; on a switch keep the grid as close as it can be.
    func refresh() {
        let want: String
        switch mode {
        case "djay": want = "djay"
        // Auto: djay once a deck has really played (so we know its tempo); back to Link only after 4 s of silence (no flip-flop).
        case "auto": want = djay.hasLocked && djay.silentFor < (isDjay ? 4 : 2) ? "djay" : "link"
        default: want = "link"
        }
        guard want != source else { return }
        let before = beatNow()
        let srcBeat = want == "djay" ? djay.beatNow() : link.beatNow()
        lock.lock(); off = quantum * ((before - srcBeat) / quantum).rounded(); source = want; lock.unlock()
        let d = srcBeat + off - before
        log(String(format: "clock: source → %@ (grid moved %+.2f beats)", want, d))
        if abs(d) > 0.02 { jumped(d) }
    }

    private var isDjay: Bool { lock.lock(); defer { lock.unlock() }; return source == "djay" }
    /// Source + offset read together (one lock), so a switch can't land between them.
    private var cur: (djay: Bool, off: Double) { lock.lock(); defer { lock.unlock() }; return (source == "djay", off) }

    // MARK: LinkClock's API
    var enabled: Bool { get { link.enabled } set { link.enabled = newValue } }
    var peers: Int { link.peers }
    var nowMicros: Int64 { link.nowMicros }
    var bpm: Double { isDjay ? djay.bpm : link.bpm }
    /// djay drives but nothing is arriving (UI shows it).
    var djayStale: Bool { isDjay && !djay.active }
    func setTempo(_ bpm: Double) { link.setTempo(bpm) }

    func beatNow() -> Double { let c = cur; return (c.djay ? djay.beatNow() : link.beatNow()) + c.off }

    /// (bar 1-4, beat 1-based, phase in the beat) — same meaning as LinkClock.position().
    func position() -> (bar: Int, beat: Int, frac: Double) {
        // From the engine beat for both sources: `off` (whole bars) moves the 1-4 bar count too.
        let c = cur, b = (c.djay ? djay.beatNow() : link.beatNow()) + c.off, inBar = b - floor(b / quantum) * quantum
        // djay: the 1-4 count follows djay's own bar number (bar 15 → 3), not our offset grid.
        let barBeat = c.djay ? (djay.liveTrackBeat() ?? b) : b
        var bar = Int(floor(barBeat / quantum + 0.02)) % 4 + 1; if bar < 1 { bar += 4 }
        return (bar, Int(floor(inBar)) + 1, inBar - floor(inBar))
    }

    func nextBoundary(every: Double, lead: Double = 0.03) -> (beat: Double, micros: Int64) {
        let c = cur, o = c.off
        if !c.djay { let r = link.nextBoundary(every: every, lead: lead); return (r.beat + o, r.micros) }
        let t = djay.beat(at: DjayClock.now() + Int64(lead * 1_000_000)) + o
        let k = floor(t / every + 1e-9), target = abs(t - k * every) < 1e-9 ? t : (k + 1) * every
        return (target, djay.micros(atBeat: target - o))
    }

    // MARK: v0.6 phrases
    /// The bar grid phrases count on, now: djay following a live deck = its track beat (djay's bar numbers); else Link's beat
    /// (djay free-running: the engine beat). engine beat = grid + shift (shift a whole number of beats).
    func gridBeat() -> (beat: Double, shift: Double) { let g = grid(); return (g.beat, g.shift) }

    /// gridBeat() + the live deck's upcoming section, in one read (live.phrase uses the same snapshot twice).
    func grid() -> (beat: Double, shift: Double, next: String?, djay: Bool) {
        let c = cur
        if c.djay {
            let g = djay.gridNow(), e = g.engine + c.off
            guard let tb = g.track else { return (e, 0, nil, true) }
            return (tb, (e - tb).rounded(), g.next, true)
        }
        return (link.beatNow(), c.off, nil, false)
    }

    /// Where Start on / Stop on Phrase lands: the first `bars`-bar line after now + lead, or djay's next section line
    /// (the next 8-bar line of the live track) when that comes first or on it. Engine beat + time + why ("phrase" | "section").
    func phraseTarget(bars n: Int, lead: Double, grid snap: (beat: Double, shift: Double, next: String?, djay: Bool)? = nil) -> (beat: Double, micros: Int64, why: String) {
        let g = snap ?? grid(), b = g.beat + lead * max(20, bpm) / 60
        let section = g.djay && g.next != nil ? Phrase.nextLine(after: b, bars: 8, quantum: quantum) : nil
        let t = Phrase.target(after: b, bars: n, quantum: quantum, section: section)
        let eb = t.beat + g.shift
        return (eb, micros(atBeat: eb), t.why)
    }

    func micros(atBeat b: Double) -> Int64 { let c = cur; return c.djay ? djay.micros(atBeat: b - c.off) : link.micros(atBeat: b - c.off) }
}

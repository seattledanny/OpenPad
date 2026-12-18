import Foundation

/// djay Pro 6 as a beat clock . djay sends each deck's bar + barPhase ~47 times a second over UDP.
/// Per deck we keep a smoothed position line (α-β filter: UDP bursts jitter by a few ms, djay's own position steps unevenly).
/// The ENGINE beat = live deck's track beat − `offset`, where `offset` is a whole number of bars, so our bars = djay's bars.
/// Seeks and deck switches move the engine beat by at most ±2 beats (one `onJump`); while a djay loop is on, whole-beat
/// jumps are absorbed so the grid doesn't stutter, and it re-lines up to the bars when the loop ends.
/// A stopped live deck: we keep running at its last tempo (loops don't freeze), and lock again when it plays.
/// Times are Link/host µs (LinkClock.micros(fromHost:)), the same clock Audio schedules on.
final class DjayClock {
    let quantum: Double
    private let lock = NSLock()
    private let state = DjayState()
    private var receiver: OSCReceiver?
    private(set) var port: UInt16 = 10000
    private(set) var error: String?
    /// + = our beat later (djay's audio comes out a little after it reports the position). Applied once, to receive times.
    var offsetMs: Double { get { lock.lock(); defer { lock.unlock() }; return _offsetMs } set { lock.lock(); _offsetMs = newValue; lock.unlock() } }
    private var _offsetMs = 0.0
    /// A live deck has played since launch (so its tempo is known). Auto waits for this.
    private var everLocked = false

    /// Called on the main queue: de-duped deck events + the live deck at that moment.
    var onEvents: (([DjayEvent], Int?) -> Void)?
    /// Engine beat jumped by Δ beats (any thread). Clock forwards it to Audio.
    var onJump: ((Double) -> Void)?

    private struct Track { var valid = false; var p0 = 0.0; var t0: Int64 = 0; var trim = 0.0; var lastObs: Int64 = 0 }
    private var tracks = [Track](repeating: Track(), count: 5)       // index = deck 1-4
    private var live: Int?
    private var following = false
    private var offset = 0.0
    private var free = (e0: 0.0, t0: Int64(0), bpm: 120.0)            // free-running line when not following
    private var lastBpm = 120.0
    private var lastPacket: Int64 = 0
    private var rateBuckets: [Int64: Int] = [:]                       // second → messages
    private var loopNow = false
    private var changeBeat: [Int: Double] = [:]                     // deck → track beat of its last 'now' section change
    private var lastNow: [Int: String] = [:]
    private var logs = [SectionLog](repeating: SectionLog(), count: 5)  // v0.6: section history per deck (this track)
    private var ident = [String](repeating: "", count: 5)               // title|artist|duration: a new track resets its log
    private(set) var jumps = 0
    private(set) var seen: [String] = []
    /// Residual |observed − predicted| (beats) on live-deck bursts that weren't seeks.
    private(set) var lockStats = (n: 0, sumAbs: 0.0, maxAbs: 0.0)

    static let alpha = 0.08, beta = 0.002, seekBeats = 0.35

    init(quantum: Double) { self.quantum = quantum; free.t0 = DjayClock.now() }
    deinit { receiver?.stop() }

    static func now() -> Int64 { LinkClock.micros(fromHost: mach_absolute_time()) }

    // MARK: socket
    var listening: Bool { lock.lock(); defer { lock.unlock() }; return receiver != nil }

    /// Open (or re-open on a new port). Returns the error text or nil.
    @discardableResult func listen(port p: UInt16) -> String? {
        lock.lock(); let old = receiver; receiver = nil; lock.unlock()
        old?.stop()
        let r = OSCReceiver(port: p)
        r.onPackets = { [weak self] msgs, t in self?.receive(msgs, at: t) }
        let err = r.start()
        lock.lock(); port = p; error = err; if err == nil { receiver = r }; lock.unlock()
        log(err == nil ? "djay: listening on 127.0.0.1:\(p)" : "djay: \(err!)")
        return err
    }
    func close() {
        lock.lock(); let old = receiver; receiver = nil; error = nil; lock.unlock()
        old?.stop(); if old != nil { log("djay: OSC closed") }
    }

    // MARK: input (receiver queue, or tests)
    func receive(_ msgs: [OSCMessage], at tRaw: Int64) {
        var out: [DjayEvent] = []
        lock.lock()
        let t = tRaw + Int64(_offsetMs * 1000)
        lastPacket = tRaw
        rateBuckets[tRaw / 1_000_000, default: 0] += msgs.count
        for m in msgs {
            for ev in state.apply(m) {
                switch ev {
                case .position(let d, let b): observe(d, b, t)
                case .playing(let d, let on):
                    if !on, (1...4).contains(d) { tracks[d].valid = false }   // next burst after a restart = fresh line
                    out.append(ev)
                case .loop(let d, let on): if d == live { setLoop(on, t) }; out.append(ev)
                case .section(let d, let now, let next):
                    for s in [now, next].compactMap({ $0 }) where !seen.contains(s) && seen.count < 24 { seen.append(String(s.prefix(32))) }
                    if (1...4).contains(d), lastNow[d] != now {
                        lastNow[d] = now
                        let at = tracks[d].valid ? trackPos(d, t) : state.deck(d)?.trackBeat
                        changeBeat[d] = at
                        // v0.6: the bar this section starts on (djay changes land on a bar line; our line may be a few ms early or late)
                        if let at, let now { resetIfNewTrack(d); logs[d].note(bar: Int((at / quantum).rounded()) + 1, type: now) }
                    }
                    out.append(ev)
                case .track(let d): resetIfNewTrack(d); out.append(ev)
                default: out.append(ev)
                }
            }
        }
        pickLive(t)
        let lv = live
        lock.unlock()
        if !out.isEmpty, let cb = onEvents { DispatchQueue.main.async { cb(out, lv) } }
    }

    /// New title/artist/duration on a deck (or unloaded) → its section log starts again.
    private func resetIfNewTrack(_ d: Int) {
        guard (1...4).contains(d), let k = state.deck(d) else { return }
        let id = k.loaded ? "\(k.title)|\(k.artist)|\(Int(k.duration.rounded()))" : ""
        if id != ident[d] {
            ident[d] = id; logs[d].reset()
            // A section that landed just before the new title: keep it in the new track's log.
            // (Only if it's at the deck's position now: the old track's last section must not carry over.)
            if k.loaded, let s = lastNow[d], let at = changeBeat[d], abs(at - k.trackBeat) < quantum { logs[d].note(bar: Int((at / quantum).rounded()) + 1, type: s) }
        }
    }

    private func rate(_ d: Int) -> Double {     // beats per second the deck is moving at
        guard let k = state.deck(d), k.playing else { return 0 }
        let bpm = k.bpm > 0 ? k.bpm : (k.songBpm > 0 ? k.songBpm : 120)
        return bpm / 60 * (1 + tracks[d].trim)
    }
    private func trackPos(_ d: Int, _ t: Int64) -> Double {
        let k = tracks[d]; return k.p0 + Double(t - k.t0) / 1_000_000 * rate(d)
    }

    private func observe(_ d: Int, _ obs: Double, _ t: Int64) {
        guard (1...4).contains(d) else { return }
        var k = tracks[d]
        let playing = state.deck(d)?.playing ?? false
        if !k.valid {
            let before = engineBeat(t)          // measured on the OLD line, before the reset
            tracks[d] = Track(valid: true, p0: obs, t0: t, trim: 0, lastObs: t)
            if d == live, playing { following = true; realign(from: before, t, grid: quantum) }
            return
        }
        let pred = trackPos(d, t), err = obs - pred
        if abs(err) > DjayClock.seekBeats {
            // Seek, loop pass, cue jump: start the line again. Live deck: the engine keeps its grid (offset absorbs it).
            let before = d == live && following ? engineBeat(t) : nil
            k.p0 = obs; k.t0 = t; k.trim = 0; k.lastObs = t; tracks[d] = k
            if let before { realign(from: before, t, grid: loopNow ? 1 : quantum) }
            return
        }
        if d == live && following && playing {
            lockStats.n += 1; lockStats.sumAbs += abs(err); lockStats.maxAbs = max(lockStats.maxAbs, abs(err))
        }
        k.p0 = pred + DjayClock.alpha * err; k.t0 = t
        if playing { k.trim = max(-0.01, min(0.01, k.trim + DjayClock.beta * err)) }
        k.lastObs = t
        tracks[d] = k
    }

    /// Live deck now: djay's state + our rule. Starts / stops following.
    private func pickLive(_ t: Int64) {
        let was = live, wasFollowing = following
        let before = engineBeat(t)
        live = state.pickLive(current: live)
        let canFollow = live.map { (state.deck($0)?.playing ?? false) && tracks[$0].valid } ?? false
        if live != was || canFollow != wasFollowing {
            if canFollow { following = true; loopNow = live.flatMap { state.deck($0)?.loopActive } ?? false; realign(from: before, t, grid: quantum) }
            else { following = false; free = (before, t, lastBpm) }
            if live != was { log("djay: live deck \(live.map(String.init) ?? "none")") }
        }
        if following, let l = live, let k = state.deck(l), k.bpm > 0 { lastBpm = k.bpm; everLocked = true }
    }

    /// Pick `offset` so the engine beat moves as little as possible while staying on the `grid` (bars normally,
    /// beats inside a djay loop). Fires onJump for a real move.
    private func realign(from before: Double, _ t: Int64, grid: Double) {
        guard let l = live else { return }
        let p = trackPos(l, t)
        offset = grid * ((p - before) / grid).rounded()
        let d = (p - offset) - before
        if abs(d) > 0.02 { jumps += 1; let cb = onJump; log(String(format: "djay: grid moved %+.2f beats", d)); DispatchQueue.main.async { cb?(d) } }
    }

    private func setLoop(_ on: Bool, _ t: Int64) {
        loopNow = on
        guard !on, following else { return }
        // Loop ended: line our bars up with djay's bars again (offset back to a whole number of bars).
        let before = engineBeat(t)
        realign(from: before, t, grid: quantum)
    }

    private func engineBeat(_ t: Int64) -> Double {
        if following, let l = live { return trackPos(l, t) - offset }
        return free.e0 + Double(t - free.t0) / 1_000_000 * free.bpm / 60
    }
    private var engineRate: Double {   // beats per second
        if following, let l = live { let r = rate(l); return r > 0 ? r : lastBpm / 60 }
        return free.bpm / 60
    }

    // MARK: clock API (same shape as LinkClock)
    var bpm: Double {
        lock.lock(); defer { lock.unlock() }
        if following, let l = live, let k = state.deck(l), k.bpm > 0 { return k.bpm }
        return following ? lastBpm : free.bpm
    }
    func beatNow() -> Double { beat(at: DjayClock.now()) }
    func beat(at t: Int64) -> Double { lock.lock(); defer { lock.unlock() }; return engineBeat(t) }
    func micros(atBeat b: Double) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let t = DjayClock.now(), r = max(0.1, engineRate)
        return t + Int64((b - engineBeat(t)) / r * 1_000_000)
    }
    /// Data in the last 2 s.
    var active: Bool { lock.lock(); defer { lock.unlock() }; return lastPacket > 0 && DjayClock.now() - lastPacket < 2_000_000 }
    var liveDeck: Int? { lock.lock(); defer { lock.unlock() }; return live }
    var hasLive: Bool { liveDeck != nil }
    var hasLocked: Bool { lock.lock(); defer { lock.unlock() }; return everLocked }
    /// Seconds since the last packet (∞ if none yet).
    var silentFor: Double { lock.lock(); defer { lock.unlock() }; return lastPacket > 0 ? Double(DjayClock.now() - lastPacket) / 1_000_000 : .infinity }
    /// Smoothed track beat of a deck now (checks + countdown).
    func trackBeat(deck d: Int) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard (1...4).contains(d), tracks[d].valid else { return nil }
        return trackPos(d, DjayClock.now())
    }
    /// Live deck's track beat while we follow it (nil when free-running).
    func liveTrackBeat() -> Double? { lock.lock(); defer { lock.unlock() }; guard following, let l = live else { return nil }; return trackPos(l, DjayClock.now()) }
    var msgRate: Int {
        lock.lock(); defer { lock.unlock() }
        let s = DjayClock.now() / 1_000_000
        rateBuckets = rateBuckets.filter { $0.key >= s - 3 }
        return rateBuckets[s - 1] ?? rateBuckets[s] ?? 0
    }
    /// v0.6: section history of a deck's current track.
    func sectionLog(deck n: Int) -> SectionLog { lock.lock(); defer { lock.unlock() }; return (1...4).contains(n) ? logs[n] : SectionLog() }
    /// v0.6: one read under one lock: engine beat (no Clock offset), the live deck's track beat (nil = not following),
    /// and its sections. Phrase math runs on the track bars.
    func gridNow() -> (engine: Double, track: Double?, live: Int?, now: String?, next: String?) {
        lock.lock(); defer { lock.unlock() }
        let t = DjayClock.now(), e = engineBeat(t)
        guard following, let l = live else { return (e, nil, live, nil, nil) }
        let k = state.deck(l)
        return (e, trackPos(l, t), l, k?.segment, k?.upcoming)
    }
    func lastChange(deck n: Int) -> Double? { lock.lock(); defer { lock.unlock() }; return changeBeat[n] }
    func deck(_ n: Int) -> DjayDeck? { lock.lock(); defer { lock.unlock() }; return state.deck(n) }

    /// Next section start = next 8-bar line (bars 1, 9, 17 …) after the bar we're in. (bar, barsToNext, beatsToNext)
    /// Grace: our smoothed clock crosses a line a few ms before djay's section message lands. For the first ½ beat of a line
    /// with no section change yet (`lastChange` = track beat of the last change), it still says this line: bars 0 = "now".
    static func countdown(trackBeat b: Double, quantum q: Double = 4, line: Int = 8, lastChange: Double? = nil) -> (nextBar: Int, bars: Int, beats: Int) {
        let bar = Int(floor(b / q)) + 1
        let blockBar = line * Int(floor(Double(bar - 1) / Double(line))) + 1, blockBeat = Double(blockBar - 1) * q
        if b - blockBeat < 0.5, (lastChange ?? -1e9) < blockBeat - 0.5 { return (blockBar, 0, 0) }
        let next = line * Int(floor(Double(bar - 1) / Double(line))) + line + 1
        let beats = max(1, Int(ceil(Double(next - 1) * q - b - 1e-6)))
        return (next, next - bar, beats)
    }

    /// live.djay, minus the engine's bits (flash, fx).
    func snapshot(mode: String) -> JSON {
        let rate = msgRate, act = active
        lock.lock(); defer { lock.unlock() }
        let t = DjayClock.now()
        var j: JSON = ["mode": mode, "listening": receiver != nil, "port": Int(port), "error": error ?? NSNull(),
                       "active": act, "rate": rate, "live": live ?? NSNull(), "seen": seen]
        j["decks"] = state.decks.map { k -> JSON in ["n": k.n, "loaded": k.loaded, "playing": k.playing, "title": k.title,
                                                     "gain": (state.gain(k.n) * 100).rounded() / 100] }
        if let l = live, let k = state.deck(l), k.loaded {
            let b = tracks[l].valid ? trackPos(l, t) : k.trackBeat
            let bar = Int(floor(b / quantum)) + 1, beat = Int(floor(b - floor(b / quantum) * quantum)) + 1
            j["track"] = ["deck": l, "title": k.title, "artist": k.artist, "bpm": ((k.bpm > 0 ? k.bpm : k.songBpm) * 10).rounded() / 10,
                          "key": DjayState.keyName(k.key >= 0 ? k.key : k.songKey) ?? NSNull(),
                          "camelot": DjayState.camelot(k.key >= 0 ? k.key : k.songKey) ?? NSNull(),
                          "playing": k.playing, "bar": bar, "beat": beat, "segment": k.segment ?? NSNull()] as JSON
            if let next = k.upcoming {
                let c = DjayClock.countdown(trackBeat: b, quantum: quantum, lastChange: changeBeat[l])
                j["section"] = ["now": k.segment ?? NSNull(), "next": next, "nextBar": c.nextBar, "barsToNext": c.bars, "beatsToNext": c.beats] as JSON
            } else { j["section"] = NSNull() }
        } else { j["track"] = NSNull(); j["section"] = NSNull() }
        return j
    }
}

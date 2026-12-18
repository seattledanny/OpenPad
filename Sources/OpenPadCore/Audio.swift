import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import CRubberBand

public struct OutputDevice { let id: AudioDeviceID; let uid: String; let name: String; let outs: Int }

/// Our own sounds: one-shots as-is, loops stretched to Link tempo with Rubber Band and started on a Link bar.
/// Main thread only, except decoding (decodeQ) and stretching (renderQ).
public final class Audio {
    public let engine = AVAudioEngine()
    private(set) var players: [String: AVAudioPlayerNode] = [:]       // key "bank-pad"
    private var gen: [String: Int] = [:]                         // bumps on every start/stop (stale completion guard)
    private let lock = NSLock()
    private var cache: [String: AVAudioPCMBuffer] = [:]           // path → buffer   (lock)
    private var _peaks: [String: [Double]] = [:]                  // (lock)
    private var _durations: [String: Double] = [:]                // (lock)
    private var _levels: [String: (Float, Double)] = [:]          // key → (peak, time)   (lock)
    private(set) var lengths: [String: Double] = [:]              // key → seconds of the buffer now playing (one-shot or one loop)
    private(set) var looping: Set<String> = []                    // keys playing as a loop
    private(set) var startMicros: [String: Int64] = [:]           // key → Link µs it starts (for "in N beats")
    private var fading = false
    private(set) var playing: Set<String> = []
    private(set) var queued: Set<String> = []
    /// Loops now playing: key → source + the tempo its current buffer was rendered at.
    private var loops: [String: (url: URL, beats: Double, bpm: Double, edit: PadEdit)] = [:]   // beats = kept beats before Screw's half-time
    private var rendering: Set<String> = []                       // keys with a re-tempo render in flight
    private let renderQ = DispatchQueue(label: "openpad.stretch", qos: .userInitiated)
    private let decodeQ = DispatchQueue(label: "openpad.decode", qos: .utility)
    var onChange: (() -> Void)?
    var onProblem: ((String) -> Void)?
    var onEnded: ((String) -> Void)?          // a one-shot played to its end (main)
    var currentBpm: () -> Double = { 120 }
    var quantum: Double = 4
    private(set) var deviceName = "System default"
    private(set) var deviceUID = ""          // active device ("" = system default)
    private(set) var wantedUID = ""          // what the user picked (kept when the interface is unplugged)
    private(set) var channels = [1, 2]
    private var wantedChannels = [1, 2]
    private var reconfiguring = false

    /// Meter 0..1 for keys that made sound in the last 400 ms (taps arrive in bursts).
    var levels: [String: Double] {
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent(); var r: [String: Double] = [:]
        for (k, v) in _levels where now - v.1 < 0.4 && v.0 > 0.001 { r[k] = Double(min(1, v.0)) }
        return r
    }
    /// Seconds since this key's sound started (negative = not yet), from the audio clock.
    func position(_ key: String) -> Double? {
        guard let p = players[key], p.isPlaying, let nt = p.lastRenderTime, let pt = p.playerTime(forNodeTime: nt) else { return nil }
        return Double(pt.sampleTime) / pt.sampleRate
    }
    func setVolume(_ key: String, _ v: Float) { if ducked[key] != nil { ducked[key] = v } else { players[key]?.volume = v } }

    // MARK: v0.5 helpers (slicer + editor)
    private var ducked: [String: Float] = [:]                    // key → volume to restore
    /// Duck a playing sound to silence (it keeps running in sync) or bring it back.
    func duck(_ key: String, on: Bool) {
        if on { guard ducked[key] == nil, let p = players[key] else { return }; ducked[key] = p.volume; p.volume = 0 }
        else if let v = ducked.removeValue(forKey: key) { players[key]?.volume = v }
    }
    /// Stop with a short volume ramp (gate slices): no click.
    func stopSoft(_ key: String, ms: Double = 8) {
        guard let p = players[key], playing.contains(key) else { stop(key); return }
        let g = gen[key], wasDucked = ducked[key] != nil, v0 = p.volume, steps = 4
        for s in 1...steps {
            Audio.after(ms / 1000 * Double(s) / Double(steps)) { [weak self] in
                guard let self, self.gen[key] == g else { return }
                if s == steps { self.stop(key); if !wasDucked { self.players[key]?.volume = v0 } }
                else { self.players[key]?.volume = v0 * Float(steps - s) / Float(steps) }   // the node playing NOW (a re-tempo may have swapped it)
            }
        }
    }
    /// Heavy render work off the main thread (same queue as the loop stretches), result back on main.
    /// Editor info + warm-ups run on their own lower-priority queue, so loop re-tempo renders never wait behind them.
    func renderAsync<T>(_ work: @escaping () -> T, done: @escaping (T) -> Void) {
        workQ.async { let r = work(); DispatchQueue.main.async { done(r) } }
    }
    private let workQ = DispatchQueue(label: "openpad.editwork", qos: .utility)
    private var warmingShots: Set<String> = []
    /// A file changed on disk (re-decoded): its edited one-shot renders are stale.
    func forgetRenders(_ url: URL) { oneShotCache = oneShotCache.filter { !$0.key.hasPrefix(url.path + "|") } }
    /// An edit made while the loop's first render was still running: applied the moment it starts.
    private var pendingEdit: [String: (beats: Double, edit: PadEdit)] = [:]
    func setPendingEdit(_ key: String, beats: Double, edit: PadEdit) { if queued.contains(key) && loops[key] == nil { pendingEdit[key] = (beats, edit) } }
    /// One-shot renders per file + edit (main thread only).
    private var oneShotCache: [String: AVAudioPCMBuffer] = [:]
    static func editKey(_ url: URL, _ e: PadEdit) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: e.json, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return url.path + "|" + d
    }
    /// The buffer a one-shot pad plays: the file as-is, or its edited render (cached; rendered now if not warmed).
    func oneShotBuffer(_ url: URL, _ e: PadEdit) -> AVAudioPCMBuffer? {
        guard let src = buffer(url) else { return nil }
        if e.isOriginal { return src }
        let k = Audio.editKey(url, e)
        if let b = oneShotCache[k] { return b }
        let t0 = Date(); guard let b = Render.oneShot(src, e) else { return nil }
        log(String(format: "audio: one-shot render %@ %.0f ms (not warmed)", url.lastPathComponent, Date().timeIntervalSince(t0) * 1000))
        if oneShotCache.count > 64 { oneShotCache.removeAll() }
        oneShotCache[k] = b; return b
    }
    /// Render a one-shot edit in the background so the next press is instant.
    func warmOneShot(_ url: URL, _ e: PadEdit) {
        guard !e.isOriginal, let src = buffer(url) else { return }
        let k = Audio.editKey(url, e); guard oneShotCache[k] == nil, !warmingShots.contains(k) else { return }
        warmingShots.insert(k)
        renderAsync({ Render.oneShot(src, e) }) { [weak self] b in
            guard let self else { return }
            self.warmingShots.remove(k)
            guard let b else { return }
            if self.oneShotCache.count > 64 { self.oneShotCache.removeAll() }
            self.oneShotCache[k] = b
        }
    }
    /// Beats one pass of a playing loop covers on the clock (Screw = ×2), nil if not a clock-locked loop.
    func loopLength(_ key: String) -> Double? { loopBeats[key] }
    /// Frames of the buffer a key plays now (self-checks: Screw = 2× length, edits re-rendered).
    func currentFrames(_ key: String) -> Int? { current[key].map { Int($0.buf.frameLength) } }

    /// Library preview: decoded off the main thread, never cached (pads keep the cache to themselves).
    private var previewGen = 0
    func preview(_ url: URL, volume: Float) {
        previewGen += 1; let g = previewGen
        stop("preview")
        decodeQ.async { [weak self] in
            guard let r = Audio.decode(url) else { DispatchQueue.main.async { self?.onProblem?("Can't read \(url.lastPathComponent)") }; return }
            DispatchQueue.main.async {
                guard let self, self.previewGen == g, self.start() else { return }
                let p = self.node("preview", format: r.0.format); let gg = (self.gen["preview"] ?? 0) + 1; self.gen["preview"] = gg
                p.stop(); p.volume = volume
                p.scheduleBuffer(r.0, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    DispatchQueue.main.async { guard let self, self.gen["preview"] == gg else { return }; self.playing.remove("preview"); self.onEnded?("preview") }
                }
                p.play(); self.playing.insert("preview")
            }
        }
    }

    var peaks: [String: [Double]] { lock.lock(); defer { lock.unlock() }; return _peaks }
    var durations: [String: Double] { lock.lock(); defer { lock.unlock() }; return _durations }

    init() {
        _ = engine.mainMixerNode
        _ = start()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.configChanged()
        }
    }

    @discardableResult private func start() -> Bool {
        if engine.isRunning { return true }
        engine.prepare()
        do { try engine.start(); log("audio: engine on, \(engine.outputNode.outputFormat(forBus: 0))"); return true }
        catch { log("audio: engine start FAILED \(error)"); onProblem?("Audio output isn't working (\(deviceName))"); return false }
    }

    // MARK: files
    private func cached(_ url: URL) -> AVAudioPCMBuffer? { lock.lock(); defer { lock.unlock() }; return cache[url.path] }

    private static func decode(_ url: URL) -> (AVAudioPCMBuffer, [Double], Double)? {
        do {
            let f = try AVAudioFile(forReading: url)
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { return nil }
            try f.read(into: b)
            return (b, peaks(b, bins: 64), Double(b.frameLength) / f.processingFormat.sampleRate)
        } catch { log("audio: can't read \(url.lastPathComponent): \(error.localizedDescription)"); return nil }
    }
    private func store(_ url: URL, _ r: (AVAudioPCMBuffer, [Double], Double)) {
        lock.lock(); cache[url.path] = r.0; _peaks[url.path] = r.1; _durations[url.path] = r.2; lock.unlock()
    }
    /// Decode on demand (main thread). Used only if preload hasn't finished yet.
    func buffer(_ url: URL) -> AVAudioPCMBuffer? {
        if let b = cached(url) { return b }
        guard let r = Audio.decode(url) else { return nil }
        store(url, r); return r.0
    }
    /// Decode files in the background (no main-thread stalls). `force` re-reads files that changed.
    func preload(_ urls: [URL], force: Bool = false, done: @escaping () -> Void) {
        let todo = force ? urls : urls.filter { cached($0) == nil }
        guard !todo.isEmpty else { return }
        decodeQ.async { [weak self] in
            for u in todo { if let r = Audio.decode(u) { self?.store(u, r) } }
            DispatchQueue.main.async(execute: done)
        }
    }

    static func peaks(_ b: AVAudioPCMBuffer, bins: Int) -> [Double] {
        guard let ch = b.floatChannelData, b.frameLength > 0 else { return [] }
        let n = Int(b.frameLength), step = max(1, n / bins); var out: [Double] = []
        for k in 0..<bins {
            var m: Float = 0; let s = k * step, e = min(n, s + step)
            if s < e { for i in stride(from: s, to: e, by: 8) { m = max(m, abs(ch[0][i])) } }
            out.append(Double(m))
        }
        let top = out.max() ?? 1; return top > 0 ? out.map { ($0 / top * 100).rounded() / 100 } : out
    }

    // MARK: play
    private func node(_ key: String, format: AVAudioFormat) -> AVAudioPlayerNode {
        if let p = players[key], p.outputFormat(forBus: 0).channelCount == format.channelCount, p.outputFormat(forBus: 0).sampleRate == format.sampleRate { return p }
        if let old = players.removeValue(forKey: key) { retire(old) }
        let p = makeNode(key, format: format)
        // Meter: peak per render buffer (audio thread → lock).
        players[key] = p; return p
    }

    /// Output latency (s): schedule this much early so sound reaches the speakers on the beat.
    public var latency: Double { engine.outputNode.presentationLatency }

    private func avTime(linkMicros us: Int64) -> AVAudioTime {
        AVAudioTime(hostTime: LinkClock.hostTime(fromMicros: us - Int64(latency * 1_000_000)))
    }

    /// One-shot (as-is). `at` = Link µs or nil for now. Returns false (and says why) if it can't play.
    @discardableResult
    func play(_ key: String, url: URL, volume: Float, at: Int64?, loop: Bool = false, edit: PadEdit = PadEdit()) -> Bool {
        guard let b = oneShotBuffer(url, edit) else { onProblem?("Can't read \(url.lastPathComponent)"); return false }
        return play(key, buffer: b, volume: volume, at: at, loop: loop)
    }
    /// Play a ready buffer (edited one-shot, a slice). `at` = Link µs or nil for now.
    @discardableResult
    func play(_ key: String, buffer b: AVAudioPCMBuffer, volume: Float, at: Int64?, loop: Bool = false) -> Bool {
        guard start() else { return false }
        ducked.removeValue(forKey: key)
        let p = node(key, format: b.format)
        let g = (gen[key] ?? 0) + 1; gen[key] = g
        clearStop(key); current[key] = (b, loop)
        p.stop(); p.volume = volume
        p.scheduleBuffer(b, at: nil, options: loop ? .loops : [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { guard let self, self.gen[key] == g else { return }; self.playing.remove(key); self.onEnded?(key); self.onChange?() }
        }
        if let at { p.play(at: avTime(linkMicros: at)); markQueued(key, until: at); startMicros[key] = at } else { p.play(); startMicros.removeValue(forKey: key) }
        lengths[key] = Double(b.frameLength) / b.format.sampleRate
        if loop { looping.insert(key) } else { looping.remove(key) }
        playing.insert(key); onChange?()
        return true
    }

    func stop(_ key: String) {
        gen[key] = (gen[key] ?? 0) + 1
        let wasStopping = stopping[key] != nil
        clearStop(key); current.removeValue(forKey: key)
        players[key]?.stop(); retiring.removeValue(forKey: key).map(retire)
        loops.removeValue(forKey: key); looping.remove(key); startMicros.removeValue(forKey: key); anchorBeat.removeValue(forKey: key); forceResync.remove(key)
        if let v = ducked.removeValue(forKey: key) { players[key]?.volume = v }
        pendingEdit.removeValue(forKey: key)
        let a = playing.remove(key) != nil
        let b = queued.remove(key) != nil
        if a || b || wasStopping { onChange?() }
    }

    func stopAll() {
        for k in Set(gen.keys).union(players.keys).union(queued).union(playing) { gen[k] = (gen[k] ?? 0) + 1; players[k]?.stop() }
        retiring.values.forEach(retire); retiring.removeAll(); anchorBeat.removeAll()
        loops.removeAll(); queued.removeAll(); playing.removeAll(); looping.removeAll(); startMicros.removeAll(); forceResync.removeAll()
        for k in Array(stopping.keys) { clearStop(k) }; current.removeAll(); onChange?()
    }

    /// Stop all our sounds at a Link time (µs): queued ones are cancelled now, the rest stop on the line.
    func stopAll(atMicros us: Int64) {
        for k in queued { stop(k) }
        let wait = max(0, Double(us - LinkClock.micros(fromHost: mach_absolute_time())) / 1_000_000 - latency)
        let snapshot = gen
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            for (k, g) in snapshot where self.gen[k] == g && self.playing.contains(k) { self.stop(k) }   // keys started after the tap keep playing
        }
    }

    /// Fade every sound out over `sec`, then stop (volumes restored for next time).
    func fadeAll(_ sec: Double) {
        for k in queued { stop(k) }   // waiting loops never start
        guard !fading, !playing.isEmpty else { stopAll(); return }
        fading = true
        let keys = Array(playing), start = keys.map { players[$0]?.volume ?? 1 }, t0 = CFAbsoluteTimeGetCurrent()
        let g = keys.map { gen[$0] }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let x = min(1, (CFAbsoluteTimeGetCurrent() - t0) / sec)
            for (n, k) in keys.enumerated() where self.gen[k] == g[n] { self.players[k]?.volume = start[n] * Float(1 - x) * Float(1 - x) }
            if x >= 1 {
                t.invalidate(); self.fading = false
                for (n, k) in keys.enumerated() where self.gen[k] == g[n] { self.stop(k); self.players[k]?.volume = start[n] }
            }
        }
        RunLoop.main.add(timer, forMode: .common)   // keeps fading while a menu or sheet is open
    }

    private func markQueued(_ key: String, until us: Int64) {
        queued.insert(key)
        let wait = max(0, Double(us - LinkClock.micros(fromHost: mach_absolute_time())) / 1_000_000)
        let g = gen[key]
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.gen[key] == g else { return }
            self.queued.remove(key); self.onChange?()
        }
    }

    // MARK: loops (Rubber Band), locked to Link beats
    /// Beat clock for bar math (set by Engine): Link or djay (Clock.swift).
    var link: Clock?
    /// Loops to hand over at the next bar even if the tempo didn't move (the grid jumped).
    private var forceResync: Set<String> = []
    /// key → Link beat where loop pass 1 started. Beats don't change with tempo, so phase survives tempo moves.
    private(set) var anchorBeat: [String: Double] = [:]
    private var loopBeats: [String: Double] = [:]               // key → loop length in beats
    private var retiring: [String: AVAudioPlayerNode] = [:]     // old node playing until the swap bar

    /// (progress 0..1, pass number) for a playing loop, from the Link beat (not the audio buffer).
    func loopPhase(_ key: String, beatNow: Double) -> (p: Double, n: Int)? {
        guard let a = anchorBeat[key], let L = loopBeats[key], L > 0, beatNow >= a else { return nil }
        let x = (beatNow - a) / L
        return (x - floor(x), Int(floor(x)) + 1)
    }

    /// Bar counter for a playing loop (v0.3): bar 1...bars inside the loop, beat 1...quantum inside the bar.
    func loopBar(_ key: String, beatNow: Double) -> (bar: Int, bars: Int, beat: Int)? {
        guard let a = anchorBeat[key], let L = loopBeats[key], L > 0, beatNow >= a, quantum > 0 else { return nil }
        let inLoop = (beatNow - a).truncatingRemainder(dividingBy: L)
        let bars = max(1, Int((L / quantum).rounded()))
        return (min(bars, Int(inLoop / quantum) + 1), bars, Int(inLoop.truncatingRemainder(dividingBy: quantum)) + 1)
    }

    /// A fresh player for `key` (not stored), with the meter tap.
    private func makeNode(_ key: String, format: AVAudioFormat) -> AVAudioPlayerNode {
        let p = AVAudioPlayerNode(); engine.attach(p); engine.connect(p, to: engine.mainMixerNode, format: format)
        p.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in   // never touch the node in here (deadlock)
            guard let self, let ch = buf.floatChannelData, buf.frameLength > 0 else { return }
            var m: Float = 0; let n = Int(buf.frameLength)
            for c in 0..<Int(buf.format.channelCount) { for i in stride(from: 0, to: n, by: 4) { m = max(m, abs(ch[c][i])) } }
            self.lock.lock(); self._levels[key] = (m, CFAbsoluteTimeGetCurrent()); self.lock.unlock()
        }
        return p
    }
    private func retire(_ p: AVAudioPlayerNode) { p.stop(); p.removeTap(onBus: 0); engine.detach(p) }

    /// Start a loop of `beats` kept beats on the next bar (bar picked AFTER the render, so it's never in the past).
    /// v0.5: every render goes through Render.loop (key, Screw half-time, Chop, trims…); `edit` default = the original.
    /// v0.6: `at` picks the start (engine beat + µs) from the lead seconds, AFTER the render (Start on Phrase). nil = next bar.
    func startLoop(_ key: String, url: URL, beats: Double, volume: Float, edit: PadEdit = PadEdit(),
                   at pick: ((Double) -> (beat: Double, micros: Int64))? = nil) {
        guard let src = buffer(url) else { onProblem?("Can't read \(url.lastPathComponent)"); return }
        guard let link else { return }
        let g = (gen[key] ?? 0) + 1; gen[key] = g
        clearStop(key)
        let bpm = currentBpm(), q = quantum
        queued.insert(key); onChange?()
        renderQ.async { [weak self] in
            let t0 = Date()
            let out = Render.loop(src, edit, beats: beats, bpm: bpm, quantum: q)
            DispatchQueue.main.async {
                guard let self, self.gen[key] == g else { return }
                guard let out else { self.queued.remove(key); self.onChange?(); self.onProblem?("Couldn't stretch \(url.lastPathComponent)"); return }
                log(String(format: "audio: stretched %@ → %.2fs (%.1f BPM) in %.0f ms", url.lastPathComponent, Double(out.frameLength) / out.format.sampleRate, bpm, Date().timeIntervalSince(t0) * 1000))
                guard self.start() else { self.queued.remove(key); self.onChange?(); return }
                let p = self.node(key, format: out.format); p.stop(); p.volume = volume
                p.scheduleBuffer(out, at: nil, options: .loops, completionHandler: nil)
                let bar = pick?(self.latency + 0.02) ?? link.nextBoundary(every: q, lead: self.latency + 0.02)
                p.play(at: self.avTime(linkMicros: bar.micros))
                self.current[key] = (out, true)
                self.loops[key] = (url, beats, bpm, edit); self.anchorBeat[key] = bar.beat; self.loopBeats[key] = beats * edit.timeFactor
                if let pe = self.pendingEdit.removeValue(forKey: key), pe.edit != edit || pe.beats != beats { self.loops[key] = (url, pe.beats, bpm, pe.edit); self.forceResync.insert(key) }
                self.lengths[key] = Double(out.frameLength) / out.format.sampleRate; self.looping.insert(key); self.startMicros[key] = bar.micros
                self.playing.insert(key); self.markQueued(key, until: bar.micros); self.onChange?()
                let now = self.currentBpm(); if abs(now - bpm) / now > 0.002 || !self.forceResync.isEmpty { self.retempo(now) }   // tempo moved (or the grid jumped) while we rendered
            }
        }
    }

    /// Link tempo moved: re-render each playing loop (latest tempo only) and hand over on the next bar,
    /// starting the new buffer at the loop's current Link phase, so it stays locked to the DJ's bars.
    func retempo(_ bpm: Double) {
        guard let link else { return }
        for (key, l) in loops where (abs(l.bpm - bpm) / bpm > 0.002 || forceResync.contains(key)) && !rendering.contains(key) {
            guard let src = cached(l.url) else { continue }
            forceResync.remove(key)   // only once a render really starts (a cache miss keeps it for next time)
            rendering.insert(key)
            let g = gen[key], q = quantum
            renderQ.async { [weak self] in
                let out = Render.loop(src, l.edit, beats: l.beats, bpm: bpm, quantum: q)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.rendering.remove(key)
                    guard let out else {
                        log("audio: re-render FAILED for \(key)")
                        if let cur = self.loops[key], cur.edit != l.edit || cur.beats != l.beats { self.onProblem?("Couldn't apply the edit to this loop") }
                        else { self.onProblem?("Loop couldn't follow the new tempo") }
                        return }
                    guard self.gen[key] == g, let old = self.players[key], old.isPlaying, self.engine.isRunning,
                          let anchor = self.anchorBeat[key] else { return }
                    let L = l.beats * l.edit.timeFactor                                                 // v0.5: an edit can change the length (Screw)
                    var bar = link.nextBoundary(every: q, lead: self.latency + 0.03)
                    // v0.6: a loop still waiting for its phrase line hands over AT that line (phase 0), never before it.
                    if anchor > bar.beat + 1e-6 { bar = (anchor, link.micros(atBeat: anchor)) }
                    let phase = (bar.beat - anchor).truncatingRemainder(dividingBy: L) / L        // 0..1 into the loop at the swap bar
                    let total = AVAudioFramePosition(out.frameLength), off = AVAudioFramePosition((phase * Double(total)).rounded()) % max(1, total)
                    let p = self.makeNode(key, format: out.format); p.volume = old.volume
                    p.scheduleBuffer(Audio.slice(out, from: off), at: nil, options: [], completionHandler: nil)
                    p.scheduleBuffer(out, at: nil, options: .loops, completionHandler: nil)
                    p.play(at: self.avTime(linkMicros: bar.micros))
                    self.players[key] = p; self.retiring[key].map(self.retire); self.retiring[key] = old; self.current[key] = (out, true)
                    self.loopBeats[key] = L
                    let wait = max(0, Double(bar.micros - LinkClock.micros(fromHost: mach_absolute_time())) / 1_000_000 - self.latency)
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                        guard let self, self.retiring[key] === old else { return }
                        self.retiring.removeValue(forKey: key); self.retire(old)
                    }
                    if let cur = self.loops[key], cur.edit == l.edit, cur.beats == l.beats { self.loops[key] = (l.url, l.beats, bpm, l.edit) }
                    else if self.loops[key] != nil { self.forceResync.insert(key) }   // edited again mid-render: one more pass
                    self.lengths[key] = Double(out.frameLength) / out.format.sampleRate
                    log(String(format: "audio: loop %@ re-tempo %.1f BPM, swap at beat %.0f, phase %.2f", key, bpm, bar.beat, phase))
                    let now = self.currentBpm(); if abs(now - bpm) / now > 0.002 || !self.forceResync.isEmpty { self.retempo(now) }   // still moving, or a grid jump came in mid-render
                }
            }
        }
    }

    /// v0.5: a playing loop's edit changed: re-render with it and hand over at the next bar, at its phase (like a tempo move).
    func reedit(_ key: String, beats: Double, edit: PadEdit) {
        guard let l = loops[key] else { return }
        loops[key] = (l.url, beats, l.bpm, edit); forceResync.insert(key); retempo(currentBpm())
    }
    /// The edit a playing loop was last rendered with (nil = not a playing loop).
    func loopEdit(_ key: String) -> PadEdit? { loops[key]?.edit }

    /// The clock's grid jumped (djay seek / deck switch / source switch): every playing loop re-starts at its phase on the new grid, at the next bar.
    func resync() {
        forceResync = Set(loops.keys); retempo(currentBpm())
    }

    // MARK: scheduled stop (v0.3 §8 "Stop on")
    /// key → Link µs the sound will stop at (a stop is queued). Cleared on stop / cancel / a new start.
    public private(set) var stopping: [String: Int64] = [:]
    private var current: [String: (buf: AVAudioPCMBuffer, loop: Bool)] = [:]   // buffer the key's node plays now
    private var stopToken: [String: Int] = [:]                               // stale guard for the stop timers
    private(set) var stopFinal: [String: (t0: Int64, frames: Int)] = [:]     // handover done: last segment start + length
    static let stopLead = 0.25                                               // swap to the last segment this long before the stop

    /// Main-queue timer with ~1 ms leeway (asyncAfter can drift tens of ms).
    static func after(_ sec: Double, _ f: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.schedule(deadline: .now() + max(0, sec), leeway: .milliseconds(1))
        t.setEventHandler { f(); t.cancel() }   // the handler keeps `t` alive until it fires
        t.resume()
    }

    private func clearStop(_ key: String) {
        stopToken[key] = (stopToken[key] ?? 0) + 1
        stopping.removeValue(forKey: key); stopFinal.removeValue(forKey: key)
    }

    /// Stop `key` at a Link time (µs), sample-accurate: ~250 ms before, the node is swapped for one that plays
    /// exactly up to that time (no loop), then the key is cleaned up on the line. Queued (not started) = stop now.
    /// A time already (nearly) past = stop now.
    public func stop(_ key: String, atMicros us: Int64) {
        guard playing.contains(key) || queued.contains(key) else { return }
        let nowUs = LinkClock.micros(fromHost: mach_absolute_time())
        if queued.contains(key) || us <= nowUs + Int64((latency + 0.04) * 1_000_000) { stop(key); return }
        if stopFinal[key] != nil { return }   // last segment already scheduled: it ends on the line already set
        clearStop(key)
        let t = stopToken[key]!; stopping[key] = us
        let left = Double(us - nowUs) / 1_000_000
        Audio.after(left - latency - Audio.stopLead) { [weak self] in
            guard let self, self.stopToken[key] == t else { return }
            self.lastSegment(key, until: us)
        }
        Audio.after(left - latency + 0.03) { [weak self] in
            guard let self, self.stopToken[key] == t else { return }   // cancelled, restarted or stopped since
            self.stop(key)
        }
        onChange?()
    }

    /// Cancel a queued stop (keeps playing). false = nothing queued, or too late (the last segment is already scheduled).
    @discardableResult public func cancelStop(_ key: String) -> Bool {
        guard stopping[key] != nil, stopFinal[key] == nil else { return false }
        clearStop(key); onChange?(); return true
    }

    /// Swap to a node that plays from the current position up to `us` exactly, then nothing.
    private func lastSegment(_ key: String, until us: Int64) {
        guard let old = players[key], old.isPlaying, let cur = current[key], engine.isRunning else {
            log("audio: \(key) no last segment (node \(players[key]?.isPlaying ?? false), buffer \(current[key] != nil))"); return }   // the line timer still stops it
        let buf = cur.buf, sr = buf.format.sampleRate, total = Int(buf.frameLength)
        guard total > 0 else { return }
        let t0 = LinkClock.micros(fromHost: mach_absolute_time()) + Int64((latency + 0.03) * 1_000_000)
        let n = Int((Double(us - t0) / 1_000_000 * sr).rounded())
        guard n > 0 else { log("audio: \(key) last segment too late"); return }
        var off: Int
        if cur.loop, let a = anchorBeat[key], let L = loopBeats[key], L > 0, let link {
            let beatT0 = link.beatNow() + Double(t0 - link.nowMicros) / 1_000_000 * link.bpm / 60
            guard beatT0 >= a else { log("audio: \(key) last segment before the loop start"); return }
            off = Int(((beatT0 - a).truncatingRemainder(dividingBy: L) / L * Double(total)).rounded()) % total
        } else {   // one-shot (or plain .loops sound): position from the node's own clock
            guard let rt = old.lastRenderTime, rt.isHostTimeValid, let pt = old.playerTime(forNodeTime: rt), pt.isSampleTimeValid else {
                log("audio: \(key) last segment: no player time"); return }
            let renderAt = AVAudioTime.seconds(forHostTime: LinkClock.hostTime(fromMicros: t0 - Int64(latency * 1_000_000)))
            let s0 = (Double(pt.sampleTime) + (renderAt - AVAudioTime.seconds(forHostTime: rt.hostTime)) * pt.sampleRate) * sr / pt.sampleRate
            guard s0 >= 0 else { log("audio: \(key) last segment: node not started yet"); return }
            off = Int(s0.rounded())
            if cur.loop { off %= total } else if off >= total { log("audio: \(key) ends by itself before the line"); return }
        }
        let frames = cur.loop ? n : min(n, total - off)
        guard let seg = AVAudioPCMBuffer(pcmFormat: buf.format, frameCapacity: AVAudioFrameCount(frames)),
              let src = buf.floatChannelData, let dst = seg.floatChannelData else { log("audio: \(key) last segment: no buffer"); return }
        seg.frameLength = AVAudioFrameCount(frames)
        for c in 0..<Int(buf.format.channelCount) {
            var w = 0, r = off
            while w < frames { let k = min(frames - w, total - r); (dst[c] + w).update(from: src[c] + r, count: k); w += k; r = (r + k) % total }
        }
        gen[key] = (gen[key] ?? 0) + 1   // drops in-flight re-tempo renders and old completion handlers
        loops.removeValue(forKey: key); forceResync.remove(key)   // no more re-tempo for this pass
        let p = makeNode(key, format: buf.format); p.volume = old.volume
        p.scheduleBuffer(seg, at: nil, options: [], completionHandler: nil)
        p.play(at: avTime(linkMicros: t0))
        players[key] = p; retiring[key].map(retire); retiring[key] = old; current[key] = (seg, false)
        stopFinal[key] = (t0, frames)
        let wait = max(0, Double(t0 - LinkClock.micros(fromHost: mach_absolute_time())) / 1_000_000 - latency)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.retiring[key] === old else { return }
            self.retiring.removeValue(forKey: key); self.retire(old)
        }
        log(String(format: "audio: %@ last segment %d frames from %d, ends at the stop line", key, frames, off))
    }

    /// Frames [from, end) as a new buffer (to start a loop mid-way).
    static func slice(_ b: AVAudioPCMBuffer, from: AVAudioFramePosition) -> AVAudioPCMBuffer {
        let n = Int(b.frameLength), f = max(0, min(n, Int(from)))
        guard f > 0, let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(max(1, n - f))),
              let src = b.floatChannelData, let dst = out.floatChannelData else { return b }
        out.frameLength = AVAudioFrameCount(n - f)
        for c in 0..<Int(b.format.channelCount) { dst[c].update(from: src[c] + f, count: n - f) }
        return out
    }

    /// Offline Rubber Band stretch to an exact length (frames trimmed/padded so the loop is sample-exact).
    static func stretch(_ src: AVAudioPCMBuffer, toSeconds sec: Double) -> AVAudioPCMBuffer? {
        let sr = src.format.sampleRate, chs = Int(src.format.channelCount), n = Int(src.frameLength)
        guard let inData = src.floatChannelData, n > 0, sec > 0, chs > 0,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: AVAudioChannelCount(chs)) else { return nil }
        let target = Int((sec * sr).rounded())
        let ratio = Double(target) / Double(n)
        guard target > 0, let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(target)), let o = out.floatChannelData else { return nil }
        out.frameLength = AVAudioFrameCount(target)
        if abs(ratio - 1) < 0.0005 {   // close enough: copy
            for c in 0..<chs { for i in 0..<target { o[c][i] = i < n ? inData[c][i] : 0 } }
            return out
        }
        let opts = Int32(bitPattern: UInt32(RubberBandOptionProcessOffline.rawValue | RubberBandOptionEngineFiner.rawValue))
        guard let rb = rubberband_new(UInt32(sr), UInt32(chs), opts, ratio, 1.0) else { return nil }
        defer { rubberband_delete(rb) }
        let block = 4096, outBlock = block * 4
        rubberband_set_expected_input_duration(rb, UInt32(n))
        rubberband_set_max_process_size(rb, UInt32(block))
        // Stable per-channel scratch buffers (freed on return).
        let scratch = (0..<chs).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: outBlock) }
        defer { scratch.forEach { $0.deallocate() } }
        var ptrs = [UnsafePointer<Float>?](repeating: nil, count: chs)
        var outPtrs: [UnsafeMutablePointer<Float>?] = scratch.map { Optional($0) }
        var pos = 0
        while pos < n {   // study pass
            let len = min(block, n - pos)
            for c in 0..<chs { ptrs[c] = UnsafePointer(inData[c] + pos) }
            rubberband_study(rb, &ptrs, UInt32(len), pos + len >= n ? 1 : 0); pos += len
        }
        var written = 0
        func drain() {
            while true {
                let avail = Int(rubberband_available(rb)); if avail <= 0 { return }
                let got = Int(rubberband_retrieve(rb, &outPtrs, UInt32(min(avail, outBlock))))
                if got <= 0 { return }
                let keep = max(0, min(got, target - written))
                for c in 0..<chs where keep > 0 { (o[c] + written).update(from: scratch[c], count: keep) }
                written += got
            }
        }
        pos = 0
        while pos < n {   // process pass
            let len = min(block, n - pos)
            for c in 0..<chs { ptrs[c] = UnsafePointer(inData[c] + pos) }
            rubberband_process(rb, &ptrs, UInt32(len), pos + len >= n ? 1 : 0); pos += len
            drain()
        }
        drain()
        if written < target { for c in 0..<chs { for i in written..<target { o[c][i] = 0 } } }
        return out
    }

    // MARK: output device
    static func devices() -> [OutputDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let outs = outputChannels(id); guard outs > 0 else { return nil }
            return OutputDevice(id: id, uid: stringProp(id, kAudioDevicePropertyDeviceUID), name: stringProp(id, kAudioObjectPropertyName), outs: outs)
        }
    }
    private static func stringProp(_ id: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &s) == noErr, let v = s?.takeRetainedValue() else { return "" }
        return v as String
    }
    private static func outputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16); defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// The user picks the output (uid "" = system default) and the stereo pair, e.g. [3,4] on a 4-out interface.
    /// Picking a new output stops our sounds (decision: cut, don't glitch).
    func setOutput(uid: String, channels: [Int]) {
        wantedUID = uid; wantedChannels = channels
        stopAll()
        apply()
    }

    /// Point the engine at the wanted device (or the system default if it's missing) and route L/R to the pair.
    private func apply() {
        reconfiguring = true; defer { reconfiguring = false; lastApply = Date() }
        engine.stop()
        let dev = Audio.devices().first { $0.uid == wantedUID }
        if !wantedUID.isEmpty && dev == nil { log("audio: \(wantedUID) not found, using system default"); onProblem?("Audio interface not found: playing on the Mac for now") }
        guard let au = engine.outputNode.audioUnit else { log("audio: no output unit"); onProblem?("Audio output isn't available"); start(); return }
        var id: AudioDeviceID = dev?.id ?? Audio.defaultOutput()
        let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if st != noErr { log("audio: set device FAILED \(st)"); onProblem?("Couldn't switch audio output (\(st))") }
        deviceUID = dev?.uid ?? ""; deviceName = dev?.name ?? "System default"
        let outs = dev?.outs ?? Audio.outputChannels(id)
        var pair = wantedChannels
        if pair.count != 2 || pair[0] == pair[1] || !pair.allSatisfy({ (1...max(1, outs)).contains($0) }) {
            if pair != [1, 2] { log("audio: \(deviceName) has \(outs) outs, can't use ch \(pair); using 1/2") }
            pair = [1, 2]
        }
        self.channels = pair
        // Stereo into the chosen pair: mixer → output as 2 ch, the channel map sends L/R to the pair.
        let sr = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if let fmt = AVAudioFormat(standardFormatWithSampleRate: sr > 0 ? sr : 48000, channels: 2) {
            engine.disconnectNodeOutput(engine.mainMixerNode)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: fmt)
        }
        if outs >= 2 {   // always set it, so a 2-out device never keeps an old 4-out map
            var map = [Int32](repeating: -1, count: outs); map[pair[0] - 1] = 0; map[pair[1] - 1] = 1
            let ms = AudioUnitSetProperty(au, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 0, &map, UInt32(map.count * MemoryLayout<Int32>.size))
            log("audio: channel map \(map) → \(ms == noErr ? "ok" : "FAILED \(ms)")")
        }
        log("audio: out = \(deviceName) ch \(pair[0])/\(pair[1])")
        start()
        onChange?()
    }

    /// Device list or format changed (plug/unplug). The system already stopped the engine; rebuild, re-pick the wanted device.
    private var lastApply = Date.distantPast
    private func configChanged() {
        // Our own apply() posts this too (later, on main): ignore it for a moment, or we'd rebuild in a loop.
        guard !reconfiguring, Date().timeIntervalSince(lastApply) > 0.8 else { return }
        let hadSound = !playing.isEmpty
        log("audio: config changed, rebuilding")
        for k in Array(players.keys) { gen[k] = (gen[k] ?? 0) + 1; players[k]?.stop() }
        retiring.values.forEach(retire); retiring.removeAll(); anchorBeat.removeAll()
        loops.removeAll(); queued.removeAll(); playing.removeAll(); looping.removeAll(); startMicros.removeAll(); forceResync.removeAll()
        apply()
        if hadSound { onProblem?("Audio output changed: sounds stopped") }
    }

    static func defaultOutput() -> AudioDeviceID {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id); return id
    }
}

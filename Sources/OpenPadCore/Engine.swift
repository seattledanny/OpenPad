import Foundation

/// What the engine talks to. The web window today; any other UI later (a new design = a new ui/ folder).
public protocol EngineView: AnyObject {
    func update(_ state: JSON)       // structure: config + status (on change)
    func live(_ live: JSON)          // ~15 Hz: pad states, Link clock, meters
    func library(_ lib: JSON)        // after a folder scan
    func event(_ ev: JSON)           // hit / side / midi / toast
    func chooseFile(_ done: @escaping (String?) -> Void)
    func chooseFolder(_ done: @escaping (String?) -> Void)
    func chooseSavePath(_ suggested: String, _ done: @escaping (String?) -> Void)   // v0.8 Export: Save panel
    func chooseOpenpad(_ done: @escaping (String?) -> Void)                           // v0.8 Import: Open panel (.openpad)
    func openURL(_ url: URL)                                                          // v0.8 links (sources, GitHub)
}
/// Test views and older UIs: no panels, no browser.
public extension EngineView {
    func chooseSavePath(_ suggested: String, _ done: @escaping (String?) -> Void) { done(nil) }
    func chooseOpenpad(_ done: @escaping (String?) -> Void) { done(nil) }
    func openURL(_ url: URL) {}
}

/// The router. Pad press → sound / DJ-app MIDI / SoundSwitch MIDI. Owns every LED on every controller.
/// Reads intents (`command`), publishes state (`state()`, `liveState()`). No UI code in here.
/// v0.3: up to 2 controllers (devices), each described by a profile (Profile.swift). Pad key = "<device>/<bank>-<slot>".
/// Split: Devices.swift (device commands + state), LED.swift (LED drivers, test, Color check), Learn.swift.
public final class Engine {
    public let cfg = Config()
    let midi: MIDI
    /// Beat clock: Link or djay OSC (Clock.swift). Old name kept: every bar/beat call goes through here.
    let link: Clock
    public let audio = Audio()
    let library = Library()
    public weak var ui: EngineView?

    var hwBanks: [String: Int] = [:]    // device → bank the hardware is on (bank bars / app bank)
    var viewBanks: [String: Int] = [:]  // device → bank shown on screen
    var pressed: Set<String> = []
    var pressedType: [String: String] = [:]
    var djToggled: Set<String> = []
    var mappingLoadedFor: Set<String> = []   // v0.8: devices whose last mapping was loaded since they connected
    var lastHit: [String: (Int, Int)] = [:]  // v0.8: device → last pad hit on the hardware (knob "pad volume")
    var knobWork: DispatchWorkItem?          // v0.8: debounced knob save
    var djOn: Set<String> = []       // the DJ app said "on" (MIDI back into "OpenPad In")
    var latched: Set<String> = []    // lights pads that are on
    var shift = false
    var midiSeen = false
    var teachInfo: JSON?
    var taps: [Date] = []
    var lastBpm = 0.0
    var lastPos = ""
    var ledSent: [String: [Int: (Int, Int)]] = [:]   // device → LED msg key → (colour vel, brightness)
    var ledTestRun: (device: String, start: Date, until: Date)?
    var ledShowRun: (device: String, velocities: [Int], bright: Int, until: Date)?
    var lightsPic: (rgb: [Double], at: Date)?   // v0.9 Lights: last 4x4 picture from the page (Engine+Lights.swift)
    var tiltNow: [String: (x: Double, y: Double)] = [:]   // v0.9: device → tilt -1..1
    var tiltSent: [String: (x: Double, y: Double)] = [:]
    var ledRot: [String: Int] = [:]                        // v0.9: device → frame the capped LED send goes on from
    var pushWork: DispatchWorkItem?
    var devCache: (Date, [JSON])?
    var timer: Timer?
    var tickN = 0
    var sideHold: [String: DispatchWorkItem] = [:]
    var previewPath: String?
    var lastSection: [Int: String] = [:]     // djay deck → section we last acted on
    var flashAt: Int64?                      // ring flash start (µs)
    var clockCache: JSON?
    var sectionFired: [(String, String)] = []   // (section, pad key) log for self-checks
    var slice = SliceRuntime()                  // v0.5 hold-to-slice (Engine+Slice.swift)
    var sliceSettle: DispatchWorkItem?
    lazy var autotagger: AutoTagger = makeAutoTagger()       // v0.7 (AutoTag.swift)
    let taggerEnv = TaggerEnv()
    var bankSnapshot: (device: String, bank: Int, pads: [(Int, JSON)])?   // v0.7 loadBank → one-level undo
    var indexSaveWork: DispatchWorkItem?
    var libPushWork: DispatchWorkItem?

    /// Bank the viewed device's hardware is on (v0.2 name).
    var hwBank: Int { hwBank(nil) }
    func hwBank(_ d: String?) -> Int { hwBanks[cfg.id(d)] ?? 1 }
    /// Bank shown on screen for the viewed device.
    public var viewBank: Int { viewBank(nil) }
    func viewBank(_ d: String?) -> Int { let i = cfg.id(d); return viewBanks[i] ?? hwBank(i) }

    public init() {
        midi = MIDI(devices: [], virtualName: cfg.portName)
        link = Clock(bpm: (cfg.link["startTempo"] as? NSNumber)?.doubleValue ?? 120, quantum: cfg.quantum)
        link.enabled = cfg.link["enabled"] as? Bool ?? true
        midi.onMessage = { [weak self] d, m in self?.handle(d, m) }
        midi.onAppMessage = { [weak self] in self?.handleApp($0) }
        midi.onLearn = { [weak self] s, m in self?.learnMessage(s, m) }
        midi.onSources = { [weak self] s in self?.ui?.event(["kind": "learnSources", "sources": s]); self?.dirty() }
        midi.onConnectionChange = { [weak self] in
            guard let self else { return }
            self.ledSent.removeAll()           // (re)plugged: send every LED again
            self.sliceEnd()                    // a held pad's release never comes after an unplug
            self.autoLoadMappings()            // v0.8: plugged in → its last mapping
            self.dirty()
        }
        midi.setDevices(midiMatches())
        audio.onChange = { [weak self] in self?.dirty() }
        audio.onProblem = { [weak self] in self?.toast($0) }
        audio.onEnded = { [weak self] k in if k == "preview", let p = self?.previewPath { self?.ui?.event(["kind": "previewEnd", "path": p]) } }
        audio.currentBpm = { [link] in link.bpm }
        audio.quantum = cfg.quantum
        audio.link = link
        setUpClock()
        audio.setOutput(uid: cfg.audio["deviceUID"] as? String ?? "", channels: cfg.audio["channels"] as? [Int] ?? [1, 2])
        audio.engine.mainMixerNode.outputVolume = Float(max(0, min(100, (cfg.audio["master"] as? NSNumber)?.doubleValue ?? 100)) / 100)   // v0.8 knob
        preload()
        rescanLibrary()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common); timer = t
        log("engine: up, \(versionLabel)")
    }

    /// Every (device, bank, slot, pad) in the config.
    func allPads() -> [(String, Int, Int, JSON)] {
        var r: [(String, Int, Int, JSON)] = []
        for d in cfg.deviceIds { for (bi, b) in cfg.banks(d).enumerated() { for (i, p) in (b["pads"] as? [JSON] ?? []).enumerated() { r.append((d, bi + 1, i, p)) } } }
        return r
    }

    /// Decode every sound pad's file in the background; the page gets waveforms when done.
    func preload(force: [URL] = []) {
        let urls = allPads().compactMap { _, _, _, p in p["type"] as? String == "sound" ? cfg.fileURL(p["file"] as? String ?? "") : nil }
        audio.preload(urls) { [weak self] in self?.dirty(); self?.sliceWarmAll(); self?.warmEditedOneShots() }
        if !force.isEmpty { force.forEach(audio.forgetRenders); audio.preload(force, force: true) { [weak self] in self?.dirty(); self?.warmEditedOneShots(); self?.sliceWarmAll() } }
    }

    var libraryFolder: String { (cfg.root["library"] as? JSON)?["folder"] as? String ?? Library.defaultFolder }
    /// `reply` (b9 Rescan button / ⌘R): once the new list is in, tell the page with a "rescanned" event (count + built-in or not).
    func rescanLibrary(reply: Bool = false) {
        if libraryFolder == Library.defaultFolder { try? FileManager.default.createDirectory(atPath: Library.defaultFolder, withIntermediateDirectories: true) }
        var sent = false
        refreshTaggerEnv()   // v0.7: folder / auto-tag settings may have changed
        library.scan(libraryFolder) { [weak self] lib in
            guard let self else { return }
            self.ui?.library(self.libraryJSON(lib))
            if lib["final"] as? Bool == true { self.afterScan() }   // v0.7: index saved + untagged files queued once the scan settles
            if reply && !sent { sent = true; self.ui?.event(["kind": "rescanned", "count": self.library.items.count, "fallback": self.library.fallback]); log("library: rescanned, \(self.library.items.count) items") }
        }
    }

    // MARK: incoming MIDI (controllers), resolved through each device's profile
    func handle(_ dev: String, _ m: MIDIMsg) {
        guard let p = cfg.profile(dev) else { return }
        midiSeen = true
        let note = m.kind == .cc ? nil : Optional(m.d1), cc = m.kind == .cc ? Optional(m.d1) : nil
        let down = m.kind == .noteOn || (m.kind == .cc && m.d2 > 0)
        if let b = p.bankFor(ch: m.channel, note: note, cc: cc) {
            if down { setHwBank(dev, b); midiLog("\(m) → <b>bank \(b)</b>") }
            return
        }
        if let r = p.resolve(ch: m.channel, note: note, cc: cc) {
            let b = r.bank ?? hwBank(dev)
            if r.bank != nil, b != hwBank(dev) { setHwBank(dev, b) }
            if down { lastHit[dev] = (b, r.slot); padDown(b, r.slot, device: dev, source: m.description) } else { padUp(b, r.slot, device: dev) }
            return
        }
        if let s = p.side(ch: m.channel, note: note, cc: cc) { side(s.key, down: down, device: dev, source: m.description); return }
        if let c = p.control(ch: m.channel, note: note, cc: cc) { control(c, value: m.kind == .noteOff ? 0 : m.d2, device: dev, source: m.description); return }   // v0.8
        if m.kind == .cc, let ax = p.tiltAxis(ch: m.channel, cc: cc) { tiltIn(dev, ax, m.d2, center: p.tiltCenter); return }   // v0.9 Lights
        if m.kind != .noteOff { midiLog(m.description + (m.kind == .cc ? " (tilt parked)" : "")) }
    }

    /// MIDI from Serato / djay into "OpenPad In": note on = that pad is on in the app (LED + "On in app").
    /// Channel picks the device (djChannel + outBase), note = that device's OpenPad Out note.
    func handleApp(_ m: MIDIMsg) {
        guard m.kind != .cc else { return }
        for d in cfg.deviceIds where m.channel == cfg.djChannel + cfg.outBase(d) {
            for (bi, b) in cfg.banks(d).enumerated() { for i in 0..<(b["pads"] as? [JSON] ?? []).count where cfg.outNote(d, bi + 1, i) == m.d1 {
                let key = Config.key(d, bi + 1, i)
                if m.kind == .noteOn { djOn.insert(key) } else { djOn.remove(key) }
                dirty(); return
            } }
        }
    }

    func setHwBank(_ d: String, _ b: Int) {
        hwBanks[d] = b; viewBanks[d] = b
        if cfg.profile(d)?.bankMode != "noteOffset" { ledSent[d] = nil }   // same notes every bank: repaint
        dirty()
    }

    // MARK: pads
    public func padDown(_ b: Int, _ i: Int, device d: String? = nil, source: String? = nil) {
        let dev = cfg.id(d)
        if sliceDown(dev, b, i) { return }
        let p = cfg.pad(b, i, device: dev), key = Config.key(dev, b, i), type = p["type"] as? String ?? "empty", name = p["name"] as? String ?? ""
        pressed.insert(key); pressedType[key] = type
        ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": true])
        if let source { midiLog("\(source) → <b>\(esc(name))</b>") }
        let base = cfg.outBase(dev), out = cfg.outNote(dev, b, i)
        switch type {
        case "sound":
            guard let url = cfg.fileURL(p["file"] as? String ?? "") else { toast("\(name): no sound file yet"); break }
            let vol = Float((p["volume"] as? NSNumber)?.doubleValue ?? 80) / 100
            let bars = p["loopBars"] as? Int ?? 0
            let play = p["play"] as? String ?? "One-shot"
            let busy = audio.playing.contains(key) || audio.queued.contains(key)
            if (bars > 0 || play == "Toggle") && busy { pressToStop(key, p); break }   // second press: stop on Stop on (§8)
            choke(key, p)
            if bars > 0 {   // loop: starts on the next Link bar, stretched to Link tempo (v0.5: with the pad's edit)
                let phrase: ((Double) -> (beat: Double, micros: Int64))? = (p["startOn"] as? String) == "Phrase"
                    ? { lead in let t = self.phraseTarget(p, lead: lead); return (t.beat, t.micros) } : nil   // v0.6 (main queue, after the render)
                audio.startLoop(key, url: url, beats: keptBeats(p), volume: vol, edit: padEdit(p), at: phrase)
            } else {
                _ = audio.oneShotBuffer(url, padEdit(p))   // render first (if not warmed): the start time is picked after it
                let lead = audio.latency + 0.02
                let at: Int64? = { switch p["startOn"] as? String { case "Beat": return link.nextBoundary(every: 1, lead: lead).micros
                                                                    case "Bar": return link.nextBoundary(every: cfg.quantum, lead: lead).micros
                                                                    case "Phrase": return phraseTarget(p, lead: lead).micros   // v0.6
                                                                    default: return nil } }()
                audio.play(key, url: url, volume: vol, at: at, loop: play == "Toggle", edit: padEdit(p))
            }
        case "dj":
            midi.toApps([.on(cfg.djChannel + base, out, 127)])
            if (p["press"] as? String) == "Toggle" { if djToggled.contains(key) { djToggled.remove(key) } else { djToggled.insert(key) } }
        case "lights":
            midi.toApps([.on(cfg.lightsChannel + base, out, 127)])
            let isAuto = (p["look"] as? String ?? "").lowercased().contains("auto")
            if isAuto { latched = latched.filter { group(of: $0) != chokeName(p) } }   // back to auto: looks off
            else if (p["press"] as? String) == "Latch" { choke(key, p); latched.insert(key) }
        case "stop": stopAll(mode: "bar")
        case "key": toast("Shortcuts come in a later version")
        default: break
        }
        dirty()
    }

    /// Press on a busy loop / Toggle sound. Count-in = cancel now. Stop queued = cancel the stop.
    /// Else stop on `stopOn`: Now | Beat | Bar (default) | End of loop.
    func pressToStop(_ key: String, _ p: JSON) {
        if audio.stopping[key] != nil { audio.cancelStop(key); return }
        if !audio.playing.contains(key) || (audio.startMicros[key].map { $0 > link.nowMicros } ?? false) { audio.stop(key); return }
        let lead = audio.latency + 0.02
        switch p["stopOn"] as? String ?? "Bar" {
        case "Now": audio.stop(key)
        case "Beat": audio.stop(key, atMicros: link.nextBoundary(every: 1, lead: lead).micros)
        case "Phrase": audio.stop(key, atMicros: phraseTarget(p, lead: lead).micros)   // v0.6
        case "End of loop":
            if let a = audio.anchorBeat[key] {
                let L = audio.loopLength(key) ?? Double(max(1, p["loopBars"] as? Int ?? 1)) * cfg.quantum, now = link.beatNow() + lead * link.bpm / 60
                let k = max(1, ceil((now - a) / L))
                audio.stop(key, atMicros: link.micros(atBeat: a + k * L))
            } else if let len = audio.lengths[key], len > 0, let t = audio.position(key) {   // Toggle one-shot looping on its own
                var left = len - max(0, t).truncatingRemainder(dividingBy: len); if left < lead { left += len }
                audio.stop(key, atMicros: link.nowMicros + Int64(left * 1_000_000))
            } else { audio.stop(key) }
        default: audio.stop(key, atMicros: link.nextBoundary(every: cfg.quantum, lead: lead).micros)
        }
    }

    public func padUp(_ b: Int, _ i: Int, device d: String? = nil) {
        let dev = cfg.id(d)
        if sliceUp(dev, b, i) { return }
        let p = cfg.pad(b, i, device: dev), key = Config.key(dev, b, i)
        pressed.remove(key)
        let type = pressedType.removeValue(forKey: key) ?? (p["type"] as? String)   // type at press time: note-off always matches note-on
        ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": false])
        let base = cfg.outBase(dev), out = cfg.outNote(dev, b, i)
        switch type {
        case "sound": if (p["play"] as? String) == "Hold", (p["loopBars"] as? Int ?? 0) == 0 { audio.stop(key) }
        case "dj": midi.toApps([.off(cfg.djChannel + base, out)])
        case "lights": midi.toApps([.off(cfg.lightsChannel + base, out)])
        default: break
        }
        dirty()
    }

    // MARK: choke groups (Part B): pads in a group cut each other, across all banks and devices
    func chokeName(_ p: JSON) -> String {
        let c = p["choke"] as? String ?? (p["type"] as? String == "lights" ? "Looks" : "None")
        return c.isEmpty ? "None" : c
    }
    func group(of key: String) -> String {
        guard let (d, b, i) = Config.parse(key) else { return "None" }
        return chokeName(cfg.pad(b, i, device: d))
    }
    func choke(_ key: String, _ p: JSON) {
        let g = chokeName(p); guard g != "None" else { return }
        for k in audio.playing.union(audio.queued) where k != key && group(of: k) == g { audio.stop(k) }
        latched = latched.filter { $0 == key || group(of: $0) != g }
    }

    /// Tap = stop at the next bar. Hold = fade out over one beat, now.
    public func stopAll(mode: String = "now") {
        switch mode {
        case "bar":
            let at = link.nextBoundary(every: cfg.quantum, lead: audio.latency + 0.02)
            audio.stopAll(atMicros: at.micros); midiLog("<b>stop all</b> at the bar"); toast("■ Stop all · at the bar")
        case "fade":
            audio.fadeAll(60 / max(20, link.bpm)); midiLog("<b>stop all</b> fade"); toast("■ Stop all · fading out")
        default: audio.stopAll(); midiLog("<b>stop all</b>")
        }
        dirty()
    }

    // MARK: side buttons (same every bank, no LEDs)
    func side(_ key: String, down: Bool, device d: String? = nil, source: String? = nil) {
        let dev = cfg.id(d), s = cfg.sides(dev)[key] ?? [:], name = s["name"] as? String ?? key
        ui?.event(["kind": "side", "device": dev, "key": key, "down": down])
        if down, let source { midiLog("\(source) → <b>\(esc(name))</b>") }
        let holdKey = "\(dev)/\(key)"
        switch s["job"] as? String {
        case "shift": shift = down
        case "stopAll":   // tap = at the bar, hold 0.4 s = fade now
            if down {
                let w = DispatchWorkItem { [weak self] in self?.sideHold[holdKey] = nil; self?.stopAll(mode: "fade") }
                sideHold[holdKey] = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
            } else if let w = sideHold.removeValue(forKey: holdKey) { w.cancel(); stopAll(mode: "bar") }
        case "tapTempo": if down { tap() }
        case "bankNext":   // app-bank controllers: a side button steps the bank
            if down, let p = cfg.profile(dev) { setHwBank(dev, hwBank(dev) % p.bankCount + 1); midiLog("<b>bank \(hwBank(dev))</b>") }
        case "midi":
            let ch = cfg.sideChannel + cfg.outBase(dev), note = sideNote(dev, key)
            midi.toApps([down ? .on(ch, note, 127) : .off(ch, note)])
        default: break   // tilt: parked
        }
    }
    /// OpenPad Out note of a side button = its profile note (or CC number).
    func sideNote(_ d: String?, _ key: String) -> Int {
        guard let s = cfg.profile(d)?.sides.first(where: { $0.key == key }) else { return 0 }
        return s.note ?? s.cc ?? 0
    }

    func tap() {
        let now = Date(); taps = taps.filter { now.timeIntervalSince($0) < 2.5 } + [now]
        guard taps.count >= 3 else { return }
        if link.source == "djay" { toast("Tempo comes from djay"); return }
        if link.peers > 0 { toast("Link has peers: tempo comes from the DJ app"); return }
        let d = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
        let bpm = max(20, min(999, (60 / (d.reduce(0, +) / Double(d.count)) * 10).rounded() / 10))
        link.setTempo(bpm); toast(String(format: "Tempo %.1f", bpm))
    }

    // MARK: intents from the UI (no `device` = the viewed device)
    public func command(_ m: JSON) {
        let cmd = m["cmd"] as? String ?? "", dev = cfg.id(m["device"] as? String)
        let b = m["bank"] as? Int ?? viewBank(dev), i = m["pad"] as? Int ?? -1, sideKey = m["side"] as? String
        let key = Config.key(dev, b, i)
        if let want = m["device"] as? String, !cfg.deviceIds.contains(want), !["removeDevice", "device"].contains(cmd) {
            toast("That controller isn't set up any more"); log("ui: \(cmd) for unknown device \(want), ignored"); push(); return
        }
        if cmd == "ready", midi.learning { learnStop() }   // page reloaded mid-Learn: pads back on
        if lightsCommand(cmd, m) { return }   // v0.9 Lights tab (lightsFrame comes ~30 times a second: check it first)
        if laneACommand(cmd, m, dev) { return }
        if clockCommand(cmd, m) || phraseCommand(cmd, m) { return }
        if editCommand(cmd, m, dev) || sliceCommand(cmd, m) { return }   // v0.5 loop editor + slicer
        if tagsCommand(cmd, m, dev) { return }   // v0.7 tags, auto-tag, saved searches, load bank
        if storeCommand(cmd, m, dev) { return }   // v0.8 saved mappings / layouts, .openpad export + import
        switch cmd {
        case "ready": push(); pushLibrary()
        case "bank":
            let n = max(1, min(cfg.profile(dev)?.bankCount ?? 4, b)); viewBanks[dev] = n
            if let p = cfg.profile(dev), p.bankMode != "noteOffset" { setHwBank(dev, n) }   // app picks the bank: LEDs follow
            dirty()
        case "mode": var u = cfg.root["ui"] as? JSON ?? [:]; let md = m["mode"] as? String ?? ""
            u["mode"] = ["load", "lights"].contains(md) ? md : "perform"; cfg.set("ui", u)
        case "trigger": if (m["down"] as? Bool) ?? true { padDown(b, i, device: dev) } else { padUp(b, i, device: dev) }
        case "setPad": if let patch = m["patch"] as? JSON { cfg.setPad(b, i, patch, device: dev)
            if let f = patch["file"] as? String, let u = cfg.fileURL(f) { audio.stop(key); preload(force: [u]) }
            if let v = patch["volume"] as? NSNumber { audio.setVolume(key, v.floatValue / 100) }
            ledSent.removeAll(); dirty() }
        case "setVolume": let v = max(0, min(100, (m["volume"] as? NSNumber)?.doubleValue ?? 80))
            audio.setVolume(key, Float(v / 100)); cfg.setPad(b, i, ["volume": v], device: dev)   // no full push: the fader already shows it
        case "setType": forget(key); cfg.setType(b, i, m["type"] as? String ?? "empty", device: dev); ledSent.removeAll(); dirty()
        case "setSide": if let k = m["key"] as? String, let patch = m["patch"] as? JSON { cfg.setSide(k, patch, device: dev); dirty() }
        case "clear": audio.stop(key); forget(key); cfg.clear(b, i, device: dev); ledSent.removeAll(); dirty()
        case "loadToPad": if let path = m["path"] as? String { loadToPad(b, i, path, device: dev) }
        case "preview": if let path = m["path"] as? String { previewPath = path; audio.preview(URL(fileURLWithPath: path), volume: 0.8) }
        case "previewStop": audio.stop("preview")
        case "libraryFolder": ui?.chooseFolder { [weak self] path in guard let self, let path else { return }
            var l = self.cfg.root["library"] as? JSON ?? [:]; l["folder"] = path; self.cfg.set("library", l); self.rescanLibrary() }
        case "libraryRescan": rescanLibrary(reply: true)
        case "test":
            if let sideKey { side(sideKey, down: true, device: dev); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.side(sideKey, down: false, device: dev) }; return }
            let p = cfg.pad(b, i, device: dev)
            if p["type"] as? String == "sound", (p["play"] as? String) == "Hold" {
                if let u = cfg.fileURL(p["file"] as? String ?? "") { audio.play(key, url: u, volume: Float((p["volume"] as? NSNumber)?.doubleValue ?? 80) / 100, at: nil, edit: padEdit(p)) }
                ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": true])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.ui?.event(["kind": "hit", "device": dev, "bank": b, "pad": i, "down": false]) }
                return
            }
            padDown(b, i, device: dev); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.padUp(b, i, device: dev) }
        case "teach": teach(device: dev, bank: b, pad: i, side: sideKey)
        case "chooseFile": ui?.chooseFile { [weak self] path in guard let self, let path else { return }; self.loadToPad(b, i, path, device: dev) }
        case "djApp": cfg.set("djApp", (m["app"] as? String) == "djay" ? "djay" : "serato"); dirty()
        case "audioOut": let ch = m["channels"] as? [Int] ?? [1, 2]; let uid = m["uid"] as? String ?? ""
            cfg.setAudio(uid: uid, channels: ch); audio.setOutput(uid: uid, channels: ch); dirty()
        case "link": let on = m["enabled"] as? Bool ?? !link.enabled; link.enabled = on; cfg.setLinkEnabled(on); dirty()
        case "stopAll": stopAll(mode: m["mode"] as? String ?? "bar")
        case "log": log("page: \(m["text"] as? String ?? "")")
        default:
            if !laneBCommand(cmd, m) { log("ui: unknown cmd \(cmd)"); return }
            if cmd == "setBars" || cmd == "setBpm" { reapplyBars(m) }
        }
    }

    /// After setBars / setBpm: every loop pad playing that file (or its inbox copy) takes the new bar count.
    func reapplyBars(_ m: JSON) {
        var paths: Set<String> = []
        if let p = m["path"] as? String { paths.insert(p) }
        if let id = m["id"] as? String, let en = library.inbox.entry(id) { paths.insert(en.path); if let c = en.copy { paths.insert(c) } }
        var changed = false
        for (d, b, i, p) in allPads() where p["type"] as? String == "sound" && (p["loopBars"] as? Int ?? 0) > 0 {
            guard let f = p["file"] as? String, let u = cfg.fileURL(f), paths.contains(f) || paths.contains(u.path),
                  let bars = library.item(path: u.path)?.bars, bars > 0, bars != p["loopBars"] as? Int else { continue }
            cfg.setPad(b, i, ["loopBars": bars], device: d); changed = true
        }
        if changed { dirty() }
    }

    func forget(_ key: String) { djToggled.remove(key); djOn.remove(key); latched.remove(key) }

    /// Drop a file on a pad: loops come in as loop + toggle + start on bar; sounds as one-shot.
    func loadToPad(_ b: Int, _ i: Int, _ path: String, device d: String? = nil) {
        let dev = cfg.id(d), slots = cfg.profile(dev)?.slots ?? 16
        guard b >= 1, b <= cfg.banks(dev).count, i >= 0, i < slots else { return }
        let key = Config.key(dev, b, i), it = library.item(path: path)
        guard let it else { toast("Can't read \(URL(fileURLWithPath: path).lastPathComponent)"); return }
        audio.stop(key); forget(key)
        let old = cfg.pad(b, i, device: dev)
        if old["type"] as? String != "sound" { cfg.setType(b, i, "sound", device: dev) }
        let isLoop = it.kind == "loop" || it.kind == "stem"
        var color = old["color"] as? String ?? "off"
        if color == "off" || old["type"] as? String != "sound" { color = isLoop ? "purple" : "gold" }
        cfg.setPad(b, i, ["file": path, "name": it.name, "color": color,
                          "loopBars": isLoop ? (it.bars ?? Library.guessBars(dur: it.dur, bpm: it.bpm)) : 0,
                          "play": isLoop ? "Toggle" : "One-shot", "startOn": isLoop ? "Bar" : "Now", "stopOn": "Bar",
                          "anim": isLoop ? "Pulse to beat" : "Flash on hit"], device: dev)
        preload(force: [URL(fileURLWithPath: path)])
        ledSent.removeAll(); dirty()
        toast("Loaded \(it.name) → pad \(i + 1)")
    }

    /// Send the pad's outgoing MIDI once so Serato / djay / SoundSwitch MIDI-learn can grab it.
    func teach(device dev: String, bank b: Int, pad i: Int, side key: String?) {
        var msg: (Int, Int)?; var label = "", app = "SoundSwitch"
        let base = cfg.outBase(dev)
        if let key, let s = cfg.sides(dev)[key], s["job"] as? String == "midi" { msg = (cfg.sideChannel + base, sideNote(dev, key)); label = s["name"] as? String ?? key }
        else if key == nil {
            let p = cfg.pad(b, i, device: dev); label = p["name"] as? String ?? ""
            switch p["type"] as? String {
            case "dj": msg = (cfg.djChannel + base, cfg.outNote(dev, b, i)); app = cfg.djApp == "djay" ? "djay" : "Serato"
            case "lights": msg = (cfg.lightsChannel + base, cfg.outNote(dev, b, i))
            default: break
            }
        }
        guard let (ch, note) = msg else { toast("Nothing to teach: this one doesn't send MIDI"); return }
        midi.toApps([.on(ch, note, 127)])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.midi.toApps([.off(ch, note)]) }
        teachInfo = ["device": dev, "bank": b, "pad": i, "side": key ?? NSNull(), "ch": ch, "note": note, "port": cfg.portName, "app": app,
                     "at": Int(Date().timeIntervalSince1970 * 1000)]
        midiLog("teach → <b>\(esc(label))</b> ch\(ch) note \(note) on \(cfg.portName)")
        dirty()
    }

    // MARK: tick (30 Hz): Link, loop re-tempo, LEDs; live state at 15 Hz
    func tick() {
        link.refresh(); clockTick(tickN)
        let bpm = link.bpm
        if abs(bpm - lastBpm) > 0.01 { if lastBpm > 0 { audio.retempo(bpm) }; lastBpm = bpm; tempoSettleForSlices(); dirty() }
        let s = "\(link.peers)/\(link.enabled)/\((bpm * 10).rounded())/\(link.source)"
        if s != lastPos { lastPos = s; dirty() }
        updateLEDs()
        tiltPush()
        tickN += 1
        if tickN % 2 == 0, let ui { ui.live(liveState()) }
    }

    /// The state bus: viewed device's pads as "b-i" (only pads that aren't plain empty/loaded), `now` for ALL devices,
    /// plus the Link clock and meters.
    public func liveState() -> JSON {
        let pos = link.position(), bpm = max(20, link.bpm), now = link.nowMicros, beatNow = link.beatNow(), view = cfg.viewId
        let grid = link.grid()   // v0.6 phrase counters (one read for the whole frame)
        var pads: JSON = [:], all: [String: JSON] = [:]
        for key in audio.playing.union(audio.queued) where key != "preview" {
            var e: JSON
            if audio.queued.contains(key), let st = audio.startMicros[key], st > now {
                e = ["s": "queued", "inBeats": max(1, Int(ceil(Double(st - now) / 1_000_000 * bpm / 60 - 0.001)))]
            } else {
                let len = audio.lengths[key] ?? 0, t = audio.position(key) ?? 0
                if let ph = audio.loopPhase(key, beatNow: beatNow) {            // Link-locked loop: phase from the beat clock
                    e = ["s": "loop", "p": round3(ph.p), "n": ph.n]
                    if let bc = audio.loopBar(key, beatNow: beatNow) { e["bar"] = bc.bar; e["bars"] = bc.bars; e["beat"] = bc.beat }
                } else if audio.looping.contains(key), len > 0 {                // toggle one-shot looping on its own
                    e = ["s": "loop", "p": round3(max(0, t).truncatingRemainder(dividingBy: len) / len), "n": Int(max(0, t) / len) + 1]
                } else {
                    e = ["s": "play", "p": round3(len > 0 ? min(1, max(0, t) / len) : 0), "t": round3(max(0, len - t))]
                }
            }
            if let (d, b, i) = Config.parse(key) {   // v0.6: phrase counter with this pad's N; queued for a phrase line
                let p = cfg.pad(b, i, device: d)
                if e["s"] as? String == "queued" { if (p["startOn"] as? String) == "Phrase" { e["phrase"] = true } }
                else { let n = phraseBars(p), c = phraseCount(n, grid); e["ph"] = c.bar; e["phOf"] = n }
            }
            if let st = audio.stopping[key], e["s"] as? String != "queued" {   // §8: stop queued → "stopping" + beats left
                e["s"] = "stopping"; e["inBeats"] = max(1, Int(ceil(Double(st - now) / 1_000_000 * bpm / 60 - 0.001)))
            }
            all[key] = e
        }
        for key in djToggled.union(djOn).union(latched) where all[key] == nil { all[key] = ["s": "on"] }
        var nowList: [JSON] = []
        let order = cfg.deviceIds
        for (key, e) in all {
            guard let (d, b, i) = Config.parse(key) else { continue }
            if d == view { pads["\(b)-\(i)"] = e }
            let p = cfg.pad(b, i, device: d)
            var n: JSON = ["device": d, "deviceName": cfg.deviceName(d), "bank": b, "pad": i,
                           "name": p["name"] as? String ?? "", "color": p["color"] as? String ?? "off", "type": p["type"] as? String ?? "empty"]
            n.merge(e) { $1 }
            nowList.append(n)
        }
        nowList.sort { a, b in
            let da = order.firstIndex(of: a["device"] as? String ?? "") ?? 9, db = order.firstIndex(of: b["device"] as? String ?? "") ?? 9
            return (da, a["bank"] as? Int ?? 0, a["pad"] as? Int ?? 0) < (db, b["bank"] as? Int ?? 0, b["pad"] as? Int ?? 0)
        }
        let ph = link.nextBoundary(every: cfg.quantum, lead: 0)
        let beatsToBar = max(1, Int(ceil(ph.beat - link.beatNow() - 0.001)))
        var levels: JSON = [:]   // tap is pre-fader: scale by the pad's volume here
        for (k, v) in audio.levels where k != "preview" {
            guard let (d, b, i) = Config.parse(k), d == view else { continue }
            levels["\(b)-\(i)"] = round3(v * ((cfg.pad(b, i, device: d)["volume"] as? NSNumber)?.doubleValue ?? 80) / 100)
        }
        return [
            "link": ["enabled": link.enabled, "bpm": (link.bpm * 10).rounded() / 10, "peers": link.peers, "source": link.source,
                     "bar": pos.bar, "beat": pos.beat, "frac": round3(pos.frac), "beatsToBar": min(4, beatsToBar)],
            "djay": djayLive(), "slice": sliceLive() ?? NSNull(), "phrase": phraseLive(grid),
            "pads": pads, "levels": levels, "midiSeen": midiSeen, "now": nowList,
        ]
    }
    func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    // MARK: state → UI
    func dirty() {
        guard pushWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.pushWork = nil; self?.push() }
        pushWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: w)
    }

    /// Viewed device's keys as "b-i" (projection rule).
    func viewKeys<S: Sequence>(_ keys: S) -> [String] where S.Element == String {
        let v = cfg.viewId
        return keys.compactMap { k in Config.parse(k).flatMap { $0.0 == v ? "\($0.1)-\($0.2)" : nil } }.sorted()
    }

    public func state() -> JSON {
        var waves: JSON = [:], durs: JSON = [:]
        let peaks = audio.peaks, durations = audio.durations, view = cfg.viewId
        for (bi, bk) in cfg.banks(view).enumerated() { for (i, p) in (bk["pads"] as? [JSON] ?? []).enumerated() {
            guard p["type"] as? String == "sound", let u = cfg.fileURL(p["file"] as? String ?? "") else { continue }
            if let w = peaks[u.path] { waves["\(bi + 1)-\(i)"] = w }
            if let d = durations[u.path] { durs["\(bi + 1)-\(i)"] = (d * 10).rounded() / 10 }
        } }
        let pos = link.position()
        if devCache == nil || Date().timeIntervalSince(devCache!.0) > 3 {
            devCache = (Date(), Audio.devices().map { ["uid": $0.uid, "name": $0.name, "outs": $0.outs] as JSON })
        }
        if let t = teachInfo, let at = t["at"] as? Int, Date().timeIntervalSince1970 * 1000 - Double(at) > 30_000 { teachInfo = nil }
        return [
            "version": versionLabel, "bank": viewBank, "hwBank": hwBank, "shift": shift,
            "device": view, "devices": devicesState(),
            "profiles": cfg.profiles.values.sorted { $0.name < $1.name }.map { p -> JSON in
                ["id": p.id, "name": p.name, "learned": p.learned, "verified": p.verified, "sources": p.sources, "pads": p.slots,
                 "banks": p.bankCount, "knobs": p.controls.count, "note": p.raw["description"] as? String ?? ""] },
            "store": cfg.storeState(view),
            "learn": midi.learning ? ["active": true, "sources": midi.learnSources] as JSON : NSNull(),
            "ledShow": ledShowRun.map { ["device": $0.device, "until": Int($0.until.timeIntervalSince1970 * 1000)] as JSON } ?? NSNull(),
            "config": projectedConfig(),
            "status": [
                "controller": ["connected": midi.connected(view), "name": midi.controllerName(view)],
                "link": ["enabled": link.enabled, "bpm": (link.bpm * 10).rounded() / 10, "peers": link.peers, "bar": pos.bar, "beat": pos.beat, "playing": link.enabled, "source": link.source],
                "audio": ["deviceUID": audio.deviceUID, "deviceName": audio.deviceName, "channels": audio.channels, "devices": devCache!.1],
                "midiOut": cfg.portName, "midiIn": midi.appInName,
                "playing": viewKeys(audio.playing.subtracting(["preview"])), "queued": viewKeys(audio.queued),
                "latched": viewKeys(latched), "toggled": viewKeys(djToggled.union(djOn)),
                "waves": waves, "durations": durs,
                "teach": teachInfo ?? NSNull(), "deckKey": deckKeyJSON,
            ] as JSON,
        ]
    }

    public func push() { ui?.update(state()) }

    func midiLog(_ s: String) { ui?.event(["kind": "midi", "text": s]) }
    func toast(_ s: String) { ui?.event(["kind": "toast", "text": s]); log("toast: \(s)") }
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

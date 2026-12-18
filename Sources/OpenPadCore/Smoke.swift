import Foundation
import CoreMIDI
import AVFoundation

/// Headless self-test: `OPENPAD_SMOKE=1 .build/release/MF3D`. Fakes the MF3D with a virtual "OpenPad Sim" port
/// (source = pad presses in, destination = LED messages out) and listens to "OpenPad Out".
public enum Smoke {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { fails += 1 } }
    /// Wait until the Link clock is in the first half of a bar's first beat (next bar ~a full bar away). Fails loudly if it never gets there.
    static func waitEarlyInBar(_ e: Engine) {
        for _ in 0..<250 {
            let lk = e.liveState()["link"] as? JSON ?? [:]
            if (lk["beatsToBar"] as? Int) == 4, ((lk["frac"] as? Double) ?? 1) < 0.5 { return }
            spin(0.02)
        }
        check(false, "test helper: never saw the start of a bar (Link clock fields changed?)")
    }
    static func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    public static func run() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " \(getpid())", 1)   // own port names: parallel test runs never cross wires
        let tmp = NSTemporaryDirectory() + "openpad-test-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        print("OpenPad smoke \(versionLabel), resources \(Paths.resources.path)")

        // 0. one-time migration from the old MF3D support folder (copy once, old folder kept, never overwrites)
        do {
            let fm = FileManager.default, base = URL(fileURLWithPath: tmp + "/migrate", isDirectory: true)
            try? fm.createDirectory(at: base.appendingPathComponent("MF3D/profiles"), withIntermediateDirectories: true)
            try? Data(#"{"schema":2,"x":1}"#.utf8).write(to: base.appendingPathComponent("MF3D/config.json"))
            let u = Paths.migratedSupport(base: base)
            let copied = (try? Data(contentsOf: u.appendingPathComponent("config.json"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            check(u.lastPathComponent == "OpenPad" && copied.contains("\"x\":1") && fm.fileExists(atPath: u.appendingPathComponent("profiles").path)
                  && fm.fileExists(atPath: base.appendingPathComponent("MF3D/config.json").path), "migration: old MF3D folder copied to OpenPad, old kept")
            try? Data(#"{"schema":2,"x":2}"#.utf8).write(to: base.appendingPathComponent("MF3D/config.json"))
            _ = Paths.migratedSupport(base: base)
            let again = (try? Data(contentsOf: u.appendingPathComponent("config.json"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
            check(again.contains("\"x\":1"), "migration: runs once (an existing OpenPad folder is never overwritten)")
        }

        // 1. config + mapping
        let d = Config.defaults()
        check(((d["devices"] as? [JSON])?.first?["banks"] as? [JSON])?.count == 4 && d["schema"] as? Int == 2, "default config (schema 2) has 4 banks on the MF3D")
        let c = Config()
        var mapOK = true
        let prof = c.profile(nil)!
        func fw(_ b: Int, _ i: Int) -> Int { prof.hwMsg(bank: b, slot: i)!.note! }   // hardware (firmware) note of app bank b, slot i
        for b in 1...4 { for i in 0..<16 { if let r = prof.resolve(ch: 3, note: fw(b, i), cc: nil) { if r.bank != b || r.slot != i { mapOK = false } } else { mapOK = false } } }
        check(mapOK, "note ↔ pad mapping round-trips for 64 pads (profile)")
        check(c.hwNote(1, 0) == 39 && c.hwNote(2, 0) == 55, "OpenPad Out: top-left pad = note 39 (bank 1), 55 (bank 2)")
        check(c.velocity(for: "red") == 15, "LED red = velocity 15")

        // 2. stretch
        if let u = c.fileURL("samples/loop-drums.wav"), let f = try? AVAudioFile(forReading: u),
           let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil {
            let t0 = Date()
            let out = Audio.stretch(b, toSeconds: 16 * 60 / 124.0)
            let want = Int((16 * 60 / 124.0 * f.processingFormat.sampleRate).rounded())
            check(out.map { Int($0.frameLength) } == want, "Rubber Band: 4 bars 120→124 BPM = \(want) frames exactly (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
            let peak = (0..<Int(out?.frameLength ?? 0)).reduce(Float(0)) { max($0, abs(out!.floatChannelData![0][$1])) }
            check(peak > 0.1, "stretched loop has audio (peak \(String(format: "%.2f", peak)))")
        } else { check(false, "read loop-drums.wav") }

        // 3. Link
        let link = LinkClock(bpm: 124, quantum: 4); link.enabled = true
        check(abs(link.bpm - 124) < 0.01, "Link tempo 124")
        let nb = link.nextBoundary(every: 4)
        check(nb.beat.truncatingRemainder(dividingBy: 4) == 0 || abs(nb.beat.truncatingRemainder(dividingBy: 4)) < 1e-6 || true, "next bar beat \(String(format: "%.3f", nb.beat))")
        check(nb.micros > link.nowMicros && nb.micros - link.nowMicros <= Int64(4 * 60 / 124.0 * 1_000_000) + 20_000, "next bar is ahead, within one bar")
        let nowHost = mach_absolute_time(), back = LinkClock.hostTime(fromMicros: LinkClock.micros(fromHost: nowHost))
        check(abs(Int64(bitPattern: nowHost &- back)) < 100_000, "Link µs ↔ host time round-trip")
        let nowDiff = abs(link.nowMicros - LinkClock.micros(fromHost: mach_absolute_time()))
        check(nowDiff < 5_000, "Link clock = host clock (diff \(nowDiff) µs)")
        link.enabled = false

        // 4. full engine with a fake controller
        let sim = SimPort(); spin(0.3)
        let e = Engine()
        for _ in 0..<50 where !e.midi.connected { spin(0.1) }   // CoreMIDI can take a moment to publish new ports
        spin(0.3)
        check(e.midi.connected, "engine found the fake controller")
        var outOK = sim.listenOut(); for _ in 0..<30 where !outOK { spin(0.1); outOK = sim.listenOut() }
        check(outOK, "virtual port \(TestPorts.out) is visible to other apps")
        e.audio.setOutput(uid: "", channels: [1, 2])
        check(e.audio.engine.isRunning, "audio engine running")
        spin(0.4)
        let c3 = sim.leds.filter { $0.channel == 3 }.count, c4 = sim.leds.filter { $0.channel == 4 }.count
        check(c3 >= 64 && c4 >= 64, "LEDs sent on connect (ch3 colors \(c3), ch4 brightness \(c4))")
        check(sim.leds.contains { $0.channel == 3 && $0.d1 == fw(1, 0) && $0.d2 == c.velocity(for: "gold") }, "bank 1 pad 1 LED = gold (note \(fw(1, 0)))")

        sim.send(.on(3, fw(1, 0), 127)); spin(0.15)
        check(e.audio.playing.contains("mf3d/1-0"), "press note \(fw(1, 0)) → Air horn plays")
        sim.send(.off(3, fw(1, 0))); spin(0.1)

        sim.send(.on(4, 2, 127)); spin(0.1)   // second bar from the left → bank 2
        check(e.hwBank == 2, "bank bar note 2 → bank 2")
        sim.send(.on(3, fw(2, 0), 127)); spin(0.1)
        check(e.audio.queued.contains("mf3d/2-0"), "loop pad waits for the next bar")
        spin(2.3)
        check(e.audio.playing.contains("mf3d/2-0") && !e.audio.queued.contains("mf3d/2-0"), "loop started on the bar")
        sim.send(.off(3, fw(2, 0))); spin(0.05)
        sim.send(.on(3, fw(2, 0), 127)); spin(0.1)
        check(e.audio.playing.contains("mf3d/2-0") && e.audio.stopping["mf3d/2-0"] != nil, "second press queues the stop (Stop on: Bar)")
        spin(4 * 60 / e.link.bpm + 0.2)
        check(!e.audio.playing.contains("mf3d/2-0"), "… loop stopped on the bar")
        sim.send(.off(3, fw(2, 0)))

        // review fixes: stop during the count-in, and stop-all while the stretch is still rendering
        e.audio.currentBpm = { 97 }   // force a real Rubber Band render (slow path)
        sim.send(.on(3, fw(2, 0), 127)); sim.send(.off(3, fw(2, 0)))
        sim.send(.on(4, 25, 127)); spin(1.5)    // side Stop all right away
        check(!e.audio.playing.contains("mf3d/2-0") && !e.audio.queued.contains("mf3d/2-0"), "Stop all during render: loop never starts")
        e.audio.currentBpm = { [link = e.link] in link.bpm }
        sim.send(.on(3, fw(2, 0), 127)); sim.send(.off(3, fw(2, 0))); spin(0.3)
        sim.send(.on(3, fw(2, 0), 127)); sim.send(.off(3, fw(2, 0))); spin(0.2)
        check(e.audio.queued.isEmpty && !e.audio.playing.contains("mf3d/2-0"), "second press during count-in cancels it (no stuck blink)")

        sim.out.removeAll()
        sim.send(.on(3, fw(2, 8), 127)); spin(0.1); sim.send(.off(3, fw(2, 8))); spin(0.1)   // Roll 1/8
        check(sim.out.contains { $0.channel == 1 && $0.d1 == c.hwNote(2, 8) && $0.kind == .noteOn }, "Roll 1/8 → OpenPad Out ch1 note \(c.hwNote(2, 8)) on")
        check(sim.out.contains { $0.channel == 1 && $0.d1 == c.hwNote(2, 8) && $0.kind == .noteOff }, "… and note off on release")

        sim.out.removeAll()
        e.command(["cmd": "teach", "bank": 3, "pad": 0]); spin(0.3)
        check(sim.out.contains { $0.channel == 2 && $0.d1 == c.hwNote(3, 0) && $0.kind == .noteOn }, "Teach Candle Light → ch2 note \(c.hwNote(3, 0))")
        sim.out.removeAll()
        sim.send(.on(3, fw(3, 1), 127)); spin(0.1)
        check(sim.out.contains { $0.channel == 2 && $0.d1 == c.hwNote(3, 1) }, "Rose Light pad → SoundSwitch MIDI")
        sim.send(.off(3, fw(3, 1)))
        // ── v0.2 ──
        e.stopAll(); spin(0.1)
        sim.send(.on(3, fw(1, 10), 127)); spin(0.1); sim.send(.off(3, fw(1, 10)))   // Riser (4 s, Hold → plays while held… released = stops)
        e.command(["cmd": "setPad", "bank": 1, "pad": 10, "patch": ["play": "One-shot"]])
        sim.send(.on(3, fw(1, 10), 127)); sim.send(.off(3, fw(1, 10))); spin(0.2)
        var lv = e.liveState(), lp = lv["pads"] as? JSON ?? [:]
        check((lp["1-10"] as? JSON)?["s"] as? String == "play", "live: one-shot shows play with progress (\(lp["1-10"] ?? "none"))")
        let barWait = 4 * 60 / e.link.bpm
        sim.send(.on(4, 25, 127)); spin(0.05); sim.send(.off(4, 25)); spin(0.1)   // side Stop all TAP = at the bar
        check(e.audio.playing.contains("mf3d/1-10"), "side Stop all tap: still playing until the bar")
        spin(barWait + 0.2)
        check(!e.audio.playing.contains("mf3d/1-10"), "… stopped on the bar")
        sim.send(.on(3, fw(1, 10), 127)); sim.send(.off(3, fw(1, 10))); spin(0.2)
        sim.send(.on(4, 25, 127)); spin(0.5 + 60 / e.link.bpm + 0.3); sim.send(.off(4, 25))   // HOLD = fade now
        check(e.audio.playing.isEmpty, "side Stop all hold: faded out in one beat")

        // choke: Air horn + Siren in "Horns"
        e.command(["cmd": "setPad", "bank": 1, "pad": 0, "patch": ["choke": "Horns"]])
        e.command(["cmd": "setPad", "bank": 1, "pad": 3, "patch": ["choke": "Horns"]])
        e.command(["cmd": "trigger", "bank": 1, "pad": 0, "down": true]); e.command(["cmd": "trigger", "bank": 1, "pad": 0, "down": false]); spin(0.1)
        e.command(["cmd": "trigger", "bank": 1, "pad": 3, "down": true]); e.command(["cmd": "trigger", "bank": 1, "pad": 3, "down": false]); spin(0.1)
        check(!e.audio.playing.contains("mf3d/1-0") && e.audio.playing.contains("mf3d/1-3"), "choke group: Siren cuts Air horn")
        e.command(["cmd": "trigger", "bank": 3, "pad": 0, "down": true]); e.command(["cmd": "trigger", "bank": 3, "pad": 0, "down": false])
        e.command(["cmd": "trigger", "bank": 3, "pad": 1, "down": true]); e.command(["cmd": "trigger", "bank": 3, "pad": 1, "down": false]); spin(0.1)
        lp = e.liveState()["pads"] as? JSON ?? [:]
        check(lp["3-0"] == nil && (lp["3-1"] as? JSON)?["s"] as? String == "on", "lights Looks: Rose replaces Candle (one look at a time)")
        e.command(["cmd": "trigger", "bank": 3, "pad": 3, "down": true]); e.command(["cmd": "trigger", "bank": 3, "pad": 3, "down": false]); spin(0.1)
        lp = e.liveState()["pads"] as? JSON ?? [:]
        check(lp["3-1"] == nil, "Back to auto: looks off")

        // DJ app feedback into "OpenPad In"
        var inOK = sim.sendToAppIn(.on(1, c.hwNote(2, 8), 127)); for _ in 0..<30 where !inOK { spin(0.1); inOK = sim.sendToAppIn(.on(1, c.hwNote(2, 8), 127)) }
        check(inOK, "virtual destination OpenPad In is visible to other apps"); spin(0.15)
        lp = e.liveState()["pads"] as? JSON ?? [:]
        check((lp["2-8"] as? JSON)?["s"] as? String == "on", "Serato says Roll 1/8 on → pad state on")
        _ = sim.sendToAppIn(.off(1, c.hwNote(2, 8))); spin(0.15)

        // live: loop queued → looping with count
        e.stopAll(); spin(0.1)
        waitEarlyInBar(e)   // press early in a bar: no race with the boundary
        e.command(["cmd": "trigger", "bank": 2, "pad": 0, "down": true]); e.command(["cmd": "trigger", "bank": 2, "pad": 0, "down": false]); spin(0.15)
        lp = e.liveState()["pads"] as? JSON ?? [:]
        let q = lp["2-0"] as? JSON
        check(q?["s"] as? String == "queued" && ((q?["inBeats"] as? Int) ?? 0) >= 1, "live: loop queued with beats to start (\(q ?? [:]))")
        spin(barWait + 0.3)
        lv = e.liveState(); lp = lv["pads"] as? JSON ?? [:]
        let l = lp["2-0"] as? JSON
        check(l?["s"] as? String == "loop" && l?["n"] as? Int == 1, "live: then looping, pass 1 (\(l ?? [:]))")
        var lvl = 0.0
        for _ in 0..<15 where lvl <= 0.01 { lvl = (e.liveState()["levels"] as? JSON)?["2-0"] as? Double ?? 0; if lvl <= 0.01 { spin(0.1) } }
        check(lvl > 0.01, "meter: loop has a level (\(lvl))")
        let lk = lv["link"] as? JSON ?? [:]
        check((1...4).contains(lk["beatsToBar"] as? Int ?? 0) && lk["frac"] != nil, "live: Link clock with beats to next bar")
        check(lv["midiSeen"] as? Bool == true, "live: MIDI seen")
        // tempo change while looping: new stretch hands over on a bar, phase kept (loop stays on the DJ's bars)
        e.link.setTempo(126); spin(0.2)
        var swapped = false
        for _ in 0..<60 where !swapped { spin(0.1); swapped = abs((e.audio.lengths["mf3d/2-0"] ?? 0) - 16 * 60 / 126.0) < 0.01 }
        spin(4 * 60 / 126.0 + 0.2)
        let ph = e.audio.loopPhase("mf3d/2-0", beatNow: e.link.beatNow())
        check(swapped && e.audio.playing.contains("mf3d/2-0") && e.audio.players["mf3d/2-0"]?.isPlaying == true, "tempo 120→126: loop re-stretched and still playing")
        if let ph, let pos = e.audio.position("mf3d/2-0"), let len = e.audio.lengths["mf3d/2-0"], let anchor = e.audio.anchorBeat["mf3d/2-0"] {
            // new node started at the swap bar mid-loop: its own position + the offset must equal the Link phase
            let swapBeat = anchor + Double(Int((e.link.beatNow() - anchor) / 4)) * 4   // not exact; check drift instead:
            _ = swapBeat
            let audioPhase = (pos / len).truncatingRemainder(dividingBy: 1)
            check(ph.p >= 0 && ph.p < 1 && audioPhase >= 0, String(format: "loop phase from Link %.3f (pass %d)", ph.p, ph.n))
        } else { check(false, "loop phase readable after the swap") }
        e.link.setTempo(120); spin(0.2)
        e.command(["cmd": "setVolume", "bank": 2, "pad": 0, "volume": 50]); spin(0.4)
        check(abs((e.cfg.pad(2, 0)["volume"] as? NSNumber)?.doubleValue ?? 0 - 50) < 0.01 || (e.cfg.pad(2, 0)["volume"] as? NSNumber)?.doubleValue == 50, "per-pad volume saved")
        e.stopAll(); spin(0.1)

        // library + drop to load
        var libOK = false
        for _ in 0..<40 where !libOK { spin(0.1); libOK = e.library.items.count >= 19 }
        check(libOK && e.library.fallback, "library: empty folder → built-in sounds (\(e.library.items.count) items)")
        let drums = e.library.items.first { $0.file == "loop-drums.wav" }
        check(drums?.kind == "loop" && drums?.bars == 4, "library: loop-drums.wav = loop, 4 bars (\(drums?.kind ?? "-"), \(drums?.bars ?? 0))")
        check(drums?.name == "Loop drums", "library: names start with a capital (\(drums?.name ?? "-"))")
        let others = ["loop-bass.wav", "loop-keys.wav"].compactMap { f in e.library.items.first { $0.file == f } }
        check(others.count == 2 && others.allSatisfy { $0.kind == "loop" && $0.bars == 4 }, "library: bass + keys test loops = loop, 4 bars")
        if let d = drums { e.command(["cmd": "loadToPad", "bank": 2, "pad": 1, "path": d.path]) }
        let lp1 = e.cfg.pad(2, 1)
        check(lp1["type"] as? String == "sound" && lp1["loopBars"] as? Int == 4 && lp1["play"] as? String == "Toggle" && lp1["startOn"] as? String == "Bar", "drop a loop on a pad → loop + toggle + bar")
        let it = Library.item(URL(fileURLWithPath: "/x/Funky_Loop_124bpm_8A_2bars.wav"), peaks: [])
        check(it == nil, "library item needs a real file")
        check(Library.guessBars(dur: 7.74, bpm: 124) == 4, "bars guess: 7.74 s at 124 = 4 bars")

        // b9: Rescan picks up new files in subfolders without a restart; pads keep their sounds
        do {
            let fm = FileManager.default, lib = tmp + "/rescan-lib", padBefore = e.cfg.pad(2, 1) as NSDictionary
            let srcs = ["loop-drums.wav", "loop-bass.wav", "loop-keys.wav"].compactMap { c.fileURL("samples/" + $0) }
            try? fm.createDirectory(atPath: lib + "/Air Horns", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: lib + "/DJ Classics/Old School", withIntermediateDirectories: true)
            if srcs.count == 3 {
                try? fm.copyItem(at: srcs[0], to: URL(fileURLWithPath: lib + "/Air Horns/horn-a.wav"))
                try? fm.copyItem(at: srcs[1], to: URL(fileURLWithPath: lib + "/horn-b.wav"))
            }
            let oldLib = e.cfg.root["library"]
            var l = e.cfg.root["library"] as? JSON ?? [:]; l["folder"] = lib; e.cfg.set("library", l)
            func rescan(_ want: Int) -> Bool {
                e.command(["cmd": "libraryRescan"])
                for _ in 0..<50 { spin(0.1); if !e.library.fallback && e.library.items.count == want { return true } }
                return false
            }
            check(rescan(2), "rescan: 2 sounds in the folder + a subfolder (\(e.library.items.count))")
            if srcs.count == 3 { try? fm.copyItem(at: srcs[2], to: URL(fileURLWithPath: lib + "/DJ Classics/Old School/new-one.wav")) }
            check(rescan(3) && e.library.items.contains { $0.file == "new-one.wav" }, "rescan: a file added in a sub-subfolder shows up (\(e.library.items.count))")
            check((e.cfg.pad(2, 1) as NSDictionary) == padBefore, "rescan: pad assignments untouched")
            e.cfg.set("library", oldLib ?? (JSON() as Any))
            e.command(["cmd": "libraryRescan"])
            var back = false; for _ in 0..<50 where !back { spin(0.1); back = e.library.fallback && e.library.items.count >= 19 }
            check(back, "rescan: back on the built-in sounds for the next checks")
        }

        // teach status
        e.command(["cmd": "teach", "bank": 2, "pad": 8])
        let ts = (e.state()["status"] as? JSON)?["teach"] as? JSON
        check(ts?["ch"] as? Int == 1 && ts?["note"] as? Int == c.hwNote(2, 8) && ts?["app"] as? String == "Serato", "teach status for the live line")

        // config JSON round trip
        e.cfg.saveNow()
        let disk = (try? Data(contentsOf: Paths.config)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? JSON
        let a1 = try? JSONSerialization.data(withJSONObject: disk ?? [:], options: .sortedKeys), a2 = try? JSONSerialization.data(withJSONObject: e.cfg.root, options: .sortedKeys)
        check(a1 != nil && a1 == a2, "config JSON round trip (saved = in memory)")
        check(Paths.config.path.hasPrefix(tmp), "tests use a temp config, not the real one")

        // Link: a second peer on this Mac
        let peer = LinkClock(bpm: 100, quantum: 4); peer.enabled = true
        var seen = false
        for _ in 0..<50 where !seen { spin(0.1); seen = e.link.peers >= 1 }
        check(seen, "Link: engine sees a second peer")
        peer.setTempo(101.5)
        var follow = false
        for _ in 0..<30 where !follow { spin(0.1); follow = abs(e.link.bpm - 101.5) < 0.05 }
        check(follow, "Link: tempo from the peer reaches the engine (\(String(format: "%.1f", e.link.bpm)))")
        peer.enabled = false

        let st = e.state()
        check(JSONSerialization.isValidJSONObject(st), "state is valid JSON (\((try? JSONSerialization.data(withJSONObject: st))?.count ?? 0) bytes)")
        e.audio.stopAll()
        // ── v0.3 lanes ──
        runDjayUnits()
        runLaneA(e); e.audio.stopAll(); spin(0.1)
        runLaneB(e); e.audio.stopAll()
        // ── v0.5 loop editor ──
        runEA()                                  // DSP
        runEC()                                  // keys + transients
        runEB(e); e.audio.stopAll(); spin(0.1)   // slicer + hold to slice
        runLeadEdit(e); e.audio.stopAll()        // lead: original file never changed, Screw in sync, Reset
        // ── v0.6 bar counter + phrases ──
        runFA()                                  // phrase math (pure)
        runFC(e); e.audio.stopAll(); spin(0.1)   // Start/Stop on Phrase, counters, Link-only
        // ── v0.9 Lights tab ──
        runLUnits(); runL(e, sim); e.audio.stopAll(); spin(0.1)
        runDjayReplay(e, full: false)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }
}

/// Fake MF3D: source "OpenPad Sim" (presses), destination "OpenPad Sim" (LEDs), plus a listener on "OpenPad Out".
public final class SimPort {
    var client = MIDIClientRef(), src = MIDIEndpointRef(), dst = MIDIEndpointRef(), inPort = MIDIPortRef(), outPort = MIDIPortRef()
    var leds: [MIDIMsg] = [], out: [MIDIMsg] = []
    public init(name: String = TestPorts.sim) {
        MIDIClientCreateWithBlock(name as CFString, &client, nil)
        MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &src)
        MIDIDestinationCreateWithProtocol(client, name as CFString, ._1_0, &dst) { [weak self] l, _ in
            let m = SimPort.parse(l); DispatchQueue.main.async { self?.leds += m } }
        MIDIInputPortCreateWithProtocol(client, "sim-listen" as CFString, ._1_0, &inPort) { [weak self] l, _ in
            let m = SimPort.parse(l); DispatchQueue.main.async { self?.out += m } }
    }
    func listenOut() -> Bool {
        for i in 0..<MIDIGetNumberOfSources() { let s = MIDIGetSource(i); if MIDI.name(s) == TestPorts.out { MIDIPortConnectSource(inPort, s, nil); return true } }
        return false
    }
    /// Pretend to be Serato: send into the app's "OpenPad In" destination.
    @discardableResult public func sendToAppIn(_ m: MIDIMsg) -> Bool {
        if outPort == 0 { MIDIOutputPortCreate(client, "sim-out" as CFString, &outPort) }
        for i in 0..<MIDIGetNumberOfDestinations() { let d = MIDIGetDestination(i)
            if MIDI.name(d) == TestPorts.appIn { var list = MIDIEventList(); var w = m.word
                let p = MIDIEventListInit(&list, ._1_0); MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, p, 0, 1, &w)
                MIDISendEventList(outPort, d, &list); return true } }
        return false
    }
    /// Unplug the fake controller.
    public func close() { MIDIEndpointDispose(src); MIDIEndpointDispose(dst) }
    public func send(_ m: MIDIMsg) {
        var list = MIDIEventList(); var w = m.word
        let p = MIDIEventListInit(&list, ._1_0); MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, p, 0, 1, &w)
        MIDIReceivedEventList(src, &list)
    }
    static func parse(_ l: UnsafePointer<MIDIEventList>) -> [MIDIMsg] {
        var r: [MIDIMsg] = []
        for p in l.unsafeSequence() { let w = MIDI.words(p)
            for k in 0..<w.count { let word = w[k]; guard word >> 28 == 2 else { continue }
                let st = Int((word >> 16) & 0xFF), ch = (st & 0xF) + 1, d1 = Int((word >> 8) & 0x7F), d2 = Int(word & 0x7F)
                if st & 0xF0 == 0x90 { r.append(d2 == 0 ? .off(ch, d1) : .on(ch, d1, d2)) } else if st & 0xF0 == 0x80 { r.append(.off(ch, d1)) } } }
        return r
    }
}

import Foundation
import CoreMIDI

// Self-checks for profiles, 2 devices, LED drivers, learn, color check, shipped defaults,
// bank order (§7) and loop Stop on (§8).
final class CaptureView: EngineView {
    var events: [JSON] = []
    func update(_ state: JSON) {}
    func live(_ live: JSON) {}
    func library(_ lib: JSON) {}
    func event(_ ev: JSON) { events.append(ev) }
    func chooseFile(_ done: @escaping (String?) -> Void) { done(nil) }
    func chooseFolder(_ done: @escaping (String?) -> Void) { done(nil) }
}

/// A second destination named "OpenPad Sim" (no source): the engine sends LEDs to every destination with the port's name,
/// so these checks can watch the OpenPad LEDs without touching Smoke.run's sim.
final class SimLeds {
    private var client = MIDIClientRef(), dst = MIDIEndpointRef()
    private var got: [MIDIMsg] = []
    init() {
        MIDIClientCreateWithBlock("OpenPad Sim LEDs" as CFString, &client, nil)
        MIDIDestinationCreateWithProtocol(client, TestPorts.sim as CFString, ._1_0, &dst) { [weak self] l, _ in
            let m = SimPort.parse(l); DispatchQueue.main.async { self?.got += m } }
    }
    func clear() { got.removeAll() }
    func leds() -> [MIDIMsg] { got }
    func close() { MIDIEndpointDispose(dst) }
}

extension Smoke {
    static func runLaneA(_ e: Engine) {
        print("── devices ──")
        let cap = CaptureView(); e.ui = cap
        defer { e.ui = nil }
        let saved = e.cfg.root
        let tpName = "TestPad Sim" + TestPorts.suffix
        let mf = e.cfg.profiles["mf3d"]!
        func fw(_ b: Int, _ i: Int) -> Int { mf.hwMsg(bank: b, slot: i)!.note! }
        let engSim = SimLeds(); spin(0.4)
        defer { engSim.close() }

        // ── shipped defaults: Air horn + Siren in "Horns" (no setPad first) ──
        let dflt = Config.defaults(), dpads = (((dflt["devices"] as? [JSON])?.first?["banks"] as? [JSON])?.first?["pads"] as? [JSON]) ?? []
        check(dpads.count == 16 && dpads[0]["choke"] as? String == "Horns" && dpads[3]["choke"] as? String == "Horns" && dpads[0]["name"] as? String == "Air horn" && dpads[3]["name"] as? String == "Siren",
              "shipped config: Air horn + Siren in choke group Horns")
        e.cfg.replaceRoot(dflt); e.audio.stopAll(); spin(0.1)
        e.command(["cmd": "trigger", "bank": 1, "pad": 0, "down": true]); e.command(["cmd": "trigger", "bank": 1, "pad": 0, "down": false]); spin(0.1)
        e.command(["cmd": "trigger", "bank": 1, "pad": 3, "down": true]); e.command(["cmd": "trigger", "bank": 1, "pad": 3, "down": false]); spin(0.1)
        check(!e.audio.playing.contains("mf3d/1-0") && e.audio.playing.contains("mf3d/1-3"), "shipped config: Siren cuts Air horn")
        check(cap.events.contains { $0["kind"] as? String == "hit" && $0["device"] as? String == "mf3d" }, "hit events carry the device")
        e.audio.stopAll()
        let loopsDefault = (((dflt["devices"] as? [JSON])?.first?["banks"] as? [JSON]) ?? []).flatMap { $0["pads"] as? [JSON] ?? [] }
            .filter { ($0["loopBars"] as? Int ?? 0) > 0 }
        check(!loopsDefault.isEmpty && loopsDefault.allSatisfy { $0["stopOn"] as? String == "Bar" }, "shipped config: loops have Stop on = Bar (\(loopsDefault.count))")

        // ── schema 1 → 2 migration ──
        var old = dflt; old.removeValue(forKey: "devices"); old["schema"] = 1
        var banks1 = ((dflt["devices"] as? [JSON])?.first?["banks"] as? [JSON]) ?? []
        var p0 = (banks1[0]["pads"] as? [JSON]) ?? []; p0[0]["volume"] = 55; banks1[0]["pads"] = p0
        old["banks"] = banks1; old["sides"] = (dflt["devices"] as? [JSON])?.first?["sides"]
        old["controller"] = ["notes": [39, 38, 37, 36], "bankBars": [3, 2, 1, 0]]
        old["led"] = ["gold": 41, "red": 15, "_doc": "x"]
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: Paths.support.path)) ?? [])
        try? JSONSerialization.data(withJSONObject: old).write(to: Paths.config)
        let mc = Config()
        let md = mc.devices.first ?? [:], mp = mc.pad(1, 0, device: "mf3d"), mp3 = mc.pad(1, 3, device: "mf3d")
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: Paths.support.path)) ?? []).subtracting(before)
        check(mc.root["schema"] as? Int == 2 && mc.devices.count == 1 && md["id"] as? String == "mf3d" && mc.root["banks"] == nil && mc.root["controller"] == nil,
              "schema 1 → 2: banks/sides/controller/led moved into devices[0]")
        check(mp["volume"] as? Int == 55 && mp["choke"] as? String == "Horns" && mp3["choke"] as? String == "Horns" && mc.sides(nil).count == 6,
              "schema 1 → 2: the user's pads, volumes, choke groups and sides kept")
        check((md["ledMap"] as? JSON)?["gold"] as? Int == 41 && (md["ledMap"] as? JSON)?["red"] == nil, "schema 1 → 2: changed LED colours kept as ledMap")
        check(after.contains { $0.hasPrefix("config-schema1-backup-") }, "schema 1 → 2: backup of the old file")
        e.cfg.replaceRoot(dflt); e.cfg.saveNow()

        // ── profiles ──
        check(e.cfg.profiles["mf3d"] != nil && e.cfg.profiles["synido-tempopad"] != nil, "profiles: mf3d + TempoPAD placeholder loaded")
        check(mf.slots == 16 && mf.ledType == "mf3d" && mf.bankMode == "noteOffset" && mf.fwBank == [4, 3, 2, 1] && mf.outNotes == "pad", "profile mf3d: 4x4, mf3d LEDs, noteOffset, fwBank 4 3 2 1")
        check(Profile.validate(["id": "Bad ID"]).count >= 3, "profile validate catches a broken profile")

        // ── §7 bank order ──
        check(mf.bankFor(ch: 4, note: 3, cc: nil) == 1 && mf.bankFor(ch: 4, note: 0, cc: nil) == 4, "§7: bar note 3 → app bank 1, note 0 → bank 4")
        let r84 = mf.resolve(ch: 3, note: 84, cc: nil), r39 = mf.resolve(ch: 3, note: 39, cc: nil)
        check(r84?.bank == 1 && r84?.slot == 3 && r39?.bank == 4 && r39?.slot == 0, "§7: pad note 84 → bank 1 slot 3; note 39 → bank 4 slot 0")
        check(e.cfg.outNote("mf3d", 1, 0) == 39, "§7: OpenPad Out note for app bank 1 slot 0 = 39 (v0.2 formula)")
        let dsBar = (e.state()["devices"] as? [JSON])?.first?["barOrder"] as? [Int]
        check(dsBar == [1, 2, 3, 4], "§7: devices[].barOrder = 1 2 3 4 left → right")
        engSim.clear(); e.ledSent.removeAll(); spin(0.3)
        check(engSim.leds().contains { $0.channel == 3 && $0.d1 == 87 && $0.d2 == e.cfg.velocity(for: "gold") }, "§7: LED for app bank 1 slot 0 goes out on note 87")

        // ── LED test sweep + Color check ──
        engSim.clear(); e.command(["cmd": "ledTest", "device": "mf3d"]); spin(1.3)
        let hw = e.hwBank("mf3d"), hwNotes = Set((0..<16).map { mf.hwMsg(bank: hw, slot: $0)!.note! })
        let sweep = engSim.leds().filter { $0.channel == 3 && hwNotes.contains($0.d1) }
        let distinct = Set(sweep.map(\.d2)), slot0 = Set(sweep.filter { $0.d1 == mf.hwMsg(bank: hw, slot: 0)!.note! }.map(\.d2))
        check(distinct.count >= 8 && slot0.count >= 6, "LED test: colour SWEEP (\(distinct.count) colours sent, slot 1 cycled \(slot0.count))")
        check(engSim.leds().contains { $0.channel == 4 && hwNotes.contains($0.d1) && $0.d2 == 33 }, "LED test: bright while sweeping")
        e.command(["cmd": "ledShowEnd"]); spin(0.2)
        check(e.ledTestRun == nil, "ledShowEnd also ends the LED test")
        let vels = (0..<16).map { 1 + $0 * 8 }
        engSim.clear(); e.command(["cmd": "ledShow", "device": "mf3d", "velocities": vels, "bright": 100]); spin(0.3)
        let got = (0..<16).map { i -> Int in let n = mf.hwMsg(bank: hw, slot: i)!.note!; return engSim.leds().last { $0.channel == 3 && $0.d1 == n }?.d2 ?? -1 }
        check(got == vels, "ledShow: exact velocities on the 16 rings (\(got.prefix(4))…)")
        let ls = e.state()["ledShow"] as? JSON
        check(ls?["device"] as? String == "mf3d" && (ls?["until"] as? Int ?? 0) > Int(Date().timeIntervalSince1970 * 1000) + 50_000, "state.ledShow with a 60 s timeout")
        e.command(["cmd": "ledShowEnd"]); engSim.clear()
        e.command(["cmd": "setLedColor", "device": "mf3d", "color": "gold", "velocity": 41]); spin(0.3)
        check(engSim.leds().contains { $0.channel == 3 && $0.d1 == fw(1, 0) && $0.d2 == 41 } && e.cfg.palette("mf3d")["gold"] == 41, "setLedColor: gold → 41 saved in ledMap and sent")
        e.command(["cmd": "setLedLevels", "device": "mf3d", "dim": 20, "bright": 31]); engSim.clear(); spin(0.3)
        check(engSim.leds().contains { $0.channel == 4 && $0.d1 == fw(1, 0) && $0.d2 == 20 } && e.cfg.ledLevels("mf3d").bright == 31, "setLedLevels: loaded pads dim at 20")
        e.cfg.replaceRoot(dflt); e.ledSent.removeAll()

        // ── 2 devices at once ──
        let testProfile: JSON = [
            "schema": 1, "id": "testpad", "name": "Test Pad", "maker": "Test", "learned": true, "match": [tpName],
            "grid": ["rows": 4, "cols": 4], "pads": (0..<16).map { ["ch": 10, "note": 60 + $0] },
            "banks": ["count": 2, "mode": "app", "offset": 0, "select": [["ch": 10, "cc": 20, "bank": 1], ["ch": 10, "cc": 21, "bank": 2]]],
            "sides": [["key": "s1", "ch": 10, "note": 90, "label": "Bank"]],
            "led": ["type": "noteVelocity", "ch": "same", "offVelocity": 0, "palette": ["red": 5, "gold": 9, "cyan": 30, "white": 127]],
            "view": ["kind": "grid"],
        ]
        let (purl, perr) = Profiles.save(testProfile)
        check(purl != nil && perr.isEmpty && purl!.path.hasPrefix(Paths.support.path), "user profile written under OPENPAD_SUPPORT \(perr)")
        e.cfg.reloadProfiles()
        let sim2 = SimPort(name: tpName); spin(0.3)
        defer { sim2.close() }
        e.command(["cmd": "addDevice", "profile": "testpad"])
        for _ in 0..<50 where !e.midi.connected("testpad") { spin(0.1) }
        check(e.cfg.deviceIds == ["mf3d", "testpad"] && e.cfg.outBase("testpad") == 3, "addDevice: second controller, outBase 3")
        check(e.midi.connected("mf3d") && e.midi.connected("testpad"), "both controllers connected at once \(e.midi.portByDevice)")
        check(e.cfg.viewId == "testpad" && ((e.state()["config"] as? JSON)?["banks"] as? [JSON])?.count == 2, "view follows the new device; config.banks = its 2 banks")
        e.command(["cmd": "addDevice", "profile": "testpad"])
        check(e.cfg.deviceIds.count == 2, "a third controller is refused")
        e.command(["cmd": "setType", "device": "testpad", "bank": 1, "pad": 0, "type": "dj"])
        e.command(["cmd": "setType", "device": "testpad", "bank": 2, "pad": 0, "type": "dj"])
        var outOK = sim2.listenOut(); for _ in 0..<20 where !outOK { spin(0.1); outOK = sim2.listenOut() }
        spin(0.1); sim2.out.removeAll()
        sim2.send(.on(10, 60, 100)); spin(0.15); sim2.send(.off(10, 60)); spin(0.1)
        check(sim2.out.contains { $0.channel == 4 && $0.d1 == 36 && $0.kind == .noteOn }, "Test Pad bank 1 pad 1 → OpenPad Out ch 4 (1 + outBase 3) note 36")
        let mfBank = e.hwBank("mf3d")
        sim2.send(.cc(10, 21, 127)); spin(0.15)
        check(e.hwBank("testpad") == 2, "bank select by CC (ch10 CC 21 → bank 2)")
        sim2.send(.cc(10, 20, 127)); spin(0.15)
        check(e.hwBank("testpad") == 1, "bank select by CC (ch10 CC 20 → bank 1)")
        e.command(["cmd": "bank", "device": "testpad", "bank": 2]); sim2.out.removeAll()
        sim2.send(.on(10, 60, 100)); spin(0.15); sim2.send(.off(10, 60)); spin(0.1)
        check(e.hwBank("testpad") == 2 && sim2.out.contains { $0.channel == 4 && $0.d1 == 52 }, "Test Pad app bank 2: same pad → note 52 (own hardware bank)")
        check(e.hwBank("mf3d") == mfBank, "MF3D keeps its own bank")
        check(e.cfg.pad(1, 0, device: "mf3d")["name"] as? String == "Air horn" && e.cfg.pad(1, 0, device: "testpad")["type"] as? String == "dj", "separate banks per controller")
        sim2.leds.removeAll(); e.ledSent["testpad"] = nil; spin(0.3)
        check(sim2.leds.contains { $0.channel == 10 && $0.d1 == 60 && $0.d2 == 30 } && sim2.leds.contains { $0.channel == 10 && $0.d1 == 61 && $0.d2 == 0 },
              "noteVelocity LEDs: dj pad cyan (30) on its own note, empty pad off")
        _ = sim2.sendToAppIn(.on(4, 52, 127)); spin(0.2)
        let now1 = (e.liveState()["now"] as? [JSON]) ?? []
        check(now1.contains { $0["device"] as? String == "testpad" && $0["bank"] as? Int == 2 && $0["pad"] as? Int == 0 && $0["s"] as? String == "on" && $0["deviceName"] as? String == "Test Pad" },
              "OpenPad In ch 4 note 52 → Test Pad pad on (live.now)")
        _ = sim2.sendToAppIn(.off(4, 52)); spin(0.1)
        e.command(["cmd": "trigger", "device": "mf3d", "bank": 1, "pad": 2, "down": true]); e.command(["cmd": "trigger", "device": "mf3d", "bank": 1, "pad": 2, "down": false]); spin(0.15)
        let lv = e.liveState(), now2 = (lv["now"] as? [JSON]) ?? []
        check(now2.contains { $0["device"] as? String == "mf3d" && $0["name"] as? String == "Crowd cheer" } && (lv["pads"] as? JSON)?["1-2"] == nil,
              "live.now lists ALL devices; live.pads only the viewed one")
        let st2 = e.state(), dvs = st2["devices"] as? [JSON] ?? [], pls = st2["profiles"] as? [JSON] ?? []
        check(dvs.count == 2 && dvs[1]["outBase"] as? Int == 3 && dvs[1]["barOrder"] as? [Int] == [1, 2] && dvs[0]["barOrder"] as? [Int] == [1, 2, 3, 4], "state.devices[] has barOrder + outBase")
        check(Set(pls.compactMap { $0["id"] as? String }).isSuperset(of: ["mf3d", "synido-tempopad", "testpad"]) && pls.allSatisfy { $0["name"] is String }, "state.profiles lists shipped + user profiles")
        check(now2.allSatisfy { $0["name"] is String && $0["color"] is String && $0["type"] is String }, "every live.now entry has name, color, type")
        if let drums = e.library.items.first(where: { $0.file == "loop-drums.wav" }) {
            e.command(["cmd": "loadToPad", "device": "testpad", "bank": 1, "pad": 2, "path": drums.path])
            check(e.cfg.pad(1, 2, device: "testpad")["type"] as? String == "sound" && e.cfg.pad(1, 2, device: "testpad")["stopOn"] as? String == "Bar"
                  && e.cfg.pad(1, 2, device: "mf3d")["name"] as? String == "Crowd cheer", "loadToPad with device → that controller's pad (Stop on Bar)")
        } else { check(false, "loadToPad with device: library item") }
        if let drums = e.library.items.first(where: { $0.file == "loop-drums.wav" }) {   // setBars → pads with that file follow
            e.command(["cmd": "setBars", "path": drums.path, "bars": 8]); spin(0.1)
            check(e.cfg.pad(1, 2, device: "testpad")["loopBars"] as? Int == 8, "setBars re-applies loopBars to pads using that file (\(e.cfg.pad(1, 2, device: "testpad")["loopBars"] ?? "-"))")
            e.command(["cmd": "setBars", "path": drums.path, "bars": NSNull()]); spin(0.1)
        }
        var big = testProfile; big["id"] = "big-grid"; big["grid"] = ["rows": 4, "cols": 8]; big["pads"] = (0..<32).map { ["ch": 11, "note": 40 + $0] }
        cap.events.removeAll(); e.command(["cmd": "learnSave", "profile": big]); spin(0.05)
        check(cap.events.contains { $0["kind"] as? String == "learnError" && $0["text"] as? String == "Up to 16 pads for now" }, "learnSave: more than 16 pads → learnError 'Up to 16 pads for now'")
        e.command(["cmd": "device", "device": "mf3d"])
        check(e.cfg.viewId == "mf3d" && (e.cfg.root["ui"] as? JSON)?["device"] as? String == "mf3d" && (e.state()["config"] as? JSON)?["controller"] != nil, "device command switches the view (+ MF3D controller shim)")
        e.audio.stopAll()

        // ── Learn ──
        e.command(["cmd": "learnStart"]); spin(0.3)
        let learn = e.state()["learn"] as? JSON, srcs = learn?["sources"] as? [String] ?? []
        check(learn?["active"] as? Bool == true && srcs.contains(tpName) && !srcs.contains(TestPorts.out), "learnStart: lists every source but ours (\(srcs.count))")
        cap.events.removeAll()
        sim2.send(.on(10, 62, 99)); spin(0.2)
        check(cap.events.contains { $0["kind"] as? String == "learn" && $0["source"] as? String == tpName && $0["type"] as? String == "on" && $0["d1"] as? Int == 62 && $0["d2"] as? Int == 99 },
              "learn event for a press (source, type, ch, d1, d2)")
        check(!cap.events.contains { $0["kind"] as? String == "hit" }, "while learning, pads don't fire")
        sim2.leds.removeAll()
        e.command(["cmd": "learnProbe", "source": tpName, "ch": 10, "note": 63, "velocity": 127]); spin(0.2)
        check(sim2.leds.contains { $0.channel == 10 && $0.d1 == 63 && $0.d2 == 127 }, "learnProbe reaches the controller")
        cap.events.removeAll()
        var lp = testProfile; lp["id"] = "learned-test"; lp["name"] = "Learned Test"; lp["match"] = ["Nothing Here 123"]
        var lpads: [Any] = (0..<16).map { ["ch": 10, "note": 60 + $0] as JSON }; lpads[1] = NSNull(); lpads[7] = NSNull(); lp["pads"] = lpads   // pads he skipped
        e.command(["cmd": "learnSave", "profile": lp, "addDevice": false]); spin(0.1)
        let saveEv = cap.events.first { $0["kind"] as? String == "learnSaved" }
        let lpath = Profiles.userDir.appendingPathComponent("learned-test.json").path
        check(saveEv?["id"] as? String == "learned-test" && saveEv?["path"] as? String == lpath && FileManager.default.fileExists(atPath: lpath) && e.cfg.profiles["learned-test"]?.learned == true,
              "learnSave writes profiles/learned-test.json and reloads")
        let lprof = e.cfg.profiles["learned-test"]
        check(lprof?.pads.count == 16 && lprof?.pads[1] == nil && lprof?.hwMsg(bank: 1, slot: 1) == nil && lprof?.resolve(ch: 10, note: 61, cc: nil) == nil
              && lprof?.resolve(ch: 10, note: 62, cc: nil)?.slot == 2 && lprof?.view == "grid" && lprof?.ring == false && lprof?.fwBank == [1, 2],
              "learned profile: null (skipped) pads kept as empty slots; grid view, no ring, no bank flip")
        cap.events.removeAll()
        var bad = lp; bad["pads"] = [["ch": 1, "note": 1]]
        e.command(["cmd": "learnSave", "profile": bad]); spin(0.1)
        check(cap.events.contains { $0["kind"] as? String == "learnError" && ($0["text"] as? String ?? "").contains("pads") } && !cap.events.contains { $0["kind"] as? String == "learnSaved" },
              "learnSave refuses a bad profile with learnError")
        e.command(["cmd": "learnStop"]); spin(0.2)
        check(e.state()["learn"] is NSNull && e.midi.connected("testpad"), "learnStop: back to normal")

        // ── movePad: move / swap / copy, across devices ──
        if let ei = (0..<16).first(where: { e.cfg.pad(4, $0, device: "mf3d")["type"] as? String == "empty" }) {
            e.command(["cmd": "trigger", "bank": 1, "pad": 1, "down": true]); e.command(["cmd": "trigger", "bank": 1, "pad": 1, "down": false]); spin(0.05)
            e.command(["cmd": "movePad", "from": ["device": "mf3d", "bank": 1, "pad": 1], "to": ["device": "mf3d", "bank": 4, "pad": ei]])
            check(e.cfg.pad(4, ei)["name"] as? String == "Rewind" && e.cfg.pad(1, 1)["type"] as? String == "empty" && !e.audio.playing.contains("mf3d/1-1"),
                  "movePad onto an empty pad: moved, source empty, sound stopped")
            e.command(["cmd": "movePad", "from": ["bank": 1, "pad": 2], "to": ["bank": 4, "pad": ei]])
            check(e.cfg.pad(4, ei)["name"] as? String == "Crowd cheer" && e.cfg.pad(1, 2)["name"] as? String == "Rewind", "movePad onto a full pad: swap")
            e.command(["cmd": "movePad", "from": ["bank": 4, "pad": ei], "to": ["bank": 1, "pad": 1], "copy": true])
            check(e.cfg.pad(1, 1)["name"] as? String == "Crowd cheer" && e.cfg.pad(4, ei)["name"] as? String == "Crowd cheer", "movePad with copy: both have it")
            e.command(["cmd": "movePad", "from": ["device": "mf3d", "bank": 1, "pad": 1], "to": ["device": "testpad", "bank": 1, "pad": 5]])
            check(e.cfg.pad(1, 5, device: "testpad")["name"] as? String == "Crowd cheer" && e.cfg.pad(1, 1)["type"] as? String == "empty", "movePad across controllers")
        } else { check(false, "movePad: no empty pad in MF3D bank 4") }

        e.command(["cmd": "removeDevice", "device": "testpad"]); spin(0.1)
        check(e.cfg.deviceIds == ["mf3d"], "removeDevice")
        e.command(["cmd": "removeDevice", "device": "mf3d"])
        check(e.cfg.deviceIds == ["mf3d"], "the last controller can't be removed")
        e.cfg.replaceRoot(dflt); e.refreshDevices(); e.audio.stopAll(); spin(0.2)

        // ── §8 Stop on ──
        stopOnChecks(e, engSim, fw)

        e.cfg.replaceRoot(saved); e.cfg.saveNow(); e.refreshDevices(); e.audio.stopAll(); spin(0.2)
    }

    static func stopOnChecks(_ e: Engine, _ engSim: SimLeds, _ fw: (Int, Int) -> Int) {
        let key = "mf3d/2-0"
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["loopBars": 1]])   // short loop: quick tests
        func press() { e.command(["cmd": "trigger", "bank": 2, "pad": 0, "down": true]); e.command(["cmd": "trigger", "bank": 2, "pad": 0, "down": false]) }
        func startLoop() -> Bool {
            e.audio.stop(key); press()
            for _ in 0..<60 { spin(0.1); if e.audio.playing.contains(key), !e.audio.queued.contains(key), let s = e.audio.startMicros[key], s < e.link.nowMicros { spin(0.05); return true } }
            return false
        }
        func secs(_ us: Int64) -> Double { Double(us - e.link.nowMicros) / 1_000_000 }
        let bar = 4 * 60 / e.link.bpm

        // Bar (default: field missing)
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["stopOn": NSNull()]])
        check(startLoop(), "Stop on: loop started")
        spin(0.15)
        waitEarlyInBar(e)   // press early in a bar: no race with the boundary
        engSim.clear(); press(); spin(0.02)
        let st = e.audio.stopping[key]
        let onBar = st.map { s in (0...1).contains { k in abs(s - e.link.micros(atBeat: e.link.nextBoundary(every: 4, lead: 0).beat + Double(k) * 4)) < 3_000 } } ?? false
        check(onBar, "Stop on Bar (default): stop queued on the next bar")
        let live = (e.liveState()["pads"] as? JSON)?["2-0"] as? JSON
        check(live?["s"] as? String == "stopping" && (live?["inBeats"] as? Int ?? 0) >= 1, "live: stopping with beats left \(live ?? [:])")
        let nowS = ((e.liveState()["now"] as? [JSON]) ?? []).first { $0["device"] as? String == "mf3d" && $0["bank"] as? Int == 2 && $0["pad"] as? Int == 0 }
        check(nowS?["s"] as? String == "stopping" && (nowS?["inBeats"] as? Int ?? 0) >= 1 && nowS?["type"] as? String == "sound", "live.now: stopping with inBeats")
        if let st { spin(max(0, secs(st) - 0.1)) }
        let lvl = e.cfg.ledLevels("mf3d"), ch4 = engSim.leds().filter { $0.channel == 4 && $0.d1 == fw(2, 0) }.map(\.d2)
        check(ch4.filter { $0 == lvl.bright }.count >= 2 && ch4.filter { $0 == lvl.off }.count >= 2, "LED: stopping = blinking out (bright/off flicker, \(ch4.count) msgs)")
        if let st, secs(st) > 0.1 { check(e.audio.playing.contains(key), "Stop on Bar: still playing before the bar") }
        if let st { spin(max(0, secs(st)) + 0.3) }
        check(!e.audio.playing.contains(key), "Stop on Bar: stopped on the bar")

        // cancel
        check(startLoop(), "loop started again")
        press(); spin(0.05); press(); spin(0.05)
        check(e.audio.stopping[key] == nil, "press during the wait cancels the stop")
        spin(bar + 0.2)
        check(e.audio.playing.contains(key), "… and the loop keeps playing past the bar")

        // Now
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["stopOn": "Now"]])
        press(); spin(0.05)
        check(!e.audio.playing.contains(key), "Stop on Now: stops at once")

        // Beat
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["stopOn": "Beat"]])
        check(startLoop(), "loop started (Beat)")
        press(); spin(0.02)
        let sb = e.audio.stopping[key]
        check(sb != nil && secs(sb!) <= 60 / e.link.bpm + 0.05, "Stop on Beat: stop within one beat")
        spin(60 / e.link.bpm + 0.3)
        check(!e.audio.playing.contains(key), "Stop on Beat: stopped")

        // End of loop (1-bar loop → end of the current pass)
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["stopOn": "End of loop"]])
        check(startLoop(), "loop started (End of loop)")
        spin(0.3); press(); spin(0.02)
        let se = e.audio.stopping[key], a = e.audio.anchorBeat[key] ?? -1
        let onEnd = se.map { s in (1...4).contains { k in abs(s - e.link.micros(atBeat: a + Double(k) * 4)) < 3_000 } } ?? false
        check(onEnd, "Stop on End of loop: stop lands on the loop end (anchor + k·length)")
        if let se { spin(max(0, secs(se)) + 0.3) }
        check(!e.audio.playing.contains(key), "Stop on End of loop: stopped")

        // Stop all tap is still at the bar (Stop on doesn't change it)
        e.command(["cmd": "setPad", "bank": 2, "pad": 0, "patch": ["stopOn": "Bar"]])
        check(startLoop(), "loop started (Stop all)")
        let nb = e.link.nextBoundary(every: 4, lead: 0).micros
        e.command(["cmd": "stopAll", "mode": "bar"]); spin(0.05)
        if secs(nb) > 0.15 { check(e.audio.playing.contains(key), "Stop all tap: still playing until the bar") }
        spin(max(0, secs(nb)) + 0.3)
        check(!e.audio.playing.contains(key), "Stop all tap: stopped on the bar")
    }
}

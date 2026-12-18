import Foundation

// v0.9 Lights tab checks: colour mapping, grid scaling, settings, tilt, and the engine driving a fake MF3D's LEDs
// from lightsFrame (sound first, stale frames fall back, empty frame = stop). `openpad-test l` runs it alone.
extension Smoke {
    public static func runL() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " \(getpid())", 1)
        let tmp = NSTemporaryDirectory() + "openpad-test-\(getpid())"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        print("OpenPad Lights checks \(versionLabel)")
        runLUnits()
        let sim = SimPort(); spin(0.3)
        defer { sim.close() }
        let e = Engine()
        for _ in 0..<50 where !e.midi.connected("mf3d") { spin(0.1) }
        spin(0.4)
        check(e.midi.connected("mf3d"), "engine found the fake controller")
        runL(e, sim)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    static func runLUnits() {
        print("── lights: units ──")
        let pal = ["off": 0, "red": 15, "orange": 27, "gold": 39, "lime": 51, "green": 63, "cyan": 75, "blue": 87, "purple": 99, "pink": 111, "white": 124]
        check(Engine.lightsColor((1, 0, 0), palette: pal) == ("red", 1), "pure red → red, full")
        check(Engine.lightsColor((0, 0, 0.02), palette: pal).name == "off", "near black → off")
        let g = Engine.lightsColor((0.5, 0.5, 0.5), palette: pal)
        check(g.name == "white" && abs(g.level - 0.5) < 1e-9, "grey → white at half level")
        check(Engine.lightsColor((0, 0.5, 1), palette: pal).name == "blue", "hue 210 → nearest the palette has (blue)")
        check(Engine.lightsColor((0, 1, 0.1), palette: ["red": 5, "white": 127]).name == "red", "only red + white: any colour → red")
        check(Engine.lightsColor((0.6, 0.6, 0.6), palette: ["red": 5]).name == "red", "no white in the palette: grey → a colour it has")
        check(Engine.lightsColor((1, 1, 1), palette: [:]).name == "off", "empty palette → off, never a crash")
        var pic = [Double](repeating: 0, count: 48); pic[10 * 3] = 1   // cell (2,2) red
        let s = Engine.lightsSample(pic, slot: 3, rows: 2, cols: 2)
        check(s == (1, 0, 0), "2x2 grid: slot 3 samples 4x4 cell (2,2)")
        check(Engine.lightsSample(pic, slot: 0, rows: 1, cols: 1) == (0, 0, 0), "1x1 grid: slot 0 = top-left cell")
        check(Engine.lightsClean("speed", 9) as? Double == 3 && Engine.lightsClean("brightness", 1) as? Double == 5, "settings clamp speed + brightness")
        check(Engine.lightsClean("show", "Bad Name") == nil && Engine.lightsClean("show", "ripple") as? String == "ripple", "show ids: plain ids only")
        check(Engine.lightsClean("evil", true) == nil && Engine.lightsClean("on", "yes") == nil, "unknown keys and wrong types dropped")
        check(Engine.lightsClean("speed", true) == nil && Engine.lightsClean("on", NSNumber(value: 1)) == nil && Engine.lightsClean("on", true) as? Bool == true,
              "true is not a number, 1 is not a Bool")
        check(Engine.lightsClean("show", "ripple\n") == nil, "a trailing newline is not a plain id")
        check((0..<20).allSatisfy { _ in Engine.lightsColor((0.6, 0.6, 0.6), palette: ["red": 5, "blue": 9]).name == "blue" }, "grey, no white: always the same colour (no NaN hue)")
        // profile tilt block
        var j: JSON = ["schema": 1, "id": "tilty", "name": "Tilty", "match": ["Tilty"], "grid": ["rows": 2, "cols": 2],
                       "pads": (0..<4).map { ["ch": 1, "note": 36 + $0] }, "tilt": ["x": ["ch": 2, "cc": 1], "y": ["ch": 2, "cc": 2], "center": 64],
                       "led": ["type": "noteVelocity", "maxPerTick": 9999]]
        let p = Profile(j)
        check(p?.tiltAxis(ch: 2, cc: 1) == "x" && p?.tiltAxis(ch: 2, cc: 2) == "y" && p?.tiltAxis(ch: 1, cc: 1) == nil, "profile tilt: x/y CCs found by channel + CC")
        check(p?.ledMaxPerTick == 512, "led.maxPerTick clamped (≤ 512)")
        check(Profile(["schema": 1, "id": "t2", "match": ["x"], "grid": ["rows": 1, "cols": 1], "pads": [["ch": 1, "note": 1]]])?.ledMaxPerTick == 48
              && Profile(["schema": 1, "id": "t2", "match": ["x"], "grid": ["rows": 1, "cols": 1], "pads": [["ch": 1, "note": 1]]])?.tiltX == nil, "no tilt block: no tilt, LED cap 48")
        j["tilt"] = ["x": ["ch": 2, "cc": 200]]
        check(Profile.validate(j).contains { $0.hasPrefix("tilt.x") }, "tilt.x with CC 200 is refused")
        j["tilt"] = ["x": ["ch": 1, "cc": 36]]
        check(Profile.validate(j).isEmpty, "a tilt CC may share a number with a pad NOTE")
        j["sides"] = [["key": "s1", "ch": 1, "cc": 36, "label": "S"]]
        check(Profile.validate(j).contains { $0.hasPrefix("tilt.x") }, "a tilt CC that a side button uses is refused")
    }

    static func runL(_ e: Engine, _ sim: SimPort) {
        print("── lights: engine ──")
        let cap = CaptureView(); e.ui = cap
        defer { e.ui = nil }
        e.cfg.replaceRoot(Config.defaults()); e.audio.stopAll(); e.ledSent.removeAll(); spin(0.2)
        let mf = e.cfg.profiles["mf3d"]!, hw = e.hwBank("mf3d"), pal = e.cfg.palette("mf3d"), lv = e.cfg.ledLevels("mf3d")
        let note = { (i: Int) in mf.hwMsg(bank: hw, slot: i)!.note! }
        func lastColor(_ i: Int) -> Int? { sim.leds.last { $0.channel == mf.colorCh && $0.d1 == note(i) }?.d2 }
        func lastBright(_ i: Int) -> Int? { sim.leds.last { $0.channel == mf.brightCh && $0.d1 == note(i) }?.d2 }
        func frame(_ c: (Int, Int, Int)) -> [Int] { (0..<16).flatMap { _ in [c.0, c.1, c.2] } }
        /// Like the page: a frame about every 33 ms for `secs` (the LED cap spreads a full repaint over a few ticks).
        func show(_ c: (Int, Int, Int), _ secs: Double = 0.45) {
            let end = Date().addingTimeInterval(secs)
            while Date() < end { e.command(["cmd": "lightsFrame", "rgb": frame(c)]); spin(0.033) }
        }

        // all red, full
        sim.leds.removeAll()
        show((255, 0, 0))
        check((0..<16).allSatisfy { lastColor($0) == pal["red"] }, "lightsFrame red → all 16 rings red (vel \(pal["red"] ?? -1))")
        check((0..<16).allSatisfy { lastBright($0) == lv.bright }, "full level → full brightness (\(lv.bright))")
        // half blue, keep sending
        show((0, 40, 128))
        let half = lastBright(1) ?? -1
        check(lastColor(1) == pal["blue"] && half > lv.off && half < lv.bright, "dim blue → blue at a middle brightness (\(half))")
        // sound first: a playing pad keeps its own colour
        e.command(["cmd": "trigger", "device": "mf3d", "bank": hw, "pad": 0, "down": true]); spin(0.05)
        e.command(["cmd": "trigger", "device": "mf3d", "bank": hw, "pad": 0, "down": false])
        show((0, 40, 128))
        let own = pal[e.cfg.pad(hw, 0, device: "mf3d")["color"] as? String ?? "off"] ?? -1
        check(e.audio.playing.contains("mf3d/\(hw)-0") && lastColor(0) == own && lastColor(1) == pal["blue"], "playing pad keeps its own colour (\(own)), the rest show the show")
        e.cfg.set("lights", ["keepPlaying": false]); show((0, 40, 128))
        check(lastColor(0) == pal["blue"], "keepPlaying off: the show covers playing pads too")
        e.cfg.set("lights", [:] as JSON); e.audio.stopAll(); spin(0.1)
        // stale: frames stop → normal LEDs come back by themselves
        show((255, 0, 0))
        let c1 = e.cfg.pad(hw, 1, device: "mf3d")["color"] as? String ?? "off", v1 = pal[c1] ?? 0
        spin(Engine.lightsStale + 0.5)
        check(lastColor(1) == (c1 == "off" ? pal["white"] ?? 0 : max(1, v1)) && e.lightsPicture() == nil, "no frames for \(Engine.lightsStale) s → normal LEDs back (\(c1))")
        // empty frame = stop now
        show((255, 0, 0))
        check(lastColor(1) == pal["red"], "show back on")
        e.command(["cmd": "lightsFrame", "rgb": [Int]()]); spin(0.4)
        check(e.lightsPic == nil && lastColor(1) == (c1 == "off" ? pal["white"] ?? 0 : max(1, v1)), "empty frame → normal LEDs right away")
        show((255, 0, 0)); e.lightsStopNow(); spin(0.15)
        check(e.lightsPic == nil && lastColor(1) == (c1 == "off" ? pal["white"] ?? 0 : max(1, v1)), "lightsStopNow (quit) → normal LEDs at once")
        // junk frames
        e.command(["cmd": "lightsFrame", "rgb": [1, 2, 3]]); e.command(["cmd": "lightsFrame", "rgb": "x"])
        check(e.lightsPic == nil, "wrong-size or junk frames are ignored")
        var nan = frame((255, 0, 0)).map { NSNumber(value: Double($0)) }; nan[0] = NSNumber(value: Double.nan)
        e.command(["cmd": "lightsFrame", "rgb": nan]); spin(0.1)
        check(e.lightsPic?.rgb.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 } == true, "NaN in a frame → 0, never junk MIDI")
        e.command(["cmd": "lightsFrame", "rgb": [Int]()])
        // LED test / Color check still win over a show
        e.command(["cmd": "lightsFrame", "rgb": frame((255, 0, 0))])
        e.command(["cmd": "ledShow", "device": "mf3d", "velocities": [Int](repeating: 7, count: 16), "bright": 100]); show((255, 0, 0))
        check(lastColor(2) == 7, "Color check wins over a running show")
        e.command(["cmd": "ledShowEnd"]); e.command(["cmd": "lightsFrame", "rgb": [Int]()]); spin(0.1)
        // settings + mode
        e.command(["cmd": "lightsSet", "patch": ["show": "beat", "speed": 1.5, "on": true, "evil": "x", "brightness": 400]])
        let l = e.cfg.root["lights"] as? JSON ?? [:]
        check(l["show"] as? String == "beat" && l["speed"] as? Double == 1.5 && l["on"] as? Bool == true && l["evil"] == nil && l["brightness"] as? Double == 100,
              "lightsSet saves clean settings in config.lights")
        check(((e.state()["config"] as? JSON)?["lights"] as? JSON)?["show"] as? String == "beat", "state.config.lights reaches the page")
        e.command(["cmd": "mode", "mode": "lights"])
        check((e.cfg.root["ui"] as? JSON)?["mode"] as? String == "lights", "mode lights is saved")
        e.command(["cmd": "mode", "mode": "nonsense"])
        check((e.cfg.root["ui"] as? JSON)?["mode"] as? String == "perform", "unknown mode → perform")
        // tilt → one event per tick, only on change
        cap.events.removeAll()
        e.tiltIn("mf3d", "x", 127, center: 64); e.tiltIn("mf3d", "y", 0, center: 64); spin(0.1)
        let t = cap.events.filter { $0["kind"] as? String == "tilt" }
        check(t.count == 1 && t.first?["x"] as? Double == 1 && t.first?["y"] as? Double == -1, "tilt CCs → one tilt event x 1, y -1")
        spin(0.15)
        check(cap.events.filter { $0["kind"] as? String == "tilt" }.count == 1, "no change → no more tilt events")
        check((e.state()["devices"] as? [JSON])?.first?["tilt"] as? Bool == false, "devices[].tilt = false for a device file without tilt")
        e.cfg.replaceRoot(Config.defaults()); e.ledSent.removeAll()
    }
}

import Foundation

// v0.9 Lights tab. The page runs the light show (ui/lights/) and sends ONE 4x4 colour picture per frame
// (`lightsFrame`). Here it is mapped onto every connected controller's LEDs through its own LED driver
// (mf3d colour + brightness, noteVelocity on/off colours). Bigger grids scale the 4x4 picture.
// Sound first: pads that are playing, queued, stopping, held or on in the DJ app keep their normal LED.
// The page sends ~30 frames a second; if frames stop for `lightsStale` s the normal LEDs come back by themselves.
extension Engine {
    static let lightsStale = 0.5

    /// Hue (degrees) of the palette names the app knows. Names a controller doesn't have are skipped.
    static let lightsHue: [String: Double] = [
        "red": 0, "orange": 28, "amber": 36, "gold": 46, "yellow": 56, "lime": 80, "green": 130, "mint": 155,
        "teal": 175, "cyan": 190, "sky": 205, "blue": 225, "indigo": 250, "purple": 270, "violet": 280,
        "magenta": 305, "pink": 330,
    ]

    /// The current picture (16 x rgb 0..1, row by row) if it is fresh, else nil.
    func lightsPicture(now: Date = Date()) -> [Double]? {
        guard let p = lightsPic, p.rgb.count == 48, now.timeIntervalSince(p.at) < Engine.lightsStale else { return nil }
        return p.rgb
    }

    /// Quit / stop: drop the show and repaint the normal LEDs right now (so the pads never freeze on a show frame).
    public func lightsStopNow() {
        guard lightsPic != nil else { return }
        lightsPic = nil; ledSent.removeAll(); updateLEDs()
    }

    /// Each tick: a show whose frames stopped (page closed, reloaded, crashed) is dropped and every LED repainted.
    func lightsExpire() {
        if lightsPic != nil, lightsPicture() == nil { lightsPic = nil; ledSent.removeAll() }
    }

    /// rgb of device slot i on a rows x cols grid, sampled from the 4x4 picture.
    static func lightsSample(_ pic: [Double], slot i: Int, rows: Int, cols: Int) -> (Double, Double, Double) {
        let r = min(3, (i / max(1, cols)) * 4 / max(1, rows)), c = min(3, (i % max(1, cols)) * 4 / max(1, cols))
        let k = (r * 4 + c) * 3
        return (pic[k], pic[k + 1], pic[k + 2])
    }

    /// rgb 0..1 → nearest palette colour name + level 0..1. Grey-ish = white. Dark = "off".
    static func lightsColor(_ c: (Double, Double, Double), palette: [String: Int]) -> (name: String, level: Double) {
        let r = max(0, min(1, c.0)), g = max(0, min(1, c.1)), b = max(0, min(1, c.2))
        let M = max(r, g, b), m = min(r, g, b)
        guard M >= 0.04 else { return ("off", 0) }
        let hued = palette.keys.filter { lightsHue[$0] != nil && (palette[$0] ?? 0) > 0 }
        if (1 - m / M < 0.3 && (palette["white"] ?? 0) > 0) || hued.isEmpty { return ((palette["white"] ?? 0) > 0 ? "white" : "off", M) }
        let d = M - m
        guard d > 1e-6 else { return (hued.sorted()[0], M) }   // grey, no white: a fixed colour (never a NaN hue)
        var h = M == r ? (g - b) / d : M == g ? (b - r) / d + 2 : (r - g) / d + 4
        h = (h * 60).truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
        let best = hued.min { a, z in
            let da = abs(h - lightsHue[a]!), dz = abs(h - lightsHue[z]!)
            let x = min(da, 360 - da), y = min(dz, 360 - dz)
            return x != y ? x < y : a < z   // ties: stable by name
        }!
        return (best, M)
    }

    /// The LED frame for one slot while a show runs. nil = keep the normal frame.
    func lightsFrame(_ p: Profile, slot i: Int, msg: Profile.Msg, pic: [Double], pal: [String: Int],
                     lv: (off: Int, dim: Int, bright: Int)) -> LedFrame {
        let col = Engine.lightsColor(Engine.lightsSample(pic, slot: i, rows: p.rows, cols: p.cols), palette: pal)
        let white = pal["white"] ?? 0
        if col.name == "off" { return LedFrame(msg: msg, vel: white, bri: lv.off, on: false) }
        let vel = max(1, pal[col.name] ?? white)
        let bri = lv.off + Int((Double(lv.bright - lv.off) * col.level).rounded())
        return LedFrame(msg: msg, vel: vel, bri: max(lv.off, bri), on: col.level >= 0.12 && bri > lv.off)
    }

    /// Sound first: these pads keep their normal LED while a show runs.
    func lightsBusy(_ key: String) -> Bool {
        audio.playing.contains(key) || audio.queued.contains(key) || audio.stopping[key] != nil || pressed.contains(key)
            || djToggled.contains(key) || djOn.contains(key) || latched.contains(key)
    }

    // MARK: tilt (devices with a `tilt` block)
    func tiltIn(_ d: String, _ axis: String, _ v: Int, center: Int) {
        let x = max(-1, min(1, Double(v - center) / Double(v >= center ? max(1, 127 - center) : max(1, center))))
        var t = tiltNow[d] ?? (0, 0)
        if axis == "x" { t.x = x } else { t.y = x }
        tiltNow[d] = t
    }

    /// At most one tilt event per device per tick (30 Hz), only on change.
    func tiltPush() {
        for (d, t) in tiltNow {
            if let s = tiltSent[d], abs(s.x - t.x) < 0.005, abs(s.y - t.y) < 0.005 { continue }
            guard let ui else { return }   // nothing to tell yet: send it once a page is there
            tiltSent[d] = t
            ui.event(["kind": "tilt", "device": d, "x": round3(t.x), "y": round3(t.y)])
        }
    }

    // MARK: commands
    func lightsCommand(_ cmd: String, _ m: JSON) -> Bool {
        switch cmd {
        case "lightsFrame":
            // rgb: 48 numbers 0-255 (16 pads x r,g,b, row by row). Empty = stop now (normal LEDs back).
            let raw = (m["rgb"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
            if raw.count == 48 {
                if lightsPic == nil { ledSent.removeAll() }
                lightsPic = (raw.map { max(0, min(255, $0.isFinite ? $0 : 0)) / 255 }, Date())
            } else if lightsPic != nil { lightsPic = nil; ledSent.removeAll() }
            return true
        case "lightsSet":
            guard let patch = m["patch"] as? JSON else { return true }
            var l = cfg.root["lights"] as? JSON ?? [:]
            for (k, v) in patch { if let ok = Engine.lightsClean(k, v) { l[k] = ok } }
            cfg.set("lights", l); dirty()
            return true
        default: return false
        }
    }

    /// Settings the Lights tab may save (anything else is dropped).
    static func lightsClean(_ k: String, _ v: Any) -> Any? {
        func isBool(_ v: Any) -> Bool { (v as? NSNumber).map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? false }
        func str(_ v: Any) -> String? { (v as? String).flatMap { $0.range(of: "^[a-z0-9-]{1,40}\\z", options: .regularExpression) != nil ? $0 : nil } }
        func num(_ v: Any, _ lo: Double, _ hi: Double) -> Double? {
            guard !isBool(v), let n = v as? NSNumber, n.doubleValue.isFinite else { return nil }
            return max(lo, min(hi, n.doubleValue)) }
        switch k {
        case "on", "startup", "follow", "keepPlaying": return isBool(v) ? v as? Bool : nil
        case "show", "startupShow", "palette": return str(v)
        case "speed": return num(v, 0.25, 3)
        case "brightness": return num(v, 5, 100)
        case "hue": return num(v, 0, 360)
        default: return nil
        }
    }
}

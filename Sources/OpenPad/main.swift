import AppKit
import AVFoundation
import WebKit
import OpenPadCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: Engine!
    var ui: WebUI!

    var sim: SimPort?

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        let snap = ProcessInfo.processInfo.environment["OPENPAD_SNAPSHOT"]
        if snap != nil {   // fake MF3D + temp config, so shots never touch the user's setup
            setenv("OPENPAD_SIM", "1", 1)
            let tmp = NSTemporaryDirectory() + "mf3d-snap-\(getpid())"
            try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true); setenv("OPENPAD_SUPPORT", tmp, 1)
            sim = SimPort()
        }
        engine = Engine()
        ui = WebUI(engine: engine)
        engine.ui = ui
        if let snap {
            if ProcessInfo.processInfo.environment["OPENPAD_SNAPSHOT_DJAY"] != nil { djaySnapshots(prefix: snap) } else { snapshots(prefix: snap) }
            return
        }
        ui.show()
    }

    /// Headless check of the REAL window (native engine state through the bridge): off-screen, silent, PNGs, quit.
    /// OPENPAD_SNAPSHOT=/tmp/mf3d/shot .build/release/MF3D
    private func snapshots(prefix: String) {
        engine.audio.engine.mainMixerNode.outputVolume = 0
        ui.window.setFrame(NSRect(x: -6000, y: -6000, width: 1440, height: 900), display: true)
        ui.window.orderFrontRegardless()
        let e = engine!, w = ui.web, sim = sim!
        let bass = Paths.resources.appendingPathComponent("samples/loop-bass.wav").path
        let keys = Paths.resources.appendingPathComponent("samples/loop-keys.wav").path
        func tap(_ b: Int, _ i: Int) { e.command(["cmd": "trigger", "bank": b, "pad": i, "down": true]); e.command(["cmd": "trigger", "bank": b, "pad": i, "down": false]) }
        func js(_ s: String) { w.evaluateJavaScript(s) }
        func reload(_ q: String) { let d = Paths.ui; w.loadFileURL(URL(string: "index.html\(q)", relativeTo: d)!.absoluteURL, allowingReadAccessTo: d) }
        let drums = Paths.resources.appendingPathComponent("samples/loop-drums.wav").path
        let inboxFiles = ["riser", "laser", "bell"].map { Paths.resources.appendingPathComponent("samples/\($0).wav").path } + [keys]
        let steps: [(String, Double, () -> Void)] = [
            ("0-setup", 2.3, { e.command(["cmd": "mode", "mode": "perform"]); e.command(["cmd": "bank", "bank": 2])
                e.command(["cmd": "loadToPad", "bank": 2, "pad": 1, "path": bass]); e.command(["cmd": "loadToPad", "bank": 2, "pad": 2, "path": keys])
                tap(2, 0); tap(2, 1); sim.sendToAppIn(.on(1, e.cfg.hwNote(2, 6), 127)) }),
            ("1-perform-bank2", 1.2, { tap(2, 2); tap(2, 1); js("document.querySelector('[data-mode-btn=\"perform\"]')?.click()") }),   // 2nd tap on pad 1 (bass) during its count-in = cancel the start
            ("2-perform-bank1", 0.6, { e.command(["cmd": "bank", "bank": 1]); tap(1, 0); tap(1, 10) }),
            ("3-load-mixer", 1.5, { e.command(["cmd": "bank", "bank": 2]); js("document.querySelector('[data-mode-btn=\"load\"]')?.click(); document.querySelector('.pad[data-i=\"0\"]')?.click()") }),
            // v0.5 loop editor: an edited loop pad in Load, then hold it (slice mode) in Load and Perform
            ("3b-load-edit", 2.5, { e.command(["cmd": "editSet", "bank": 2, "pad": 1, "patch": ["key": 3, "screw": 75, "chop": true, "slices": ["count": 8, "by": "grid"]]])
                js("document.querySelector('.pad[data-i=\"1\"]')?.click()") }),
            ("3b2-load-edit-tabs", 0.8, { js("const x=document.querySelector('.panel .ed-wave'); x && x.scrollIntoView({block:'start'})") }),
            ("3c-load-slicemode", 1.2, { e.command(["cmd": "trigger", "bank": 2, "pad": 1, "down": true]) }),
            ("3d-perform-slicemode", 1.0, { e.command(["cmd": "trigger", "bank": 2, "pad": 4, "down": true]); e.command(["cmd": "trigger", "bank": 2, "pad": 4, "down": false])
                js("document.querySelector('[data-mode-btn=\"perform\"]')?.click()") }),
            ("4-load-inbox", 2.0, { e.command(["cmd": "trigger", "bank": 2, "pad": 1, "down": false]); js("document.querySelector('[data-mode-btn=\"load\"]')?.click()")
                e.command(["cmd": "inboxAdd", "paths": inboxFiles]); js("document.querySelector('[data-libtab=\"Inbox\"]')?.click()") }),
            ("5-device-menu", 0.8, { js("document.querySelector('[data-libtab=\"All\"]')?.click(); document.querySelector('[data-devmenu-btn]')?.click()") }),
            ("6-color-check", 1.2, { js("document.querySelector('[data-devmenu-btn]')?.click(); window.OpenPadWizards.openColorCheck('mf3d')") }),
            ("7-learn", 1.5, { js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'})); window.OpenPadWizards.openLearn()") }),
            ("8-tempopad-grid", 2.0, { js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))"); e.command(["cmd": "learnStop"])
                e.command(["cmd": "addDevice", "profile": "synido-tempopad"]); e.command(["cmd": "device", "device": "synido-tempopad"])
                e.command(["cmd": "loadToPad", "device": "synido-tempopad", "bank": 1, "pad": 0, "path": drums]) }),
            ("9-unplugged", 1.5, { e.command(["cmd": "device", "device": "mf3d"]); sim.close() }),
        ]
        func run(_ k: Int) {
            guard k < steps.count else { NSApp.terminate(nil); return }
            steps[k].2()
            DispatchQueue.main.asyncAfter(deadline: .now() + steps[k].1) {
                guard k > 0 else { run(k + 1); return }
                // Off-screen windows don't tick CSS transitions, so shots froze mid-change (wrong bank tab lit). Snap them first.
                w.evaluateJavaScript("if(!document.getElementById('snapcss')){const s=document.createElement('style');s.id='snapcss';s.textContent='*{transition:none!important;animation-duration:0s!important;animation-delay:0s!important}';document.head.appendChild(s)}") { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                w.takeSnapshot(with: WKSnapshotConfiguration()) { img, err in
                    if let img, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t), let png = rep.representation(using: .png, properties: [:]) {
                        let f = "\(prefix)-\(steps[k].0).png"; try? png.write(to: URL(fileURLWithPath: f)); print("shot", f)
                    } else { print("shot FAILED", steps[k].0, err?.localizedDescription ?? "") }
                    run(k + 1)
                }
                } }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { run(0) }
    }
    /// v0.4: shots of the REAL window while tools/djay-replay.py plays the capture into OPENPAD_SNAPSHOT_PORT (default 39777).
    /// Each shot waits for a track position (bar, beat) on the live deck, so timing doesn't depend on when the replay started.
    private func djaySnapshots(prefix: String) {
        engine.audio.engine.mainMixerNode.outputVolume = 0
        ui.window.setFrame(NSRect(x: -6000, y: -6000, width: 1440, height: 900), display: true)
        ui.window.orderFrontRegardless()
        let e = engine!, w = ui.web
        let port = Int(ProcessInfo.processInfo.environment["OPENPAD_SNAPSHOT_PORT"] ?? "") ?? 39777
        func js(_ s: String) { w.evaluateJavaScript(s) }
        e.command(["cmd": "mode", "mode": "perform"])
        e.command(["cmd": "clockSet", "patch": ["oscPort": port, "dropFx": true]])
        e.command(["cmd": "clock", "source": "djay"])
        e.command(["cmd": "sectionAction", "section": "Drop", "pad": "mf3d/3-0"])
        // (name, live-deck track beat to wait for, action before the shot)
        let steps: [(String, Double, () -> Void)] = [
            ("10-djay-countdown", 14 * 4 + 0.3, {}),                                    // bar 15 beat 1: DROP in 2 bars
            ("11-djay-lastbar", 15 * 4 + 2.1, {}),                                      // bar 16 beat 3: last bar, rings at ¼ beat
            ("12-djay-sync", 15 * 4 + 3.0, { js("document.querySelector('[data-link]')?.click()") }),
            ("13-djay-drop-flash", 16 * 4 + 0.08, { js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))") }),
            ("14-djay-load", 17 * 4 + 2.0, { js("document.querySelector('[data-mode-btn=\"load\"]')?.click()") }),
        ]
        let t0 = Date()
        func run(_ k: Int) {
            guard k < steps.count else { NSApp.terminate(nil); return }
            guard let tb = e.djayTrackBeat, tb >= steps[k].1 - 0.25 else {
                if Date().timeIntervalSince(t0) > 90 { print("shot FAILED: no djay data on port \(port)"); NSApp.terminate(nil); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { run(k) }; return
            }
            steps[k].2()
            w.evaluateJavaScript("if(!document.getElementById('snapcss')){const s=document.createElement('style');s.id='snapcss';s.textContent='*{transition:none!important;animation-duration:0s!important;animation-delay:0s!important}';document.head.appendChild(s)}") { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    w.takeSnapshot(with: WKSnapshotConfiguration()) { img, err in
                        if let img, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t), let png = rep.representation(using: .png, properties: [:]) {
                            let f = "\(prefix)-\(steps[k].0).png"; try? png.write(to: URL(fileURLWithPath: f)); print("shot", f)
                        } else { print("shot FAILED", steps[k].0, err?.localizedDescription ?? "") }
                        run(k + 1)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { run(0) }
    }
    func applicationWillTerminate(_ n: Notification) { engine?.stopAll(); engine?.lightsStopNow(); engine?.cfg.saveNow(); usleep(60_000); log("quit") }   // usleep: let the LED repaint leave
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    /// About window: version, license, and the builder credit (name + GitHub link only).
    @objc func showAbout() {
        let c = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]
        c.append(NSAttributedString(string: "Free, open-source sample and loop launcher for any MIDI pad controller.\n\nBuilt by ", attributes: body))
        var link = body; link[.link] = URL(string: AboutInfo.builderURL)!
        c.append(NSAttributedString(string: AboutInfo.builder, attributes: link))
        c.append(NSAttributedString(string: "\n\n", attributes: body))
        var repo = body; repo[.link] = URL(string: AboutInfo.repoURL)!
        c.append(NSAttributedString(string: "Source code on GitHub", attributes: repo))
        c.append(NSAttributedString(string: " · GPL-3.0-or-later", attributes: body))
        let p = NSMutableParagraphStyle(); p.alignment = .center
        c.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: c.length))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "OpenPad", .applicationVersion: AboutInfo.version, .version: "build \(AboutInfo.build)",
            .credits: c, NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): AboutInfo.copyright])
    }

    private func buildMenu() {
        let main = NSMenu()
        let app = NSMenuItem(); app.submenu = NSMenu()
        let about = NSMenuItem(title: "About OpenPad", action: #selector(showAbout), keyEquivalent: ""); about.target = self
        app.submenu?.addItem(about)
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenuItem(); edit.submenu = NSMenu(title: "Edit")
        for (t, s, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: t, action: Selector(s), keyEquivalent: k)
        }
        let win = NSMenuItem(); win.submenu = NSMenu(title: "Window")
        win.submenu?.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        [app, edit, win].forEach(main.addItem)
        NSApp.mainMenu = main
    }
}

if ProcessInfo.processInfo.environment["OPENPAD_SMOKE"] != nil {
    exit(Smoke.run())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(ProcessInfo.processInfo.environment["OPENPAD_SNAPSHOT"] != nil ? .accessory : .regular)
app.run()

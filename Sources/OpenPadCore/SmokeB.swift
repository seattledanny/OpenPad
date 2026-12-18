import Foundation

// Self-checks for inbox, loop length detection, stand-in loops. Called from Smoke.run().
extension Smoke {
    /// Captures what the engine sends to the page (library + events).
    final class FakeView: EngineView {
        var lib: JSON = [:], events: [JSON] = []
        func update(_ state: JSON) {}
        func live(_ live: JSON) {}
        func library(_ lib: JSON) { self.lib = lib }
        func event(_ ev: JSON) { events.append(ev) }
        func chooseFile(_ done: @escaping (String?) -> Void) { done(nil) }
        func chooseFolder(_ done: @escaping (String?) -> Void) { done(nil) }
        var toasts: [String] { events.filter { $0["kind"] as? String == "toast" }.compactMap { $0["text"] as? String } }
        var inbox: [JSON] { lib["inbox"] as? [JSON] ?? [] }
    }

    /// 16-bit mono WAV of clicks: `beats` beats at `bpm`, accent on every 4th beat.
    static func writeClicks(_ path: String, bpm: Double, beats: Int, sr: Int = 44100) {
        let n = Int(Double(beats) * 60 / bpm * Double(sr)); var x = [Int16](repeating: 0, count: n)
        for b in 0..<beats {
            let at = Int(Double(b) * 60 / bpm * Double(sr)), g = b % 4 == 0 ? 0.9 : 0.5, f = b % 4 == 0 ? 1500.0 : 1000.0
            for i in 0..<Int(0.04 * Double(sr)) where at + i < n {
                let t = Double(i) / Double(sr); x[at + i] = Int16(32767 * g * sin(2 * .pi * f * t) * exp(-t * 90))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(sr)); u32(UInt32(sr * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 2))
        x.withUnsafeBytes { d.append(contentsOf: $0) }
        FileManager.default.createFile(atPath: path, contents: d)
    }

    static func runLaneB(_ e: Engine) {
        let fm = FileManager.default
        let tmp = Paths.support.appendingPathComponent("laneB").path
        try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        func r1(_ x: Double?) -> String { x.map { String(format: "%.2f", $0) } ?? "-" }

        // 1. tempo from the audio on the stand-in loops
        let samples = Paths.resources.appendingPathComponent("samples")
        for name in ["loop-drums", "loop-bass", "loop-keys"] {
            let u = samples.appendingPathComponent("\(name).wav")
            let t0 = Date(), a = Analysis.detect(u), ms = Int(Date().timeIntervalSince(t0) * 1000)
            check(a.map { abs($0.bpm - 120) < 1.5 } ?? false, "tempo: \(name) audio = \(r1(a?.bpm)) BPM (want 120, conf \(r1(a?.conf)), \(ms) ms)")
            let it = Library.resolved(u, analyse: true)
            check(it?.bpm == 120 && it?.bars == 4 && it?.bpmFrom == "audio" && it?.wholeBars == true,
                  "loop length: \(name) = \(r1(it?.bpm)) BPM, \(it?.bars ?? 0) bars from \(it?.bpmFrom ?? "-"), whole \(it?.wholeBars ?? false)")
        }
        // the library scan's second pass carries the audio result
        var drumsItem: Library.Item?
        for _ in 0..<80 { spin(0.1); drumsItem = e.library.items.first { $0.file == "loop-drums.wav" }; if drumsItem?.bpmFrom == "audio" { break } }
        check(drumsItem?.bpmFrom == "audio" && drumsItem?.bars == 4, "library scan: loop-drums = 4 bars from audio (\(drumsItem?.barsFrom ?? "-"))")
        let dj = drumsItem?.json ?? [:]
        check(dj["bpmFrom"] != nil && dj["barsFrom"] != nil && dj["wholeBars"] as? Bool == true && dj["conf"] != nil, "library item JSON has bpmFrom / barsFrom / wholeBars / conf")

        // 2. synthetic click files: 96 BPM 2 bars, odd length
        let click = tmp + "/click loop.wav", odd = tmp + "/odd loop.wav", c120 = tmp + "/plain hit.wav"
        writeClicks(click, bpm: 96, beats: 8)       // 5.0 s = 2 bars at 96
        writeClicks(odd, bpm: 96, beats: 10)        // 6.25 s = 2.5 bars
        writeClicks(c120, bpm: 120, beats: 8)       // 4.0 s, named like a sound
        let ci = Library.resolved(URL(fileURLWithPath: click), analyse: true)
        check(ci.map { abs(($0.bpm ?? 0) - 96) < 0.5 } == true && ci?.bars == 2 && ci?.wholeBars == true,
              "click file 96 BPM 2 bars → \(r1(ci?.bpm)) BPM, \(ci?.bars ?? 0) bars (conf \(r1(ci?.conf)))")
        let oi = Library.resolved(URL(fileURLWithPath: odd), analyse: true)
        check(oi.map { abs(($0.bpm ?? 0) - 96) < 1.5 } == true && oi?.wholeBars == false, "odd-length file (2.5 bars) → wholeBars false (\(r1(oi?.bpm)) BPM, \(oi?.bars ?? 0) bars)")
        check(Library.fold(61.8, 124) && !Library.fold(100, 124) && Library.gridBpm(118.5, dur: 8) == 120, "fold to name BPM (x2) + snap to whole bars")
        check(Analysis.detect(Paths.resources.appendingPathComponent("samples/laser.wav")) == nil, "short one-shot: no tempo")
        LoopMeta.shared.saveNow()
        check(fm.fileExists(atPath: Paths.support.appendingPathComponent("library-meta.json").path), "library-meta.json in Support (temp: \(Paths.support.path.hasPrefix(NSTemporaryDirectory())))")

        // 3. Inbox
        let view = FakeView(); let oldUI = e.ui; e.ui = view
        defer { e.ui = oldUI }
        e.command(["cmd": "inboxClear"])
        let src = Inbox.real(tmp) + "/Dropped", lib = Inbox.real(tmp) + "/Library"
        try? fm.createDirectory(atPath: src + "/sub/deeper/too deep", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: lib, withIntermediateDirectories: true)
        try? fm.copyItem(atPath: samples.appendingPathComponent("loop-bass.wav").path, toPath: src + "/groove_a.wav")
        try? fm.copyItem(atPath: click, toPath: src + "/sub/click 96.wav")
        try? fm.copyItem(atPath: c120, toPath: src + "/sub/deeper/hits.wav")
        try? fm.copyItem(atPath: c120, toPath: src + "/sub/deeper/too deep/skip.wav")
        fm.createFile(atPath: src + "/notes.txt", contents: Data("x".utf8))
        e.command(["cmd": "inboxAdd", "paths": [src], "toast": true])
        check(view.inbox.count == 3, "inboxAdd folder: 3 audio files, 2 subfolders deep, no .txt (\(view.inbox.count))")
        check(view.toasts.last == "Added 3 to the Inbox", "drop toast: \(view.toasts.last ?? "-")")
        e.command(["cmd": "inboxAdd", "paths": [src + "/groove_a.wav"]])
        check(view.inbox.count == 3, "inboxAdd: same file twice is listed once")
        var analysed = false
        for _ in 0..<60 where !analysed { spin(0.1); analysed = view.inbox.allSatisfy { $0["analysed"] as? Bool == true } }
        check(analysed, "inbox items analysed off the main thread")
        func row(_ file: String) -> JSON? { view.inbox.first { ($0["path"] as? String)?.hasSuffix(file) == true } }
        let g = row("groove_a.wav"), c = row("click 96.wav"), h = row("hits.wav")
        check(g?["kind"] as? String == "loop" && g?["bars"] as? Int == 4 && g?["bpm"] as? Double == 120 && g?["status"] as? String == "new",
              "inbox row: groove_a = loop, 120 BPM, 4 bars (auto loop by audio), status new (\(g?["kind"] ?? "-"), \(g?["bpm"] ?? "-"), \(g?["bars"] ?? "-"))")
        check(c?["bpm"] as? Double == 96 && c?["bars"] as? Int == 2 && c?["bpmFrom"] as? String == "audio", "inbox row: click 96 = 96 BPM, 2 bars from audio (\(c?["bpm"] ?? "-"), \(c?["bars"] ?? "-"))")
        check((h?["peaks"] as? [Double])?.count == 32 && h?["dur"] as? Double == 4, "inbox row has waveform + length")
        check(fm.fileExists(atPath: Paths.support.appendingPathComponent("inbox.json").path), "inbox.json saved in Support")

        let gid = g?["id"] as? String ?? "", cid = c?["id"] as? String ?? "", hid = h?["id"] as? String ?? ""
        e.command(["cmd": "inboxRename", "id": gid, "name": "Fat: Groove/1"])
        check(row("groove_a.wav")?["name"] as? String == "Fat- Groove-1", "inboxRename (file-safe name): \(row("groove_a.wav")?["name"] ?? "-")")
        e.command(["cmd": "inboxRename", "id": gid, "name": "Fat Groove"])
        e.command(["cmd": "inboxSetKind", "id": hid, "kind": "sound"])
        check(row("hits.wav")?["kind"] as? String == "sound", "inboxSetKind: hits → sound")

        // assign: copies into the (temp) library folder, never overwrites, loads the pad
        let oldLib = e.cfg.root["library"]
        e.cfg.set("library", ["folder": lib])
        fm.createFile(atPath: lib + "/Fat Groove.wav", contents: Data("not mine to overwrite".utf8))
        e.command(["cmd": "inboxAssign", "id": gid, "bank": 4, "pad": 15])
        let copy = lib + "/Fat Groove 2.wav"
        check(fm.fileExists(atPath: copy), "inboxAssign copies into the library folder as \"Fat Groove 2.wav\" (no overwrite)")
        check((try? String(contentsOfFile: lib + "/Fat Groove.wav", encoding: .utf8)) == "not mine to overwrite", "existing \"Fat Groove.wav\" untouched")
        check(fm.fileExists(atPath: src + "/groove_a.wav"), "original file still there (never moved / deleted)")
        let p = e.cfg.pad(4, 15, device: "mf3d")
        check(p["file"] as? String == copy && p["loopBars"] as? Int == 4 && p["play"] as? String == "Toggle", "assign loads the copy on the pad (loop, 4 bars)")
        check(row("groove_a.wav")?["status"] as? String == "assigned" && row("groove_a.wav")?["copy"] as? String == copy, "inbox row → assigned")
        e.command(["cmd": "inboxAssign", "id": gid, "bank": 4, "pad": 14])
        check(!fm.fileExists(atPath: lib + "/Fat Groove 3.wav") && e.cfg.pad(4, 14, device: "mf3d")["file"] as? String == copy, "assign again reuses the copy")

        // user fix wins (bars)
        e.command(["cmd": "setBars", "path": copy, "bars": 8])
        let fixed = e.library.item(path: copy)
        check(fixed?.bars == 8 && fixed?.barsFrom == "user" && fixed?.bpmFrom == "user" && fixed?.bpm == 240, "setBars 8: user fix wins (bars 8, tempo follows = \(r1(fixed?.bpm)))")
        e.loadToPad(4, 13, copy, device: "mf3d")
        check(e.cfg.pad(4, 13, device: "mf3d")["loopBars"] as? Int == 8, "loadToPad uses the user's bars")
        e.command(["cmd": "setBars", "path": copy, "bars": NSNull()])
        check(e.library.item(path: copy)?.bars == 4 && e.library.item(path: copy)?.barsFrom == "audio", "clear the fix → back to audio (4 bars)")
        e.command(["cmd": "setBpm", "id": cid, "bpm": 192])
        check(row("click 96.wav")?["bpm"] as? Double == 192 && row("click 96.wav")?["bars"] as? Int == 4 && row("click 96.wav")?["bpmFrom"] as? String == "user", "setBpm on an inbox row: 192 → 4 bars")

        // import all
        e.command(["cmd": "inboxImportAll"])
        for _ in 0..<60 where !view.inbox.isEmpty { spin(0.1) }
        check(view.inbox.isEmpty, "inboxImportAll empties the inbox")
        check(fm.fileExists(atPath: lib + "/Click 96.wav") && fm.fileExists(atPath: lib + "/Hits.wav"), "inboxImportAll copied the new files into the library")
        check(fm.fileExists(atPath: src + "/sub/click 96.wav") && fm.fileExists(atPath: src + "/sub/deeper/hits.wav"), "originals untouched after import")
        check(LoopMeta.shared.fix(lib + "/Click 96.wav").bpm == 192, "fixes carried to the copy")
        var scanned = false
        for _ in 0..<60 where !scanned { spin(0.1); scanned = e.library.items.contains { $0.path == lib + "/Hits.wav" } }
        check(scanned && !e.library.fallback, "library rescans the folder with the new files")
        check(e.library.items.first { $0.path == lib + "/Hits.wav" }?.kind == "sound", "imported kind kept (Hits = sound)")

        e.command(["cmd": "inboxAdd", "paths": [src + "/groove_a.wav"]]); check(view.inbox.count == 1, "add one back")
        e.command(["cmd": "inboxRemove", "id": view.inbox.first?["id"] as? String ?? ""])
        check(view.inbox.isEmpty && fm.fileExists(atPath: src + "/groove_a.wav"), "inboxRemove: off the list, file stays")
        check(!lib.hasPrefix(fm.homeDirectoryForCurrentUser.appendingPathComponent("Music").path), "tests never write into ~/Music")
        e.cfg.set("library", oldLib ?? [:]); e.command(["cmd": "inboxClear"])
        runLaneBStop(e)
    }

    /// v0.3 §8: Audio.stop(key, atMicros:) / cancelStop / stopping.
    static func runLaneBStop(_ e: Engine) {
        let a = e.audio, link = e.link
        let samples = Paths.resources.appendingPathComponent("samples")
        let drums = samples.appendingPathComponent("loop-drums.wav"), riser = samples.appendingPathComponent("riser.wav")
        func nowUs() -> Int64 { LinkClock.micros(fromHost: mach_absolute_time()) }
        func waitUntil(_ us: Int64) { let s = Double(us - nowUs()) / 1_000_000; if s > 0 { spin(s) } }
        link.enabled = true; link.setTempo(120); spin(0.2)
        let k = "stoptest-loop"
        a.startLoop(k, url: drums, beats: 16, volume: 0.3)
        for _ in 0..<60 where !(a.playing.contains(k) && !a.queued.contains(k)) { spin(0.1) }
        check(a.playing.contains(k) && !a.queued.contains(k), "stop test: loop playing")

        // 1. stop on the next bar: still playing just before, gone just after, last segment ends on the line
        var bar = link.nextBoundary(every: 4, lead: 0.5)
        a.stop(k, atMicros: bar.micros)
        check(a.stopping[k] == bar.micros && a.playing.contains(k), "stop(atMicros:) queues the stop (stopping[key] = bar µs), keeps playing")
        // Keep the final piece the moment it exists (it is cleared once the line passes). Judge "still playing" only if we really are
        // before the bar: a busy main thread can wake us after the line, and then the loop has (correctly) stopped already.
        var fin = a.stopFinal[k]; var sr = a.players[k]?.outputFormat(forBus: 0).sampleRate ?? 44100
        while nowUs() < bar.micros - 40_000 && fin == nil { spin(0.005); fin = a.stopFinal[k]; sr = a.players[k]?.outputFormat(forBus: 0).sampleRate ?? sr }
        let endUs = fin.map { $0.t0 + Int64(Double($0.frames) / sr * 1_000_000) } ?? 0
        waitUntil(bar.micros - 40_000)
        let early = nowUs() < bar.micros - 5_000
        check(!early || a.playing.contains(k), "still playing just before the bar\(early ? "" : " (checked after the line: skipped)")")
        check(fin != nil && abs(endUs - bar.micros) <= 100, "last segment ends on the bar (off by \(endUs - bar.micros) µs)")
        waitUntil(bar.micros + 120_000)
        check(!a.playing.contains(k) && a.stopping[k] == nil, "stopped at the bar, stopping cleared")

        // 2. cancel: queued stop, cancelStop → keeps playing past the line
        a.startLoop(k, url: drums, beats: 16, volume: 0.3)
        for _ in 0..<60 where !(a.playing.contains(k) && !a.queued.contains(k)) { spin(0.1) }
        bar = link.nextBoundary(every: 4, lead: 0.6)
        a.stop(k, atMicros: bar.micros); spin(0.1)
        check(a.cancelStop(k) && a.stopping[k] == nil, "cancelStop: stop dropped")
        check(!a.cancelStop(k), "cancelStop with nothing queued = false")
        waitUntil(bar.micros + 200_000)
        check(a.playing.contains(k), "cancelled: still playing after the bar")
        a.stop(k)

        // 3. one-shot (Toggle sound): stops on the line, well before its natural end
        let o = "stoptest-shot"
        a.play(o, url: riser, volume: 0.2, at: nil); spin(0.3)
        let line = nowUs() + 700_000
        a.stop(o, atMicros: line)
        while nowUs() < line - 30_000 && a.stopFinal[o] == nil { spin(0.005) }
        check(a.playing.contains(o) && a.stopFinal[o] != nil, "one-shot plays until the line (last segment scheduled)")
        waitUntil(line + 120_000)
        check(!a.playing.contains(o), "one-shot stopped on the line (riser is 4 s)")

        // 4. stale guard: a new start cancels the old scheduled stop
        a.play(o, url: riser, volume: 0.2, at: nil); spin(0.1)
        let line2 = nowUs() + 500_000
        a.stop(o, atMicros: line2); spin(0.05)
        a.play(o, url: riser, volume: 0.2, at: nil)
        check(a.stopping[o] == nil, "restart clears the queued stop")
        waitUntil(line2 + 200_000)
        check(a.playing.contains(o), "old stop timer doesn't kill the restarted sound (gen guard)")
        a.stop(o)

        // 5. a line in the past = stop now; a stop on a queued (not started) loop = stop now
        a.play(o, url: riser, volume: 0.2, at: nil); spin(0.1)
        a.stop(o, atMicros: nowUs() - 1000)
        check(!a.playing.contains(o) && a.stopping[o] == nil, "stop time already past → stops now")
        a.startLoop(k, url: drums, beats: 16, volume: 0.3)
        a.stop(k, atMicros: nowUs() + 3_000_000)
        check(!a.queued.contains(k) && !a.playing.contains(k), "stop on a loop still waiting to start → cancelled now")
        a.stopAll()
        check(a.stopping.isEmpty, "stopAll clears stopping")
    }
}

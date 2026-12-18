import Foundation
import CryptoKit
import AVFoundation

// LEAD (v0.5) checks: the original file is never changed, Screw stays in sync, Reset = exactly the pad from before.
extension Smoke {
    static func fileStamp(_ path: String) -> String {
        let d = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        let mt = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() + "/\(d.count)/\(mt)"
    }
    static func folderList(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }

    static func runLeadEdit(_ e: Engine) {
        let saved = e.cfg.root
        guard let src = e.cfg.fileURL("samples/loop-drums.wav") else { check(false, "v0.5: test loop missing"); return }
        // Own copies in their own folder: we watch the folder for any new file too.
        let dir = NSTemporaryDirectory() + "mf3d-edit-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let loopPath = dir + "/edit-loop.wav", shotPath = dir + "/edit-shot.wav"
        try? FileManager.default.copyItem(atPath: src.path, toPath: loopPath)
        try? FileManager.default.copyItem(atPath: src.path, toPath: shotPath)
        let before = [loopPath, shotPath].map(fileStamp), listBefore = folderList(dir)

        let lb = 3, lp = 4, sp = 5
        e.command(["cmd": "loadToPad", "bank": lb, "pad": lp, "path": loopPath]); spin(0.3)
        e.command(["cmd": "loadToPad", "bank": lb, "pad": sp, "path": shotPath])
        e.command(["cmd": "setPad", "bank": lb, "pad": sp, "patch": ["loopBars": 0, "play": "One-shot", "startOn": "Now"]]); spin(0.3)
        let padBefore = e.cfg.pad(lb, lp)
        check(padBefore["loopBars"] as? Int == 4 && padBefore["edit"] == nil, "v0.5: loop pad loaded, no edit yet")

        // editSet: values clamp, only non-defaults are kept, slices merge
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["key": 30, "gain": -3, "reverse": true]]); spin(0.1)
        var ed = e.cfg.pad(lb, lp)["edit"] as? JSON ?? [:]
        check(ed["key"] as? Int == 12 && (ed["gain"] as? NSNumber)?.doubleValue == -3 && ed["reverse"] as? Bool == true && ed["screw"] == nil,
              "v0.5: editSet clamps key 30 → 12, keeps only non-defaults (\(ed.keys.sorted()))")
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["key": NSNull(), "slices": ["count": 8, "by": "grid"]]]); spin(0.1)
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["slices": ["mode": "gate"]]]); spin(0.1)
        ed = e.cfg.pad(lb, lp)["edit"] as? JSON ?? [:]
        let sl = ed["slices"] as? JSON ?? [:]
        check(ed["key"] == nil && sl["count"] as? Int == 8 && sl["mode"] as? String == "gate", "v0.5: null removes a key; slices merge key by key")

        // Screw it + play: Screw = half-time lock (2× beats, anchor on a bar, buffer exactly 2× bars at the tempo)
        e.command(["cmd": "editReset", "bank": lb, "pad": lp]); spin(0.1)
        e.command(["cmd": "screwIt", "bank": lb, "pad": lp]); spin(0.1)
        ed = e.cfg.pad(lb, lp)["edit"] as? JSON ?? [:]
        check(ed["screw"] as? Int == 75 && ed["chop"] as? Bool == true, "v0.5: Screw it = 75 % + chop on")
        let key = Config.key("mf3d", lb, lp)
        e.link.setTempo(120); spin(0.3)
        e.command(["cmd": "trigger", "bank": lb, "pad": lp, "down": true]); e.command(["cmd": "trigger", "bank": lb, "pad": lp, "down": false])
        var started = false
        for _ in 0..<80 where !started { spin(0.1); started = e.audio.playing.contains(key) && !e.audio.queued.contains(key) }
        let q = e.cfg.quantum, sr = e.audio.engine.outputNode.outputFormat(forBus: 0).sampleRate
        let a = e.audio.anchorBeat[key] ?? -1
        check(started && abs(a / q - (a / q).rounded()) < 1e-6, "v0.5 Screw: loop started on a bar (anchor beat \(a))")
        check(e.audio.loopLength(key) == 2 * 4 * q, "v0.5 Screw: one pass = 8 bars on the clock (\(e.audio.loopLength(key) ?? -1) beats)")
        func wantFrames(_ bpm: Double, _ beats: Double, _ fileSr: Double) -> Int { Int((beats * 60 / bpm * fileSr).rounded()) }
        let fileSr = (try? AVAudioFile(forReading: URL(fileURLWithPath: loopPath)))?.processingFormat.sampleRate ?? sr
        check(e.audio.currentFrames(key) == wantFrames(e.link.bpm, 32, fileSr), "v0.5 Screw: buffer = 32 beats at \(e.link.bpm) BPM exactly (\(e.audio.currentFrames(key) ?? -1))")
        // tempo move: re-render at the new tempo, still 2×, anchor kept, buffer exact
        e.link.setTempo(126)
        var moved = false
        for _ in 0..<80 where !moved { spin(0.1); moved = e.audio.currentFrames(key) == wantFrames(126, 32, fileSr) }
        check(moved && e.audio.anchorBeat[key] == a && e.audio.loopLength(key) == 32, "v0.5 Screw: tempo 126 → re-rendered 32 beats exactly, same anchor (in sync)")
        if let ph = e.audio.loopPhase(key, beatNow: e.link.beatNow()) {
            let barsIn = (ph.p * 32 / q)
            check(ph.p >= 0 && ph.p < 1 && barsIn < 8, "v0.5 Screw: loop phase from the clock (\(String(format: "%.2f", barsIn)) bars into the 8)")
        } else { check(false, "v0.5 Screw: loop phase readable") }
        // Screw off while playing: next bar back to 16 beats, same anchor
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["screw": NSNull(), "chop": NSNull()]])
        var back = false
        for _ in 0..<80 where !back { spin(0.1); back = e.audio.loopLength(key) == 16 && e.audio.currentFrames(key) == wantFrames(126, 16, fileSr) }
        check(back && e.audio.anchorBeat[key] == a, "v0.5: Screw off while playing → 4 bars again at the next bar, same anchor")
        // an edit made while the loop's first pass is still rendering is not lost
        e.audio.stop(key); spin(0.1)
        e.command(["cmd": "trigger", "bank": lb, "pad": lp, "down": true]); e.command(["cmd": "trigger", "bank": lb, "pad": lp, "down": false])
        let wasQueued = e.audio.queued.contains(key)
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["screw": 70]])
        var took = false
        for _ in 0..<100 where !took { spin(0.1); took = e.audio.loopLength(key) == 32 && e.audio.loopEdit(key)?.screw == 70 }
        check(wasQueued && took, "v0.5: edit during the first render is applied (Screw 70 → 8 bars)")
        e.command(["cmd": "editSet", "bank": lb, "pad": lp, "patch": ["screw": NSNull()]])
        e.audio.stop(key); e.link.setTempo(120); spin(0.2)

        // one-shot with edits plays its render (key +7, reverse, fade)
        e.command(["cmd": "editSet", "bank": lb, "pad": sp, "patch": ["key": 7, "reverse": true, "fadeOut": 200]]); spin(0.6)
        e.command(["cmd": "trigger", "bank": lb, "pad": sp, "down": true]); e.command(["cmd": "trigger", "bank": lb, "pad": sp, "down": false]); spin(0.2)
        check(e.audio.playing.contains(Config.key("mf3d", lb, sp)), "v0.5: edited one-shot plays")
        e.audio.stopAll()
        e.command(["cmd": "editInfo", "bank": lb, "pad": lp]); spin(0.5)

        // Reset = the pad exactly as before
        e.command(["cmd": "editReset", "bank": lb, "pad": lp]); e.command(["cmd": "editReset", "bank": lb, "pad": sp]); spin(0.1)
        let ja = try? JSONSerialization.data(withJSONObject: padBefore, options: .sortedKeys), jb = try? JSONSerialization.data(withJSONObject: e.cfg.pad(lb, lp), options: .sortedKeys)
        check(ja != nil && ja == jb, "v0.5: Reset to original = the pad byte-for-byte as before the edits")

        // THE ORIGINAL FILE IS NEVER CHANGED (and nothing new was written next to it)
        e.cfg.saveNow(); spin(0.3)
        let after = [loopPath, shotPath].map(fileStamp)
        check(after == before, "v0.5: original files unchanged after edits, renders, Screw, play, reset (SHA-256 + size + mtime)")
        check(folderList(dir) == listBefore, "v0.5: no new files written next to the originals (\(folderList(dir)))")
        e.cfg.replaceRoot(saved); e.audio.stopAll(); spin(0.1)
    }
}

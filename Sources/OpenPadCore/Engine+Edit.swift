import Foundation
import AVFoundation

// v0.5: the loop editor's commands.
// Every edit is a setting on the pad (`pad.edit`); the audio file is never written. Reset = delete `pad.edit`.
extension Engine {
    func padEdit(_ p: JSON) -> PadEdit { PadEdit(json: p["edit"] as? JSON) }

    /// Edited one-shots render in the background after the files load, so the first press never waits on a render.
    func warmEditedOneShots() {
        for (_, _, _, p) in allPads() where p["type"] as? String == "sound" && (p["loopBars"] as? Int ?? 0) == 0 && p["edit"] != nil {
            if let u = cfg.fileURL(p["file"] as? String ?? "") { audio.warmOneShot(u, padEdit(p)) }
        }
    }

    /// Tempo settled (1 s with no move): slice sources re-render at the new tempo, off main.
    func tempoSettleForSlices() {
        sliceSettle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.sliceSettle = nil; self?.sliceWarmAll() }
        sliceSettle = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// Beats a loop pad covers on the clock before Screw: its bars minus the trims (UI snaps trims to beats, so this is whole).
    func keptBeats(_ p: JSON) -> Double {
        let bars = Double(max(1, p["loopBars"] as? Int ?? 1)), e = padEdit(p)
        return max(1, ((e.trimEnd - e.trimStart) * bars * cfg.quantum).rounded())
    }

    /// The live djay deck's key (djay numbering 0...23), if djay is sending.
    var deckKey: (deck: Int, key: Int)? {
        guard link.djay.active, let l = link.djay.liveDeck, let k = link.djay.deck(l), k.loaded else { return nil }
        let n = k.key >= 0 ? k.key : k.songKey
        return (0...23).contains(n) ? (l, n) : nil
    }
    var deckKeyJSON: Any {
        guard let d = deckKey else { return NSNull() }
        return ["deck": d.deck, "n": d.key, "name": Keys.name(d.key) ?? "", "camelot": Keys.camelot(d.key) ?? ""] as JSON
    }

    /// A pad's own key: user's fix > audio > file name (library resolve).
    func padKey(_ p: JSON) -> (n: Int, from: String?)? {
        guard let f = p["file"] as? String, let u = cfg.fileURL(f), let it = library.item(path: u.path), let k = it.key else { return nil }
        return (k, it.keyFrom)
    }

    func editCommand(_ cmd: String, _ m: JSON, _ dev: String) -> Bool {
        guard ["editSet", "editReset", "screwIt", "matchKey", "editInfo", "setKey"].contains(cmd) else { return false }
        let b = m["bank"] as? Int ?? viewBank(dev), i = m["pad"] as? Int ?? -1
        let p = cfg.pad(b, i, device: dev)
        if cmd == "setKey" {
            // the pad's own file wins (the page may send a relative path like samples/x.wav); else the path as a real file path
            let padFile = i >= 0 ? (p["file"] as? String).flatMap(cfg.fileURL)?.path : nil
            guard let path = padFile ?? (m["path"] as? String).flatMap(cfg.fileURL)?.path else { return true }
            let k = (m["key"] as? NSNumber)?.intValue                 // null = clear the fix; out of range = ignored
            if let k, !(0...23).contains(k) { log("ui: setKey \(k) out of range, ignored"); return true }
            LoopMeta.shared.setFix(path, key: .some(k))
            reresolve(path)
            if i >= 0 { sendEditInfo(dev, b, i) }
            return true
        }
        guard i >= 0, b >= 1, b <= cfg.banks(dev).count else { log("ui: \(cmd) without a valid bank/pad, ignored"); return true }
        guard p["type"] as? String == "sound" else { toast("Edit works on sound pads"); return true }
        switch cmd {
        case "editSet": setEdit(dev, b, i, patch: m["patch"] as? JSON ?? [:])
        case "editReset":
            cfg.setPad(b, i, ["edit": NSNull()], device: dev); applyEdit(dev, b, i); toast("Back to the original")
        case "screwIt": setEdit(dev, b, i, patch: ["screw": 75, "chop": true, "chopPattern": "stutter"]); toast("Screwed: 75 % + chop")
        case "matchKey":
            guard let dk = deckKey else { toast("Match key needs djay playing a track (OSC on)"); return true }
            guard let own = padKey(p) else { toast("This loop has no key yet: set it in the editor"); return true }
            let s = Keys.matchSemis(from: own.n, to: dk.key)
            setEdit(dev, b, i, patch: ["key": s])
            toast("Key \(Keys.label(own.n)) → \(Keys.label(Keys.transpose(own.n, s))) (deck \(dk.deck): \(Keys.label(dk.key)))")
        case "editInfo": sendEditInfo(dev, b, i)
        default: break
        }
        return true
    }

    /// Merge a patch into pad.edit (null removes a key; `slices` merges key by key, null removes slicing), keep only non-defaults.
    func setEdit(_ dev: String, _ b: Int, _ i: Int, patch: JSON) {
        let p = cfg.pad(b, i, device: dev)
        var raw = p["edit"] as? JSON ?? [:]
        for (k, v) in patch where k != "slices" { if v is NSNull { raw.removeValue(forKey: k) } else { raw[k] = v } }
        var out = PadEdit(json: raw).json
        var sl = raw["slices"] as? JSON ?? [:]
        if let ps = patch["slices"] { if ps is NSNull { sl = [:] } else if let ps = ps as? JSON { for (k, v) in ps { if v is NSNull { sl.removeValue(forKey: k) } else { sl[k] = v } } } }
        let ss = SliceSet(json: sl)
        if ss.on { out["slices"] = ss.json }   // validated (bad marks / counts dropped)
        cfg.setPad(b, i, ["edit": out.isEmpty ? NSNull() : out as Any], device: dev)
        applyEdit(dev, b, i)
    }

    /// After an edit: a playing loop re-renders and swaps at the next bar (in phase); one-shots warm their render.
    func applyEdit(_ dev: String, _ b: Int, _ i: Int) {
        let p = cfg.pad(b, i, device: dev), key = Config.key(dev, b, i), e = padEdit(p)
        if audio.loopEdit(key) != nil { audio.reedit(key, beats: keptBeats(p), edit: e) }
        else if audio.queued.contains(key) { audio.setPendingEdit(key, beats: keptBeats(p), edit: e) }   // still rendering its first pass
        else if (p["loopBars"] as? Int ?? 0) == 0, let u = cfg.fileURL(p["file"] as? String ?? "") { audio.warmOneShot(u, e) }
        sliceWarm(dev, b, i)
        sendEditInfo(dev, b, i)
        dirty()
    }

    /// Everything the editor draws for one pad (off main: waveform 400 bins, hits). Event `editInfo`.
    func sendEditInfo(_ dev: String, _ b: Int, _ i: Int) {
        let p = cfg.pad(b, i, device: dev)
        guard p["type"] as? String == "sound", let u = cfg.fileURL(p["file"] as? String ?? "") else { return }
        guard let src = audio.buffer(u) else { ui?.event(["kind": "editInfo", "device": dev, "bank": b, "pad": i, "error": "Can't read \(u.lastPathComponent)"]); return }
        let e = padEdit(p), bars = p["loopBars"] as? Int ?? 0, q = cfg.quantum
        let keptB = bars > 0 ? keptBeats(p) : 0.0
        let it = library.item(path: u.path), own = padKey(p), dk = deckKey
        let sl = SliceSet(json: (p["edit"] as? JSON)?["slices"] as? JSON)
        let edit = p["edit"] as? JSON ?? [:]
        audio.renderAsync({ () -> JSON in
            let sr = src.format.sampleRate, dur = Double(src.frameLength) / sr
            let kept = Render.prepare(src, e), keptDur = Double(kept.frameLength) / sr
            let hits = Onsets.detect(kept).map { (at: keptDur > 0 ? $0.at / keptDur : 0, strength: $0.strength) }
            let marks = sl.on ? Slicer.marks(sl, onsets: sl.by == "hits" ? hits : nil) : []
            var j: JSON = ["kind": "editInfo", "device": dev, "bank": b, "pad": i, "peaks": Audio.peaks(src, bins: 400),
                           "dur": (dur * 1000).rounded() / 1000, "bars": bars, "beats": bars > 0 ? Double(bars) * q : NSNull(),
                           "keptBeats": bars > 0 ? keptB : NSNull(), "playsBeats": bars > 0 ? keptB * e.timeFactor : NSNull(),
                           "bpm": it?.bpm.map { ($0 * 10).rounded() / 10 } ?? NSNull(), "edit": edit,
                           "onsets": hits.map { ($0.at * 10000).rounded() / 10000 }, "marks": marks,
                           "onsetsFull": hits,
                           "semitones": (e.semitones * 100).rounded() / 100, "timeFactor": e.timeFactor]
            if let own {
                let to = Keys.transpose(own.n, e.key)
                j["key"] = ["n": own.n, "name": Keys.name(own.n) ?? "", "camelot": Keys.camelot(own.n) ?? "", "from": own.from ?? NSNull(),
                            "result": ["n": to, "name": Keys.name(to) ?? "", "camelot": Keys.camelot(to) ?? ""]] as JSON
            } else { j["key"] = NSNull() }
            if let dk { j["deckKey"] = ["deck": dk.deck, "n": dk.key, "name": Keys.name(dk.key) ?? "", "camelot": Keys.camelot(dk.key) ?? "",
                                        "match": own.map { Keys.matchSemis(from: $0.n, to: dk.key) } ?? NSNull()] as JSON }
            else { j["deckKey"] = NSNull() }
            return j
        }) { [weak self] j in
            guard let self else { return }
            // hits for the slicer (fractions of the kept region), so "by hits" matches what the editor shows
            if let hs = j["onsetsFull"] as? [(at: Double, strength: Double)] { self.slice.onsets[Config.key(dev, b, i)] = hs }
            var out = j; out.removeValue(forKey: "onsetsFull"); self.ui?.event(out)
        }
    }
}

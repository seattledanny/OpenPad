import Foundation
import AVFoundation

/// One folder of sounds (default ~/Music/OpenPad Sounds). Empty or missing folder → the app's built-in placeholder sounds (fallback = true).
/// v0.3: loops get their tempo from the audio (`Analysis`), the user's fixes win (`LoopMeta`), and the Inbox lives here.
public final class Library {
    public struct Item {
        public let path: String, name: String, file: String, dur: Double
        public internal(set) var kind: String, bpm: Double?, bars: Int?
        public internal(set) var key: Int?, keyFrom: String?   // djay numbering (Keys); "user" > "audio" (conf ≥ 0.5) > "name"
        var peaks: [Double]
        public internal(set) var bpmFrom: String?, barsFrom: String?, wholeBars = true, conf = 0.0
        let nameKind: String, nameBpm: Double?, nameBars: Int?, nameKey: Int?   // what the file name says (kept to re-resolve)
        public internal(set) var tags: SoundTags? = nil   // v0.7: tags read from the file (nil = not read / built-in sounds)
        public internal(set) var folder = ""             // v0.7: sub-folder inside the library folder ("" = top)
        var json: JSON {
            var j: JSON = ["path": path, "name": name, "file": file, "kind": kind, "dur": (dur * 10).rounded() / 10, "peaks": peaks,
                           "wholeBars": wholeBars, "conf": (conf * 100).rounded() / 100]
            j["bpm"] = bpm.map { (($0 * 10).rounded() / 10) as Any } ?? NSNull(); j["key"] = key.flatMap(Keys.name).map { $0 as Any } ?? NSNull()
            j["keyN"] = key.map { $0 as Any } ?? NSNull(); j["camelot"] = key.flatMap(Keys.camelot).map { $0 as Any } ?? NSNull()
            j["keyFrom"] = keyFrom.map { $0 as Any } ?? NSNull()
            j["bars"] = bars.map { $0 as Any } ?? NSNull()
            j["bpmFrom"] = bpmFrom.map { $0 as Any } ?? NSNull(); j["barsFrom"] = barsFrom.map { $0 as Any } ?? NSNull()
            j["folder"] = folder; j["t"] = tags.map { $0.json as Any } ?? NSNull()   // v0.7
            return j
        }
        var isLoop: Bool { kind == "loop" || kind == "stem" }

        /// Final BPM / bars: user's fix > audio > file name > guess. Sounds keep only what the name says for bars.
        /// Key: user's fix > audio (conf ≥ 0.5) > file name.
        mutating func resolve(audio: Analysis.Result?, key audioKey: Analysis.KeyResult? = nil, fix: LoopMeta.Fix) {
            kind = fix.kind ?? nameKind
            if let u = fix.key { key = u; keyFrom = "user" }
            // Lead (v0.5 merge): a key in the file name (Mixed In Key tags) beats the audio guess: audio was right ~1 in 4 on real songs.
            else if let n = nameKey { key = n; keyFrom = "name" }
            else if let a = audioKey, a.conf >= Library.minKeyConf { key = a.key; keyFrom = "audio" }
            else { key = nil; keyFrom = nil }
            conf = audio?.conf ?? 0
            bpm = nil; bpmFrom = nil; bars = nil; barsFrom = nil
            if let u = fix.bpm { bpm = u; bpmFrom = "user" }
            else if let a = audio, a.conf >= Library.minConf {
                var x = a.bpm
                if let nb = nameBpm, Library.fold(x, nb) { x = nb }
                else if let g = Library.gridBpm(x, dur: dur) { x = g }
                bpm = x; bpmFrom = "audio"
            } else if let nb = nameBpm { bpm = nb; bpmFrom = "name" }
            if let ub = fix.bars {
                bars = ub; barsFrom = "user"
                if fix.bpm == nil, dur > 0 { bpm = Double(ub) * 240 / dur; bpmFrom = "user" }   // bars fixed → tempo follows
            } else if isLoop || nameBars != nil {
                if let b = bpm, bpmFrom != "name" { bars = Library.snapBars(dur * b / 240); barsFrom = bpmFrom }
                else if let nb = nameBars { bars = nb; barsFrom = "name" }
                else if let b = bpm { bars = Library.snapBars(dur * b / 240); barsFrom = "name" }
                else if isLoop { bars = Library.guessBars(dur: dur, bpm: nil); barsFrom = nil }
            }
            if let b = bpm, let n = bars, n > 0 { wholeBars = abs(dur * b / 240 - Double(n)) / Double(n) <= 0.03 } else { wholeBars = true }
        }
    }
    static let minConf = 0.12, minKeyConf = 0.5
    /// Audio tempo agrees with the name's (same, double or half within 4 %).
    static func fold(_ x: Double, _ name: Double) -> Bool { [0.5, 1, 2].contains { abs(x * $0 - name) / name <= 0.04 } }
    /// The tempo that makes the file exactly 1/2/4/8/16 bars, if one is within 3 %.
    static func gridBpm(_ x: Double, dur: Double) -> Double? {
        guard dur > 0 else { return nil }
        return [1, 2, 4, 8, 16].map { Double($0 * 4) * 60 / dur }.filter { abs($0 - x) / x <= 0.03 }.min { abs($0 - x) < abs($1 - x) }
    }
    static func snapBars(_ raw: Double) -> Int { [1, 2, 4, 8, 16].min { abs(Double($0) - raw) < abs(Double($1) - raw) } ?? 4 }

    public static let exts: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac", "caf"]
    static let maxItems = 800
    public static let defaultFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/OpenPad Sounds").path

    private(set) var items: [Item] = []
    private(set) var folder = Library.defaultFolder
    private(set) var fallback = false
    /// v0.7: `_tags.json` of the current folder (nil for the built-in sounds). Set on the scan queue, read on main after a scan.
    private(set) var index: TagIndex?
    public let inbox = Inbox()
    private var peakCache: [String: (Date, [Double])] = [:]   // path → (mtime, peaks)
    let q = DispatchQueue(label: "openpad.library", qos: .utility)
    private var scanGen = 0

    /// Scan on a background queue. `done` runs on main twice: once fast (name + cached analysis),
    /// once with waveforms and fresh tempo analysis for loops.
    func scan(_ folder: String, done: @escaping (JSON) -> Void) {
        self.folder = folder; scanGen += 1; let g = scanGen
        q.async { [weak self] in
            guard let self else { return }
            var urls = Library.files(in: URL(fileURLWithPath: folder))
            var fb = false
            if urls.isEmpty { urls = Library.files(in: Paths.resources.appendingPathComponent("samples")); fb = true }
            var list = urls.prefix(Library.maxItems).compactMap { Library.resolved($0, analyse: false) }
            list.sort { ($0.kind, $0.name.lowercased()) < ($1.kind, $1.name.lowercased()) }
            // v0.7: tags from the files (index reuses entries whose size + date match), folder relative to the library folder.
            let idx: TagIndex? = fb ? nil : TagIndex(folder: folder)
            if let idx {
                let root = Inbox.real(folder), tg = idx.tags(for: list.map(\.path))
                for k in list.indices {
                    list[k].tags = tg[list[k].path]
                    let dir = (Inbox.real(list[k].path) as NSString).deletingLastPathComponent
                    list[k].folder = dir.hasPrefix(root + "/") ? String(dir.dropFirst(root.count + 1)) : ""
                }
                for it in list { if let t = it.tags { idx.set(it.path, t) } }
                idx.save()
            }
            let first = list   // snapshot: the loop below keeps writing `list`
            DispatchQueue.main.async { guard self.scanGen == g else { return }; self.items = first; self.fallback = fb; self.index = idx; done(self.json) }
            for k in list.indices {   // waveforms (cached by file date) + tempo for loops (cached in library-meta.json)
                let u = URL(fileURLWithPath: list[k].path)
                let mtime = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if let c = self.peakCache[list[k].path], c.0 == mtime { list[k].peaks = c.1 }
                else { let pk = Library.peaks(u, bins: 32); list[k].peaks = pk; self.peakCache[list[k].path] = (mtime, pk) }
                if list[k].isLoop, var r = Library.resolved(u, analyse: true) { r.peaks = list[k].peaks; r.tags = list[k].tags; r.folder = list[k].folder; list[k] = r }
            }
            let final = list
            DispatchQueue.main.async {
                guard self.scanGen == g else { return }
                // Tags written while this pass ran (auto-tag / editor) win over the scan's older copy.
                let live = Dictionary(self.items.map { ($0.path, $0.tags) }, uniquingKeysWith: { a, _ in a })
                self.items = final.map { var it = $0; if let t = live[it.path] ?? nil { it.tags = t }; return it }
                var j = self.json; j["final"] = true; done(j)
            }
        }
    }

    /// Write library-meta.json now (call on quit; normal saves are debounced 0.5 s).
    public static func saveMeta() { LoopMeta.shared.saveNow() }

    var json: JSON { ["folder": folder, "fallback": fallback, "items": items.map { $0.json }, "inbox": inbox.json(self)] }
    /// Known item, or read the file now (tempo from the cache or a fresh analysis: ~10-50 ms for a short loop).
    func item(path: String) -> Item? { items.first { $0.path == path } ?? Library.resolved(URL(fileURLWithPath: path), analyse: true) }

    /// After a fix (setBars / setBpm / kind): re-resolve that path in the list. Returns true if it was listed.
    @discardableResult func refresh(path: String) -> Bool {
        guard let k = items.firstIndex(where: { $0.path == path }), var r = Library.resolved(URL(fileURLWithPath: path), analyse: false) else { return false }
        r.peaks = items[k].peaks; r.tags = items[k].tags; r.folder = items[k].folder; items[k] = r; return true
    }

    /// v0.7: new tags for a listed file (main thread).
    func setTags(_ path: String, _ t: SoundTags) {
        if let k = items.firstIndex(where: { $0.path == path }) { items[k].tags = t }
    }

    /// File name info + cached / fresh audio tempo + the user's fixes. `analyse: false` never decodes audio for tempo.
    /// `autoKind` (Inbox): a "sound" by name that is >= 3 s, clearly rhythmic and whole bars is shown as a loop (until the user sets the kind).
    static func resolved(_ u: URL, analyse: Bool, autoKind: Bool = false) -> Item? {
        guard var it = item(u, peaks: []) else { return nil }
        let mt = LoopMeta.mtime(u.path), meta = LoopMeta.shared
        var audio = meta.audio(u.path, dur: it.dur, mtime: mt), key = meta.key(u.path, mtime: mt)
        let needBpm = audio == nil && analyse && !meta.analysed(u.path, mtime: mt)
        if needBpm || (analyse && !meta.keyAnalysed(u.path, mtime: mt)) {   // one decode for both
            let a = Analysis.readMono(u)
            if needBpm { audio = a.flatMap(Analysis.tempoResult); meta.storeAudio(u.path, mtime: mt, audio) }
            key = a.flatMap { Analysis.keyResult($0) }; meta.storeKey(u.path, mtime: mt, key)
        }
        var fix = meta.fix(u.path)
        it.resolve(audio: audio, key: key, fix: fix)
        if autoKind, fix.kind == nil, it.kind == "sound", it.dur >= 3, let a = audio, a.conf >= 0.3 {
            var trial = it; fix.kind = "loop"; trial.resolve(audio: audio, key: key, fix: fix)
            if trial.wholeBars, trial.bpmFrom == "audio" { it = trial }
        }
        return it
    }

    static func files(in dir: URL) -> [URL] {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = [], visited = 0
        for case let u as URL in en {
            visited += 1; if visited > 20_000 { break }   // don't walk a whole disk if someone picks /
            if en.level > 4 { en.skipDescendants(); continue }
            if exts.contains(u.pathExtension.lowercased()) { out.append(u) }
            if out.count >= maxItems { break }
        }
        return out
    }

    /// Kind, BPM, key and bars from the path. "loops/" or "loop" in the name = loop; "stems/" or "stem" = stem.
    static func item(_ u: URL, peaks: [Double]) -> Item? {
        guard let f = try? AVAudioFile(forReading: u) else { return nil }
        let dur = Double(f.length) / f.processingFormat.sampleRate
        let base = u.deletingPathExtension().lastPathComponent, low = u.path.lowercased()
        let bpm = match(base, #"(?i)(\d{2,3}(?:\.\d)?)\s?bpm"#).flatMap(Double.init)
            ?? match(base, #"(?:^|[ _\-])(\d{2,3})(?:[ _\-]|$)"#).flatMap(Double.init).flatMap { (60...200).contains($0) ? $0 : nil }
        let key = (match(base, #"(?:^|[ _\-])((?:1[0-2]|[1-9])[AB])(?:[ _\-]|$)"#)
            ?? match(base, #"(?:^|[ _\-])([A-G](?:[#b](?:m|min|maj)?|m|min|maj))(?:[ _\-]|$)"#)).flatMap(Keys.parse)   // "Am", "C#", "F#m"; not a lone "A"
        let bars = match(base, #"(?i)(\d{1,2})\s?bars?"#).flatMap(Int.init)
        let kind: String
        if low.contains("/stems/") || match(base, #"(?i)(?:^|[^a-z])(stems?)(?:[^a-z]|$)"#) != nil { kind = "stem" }
        else if low.contains("/loops/") || match(base, #"(?i)(?:^|[^a-z])(loops?)(?:[^a-z]|$)"#) != nil || (bpm != nil && dur > 3) { kind = "loop" }
        else { kind = "sound" }
        let spaced = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let name = spaced.prefix(1).uppercased() + spaced.dropFirst()   // "loop drums" → "Loop drums"
        var it = Item(path: u.path, name: name, file: u.lastPathComponent, dur: dur, kind: kind, bpm: bpm, bars: bars, peaks: peaks,
                      nameKind: kind, nameBpm: bpm, nameBars: bars, nameKey: key)
        it.resolve(audio: nil, fix: LoopMeta.Fix())   // name-only values (guess for loops without bars)
        return it
    }

    /// Nearest of 1/2/4/8/16 bars; without a BPM assume 120.
    static func guessBars(dur: Double, bpm: Double?) -> Int {
        let raw = dur * (bpm ?? 120) / 240
        return [1, 2, 4, 8, 16].min { abs(Double($0) - raw) < abs(Double($1) - raw) } ?? 4
    }

    private static func match(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Light waveform: read at most ~4 s spread over the file in chunks, so big files stay quick.
    static func peaks(_ u: URL, bins: Int) -> [Double] {
        guard let f = try? AVAudioFile(forReading: u), f.length > 0 else { return [] }
        let n = f.length, step = max(1, n / AVAudioFramePosition(bins)), chunk = AVAudioFrameCount(min(Int64(4096), step))
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunk) else { return [] }
        var out: [Double] = []
        for k in 0..<bins {
            f.framePosition = AVAudioFramePosition(k) * step
            buf.frameLength = 0
            guard (try? f.read(into: buf, frameCount: chunk)) != nil, let ch = buf.floatChannelData else { out.append(0); continue }
            var m: Float = 0; for i in 0..<Int(buf.frameLength) { m = max(m, abs(ch[0][i])) }
            out.append(Double(m))
        }
        let top = out.max() ?? 1; return top > 0 ? out.map { ($0 / top * 100).rounded() / 100 } : out
    }
}

import Foundation
import AVFoundation

/// v0.7: the auto-tag client.
/// Per file: a LOCAL pass at once (file name, folder, the file's own ID3, kind; works offline), then a REMOTE pass on the
/// tagger service (§3) in batches of ≤ 10, one request in flight. Every write goes through `TagStore` (one serial queue
/// for every read-modify-write) and `SoundTags.mergeAuto` (never touches the user's fields or v1 files).
/// Threads: all state lives on `q` (serial). File work (reads, WAV export) on `work`. `onTags` / `onStatus` on MAIN.
/// `status` is a lock-protected copy, safe from any thread (never waits on `q`).
/// `settings()` and `folder()` are called from background queues: the app's closures must be thread-safe (read a locked copy).
/// `info()` is only called on MAIN.
public final class AutoTagger {
    public struct Settings {
        public var enabled = false
        public var url = "http://127.0.0.1:8187"
        public var token = ""
        public init(enabled: Bool = false, url: String = "http://127.0.0.1:8187", token: String = "") {
            self.enabled = enabled; self.url = url; self.token = token
        }
    }

    // Limits (§4).
    static let batchMax = 10
    static let maxTries = 3
    static let maxBytes: Int64 = 200 * 1024 * 1024
    static let maxDur: Double = 15 * 60
    static let audioSeconds: Double = 30
    static let refusedText = "tagger refused the app (token)"

    struct Entry {
        var path: String
        var force: Bool
        var tries: Int
        var stage: String            // "local" (local pass not done yet) or "remote"
        var rerun = false            // enqueued again (force) while its batch was in flight
        var held = false             // failed a try: wait for the next tick / kick (never re-sent in the same pass)
        var solo = false             // its batch was refused / timed out: send it on its own next time
        var json: JSON { ["path": path, "force": force || rerun, "tries": tries, "stage": rerun ? "local" : stage] }
    }

    private let settings: () -> Settings
    private let folder: () -> String
    private let info: (String) -> (kind: String, dur: Double, bpm: Double?, key: String?)?
    private let onTags: (String, SoundTags) -> Void
    private let onStatus: (JSON) -> Void
    let queueFile: URL
    let tick: Double                 // periodic try + first offline backoff (30 s)
    let backoffMax: Double           // 5 min
    let timeout: Double              // URLSession request timeout (180 s)

    private let q = DispatchQueue(label: "openpad.autotag")
    private let work = DispatchQueue(label: "openpad.autotag.work", qos: .utility)
    private let session: URLSession
    private var timer: DispatchSourceTimer?

    // State (q only).
    private var entries: [Entry] = []
    private var inFlight = false
    private var localRunning = Set<String>()
    private var state = "idle"
    private(set) var backoff: Double = 0          // 0 = online
    private var nextTry = Date.distantPast
    private var doneCount = 0
    private var lastError: String?
    private var lastOK: Double?
    var requests = 0                               // sent (tests)

    // Published status (lock).
    private let lock = NSLock()
    private var _status: JSON = ["state": "idle", "pending": 0, "done": 0, "lastError": NSNull(), "lastOK": NSNull()]

    public convenience init(settings: @escaping () -> Settings, folder: @escaping () -> String,
                            info: @escaping (String) -> (kind: String, dur: Double, bpm: Double?, key: String?)?,
                            onTags: @escaping (String, SoundTags) -> Void, onStatus: @escaping (JSON) -> Void) {
        self.init(settings: settings, folder: folder, info: info, onTags: onTags, onStatus: onStatus,
                  queueFile: Paths.support.appendingPathComponent("autotag-queue.json"), tick: 30, backoffMax: 300, timeout: 180)
    }

    /// Full init (tests pass their own queue file and short timings).
    init(settings: @escaping () -> Settings, folder: @escaping () -> String,
         info: @escaping (String) -> (kind: String, dur: Double, bpm: Double?, key: String?)?,
         onTags: @escaping (String, SoundTags) -> Void, onStatus: @escaping (JSON) -> Void,
         queueFile: URL, tick: Double, backoffMax: Double, timeout: Double, autoStart: Bool = true) {
        self.settings = settings; self.folder = folder; self.info = info; self.onTags = onTags; self.onStatus = onStatus
        self.queueFile = queueFile; self.tick = tick; self.backoffMax = backoffMax; self.timeout = timeout
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout; cfg.timeoutIntervalForResource = timeout + 30
        cfg.httpMaximumConnectionsPerHost = 1; cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)
        q.async { [self] in
            load()
            publish()
            guard autoStart else { return }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + tick, repeating: tick, leeway: .seconds(1))
            t.setEventHandler { [weak self] in self?.release(); self?.runLocal(); self?.pump(force: false) }
            t.resume(); timer = t
            runLocal(); pump(force: false)
        }
    }

    deinit { timer?.cancel(); session.invalidateAndCancel() }

    // MARK: public API

    /// {state: off|idle|working|offline|error, pending, done, lastError, lastOK (ms)}. Any thread.
    public var status: JSON { lock.lock(); defer { lock.unlock() }; return _status }

    /// Dedupe; persisted; `force` = re-run (tagAuto: user fields kept, v1 files too). Never blocks the caller.
    public func enqueue(_ paths: [String], force: Bool = false) {
        guard !paths.isEmpty else { return }
        let root = folder()
        work.async { [self] in
            let ok = paths.filter { eligible($0, root: root) }   // file checks off main, off q
            q.async { [self] in
                var changed = false
                for p in ok {
                    if let i = entries.firstIndex(where: { $0.path == p }) {
                        guard force else { continue }
                        entries[i].force = true; entries[i].tries = 0
                        if inFlightPaths.contains(p) || localRunning.contains(p) { entries[i].rerun = true } else { entries[i].stage = "local" }
                        changed = true
                    } else {
                        entries.append(Entry(path: p, force: force, tries: 0, stage: "local")); changed = true
                    }
                }
                if changed { save(); publish() }
                runLocal(); pump(force: false)
            }
        }
    }

    /// Try now (also clears the offline / error wait).
    public func kick() {
        q.async { [self] in
            nextTry = .distantPast
            if state == "error" { state = "idle" }     // try again (token / URL may be fixed); a new refusal sets it back
            release(); runLocal(); pump(force: true)
        }
    }

    /// Files that failed a try get another go (tick / kick).
    private func release() { for i in entries.indices { entries[i].held = false } }

    // MARK: eligibility (§4: inside folder(), writable type, not the app bundle, ≤ 15 min, ≤ 200 MB)

    static func clean(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }

    /// Path relative to the library folder, or nil when the file is not inside it.
    static func relative(_ path: String, root: String) -> String? {
        guard !root.isEmpty else { return nil }
        let r = clean(root), p = clean(path)
        let pre = r.hasSuffix("/") ? r : r + "/"
        guard p.hasPrefix(pre), p.count > pre.count else { return nil }
        return String(p.dropFirst(pre.count))
    }

    static func inAppBundle(_ path: String) -> Bool {
        let p = clean(path)
        if p.range(of: #"\.app(/|$)"#, options: .regularExpression) != nil { return true }
        let b = clean(Bundle.main.bundlePath)
        return b.hasSuffix(".app") && p.hasPrefix(b + "/")
    }

    func eligible(_ path: String, root: String) -> Bool {
        guard Self.relative(path, root: root) != nil, !Self.inAppBundle(path) else { return false }
        let u = URL(fileURLWithPath: path)
        guard TagIO.canWrite(u),
              let a = try? FileManager.default.attributesOfItem(atPath: path), (a[.type] as? FileAttributeType) == .typeRegular,
              let size = (a[.size] as? NSNumber)?.int64Value, size <= Self.maxBytes else { return false }
        if let f = try? AVAudioFile(forReading: u) {
            let d = Double(f.length) / max(f.processingFormat.sampleRate, 1)
            if d > Self.maxDur { return false }
        }
        return true
    }

    // MARK: local pass

    /// Library naming (Library.item): "_" and "-" → spaces, first letter upper case.
    static func libraryName(_ path: String) -> String {
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let s = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").joined(separator: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// "Video Games" → "video game", "Scratches" → "scratch", "DJ Classics" → "dj classic".
    static func singular(_ phrase: String) -> String {
        var w = phrase.lowercased().split(separator: " ").map(String.init)
        guard var last = w.last, last.count > 3 else { return w.joined(separator: " ") }
        if ["ches", "shes", "sses", "xes"].contains(where: { last.hasSuffix($0) }) { last.removeLast(2) }
        else if last.hasSuffix("s"), !last.hasSuffix("ss") { last.removeLast() }
        w[w.count - 1] = last
        return w.joined(separator: " ")
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// What the local pass knows (blank fields only; `mergeAuto` decides the rest).
    static func localFields(path: String, rel: String, kind: String?, t: SoundTags, aliases: [String: String]) -> [String: Any] {
        var a: [String: Any] = [:]
        let name = libraryName(path)
        if (t.name ?? "").isEmpty { a["name"] = name }
        // Source track's ID3: this file's own artist/genre, else the MF3D_ORIGIN file's (a local path that exists).
        var known = t.known
        if (known["artist"] ?? "").isEmpty, let o = t.origin as? String, o.hasPrefix("/"),
           FileManager.default.fileExists(atPath: o), let ot = TagIO.read(URL(fileURLWithPath: o)) {
            known = ot.known.merging(known.filter { !$0.value.isEmpty }) { _, mine in mine }
        }
        if (t.source ?? "").isEmpty, let ar = known["artist"]?.trimmingCharacters(in: .whitespaces), !ar.isEmpty { a["source"] = ar }
        let low = name.lowercased()
        if (t.type ?? "").isEmpty {
            if low.range(of: #"a\s?cc?app?ella|acapella"#, options: .regularExpression) != nil { a["type"] = "acapella" }
            else if kind == "loop" || kind == "stem" { a["type"] = "loop" }
        }
        var tags: [String] = []
        let dir = (rel as NSString).deletingLastPathComponent
        for part in dir.split(separator: "/") where !part.isEmpty { tags.append(singular(String(part))) }
        if let g = known["genre"]?.trimmingCharacters(in: .whitespaces).lowercased(), !g.isEmpty, g.count <= 40 { tags.append(g) }
        let nw = words(name), joined = " " + nw.joined(separator: " ") + " "
        for v in Set(aliases.values).sorted() where joined.contains(" " + words(v).joined(separator: " ") + " ") { tags.append(v) }
        for w in nw where w.count >= 2 { if let v = aliases[w] { tags.append(v) } }
        let clean = SoundTags.cleanList(tags)
        if !clean.isEmpty { a["tags"] = clean }
        return a
    }

    private func runLocal() {
        guard settings().enabled else { return }
        let root = folder()
        let todo = entries.filter { $0.stage == "local" && !localRunning.contains($0.path) && !inFlightPaths.contains($0.path) }
        guard !todo.isEmpty else { return }
        let aliases = TagIndex(folder: root).aliases
        for e in todo {
            localRunning.insert(e.path)
            guard let rel = Self.relative(e.path, root: root) else { dropEntry(e.path, why: nil); continue }   // folder changed
            let dir = (rel as NSString).deletingLastPathComponent
            let path = e.path, force = e.force
            // Info comes from the Library (main), then the file work happens on TagStore's queue.
            DispatchQueue.main.async { [self] in
                let kind = info(path)?.kind
                let box = Flag()
                TagStore.shared.update(path, folder: dir, { t in
                    if t.version == 1 {
                        guard force else { box.skip = true; return }
                        // The user asked to re-run on a v1 file: everything it has becomes theirs, blanks get filled.
                        t.version = 2
                        for (k, v) in [("name", t.name), ("source", t.source), ("publisher", t.publisher), ("type", t.type), ("said", t.said)]
                            where v != nil { t.user.insert(k) }
                        if !t.tags.isEmpty { t.user.insert("tags") }
                        if !t.use.isEmpty { t.user.insert("use") }
                    }
                    let before = t
                    _ = t.mergeAuto(Self.localFields(path: path, rel: rel, kind: kind, t: t, aliases: aliases))
                    if t.user.contains("said") { t.status["said"] = "skip" }
                    else if force || t.status["said"] == nil || t.status["said"] == "pending" { t.status["said"] = "pending" }
                    t.status["ai"] = "pending"
                    t.status["error"] = nil
                    if t.version == 0 { t.version = 2 }
                    box.changed = t != before
                }, done: { [self] t, err in
                    // MAIN
                    if let t = t, err == nil, box.changed { onTags(path, t) }
                    q.async { [self] in
                        localRunning.remove(path)
                        if let i = entries.firstIndex(where: { $0.path == path }), entries[i].rerun {
                            // tagAuto came in while this pass ran: run it again with force.
                            entries[i].rerun = false; entries[i].force = true; entries[i].stage = "local"
                            save(); runLocal(); publish(); return
                        }
                        if err != nil || t == nil || box.skip {
                            dropEntry(path, why: box.skip ? nil : "can't read or write \((path as NSString).lastPathComponent)\(err.map { ": \($0)" } ?? "")")
                        } else if let i = entries.firstIndex(where: { $0.path == path }) {
                            entries[i].stage = "remote"; entries[i].force = false
                            save()
                        }
                        publish(); pump(force: false)
                    }
                })
            }
        }
    }

    final class Flag { var skip = false; var changed = false }

    // MARK: remote pass

    private var inFlightPaths = Set<String>()

    /// Next batch: the first ≤ 10 entries whose local pass is done (queue order).
    func nextBatch() -> [Entry] {
        let ready = entries.filter { $0.stage == "remote" && !$0.held && !inFlightPaths.contains($0.path) }
        if let s = ready.first(where: { $0.solo }) { return [s] }
        return Array(ready.prefix(Self.batchMax))
    }

    private func pump(force: Bool) {
        let s = settings()
        guard s.enabled, !s.url.isEmpty else { publish(); return }
        guard !inFlight else { return }
        // Local pass first for everything queued, then the remote batches.
        guard localRunning.isEmpty, !entries.contains(where: { $0.stage == "local" }) else { publish(); return }
        if !force, Date() < nextTry { return }
        let batch = nextBatch()
        guard !batch.isEmpty else { publish(); return }
        inFlight = true
        inFlightPaths = Set(batch.map(\.path))
        publish()
        let root = folder()
        DispatchQueue.main.async { [self] in
            let infos = batch.map { info($0.path) }
            work.async { [self] in
                var items: [JSON] = [], ids: [String: Entry] = [:]
                for (i, e) in batch.enumerated() {
                    switch Self.requestItem(e, id: "k\(i)", root: root, info: infos[i]) {
                    case .item(let item): items.append(item); ids["k\(i)"] = e
                    case .nothing: q.async { [self] in inFlightPaths.remove(e.path); markDone(e.path) }
                    case .unreadable: q.async { [self] in inFlightPaths.remove(e.path); failTry(e.path, error: "can't read \((e.path as NSString).lastPathComponent)") }
                    }
                }
                guard !items.isEmpty else { q.async { [self] in endFlight(); save(); publish(); runLocal(); pump(force: false) }; return }
                send(items, ids: ids, settings: s)
            }
        }
    }

    enum Ask { case item(JSON), nothing, unreadable }

    /// One §3 request item; `.nothing` when nothing is wanted (done, v1, folder changed), `.unreadable` when the file can't be read.
    static func requestItem(_ e: Entry, id: String, root: String,
                            info: (kind: String, dur: Double, bpm: Double?, key: String?)?) -> Ask {
        let u = URL(fileURLWithPath: e.path)
        guard let rel = relative(e.path, root: root) else { return .nothing }
        guard let t = TagIO.read(u) else { return .unreadable }
        guard t.version != 1 else { return .nothing }
        var want: [String] = []
        if t.status["said"] == "pending", !t.user.contains("said") { want.append("said") }
        if t.status["ai"] != "done" || e.force { want.append("ai") }
        guard !want.isEmpty else { return .nothing }
        var dur = info?.dur ?? 0
        if dur <= 0, let f = try? AVAudioFile(forReading: u) { dur = Double(f.length) / max(f.processingFormat.sampleRate, 1) }
        var audio: Any = NSNull()
        if want.contains("said") {
            if let w = wav16k(u) { audio = w.base64EncodedString() } else { want.removeAll { $0 == "said" } }   // can't decode: tags only
            if want.isEmpty { return .unreadable }
        }
        func n(_ s: String?) -> Any { (s?.isEmpty == false) ? s! : NSNull() }
        return .item(["id": id, "name": t.name ?? libraryName(e.path), "file": rel, "folder": (rel as NSString).deletingLastPathComponent,
                "kind": info?.kind ?? "sound", "dur": (dur * 10).rounded() / 10,
                "bpm": info?.bpm.map { $0 as Any } ?? NSNull(), "key": info?.key.map { $0 as Any } ?? NSNull(),
                "known": ["source": n(t.source), "publisher": n(t.publisher), "type": n(t.type), "tags": t.tags, "use": t.use,
                          "said": t.said.map { $0 as Any } ?? NSNull(),
                          "title": t.known["title"] ?? "", "artist": t.known["artist"] ?? "", "album": t.known["album"] ?? "",
                          "genre": t.known["genre"] ?? ""] as JSON,
                "audio_b64": audio, "want": want])
    }

    private func send(_ items: [JSON], ids: [String: Entry], settings s: Settings) {
        let base = s.url.hasSuffix("/") ? String(s.url.dropLast()) : s.url
        guard let url = URL(string: base + "/tag"), let body = try? JSONSerialization.data(withJSONObject: ["items": items]) else {
            q.async { [self] in endFlight(); offline("bad tagger URL") }; return
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = "POST"; r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(s.token, forHTTPHeaderField: "X-OpenPad-Token")
        q.async { [self] in requests += 1 }
        session.dataTask(with: r) { [weak self] data, resp, err in
            guard let self = self else { return }
            self.q.async { self.handle(data: data, resp: resp as? HTTPURLResponse, err: err, ids: ids) }
        }.resume()
    }

    private func handle(data: Data?, resp: HTTPURLResponse?, err: Error?, ids: [String: Entry]) {
        let code = resp?.statusCode ?? 0
        let timedOut = (err as? URLError)?.code == .timedOut
        if timedOut || [500, 502, 504].contains(code) {
            // This batch may be what breaks the tagger: one try each, and send them one at a time from now on.
            for (_, e) in ids { failTry(e.path, error: timedOut ? "tagger timed out" : "tagger error \(code)", solo: true) }
            endFlight(); offline(timedOut ? "tagger timed out" : "tagger error \(code)"); return
        }
        if err != nil || resp == nil || code == 0 || code == 503 || code == 429 || code == 408 || code >= 500 {
            endFlight(); offline(err.map { "tagger offline: \($0.localizedDescription)" } ?? "tagger busy (\(code))"); return
        }
        if code == 401 || code == 403 {
            endFlight(); refused(Self.refusedText); return
        }
        if code == 400 || code == 413 {
            if ids.count > 1 {
                // Some file in here upsets it: split, nobody loses a try yet.
                for (_, e) in ids { if let i = entries.firstIndex(where: { $0.path == e.path }) { entries[i].solo = true } }
            } else {
                for (_, e) in ids { failTry(e.path, error: "tagger said \(code)", solo: true) }
            }
            lastError = "tagger said \(code)"
            endFlight(); save(); publish(); pump(force: false); return
        }
        guard code == 200, let d = data, let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON,
              let arr = j["items"] as? [JSON] else {
            // 404 / 405 / junk: wrong URL or a different server. Nobody loses a try; wait like a refusal.
            endFlight(); refused("tagger answer not understood (\(code))"); return
        }
        backoff = 0; nextTry = .distantPast; lastError = nil; lastOK = (Date().timeIntervalSince1970 * 1000).rounded(); state = "idle"
        let byId = Dictionary(arr.compactMap { i in (i["id"] as? String).map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
        let pending = DispatchGroup()
        for (id, e) in ids {
            guard let it = byId[id] else { failTry(e.path, error: "no answer for this file"); continue }
            let ai = it["ai"] as? JSON
            let errText = it["error"] as? String
            pending.enter()
            apply(e, it, ai: ai) { [self] ok in
                if !ok { failTry(e.path, error: "can't write the tags") }
                else if ai == nil { failTry(e.path, error: (errText?.isEmpty == false) ? errText! : "no tags from the tagger") }   // a said may still have landed
                else { markDone(e.path) }
                pending.leave()
            }
        }
        pending.notify(queue: q) { [self] in endFlight(); save(); publish(); runLocal(); pump(force: false) }
    }

    /// Merge one answer into the file (TagStore). `then(ok)` runs on q.
    private func apply(_ e: Entry, _ it: JSON, ai: JSON?, then: @escaping (Bool) -> Void) {
        let root = folder()
        guard let rel = Self.relative(e.path, root: root) else { q.async { then(false) }; return }
        let dir = (rel as NSString).deletingLastPathComponent
        let said = it["said"] as? String, saidFrom = it["saidFrom"] as? String
        let path = e.path, box = Flag()
        TagStore.shared.update(path, folder: dir, { t in
            guard t.version != 1 else { return }
            let before = t
            var a: [String: Any] = [:]
            if let ai = ai {
                for k in ["name", "source", "publisher", "type"] { if let v = ai[k] as? String, !v.isEmpty { a[k] = v } }
                for k in ["tags", "use"] { if let v = ai[k] as? [String] { a[k] = v } }
            }
            let saidOpen = t.status["said"] == "pending" && !t.user.contains("said")
            if saidOpen, let s = said {
                if s.isEmpty { t.status["said"] = "none" } else { a["said"] = s; t.status["said"] = "done" }
            } else if saidOpen, saidFrom == "skip" { t.status["said"] = "skip" }
            if !a.isEmpty { _ = t.mergeAuto(a) }
            if ai != nil { t.status["ai"] = "done"; t.status["error"] = nil }
            box.changed = t != before
        }, done: { [self] t, err in
            if let t = t, err == nil, box.changed { onTags(path, t) }
            if let err = err { log("autotag: write failed \(path): \(err)") }
            let ok = err == nil && t != nil
            q.async { then(ok) }
        })
    }

    private func markDone(_ path: String) {
        guard let i = entries.firstIndex(where: { $0.path == path }) else { return }
        if entries[i].rerun { entries[i].rerun = false; entries[i].stage = "local"; entries[i].force = true; return }   // runLocal after endFlight
        entries.remove(at: i); doneCount += 1
    }

    /// One more failed try; after 3 the file gets status.ai "failed" + error and leaves the queue (next Rescan retries it).
    private func failTry(_ path: String, error: String, solo: Bool = false) {
        guard let i = entries.firstIndex(where: { $0.path == path }) else { return }
        log("autotag: try \(entries[i].tries + 1) failed \((path as NSString).lastPathComponent): \(error)")
        entries[i].tries += 1
        entries[i].held = true
        if solo { entries[i].solo = true }
        lastError = error
        guard entries[i].tries >= Self.maxTries else { return }
        entries.remove(at: i)
        let root = folder()
        guard let rel = Self.relative(path, root: root) else { return }
        let box = Flag()
        TagStore.shared.update(path, folder: (rel as NSString).deletingLastPathComponent, { t in
            guard t.version != 1, t.status["ai"] != "done" else { return }
            let before = t
            t.status["ai"] = "failed"; t.status["error"] = String(error.prefix(200))
            box.changed = t != before
        }, done: { [self] t, err in if let t = t, err == nil, box.changed { onTags(path, t) } })
        save()
    }

    private func endFlight() { inFlight = false; inFlightPaths.removeAll() }

    private func offline(_ why: String) {
        backoff = backoff == 0 ? tick : min(backoff * 2, backoffMax)
        nextTry = Date().addingTimeInterval(backoff)
        state = "offline"; lastError = why
        save(); publish()
    }

    private func refused(_ why: String) {
        nextTry = Date().addingTimeInterval(backoffMax)  // won't fix itself; try again in 5 min (or on kick)
        state = "error"; lastError = why
        save(); publish()
    }

    /// `why` nil = a normal skip (v1 file, folder changed); else logged + shown as lastError.
    private func dropEntry(_ path: String, why: String?) {
        localRunning.remove(path)
        if let why = why { log("autotag: dropped \(path): \(why)"); lastError = why }
        guard let i = entries.firstIndex(where: { $0.path == path }) else { return }
        entries.remove(at: i)
        save()
    }

    // MARK: status + persistence (q)

    private func publish() {
        let s = settings()
        let st: String
        if !s.enabled || s.url.isEmpty { st = "off" }
        else if state == "error" || state == "offline" { st = entries.isEmpty && state == "offline" ? "idle" : state }
        else if inFlight || !localRunning.isEmpty || !entries.isEmpty { st = "working" }
        else { st = "idle" }
        let j: JSON = ["state": st, "pending": entries.count, "done": doneCount,
                       "lastError": lastError.map { $0 as Any } ?? NSNull(), "lastOK": lastOK.map { $0 as Any } ?? NSNull()]
        lock.lock()
        let same = NSDictionary(dictionary: _status).isEqual(to: j)
        _status = j
        lock.unlock()
        if !same { DispatchQueue.main.async { [self] in onStatus(j) } }
    }

    private func save() {
        let j: JSON = ["v": 1, "items": entries.map(\.json)]
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: queueFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try d.write(to: queueFile, options: .atomic) } catch { log("autotag: queue save failed: \(error)") }
    }

    private func load() {
        guard let d = try? Data(contentsOf: queueFile) else { return }
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON, let items = j["items"] as? [JSON] else {
            log("autotag: queue file unreadable, starting empty"); return
        }
        var seen = Set<String>()
        for i in items {
            guard let p = i["path"] as? String, !p.isEmpty, seen.insert(p).inserted else { continue }
            let stage = (i["stage"] as? String) == "remote" ? "remote" : "local"
            entries.append(Entry(path: p, force: (i["force"] as? Bool) ?? false, tries: (i["tries"] as? Int) ?? 0, stage: stage))
        }
    }

    // Tests: wait for q to drain once.
    func sync<T>(_ f: () -> T) -> T { q.sync(execute: f) }
    var testEntries: [Entry] { q.sync { entries } }
    var testInFlight: Bool { q.sync { inFlight || !localRunning.isEmpty } }
    var testBackoff: Double { q.sync { backoff } }

    // MARK: 16 kHz mono s16 WAV of the first 30 s (AVAudioConverter)

    static func wav16k(_ url: URL, seconds: Double = audioSeconds) -> Data? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let inFmt = f.processingFormat
        let want = min(Double(f.length), seconds * inFmt.sampleRate)
        guard want >= 1, let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(want)) else { return nil }
        do { try f.read(into: inBuf, frameCount: AVAudioFrameCount(want)) } catch { return nil }
        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { return nil }
        conv.downmix = true
        var pcm = Data()
        var given = false
        let chunk: AVAudioFrameCount = 16000
        for _ in 0..<200 {                                  // 200 × 1 s chunks: far more than 30 s, never spins forever
            guard let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: chunk) else { return nil }
            var err: NSError?
            let st = conv.convert(to: out, error: &err) { _, status in
                if given { status.pointee = .endOfStream; return nil }
                given = true; status.pointee = .haveData; return inBuf
            }
            if st == .error { return nil }
            if out.frameLength > 0, let p = out.int16ChannelData {
                pcm.append(Data(bytes: p[0], count: Int(out.frameLength) * 2))
            }
            if st == .endOfStream || (st == .inputRanDry && given && out.frameLength == 0) { break }
            if pcm.count > Int(seconds * 16000 * 2) + 64000 { break }   // never runs away
        }
        var h = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 2)) }
        h.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); h.append(contentsOf: Array("WAVE".utf8))
        h.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        h.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        return h + pcm
    }
}

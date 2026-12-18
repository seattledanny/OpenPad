import Foundation
import AVFoundation

/// v0.7 checks: the auto-tag client (`openpad-test gc`). No engine, no Link, never the real tagger service:
/// an in-process stub HTTP server answers with canned §3 JSON; a dead URL plays "offline".
/// `OPENPAD_GC_LIVE=1` adds one manual run against the real service on 127.0.0.1:8187 (prints, never counted).
extension Smoke {
    @discardableResult public static func runGC() -> Int32 {
        let before = fails
        print("── v0.7 (auto-tag client) ──")
        let fm = FileManager.default
        let tmp = NSTemporaryDirectory() + "mf3d-gc-\(getpid())"
        try? fm.removeItem(atPath: tmp)
        try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["OPENPAD_SUPPORT"] == nil { setenv("OPENPAD_SUPPORT", tmp + "/support", 1) }
        defer { try? fm.removeItem(atPath: tmp) }
        let root = tmp + "/OpenPad Sounds"
        func mk(_ rel: String, _ sec: Double = 0.5, sr: Double = 44100, ch: UInt32 = 2, at base: String? = nil) -> String {
            let p = (base ?? root) + "/" + rel
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            GCTone.write(p, seconds: sec, sr: sr, ch: ch); return p
        }
        func wait(_ s: Double = 10, _ cond: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if cond() { return true }; spin(0.02) }
            return cond()
        }
        func tagsOf(_ p: String) -> SoundTags? { TagIO.read(URL(fileURLWithPath: p)) }
        func short(_ ps: [String]) -> [String] { ps.map { ($0 as NSString).lastPathComponent } }
        let noInfo: (String) -> (kind: String, dur: Double, bpm: Double?, key: String?)? = { p in
            let loop = p.lowercased().contains("/loops/")
            return (kind: loop ? "loop" : "sound", dur: 0.5, bpm: loop ? 120 : nil, key: nil)
        }

        // ── 1. pure helpers ──
        check(AutoTagger.relative(root + "/Video Games/a.wav", root: root) == "Video Games/a.wav"
              && AutoTagger.relative(root + "/a.wav", root: root + "/") == "a.wav", "relative(): inside the library folder")
        check(AutoTagger.relative(tmp + "/OpenPad Sounds2/a.wav", root: root) == nil && AutoTagger.relative(tmp + "/a.wav", root: root) == nil
              && AutoTagger.relative(root + "/../x.wav", root: root) == nil && AutoTagger.relative(root, root: root) == nil
              && AutoTagger.relative(root + "/a.wav", root: "") == nil, "relative(): outside / look-alike prefix / .. / root itself / no folder → nil")
        check(AutoTagger.inAppBundle("/Applications/OpenPad.app/Contents/Resources/samples/x.wav") && !AutoTagger.inAppBundle(root + "/x.wav")
              && !AutoTagger.inAppBundle(root + "/My.apple/x.wav"), "inAppBundle(): .app paths only")
        check(AutoTagger.libraryName("/x/come_back-here  1.wav") == "Come back here 1", "libraryName(): Library naming (_ - → spaces)")
        check(AutoTagger.singular("Video Games") == "video game" && AutoTagger.singular("Scratches") == "scratch"
              && AutoTagger.singular("DJ Classics") == "dj classic" && AutoTagger.singular("Hooks") == "hook"
              && AutoTagger.singular("Crowd") == "crowd" && AutoTagger.singular("DJ FX") == "dj fx" && AutoTagger.singular("Bass") == "bass",
              "singular(): folder words match the search chips")
        let al = ["sk": "shadow klash", "horn": "air horn", "quiz show": "game show"]
        var lf = AutoTagger.localFields(path: root + "/Video Games/Shadow Klash Final Blow.wav", rel: "Video Games/Shadow Klash Final Blow.wav",
                                        kind: "sound", t: SoundTags(), aliases: al)
        check((lf["name"] as? String) == "Shadow Klash Final Blow" && (lf["tags"] as? [String]) == ["video game", "shadow klash"] && lf["type"] == nil,
              "localFields(): name, folder tag, alias-value phrase in the name (\(lf))")
        lf = AutoTagger.localFields(path: root + "/SK Crispy.wav", rel: "SK Crispy.wav", kind: "sound", t: SoundTags(), aliases: al)
        check((lf["tags"] as? [String]) == ["shadow klash"], "localFields(): alias key word in the name → its value")
        lf = AutoTagger.localFields(path: root + "/loops/Drums 120.wav", rel: "loops/Drums 120.wav", kind: "loop", t: SoundTags(), aliases: al)
        let lfA = AutoTagger.localFields(path: root + "/Hook A Cappella.wav", rel: "Hook A Cappella.wav", kind: "loop", t: SoundTags(), aliases: al)
        check((lf["type"] as? String) == "loop" && (lfA["type"] as? String) == "acapella", "localFields(): loop kind → loop, 'a cappella' → acapella")
        var song = SoundTags(); song.known = ["title": "Sunset Groove", "artist": "Nova Lane", "genre": "Hip-Hop"]; song.name = "Mine"
        lf = AutoTagger.localFields(path: root + "/Hot.wav", rel: "Hot.wav", kind: "sound", t: song, aliases: al)
        check(lf["name"] == nil && (lf["source"] as? String) == "Nova Lane" && ((lf["tags"] as? [String]) ?? []).contains("hip-hop"),
              "localFields(): blank fields only, artist → source, genre → tag")

        // ── 2. 16 kHz mono s16 WAV export ──
        let w1 = mk("wavtest/stereo 1.5s.wav", 1.5, sr: 44100, ch: 2)
        let w2 = mk("wavtest/long 40s.wav", 40, sr: 22050, ch: 1)
        if let d = AutoTagger.wav16k(URL(fileURLWithPath: w1)) {
            let h = GCTone.header(d)
            check(h.riff && h.fmt == 1 && h.ch == 1 && h.rate == 16000 && h.bits == 16 && h.byteRate == 32000,
                  "wav16k(): RIFF PCM mono 16 kHz s16 header (\(h))")
            check(abs(h.dataBytes - 1.5 * 32000) <= 64 && d.count == 44 + Int(h.dataBytes), "wav16k(): 1.5 s stereo 44.1k → 48000 data bytes (\(Int(h.dataBytes)))")
            check(GCTone.peak(d) > 3000, "wav16k(): tone survives the downmix (peak \(GCTone.peak(d)))")
        } else { check(false, "wav16k(): export failed") }
        if let d = AutoTagger.wav16k(URL(fileURLWithPath: w2)) {
            let h = GCTone.header(d)
            check(abs(h.dataBytes - 30 * 32000) <= 64, "wav16k(): 40 s file → first 30 s only (\(Int(h.dataBytes)) bytes)")
            let back = tmp + "/back.wav"; try? d.write(to: URL(fileURLWithPath: back))
            let f = try? AVAudioFile(forReading: URL(fileURLWithPath: back))
            check(f != nil && f!.fileFormat.sampleRate == 16000 && f!.fileFormat.channelCount == 1 && abs(Int(f!.length) - 480000) <= 32,
                  "wav16k(): AVAudioFile reads it back (16 kHz mono, 480000 frames)")
        } else { check(false, "wav16k(): long export failed") }
        check(AutoTagger.wav16k(URL(fileURLWithPath: tmp + "/nope.wav")) == nil, "wav16k(): missing file → nil")

        // ── 3. eligibility ──
        let mkA = mk("Video Games/Come Back Here 1.wav"), mkB = mk("Video Games/Shadow Klash Finish Them.wav")
        // the library's own alias (made-up test franchise, not a built-in default) drives the alias-value tag on mkB
        check((try? Data(#"{"schema":1,"aliases":{"sk":"shadow klash"},"items":[]}"#.utf8).write(to: URL(fileURLWithPath: root + "/_tags.json"))) != nil,
              "library _tags.json with alias sk written")
        let loopP = mk("loops/Drums 120.wav", 1.0)
        let musicP = mk("DJ FX/Music Bed.wav")
        let errP = mk("DJ FX/Err Thing.wav")
        let userP = mk("Video Games/User Owned.wav")
        let outside = mk("outside.wav", at: tmp + "/elsewhere")
        let bundle = mk("OpenPad.app/Contents/Resources/samples/kick.wav")   // inside the folder, but an .app
        let big = root + "/big.wav"
        fm.createFile(atPath: big, contents: nil)
        if let h = FileHandle(forWritingAtPath: big) { try? h.truncate(atOffset: 201 * 1024 * 1024); try? h.close() }
        let long = mk("long 16min.wav", 16 * 60 + 1, sr: 8000, ch: 1)
        let txt = root + "/notes.txt"; fm.createFile(atPath: txt, contents: Data("x".utf8))
        let probe = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:1") }, folder: { root }, info: noInfo, onTags: { _, _ in }, onStatus: { _ in },
                               queueFile: URL(fileURLWithPath: tmp + "/q-probe.json"), tick: 30, backoffMax: 300, timeout: 5, autoStart: false)
        check(probe.eligible(mkA, root: root) && probe.eligible(loopP, root: root), "eligible(): wav inside the folder")
        check(!probe.eligible(outside, root: root), "eligible(): outside the folder → skipped")
        check(!probe.eligible(bundle, root: root), "eligible(): app-bundle path → skipped")
        check(!probe.eligible(big, root: root), "eligible(): > 200 MB → skipped")
        check(!probe.eligible(long, root: root), "eligible(): > 15 min → skipped")
        check(!probe.eligible(txt, root: root) && !probe.eligible(root + "/missing.wav", root: root), "eligible(): not audio / missing → skipped")

        // v1 file: a copy of the tag I/O fixture if there, else one written here as v1.
        var v1P = root + "/Video Games/Crispy v1.wav"
        let fixMK = TestFixtures.root + "/Video Games/Crispy.wav"
        var v1From = "made here"
        if fm.fileExists(atPath: fixMK), (try? fm.copyItem(atPath: fixMK, toPath: root + "/Video Games/Crispy.wav")) != nil,
           tagsOf(root + "/Video Games/Crispy.wav")?.version == 1 {
            v1P = root + "/Video Games/Crispy.wav"; v1From = "tag I/O fixture"
        } else {
            _ = mk("Video Games/Crispy v1.wav")
            var t = SoundTags(); t.version = 1; t.name = "Crispy"; t.source = "Shadow Klash"; t.tags = ["video game"]
            try? TagIO.write(URL(fileURLWithPath: v1P), t, folder: "Video Games")
        }
        let v1Before = tagsOf(v1P)
        check(v1Before?.version == 1, "v1 test file reads as v1 (\(v1From))")
        var ut = SoundTags(); ut.applyUser(["source": "User Source"]); try? TagIO.write(URL(fileURLWithPath: userP), ut, folder: "Video Games")

        // ── 4. local pass + offline backoff (dead URL) + persisted queue ──
        var tagsMain = true, statusMain = true, tagged: [String] = []
        let qOff = URL(fileURLWithPath: tmp + "/support/q-off.json")
        let off = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:1", token: "t") }, folder: { root }, info: noInfo,
                             onTags: { p, _ in tagsMain = tagsMain && Thread.isMainThread; tagged.append(p) },
                             onStatus: { _ in statusMain = statusMain && Thread.isMainThread },
                             queueFile: qOff, tick: 30, backoffMax: 300, timeout: 5, autoStart: false)
        let t0 = Date()
        off.enqueue([mkA, mkB, loopP, musicP, errP, userP, outside, bundle, big, long, v1P, mkA])
        check(Date().timeIntervalSince(t0) < 0.05, "enqueue() returns at once (never blocks main)")
        check(wait(15) { (off.status["state"] as? String) == "offline" && !off.testInFlight }, "dead URL → state offline (\(off.status))")
        let e1 = off.testEntries
        check(Set(e1.map(\.path)) == Set([mkA, mkB, loopP, musicP, errP, userP]) && e1.count == 6,
              "queue: 6 kept (outside, app bundle, >200 MB, >15 min, v1, duplicate dropped) (\(short(e1.map(\.path))))")
        check(e1.allSatisfy { $0.stage == "remote" }, "local pass done for all before the remote pass")
        let ta = tagsOf(mkA)
        check(ta?.version == 2 && ta?.name == "Come Back Here 1" && (ta?.tags ?? []).contains("video game")
              && ta?.status["said"] == "pending" && ta?.status["ai"] == "pending" && (ta?.auto ?? []).contains("name"),
              "local pass (offline): name, folder tag, status said/ai pending, auto marked (\(ta?.json ?? [:]))")
        check(tagsOf(mkB).map { $0.tags.contains("shadow klash") } == true, "local pass: 'Shadow Klash' in the name → tag shadow klash")
        check(tagsOf(loopP)?.type == "loop", "local pass: loops/ → type loop")
        check(tagsOf(v1P) == v1Before, "v1 file untouched by the local pass")
        check(tagsOf(outside)?.version == 0 && tagsOf(bundle)?.version == 0, "outside-folder + app-bundle files never written")
        check(tagsOf(userP)?.source == "User Source" && tagsOf(userP)?.name == "User Owned", "local pass keeps the user's source, fills blank name")
        check(tagged.count >= 6 && tagsMain && statusMain, "onTags + onStatus on MAIN (\(tagged.count) onTags)")
        check(off.testBackoff == 30 && (off.status["lastError"] as? String)?.contains("offline") == true, "offline: first backoff 30 s")
        var steps: [Double] = []
        for _ in 0..<4 {
            let n0 = off.sync { off.requests }
            off.kick()
            _ = wait(10) { off.sync { off.requests } > n0 && !off.testInFlight }
            steps.append(off.testBackoff)
        }
        check(steps == [60, 120, 240, 300], "offline backoff doubles to a 5 min cap (\(steps))")
        let reqBefore = off.sync { off.requests }
        off.enqueue([mkA]); spin(0.3)
        check(off.sync { off.requests } == reqBefore && off.testEntries.count == 6, "while backing off: enqueue (dupe) neither sends nor adds")

        let saved = (try? Data(contentsOf: qOff)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? JSON }
        check(((saved?["items"] as? [JSON])?.count ?? 0) == 6, "queue persisted (6 items)")
        if var s = saved, var items = s["items"] as? [JSON] {
            items.append(items[0]); s["items"] = items
            try? JSONSerialization.data(withJSONObject: s).write(to: qOff)
        }
        let re = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:1") }, folder: { root }, info: noInfo, onTags: { _, _ in }, onStatus: { _ in },
                            queueFile: qOff, tick: 30, backoffMax: 300, timeout: 5, autoStart: false)
        let e2 = re.testEntries
        check(e2.count == 6 && e2.map(\.path) == e1.map(\.path) && e2.allSatisfy { $0.stage == "remote" },
              "queue reload: same 6, same order, duplicate line dropped, stage kept")
        check(wait(2) { (re.status["pending"] as? Int) == 6 }, "status.pending after reload = 6")
        let dflt = AutoTagger(settings: { .init(enabled: false) }, folder: { root }, info: noInfo, onTags: { _, _ in }, onStatus: { _ in })
        check(dflt.queueFile == Paths.support.appendingPathComponent("autotag-queue.json") && wait(2) { (dflt.status["state"] as? String) == "off" },
              "default queue = Support/autotag-queue.json (OPENPAD_SUPPORT); disabled → state off")

        // ── 5. stub tagger: canned §3 answers ──
        let errLock = NSLock(); var errCount = 0
        guard let stub = GCStub({ method, path, headers, body in
            guard method == "POST", path == "/tag" else { return (404, Data("{}".utf8)) }
            if headers["x-openpad-token"] != "good" { return (401, Data(#"{"error":"bad token"}"#.utf8)) }
            Thread.sleep(forTimeInterval: 0.05)
            guard let j = (try? JSONSerialization.jsonObject(with: body)) as? JSON, let items = j["items"] as? [JSON] else { return (400, Data()) }
            let files = items.map { $0["file"] as? String ?? "" }
            if files.contains(where: { $0.contains("Poison") }) { return (400, Data(#"{"error":"bad item"}"#.utf8)) }
            if files.contains(where: { $0.contains("Slow") }) { Thread.sleep(forTimeInterval: 2.5) }
            if files.contains(where: { $0.contains("Rerun") }) { Thread.sleep(forTimeInterval: 1.0) }
            var out: [JSON] = []
            for it in items {
                let id = it["id"] as? String ?? "", file = it["file"] as? String ?? ""
                if file.contains("Err") {
                    errLock.lock(); errCount += 1; errLock.unlock()
                    out.append(["id": id, "said": NSNull(), "saidFrom": "none", "music": false, "ai": NSNull(), "error": "claude busy"]); continue
                }
                if file.contains("Music") {
                    out.append(["id": id, "said": "", "saidFrom": "pc", "music": true,
                                "ai": ["name": "Music Bed", "source": "", "publisher": "", "type": "loop", "use": ["transition"], "tags": ["music bed"]],
                                "error": NSNull()])
                    continue
                }
                out.append(["id": id, "said": "Come back here!", "saidFrom": "pc", "music": false,
                            "ai": ["name": "Come Back Here", "source": "Shadow Klash", "publisher": "Neon Forge", "type": "voice line",
                                   "use": ["hype", "comedy"], "tags": ["video game", "shadow klash", "ninja"]], "error": NSNull()])
            }
            return (200, try! JSONSerialization.data(withJSONObject: ["items": out]))
        }) else { check(false, "stub HTTP server failed to start"); return 1 }
        defer { stub.stop() }
        let tokenBox = GCBox("good")
        var onTagsNow: [String: SoundTags] = [:]
        let qOn = URL(fileURLWithPath: tmp + "/support/q-on.json")
        try? fm.copyItem(at: qOff, to: qOn)
        let on = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:\(stub.port)", token: tokenBox.value) }, folder: { root }, info: noInfo,
                            onTags: { p, t in onTagsNow[p] = t }, onStatus: { _ in },
                            queueFile: qOn, tick: 30, backoffMax: 300, timeout: 10, autoStart: false)
        on.kick()
        _ = wait(15) { on.testEntries.count <= 1 && !on.testInFlight && stub.requests.count >= 1 }
        let r0 = stub.requests.first
        let it0 = ((r0.flatMap { (try? JSONSerialization.jsonObject(with: $0.body)) as? JSON })?["items"] as? [JSON]) ?? []
        let a0 = it0.first { ($0["file"] as? String) == "Video Games/Come Back Here 1.wav" }
        let wavB64 = (a0?["audio_b64"] as? String).flatMap { Data(base64Encoded: $0) }
        check(r0?.headers["x-openpad-token"] == "good" && r0?.headers["content-type"] == "application/json" && it0.count == 6,
              "request: token header, JSON, 6 items in one batch")
        check(a0 != nil && (a0?["want"] as? [String]) == ["said", "ai"] && (a0?["folder"] as? String) == "Video Games"
              && (a0?["kind"] as? String) == "sound" && a0?["known"] is JSON && (a0?["id"] as? String)?.hasPrefix("k") == true,
              "request item: id, file (relative), folder, kind, known, want [said, ai]")
        check(wavB64.map { GCTone.header($0).rate == 16000 && GCTone.header($0).ch == 1 && $0.count == 44 + 16000 } == true,
              "request item: audio_b64 = 16 kHz mono WAV of the 0.5 s file")
        let ra = tagsOf(mkA)
        check(ra?.said == "Come back here!" && ra?.status["said"] == "done" && ra?.status["ai"] == "done" && ra?.source == "Shadow Klash"
              && ra?.publisher == "Neon Forge" && ra?.type == "voice line" && ra?.use == ["hype", "comedy"],
              "merge: said + ai fields written, status said/ai done (\(ra?.json ?? [:]))")
        check(ra?.name == "Come Back Here" && (ra?.tags ?? []).contains("ninja") && (ra?.tags ?? []).contains("video game"),
              "merge: auto-filled name replaced by the AI name, tags unioned")
        check(tagsOf(userP)?.source == "User Source" && tagsOf(userP)?.status["ai"] == "done", "merge: user's source kept (user field never overwritten)")
        check(tagsOf(musicP)?.status["said"] == "none" && (tagsOf(musicP)?.said ?? "") == "", "merge: said \"\" → status.said none")
        check(onTagsNow[mkA]?.said == "Come back here!", "onTags fired with the merged tags")
        check(on.testEntries.map(\.path) == [errP] && on.testEntries.first?.tries == 1 && tagsOf(errP)?.status["ai"] == "pending",
              "item error → 1 try counted, file stays queued")
        check((on.status["done"] as? Int) == 5 && (on.status["lastOK"] as? Double) != nil, "status: done 5, lastOK set (\(on.status))")
        on.kick(); _ = wait(10) { on.testEntries.first?.tries == 2 && !on.testInFlight }
        on.kick(); _ = wait(10) { on.testEntries.isEmpty && !on.testInFlight }
        _ = wait(5) { tagsOf(errP)?.status["ai"] == "failed" }
        errLock.lock(); let errN = errCount; errLock.unlock()
        check(on.testEntries.isEmpty && tagsOf(errP)?.status["ai"] == "failed" && errN == 3,
              "3 failures → status.ai failed, out of the queue (\(tagsOf(errP)?.status ?? [:]))")
        let reqN = stub.requests.count
        on.kick(); spin(0.4)
        check(stub.requests.count == reqN, "failed file not retried by kick (only by the next Rescan)")
        on.enqueue([errP])
        _ = wait(10) { stub.requests.count > reqN && !on.testInFlight }
        check(stub.requests.count == reqN + 1 && tagsOf(errP)?.status["ai"] == "pending", "Rescan (enqueue) retries the failed file")
        for _ in 0..<3 where !on.testEntries.isEmpty { on.kick(); _ = wait(10) { !on.testInFlight && on.sync { on.requests } > 0 }; spin(0.1) }
        _ = wait(5) { on.testEntries.isEmpty }

        on.enqueue([v1P]); spin(0.4); _ = wait(5) { !on.testInFlight }
        check(tagsOf(v1P) == v1Before && !on.testEntries.contains { $0.path == v1P }, "v1 file enqueued → skipped, untouched")
        let beforeForce = stub.requests.count
        on.enqueue([mkB], force: true)
        _ = wait(10) { stub.requests.count > beforeForce && !on.testInFlight && !on.testEntries.contains { $0.path == mkB } }
        check(stub.requests.count == beforeForce + 1 && tagsOf(mkB)?.status["ai"] == "done", "force (tagAuto) re-runs a done file")

        // ── 6. batches ≤ 10, one in flight ──
        var many: [String] = []
        for i in 0..<23 { many.append(mk("Batch/Sound \(i).wav", 0.2)) }
        let startN = stub.requests.count
        stub.resetMax()
        on.enqueue(many)
        _ = wait(30) { on.testEntries.isEmpty && !on.testInFlight && stub.requests.count >= startN + 3 }
        let sizes = stub.requests.dropFirst(startN).map { r in (((try? JSONSerialization.jsonObject(with: r.body)) as? JSON)?["items"] as? [JSON])?.count ?? 0 }
        check(sizes == [10, 10, 3], "23 files → batches [10, 10, 3] (\(sizes))")
        check(stub.maxActive == 1, "one request in flight at a time (max \(stub.maxActive))")
        check(many.allSatisfy { tagsOf($0)?.status["ai"] == "done" }, "all 23 tagged")
        check(on.nextBatch().isEmpty, "nextBatch(): empty queue → nothing")

        // ── 7. 401 / 403 / 503 ──
        tokenBox.value = "bad"
        let bad = mk("Video Games/Bad Token.wav")
        on.enqueue([bad])
        check(wait(10) { (on.status["state"] as? String) == "error" } && (on.status["lastError"] as? String) == "tagger refused the app (token)"
              && on.testEntries.map(\.path) == [bad], "401 → state error, lastError text, file kept in the queue (\(on.status))")
        tokenBox.value = "good"
        on.kick()
        _ = wait(10) { on.testEntries.isEmpty && !on.testInFlight }
        check((on.status["state"] as? String) == "idle" && tagsOf(bad)?.status["ai"] == "done", "after the token is fixed: kick → tagged, idle")
        stub.forceCode = 403
        let bad2 = mk("Video Games/Bad IP.wav"); on.enqueue([bad2])
        check(wait(10) { (on.status["state"] as? String) == "error" }, "403 → state error")
        stub.forceCode = 503
        on.kick()
        check(wait(10) { (on.status["state"] as? String) == "offline" && !on.testInFlight } && on.testEntries.count == 1 && on.testBackoff == 30,
              "503 → offline, queue kept, backoff 30 s")
        stub.forceCode = nil
        on.kick(); _ = wait(10) { on.testEntries.isEmpty && !on.testInFlight }
        check(tagsOf(bad2)?.status["ai"] == "done", "back online: kick → queued file tagged")

        // 404 / junk = wrong server: error, nobody loses a try.
        stub.forceCode = 404
        let w404 = mk("Video Games/Wrong URL.wav"); on.enqueue([w404])
        check(wait(10) { (on.status["state"] as? String) == "error" && !on.testInFlight }
              && ((on.status["lastError"] as? String) ?? "").contains("not understood") && on.testEntries.first?.tries == 0,
              "404 → state error, no try counted (\(on.status))")
        stub.forceCode = nil
        on.kick(); _ = wait(10) { on.testEntries.isEmpty && !on.testInFlight }

        // 400 on a batch → split into single files; only the bad one loses tries.
        let poison = mk("Video Games/Poison.wav"), g1 = mk("Video Games/Good One.wav"), g2 = mk("Video Games/Good Two.wav")
        let n400 = stub.requests.count
        on.enqueue([poison, g1, g2])
        _ = wait(10) { tagsOf(g1)?.status["ai"] == "done" && tagsOf(g2)?.status["ai"] == "done" && !on.testInFlight }
        let s400 = stub.requests.dropFirst(n400).map { r in (((try? JSONSerialization.jsonObject(with: r.body)) as? JSON)?["items"] as? [JSON])?.count ?? 0 }
        let pe = on.testEntries.first { $0.path == poison }
        check(s400 == [3, 1, 1, 1] && pe?.tries == 1 && pe?.solo == true && on.testEntries.count == 1,
              "400 on a batch of 3 → split; good files tagged, bad one 1 try (\(s400))")
        on.kick(); _ = wait(10) { on.testEntries.first?.tries == 2 && !on.testInFlight }
        on.kick(); _ = wait(10) { on.testEntries.isEmpty && !on.testInFlight }
        check(wait(5) { tagsOf(poison)?.status["ai"] == "failed" }, "bad file → failed after 3 tries")

        // tagAuto while the file's batch is in flight → re-run after it, no kick needed.
        let rr = mk("Video Games/Rerun Me.wav"), nr = stub.requests.count
        on.enqueue([rr])
        _ = wait(10) { stub.requests.count > nr }
        on.enqueue([rr], force: true)
        _ = wait(15) { stub.requests.count >= nr + 2 && on.testEntries.isEmpty && !on.testInFlight }
        check(stub.requests.count == nr + 2 && tagsOf(rr)?.status["ai"] == "done", "force while in flight → one re-run after the batch")

        // Timeout: one try for the batch, file goes solo, offline.
        let slowT = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:\(stub.port)", token: "good") }, folder: { root }, info: noInfo,
                               onTags: { _, _ in }, onStatus: { _ in },
                               queueFile: URL(fileURLWithPath: tmp + "/q-slow.json"), tick: 30, backoffMax: 300, timeout: 1, autoStart: false)
        let slow = mk("Video Games/Slow One.wav")
        slowT.enqueue([slow])
        check(wait(10) { (slowT.status["state"] as? String) == "offline" && !slowT.testInFlight }
              && slowT.testEntries.first?.tries == 1 && slowT.testEntries.first?.solo == true && slowT.testBackoff == 30,
              "request timeout → offline, 1 try, file sent alone next time (\(slowT.status))")
        spin(2)   // let the stub's slow thread finish

        // ── 8. live service (manual, never counted) ──
        if ProcessInfo.processInfo.environment["OPENPAD_GC_LIVE"] != nil,
           let tok = try? String(contentsOfFile: NSHomeDirectory() + "/.config/openpad-tagger/token", encoding: .utf8) {
            let live = ProcessInfo.processInfo.environment["OPENPAD_GC_LIVE_FILE"].map { src -> String in
                let p = root + "/Live/" + (src as NSString).lastPathComponent
                try? fm.createDirectory(atPath: root + "/Live", withIntermediateDirectories: true); try? fm.copyItem(atPath: src, toPath: p); return p
            } ?? mk("Live/Come Back Here Live.wav", 1.0)
            let lv = AutoTagger(settings: { .init(enabled: true, url: "http://127.0.0.1:8187", token: tok.trimmingCharacters(in: .whitespacesAndNewlines)) },
                                folder: { root }, info: noInfo, onTags: { _, _ in }, onStatus: { _ in },
                                queueFile: URL(fileURLWithPath: tmp + "/q-live.json"), tick: 30, backoffMax: 300, timeout: 180, autoStart: false)
            lv.enqueue([live])
            _ = wait(5) { !lv.testEntries.isEmpty }
            _ = wait(200) { (lv.testEntries.isEmpty && !lv.testInFlight) || ["offline", "error"].contains(lv.status["state"] as? String ?? "") }
            print("LIVE status \(lv.status)\nLIVE tags \(tagsOf(live)?.json ?? [:])")
        }

        let n = fails - before
        print(n == 0 ? "gc: ALL PASS" : "gc: \(n) FAILED")
        return n == 0 ? 0 : 1
    }
}

/// A value shared between main and background queues in the checks.
final class GCBox<T> {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

/// Tiny tone files for the checks.
enum GCTone {
    static func write(_ path: String, seconds: Double, sr: Double, ch: UInt32) {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: ch) else { return }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: ch,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        guard let f = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: settings) else { return }
        let total = AVAudioFrameCount(seconds * sr)
        var done: AVAudioFrameCount = 0
        while done < total {
            let n = min(65536, total - done)
            guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { return }
            b.frameLength = n
            for c in 0..<Int(ch) {
                let p = b.floatChannelData![c]
                for i in 0..<Int(n) { p[i] = 0.5 * Float(sin(2 * Double.pi * 440 * Double(Int(done) + i) / sr)) }
            }
            try? f.write(from: b); done += n
        }
    }
    struct Header: CustomStringConvertible {
        var riff = false, fmt = 0, ch = 0, rate = 0, byteRate = 0, bits = 0, dataBytes = 0.0
        var description: String { "riff \(riff) fmt \(fmt) ch \(ch) rate \(rate) bits \(bits) data \(Int(dataBytes))" }
    }
    static func header(_ d: Data) -> Header {
        var h = Header()
        guard d.count >= 44 else { return h }
        let b = [UInt8](d.prefix(44))
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        h.riff = String(bytes: b[0..<4], encoding: .ascii) == "RIFF" && String(bytes: b[8..<12], encoding: .ascii) == "WAVE"
            && String(bytes: b[36..<40], encoding: .ascii) == "data"
        h.fmt = u16(20); h.ch = u16(22); h.rate = u32(24); h.byteRate = u32(28); h.bits = u16(34); h.dataBytes = Double(u32(40))
        return h
    }
    static func peak(_ d: Data) -> Int {
        var m = 0
        let pcm = Data(d.dropFirst(44))
        pcm.withUnsafeBytes { (p: UnsafeRawBufferPointer) in for v in p.bindMemory(to: Int16.self) { m = max(m, abs(Int(v))) } }
        return m
    }
}

/// In-process HTTP/1.1 stub (POSIX sockets on 127.0.0.1, a thread per connection so overlap would show in maxActive).
final class GCStub {
    struct Req { let method: String, path: String, headers: [String: String], body: Data }
    let port: UInt16
    private let fd: Int32
    private let handler: (String, String, [String: String], Data) -> (Int, Data)
    private let lock = NSLock()
    private var _reqs: [Req] = [], active = 0, _maxActive = 0, _force: Int?
    var requests: [Req] { lock.lock(); defer { lock.unlock() }; return _reqs }
    var maxActive: Int { lock.lock(); defer { lock.unlock() }; return _maxActive }
    var forceCode: Int? {
        get { lock.lock(); defer { lock.unlock() }; return _force }
        set { lock.lock(); _force = newValue; lock.unlock() }
    }
    func resetMax() { lock.lock(); _maxActive = 0; lock.unlock() }

    init?(_ handler: @escaping (String, String, [String: String], Data) -> (Int, Data)) {
        self.handler = handler
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var one: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = 0; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0, listen(s, 16) == 0 else { close(s); return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        fd = s; port = UInt16(bigEndian: a.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { return }
                guard let self = self else { close(c); return }
                Thread.detachNewThread { self.serve(c) }
            }
        }
    }
    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var buf = Data(), tmp = [UInt8](repeating: 0, count: 65536)
        var headEnd: Range<Data.Index>?
        while headEnd == nil {
            let n = recv(c, &tmp, tmp.count, 0); if n <= 0 { return }
            buf.append(tmp, count: n); headEnd = buf.range(of: Data("\r\n\r\n".utf8))
        }
        let head = String(decoding: buf[..<headEnd!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = head.first?.split(separator: " ") ?? []
        var headers: [String: String] = [:]
        for l in head.dropFirst() {
            if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
        }
        let want = Int(headers["content-length"] ?? "0") ?? 0
        var body = Data(buf[headEnd!.upperBound...])
        while body.count < want { let n = recv(c, &tmp, tmp.count, 0); if n <= 0 { break }; body.append(tmp, count: n) }
        let method = first.count > 0 ? String(first[0]) : "", path = first.count > 1 ? String(first[1]) : ""
        lock.lock(); active += 1; _maxActive = max(_maxActive, active)
        _reqs.append(Req(method: method, path: path, headers: headers, body: body)); let force = _force; lock.unlock()
        let (code, out) = force.map { ($0, Data(#"{"error":"forced"}"#.utf8)) } ?? handler(method, path, headers, body)
        lock.lock(); active -= 1; lock.unlock()
        var resp = Data("HTTP/1.1 \(code) X\r\nContent-Type: application/json\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n".utf8)
        resp.append(out)
        _ = resp.withUnsafeBytes { send(c, $0.baseAddress, resp.count, 0) }
    }
}

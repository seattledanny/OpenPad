import Foundation

// LEAD (v0.7): engine-level checks for tags + auto-tag + loadBank on a copy of the fixture library.
//   openpad-test g          offline part (dead tagger URL) + live part when the tagger answers (~/.config/openpad-tagger/token)
//   OPENPAD_G_LIVE=0        skip the live part
extension Smoke {
    public static func runG() -> Int32 {
        setenv("OPENPAD_SIM", "1", 1)
        setenv("OPENPAD_PORT_SUFFIX", " g\(getpid())", 1)
        let tmp = NSTemporaryDirectory() + "mf3d-g-\(getpid())", fm = FileManager.default
        try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("OPENPAD_SUPPORT", tmp, 1)
        defer { try? fm.removeItem(atPath: tmp) }
        print(" OpenPad v0.7 lead checks (g) \(versionLabel)")
        let src = TestFixtures.root
        let lib = tmp + "/lib/OpenPad Sounds"
        guard (try? fm.createDirectory(atPath: tmp + "/lib", withIntermediateDirectories: true)) != nil,
              (try? fm.copyItem(atPath: src, toPath: lib)) != nil else { check(false, "fixtures copied (run tools/make-fixtures.py)"); return 1 }
        check(true, "fixtures copied")

        let e = Engine()
        e.cfg.set("autotag", ["enabled": true, "url": "http://127.0.0.1:1", "token": "x"])   // offline first
        e.cfg.set("library", ["folder": lib])
        e.refreshTaggerEnv()
        e.rescanLibrary()
        func wait(_ s: Double, _ ok: () -> Bool) -> Bool { let end = Date().addingTimeInterval(s); while Date() < end { if ok() { return true }; spin(0.1) }; return ok() }
        func item(_ name: String) -> Library.Item? { e.library.items.first { $0.name == name } }
        check(wait(20) { e.library.items.count >= 89 && e.library.index != nil }, "fixture library scanned (\(e.library.items.count) items)")

        // 1. tags read from the files
        let goh = item("Come back here 1") ?? item("Come Back Here 1")
        check(goh?.tags?.version == 1 && goh?.tags?.source == "Shadow Klash" && goh?.folder == "Video Games", "v1 file: source Shadow Klash, folder Video Games (\(goh?.tags?.source ?? "nil"), \(goh?.folder ?? "nil"))")
        let mk = e.library.items.filter { $0.tags?.source == "Shadow Klash" }
        check(mk.count == 5, "5 Shadow Klash sounds tagged in the files (\(mk.count))")
        check(e.library.index?.aliases["sk"] == "shadow klash", "aliases: sk → shadow klash")
        var lj = e.libraryJSON(e.library.json)
        check((lj["items"] as? [JSON])?.first?["t"] != nil && lj["aliases"] is JSON && lj["autotag"] is JSON && lj["saved"] is [JSON], "library json has t, aliases, autotag, saved")
        check(fm.fileExists(atPath: lib + "/_tags.json"), "_tags.json written")

        // 2. untagged files: local pass offline (said/ai pending), v1 never touched
        let speech = e.library.items.first { $0.file == "Come Back Here Speech.wav" }
        check(wait(20) { (e.library.items.first { $0.file == "Come Back Here Speech.wav" })?.tags?.version == 2 },
              "untagged file gets the local pass offline")
        let sp = speech.flatMap { TagIO.read(URL(fileURLWithPath: $0.path)) }
        check(sp?.status["ai"] == "pending" && sp?.auto.isEmpty == false, "local pass written in the file: ai pending, auto fields marked (\(sp?.status ?? [:]))")
        let song = e.library.items.first { $0.file.hasSuffix(".mp3") }.flatMap { TagIO.read(URL(fileURLWithPath: $0.path)) }
        check(song?.known["title"] != nil && song?.known["title"] != "", "song keeps its own title (\(song?.known["title"] ?? "nil"))")
        check(TagIO.read(URL(fileURLWithPath: goh?.path ?? ""))?.version == 1, "v1 file left as v1 by auto-tag")
        _ = wait(8) { ["offline", "error"].contains(e.autotagger.status["state"] as? String ?? "") }
        check(["offline", "error"].contains(e.autotagger.status["state"] as? String ?? ""), "dead tagger → status offline (\(e.autotagger.status["state"] ?? "nil"))")

        // 3. User's edit → file; survives rename + move
        guard let crispy = item("Crispy") else { check(false, "Crispy in the list"); return 1 }
        var tagged: JSON?
        let view = GView { if $0["kind"] as? String == "tagged" { tagged = $0 } }
        e.ui = view
        e.command(["cmd": "tagSet", "path": crispy.path, "patch": ["use": ["comedy", "win", "karaoke"]]])
        check(wait(5) { tagged != nil } && tagged?["ok"] as? Bool == true, "tagSet → tagged ok")
        let tt = TagIO.read(URL(fileURLWithPath: crispy.path))
        check(tt?.use == ["comedy", "win", "karaoke"] && tt?.user.contains("use") == true, "edit written to the file, use is the user's")
        e.command(["cmd": "tagSet", "path": "/tmp/not-in-library.wav", "patch": ["use": ["x"]]])
        check(wait(2) { tagged?["ok"] as? Bool == false }, "tagSet outside the library refused")
        let moved = lib + "/Moved Here/Crispy Renamed.wav"
        try? fm.createDirectory(atPath: lib + "/Moved Here", withIntermediateDirectories: true)
        check((try? fm.moveItem(atPath: crispy.path, toPath: moved)) != nil, "rename + move Crispy")
        e.rescanLibrary()
        check(wait(20) { e.library.items.contains { $0.path.hasSuffix("Crispy Renamed.wav") } }, "rescan finds the moved file")
        let mv = e.library.items.first { $0.path.hasSuffix("Crispy Renamed.wav") }
        check(mv?.tags?.use == ["comedy", "win", "karaoke"] && mv?.tags?.source == "Shadow Klash" && mv?.folder == "Moved Here",
              "tags survive rename + move (\(mv?.tags?.use ?? []), folder \(mv?.folder ?? "nil"))")

        // 4. saved search + loadBank + undo
        e.command(["cmd": "savedSearch", "op": "add", "name": "Raffle", "q": "", "chip": "Raffle"])
        lj = e.libraryJSON(e.library.json)
        check((lj["saved"] as? [JSON])?.first?["name"] as? String == "Raffle", "saved search stored")
        let before = (0..<16).map { e.cfg.pad(3, $0)["type"] as? String ?? "" }
        let paths = Array(e.library.items.filter { $0.tags != nil }.prefix(16).map(\.path))
        e.command(["cmd": "loadBank", "bank": 3, "paths": paths])
        let names = (0..<16).map { e.cfg.pad(3, $0)["file"] as? String ?? "" }
        check(names == paths, "loadBank: 16 files on bank 3 in order")
        e.command(["cmd": "undoLoadBank"])
        check((0..<16).map { e.cfg.pad(3, $0)["type"] as? String ?? "" } == before, "undoLoadBank puts bank 3 back")
        e.command(["cmd": "savedSearch", "op": "remove", "name": "Raffle"])
        check(((e.cfg.root["library"] as? JSON)?["saved"] as? [JSON])?.isEmpty == true, "saved search removed")

        // 5. LIVE (done test): new untagged speech clip + Rescan → said + type + use within a minute (tagger)
        let tokFile = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/openpad-tagger/token")
        if ProcessInfo.processInfo.environment["OPENPAD_G_LIVE"] == "1", let tok = try? String(contentsOf: tokFile).trimmingCharacters(in: .whitespacesAndNewlines) {
            let clip = lib + "/untagged/Finish Them Clip.wav"
            let say = Process(); say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-o", clip, "--data-format=LEI16@16000", "Finish them!"]; try? say.run(); say.waitUntilExit()
            e.cfg.set("autotag", ["enabled": true, "url": ProcessInfo.processInfo.environment["OPENPAD_TAGGER_URL"] ?? "http://127.0.0.1:8187", "token": tok])
            let t0 = Date()
            e.rescanLibrary()
            let ok = wait(60) { TagIO.read(URL(fileURLWithPath: clip))?.status["ai"] == "done" }
            let t = TagIO.read(URL(fileURLWithPath: clip))
            print(String(format: "  live: %.1f s · said %@ · type %@ · use %@ · source %@", Date().timeIntervalSince(t0), t?.said ?? "nil", t?.type ?? "nil",
                         (t?.use ?? []).joined(separator: ","), t?.source ?? "nil"))
            check(ok && (t?.said ?? "").lowercased().contains("finish") && !(t?.type ?? "").isEmpty && !(t?.use ?? []).isEmpty,
                  "LIVE: new untagged clip + Rescan → said + type + use in < 60 s")
            let row = { e.library.items.first { $0.file == "Finish Them Clip.wav" } }
            check(wait(5) { row()?.tags?.status["ai"] == "done" }, "LIVE: library row updated (\(row()?.path ?? "no row") · \(row()?.tags?.status ?? [:]))")
            check(wait(5) { (try? String(contentsOfFile: lib + "/_tags.json"))?.contains("Finish Them Clip") == true }, "LIVE: index updated")
        } else { print("  (live part skipped)") }

        e.audio.stopAll(); spin(0.2)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }
}

/// Test view: catches events.
final class GView: EngineView {
    let onEvent: (JSON) -> Void
    init(_ f: @escaping (JSON) -> Void) { onEvent = f }
    func update(_ state: JSON) {}
    func live(_ live: JSON) {}
    func library(_ lib: JSON) {}
    func event(_ ev: JSON) { onEvent(ev) }
    func chooseFile(_ done: @escaping (String?) -> Void) { done(nil) }
    func chooseFolder(_ done: @escaping (String?) -> Void) { done(nil) }
}

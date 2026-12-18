import Foundation

// v0.8 checks: saved mappings / layouts / devices, .openpad export + import, sound matching, bad files.
//   openpad-test h      (pure: temp support folder, temp sound files, no MIDI, no audio)
extension Smoke {
    @discardableResult public static func runH() -> Int32 {
        let before = fails, fm = FileManager.default
        let ownSupport = ProcessInfo.processInfo.environment["OPENPAD_SUPPORT"] == nil
        if ownSupport { setenv("OPENPAD_SUPPORT", NSTemporaryDirectory() + "openpad-h-\(getpid())", 1) }
        defer { if ownSupport { try? fm.removeItem(at: Paths.support) } }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "openpad-h-work-\(getpid())", isDirectory: true)
        var expectFailLater: [(URL, String)] = []
        try? fm.removeItem(at: tmp); try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        print(" OpenPad v0.8 store + share checks (h) \(versionLabel) · support \(Paths.support.path)")

        // 1. store basics
        check(Store.slug("My MF3D — Party Night!") == "my-mf3d-party-night" && Store.slug("  ") == "untitled" && Store.slug("../../etc") == "etc", "slug: safe file ids")
        let (m1, e1) = Store.write("mapping", ["name": "Party", "device": "mf3d", "sides": ["left-1": ["job": "shift"]], "controls": [:] as JSON])
        let (m2, _) = Store.write("mapping", ["name": "Party", "device": "mf3d", "sides": [:] as JSON])
        check(m1 == "party" && m2 == "party-2" && e1.isEmpty, "same name twice → party, party-2 (\(m1 ?? "nil"), \(m2 ?? "nil"))")
        check(Store.write("mapping", ["name": "Bad", "device": "mf3d", "sides": ["x": ["job": "explode"]]]).0 == nil, "unknown side job rejected")
        check(Store.write("mapping", ["name": "x", "device": "mf3d"], id: "../evil").0 == nil, "path-like id rejected")
        check(Store.rename("mapping", "party", to: "Party (big room)") && Store.read("mapping", "party")?["name"] as? String == "Party (big room)", "rename keeps the id, changes the name")
        check(Store.list("mapping").count == 2, "list: 2 mappings")
        check(Store.delete("mapping", "party-2") && Store.read("mapping", "party-2") == nil && Store.list("mapping").count == 1, "delete → trash")
        check(((try? fm.contentsOfDirectory(atPath: Store.trash.path)) ?? []).contains { $0.hasPrefix("mapping-party-2-") }, "deleted file kept in trash")

        // 2. profiles: verified, sources, controls
        var pj = Store.readJSON(Profiles.shippedDir.appendingPathComponent("synido-tempopad.json")) ?? [:]
        check(Profile(pj)?.verified == (pj["learned"] as? Bool ?? false), "old profile: verified = learned")
        pj["id"] = "test-knobs"; pj["verified"] = false; pj["sources"] = ["https://example.com/chart.pdf"]
        pj["controls"] = [["key": "knob-1", "kind": "knob", "ch": 1, "cc": 70, "label": "K1"], ["key": "fader-1", "kind": "fader", "ch": 1, "cc": 71]]
        let kp = Profile(pj)
        check(kp?.verified == false && kp?.controls.count == 2 && kp?.control(ch: 1, note: nil, cc: 71)?.key == "fader-1" && kp?.sources.count == 1, "controls + sources + verified parsed")
        var bad = pj; bad["controls"] = [["key": "k", "kind": "wheel", "ch": 0, "cc": 300]]
        check(!Profile.validate(bad).isEmpty, "bad control rejected")
        if let firstPad = (pj["pads"] as? [Any])?.compactMap({ $0 as? JSON }).first {
            var clash = pj; clash["controls"] = [["key": "k", "kind": "button", "ch": firstPad["ch"] as? Int ?? 1, "note": firstPad["note"] as? Int ?? 36]]
            if firstPad["note"] != nil { check(!Profile.validate(clash).isEmpty, "control with a pad's message rejected") }
        }

        // 3. mapping round trip on a real config (shipped default: MF3D)
        let cfg = Config(); cfg.saveNow()
        let d = cfg.viewId, pid = cfg.profile(d)?.id ?? ""
        let snap = cfg.mappingSnapshot(d, name: "Mine")
        let sideKey = cfg.profile(d)?.sides.first?.key ?? "left-0"
        var changed = snap; var sides = snap["sides"] as? JSON ?? [:]; sides[sideKey] = ["job": "stopAll", "name": "Panic", "press": "Tap"]; sides["not-a-button"] = ["job": "shift"]; changed["sides"] = sides
        let w = cfg.applyMapping(changed, device: d)
        check((cfg.sides(d)[sideKey])?["name"] as? String == "Panic" && cfg.sides(d)["not-a-button"] == nil, "mapping applied; unknown button skipped")
        check(w.contains { $0.contains("skipped") }, "warning for skipped button (\(w))")
        cfg.setLastMapping(profile: pid, "party")
        check(cfg.lastMapping(profile: pid) == "party", "last mapping remembered per device")
        _ = cfg.applyMapping(snap, device: d)

        // 4. layout snapshot → apply round trip (with a sound file on this Mac)
        let snd = tmp.appendingPathComponent("my sounds", isDirectory: true)
        try? fm.createDirectory(at: snd, withIntermediateDirectories: true)
        let horn = snd.appendingPathComponent("Air Horn 2.wav"), cheer = snd.appendingPathComponent("Crowd Cheer.wav")
        writeWav(horn, seconds: 0.8); writeWav(cheer, seconds: 1.5)
        cfg.setPad(1, 0, ["type": "sound", "name": "Horn", "file": horn.path, "color": "gold"], device: d)
        cfg.setPad(1, 1, ["type": "sound", "name": "Horn again", "file": horn.path, "color": "red"], device: d)
        cfg.setPad(1, 2, ["type": "sound", "name": "Cheer", "file": cheer.path, "color": "lime"], device: d)
        let before4 = cfg.banks(d)
        let info: (String) -> JSON? = { p in p == cheer.path ? ["tags": ["cheer", "crowd", "yay"], "dur": 1.5] : ["dur": 0.8] }
        let lay = cfg.layoutSnapshot(d, name: "Party Starter", info: info)
        let sounds = lay["sounds"] as? JSON ?? [:]
        let b1 = (lay["banks"] as? [JSON])?.first?["pads"] as? [JSON] ?? []
        check(b1.count == cfg.profile(d)?.slots && b1[0]["file"] == nil && b1[0]["sound"] as? String == b1[1]["sound"] as? String, "layout: files → sound ids, same file = same id")
        check(Store.validate("layout", lay).isEmpty, "layout validates (\(Store.validate("layout", lay)))")
        let builtin = sounds.values.compactMap { ($0 as? JSON)?["builtin"] as? String }
        check(!builtin.isEmpty, "built-in sounds kept as built-ins (\(builtin.count))")
        let (lid, le) = Store.write("layout", lay)
        check(lid == "party-starter" && le.isEmpty, "layout saved (\(lid ?? "nil") \(le))")
        cfg.clear(1, 0, device: d); cfg.clear(1, 2, device: d)
        let lw = cfg.applyLayout(Store.read("layout", "party-starter")!, device: d, resolve: Share.resolver(for: Store.read("layout", "party-starter")!))
        check(jsonEq(cfg.banks(d), before4), "load layout → same pads as saved (warnings \(lw))")

        // 5. export without sounds → import on "another Mac" → matched / missing
        let out1 = tmp.appendingPathComponent("Party Starter.openpad")
        do { _ = try Share.export(kind: "layout", item: lay, includeSounds: false, to: out1) } catch { check(false, "export failed: \(error)") }
        check(fm.fileExists(atPath: out1.path), "exported .openpad (no sounds)")
        if let pkg = try? Share.open(out1) {
            let txt = (try? String(contentsOf: pkg.dir.appendingPathComponent("layout.json"), encoding: .utf8)) ?? ""
            if let dump = ProcessInfo.processInfo.environment["OPENPAD_H_DUMP"] {   // cross-check with tools/build-community-index.py
                try? fm.createDirectory(atPath: dump, withIntermediateDirectories: true)
                try? txt.write(toFile: dump + "/layout.json", atomically: true, encoding: .utf8)
                if let m = try? JSONSerialization.data(withJSONObject: Share.itemForValidate("mapping", cfg.mappingSnapshot(d, name: "Club")).merging(["schema": 1]) { $1 }, options: .prettyPrinted) {
                    try? m.write(to: URL(fileURLWithPath: dump + "/mapping.json")) }
            }
            check(!txt.contains(tmp.path) && !txt.contains("\"origin\"") && pkg.includedSounds.isEmpty, "no local paths or audio in the export")
            let other = tmp.appendingPathComponent("their library", isDirectory: true)
            try? fm.createDirectory(at: other, withIntermediateDirectories: true)
            let lib = [Share.Candidate(path: other.path + "/air horn 2.WAV", name: "air horn 2", file: "air horn 2.WAV", dur: 0.8),
                       Share.Candidate(path: other.path + "/Big Crowd Yay.wav", name: "Big Crowd Yay", file: "Big Crowd Yay.wav", dur: 1.6, tags: ["crowd", "cheer", "applause"]),
                       Share.Candidate(path: other.path + "/Kick.wav", name: "Kick", file: "Kick.wav", dur: 0.3, tags: ["drum"])]
            let r = try? Share.importPackage(pkg, lib: lib, soundsDir: tmp.appendingPathComponent("Imported"))
            let byName = Dictionary(uniqueKeysWithValues: (r?.matches ?? []).map { ($0.name, $0) })
            check(byName["Air Horn 2"]?.how == "file name" && byName["Air Horn 2"]?.path == other.path + "/air horn 2.WAV", "match by file name (\(byName["Air Horn 2"].map { "\($0.how) \($0.score)" } ?? "nil"))")
            check(byName["Crowd Cheer"]?.how == "tags" && byName["Crowd Cheer"]?.path?.hasSuffix("Big Crowd Yay.wav") == true, "match by tags (\(byName["Crowd Cheer"].map { "\($0.how) \($0.score)" } ?? "nil"))")
            check(r?.id == "party-starter-2" && r?.kind == "layout", "import saved as a new layout (\(r?.id ?? "nil"))")
            let lib2 = [Share.Candidate(path: "/x/Kick.wav", name: "Kick", file: "Kick.wav", dur: 0.3, tags: ["drum"])]
            let miss = Share.match(layout: pkg.item, in: lib2)
            check(miss.count == 2 && miss.allSatisfy { $0.path == nil && $0.how == "missing" }, "nothing similar → missing list (\(miss.count))")
            pkg.close()
            check(!fm.fileExists(atPath: pkg.dir.path), "temp folder removed on close")
        } else { check(false, "open exported file") }

        // 6. export WITH sounds → import copies them → layout plays from the copies
        let out2 = tmp.appendingPathComponent("With Sounds.openpad")
        do { _ = try Share.export(kind: "layout", item: lay, includeSounds: true, soundPath: Share.resolver(for: lay), to: out2) } catch { check(false, "export with sounds: \(error)") }
        if let pkg = try? Share.open(out2) {
            check(pkg.includedSounds.count == 2 && pkg.manifest["hasSounds"] as? Bool == true, "2 sounds included (built-ins never are) (\(pkg.includedSounds.count))")
            let dst = tmp.appendingPathComponent("Imported")
            let r = try? Share.importPackage(pkg, lib: [], soundsDir: dst)
            check(r?.copiedSounds.count == 2 && (r?.copiedSounds.values.allSatisfy { $0.hasPrefix(dst.path) && fm.fileExists(atPath: $0) } ?? false), "included sounds copied to Imported/")
            let r2 = try? Share.importPackage(pkg, lib: [], soundsDir: dst)
            check(Set(r2?.copiedSounds.values.map { $0 } ?? []) == Set(r?.copiedSounds.values.map { $0 } ?? []), "same file imported twice → reused, not duplicated")
            if let id = r?.id, let saved = Store.read("layout", id) {
                cfg.clear(1, 0, device: d)
                _ = cfg.applyLayout(saved, device: d, resolve: Share.resolver(for: saved))
                check((cfg.pad(1, 0, device: d)["file"] as? String ?? "").hasPrefix(dst.path), "imported layout uses the copied sound")
            } else { check(false, "imported layout stored") }
            pkg.close()
        } else { check(false, "open file with sounds") }

        // 7. mapping + device export / import
        let out3 = tmp.appendingPathComponent("map.openpad"), out4 = tmp.appendingPathComponent("dev.openpad")
        _ = try? Share.export(kind: "mapping", item: cfg.mappingSnapshot(d, name: "Club"), includeSounds: true, to: out3)
        if let pkg = try? Share.open(out3), let r = try? Share.importPackage(pkg, lib: [], soundsDir: tmp) {
            check(r.kind == "mapping" && Store.read("mapping", r.id)?["device"] as? String == pid, "mapping export → import"); pkg.close()
        } else { check(false, "mapping export → import") }
        var dj = pj; dj["id"] = "shared-pad"; dj["name"] = "Shared Pad"; dj["verified"] = true
        let outClash = tmp.appendingPathComponent("clash.openpad")
        var clash = dj; clash["id"] = "mf3d"; clash["name"] = "Fake MF3D"
        _ = try? Share.export(kind: "device", item: clash, includeSounds: false, to: outClash)
        if let pkg = try? Share.open(outClash), let r = try? Share.importPackage(pkg, lib: [], soundsDir: tmp) {
            let ps = Profiles.load()
            check(r.id == "mf3d-2" && ps["mf3d"]?.name == "Midi Fighter 3D" && ps["mf3d-2"]?.verified == false, "device with a shipped id → new id, shipped one untouched, verified false (\(r.id))"); pkg.close()
        } else { check(false, "clashing device import") }
        _ = try? Share.export(kind: "device", item: dj, includeSounds: false, to: out4)
        if let pkg = try? Share.open(out4), let r = try? Share.importPackage(pkg, lib: [], soundsDir: tmp) {
            let ps = Profiles.load()
            check(r.kind == "device" && ps["shared-pad"]?.name == "Shared Pad", "device import → loaded as a profile"); pkg.close()
        } else { check(false, "device export → import") }

        // 7b. a stranger's local paths are dropped on import
        var sneaky = lay; var ss = sneaky["sounds"] as? JSON ?? [:]
        for (k, v) in ss { if var x = v as? JSON, x["builtin"] == nil { x["local"] = "/etc/hosts"; ss[k] = x } }
        sneaky["sounds"] = ss
        let outS = tmp.appendingPathComponent("sneaky.openpad")
        // export strips local itself, so write the zip by hand
        let sj = String(data: try! JSONSerialization.data(withJSONObject: sneaky.merging(["schema": 1]) { $1 }), encoding: .utf8)!
        let sz = makeZip(tmp, "sneaky", files: ["manifest.json": #"{"format":"openpad","kind":"layout","item":"layout.json"}"#, "layout.json": sj])
        _ = outS
        if let pkg = try? Share.open(sz), let r = try? Share.importPackage(pkg, lib: [], soundsDir: tmp), let saved = Store.read("layout", r.id) {
            let res = Share.resolver(for: saved)
            let anyHosts = (saved["sounds"] as? JSON ?? [:]).keys.contains { res($0) == "/etc/hosts" }
            check(!anyHosts, "imported layout can't point a pad at /etc/hosts"); pkg.close()
        } else { check(false, "sneaky layout import") }
        var badB = lay; var sb = badB["sounds"] as? JSON ?? [:]
        if let k = sb.keys.sorted().first, var x = sb[k] as? JSON { x["builtin"] = "../../etc/hosts"; sb[k] = x }
        badB["sounds"] = sb
        check(!Store.validate("layout", badB).isEmpty, "builtin outside samples/ rejected")

        // 8. bad files
        if let evil = ProcessInfo.processInfo.environment["OPENPAD_H_EVIL"] {   // tools/make-evil-zips.py
            for f in ((try? fm.contentsOfDirectory(atPath: evil)) ?? []).sorted() where f.hasSuffix(".openpad") {
                expectFailLater.append((URL(fileURLWithPath: evil + "/" + f), "hand-made bad zip \(f) → refused before unpacking"))
            }
        }
        for (u, w) in expectFailLater { do { let p = try Share.open(u); p.close(); check(false, w) } catch { check(true, "\(w) (\(error))") } }
        func expectFail(_ u: URL, _ what: String) {
            do { let p = try Share.open(u); p.close(); check(false, what) } catch { check(true, "\(what) (\(error))") }
        }
        let notZip = tmp.appendingPathComponent("fake.openpad"); try? Data("hello".utf8).write(to: notZip)
        expectFail(notZip, "not a zip → refused")
        expectFail(makeZip(tmp, "nomanifest", files: ["layout.json": "{}"]), "zip without manifest → refused")
        expectFail(makeZip(tmp, "badkind", files: ["manifest.json": #"{"format":"openpad","kind":"virus","item":"virus.json"}"#]), "unknown kind → refused")
        expectFail(makeZip(tmp, "newer", files: ["manifest.json": #"{"format":"openpad","schema":99,"kind":"mapping","item":"mapping.json"}"#,
                                                 "mapping.json": #"{"kind":"mapping","name":"x","device":"mf3d"}"#]), "newer schema → refused")
        expectFail(makeZip(tmp, "itempath", files: ["manifest.json": #"{"format":"openpad","kind":"mapping","item":"../../x.json"}"#]), "item path outside → refused")
        expectFail(makeZip(tmp, "link", files: ["manifest.json": #"{"format":"openpad","kind":"mapping","item":"mapping.json"}"#], link: ("mapping.json", "/etc/hosts")), "symlink inside → refused")
        let evil: JSON = ["kind": "layout", "name": "e", "grid": ["rows": 1, "cols": 1], "banks": [["n": 1, "name": "b", "pads": [["type": "sound", "sound": "s1"]]]],
                          "sounds": ["s1": ["name": "x", "included": true, "path": "../../../etc/passwd"]]]
        let ej = String(data: try! JSONSerialization.data(withJSONObject: evil), encoding: .utf8)!
        expectFail(makeZip(tmp, "evilpath", files: ["manifest.json": #"{"format":"openpad","kind":"layout","item":"layout.json"}"#, "layout.json": ej]), "sound path outside sounds/ → refused")

        // 9. engine: page commands + knobs (no hardware; virtual ports with a private suffix)
        setenv("OPENPAD_PORT_SUFFIX", " h\(getpid())", 1)
        let e = Engine()
        var evs: [JSON] = []
        let view = GView { evs.append($0) }; e.ui = view   // ui is weak: keep the view alive
        func waitEv(_ kind: String, _ s: Double = 8) -> JSON? {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if let x = evs.last(where: { $0["kind"] as? String == kind }) { return x }; spin(0.05) }
            return nil
        }
        let ed = e.cfg.viewId
        e.command(["cmd": "storeSave", "what": "mapping", "name": "Engine Map"])
        check(waitEv("stored")?["id"] as? String == "engine-map", "storeSave mapping → stored event")
        check(e.cfg.lastMapping(profile: e.cfg.profile(ed)?.id ?? "") == "engine-map", "saving a mapping makes it the device's last mapping")
        evs.removeAll(); e.command(["cmd": "storeList", "what": "mapping"])
        check((waitEv("store")?["items"] as? [JSON])?.contains { $0["id"] as? String == "engine-map" } == true, "storeList lists it")
        evs.removeAll(); e.command(["cmd": "storeSave", "what": "layout", "name": ""])
        check(waitEv("toast")?["text"] as? String == "Give it a name first", "empty name refused")
        e.command(["cmd": "storeSave", "what": "layout", "name": "Engine Layout"])
        let padBefore = e.cfg.pad(1, 0, device: ed)
        e.cfg.clear(1, 0, device: ed)
        e.command(["cmd": "storeLoad", "what": "layout", "id": "engine-layout"])
        check(jsonEq(e.cfg.pad(1, 0, device: ed), padBefore), "storeLoad layout puts the pad back")
        let outE = tmp.appendingPathComponent("engine.openpad")
        evs.removeAll(); e.command(["cmd": "exportItem", "what": "layout", "id": "engine-layout", "includeSounds": false, "path": outE.path])
        check(waitEv("exported")?["ok"] as? Bool == true && fm.fileExists(atPath: outE.path), "exportItem → file")
        evs.removeAll(); e.command(["cmd": "importFile", "path": outE.path])
        let imp = waitEv("imported")
        check(imp?["ok"] as? Bool == true && imp?["what"] as? String == "layout" && imp?["id"] as? String == "engine-layout-2", "importFile → imported event (\(imp?["id"] ?? imp?["error"] ?? "nil"))")
        evs.removeAll(); e.command(["cmd": "importFile", "path": tmp.appendingPathComponent("fake.openpad").path])
        check(waitEv("imported")?["ok"] as? Bool == false, "importFile with a bad file → ok false, nothing saved")
        // knobs
        let knob = Profile.Control(key: "knob-1", kind: "knob", ch: 1, note: nil, cc: 70, label: "K1")
        e.cfg.mutateDevice(ed) { $0["controls"] = ["knob-1": ["job": "masterVolume"]] }
        e.control(knob, value: 64, device: ed, source: "test"); spin(0.4)
        check(abs(e.audio.engine.mainMixerNode.outputVolume - 64.0 / 127) < 0.01 && (e.cfg.audio["master"] as? NSNumber)?.intValue == 50, "knob → master volume, saved")
        e.cfg.mutateDevice(ed) { $0["controls"] = ["knob-1": ["job": "padVolume"]] }
        e.lastHit[ed] = (1, 0); e.control(knob, value: 127, device: ed, source: "test"); spin(0.4)
        check((e.cfg.pad(1, 0, device: ed)["volume"] as? NSNumber)?.intValue == 100, "knob → last-hit pad volume")
        e.audio.engine.mainMixerNode.outputVolume = 1; withExtendedLifetime(view) {}

        try? fm.removeItem(atPath: Paths.support.path + "/mappings"); try? fm.removeItem(atPath: Paths.support.path + "/layouts")
        let n = fails - before
        print(n == 0 ? "Store + share: ALL PASS" : "Store + share: \(n) FAILED")
        return n == 0 ? 0 : 1
    }

    static func jsonEq(_ a: Any, _ b: Any) -> Bool {
        guard let x = try? JSONSerialization.data(withJSONObject: a, options: .sortedKeys),
              let y = try? JSONSerialization.data(withJSONObject: b, options: .sortedKeys) else { return false }
        return x == y
    }

    /// Small silent 16-bit mono WAV.
    static func writeWav(_ u: URL, seconds: Double) {
        let n = Int(44100 * seconds), bytes = n * 2
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes); d.append(Data(count: bytes))
        try? d.write(to: u)
    }

    /// Hand-made test zip (ditto from a folder). link = (name, target) adds a symlink.
    static func makeZip(_ tmp: URL, _ name: String, files: [String: String], link: (String, String)? = nil) -> URL {
        let fm = FileManager.default, src = tmp.appendingPathComponent("zip-\(name)", isDirectory: true)
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        for (f, s) in files { try? s.write(to: src.appendingPathComponent(f), atomically: true, encoding: .utf8) }
        if let (l, t) = link { try? fm.createSymbolicLink(atPath: src.appendingPathComponent(l).path, withDestinationPath: t) }
        let out = tmp.appendingPathComponent("\(name).openpad")
        try? Share.run("/usr/bin/ditto", ["-c", "-k", src.path, out.path])
        return out
    }
}

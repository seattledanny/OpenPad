import Foundation

// Piece E checks: what's loaded + unsaved changes, auto-load only when clean (else ask), list rows,
// default mapping, export info, device files from others (confirm first, untested, never replace),
// import detail rows, Find / Leave empty, community paths + share text, "Works on my device".
//   openpad-test he      (temp support folder, virtual ports with a private suffix, no audio needed)
extension Smoke {
    @discardableResult public static func runHE() -> Int32 {
        let before = fails, fm = FileManager.default
        let ownSupport = ProcessInfo.processInfo.environment["OPENPAD_SUPPORT"] == nil
        if ownSupport { setenv("OPENPAD_SUPPORT", NSTemporaryDirectory() + "openpad-he-\(getpid())", 1) }
        defer { if ownSupport { try? fm.removeItem(at: Paths.support) } }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "openpad-he-work-\(getpid())", isDirectory: true)
        try? fm.removeItem(at: tmp); try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        print(" OpenPad piece E checks (he) \(versionLabel) · support \(Paths.support.path)")

        setenv("OPENPAD_PORT_SUFFIX", " he\(getpid())", 1)
        let e = Engine()
        var evs: [JSON] = []
        let view = GView { evs.append($0) }; e.ui = view
        func waitEv(_ kind: String, _ s: Double = 8) -> JSON? {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if let x = evs.last(where: { $0["kind"] as? String == kind }) { return x }; spin(0.05) }
            return nil
        }
        let d = e.cfg.viewId, pid = e.cfg.profile(d)?.id ?? ""
        let sideKey = e.cfg.profile(d)?.sides.first?.key ?? "left-0"

        // 1. hashes are stable; nothing loaded = clean
        check(Config.hash(["b": 1, "a": [1, 2]] as JSON) == Config.hash(["a": [1, 2], "b": 1] as JSON) && !Config.hash(["a": 1] as JSON).isEmpty, "hash: same JSON = same hash, any key order")
        var st = e.cfg.storeState(d)
        check((st["layout"] as? JSON)?["id"] is NSNull && (st["layout"] as? JSON)?["dirty"] as? Bool == false, "nothing loaded → no layout, not dirty")

        // 2. save layout → clean; change 2 pads → dirty, changedPads 2; load again → clean
        e.command(["cmd": "storeSave", "what": "layout", "name": "Party Starter"])
        st = e.cfg.storeState(d)
        check((st["layout"] as? JSON)?["id"] as? String == "party-starter" && (st["layout"] as? JSON)?["dirty"] as? Bool == false, "saved layout = loaded + clean")
        e.cfg.setPad(1, 0, ["volume": 33], device: d); e.cfg.setPad(1, 1, ["name": "Changed"], device: d)
        st = e.cfg.storeState(d)
        check((st["layout"] as? JSON)?["dirty"] as? Bool == true && (st["layout"] as? JSON)?["changedPads"] as? Int == 2, "2 pads changed → dirty, changedPads 2 (\(st["layout"] ?? ""))")
        e.command(["cmd": "storeSave", "what": "layout", "name": "Party Starter", "id": "party-starter"])
        check((e.cfg.storeState(d)["layout"] as? JSON)?["dirty"] as? Bool == false && Store.list("layout").count == 1, "Save (same id) overwrites + clean")
        var banks = e.cfg.banks(d); banks[0]["name"] = "Renamed bank"; e.cfg.mutateDevice(d) { $0["banks"] = banks }
        check((e.cfg.storeState(d)["layout"] as? JSON)?["dirty"] as? Bool == true, "bank name change → dirty")
        e.command(["cmd": "storeLoad", "what": "layout", "id": "party-starter"])
        check((e.cfg.storeState(d)["layout"] as? JSON)?["dirty"] as? Bool == false && e.cfg.banks(d)[0]["name"] as? String != "Renamed bank", "load → saved banks back, clean")
        e.command(["cmd": "storeRename", "what": "layout", "id": "party-starter", "name": "Party Starter Big"])
        check((e.cfg.storeState(d)["layout"] as? JSON)?["name"] as? String == "Party Starter Big" && (e.cfg.storeState(d)["layout"] as? JSON)?["dirty"] as? Bool == false, "rename the loaded one → new name, still clean")

        // 3. list rows
        evs.removeAll(); e.command(["cmd": "storeSave", "what": "layout", "name": "Second"])
        let rows = (waitEv("store")?["items"] as? [JSON]) ?? []
        check(rows.first?["id"] as? String == "second" && rows.count == 2, "list: newest first (\(rows.map { $0["id"] ?? "" }))")
        check(rows.first?["banks"] as? Int == e.cfg.banks(d).count && (rows.first?["colors"] as? [String])?.count == e.cfg.banks(d).count && rows.first?["pads"] is Int && rows.first?["deviceName"] as? String == e.cfg.profile(d)?.name, "layout row: banks, pads, colours, device name")

        // 4. mappings: save, dirty, auto-load only when clean, else ask
        e.command(["cmd": "storeSave", "what": "mapping", "name": "My party"])
        check(e.cfg.lastMapping(profile: pid) == "my-party" && (e.cfg.storeState(d)["mapping"] as? JSON)?["autoload"] as? Bool == true, "saved mapping loads on plug-in")
        evs.removeAll(); e.command(["cmd": "storeList", "what": "mapping"])
        let mrow = (waitEv("store")?["items"] as? [JSON])?.first
        check((mrow?["summary"] as? String ?? "").contains("button") && mrow?["buttons"] is Int, "mapping row summary (\(mrow?["summary"] ?? "nil"))")
        let saved = e.cfg.sides(d)[sideKey] ?? [:]
        e.cfg.setSide(sideKey, ["job": "stopAll", "name": "Panic"], device: d)
        check((e.cfg.storeState(d)["mapping"] as? JSON)?["dirty"] as? Bool == true, "side changed → mapping dirty")
        evs.removeAll(); e.autoLoadMapping(d)
        let ask = waitEv("askMapping", 1)
        check(ask?["id"] as? String == "my-party" && e.cfg.sides(d)[sideKey]?["name"] as? String == "Panic", "plug-in with unsaved changes → asks, keeps the changes")
        e.command(["cmd": "storeLoad", "what": "mapping", "id": "my-party"])
        check(Smoke.jsonEq(e.cfg.sides(d)[sideKey] ?? [:], saved) && (e.cfg.storeState(d)["mapping"] as? JSON)?["dirty"] as? Bool == false, "answer Load → saved buttons back, clean")
        // clean + a different saved mapping set to load on plug-in → loads without asking
        var other = e.cfg.mappingSnapshot(d, name: "Karaoke night"); var os = other["sides"] as? JSON ?? [:]
        os[sideKey] = ["job": "tapTempo", "name": "Tap"]; other["sides"] = os
        _ = Store.write("mapping", other)
        e.command(["cmd": "setAutoload", "id": "karaoke-night"])
        evs.removeAll(); e.autoLoadMapping(d)
        check(waitEv("askMapping", 0.3) == nil && e.cfg.sides(d)[sideKey]?["job"] as? String == "tapTempo", "clean → plug-in loads the plug-in mapping by itself")
        // no record (old setup) + differs from the saved file → ask
        e.cfg.markLoaded("mapping", id: nil, name: nil, device: d); e.cfg.setSide(sideKey, ["job": "shift"], device: d)
        evs.removeAll(); e.autoLoadMapping(d)
        check(waitEv("askMapping", 1) != nil, "no loaded record + differs from the file → asks")
        // default mapping
        e.command(["cmd": "storeLoad", "what": "mapping", "id": "__default"])
        check(e.cfg.lastMapping(profile: pid) == nil && (e.cfg.storeState(d)["mapping"] as? JSON)?["id"] is NSNull && e.cfg.sides(d)[sideKey]?["job"] as? String != "shift", "Default → device file's buttons, nothing loads on plug-in")
        _ = Store.write("mapping", ["name": "Default", "device": pid, "sides": [:] as JSON])
        check(Store.list("mapping").contains { $0["id"] as? String == "default" } && Engine.defaultMappingId == "__default" && !Store.validId(Engine.defaultMappingId), "a saved mapping called Default can't clash with the built-in Default")
        // hash failure never reads as clean
        e.cfg.mutateDevice(d) { $0["controls"] = ["k": ["job": "midi", "bad": Double.nan]] }
        check(e.cfg.mappingDirty(d), "unhashable mapping = unsaved (never auto-overwritten)")
        e.cfg.mutateDevice(d) { $0["controls"] = [:] as JSON }
        // delete the loaded mapping clears the record
        e.command(["cmd": "storeLoad", "what": "mapping", "id": "my-party"]); e.command(["cmd": "storeDelete", "what": "mapping", "id": "my-party"])
        check((e.cfg.storeState(d)["mapping"] as? JSON)?["id"] is NSNull && e.cfg.lastMapping(profile: pid) == nil, "delete the loaded mapping → not loaded, not on plug-in")

        // 5. export info + export with name / note / author
        evs.removeAll(); e.command(["cmd": "exportInfo", "what": "layout", "id": "party-starter"])
        let info = waitEv("exportInfo")
        check(info?["fileName"] as? String == "party-starter-big.openpad" && info?["banks"] is Int && info?["audioBytes"] is Int && info?["padsPerBank"] as? Int == e.cfg.profile(d)?.slots, "exportInfo: file name, banks, audio size, pads per bank")
        let outF = tmp.appendingPathComponent("named.openpad")
        evs.removeAll(); e.command(["cmd": "exportItem", "what": "layout", "id": "party-starter", "name": "Shared Name", "note": "Horns on bank 1", "author": "pad-crew", "path": outF.path])
        check(waitEv("exported")?["ok"] as? Bool == true, "export with name/note/author")
        if let pkg = try? Share.open(outF) {
            check(pkg.item["name"] as? String == "Shared Name" && pkg.item["description"] as? String == "Horns on bank 1" && pkg.item["author"] as? String == "pad-crew", "file carries name, note (description), author")
            pkg.close()
        } else { check(false, "exported file opens") }
        evs.removeAll(); e.command(["cmd": "exportItem", "what": "layout", "id": "party-starter"])   // no path → Save panel (test view: cancel)
        check(waitEv("exported")?["cancelled"] as? Bool == true, "no path → Save panel; cancel → exported cancelled")

        // 6. a device file from someone else: confirm first, then untested, never replaces
        var dj = e.cfg.profile(d)?.raw ?? [:]
        dj["name"] = "Stranger <b>Pad</b>"; dj["verified"] = true
        let devF = tmp.appendingPathComponent("stranger.openpad")
        _ = try? Share.export(kind: "device", item: dj, includeSounds: false, to: devF)
        evs.removeAll(); e.command(["cmd": "importFile", "path": devF.path])
        let conf = waitEv("importConfirm")
        check(conf?["from"] as? String == "file" && conf?["path"] as? String == devF.path && waitEv("imported", 0.3) == nil, "device file → importConfirm, nothing added yet")
        let nDev = Store.list("device").count
        evs.removeAll(); e.command(["cmd": "importFile", "path": devF.path, "confirmed": true])
        let impD = waitEv("imported")
        let newId = impD?["id"] as? String ?? ""
        check(impD?["ok"] as? Bool == true && newId != pid && Store.list("device").count == nDev + 1, "confirmed → added under a new id (\(newId)), the shipped one stays")
        check(e.cfg.profiles[newId]?.verified == false && impD?["verified"] as? Bool == false && e.cfg.profiles[pid]?.name != "Stranger <b>Pad</b>", "added as untested; existing device not replaced")

        // 7. import detail rows + Find / Leave empty
        let snd = tmp.appendingPathComponent("lib", isDirectory: true); try? fm.createDirectory(at: snd, withIntermediateDirectories: true)
        let horn = snd.appendingPathComponent("Air Horn 2.wav"); Smoke.writeWav(horn, seconds: 0.5)
        e.cfg.setPad(1, 0, ["type": "sound", "file": horn.path, "name": "Air Horn 2"], device: d)
        e.command(["cmd": "storeSave", "what": "layout", "name": "With File"])
        let lf = tmp.appendingPathComponent("withfile.openpad")
        evs.removeAll(); e.command(["cmd": "exportItem", "what": "layout", "id": "with-file", "path": lf.path]); _ = waitEv("exported")
        evs.removeAll(); e.command(["cmd": "importFile", "path": lf.path])
        let imp = waitEv("imported")
        let srows = imp?["sounds"] as? [JSON] ?? []
        let hornRow = srows.first { $0["name"] as? String == "Air Horn 2" }
        check(imp?["banks"] is [JSON] && imp?["grid"] is JSON && imp?["file"] as? String == "withfile.openpad", "imported: banks, grid, file name")
        check(hornRow?["pads"] as? [[Int]] == [[1, 0]] && hornRow?["info"] is JSON && hornRow?["bankColor"] is String, "row: pads, info, bank colour")
        check(srows.contains { $0["how"] as? String == "builtin" } || !e.cfg.banks(d).contains { ($0["pads"] as? [JSON] ?? []).contains { ($0["file"] as? String ?? "").hasPrefix("samples/") } }, "built-in sounds listed as matched")
        let lid = imp?["id"] as? String ?? "", sid = hornRow?["sound"] as? String ?? ""
        evs.removeAll(); e.command(["cmd": "layoutSetSound", "id": lid, "sound": sid, "path": NSNull()])
        check(waitEv("layoutSound")?["path"] is NSNull && ((Store.read("layout", lid)?["sounds"] as? JSON)?[sid] as? JSON)?["local"] is NSNull, "Leave empty → no file")
        evs.removeAll(); e.command(["cmd": "layoutSetSound", "id": lid, "sound": sid, "path": horn.path])
        check(waitEv("layoutSound")?["path"] as? String == horn.path && Share.resolver(for: Store.read("layout", lid) ?? [:])(sid) == horn.path, "Find / Undo → that file")
        evs.removeAll(); e.command(["cmd": "layoutSetSound", "id": lid, "sound": sid, "path": "/no/such/file.wav"])
        check(waitEv("toast")?["text"] as? String == "That file isn't there any more", "missing file refused")
        e.command(["cmd": "storeLoad", "what": "layout", "id": lid])
        e.command(["cmd": "layoutSetSound", "id": lid, "sound": sid, "path": NSNull()])
        check((e.cfg.pad(1, 0, device: d)["file"] as? String ?? "x").isEmpty && (e.cfg.storeState(d)["layout"] as? JSON)?["dirty"] as? Bool == false, "on the device too, still clean")
        e.cfg.setPad(1, 5, ["name": "Unsaved edit"], device: d)
        e.command(["cmd": "layoutSetSound", "id": lid, "sound": sid, "path": horn.path])
        check((e.cfg.storeState(d)["layout"] as? JSON)?["changedPads"] as? Int == 1, "picking a sound keeps other unsaved edits unsaved")
        // a cleared pad's old path never goes into a layout
        e.cfg.setPad(1, 6, ["type": "empty", "file": "/Users/someone/secret.wav"], device: d)
        let snapL = e.cfg.layoutSnapshot(d, name: "x")
        check(!((try? JSONSerialization.data(withJSONObject: snapL)).map { String(decoding: $0, as: UTF8.self) } ?? "").contains("secret.wav"), "cleared pad's path left out of the layout")

        // 8. community: paths, share text, add (offline copy)
        check(Share.safeCommunityPath("community/index.json") && Share.safeCommunityPath("community/layouts/a-b.json"), "community paths ok")
        check(!Share.safeCommunityPath("community/../x.json") && !Share.safeCommunityPath("/etc/passwd") && !Share.safeCommunityPath("community/layouts/.x.json") && !Share.safeCommunityPath("other/x.json") && !Share.safeCommunityPath("community/a/b/c.json"), "bad community paths refused")
        if let lj = Store.read("layout", "with-file"), let t = try? Share.communityText(kind: "layout", item: lj) {
            check(!t.contains(horn.path) && !t.contains("\"origin\"") && !t.contains("\"local\"") && !t.contains("/Users/"), "share text: no paths on this Mac")
        } else { check(false, "share text made") }
        evs.removeAll(); e.command(["cmd": "communityIndex"])
        let ci = waitEv("community", 12)
        let citems = ci?["items"] as? [JSON] ?? []
        check(ci?["ok"] as? Bool == true && !citems.isEmpty, "community list (\(ci?["offline"] as? Bool == true ? "offline copy" : "GitHub"), \(citems.count) items)")
        if let lay = citems.first(where: { $0["kind"] as? String == "layout" })?["id"] as? String {
            evs.removeAll(); e.command(["cmd": "communityAdd", "id": lay])
            let ca = waitEv("imported", 12)
            check(ca?["ok"] as? Bool == true && ca?["community"] as? String == lay && ca?["sounds"] is [JSON], "communityAdd layout → imported with rows")
            evs.removeAll(); e.command(["cmd": "communityIndex"])
            check((waitEv("community", 12)?["added"] as? [String])?.contains(lay) == true, "added list remembers it")
        }
        if let dv = citems.first(where: { $0["kind"] as? String == "device" })?["id"] as? String {
            evs.removeAll(); e.command(["cmd": "communityAdd", "id": dv])
            check(waitEv("importConfirm", 12)?["from"] as? String == "community", "community device → confirm first")
        }
        evs.removeAll(); e.command(["cmd": "communityAdd", "id": "../../etc"])
        check(waitEv("toast", 12)?["text"] as? String == "That item isn't in the community list any more", "unknown community id → toast")

        // 9. Works on my device
        e.command(["cmd": "deviceVerify"])
        check(e.cfg.profile(d)?.verified == true && fm.fileExists(atPath: Store.dir("device").appendingPathComponent("\(pid).json").path), "Works on my device → verified on this Mac")
        let state = e.state()
        let ds = (state["devices"] as? [JSON])?.first { $0["id"] as? String == d }
        check(ds?["verified"] as? Bool == true && ds?["sources"] is [Any] && state["store"] is JSON && ((state["profiles"] as? [JSON])?.first?["pads"]) is Int, "state: devices verified/sources, store, profiles pads")
        evs.removeAll(); e.command(["cmd": "openUrl", "url": "javascript:alert(1)"]); e.command(["cmd": "deviceCheck"])
        check(waitEv("deviceCheck")?["device"] as? String == d, "deviceCheck → event for the page")

        withExtendedLifetime(view) {}
        let n = fails - before
        print(n == 0 ? "Piece E: ALL PASS" : "Piece E: \(n) FAILED")
        return n == 0 ? 0 : 1
    }
}

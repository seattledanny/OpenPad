import Foundation

/// Piece E (v0.8 screens): the page commands behind Save / Load, Export, Import result, Browse community and the
/// untested-device chip. Contract: vault Projects/Midi Fighter 3D/CONTRACT-v0.8-saveload.md.
extension Engine {
    /// Where the community list lives (raw files on GitHub; no login, no tokens). Offline = the copy inside the app.
    static let communityRaw = "https://raw.githubusercontent.com/seattledanny/OpenPad/main/"
    static let communityNew = "https://github.com/seattledanny/OpenPad/new/main/"
    static let communityUpload = "https://github.com/seattledanny/OpenPad/upload/main/"
    /// "Default" in the mappings list (as the device file ships). Not a valid saved id, so no saved mapping can clash.
    static let defaultMappingId = "__default"
    static let maxShareLink = 7_500   // GitHub's new-file link stops working well past ~8 KB

    func shareCommand(_ cmd: String, _ m: JSON, _ dev: String) -> Bool {
        let what = m["what"] as? String ?? ""
        switch cmd {
        case "importPick":
            ui?.chooseOpenpad { [weak self] p in guard let self, let p else { return }; self.importFile(URL(fileURLWithPath: p), device: dev, apply: false) }
        case "setAutoload":
            guard let id = m["id"] as? String, let mj = Store.read("mapping", id) else { return true }
            let pid = (mj["device"] as? String).flatMap { cfg.profiles[$0] != nil ? $0 : nil } ?? cfg.profile(dev)?.id
            if let pid { cfg.setLastMapping(profile: pid, id); toast("\(mj["name"] as? String ?? id) loads when you plug in") }
            else { toast("No controller for that mapping") }
            dirty(); ui?.event(["kind": "store", "what": "mapping", "items": storeItems("mapping")])
        case "exportInfo":
            guard Store.kinds.contains(what) else { return true }
            ui?.event(exportInfo(what, m["id"] as? String, dev))
        case "layoutFindSound":
            guard let id = m["id"] as? String, let sid = m["sound"] as? String, Store.read("layout", id) != nil else { return true }
            ui?.chooseFile { [weak self] p in guard let self, let p else { return }; self.layoutSetSound(id, sid, p) }
        case "layoutSetSound":
            guard let id = m["id"] as? String, let sid = m["sound"] as? String else { return true }
            layoutSetSound(id, sid, m["path"] as? String)
        case "communityIndex": communityIndex()
        case "communityAdd":
            guard let id = m["id"] as? String else { return true }
            communityAdd(id, device: dev, confirmed: m["confirmed"] as? Bool ?? false)
        case "communityShare":
            guard Store.kinds.contains(what) else { return true }
            communityShare(what, m["id"] as? String, dev, author: m["author"] as? String, name: m["name"] as? String, note: m["note"] as? String)
        case "openUrl":
            guard let s = m["url"] as? String, let u = URL(string: s), u.scheme == "https", u.host != nil else { return true }
            ui?.openURL(u)
        case "deviceCheck":
            ui?.event(["kind": "deviceCheck", "device": dev, "name": cfg.deviceName(dev)])
        case "deviceVerify": deviceVerify(dev)
        default: return false
        }
        return true
    }

    // MARK: lists

    /// Saved items for the Save / Load lists, newest first, with what the rows show.
    func storeItems(_ what: String) -> [JSON] {
        let names = Dictionary(uniqueKeysWithValues: cfg.profiles.values.map { ($0.id, $0.name) })
        return Store.list(what).map { it -> JSON in
            var r = it
            guard let id = it["id"] as? String, let j = Store.read(what, id) else { return r }
            if let d = it["device"] as? String { r["deviceName"] = names[d] ?? d }
            if let d = j["description"] as? String { r["note"] = d }
            switch what {
            case "layout":
                let banks = j["banks"] as? [JSON] ?? []
                r["banks"] = banks.count
                r["pads"] = banks.reduce(0) { $0 + ($1["pads"] as? [JSON] ?? []).filter { ($0["type"] as? String ?? "empty") != "empty" }.count }
                r["colors"] = banks.map { $0["color"] as? String ?? "off" }
            case "mapping":
                let sides = j["sides"] as? JSON ?? [:], ctls = j["controls"] as? JSON ?? [:]
                var jobs: [String] = []
                for k in sides.keys.sorted() { if let job = (sides[k] as? JSON)?["job"] as? String, job != "none", !jobs.contains(Engine.jobWord(job)) { jobs.append(Engine.jobWord(job)) } }
                r["buttons"] = sides.count; r["knobs"] = ctls.count
                var sum = jobs.isEmpty ? "" : "side: " + jobs.joined(separator: ", ")
                if sides.count > 0 { sum += (sum.isEmpty ? "" : " · ") + "\(sides.count) button\(sides.count == 1 ? "" : "s")" }
                if ctls.count > 0 { sum += " · \(ctls.count) knob\(ctls.count == 1 ? "" : "s")" }
                r["summary"] = sum
                if let d = j["device"] as? String { r["verified"] = cfg.profiles[d]?.verified ?? false }
            default:
                r["verified"] = j["verified"] as? Bool ?? false
            }
            return r
        }.map { r -> (JSON, Double) in   // newest first: the file's own time (ISO stamps are only to the second)
            let t = (r["id"] as? String).flatMap { Store.url(what, $0) }
                .flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }?.timeIntervalSince1970 ?? 0
            return (r, t)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func jobWord(_ job: String) -> String {
        switch job {
        case "stopAll": return "stop all"
        case "tapTempo": return "tap tempo"
        case "bankNext": return "next bank"
        case "midi": return "MIDI out"
        default: return job
        }
    }

    // MARK: export

    func exportName(_ what: String, _ id: String?, _ dev: String) -> String {
        if let id, let j = what == "device" ? (cfg.profiles[id]?.raw ?? Store.read("device", id)) : Store.read(what, id) {
            return j["name"] as? String ?? id
        }
        if what == "device" { return cfg.profile(dev)?.name ?? "device" }
        return (cfg.loaded(dev)[what] as? JSON)?["name"] as? String ?? cfg.deviceName(dev)
    }

    /// The Export dialog's right column: what goes in the file and about how big it is.
    func exportInfo(_ what: String, _ id: String?, _ dev: String) -> JSON {
        let name = exportName(what, id, dev)
        var r: JSON = ["kind": "exportInfo", "what": what, "id": id ?? NSNull(), "name": name, "fileName": "\(Store.slug(name)).openpad",
                       "device": cfg.profile(dev)?.name ?? cfg.deviceName(dev), "padsPerBank": cfg.profile(dev)?.slots ?? 16]
        var item: JSON?
        switch (what, id) {
        case ("device", let id?): item = cfg.profiles[id]?.raw ?? Store.read("device", id)
        case ("device", nil): item = cfg.profile(dev)?.raw
        case (_, let id?): item = Store.read(what, id)
        case ("mapping", nil): item = cfg.mappingSnapshot(dev, name: name)
        default: item = cfg.layoutSnapshot(dev, name: name, info: soundInfo)
        }
        guard let j = item else { r["missing"] = true; return r }
        let jsonBytes = (try? JSONSerialization.data(withJSONObject: j))?.count ?? 0
        r["bytes"] = jsonBytes
        if let d = j["device"] as? String, let p = cfg.profiles[d] { r["device"] = p.name; r["padsPerBank"] = p.slots }
        switch what {
        case "layout":
            let banks = j["banks"] as? [JSON] ?? [], sounds = j["sounds"] as? JSON ?? [:]
            r["banks"] = banks.count
            r["pads"] = banks.reduce(0) { $0 + ($1["pads"] as? [JSON] ?? []).filter { ($0["type"] as? String ?? "empty") != "empty" }.count }
            r["sounds"] = sounds.count
            let find = Share.resolver(for: j)
            var audio = 0
            for (sid, v) in sounds where (v as? JSON)?["builtin"] == nil {
                if let p = find(sid), let s = try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int { audio += s }
            }
            r["audioBytes"] = audio
        case "mapping":
            r["sides"] = (j["sides"] as? JSON ?? [:]).count; r["knobs"] = (j["controls"] as? JSON ?? [:]).count
        default:
            r["pads"] = (j["pads"] as? [Any] ?? []).count; r["sides"] = (j["sides"] as? [Any] ?? []).count
            r["knobs"] = (j["controls"] as? [Any] ?? []).count; r["verified"] = j["verified"] as? Bool ?? false
        }
        return r
    }

    // MARK: import result

    /// Add to an `imported` layout event what the result screen shows: which pads use each sound, the sound's info,
    /// bank names + colours, and built-in sounds as matched.
    func importDetail(_ ev: JSON, id: String) -> JSON {
        guard let j = Store.read("layout", id) else { return ev }
        var out = ev
        let banks = j["banks"] as? [JSON] ?? [], sounds = j["sounds"] as? JSON ?? [:]
        var pads: [String: [[Int]]] = [:], color: [String: String] = [:]
        for (bi, b) in banks.enumerated() {
            for (pi, p) in (b["pads"] as? [JSON] ?? []).enumerated() {
                guard let sid = p["sound"] as? String else { continue }
                pads[sid, default: []].append([bi + 1, pi])
                if color[sid] == nil { color[sid] = p["color"] as? String ?? b["color"] as? String ?? "off" }
            }
        }
        var rows = (ev["sounds"] as? [JSON] ?? []).map { s -> JSON in
            var x = s
            if x["how"] as? String == "file name" { x["how"] = "file" }
            return x
        }
        let have = Set(rows.compactMap { $0["sound"] as? String })
        for (sid, v) in sounds where !have.contains(sid) {
            guard let s = v as? JSON, let b = s["builtin"] as? String else { continue }
            rows.append(["sound": sid, "name": s["name"] as? String ?? sid, "path": b, "how": "builtin", "score": 100])
        }
        rows = rows.map { r -> JSON in
            var x = r
            let sid = r["sound"] as? String ?? ""
            let s = sounds[sid] as? JSON ?? [:]
            var info: JSON = [:]
            for k in ["type", "tags", "dur", "bpm", "key", "source"] { if let v = s[k] { info[k] = v } }
            x["info"] = info
            x["pads"] = pads[sid] ?? []
            x["bankColor"] = color[sid] ?? "off"
            if let p = x["path"] as? String, x["how"] as? String != "builtin" { x["fileName"] = URL(fileURLWithPath: p).lastPathComponent }
            return x
        }.sorted { a, b in
            let pa = (a["pads"] as? [[Int]])?.first ?? [99, 99], pb = (b["pads"] as? [[Int]])?.first ?? [99, 99]
            return pa.lexicographicallyPrecedes(pb)
        }
        out["sounds"] = rows
        out["banks"] = banks.map { ["name": $0["name"] as? String ?? "", "color": $0["color"] as? String ?? "off"] as JSON }
        if let d = j["device"] as? String { out["device"] = cfg.profiles[d]?.name ?? d }
        let g = j["grid"] as? JSON ?? [:]
        out["grid"] = ["rows": g["rows"] as? Int ?? 4, "cols": g["cols"] as? Int ?? 4]
        return out
    }

    /// Point a stored layout's sound at a file on this Mac (Find… / Change… / Undo), or nil = leave it empty.
    func layoutSetSound(_ id: String, _ sid: String, _ path: String?) {
        guard var j = Store.read("layout", id), var sounds = j["sounds"] as? JSON, var s = sounds[sid] as? JSON else { return }
        if let path, !FileManager.default.fileExists(atPath: path) { toast("That file isn't there any more"); return }
        s["local"] = path.map { $0 as Any } ?? NSNull()
        sounds[sid] = s; j["sounds"] = sounds
        let (ok, errs) = Store.write("layout", j, id: id, overwrite: true)
        guard ok != nil else { toast("Couldn't save: \(errs.first ?? "?")"); return }
        // The layout is already on a device: put the file on its pads too.
        for d in cfg.deviceIds where (cfg.loaded(d)["layout"] as? JSON)?["id"] as? String == id {
            var touched: [Int] = []
            for (bi, b) in (j["banks"] as? [JSON] ?? []).enumerated() {
                for (pi, p) in (b["pads"] as? [JSON] ?? []).enumerated() where p["sound"] as? String == sid {
                    cfg.setPad(bi + 1, pi, ["file": path ?? ""], device: d)
                    touched.append(bi * (cfg.profile(d)?.slots ?? 16) + pi)
                }
            }
            cfg.markPadsSaved(touched, device: d)   // only these pads: other unsaved edits stay unsaved
            preload(); dirty()
        }
        ui?.event(["kind": "layoutSound", "id": id, "sound": sid, "path": path.map { $0 as Any } ?? NSNull(),
                   "name": path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? NSNull()])
    }

    // MARK: community

    /// Inside the app: Resources/community. From the repo (swift run, tests): the repo's community/ folder.
    static var bundledCommunity: URL {
        let inApp = Paths.resources.appendingPathComponent("community", isDirectory: true)
        if FileManager.default.fileExists(atPath: inApp.path) { return inApp }
        return Paths.resources.deletingLastPathComponent().appendingPathComponent("community", isDirectory: true)
    }

    /// Fetch a community file (https on our repo only); offline = the copy inside the app.
    static func communityFetch(_ rel: String, done: @escaping (Data?, Bool) -> Void) {
        guard Share.safeCommunityPath(rel), let u = URL(string: communityRaw + rel) else { done(nil, true); return }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.setValue("OpenPad", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if let d, (r as? HTTPURLResponse)?.statusCode == 200, d.count < 4_000_000 { done(d, false); return }
            let local = bundledCommunity.appendingPathComponent(String(rel.dropFirst("community/".count)))
            done(try? Data(contentsOf: local), true)
        }.resume()
    }

    func communityIndex() {
        Engine.communityFetch("community/index.json") { [weak self] d, offline in
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let j else { self.ui?.event(["kind": "community", "ok": false, "offline": true, "items": [] as [Any]]); return }
                let names = Dictionary(uniqueKeysWithValues: self.cfg.profiles.values.map { ($0.id, $0.name) })
                let items = (j["items"] as? [JSON] ?? []).compactMap { it -> JSON? in
                    guard let id = it["id"] as? String, let kind = it["kind"] as? String, Store.kinds.contains(kind),
                          let path = it["path"] as? String, Share.safeCommunityPath(path) else { return nil }
                    func cap(_ v: Any?, _ n: Int) -> String { String((v as? String ?? "").prefix(n)) }   // strangers' text: short
                    var x: JSON = ["id": id, "kind": kind, "name": cap(it["name"] ?? id, 80), "author": cap(it["author"], 60),
                                   "verified": it["verified"] as? Bool ?? false, "hasSounds": it["hasSounds"] as? Bool ?? false, "path": path]
                    if let d = it["device"] as? String { x["device"] = d; x["deviceName"] = names[d] ?? d }
                    if let v = it["description"] ?? it["note"] { x["note"] = cap(v, 400) }
                    if let t = it["tags"] as? [Any] { x["tags"] = t.prefix(12).map { cap($0, 40) } }
                    if let c = it["colors"] as? [Any] { x["colors"] = c.prefix(8).map { cap($0, 12) } }
                    for k in ["pads", "knobs", "banks", "sizeBytes"] { if let v = it[k] as? NSNumber { x[k] = v } }
                    return x
                }
                self.ui?.event(["kind": "community", "ok": true, "offline": offline, "updated": j["generated"] as? String ?? "",
                                "items": items, "added": self.communityAdded])
            }
        }
    }

    var communityAdded: [String] { (cfg.root["ui"] as? JSON)?["communityAdded"] as? [String] ?? [] }

    /// Add a community item. Its index entry gives the path; the file itself is checked like any .openpad.
    func communityAdd(_ cid: String, device dev: String, confirmed: Bool) {
        let lib = matchCandidates, soundsDir = URL(fileURLWithPath: libraryFolder).appendingPathComponent("Imported", isDirectory: true)
        Engine.communityFetch("community/index.json") { [weak self] d, _ in
            let idx = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON }
            guard let it = (idx?["items"] as? [JSON])?.first(where: { $0["id"] as? String == cid }),
                  let kind = it["kind"] as? String, Store.kinds.contains(kind), let path = it["path"] as? String else {
                DispatchQueue.main.async { self?.toast("That item isn't in the community list any more") }; return
            }
            if kind == "device", !confirmed {
                let c: JSON = ["kind": "importConfirm", "from": "community", "id": cid, "name": it["name"] as? String ?? cid, "what": "device"]
                DispatchQueue.main.async { self?.ui?.event(c) }
                return
            }
            Engine.communityFetch(path) { d, offline in
                var ev: JSON
                do {
                    guard let d, let item = try JSONSerialization.jsonObject(with: d) as? JSON else { throw Share.Failure.notOpenPad("couldn't download it") }
                    let errs = Store.validate(kind, Share.itemForValidate(kind, item))
                    guard errs.isEmpty else { throw Share.Failure.bad(errs) }
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("openpad-community-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    var clean = item
                    if kind == "layout", var sounds = clean["sounds"] as? JSON {   // community files never carry audio
                        for (k, v) in sounds { if var s = v as? JSON { s["included"] = false; s.removeValue(forKey: "path"); sounds[k] = s } }
                        clean["sounds"] = sounds
                    }
                    let pkg = Share.Package(dir: dir, manifest: ["format": "openpad", "kind": kind], kind: kind, item: clean)
                    defer { pkg.close() }
                    let r = try Share.importPackage(pkg, lib: lib, soundsDir: soundsDir)
                    ev = ["kind": "imported", "ok": true, "what": r.kind, "id": r.id, "name": r.name, "warnings": r.warnings, "community": cid, "offline": offline,
                          "file": (path as NSString).lastPathComponent, "hasSounds": false,
                          "sounds": r.matches.map { ["sound": $0.sound, "name": $0.name, "path": $0.path.map { $0 as Any } ?? NSNull(), "how": $0.how, "score": $0.score] }]
                } catch { ev = ["kind": "imported", "ok": false, "error": "\(error)", "community": cid] }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ev["ok"] as? Bool == true {
                        var u = self.cfg.root["ui"] as? JSON ?? [:], a = u["communityAdded"] as? [String] ?? []
                        if !a.contains(cid) { a.append(cid) }; u["communityAdded"] = a; self.cfg.set("ui", u)
                        let what = ev["what"] as? String ?? ""
                        if what == "device" { self.cfg.reloadProfiles(); self.refreshDevices(); ev["verified"] = false }
                        if what == "layout", let id = ev["id"] as? String { ev = self.importDetail(ev, id: id) }
                        self.dirty()
                        if offline { self.toast("GitHub not reachable · added the copy that came with OpenPad") }
                    }
                    self.ui?.event(ev)
                }
            }
        }
    }

    /// "Share to community": open GitHub's new-file page with the file filled in. Never sounds, never paths on this Mac.
    func communityShare(_ what: String, _ id: String?, _ dev: String, author: String?, name: String?, note: String?) {
        var item: JSON?
        switch (what, id) {
        case ("device", let id?): item = cfg.profiles[id]?.raw ?? Store.read("device", id)
        case ("device", nil): item = cfg.profile(dev)?.raw
        case (_, let id?): item = Store.read(what, id)
        case ("mapping", nil): item = cfg.mappingSnapshot(dev, name: exportName(what, nil, dev))
        default: item = cfg.layoutSnapshot(dev, name: exportName(what, nil, dev), info: soundInfo)
        }
        guard var j = item else { toast("Nothing to share"); return }
        if let a = author?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { j["author"] = String(a.prefix(60)) }
        if let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, what != "device" { j["name"] = String(n.prefix(80)) }
        if let n = note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { j["description"] = String(n.prefix(400)) }
        let text: String
        do { text = try Share.communityText(kind: what, item: j) } catch { toast("Can't share it: \(error)"); return }
        let file = "\(Store.slug(j["name"] as? String ?? what)).json"
        var c = URLComponents(string: Engine.communityNew + "community/\(what)s")!
        c.queryItems = [URLQueryItem(name: "filename", value: file), URLQueryItem(name: "value", value: text)]
        guard let u = c.url else { return }
        if u.absoluteString.count > Engine.maxShareLink {   // too long for a link: save the file in Downloads, open GitHub's upload page
            let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            let out = dl.appendingPathComponent(file)
            do { try Data(text.utf8).write(to: out, options: .atomic) } catch { toast("Couldn't save \(file): \(error.localizedDescription)"); return }
            toast("Saved \(file) in Downloads · drag it onto the GitHub page")
            ui?.openURL(URL(string: Engine.communityUpload + "community/\(what)s")!)
            return
        }
        ui?.openURL(u); toast("Opening GitHub · sign in there and press Propose changes")
    }

    // MARK: untested devices

    /// "Works on my device": this Mac's copy of the device file says verified (the shipped one stays as it is).
    func deviceVerify(_ dev: String) {
        guard var j = cfg.profile(dev)?.raw, let pid = j["id"] as? String, Store.validId(pid) else { return }
        j["verified"] = true; j["kind"] = "device"; j["schema"] = j["schema"] ?? Store.schema
        let (id, errs) = Store.write("device", j, id: pid, overwrite: true)
        guard id != nil else { toast("Couldn't save: \(errs.first ?? "?")"); return }
        cfg.reloadProfiles(); refreshDevices()
        toast("\(cfg.profile(dev)?.name ?? "Controller") marked as working on this Mac")
    }
}

extension Share {
    /// "community/<kind>s/<file>.json" or "community/index.json" style: no "..", no hidden names, nothing else.
    static func safeCommunityPath(_ p: String) -> Bool {
        let parts = p.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.first == "community", (2...3).contains(parts.count), p.hasSuffix(".json") else { return false }
        return parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") && $0 != ".." && $0.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil }
    }

    /// The JSON a community file holds: validated, no audio, no paths on this Mac, pretty + sorted.
    static func communityText(kind: String, item: JSON) throws -> String {
        var j = item
        j["schema"] = Store.schema; j["kind"] = kind
        for k in ["created", "modified", "_local"] { j.removeValue(forKey: k) }
        if kind == "layout", var sounds = j["sounds"] as? JSON {
            for (k, v) in sounds {
                guard var s = v as? JSON else { continue }
                for x in ["origin", "local", "path"] { s.removeValue(forKey: x) }
                s["included"] = false; sounds[k] = s
            }
            j["sounds"] = sounds
        }
        if kind == "device" { j["verified"] = false; j.removeValue(forKey: "kind"); j.removeValue(forKey: "learned") }
        let errs = Store.validate(kind, itemForValidate(kind, j))
        guard errs.isEmpty else { throw Failure.bad(errs) }
        let d = try JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: d, as: UTF8.self) + "\n"
    }
}

import Foundation

/// v0.8 page commands for saved mappings / layouts / devices and .openpad export + import.
/// Replies go out as events: {"kind": "store", "what", "items"}, {"kind": "stored", ...}, {"kind": "imported", ...}, {"kind": "exported", ...}.
extension Engine {
    func storeCommand(_ cmd: String, _ m: JSON, _ dev: String) -> Bool {
        let what = m["what"] as? String ?? ""
        switch cmd {
        case "storeList":
            guard Store.kinds.contains(what) else { return true }
            ui?.event(["kind": "store", "what": what, "items": storeItems(what)])
        case "storeSave":
            let name = (m["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard ["mapping", "layout"].contains(what), !name.isEmpty else { toast("Give it a name first"); return true }
            let item = what == "mapping" ? cfg.mappingSnapshot(dev, name: name) : cfg.layoutSnapshot(dev, name: name, info: soundInfo)
            let (id, errs) = Store.write(what, item, id: m["id"] as? String, overwrite: m["id"] != nil)
            guard let id else { toast("Couldn't save: \(errs.first ?? "?")"); return true }
            if what == "mapping", let pid = cfg.profile(dev)?.id { cfg.setLastMapping(profile: pid, id) }
            cfg.markLoaded(what, id: id, name: name, device: dev); dirty()
            ui?.event(["kind": "stored", "what": what, "id": id, "name": name]); toast("Saved \(name)")
            ui?.event(["kind": "store", "what": what, "items": storeItems(what)])
        case "storeLoad":
            guard let id = m["id"] as? String else { return true }
            if what == "mapping", id == Engine.defaultMappingId {
                guard let dm = cfg.defaultMapping(dev) else { toast("No controller to reset"); return true }
                _ = cfg.applyMapping(dm, device: dev)
                if let pid = cfg.profile(dev)?.id { cfg.setLastMapping(profile: pid, nil) }
                cfg.markLoaded("mapping", id: nil, name: nil, device: dev); dirty(); toast("Default buttons back"); return true
            }
            let w = loadStored(what, id, device: dev)
            if let w { if !w.isEmpty { toast(w.joined(separator: " · ")) } } else { toast("Couldn't load that") }
        case "storeRename":
            guard let id = m["id"] as? String, let name = m["name"] as? String else { return true }
            if !Store.rename(what, id, to: name) { toast("Couldn't rename") }
            else {   // keep each device's loaded record: new name, same "clean" state
                var all = (cfg.root["ui"] as? JSON)?["loaded"] as? JSON ?? [:], hit = false
                for d in cfg.deviceIds {
                    var rec = cfg.loaded(d)
                    guard var x = rec[what] as? JSON, x["id"] as? String == id else { continue }
                    x["name"] = name; rec[what] = x; all[d] = rec; hit = true
                }
                if hit { var u = cfg.root["ui"] as? JSON ?? [:]; u["loaded"] = all; cfg.set("ui", u) }
            }
            if what == "device" { cfg.reloadProfiles() }
            dirty()
            ui?.event(["kind": "store", "what": what, "items": storeItems(what)])
        case "storeDelete":
            guard let id = m["id"] as? String else { return true }
            if Store.delete(what, id) {
                toast("Moved to OpenPad's trash folder")
                if what == "mapping" {
                    for d in cfg.deviceIds { if let pid = cfg.profile(d)?.id, cfg.lastMapping(profile: pid) == id { cfg.setLastMapping(profile: pid, nil) } }
                }
                for d in cfg.deviceIds where (cfg.loaded(d)[what] as? JSON)?["id"] as? String == id { cfg.markLoaded(what, id: nil, name: nil, device: d) }
            } else { toast("Couldn't delete") }
            if what == "device" { cfg.reloadProfiles() }
            dirty()
            ui?.event(["kind": "store", "what": what, "items": storeItems(what)])
        case "exportItem":
            guard Store.kinds.contains(what) else { return true }
            let opts = ExportOpts(includeSounds: m["includeSounds"] as? Bool ?? false, author: m["author"] as? String,
                                  name: m["name"] as? String, note: m["note"] as? String)
            if let path = m["path"] as? String, !path.isEmpty {
                exportItem(what, id: m["id"] as? String, device: dev, opts, to: URL(fileURLWithPath: path))
            } else {
                let base = Store.slug((opts.name?.isEmpty == false ? opts.name : nil) ?? exportName(what, m["id"] as? String, dev))
                ui?.chooseSavePath("\(base).openpad") { [weak self] p in
                    guard let self else { return }
                    guard let p else { self.ui?.event(["kind": "exported", "ok": false, "cancelled": true]); return }
                    self.exportItem(what, id: m["id"] as? String, device: dev, opts, to: URL(fileURLWithPath: p))
                }
            }
        case "importFile":
            guard let path = m["path"] as? String else { return true }
            importFile(URL(fileURLWithPath: path), device: dev, apply: m["apply"] as? Bool ?? false, confirmed: m["confirmed"] as? Bool ?? false)
        default: return shareCommand(cmd, m, dev)
        }
        return true
    }

    /// Name, tags, length, BPM, key of a library file (for layouts saved without sounds).
    func soundInfo(_ path: String) -> JSON? {
        guard let it = library.items.first(where: { $0.path == path }) else { return nil }
        var r: JSON = ["name": it.name, "dur": (it.dur * 100).rounded() / 100]
        if let b = it.bpm { r["bpm"] = b }
        if let k = it.key { r["key"] = k }
        if let t = it.tags {
            let tags = t.tags + t.use
            if !tags.isEmpty { r["tags"] = tags }
            if let s = t.source { r["source"] = s }
            if let ty = t.type { r["type"] = ty }
            if let n = t.name, !n.isEmpty { r["name"] = n }
        }
        return r
    }

    /// The library as match candidates.
    var matchCandidates: [Share.Candidate] {
        library.items.map { it in
            let t = it.tags
            return Share.Candidate(path: it.path, name: t?.name ?? it.name, file: it.file, dur: it.dur,
                                   tags: (t?.tags ?? []) + (t?.use ?? []), source: t?.source, bpm: it.bpm)
        }
    }

    /// Apply a saved item to a device. nil = not found / wrong kind. Returns warnings.
    @discardableResult
    func loadStored(_ what: String, _ id: String, device dev: String) -> [String]? {
        guard let j = Store.read(what, id) else { return nil }
        switch what {
        case "mapping":
            let w = cfg.applyMapping(j, device: dev)
            if let pid = cfg.profile(dev)?.id { cfg.setLastMapping(profile: pid, id) }
            cfg.markLoaded("mapping", id: id, name: j["name"] as? String, device: dev)
            dirty(); return w
        case "layout":
            for k in audio.playing where k.hasPrefix(dev + "/") { audio.stop(k) }
            let w = cfg.applyLayout(j, device: dev, resolve: Share.resolver(for: j))
            cfg.markLoaded("layout", id: id, name: j["name"] as? String, device: dev)
            ledSent.removeAll(); preload(); dirty(); return w
        default: return nil
        }
    }

    /// Plugging in a controller loads the last mapping used with it (once per connect).
    func autoLoadMappings() {
        for d in cfg.deviceIds {
            let on = midi.connected(d)
            defer { if on { mappingLoadedFor.insert(d) } else { mappingLoadedFor.remove(d) } }
            guard on, !mappingLoadedFor.contains(d) else { continue }
            autoLoadMapping(d)
        }
    }

    /// One controller just plugged in: load its last mapping, or ask when its buttons have unsaved changes.
    func autoLoadMapping(_ d: String) {
        guard let pid = cfg.profile(d)?.id, let id = cfg.lastMapping(profile: pid), let mj = Store.read("mapping", id) else { return }
        // Only when nothing is unsaved; otherwise ask.
        let rec = (cfg.loaded(d)["mapping"] as? JSON)
        let unsaved = rec != nil ? cfg.mappingDirty(d) : cfg.mappingDirty(d, fallback: mj)
        if unsaved {
            ui?.event(["kind": "askMapping", "device": d, "deviceName": cfg.deviceName(d), "id": id, "name": mj["name"] as? String ?? id])
            log("store: \(d) has unsaved button changes, asked before loading \(id)")
            return
        }
        _ = cfg.applyMapping(mj, device: d)
        cfg.markLoaded("mapping", id: id, name: mj["name"] as? String, device: d); dirty()
        log("store: loaded mapping \(id) for \(d)")
    }

    struct ExportOpts { var includeSounds = false; var author: String? = nil; var name: String? = nil; var note: String? = nil }

    func exportItem(_ what: String, id: String?, device dev: String, includeSounds: Bool, author: String?, to url: URL) {
        exportItem(what, id: id, device: dev, ExportOpts(includeSounds: includeSounds, author: author), to: url)
    }

    func exportItem(_ what: String, id: String?, device dev: String, _ o: ExportOpts, to url: URL) {
        let includeSounds = o.includeSounds, author = o.author
        var item: JSON?
        var soundPath: (String) -> String? = { _ in nil }
        switch (what, id) {
        case ("device", let id?): item = cfg.profiles[id]?.raw ?? Store.read("device", id)
        case ("device", nil): item = cfg.profile(dev)?.raw
        case (_, let id?): item = Store.read(what, id)
        case ("mapping", nil): item = cfg.mappingSnapshot(dev, name: cfg.deviceName(dev))
        case ("layout", nil): item = cfg.layoutSnapshot(dev, name: cfg.deviceName(dev), info: soundInfo)
        default: break
        }
        guard var j = item else { toast("Nothing to export"); return }
        if let a = author?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { j["author"] = String(a.prefix(60)) }
        if let n = o.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, what != "device" { j["name"] = String(n.prefix(80)) }
        if let n = o.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { j["description"] = String(n.prefix(400)) }
        if what == "layout" { soundPath = Share.resolver(for: j) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r: JSON
            do {
                let w = try Share.export(kind: what, item: j, includeSounds: includeSounds && what == "layout", soundPath: soundPath, to: url)
                r = ["kind": "exported", "ok": true, "path": url.path, "warnings": w]
            } catch { r = ["kind": "exported", "ok": false, "error": "\(error)"] }
            DispatchQueue.main.async { self?.ui?.event(r); self?.toast(r["ok"] as? Bool == true ? "Exported \(url.lastPathComponent)" : "Export failed") }
        }
    }

    /// Open + import a .openpad file. apply = also put it on the device now (mapping / layout).
    func importFile(_ url: URL, device dev: String, apply: Bool, confirmed: Bool = false) {
        let lib = matchCandidates, soundsDir = URL(fileURLWithPath: libraryFolder).appendingPathComponent("Imported", isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var ev: JSON
            do {
                let pkg = try Share.open(url); defer { pkg.close() }
                // A device file from someone else: ask first. It's always added as untested, never replaces one.
                if pkg.kind == "device", !confirmed {
                    let c: JSON = ["kind": "importConfirm", "from": "file", "path": url.path, "name": pkg.name, "what": "device"]
                    DispatchQueue.main.async { self?.ui?.event(c) }
                    return
                }
                let r = try Share.importPackage(pkg, lib: lib, soundsDir: soundsDir)
                ev = ["kind": "imported", "ok": true, "what": r.kind, "id": r.id, "name": r.name, "warnings": r.warnings,
                      "sounds": r.matches.map { ["sound": $0.sound, "name": $0.name, "path": $0.path.map { $0 as Any } ?? NSNull(), "how": $0.how, "score": $0.score] }
                          + r.copiedSounds.map { ["sound": $0.key, "name": URL(fileURLWithPath: $0.value).deletingPathExtension().lastPathComponent, "path": $0.value, "how": "included", "score": 100] }]
                ev["file"] = url.lastPathComponent; ev["hasSounds"] = !r.copiedSounds.isEmpty
            } catch { ev = ["kind": "imported", "ok": false, "error": "\(error)"] }
            DispatchQueue.main.async {
                guard let self else { return }
                if ev["ok"] as? Bool == true {
                    let what = ev["what"] as? String ?? ""
                    if what == "device" { self.cfg.reloadProfiles(); self.refreshDevices(); ev["verified"] = false }
                    if what == "layout", let id = ev["id"] as? String { ev = self.importDetail(ev, id: id) }
                    if apply, let id = ev["id"] as? String, ["mapping", "layout"].contains(what) {
                        if let w = self.loadStored(what, id, device: dev) { ev["applied"] = true; ev["warnings"] = (ev["warnings"] as? [String] ?? []) + w }
                        else { ev["applied"] = false }
                    }
                    if what == "layout", (ev["sounds"] as? [JSON] ?? []).contains(where: { $0["how"] as? String == "included" }) { self.rescanLibrary() }
                    self.dirty()
                }
                self.ui?.event(ev)
            }
        }
    }

    /// v0.8 knobs / faders / extra buttons, per the device's mapping (`controls` in the device's config).
    /// 0-127 → master volume (output mixer, saved), volume of the pad last hit on this controller, or MIDI on OpenPad Out.
    func control(_ c: Profile.Control, value v: Int, device dev: String, source: String) {
        let job = ((cfg.dev(dev)["controls"] as? JSON)?[c.key] as? JSON)?["job"] as? String ?? "none"
        let x = Double(max(0, min(127, v))) / 127
        switch job {
        case "masterVolume":
            audio.engine.mainMixerNode.outputVolume = Float(x)
            knobSettled { [weak self] in guard let self else { return }; var a = self.cfg.audio; a["master"] = (x * 100).rounded(); self.cfg.set("audio", a) }
            midiLog("\(source) → master \(Int(x * 100))%")
        case "padVolume":
            guard let (b, i) = lastHit[dev] else { midiLog("\(source) → pad volume (hit a pad first)"); return }
            let vol = (x * 100).rounded()
            audio.setVolume(Config.key(dev, b, i), Float(x))
            knobSettled { [weak self] in self?.cfg.setPad(b, i, ["volume": vol], device: dev); self?.dirty() }
            midiLog("\(source) → B\(b) pad \(i + 1) volume \(Int(vol))")
        case "midi":
            let ch = cfg.sideChannel + cfg.outBase(dev)
            midi.toApps([c.note != nil ? (v > 0 ? .on(ch, c.note!, v) : .off(ch, c.note!)) : .cc(ch, c.cc ?? 0, v)])
            midiLog("\(source) → OpenPad Out ch\(ch)")
        default: midiLog("\(source) (\(c.label): not mapped)")
        }
    }

    /// Knobs send many messages a second: the sound changes now, the save + screen update once the knob rests (0.25 s).
    func knobSettled(_ f: @escaping () -> Void) {
        knobWork?.cancel()
        let w = DispatchWorkItem(block: f); knobWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }
}

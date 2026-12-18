import Foundation
import AVFoundation

/// v0.7 checks: tag I/O (ID3 in wav/aif/mp3, Vorbis in flac), SoundTags rules, TagStore, TagIndex. Pure: temp files only.
/// OPENPAD_GA_KEEP=<dir> copies the files this run wrote there (for an outside check with mutagen / afinfo).
extension Smoke {
    @discardableResult public static func runGA() -> Int32 {
        let before = fails
        print("── v0.7 (tag I/O) ──")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mf3d-ga-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? fm.removeItem(at: dir); try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let keep = ProcessInfo.processInfo.environment["OPENPAD_GA_KEEP"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let keep { try? fm.createDirectory(at: keep, withIntermediateDirectories: true) }
        func keepCopy(_ u: URL, _ name: String) { if let keep { let d = keep.appendingPathComponent(name); try? fm.removeItem(at: d); try? fm.copyItem(at: u, to: d) } }

        // ── helpers (independent of Tags.swift: hand-built bytes) ──
        func ss(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
        func be(_ n: Int) -> [UInt8] { [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
        func le(_ n: Int) -> [UInt8] { Array(be(n).reversed()) }
        func le16(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF)] }
        func f24(_ id: String, _ b: [UInt8]) -> [UInt8] { Array(id.utf8) + ss(b.count) + [0, 0] + b }
        func f23(_ id: String, _ b: [UInt8]) -> [UInt8] { Array(id.utf8) + be(b.count) + [0, 0] + b }
        func tag(_ major: UInt8, _ flags: UInt8, _ body: [UInt8]) -> [UInt8] { [0x49, 0x44, 0x33, major, 0, flags] + ss(body.count) + body }
        func u8(_ s: String) -> [UInt8] { Array(s.utf8) }
        func u16le(_ s: String) -> [UInt8] { [0xFF, 0xFE] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }
        func u16be(_ s: String) -> [UInt8] { s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } }
        func bytes(_ u: URL) -> [UInt8] { (try? [UInt8](Data(contentsOf: u))) ?? [] }
        func put(_ u: URL, _ b: [UInt8]) { try? Data(b).write(to: u) }
        func mtime(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        func setMtime(_ u: URL, _ d: Date) { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)

        func tone(_ u: URL, frames: Int = 22050, format: AudioFormatID = kAudioFormatLinearPCM, bigEndian: Bool = false) -> Bool {
            var s: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]
            if format == kAudioFormatLinearPCM { s[AVLinearPCMBitDepthKey] = 16; s[AVLinearPCMIsFloatKey] = false; s[AVLinearPCMIsBigEndianKey] = bigEndian }
            else { s[AVEncoderBitDepthHintKey] = 16 }
            do {
                let f = try AVAudioFile(forWriting: u, settings: s, commonFormat: .pcmFormatFloat32, interleaved: false)
                let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
                buf.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames { buf.floatChannelData![0][i] = Float(0.5 * sin(2 * Double.pi * 440 * Double(i) / 44100)) }
                try f.write(from: buf)
                return true
            } catch { print("   tone \(u.lastPathComponent): \(error)"); return false }
        }
        func decode(_ u: URL) -> [Float]? {
            guard let f = try? AVAudioFile(forReading: u), f.length > 0,
                  let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return nil }
            return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        }
        /// RIFF (le) / FORM (be): chunk list + outer size.
        func chunks(_ b: [UInt8], bigE: Bool) -> (outer: Int, list: [(String, Int, Int)])? {
            guard b.count >= 12 else { return nil }
            func n(_ i: Int) -> Int { bigE ? Int(b[i]) << 24 | Int(b[i+1]) << 16 | Int(b[i+2]) << 8 | Int(b[i+3]) : Int(b[i+3]) << 24 | Int(b[i+2]) << 16 | Int(b[i+1]) << 8 | Int(b[i]) }
            var p = 12, out: [(String, Int, Int)] = []
            while p + 8 <= b.count { let s = n(p + 4); out.append((String(decoding: b[p..<p+4], as: UTF8.self), p, s)); p += 8 + s + (s & 1) }
            return (n(4), out)
        }
        func appendChunk(_ u: URL, _ id: String, _ data: [UInt8], bigE: Bool = false) {
            var b = bytes(u)
            b += u8(id) + (bigE ? be(data.count) : le(data.count)) + data + (data.count & 1 == 1 ? [0] : [])
            let s = bigE ? be(b.count - 8) : le(b.count - 8); b[4] = s[0]; b[5] = s[1]; b[6] = s[2]; b[7] = s[3]
            put(u, b)
        }
        func id3Frames(_ u: URL) -> [ID3Frame] {
            let b = bytes(u)
            if b.starts(with: [0x49, 0x44, 0x33]) { return ID3.parse(b)?.frames ?? [] }
            guard let c = chunks(b, bigE: b.starts(with: u8("FORM")))?.list.first(where: { $0.0 == "id3 " || $0.0 == "ID3 " }) else { return [] }
            return ID3.parse(Array(b[(c.1 + 8)..<(c.1 + 8 + c.2)]))?.frames ?? []
        }
        func sample() -> SoundTags {
            var t = SoundTags()
            _ = t.mergeAuto(["name": "Come Back Here", "source": "Shadow Klash", "publisher": "Neon Forge", "type": "voice line",
                             "said": "Come back here!", "tags": ["Video Game", "shadow klash", "ninja"], "use": ["hype", "comedy"],
                             "status": ["said": "done", "ai": "done"]])
            return t
        }

        // ── 1. SoundTags rules ──
        check(SoundTags.cleanList(["  Hype ", "hype", "", "Comedy"]) == ["hype", "comedy"], "cleanList: trim, lowercase, de-dupe, drop empty")
        check(SoundTags.cleanList((0..<40).map { "t\($0)" }).count == 24 && SoundTags.cleanList([String(repeating: "x", count: 60)])[0].count == 40,
              "cleanList caps: 24 items, 40 chars")
        check(SoundTags.cleanList("a, B ,c,,a") == ["a", "b", "c"] && SoundTags.cleanList(nil).isEmpty, "cleanList: comma string, nil")

        var t = SoundTags()
        check(t.needsAuto && t.version == 0, "new tags: version 0, needs auto")
        var ch = t.mergeAuto(["name": "Air Horn", "type": "sfx", "tags": ["Horn", "hype"], "status": ["ai": "pending"]])
        check(ch && t.version == 2 && t.name == "Air Horn" && t.tags == ["horn", "hype"] && t.auto == ["name", "type", "tags"] && t.status["ai"] == "pending",
              "mergeAuto on v0: fills, joins auto, version 2")
        ch = t.mergeAuto(["name": "Better Name", "tags": ["dj classic", "horn"]])
        check(ch && t.name == "Better Name" && t.tags == ["horn", "hype", "dj classic"], "mergeAuto: auto field replaced, tags unioned in order")
        t.applyUser(["name": "My Horn", "use": ["Hype", "drop"]])
        check(t.user == ["name", "use"] && !t.auto.contains("name") && t.name == "My Horn" && t.use == ["hype", "drop"], "applyUser: sets, user-owned, out of auto")
        _ = t.mergeAuto(["name": "AI Name", "use": ["raffle"], "source": "Generic"])
        check(t.name == "My Horn" && t.use == ["hype", "drop"] && t.source == "Generic", "mergeAuto never touches user fields (fills empty source)")
        var t2 = SoundTags(); t2.type = "loop"
        _ = t2.mergeAuto(["type": "sfx"])
        check(t2.type == "loop", "mergeAuto: filled non-auto field kept")
        _ = t2.mergeAuto(["said": ""])
        check(t2.said == "" && t2.auto.contains("said"), "mergeAuto: said \"\" (checked, no words) is a value")
        t.applyUser(["name": NSNull(), "source": ""])
        check(t.name == nil && t.source == nil && t.user.isSuperset(of: ["name", "source"]), "applyUser: null / \"\" clears")
        var v1 = SoundTags(); v1.version = 1; v1.name = "Crispy"
        check(!v1.mergeAuto(["name": "X", "tags": ["y"]]) && v1.name == "Crispy" && !v1.needsAuto, "v1: never auto-tagged (mergeAuto false, needsAuto false)")
        v1.applyUser(["said": "Crispy!"])
        check(v1.version == 2 && v1.user == Set(SoundTags.fields) && v1.status["ai"] == "done" && !v1.needsAuto, "v1 edited → v2, every field user-owned, ai done")
        var t3 = SoundTags(); t3.version = 2; t3.status["ai"] = "failed"
        check(t3.needsAuto, "v2 with ai failed still needs auto")
        var t4 = SoundTags(); t4.origin = ["site": "youtube", "id": "abc123", "title": "x"]
        check(t4.json["origin"] as? String == "https://www.youtube.com/watch?v=abc123" && t4.json["v"] as? Int == 0, "json: v1 origin object → URL string")
        t4.extra["kind"] = "one-shot"
        var t5 = t4; t5.extra["kind"] = "loop"
        check(t4 != t5 && t4 == t4, "Equatable compares extra")

        // ── 2. WAV round trip ──
        let wav = dir.appendingPathComponent("tone.wav")
        if tone(wav) {
            let pcm = decode(wav)
            setMtime(wav, old)
            let want = sample()
            do { try TagIO.write(wav, want, folder: "Video Games"); check(true, "wav: write") } catch { check(false, "wav: write threw \(error)") }
            let r = TagIO.read(wav)
            check(r?.version == 2 && r?.name == "Come Back Here" && r?.source == "Shadow Klash" && r?.publisher == "Neon Forge" && r?.type == "voice line"
                  && r?.said == "Come back here!" && r?.tags == ["video game", "shadow klash", "ninja"] && r?.use == ["hype", "comedy"]
                  && r?.status == ["said": "done", "ai": "done"] && r?.auto == want.auto, "wav: every field reads back")
            check(r?.known["album"] == "OpenPad Sounds - Video Games" && r?.known["title"] == "Come Back Here", "wav: TALB = OpenPad Sounds - <folder>, TIT2 = name")
            let b = bytes(wav), c = chunks(b, bigE: false)
            check(c?.outer == b.count - 8 && c?.list.filter { $0.0 == "id3 " }.count == 1, "wav: RIFF size = file - 8, one id3 chunk")
            check(pcm != nil && decode(wav) == pcm, "wav: AVAudioFile decodes the same samples after write")
            check(mtime(wav) == old, "wav: modification date kept")
            let fr = id3Frames(wav).map(\.id)
            check(["TIT2", "TPE1", "TALB", "TCON", "COMM", "TIT1", "GRP1", "TPUB", "TXXX"].allSatisfy(fr.contains), "wav: all owned frames written (\(fr))")
            let size1 = b.count
            do { try TagIO.write(wav, want, folder: "Video Games") } catch { check(false, "wav: rewrite threw \(error)") }
            check(bytes(wav).count == size1 && id3Frames(wav).count == fr.count, "wav: rewrite is stable (same size, no duplicate frames)")
            keepCopy(wav, "ga-tone.wav")
        } else { check(false, "make test wav") }

        // ── 3. Unknown frames kept byte-for-byte + a real song's title kept ──
        let song = dir.appendingPathComponent("song.wav")
        if tone(song, frames: 4410) {
            let geob = f24("GEOB", [0] + u8("application/octet-stream") + [0, 0] + u8("Serato Markers2") + [0] + [1, 1, 0xFF, 0x00, 0xFF, 0xE0, 7, 8, 9])
            let tbpm = f24("TBPM", [0] + u8("120")), apic = f24("APIC", [0] + u8("image/png") + [0, 3, 0] + [0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
            let tit2 = f24("TIT2", [3] + u8("Real Song")), tpe1 = f24("TPE1", [3] + u8("Real Artist"))
            let grp = f24("GRP1", [3] + u8("Wedding"))
            appendChunk(song, "id3 ", tag(4, 0, tit2 + tpe1 + geob + tbpm + apic + grp))
            let pcm = decode(song)
            let r0 = TagIO.read(song)
            check(r0?.version == 0 && r0?.known["title"] == "Real Song" && r0?.known["bpm"] == "120" && r0?.needsAuto == true, "song: v0, known title/bpm, needs auto")
            var t = r0 ?? SoundTags()
            _ = t.mergeAuto(["name": "Real Song Hook", "source": "Someone", "use": ["hype"], "type": "hook"])
            do { try TagIO.write(song, t, folder: "") } catch { check(false, "song: write threw \(error)") }
            let frs = id3Frames(song)
            check(frs.contains { $0.raw == geob } && frs.contains { $0.raw == tbpm } && frs.contains { $0.raw == apic }, "song: GEOB, TBPM, APIC kept byte-for-byte")
            check(frs.contains { $0.raw == tit2 } && frs.contains { $0.raw == tpe1 } && frs.contains { $0.raw == grp }, "song: its own title/artist/grouping kept (not the user's edit)")
            let r1 = TagIO.read(song)
            check(r1?.name == "Real Song Hook" && r1?.known["title"] == "Real Song" && r1?.known["album"] == "OpenPad Sounds", "song: our name lives in MF3D_TAGS; TALB \"OpenPad Sounds\" for the top folder")
            check(decode(song) == pcm, "song: samples unchanged")
            var t2 = r1 ?? SoundTags(); t2.applyUser(["name": "User Title"])
            do { try TagIO.write(song, t2, folder: "") } catch { check(false, "song: user write threw \(error)") }
            check(TagIO.read(song)?.known["title"] == "User Title" && id3Frames(song).contains { $0.raw == geob }, "song: user's name edit replaces TIT2, GEOB still kept")
            keepCopy(song, "ga-song.wav")
        } else { check(false, "make song wav") }

        // ── 4. AIFF ──
        let aif = dir.appendingPathComponent("tone.aif")
        if tone(aif, frames: 4411, bigEndian: true) {
            let pcm = decode(aif)
            do { try TagIO.write(aif, sample(), folder: "Crowd") } catch { check(false, "aif: write threw \(error)") }
            let b = bytes(aif), c = chunks(b, bigE: true)
            check(TagIO.read(aif)?.name == "Come Back Here" && c?.outer == b.count - 8 && c?.list.contains { $0.0 == "ID3 " } == true, "aif: round trip, FORM size right, 'ID3 ' chunk")
            check(pcm != nil && decode(aif) == pcm, "aif: same samples after write")
            keepCopy(aif, "ga-tone.aif")
        } else { check(false, "make test aif") }

        // ── 5. Odd-size chunks + pad bytes + bytes after the RIFF body ──
        let odd = dir.appendingPathComponent("odd.wav")
        do {
            let n = 1001
            let fmt: [UInt8] = le16(1) + le16(1) + le(8000) + le(8000) + le16(1) + le16(8)
            let data = (0..<n).map { UInt8(128 + Int(60 * sin(Double($0) / 5))) }
            var body = u8("WAVE") + u8("fmt ") + le(16) + fmt + u8("junk") + le(3) + [1, 2, 3] + [0]
            body += u8("data") + le(n) + data + [0]
            put(odd, u8("RIFF") + le(body.count) + body + u8("TAIL"))
            let pcm = decode(odd)
            do { try TagIO.write(odd, sample(), folder: "") } catch { check(false, "odd: write threw \(error)") }
            let b = bytes(odd), c = chunks(Array(b.dropLast(4)), bigE: false)
            let ids = c?.list.map(\.0) ?? []
            check(ids == ["fmt ", "junk", "data", "id3 "] && c?.outer == b.count - 8 - 4, "odd: chunks kept in order, id3 appended, RIFF size right (\(ids))")
            if let j = c?.list.first(where: { $0.0 == "junk" }), let d = c?.list.first(where: { $0.0 == "data" }) {
                check(Array(b[(j.1 + 8)..<(j.1 + 12)]) == [1, 2, 3, 0] && d.2 == n && Array(b[(d.1 + 8)..<(d.1 + 8 + n)]) == data,
                      "odd: 3-byte chunk + pad and 1001-byte data kept byte-equal")
            } else { check(false, "odd: chunks found") }
            check(Array(b.suffix(4)) == u8("TAIL"), "odd: bytes after the RIFF body kept")
            check(pcm != nil && decode(odd) == pcm, "odd: 8-bit samples decode the same")
        }

        // ── 6. MP3 (hand-built frames) incl. an ID3v2.3 tag with GEOB ──
        let mp3 = dir.appendingPathComponent("tone.mp3")
        var frames: [UInt8] = []
        for i in 0..<20 { frames += [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: UInt8(i), count: 413) }
        let geob3 = f23("GEOB", [0] + u8("application/octet-stream") + [0, 0] + u8("Serato Autotags") + [0] + [1, 1, 0x31, 0x32, 0])
        put(mp3, tag(3, 0, f23("TIT2", [0] + u8("Old Title")) + geob3 + f23("TKEY", [0] + u8("8A")) + [UInt8](repeating: 0, count: 64)) + frames)
        do {
            var t = TagIO.read(mp3) ?? SoundTags()
            check(t.version == 0 && t.known["title"] == "Old Title" && t.known["key"] == "8A", "mp3: v2.3 tag read (title, key)")
            _ = t.mergeAuto(["name": "Clip", "tags": ["café", "🎉 party"]])
            do { try TagIO.write(mp3, t, folder: "Hooks") } catch { check(false, "mp3: write threw \(error)") }
            let b = bytes(mp3)
            check(b[3] == 3 && Array(b.suffix(frames.count)) == frames, "mp3: stays ID3v2.3, audio frames byte-equal")
            check(id3Frames(mp3).contains { $0.raw == geob3 } && TagIO.read(mp3)?.tags == ["café", "🎉 party"], "mp3: GEOB kept, UTF-16 tags (é, emoji) round trip")
            keepCopy(mp3, "ga-tone.mp3")
        }

        // ── 7. FLAC ──
        let flac = dir.appendingPathComponent("tone.flac")
        if tone(flac, frames: 8000, format: kAudioFormatFLAC) {
            let pcm = decode(flac)
            var t = sample(); t.extra["kind"] = "one-shot"
            do { try TagIO.write(flac, t, folder: "DJ FX"); check(true, "flac: write") } catch { check(false, "flac: write threw \(error)") }
            let r = TagIO.read(flac)
            check(r?.name == "Come Back Here" && r?.use == ["hype", "comedy"] && r?.extra["kind"] as? String == "one-shot" && r?.known["genre"] == "voice line",
                  "flac: Vorbis round trip (GENRE = type, extra keys kept)")
            check(pcm != nil && decode(flac) == pcm, "flac: same samples after write")
            keepCopy(flac, "ga-tone.flac")
        } else { check(false, "make test flac (AVAudioFile FLAC encoder)") }

        // ── 8. Odd tags: v2.3 Latin-1, UTF-16, unsync, v2.2, corrupt ──
        let raw = dir.appendingPathComponent("raw.mp3")
        let json = #"{"v":2,"name":"Ünï","tags":["a"],"use":[],"status":{"ai":"done"},"zz":{"keep":1}}"#
        put(raw, tag(3, 0, f23("TXXX", [0] + u8("MF3D_TAGS") + [0] + Array(json.data(using: .isoLatin1)!)) + f23("TPE1", [0, 0x52, 0xE9])) + frames)
        let r8 = TagIO.read(raw)
        check(r8?.version == 2 && r8?.name == "Ünï" && r8?.known["artist"] == "Ré" && (r8?.extra["zz"] as? [String: Any])?["keep"] as? Int == 1,
              "v2.3 read: Latin-1 + MF3D_TAGS, unknown JSON key kept")
        put(raw, tag(4, 0, f24("TIT2", [1] + u16le("Café 🎛")) + f24("TPE1", [2] + u16be("Ñandú"))) + frames)
        check(TagIO.read(raw)?.known["title"] == "Café 🎛" && TagIO.read(raw)?.known["artist"] == "Ñandú", "UTF-16 BOM + UTF-16BE read (é, emoji)")
        // tag-wide unsync (v2.3): ÿé = FF E9 → stored FF 00 E9
        put(raw, tag(3, 0x80, u8("TIT2") + be(4) + [0, 0] + [0, 0xFF, 0x00, 0xE9, 0x41]) + frames)   // frame size = de-unsynced size
        check(TagIO.read(raw)?.known["title"] == "ÿéA", "unsync read (v2.3 tag-wide)")
        put(raw, tag(4, 0, Array("TIT2".utf8) + ss(6) + [0, 0x02] + [0, 0xFF, 0x00, 0xE9, 0x42, 0x43]) + frames)
        check(TagIO.read(raw)?.known["title"] == "ÿéBC", "unsync read (v2.4 frame flag)")
        put(raw, tag(2, 0, u8("TT2") + [0, 0, 5] + [0] + u8("Oldy")) + frames)
        let before22 = bytes(raw)
        check(TagIO.read(raw)?.known["title"] == "Oldy", "v2.2 read (TT2)")
        check((try? TagIO.write(raw, sample(), folder: "")) == nil && bytes(raw) == before22, "v2.2 write throws, file untouched")
        // corrupt: frame size runs past the tag
        let bad = dir.appendingPathComponent("bad.wav")
        if tone(bad, frames: 1000) {
            appendChunk(bad, "id3 ", tag(4, 0, Array("TIT2".utf8) + ss(500) + [0, 0] + [3] + u8("x")))
            let b0 = bytes(bad)
            check(TagIO.read(bad) != nil, "corrupt ID3: read doesn't crash (returns tags)")
            check((try? TagIO.write(bad, sample(), folder: "")) == nil && bytes(bad) == b0, "corrupt ID3: write throws, file untouched")
            var b1 = b0; b1[4] = 0xFF; b1[5] = 0xFF; put(bad, b1)
            check(TagIO.read(bad) == nil && (try? TagIO.write(bad, sample(), folder: "")) == nil && bytes(bad) == b1, "bad RIFF size: read nil, write throws, untouched")
        }
        let leftovers = (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasSuffix(".tmp") } ?? ["?"]
        check(leftovers.isEmpty, "no temp files left behind (\(leftovers))")
        check(!TagIO.canWrite(dir.appendingPathComponent("x.m4a")) && !TagIO.canWrite(URL(fileURLWithPath: "/Applications/OpenPad.app/Contents/Resources/a.wav")),
              "canWrite: no m4a, never inside an app bundle")
        check(TagIO.read(dir.appendingPathComponent("missing.wav")) == nil && TagIO.read(dir.appendingPathComponent("x.txt")) == nil, "read: missing / unknown → nil")

        // ── 9. Fixtures (mutagen-written v1 files, tools/make-fixtures.py) ──
        let fx = URL(fileURLWithPath: TestFixtures.root)
        if fm.fileExists(atPath: fx.appendingPathComponent("_tags.json").path) {
            var f1 = TagIO.read(fx.appendingPathComponent("Video Games/Come Back Here 1.wav"))
            check(f1?.version == 1 && f1?.name == "Come Back Here 1" && f1?.source == "Shadow Klash" && f1?.publisher == "Neon Forge"
                  && f1?.type == "voice line" && f1?.said == "Come back here!" && f1?.tags.contains("shadow klash") == true
                  && f1?.use == ["fun", "hype"] && f1?.extra["kind"] as? String == "one-shot", "fixture v1 (mutagen): every field, kind in extra")
            check(f1?.needsAuto == false && f1?.mergeAuto(["name": "x"]) == false, "fixture v1: user-owned, never auto")
            let all = (fm.enumerator(atPath: fx.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".wav") && !$0.hasPrefix("untagged/") }
            let reads = all.compactMap { TagIO.read(fx.appendingPathComponent($0)) }
            check(all.count >= 80 && reads.count == all.count && reads.allSatisfy { $0.version == 1 }, "fixtures: all \(all.count) tagged files read as v1")
            check(reads.filter { $0.tags.contains("shadow klash") }.count == 5, "fixtures: exactly 5 Shadow Klash sounds")
            let sp = fx.appendingPathComponent("untagged/Test Artist - Test Song (Hook).mp3")
            let s0 = TagIO.read(sp)
            check(s0?.version == 0 && s0?.known["title"] == "Test Song (Hook)" && s0?.known["artist"] == "Test Artist" && s0?.known["bpm"] == "120" && s0?.known["key"] == "8A",
                  "fixture song (mutagen v2.3): known title/artist/bpm/key")
            let sc = dir.appendingPathComponent("song-copy.mp3"); try? fm.copyItem(at: sp, to: sc)
            let geobs = id3Frames(sc).filter { $0.id == "GEOB" }.map(\.raw), audio0 = Array(bytes(sc).dropFirst(ID3.tagLength(bytes(sc)) ?? 0))
            var st = s0 ?? SoundTags(); _ = st.mergeAuto(["name": "Test Song (Hook)", "type": "hook", "tags": ["hook"]])
            do { try TagIO.write(sc, st, folder: "Hooks") } catch { check(false, "fixture song write threw \(error)") }
            let sb = bytes(sc)
            check(!geobs.isEmpty && id3Frames(sc).filter { $0.id == "GEOB" }.map(\.raw) == geobs && Array(sb.dropFirst(ID3.tagLength(sb) ?? 0)) == audio0,
                  "fixture song: mutagen GEOB + mp3 audio byte-equal after our write")
            keepCopy(sc, "ga-fixture-song.mp3")
            let c = dir.appendingPathComponent("crispy.wav"); try? fm.copyItem(at: fx.appendingPathComponent("Video Games/Crispy.wav"), to: c)
            var tt = TagIO.read(c) ?? SoundTags(); tt.applyUser(["tags": tt.tags + ["easter egg 2"]])
            do { try TagIO.write(c, tt, folder: "Video Games") } catch { check(false, "crispy edit threw \(error)") }
            let r = TagIO.read(c)
            check(r?.version == 2 && r?.tags.contains("easter egg 2") == true && r?.extra["kind"] as? String == "one-shot" && r?.originString == nil
                  && (r?.origin as? [String: Any])?["site"] as? String == "youtube", "v1 fixture edited by the user → v2, origin object + kind kept")
            keepCopy(c, "ga-crispy-edited.wav")
        } else { print("   (no fixtures: run tools/make-fixtures.py) — skipping fixture checks") }

        // ── 10. TagStore ──
        let ts = dir.appendingPathComponent("store.wav")
        if tone(ts, frames: 2000) {
            var got: SoundTags?, err: Error?, n = 0
            TagStore.shared.update(ts.path, folder: "A", { t in _ = t.mergeAuto(["name": "One"]) }) { _, _ in n += 1 }
            TagStore.shared.update(ts.path, folder: "A", { t in t.applyUser(["name": "Two"]) }) { _, _ in n += 1 }
            TagStore.shared.update(ts.path, folder: "A", { t in _ = t.mergeAuto(["name": "Three", "type": "sfx"]) }) { t, e in got = t; err = e; n += 1 }
            let until = Date().addingTimeInterval(10)
            while n < 3 && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            check(n == 3 && err == nil && got?.name == "Two" && got?.type == "sfx" && TagIO.read(ts)?.name == "Two", "TagStore: serial updates, done on main, user edit survives auto")
        }

        // ── 11. TagIndex ──
        let lib = dir.appendingPathComponent("lib", isDirectory: true)
        try? fm.createDirectory(at: lib.appendingPathComponent("Video Games"), withIntermediateDirectories: true)
        let a = lib.appendingPathComponent("Video Games/a.wav"), bb = lib.appendingPathComponent("b.wav")
        if tone(a, frames: 1000), tone(bb, frames: 1000) {
            try? TagIO.write(a, sample(), folder: "Video Games")
            put(lib.appendingPathComponent("_tags.json"), u8(#"{"schema":1,"aliases":{"pixel works":"pixel works","horn":"Horn custom"},"items":[{"file":"Video Games/a.wav","name":"a"}]}"#))
            let ix = TagIndex(folder: lib.path)
            check(ix.aliases["pixel works"] == "pixel works" && ix.aliases["horn"] == "Horn custom" && ix.aliases["claps"] == "applause", "TagIndex: v1 aliases kept + defaults added")
            let m = ix.tags(for: [a.path, bb.path])
            check(m[a.path]?.name == "Come Back Here" && m[bb.path]?.version == 0, "TagIndex: tags read from files")
            ix.save()
            let j = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lib.appendingPathComponent("_tags.json")))) as? JSON
            let items = j?["items"] as? [JSON] ?? []
            check(j?["schema"] as? Int == 2 && items.count == 2 && items.first?["file"] as? String == "Video Games/a.wav" && items.first?["folder"] as? String == "Video Games"
                  && items.first?["size"] != nil && items.first?["mtime"] != nil, "TagIndex: saved schema 2 (relative file, folder, size, mtime)")
            // reuse: make the file unreadable — a matching size+mtime must not need a read
            try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: a.path)
            let ix2 = TagIndex(folder: lib.path)
            check(ix2.tags(for: [a.path])[a.path]?.name == "Come Back Here", "TagIndex: entry reused by size+mtime (no file read)")
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: a.path)
            var t = TagIO.read(a)!; t.applyUser(["name": "Changed"]); try? TagIO.write(a, t, folder: "Video Games")
            check(ix2.tags(for: [a.path])[a.path]?.name == "Changed", "TagIndex: changed file (size) re-read")
            ix2.set(a.path, t); ix2.save()
            check(TagIndex(folder: lib.path).aliases["horn"] == "Horn custom", "TagIndex: aliases survive save")
            // thread safety smoke: hammer from several threads
            DispatchQueue.concurrentPerform(iterations: 8) { i in
                if i % 2 == 0 { _ = ix2.tags(for: [a.path, bb.path]) } else { ix2.set(bb.path, SoundTags()); ix2.save() }
                _ = ix2.aliases
            }
            check(TagIndex(folder: lib.path).tags(for: [bb.path])[bb.path] != nil, "TagIndex: concurrent tags/set/save OK")

            // review fix 2: same-length edit, mtime put back → the inode still changes → re-read, never stale
            var c1 = SoundTags(); _ = c1.mergeAuto(["name": "cat"]); try? TagIO.write(bb, c1, folder: "")
            let ix3 = TagIndex(folder: lib.path)
            let size0 = bytes(bb).count
            check(ix3.tags(for: [bb.path])[bb.path]?.name == "cat", "TagIndex: 'cat' indexed")
            var c2 = TagIO.read(bb)!; c2.applyUser(["name": "dog"]); c2.user = c1.user; c2.auto = c1.auto
            try? TagIO.write(bb, c2, folder: "")
            check(bytes(bb).count == size0 && ix3.tags(for: [bb.path])[bb.path]?.name == "dog", "TagIndex: same-length edit with kept mtime re-read (inode key)")
            ix3.save()
            let saved = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: lib.appendingPathComponent("_tags.json")))) as? JSON)?["items"] as? [JSON]
            check(saved?.contains { $0["file"] as? String == "b.wav" && $0["ino"] != nil && $0["name"] as? String == "dog" } == true, "TagIndex: saved entry has ino + fresh tags")
            // stale temp sweep
            let oldTmp = lib.appendingPathComponent("Video Games/.a.wav.mf3d-0A1B2C3D.tmp"), newTmp = lib.appendingPathComponent(".b.wav.openpad-0A1B2C3E.tmp")
            put(oldTmp, [1]); put(newTmp, [1]); setMtime(oldTmp, old)
            _ = TagIndex(folder: lib.path)
            check(!fm.fileExists(atPath: oldTmp.path) && fm.fileExists(atPath: newTmp.path), "TagIndex init: stale (>10 min) temp removed, fresh one kept")
            try? fm.removeItem(at: newTmp)
        }

        // ── 12. Review fixes (12/17) ──
        let rv = dir.appendingPathComponent("race.wav")
        if tone(rv, frames: 3000) {
            // fix 1: another app saves the file while we write → throw, their file wins
            TagIO.testHookBeforeReplace = { u in var b = bytes(u); b[b.count - 1] ^= 0x55; put(u, b) }
            let threw = (try? TagIO.write(rv, sample(), folder: "")) == nil
            TagIO.testHookBeforeReplace = nil
            check(threw && TagIO.read(rv)?.version == 0, "write: file changed mid-write → throws, the other app's file kept")
            let leftover = (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasSuffix(".tmp") } ?? ["?"]
            check(leftover.isEmpty, "write: aborted write leaves no temp file")
            // fix 5: other MF3D_* TXXX frames are not ours → kept byte-for-byte
            let other = f24("TXXX", [3] + u8("MF3D_FUTURE") + [0] + u8("keep me"))
            appendChunk(rv, "id3 ", tag(4, 0, other))
            try? TagIO.write(rv, sample(), folder: "")
            check(id3Frames(rv).contains { $0.raw == other } && TagIO.read(rv)?.name == "Come Back Here", "TXXX MF3D_FUTURE kept (only the 4 MF3D frames are ours)")
            // fix 6: JSON can't hold the value → throw (no "{}"), file untouched
            let b6 = bytes(rv)
            var bad6 = TagIO.read(rv)!; bad6.extra["when"] = Date()
            check((try? TagIO.write(rv, bad6, folder: "")) == nil && bytes(rv) == b6, "write: extra not JSON-safe → throws, file untouched")
            // origin + extra are verified on the way back
            var o6 = TagIO.read(rv)!; o6.origin = ["site": "youtube", "id": "abc_123"]; o6.extra["kind"] = "one-shot"
            do { try TagIO.write(rv, o6, folder: "") } catch { check(false, "origin write threw \(error)") }
            let r6 = TagIO.read(rv)
            check(r6?.originString == "https://www.youtube.com/watch?v=abc_123" && r6?.extra["kind"] as? String == "one-shot", "origin object + extra round trip")
            // MF3D_TAGS from a newer app (v3): never overwritten
            var v3 = TagIO.read(rv)!; v3.version = 3
            check((try? TagIO.write(rv, v3, folder: "")) == nil, "write refuses MF3D_TAGS v > 2")
        } else { check(false, "make race wav") }
        var og = SoundTags()
        og.origin = "javascript:alert(1)"; let js = og.originString
        og.origin = "https://youtu.be/x"; let ht = og.originString
        og.origin = "/Volumes/Music/song.mp3"; let fp = og.originString
        og.origin = ["url": "data:text/html,hi"]; let du = og.originString
        check(js == nil && du == nil && ht == "https://youtu.be/x" && fp == "/Volumes/Music/song.mp3", "originString: only http(s)/file/paths (no javascript:, data:)")
        // fix 4: a broken m4a fails once, then is answered from the failure cache (no 10 s block per scan)
        let m4a = dir.appendingPathComponent("broken.m4a"); put(m4a, [UInt8](repeating: 7, count: 2048))
        let r1 = TagIO.read(m4a)
        TagIO.avLock.lock(); let cached = TagIO.avFailed[m4a.path] != nil; TagIO.avLock.unlock()
        let t0 = Date(); let r2 = TagIO.read(m4a); let dt = Date().timeIntervalSince(t0)
        check(r1 == nil && r2 == nil && cached && dt < 0.05, "readAV: failure cached (2nd read \(Int(dt * 1000)) ms)")

        let n = fails - before
        print(n == 0 ? "Tags: ALL PASS" : "Tags: \(n) FAILED")
        return n == 0 ? 0 : 1
    }
}

/// Test fixture library (tools/make-fixtures.py). OPENPAD_FIXTURES, else ./fixtures/OpenPad Sounds under the current folder
/// (run the tests from the repo root). Missing → the fixture checks are skipped.
enum TestFixtures {
    static var root: String {
        if let e = ProcessInfo.processInfo.environment["OPENPAD_FIXTURES"], !e.isEmpty { return NSString(string: e).expandingTildeInPath }
        return FileManager.default.currentDirectoryPath + "/fixtures/OpenPad Sounds"
    }
}

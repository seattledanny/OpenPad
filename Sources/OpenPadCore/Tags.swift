import Foundation
import AVFoundation

// v0.7: tags live IN the sound files (ID3 in wav/aif/mp3, Vorbis comments in flac).
// Rule one: never damage audio. Frames we don't own are kept byte-for-byte, sizes are fixed, the write goes to a temp file that is
// re-read and checked before it replaces the original, and anything odd throws (the file stays as it was).

// MARK: - SoundTags

public struct SoundTags: Equatable {
    public var name: String?, source: String?, publisher: String?, type: String?, said: String?
    public var tags: [String] = [], use: [String] = []
    public var origin: Any?                       // String or JSON object, kept as found
    public var auto: Set<String> = [], user: Set<String> = []
    public var status: [String: String] = [:]     // "said", "ai"
    public var version = 0                        // 0 = no MF3D_TAGS, 1 = v1 file (embed_id3.py), 2 = ours
    public var known: [String: String] = [:]      // read-only: title, artist, album, genre, bpm, key (raw tag text)
    public var extra: [String: Any] = [:]         // unknown MF3D_TAGS keys, kept on rewrite
    public init() {}

    /// The editable fields (also the keys of `auto` / `user`).
    public static let fields = ["name", "source", "publisher", "type", "said", "tags", "use"]
    static let strFields = ["name", "source", "publisher", "type", "said"]
    /// MF3D_TAGS keys this struct owns (everything else goes to `extra`).
    static let jsonKeys: Set<String> = ["v", "name", "folder", "type", "source", "publisher", "said", "tags", "use", "origin", "auto", "user", "status", "at"]

    public func str(_ k: String) -> String? {
        switch k { case "name": return name; case "source": return source; case "publisher": return publisher
        case "type": return type; case "said": return said; default: return nil }
    }
    mutating func setStr(_ k: String, _ v: String?) {
        switch k { case "name": name = v; case "source": source = v; case "publisher": publisher = v
        case "type": type = v; case "said": said = v; default: break }
    }
    func list(_ k: String) -> [String] { k == "tags" ? tags : use }
    mutating func setList(_ k: String, _ v: [String]) { if k == "tags" { tags = v } else { use = v } }

    public static func == (a: SoundTags, b: SoundTags) -> Bool {
        a.name == b.name && a.source == b.source && a.publisher == b.publisher && a.type == b.type && a.said == b.said
            && a.tags == b.tags && a.use == b.use && a.auto == b.auto && a.user == b.user && a.status == b.status
            && a.version == b.version && a.known == b.known
            && jsonText(a.origin) == jsonText(b.origin) && jsonText(a.extra) == jsonText(b.extra)
    }
    static func jsonText(_ v: Any?) -> String {
        guard let v, !(v is NSNull) else { return "null" }
        guard JSONSerialization.isValidJSONObject([v]),
              let d = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys, .withoutEscapingSlashes]) else { return "<invalid \(Swift.type(of: v))>" }
        return String(decoding: d, as: UTF8.self)
    }

    /// Origin as one string for the page / TXXX MF3D_ORIGIN (v1 object → YouTube URL when it has an id).
    public var originString: String? {
        if let s = origin as? String { return Self.safeOrigin(s) }
        if let o = origin as? [String: Any] {
            if let id = o["id"] as? String, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
               (o["site"] as? String ?? "youtube") == "youtube" { return "https://www.youtube.com/watch?v=\(id)" }
            if let u = o["url"] as? String { return Self.safeOrigin(u) }
        }
        return nil
    }

    /// Only http(s)/file URLs or a file path ("/…", "~/…") — never `javascript:` or other schemes (the page may render it as a link).
    static func safeOrigin(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = t.lowercased()
        guard !t.isEmpty, low.hasPrefix("http://") || low.hasPrefix("https://") || low.hasPrefix("file://") || t.hasPrefix("/") || t.hasPrefix("~/") else { return nil }
        return t
    }
    static let iso = ISO8601DateFormatter()

    /// For the page: {name, source, publisher, type, said, tags, use, origin(String|null), auto, user, status, v}.
    public var json: JSON {
        func n(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }
        return ["name": n(name), "source": n(source), "publisher": n(publisher), "type": n(type), "said": n(said),
                "tags": tags, "use": use, "origin": n(originString), "auto": auto.sorted(), "user": user.sorted(),
                "status": status, "v": version]
    }

    public var needsAuto: Bool { version == 0 || (version == 2 && status["ai"] != "done") }

    /// Auto result in. Fills a field only if it is NOT in `user` and (it is empty OR in `auto`). Filled fields join `auto`.
    /// tags/use: auto values are unioned in (order kept, de-duped) unless the field is user-owned. `status` (dict) is merged.
    /// `origin` (String) is set only when there is none. Never touches a v1 file (returns false). Returns true if anything changed.
    public mutating func mergeAuto(_ a: [String: Any]) -> Bool {
        if version == 1 { return false }
        let before = self
        for k in Self.strFields {
            guard let raw = a[k] as? String, !user.contains(k) else { continue }
            var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.count > 200 { v = String(v.prefix(200)) }
            if v.isEmpty && k != "said" { continue }          // said "" = checked, no words (a real value)
            let cur = str(k)
            let empty = cur == nil || (k != "said" && cur!.isEmpty)
            if empty || auto.contains(k) { setStr(k, v); auto.insert(k) }
        }
        for k in ["tags", "use"] where a[k] != nil && !(a[k] is NSNull) && !user.contains(k) {
            let add = Self.cleanList(a[k])
            if add.isEmpty { continue }
            let merged = Self.cleanList(list(k) + add)
            if merged != list(k) { setList(k, merged); auto.insert(k) }
        }
        if origin == nil, let o = a["origin"] as? String, !o.trimmingCharacters(in: .whitespaces).isEmpty { origin = o }
        if let s = a["status"] as? [String: Any] { for (k, v) in s { if let v = v as? String { status[k] = v } } }
        let changed = self != before
        if changed && version == 0 { version = 2 }
        return changed
    }

    /// The user's edit: sets the given keys (null/"" clears), adds them to `user`, removes them from `auto`. Bumps version to 2.
    /// A v1 file becomes v2 with EVERY field user-owned and status ai "done" (v1 = fully tagged, never auto-tagged).
    public mutating func applyUser(_ patch: JSON) {
        if version == 1 {
            user.formUnion(Self.fields)
            status["ai"] = "done"
            if status["said"] == nil { status["said"] = "done" }
        }
        for (k, v) in patch where Self.fields.contains(k) {
            if Self.strFields.contains(k) {
                let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                setStr(k, (s?.isEmpty ?? true) ? nil : s)
                if k == "said" { status["said"] = "done" }
            } else {
                setList(k, Self.cleanList(v))
            }
            user.insert(k); auto.remove(k)
        }
        version = 2
    }

    /// Clean a list: trim, lowercase, drop empty, de-dupe, ≤ `max` items, each ≤ 40 chars. Accepts [String] or a comma string.
    public static func cleanList(_ a: Any?, max: Int = 24) -> [String] {
        var src: [String] = []
        if let s = a as? String { src = s.split(separator: ",").map(String.init) }
        else if let arr = a as? [Any] { src = arr.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue } }
        var out: [String] = [], seen = Set<String>()
        for x in src {
            var v = x.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if v.count > 40 { v = String(v.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines) }
            if v.isEmpty || seen.contains(v) { continue }
            seen.insert(v); out.append(v)
            if out.count >= max { break }
        }
        return out
    }

    /// From the MF3D_TAGS JSON (v1 = no "v").
    static func fromJSON(_ j: [String: Any]) -> SoundTags {
        var t = SoundTags()
        t.version = (j["v"] as? NSNumber)?.intValue ?? 1
        if t.version < 1 { t.version = 1 }
        for k in strFields { if let s = j[k] as? String { t.setStr(k, s) } }
        t.tags = (j["tags"] as? [Any])?.compactMap { $0 as? String } ?? []
        t.use = (j["use"] as? [Any])?.compactMap { $0 as? String } ?? []
        if let o = j["origin"], !(o is NSNull) { t.origin = o }
        t.auto = Set((j["auto"] as? [Any])?.compactMap { $0 as? String } ?? [])
        t.user = Set((j["user"] as? [Any])?.compactMap { $0 as? String } ?? [])
        if let s = j["status"] as? [String: Any] { for (k, v) in s { if let v = v as? String { t.status[k] = v } } }
        for (k, v) in j where !jsonKeys.contains(k) { t.extra[k] = v }
        return t
    }

    /// MF3D_TAGS JSON text for a write (unknown keys kept; v1 stays v1 = no "v").
    func tagJSON(folder: String) throws -> String {
        guard version <= 2 else { throw TagError("MF3D_TAGS v\(version) is newer than this app (won't overwrite)") }
        var j = extra
        func n(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }
        if version != 1 { j["v"] = 2 }
        j["name"] = n(name); j["folder"] = folder; j["type"] = n(type); j["source"] = n(source); j["publisher"] = n(publisher)
        j["said"] = n(said); j["tags"] = tags; j["use"] = use; j["origin"] = origin ?? NSNull()
        if version != 1 || !auto.isEmpty { j["auto"] = auto.sorted() }
        if version != 1 || !user.isEmpty { j["user"] = user.sorted() }
        if version != 1 || !status.isEmpty { j["status"] = status }
        j["at"] = Self.iso.string(from: Date())
        guard JSONSerialization.isValidJSONObject(j),
              let d = try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            throw TagError("tags can't be saved as JSON (origin/extra holds something JSON can't store)")
        }
        return String(decoding: d, as: UTF8.self)
    }
}

// MARK: - errors

public struct TagError: Error, CustomStringConvertible {
    public let description: String
    init(_ s: String) { description = s }
}

// MARK: - ID3v2

struct ID3Frame {
    var id: String          // 4-char (v2.2 ids mapped)
    var raw: [UInt8]        // header + body exactly as it goes back into the tag (same major version)
    var body: [UInt8]?      // decoded payload (unsync/DLI/group removed); nil = compressed/encrypted
}

struct ID3Tag {
    var major: UInt8
    var frames: [ID3Frame] = []
    var corrupt: String? = nil     // set = we can read some of it, but must not rewrite it

    func text(_ id: String) -> String? {
        let v = frames.filter { $0.id == id }.compactMap { $0.body.flatMap(ID3.textValue) }.filter { !$0.isEmpty }
        return v.isEmpty ? nil : v.joined(separator: ", ")
    }
    func txxx(_ desc: String) -> String? {
        for f in frames where f.id == "TXXX" { if let b = f.body, case let (d, v)? = ID3.descValue(b, lang: false), d == desc { return v } }
        return nil
    }
    func comm() -> String? {
        for f in frames where f.id == "COMM" { if let b = f.body, case let (d, v)? = ID3.descValue(b, lang: true), d.isEmpty, ID3.commLang(b) == "eng" { return v } }
        return nil
    }
}

enum ID3 {
    static let v22: [String: String] = ["TT2": "TIT2", "TP1": "TPE1", "TAL": "TALB", "TCO": "TCON", "COM": "COMM", "TXX": "TXXX",
                                        "TBP": "TBPM", "TKE": "TKEY", "TT1": "TIT1", "GP1": "GRP1", "TPB": "TPUB", "GEO": "GEOB", "PIC": "APIC"]

    static func syncsafe(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 4 <= b.count, b[i] & 0x80 == 0, b[i+1] & 0x80 == 0, b[i+2] & 0x80 == 0, b[i+3] & 0x80 == 0 else { return nil }
        return Int(b[i]) << 21 | Int(b[i+1]) << 14 | Int(b[i+2]) << 7 | Int(b[i+3])
    }
    static func be32(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i+1]) << 16 | Int(b[i+2]) << 8 | Int(b[i+3]) }
    static func syncsafeBytes(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
    static func be32Bytes(_ n: Int) -> [UInt8] { [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }

    static func deUnsync(_ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            out.append(b[i])
            if b[i] == 0xFF && i + 1 < b.count && b[i+1] == 0 { i += 2 } else { i += 1 }
        }
        return out
    }

    /// Total bytes of the tag at the start of `b` (header + body + footer), nil = not an ID3v2 header.
    static func tagLength(_ b: [UInt8]) -> Int? {
        guard b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33, b[3] != 0xFF, b[4] != 0xFF, let s = syncsafe(b, 6) else { return nil }
        return 10 + s + (b[3] >= 4 && b[5] & 0x10 != 0 ? 10 : 0)
    }

    static func parse(_ b: [UInt8]) -> ID3Tag? {
        guard b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return nil }
        let major = b[3]
        var tag = ID3Tag(major: major)
        guard (2...4).contains(major) else { tag.corrupt = "ID3v2.\(major) unknown"; return tag }
        let flags = b[5]
        guard let size = syncsafe(b, 6) else { tag.corrupt = "bad tag size"; return tag }
        if 10 + size > b.count { tag.corrupt = "tag runs past its chunk" }
        var data = Array(b[10..<min(10 + size, b.count)])
        let tagUnsync = flags & 0x80 != 0
        if tagUnsync && major < 4 { data = deUnsync(data) }
        var p = 0
        if flags & 0x40 != 0 {
            if major == 2 { tag.corrupt = "ID3v2.2 compression"; return tag }
            if major == 3 { guard data.count >= 4 else { tag.corrupt = "bad ext header"; return tag }; p = 4 + be32(data, 0) }
            else { guard let s = syncsafe(data, 0) else { tag.corrupt = "bad ext header"; return tag }; p = s }
            if p > data.count { tag.corrupt = "bad ext header"; return tag }
        }
        let hdr = major == 2 ? 6 : 10, idLen = major == 2 ? 3 : 4
        while p + hdr <= data.count {
            if data[p] == 0 {   // padding: must be all zeros
                if data[p...].contains(where: { $0 != 0 }) { tag.corrupt = "junk in padding" }
                break
            }
            let idBytes = data[p..<p+idLen]
            guard idBytes.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) }) else { tag.corrupt = "bad frame id"; break }
            var id = String(decoding: idBytes, as: UTF8.self)
            let fsize: Int
            if major == 2 { fsize = Int(data[p+3]) << 16 | Int(data[p+4]) << 8 | Int(data[p+5]); id = v22[id] ?? id }
            else if major == 3 { fsize = be32(data, p + 4) }
            else { guard let s = syncsafe(data, p + 4) else { tag.corrupt = "frame \(id) size not syncsafe"; break }; fsize = s }
            guard p + hdr + fsize <= data.count else { tag.corrupt = "frame \(id) runs past the tag"; break }
            var raw = Array(data[p..<p+hdr+fsize])
            if major == 4 && tagUnsync { raw[9] |= 0x02 }   // v2.4 tag-wide unsync → mark the frame (no header flag on the way out)
            var body: [UInt8]? = Array(raw[hdr...])
            if major == 3 {
                let f2 = raw[9]
                if f2 & 0xC0 != 0 { body = nil }                        // compressed / encrypted
                else if f2 & 0x20 != 0 { body = Array(body!.dropFirst(1)) }   // group id
            } else if major == 4 {
                let f2 = raw[9]
                if f2 & 0x0C != 0 { body = nil }
                else {
                    var bb = body!
                    if f2 & 0x40 != 0 { bb = Array(bb.dropFirst(1)) }
                    if f2 & 0x01 != 0 { bb = Array(bb.dropFirst(4)) }
                    if f2 & 0x02 != 0 { bb = deUnsync(bb) }
                    body = bb
                }
            }
            tag.frames.append(ID3Frame(id: id, raw: raw, body: body))
            p += hdr + fsize
        }
        return tag
    }

    // ── text ──
    static func decode(_ b: ArraySlice<UInt8>, _ enc: UInt8) -> String {
        let a = Array(b)
        switch enc {
        case 0: return String(bytes: a, encoding: .isoLatin1) ?? ""
        case 1:
            if a.count >= 2 && a[0] == 0xFE && a[1] == 0xFF { return String(bytes: a[2...], encoding: .utf16BigEndian) ?? "" }
            if a.count >= 2 && a[0] == 0xFF && a[1] == 0xFE { return String(bytes: a[2...], encoding: .utf16LittleEndian) ?? "" }
            return String(bytes: a, encoding: .utf16LittleEndian) ?? ""
        case 2: return String(bytes: a, encoding: .utf16BigEndian) ?? ""
        default: return String(bytes: a, encoding: .utf8) ?? String(bytes: a, encoding: .isoLatin1) ?? ""
        }
    }
    /// Split at the first terminator (1 byte for Latin-1/UTF-8, 2 aligned bytes for UTF-16). Returns (before, after) slices.
    static func splitTerm(_ b: ArraySlice<UInt8>, _ enc: UInt8) -> (ArraySlice<UInt8>, ArraySlice<UInt8>) {
        if enc == 1 || enc == 2 {
            var i = b.startIndex
            while i + 1 < b.endIndex { if b[i] == 0 && b[i+1] == 0 { return (b[b.startIndex..<i], b[(i+2)...]) }; i += 2 }
            return (b, b[b.endIndex...])
        }
        if let i = b.firstIndex(of: 0) { return (b[b.startIndex..<i], b[(i+1)...]) }
        return (b, b[b.endIndex...])
    }
    /// Text frame → values joined ", " (v2.4 lists are null-separated).
    static func textValue(_ body: [UInt8]) -> String? {
        guard let enc = body.first, enc <= 3 else { return nil }
        var rest = body[1...], vals: [String] = []
        while !rest.isEmpty {
            let (v, r) = splitTerm(rest, enc)
            let s = decode(v, enc).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { vals.append(s) }
            rest = r
        }
        return vals.joined(separator: ", ")
    }
    static func commLang(_ body: [UInt8]) -> String? {
        guard body.count >= 4 else { return nil }
        return String(bytes: body[1..<4], encoding: .isoLatin1)
    }
    /// COMM (lang: true) / TXXX → (description, value).
    static func descValue(_ body: [UInt8], lang: Bool) -> (String, String)? {
        guard let enc = body.first, enc <= 3 else { return nil }
        let start = lang ? 4 : 1
        guard body.count >= start else { return nil }
        let (d, v) = splitTerm(body[start...], enc)
        var val = decode(v, enc)
        while val.hasSuffix("\0") { val.removeLast() }
        return (decode(d, enc), val.replacingOccurrences(of: "\0", with: ", ").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // ── building (v2.4 = UTF-8; v2.3 = UTF-16 with BOM) ──
    static func encText(_ s: String, _ major: UInt8) -> [UInt8] {
        major == 4 ? Array(s.utf8) : [0xFF, 0xFE] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }
    static func term(_ major: UInt8) -> [UInt8] { major == 4 ? [0] : [0, 0] }
    static func encByte(_ major: UInt8) -> UInt8 { major == 4 ? 3 : 1 }
    static func frame(_ id: String, _ body: [UInt8], _ major: UInt8) -> [UInt8] {
        Array(id.utf8) + (major == 4 ? syncsafeBytes(body.count) : be32Bytes(body.count)) + [0, 0] + body
    }
    static func textFrame(_ id: String, _ s: String, _ m: UInt8) -> [UInt8] { frame(id, [encByte(m)] + encText(s, m), m) }
    static func commFrame(_ s: String, _ m: UInt8) -> [UInt8] { frame("COMM", [encByte(m)] + Array("eng".utf8) + encText("", m) + term(m) + encText(s, m), m) }
    static func txxxFrame(_ d: String, _ s: String, _ m: UInt8) -> [UInt8] { frame("TXXX", [encByte(m)] + encText(d, m) + term(m) + encText(s, m), m) }
    static func tagBytes(_ frames: [[UInt8]], major: UInt8, evenPad: Bool) -> [UInt8] {
        var body = frames.flatMap { $0 }
        if evenPad && (10 + body.count) % 2 == 1 { body.append(0) }    // padding keeps the RIFF/FORM chunk even
        return [0x49, 0x44, 0x33, major, 0, 0] + syncsafeBytes(body.count) + body
    }
}

// MARK: - FLAC

struct FlacBlock { var type: UInt8; var start: Int; var len: Int }   // start = header offset; data at start+4
struct VorbisComments {
    var vendor: [UInt8]
    var entries: [[UInt8]]                              // raw "KEY=value" bytes
    func values(_ key: String) -> [String] {
        entries.compactMap { e in
            guard let s = String(bytes: e, encoding: .utf8), let eq = s.firstIndex(of: "=") else { return nil }
            return s[..<eq].uppercased() == key ? String(s[s.index(after: eq)...]) : nil
        }
    }
    func value(_ key: String) -> String? { let v = values(key).filter { !$0.isEmpty }; return v.isEmpty ? nil : v.joined(separator: ", ") }
    static func keyOf(_ e: [UInt8]) -> String? { e.firstIndex(of: 0x3D).map { String(decoding: e[..<$0], as: UTF8.self).uppercased() } }

    static func parse(_ b: [UInt8]) -> VorbisComments? {
        func le(_ i: Int) -> Int? { i + 4 <= b.count ? Int(b[i]) | Int(b[i+1]) << 8 | Int(b[i+2]) << 16 | Int(b[i+3]) << 24 : nil }
        guard let vl = le(0), 4 + vl <= b.count, let n = le(4 + vl) else { return nil }
        var p = 8 + vl, out: [[UInt8]] = []
        for _ in 0..<n {
            guard let l = le(p), p + 4 + l <= b.count else { return nil }
            out.append(Array(b[(p+4)..<(p+4+l)])); p += 4 + l
        }
        guard p == b.count else { return nil }   // trailing bytes = not something we understand
        return VorbisComments(vendor: Array(b[4..<(4+vl)]), entries: out)
    }
    var bytes: [UInt8] {
        func le(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 24) & 0xFF)] }
        return le(vendor.count) + vendor + le(entries.count) + entries.flatMap { le($0.count) + $0 }
    }
}

// MARK: - TagIO

public enum TagIO {
    enum Kind { case wav, aif, mp3, flac, av }
    static func kind(_ url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "wav", "wave": return .wav
        case "aif", "aiff", "aifc": return .aif
        case "mp3": return .mp3
        case "flac": return .flac
        case "m4a", "caf", "mp4", "aac", "alac": return .av
        default: return nil
        }
    }

    public static func canWrite(_ url: URL) -> Bool {
        guard let k = kind(url), k != .av else { return false }
        if url.path.contains(".app/Contents/") { return false }       // never into an app bundle
        return FileManager.default.isWritableFile(atPath: url.path)
            && FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    // ── container parsing ──
    struct Chunk { var id: String; var start: Int; var size: Int; var dataStart: Int { start + 8 }; var dataEnd: Int { start + 8 + size } }
    struct Form { var be: Bool; var magic: String; var formType: String; var chunks: [Chunk]; var formEnd: Int; var fileLen: Int }

    static func u32(_ d: Data, _ i: Int, be: Bool) -> Int {
        let b0 = Int(d[i]), b1 = Int(d[i+1]), b2 = Int(d[i+2]), b3 = Int(d[i+3])
        return be ? (b0 << 24 | b1 << 16 | b2 << 8 | b3) : (b3 << 24 | b2 << 16 | b1 << 8 | b0)
    }
    static func fourCC(_ d: Data, _ i: Int) -> String { String(decoding: d[i..<i+4], as: UTF8.self) }

    static func parseForm(_ d: Data, aiff: Bool) throws -> Form {
        guard d.count >= 12 else { throw TagError("file too short") }
        let magic = fourCC(d, 0), be = aiff
        if aiff { guard magic == "FORM" else { throw TagError("not an AIFF (FORM) file") } }
        else { guard magic == "RIFF" else { throw TagError(magic == "RF64" ? "RF64 wav not supported" : "not a RIFF wav") } }
        let formType = fourCC(d, 8)
        guard aiff ? (formType == "AIFF" || formType == "AIFC") : formType == "WAVE" else { throw TagError("form type \(formType)") }
        let formEnd = 8 + u32(d, 4, be: be)
        guard formEnd <= d.count else { throw TagError("\(magic) size says \(formEnd) bytes, file has \(d.count)") }
        var p = 12, chunks: [Chunk] = []
        while p + 8 <= formEnd {
            let id = fourCC(d, p), size = u32(d, p + 4, be: be)
            guard p + 8 + size <= formEnd else { throw TagError("chunk '\(id)' runs past the end") }
            chunks.append(Chunk(id: id, start: p, size: size))
            p += 8 + size + (size & 1)
        }
        // p == formEnd, or formEnd + 1 when the last odd chunk has no pad byte (seen in the wild)
        guard p == formEnd || p == formEnd + 1 else { throw TagError("\(formEnd - p) stray bytes at the end of the \(magic) body") }
        return Form(be: be, magic: magic, formType: formType, chunks: chunks, formEnd: formEnd, fileLen: d.count)
    }
    static func isID3Chunk(_ c: Chunk) -> Bool { c.id == "id3 " || c.id == "ID3 " }

    // ── read ──

    /// nil = can't open; SoundTags() (version 0) = no tags.
    public static func read(_ url: URL) -> SoundTags? {
        guard let k = kind(url) else { return nil }
        return read(url, as: k)
    }
    static func read(_ url: URL, as k: Kind) -> SoundTags? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if k == .av { return readAV(url) }
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        switch k {
        case .wav, .aif:
            guard let f = try? parseForm(d, aiff: k == .aif) else { return nil }
            guard let c = f.chunks.first(where: isID3Chunk) else { return SoundTags() }
            return tags(from: ID3.parse(Array(d[c.dataStart..<c.dataEnd])))
        case .mp3:
            guard d.count >= 10, let len = ID3.tagLength(Array(d[0..<10])) else { return SoundTags() }
            return tags(from: ID3.parse(Array(d[0..<min(len, d.count)])))
        case .flac:
            guard let (blocks, _) = try? flacBlocks(d) else { return nil }
            guard let vb = blocks.first(where: { $0.type == 4 }),
                  let vc = VorbisComments.parse(Array(d[(vb.start + 4)..<(vb.start + 4 + vb.len)])) else { return SoundTags() }
            return tags(from: vc)
        case .av: return nil
        }
    }

    static func tags(from tag: ID3Tag?) -> SoundTags {
        guard let tag else { return SoundTags() }
        var t = SoundTags()
        if let j = tag.txxx("MF3D_TAGS"), let o = try? JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any] {
            t = SoundTags.fromJSON(o)
        }
        for (k, id) in [("title", "TIT2"), ("artist", "TPE1"), ("album", "TALB"), ("genre", "TCON"), ("bpm", "TBPM"), ("key", "TKEY")] {
            if let v = tag.text(id) { t.known[k] = v }
        }
        return t
    }
    static func tags(from vc: VorbisComments) -> SoundTags {
        var t = SoundTags()
        if let j = vc.value("MF3D_TAGS"), let o = try? JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any] {
            t = SoundTags.fromJSON(o)
        }
        for (k, key) in [("title", "TITLE"), ("artist", "ARTIST"), ("album", "ALBUM"), ("genre", "GENRE"), ("bpm", "BPM"), ("key", "INITIALKEY")] {
            if let v = vc.value(key) { t.known[k] = v }
        }
        if t.known["key"] == nil, let v = vc.value("KEY") { t.known["key"] = v }
        return t
    }

    /// m4a/caf via AVAsset. Blocks up to 10 s: NEVER call on main (the lead calls it on the library queue) or from a Swift task.
    /// Failures are remembered per path+size+mtime+inode so a broken file doesn't block every scan.
    static let avLock = NSLock()
    nonisolated(unsafe) static var avFailed: [String: [Int64]] = [:]
    static func readAV(_ url: URL) -> SoundTags? {
        let id = (try? FileManager.default.attributesOfItem(atPath: url.path)).map(fileIdentity) ?? []
        avLock.lock(); let failedBefore = avFailed[url.path] == id; avLock.unlock()
        if failedBefore { return nil }
        if let t = readAVNow(url) { return t }
        avLock.lock(); avFailed[url.path] = id; avLock.unlock()
        return nil
    }
    static func readAVNow(_ url: URL) -> SoundTags? {
        final class Box: @unchecked Sendable { var known: [String: String]? }
        let box = Box(), sem = DispatchSemaphore(value: 0)
        Task.detached {
            defer { sem.signal() }
            let asset = AVURLAsset(url: url)
            guard let items = try? await asset.load(.metadata) else { return }
            var k: [String: String] = [:]
            for it in items {
                let key: String?
                switch it.identifier {
                case AVMetadataIdentifier.commonIdentifierTitle?, AVMetadataIdentifier.iTunesMetadataSongName?: key = "title"
                case AVMetadataIdentifier.commonIdentifierArtist?, AVMetadataIdentifier.iTunesMetadataArtist?: key = "artist"
                case AVMetadataIdentifier.commonIdentifierAlbumName?, AVMetadataIdentifier.iTunesMetadataAlbum?: key = "album"
                case AVMetadataIdentifier.iTunesMetadataUserGenre?, AVMetadataIdentifier.quickTimeMetadataGenre?: key = "genre"
                case AVMetadataIdentifier.iTunesMetadataBeatsPerMin?: key = "bpm"
                default: key = nil
                }
                guard let key, k[key] == nil else { continue }
                if let s = try? await it.load(.stringValue), !s.isEmpty { k[key] = s }
                else if let n = try? await it.load(.numberValue) { k[key] = n.stringValue }
            }
            box.known = k
        }
        guard sem.wait(timeout: .now() + 10) == .success, let k = box.known else { return nil }
        var t = SoundTags(); t.known = k
        return t
    }

    static func flacBlocks(_ d: Data) throws -> ([FlacBlock], Int) {
        guard d.count >= 8, fourCC(d, 0) == "fLaC" else { throw TagError(d.count >= 3 && fourCC(d, 0).hasPrefix("ID3") ? "flac with an ID3 tag in front" : "not a FLAC file") }
        var p = 4, out: [FlacBlock] = []
        while true {
            guard p + 4 <= d.count else { throw TagError("flac metadata runs past the end") }
            let h = d[p], len = Int(d[p+1]) << 16 | Int(d[p+2]) << 8 | Int(d[p+3])
            let type = h & 0x7F
            guard type != 127, p + 4 + len <= d.count else { throw TagError("bad flac block") }
            out.append(FlacBlock(type: type, start: p, len: len))
            p += 4 + len
            if h & 0x80 != 0 { break }
        }
        guard out.first?.type == 0 else { throw TagError("flac: STREAMINFO is not first") }
        return (out, p)
    }

    // ── write ──

    /// One owned slot = one standard frame / Vorbis key (or a TXXX).
    struct Slot { let key: String?; let id3: String; let vorbis: String?; let value: String?; let standard: Bool; let oldOurs: String? }

    static func slots(_ t: SoundTags, old: SoundTags, folder: String) throws -> [Slot] {
        let tagJSON = try t.tagJSON(folder: folder)
        func s(_ v: String?) -> String? { let x = v?.trimmingCharacters(in: .whitespacesAndNewlines); return (x?.isEmpty ?? true) ? nil : x }
        func j(_ a: [String]) -> String? { a.isEmpty ? nil : a.joined(separator: ", ") }
        let ours = old.version >= 1
        let album = folder.isEmpty ? "OpenPad Sounds" : "OpenPad Sounds - \(folder)"
        return [
            Slot(key: "name", id3: "TIT2", vorbis: "TITLE", value: s(t.name), standard: true, oldOurs: ours ? s(old.name) : nil),
            Slot(key: "source", id3: "TPE1", vorbis: "ARTIST", value: s(t.source), standard: true, oldOurs: ours ? s(old.source) : nil),
            Slot(key: nil, id3: "TALB", vorbis: "ALBUM", value: album, standard: true, oldOurs: nil),
            Slot(key: "type", id3: "TCON", vorbis: "GENRE", value: s(t.type), standard: true, oldOurs: ours ? s(old.type) : nil),
            Slot(key: "tags", id3: "COMM", vorbis: "COMMENT", value: j(t.tags), standard: true, oldOurs: ours ? j(old.tags) : nil),
            Slot(key: "use", id3: "TIT1", vorbis: "GROUPING", value: j(t.use), standard: true, oldOurs: ours ? j(old.use) : nil),
            Slot(key: "use", id3: "GRP1", vorbis: nil, value: j(t.use), standard: true, oldOurs: ours ? j(old.use) : nil),
            Slot(key: "publisher", id3: "TPUB", vorbis: "PUBLISHER", value: s(t.publisher), standard: true, oldOurs: ours ? s(old.publisher) : nil),
            Slot(key: nil, id3: "TXXX:MF3D_SAID", vorbis: "MF3D_SAID", value: s(t.said), standard: false, oldOurs: nil),
            Slot(key: nil, id3: "TXXX:MF3D_USE", vorbis: "MF3D_USE", value: j(t.use), standard: false, oldOurs: nil),
            Slot(key: nil, id3: "TXXX:MF3D_ORIGIN", vorbis: "MF3D_ORIGIN", value: t.originString, standard: false, oldOurs: nil),
            Slot(key: nil, id3: "TXXX:MF3D_TAGS", vorbis: "MF3D_TAGS", value: tagJSON, standard: false, oldOurs: nil),
        ]
    }
    /// Standard frame already there from elsewhere (a real song's title) → keep it, unless the user edited that field or it was empty
    /// or it still holds what we wrote last time.
    static func replaceStandard(_ s: Slot, existing e: String?, user: Set<String>) -> Bool {
        guard let e, !e.isEmpty else { return true }
        if let k = s.key, user.contains(k) { return true }
        if s.id3 == "TALB" { return e.hasPrefix("OpenPad Sounds") || e.hasPrefix("MF3D Sounds") }   // MF3D Sounds = the app's earlier name
        return e == s.oldOurs
    }

    /// The only TXXX descriptions we own (other MF3D_* frames are kept as they are).
    static let ownedTXXX: Set<String> = ["MF3D_SAID", "MF3D_USE", "MF3D_ORIGIN", "MF3D_TAGS"]
    static func ownedID3(_ f: ID3Frame) -> String? {
        switch f.id {
        case "TIT2", "TPE1", "TALB", "TCON", "TIT1", "GRP1", "TPUB": return f.id
        case "COMM":
            guard let b = f.body, ID3.commLang(b) == "eng", case let (d, _)? = ID3.descValue(b, lang: true), d.isEmpty else { return nil }
            return "COMM"
        case "TXXX":
            guard let b = f.body, case let (d, _)? = ID3.descValue(b, lang: false), ownedTXXX.contains(d) else { return nil }
            return "TXXX:" + d
        default: return nil
        }
    }

    /// New ID3 tag bytes: kept frames byte-for-byte + our frames. Same major version as the old tag (2.3 stays 2.3), new = 2.4.
    static func buildID3(old: ID3Tag?, _ t: SoundTags, folder: String, evenPad: Bool) throws -> [UInt8] {
        if let c = old?.corrupt { throw TagError("existing ID3 tag can't be rewritten safely (\(c))") }
        let major = old?.major ?? 4
        guard major == 3 || major == 4 else { throw TagError("ID3v2.\(major) tags are read-only") }
        let oldTags = tags(from: old)
        let ss = try slots(t, old: oldTags, folder: folder)
        var keepForeign = Set<String>()
        for s in ss where s.standard {
            let existing: String? = s.id3 == "COMM" ? old?.comm() : old?.text(s.id3)
            if !replaceStandard(s, existing: existing, user: t.user) { keepForeign.insert(s.id3) }
        }
        // An owned frame we can't decode (compressed/encrypted) can't be judged: throw.
        for f in old?.frames ?? [] where f.body == nil && ["TIT2", "TPE1", "TALB", "TCON", "TIT1", "GRP1", "TPUB", "TXXX", "COMM"].contains(f.id) {
            throw TagError("compressed/encrypted \(f.id) frame")
        }
        var out: [[UInt8]] = []
        for f in old?.frames ?? [] {
            if let o = ownedID3(f), !keepForeign.contains(o) { continue }
            out.append(f.raw)
        }
        for s in ss where !keepForeign.contains(s.id3) {
            guard let v = s.value else { continue }
            if s.id3 == "COMM" { out.append(ID3.commFrame(v, major)) }
            else if s.id3.hasPrefix("TXXX:") { out.append(ID3.txxxFrame(String(s.id3.dropFirst(5)), v, major)) }
            else { out.append(ID3.textFrame(s.id3, v, major)) }
        }
        return ID3.tagBytes(out, major: major, evenPad: evenPad)
    }

    static func buildVorbis(old: VorbisComments?, _ t: SoundTags, folder: String) throws -> VorbisComments {
        let oldTags = old.map { tags(from: $0) } ?? SoundTags()
        let ss = try slots(t, old: oldTags, folder: folder).filter { $0.vorbis != nil }
        var keepForeign = Set<String>()
        for s in ss where s.standard { if !replaceStandard(s, existing: old?.value(s.vorbis!), user: t.user) { keepForeign.insert(s.vorbis!) } }
        let owned = Set(ss.map { $0.vorbis! })
        var vc = VorbisComments(vendor: old?.vendor ?? Array("OpenPad".utf8), entries: [])
        for e in old?.entries ?? [] {
            if let k = VorbisComments.keyOf(e), owned.contains(k), !keepForeign.contains(k) { continue }
            vc.entries.append(e)
        }
        for s in ss where !keepForeign.contains(s.vorbis!) { if let v = s.value { vc.entries.append(Array("\(s.vorbis!)=\(v)".utf8)) } }
        return vc
    }

    enum Piece { case bytes([UInt8]); case range(Range<Int>) }
    /// Tests only: runs right before the final identity check (simulates another app saving the file mid-write).
    nonisolated(unsafe) static var testHookBeforeReplace: ((URL) -> Void)?

    /// Writes our tags. Throws on anything odd (the file is left as it was).
    public static func write(_ url: URL, _ t: SoundTags, folder: String) throws {
        guard let k = kind(url), k != .av else { throw TagError("can't write tags to .\(url.pathExtension)") }
        guard canWrite(url) else { throw TagError("not writable: \(url.lastPathComponent)") }
        guard t.version <= 2 else { throw TagError("MF3D_TAGS v\(t.version) is newer than this app (won't overwrite)") }
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let mtime = attrs[.modificationDate] as? Date
        let ident = fileIdentity(attrs)
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        var pieces: [Piece] = []

        switch k {
        case .wav, .aif:
            let f = try parseForm(d, aiff: k == .aif)
            let id3s = f.chunks.filter(isID3Chunk)
            guard id3s.count <= 1 else { throw TagError("more than one ID3 chunk") }
            let old = id3s.first.map { ID3.parse(Array(d[$0.dataStart..<$0.dataEnd])) } ?? nil
            if id3s.first != nil && old == nil { throw TagError("ID3 chunk without an ID3 tag") }
            if let c = id3s.first, let len = ID3.tagLength(Array(d[c.dataStart..<min(c.dataStart + 10, c.dataEnd)])),
               c.dataStart + len < c.dataEnd, d[(c.dataStart + len)..<c.dataEnd].contains(where: { $0 != 0 }) {
                throw TagError("ID3 chunk has extra data after the tag")
            }
            let tag = try buildID3(old: old, t, folder: folder, evenPad: true)
            func hdr(_ id: String, _ n: Int) -> [UInt8] {
                Array(id.utf8) + (f.be ? ID3.be32Bytes(n) : ID3.be32Bytes(n).reversed())
            }
            let newChunk = hdr(id3s.first?.id ?? (k == .aif ? "ID3 " : "id3 "), tag.count) + tag + (tag.count & 1 == 1 ? [0] : [])
            var body: [Piece] = [.bytes(Array(f.formType.utf8))], bodyLen = 4, placed = false
            for c in f.chunks {
                if isID3Chunk(c) { body.append(.bytes(newChunk)); bodyLen += newChunk.count; placed = true; continue }
                body.append(.range(c.start..<c.dataEnd)); bodyLen += 8 + c.size
                if c.size & 1 == 1 {   // pad byte: the original one if it is there, else a zero
                    if c.dataEnd < f.formEnd { body.append(.range(c.dataEnd..<c.dataEnd + 1)) } else { body.append(.bytes([0])) }
                    bodyLen += 1
                }
            }
            if !placed { body.append(.bytes(newChunk)); bodyLen += newChunk.count }
            guard bodyLen <= Int(UInt32.max) else { throw TagError("file too big for \(f.magic)") }
            pieces = [.bytes(hdr(f.magic, bodyLen))] + body
            // bytes after the RIFF/FORM body (e.g. an ID3v1 tag) are kept as they are
            if f.formEnd < d.count { pieces.append(.range(f.formEnd..<d.count)) }
        case .mp3:
            var audioStart = 0, old: ID3Tag? = nil
            if d.count >= 10, d[0] == 0x49, d[1] == 0x44, d[2] == 0x33 {
                guard let len = ID3.tagLength(Array(d[0..<10])), len <= d.count else { throw TagError("bad ID3 header") }
                old = ID3.parse(Array(d[0..<len])); audioStart = len
            }
            let tag = try buildID3(old: old, t, folder: folder, evenPad: false)
            pieces = [.bytes(tag), .range(audioStart..<d.count)]
        case .flac:
            let (blocks, audioStart) = try flacBlocks(d)
            let vbs = blocks.filter { $0.type == 4 }
            guard vbs.count <= 1 else { throw TagError("more than one Vorbis comment block") }
            var old: VorbisComments? = nil
            if let vb = vbs.first {
                guard let v = VorbisComments.parse(Array(d[(vb.start + 4)..<(vb.start + 4 + vb.len)])) else { throw TagError("bad Vorbis comment block") }
                old = v
            }
            let vc = try buildVorbis(old: old, t, folder: folder).bytes
            guard vc.count < 1 << 24 else { throw TagError("tags too big for a FLAC block") }
            var list: [(UInt8, Piece, Int)] = []   // (type, data, len)
            for b in blocks {
                if b.type == 4 { list.append((4, .bytes(vc), vc.count)); continue }
                list.append((b.type, .range((b.start + 4)..<(b.start + 4 + b.len)), b.len))
                if b.type == 0 && vbs.isEmpty { list.append((4, .bytes(vc), vc.count)) }
            }
            pieces = [.bytes(Array("fLaC".utf8))]
            for (i, (type, p, len)) in list.enumerated() {
                let h = type | (i == list.count - 1 ? 0x80 : 0)
                pieces.append(.bytes([h, UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)]))
                pieces.append(p)
            }
            pieces.append(.range(audioStart..<d.count))
        case .av: throw TagError("read-only format")
        }

        // temp file in the same folder → check it → replace
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).openpad-\(UUID().uuidString.prefix(8)).tmp")
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw TagError("can't create a temp file next to the sound") }
        var done = false
        defer { if !done { try? fm.removeItem(at: tmp) } }
        do {
            let h = try FileHandle(forWritingTo: tmp)
            defer { try? h.close() }
            for p in pieces {
                switch p {
                case .bytes(let b): try h.write(contentsOf: b)
                case .range(let r):
                    var s = r.lowerBound
                    while s < r.upperBound { let e = min(s + (8 << 20), r.upperBound); try h.write(contentsOf: d[s..<e]); s = e }
                }
            }
            try h.synchronize()
        }
        try verify(original: d, kind: k, written: tmp, expect: t)
        if let perm = attrs[.posixPermissions] { try? fm.setAttributes([.posixPermissions: perm], ofItemAtPath: tmp.path) }
        testHookBeforeReplace?(url)
        // Someone else (a DAW re-export, Finder) changed the file while we built the new one → don't replace it with old audio.
        guard let now = try? fm.attributesOfItem(atPath: url.path), fileIdentity(now) == ident else {
            throw TagError("\(url.lastPathComponent) changed while its tags were being written (left as it is)")
        }
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
        done = true
        if let mtime { try? fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path) }
    }

    /// size + mtime + file number (inode): changes on any rewrite, including our own replaceItemAt.
    static func fileIdentity(_ a: [FileAttributeKey: Any]) -> [Int64] {
        [(a[.size] as? NSNumber)?.int64Value ?? -1,
         Int64((((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1) * 1_000_000).rounded()),
         (a[.systemFileNumber] as? NSNumber)?.int64Value ?? -1]
    }

    /// The temp file must parse, carry every non-tag byte of the original unchanged, and read back the tags we meant to write.
    static func verify(original d: Data, kind k: Kind, written tmp: URL, expect t: SoundTags) throws {
        let n = try Data(contentsOf: tmp, options: .mappedIfSafe)
        func same(_ a: Range<Int>, _ b: Range<Int>) -> Bool { a.count == b.count && d[a] == n[b] }
        switch k {
        case .wav, .aif:
            let a = try parseForm(d, aiff: k == .aif), b = try parseForm(n, aiff: k == .aif)
            let ka = a.chunks.filter { !isID3Chunk($0) }, kb = b.chunks.filter { !isID3Chunk($0) }
            guard ka.count == kb.count, b.chunks.filter(isID3Chunk).count == 1 else { throw TagError("verify: chunk list changed") }
            for (x, y) in zip(ka, kb) where x.id != y.id || !same(x.start..<x.dataEnd, y.start..<y.dataEnd) {
                throw TagError("verify: chunk '\(x.id)' changed")
            }
            guard b.formEnd == b.chunks.last.map({ $0.dataEnd + ($0.size & 1) }) else { throw TagError("verify: \(b.magic) size wrong") }
            guard same(a.formEnd..<d.count, b.formEnd..<n.count) else { throw TagError("verify: bytes after the \(b.magic) body changed") }
        case .mp3:
            let la = d.count >= 10 ? (ID3.tagLength(Array(d[0..<10])) ?? 0) : 0
            let lb = ID3.tagLength(Array(n[0..<min(10, n.count)])) ?? -1
            guard lb > 0, same(la..<d.count, lb..<n.count) else { throw TagError("verify: mp3 audio changed") }
        case .flac:
            let (ba, sa) = try flacBlocks(d), (bb, sb) = try flacBlocks(n)
            guard same(sa..<d.count, sb..<n.count) else { throw TagError("verify: flac audio changed") }
            let ka = ba.filter { $0.type != 4 }, kb = bb.filter { $0.type != 4 }
            guard ka.count == kb.count, bb.filter({ $0.type == 4 }).count == 1 else { throw TagError("verify: flac block list changed") }
            for (x, y) in zip(ka, kb) where x.type != y.type || !same((x.start + 4)..<(x.start + 4 + x.len), (y.start + 4)..<(y.start + 4 + y.len)) {
                throw TagError("verify: flac block \(x.type) changed")
            }
        case .av: break
        }
        guard let back = read(tmp, as: k) else { throw TagError("verify: can't read the new tags back") }
        let want = t.version == 1 ? 1 : 2
        guard back.version == want, back.name == t.name, back.source == t.source, back.publisher == t.publisher, back.type == t.type,
              back.said == t.said, back.tags == t.tags, back.use == t.use, back.auto == t.auto, back.user == t.user, back.status == t.status,
              SoundTags.jsonText(back.origin) == SoundTags.jsonText(t.origin), SoundTags.jsonText(back.extra) == SoundTags.jsonText(t.extra)
        else { throw TagError("verify: tags didn't read back the same") }
    }
}

// MARK: - TagStore

/// One serial queue for every read-modify-write (editor + auto-tag never race).
public final class TagStore {
    public static let shared = TagStore()
    let q = DispatchQueue(label: "openpad.tags")
    public init() {}

    /// Reads the file's tags on the store queue, lets `f` change them, writes if they changed, then calls `done` on MAIN.
    public func update(_ path: String, folder: String, _ f: @escaping (inout SoundTags) -> Void, done: ((SoundTags?, Error?) -> Void)?) {
        q.async {
            let url = URL(fileURLWithPath: path)
            var result: SoundTags? = nil, err: Error? = nil
            if let t0 = TagIO.read(url) {
                var t = t0
                f(&t)
                if t != t0 {
                    do { try TagIO.write(url, t, folder: folder); result = TagIO.read(url) ?? t }
                    catch { err = error; result = nil; log("tags: write FAILED \(url.lastPathComponent): \(error)") }
                } else { result = t0 }
            } else { err = TagError("can't read \(url.lastPathComponent)") }
            if let done { DispatchQueue.main.async { done(result, err) } }
        }
    }
}

import Foundation

// djay Pro 6 OSC → 4 decks + mixer. Record your own traffic with tools/osc-listen.py.
// Every number arrives as a float (bools too), values are re-sent in bursts, so everything here is de-duped.

struct DjayDeck {
    let n: Int                                   // 1-4
    var loaded = false, playing = false
    var title = "", artist = "", album = "", genre = ""      // unescaped
    var songBpm = 0.0, bpm = 0.0                 // bpm = playback/bpm (live, with pitch)
    var songKey = -1, key = -1                   // key = playback/key (live)
    var duration = 0.0, time = 0.0
    var bar = 0, beat = 0, phase = 0.0, barPhase = 0.0
    var segment: String? = nil, upcoming: String? = nil      // nil = empty section (no args)
    var loopActive = false, loopBeats: Double? = nil
    var lineFader = 1.0, externalLineFader = 1.0, meter = -300.0
    var trackBeat: Double { Double(bar - 1) * 4 + barPhase }  // continuous beat position in the track (bar 1 beat 1 = 0)
    init(n: Int) { self.n = n }
}

enum DjayEvent: Equatable {
    case position(deck: Int, trackBeat: Double)  // on every barPhase message of a loaded deck (= end of a burst)
    case playing(deck: Int, Bool)
    case bpm(deck: Int, Double)                  // playback/bpm changed
    case track(deck: Int)                        // title/artist/album/genre/key/songBpm/loaded/duration changed
    case section(deck: Int, now: String?, next: String?)    // segment/type or upcomingType changed
    case loop(deck: Int, active: Bool)
    case mixer                                   // crossfader / lineFader / externalLineFader changed
}

/// Not thread-safe: the caller (Engine) holds a lock around it.
final class DjayState {
    private(set) var decks: [DjayDeck] = (1...4).map { DjayDeck(n: $0) }
    func deck(_ n: Int) -> DjayDeck? { (1...4).contains(n) ? decks[n - 1] : nil }
    private(set) var crossfader = 0.5
    private(set) var messages = 0                // total /djay messages applied

    func apply(_ m: OSCMessage) -> [DjayEvent] {
        guard m.address.hasPrefix("/djay/") else { return [] }
        messages += 1
        let p = m.address.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
        guard p.count >= 3 else { return [] }    // p[0] = "djay"
        let num = m.args.first?.number
        // Text fields: no args = empty (djay's empty section/genre); a non-string arg = junk, ignored (.some(nil)).
        var txt: String?? = .none
        if m.args.isEmpty { txt = .some(nil) } else if let t = m.args[0].text { txt = .some(DjayState.unescape(t)) }
        func int(_ v: Double) -> Int { Int(min(1e9, max(-1e9, v)).rounded()) }   // finite already; clamp so Int() can't trap

        if p[1] == "mixer" {
            if p.count == 3, p[2] == "crossfader" {
                guard let v = num, v != crossfader else { return [] }
                crossfader = v; return [.mixer]
            }
            guard p.count == 4, let i = Self.deckIndex(p[2]), let v = num else { return [] }
            switch p[3] {
            case "lineFader": if v != decks[i].lineFader { decks[i].lineFader = v; return [.mixer] }
            case "externalLineFader": if v != decks[i].externalLineFader { decks[i].externalLineFader = v; return [.mixer] }
            case "meter": decks[i].meter = v
            default: break                       // eq / filter: not ours
            }
            return []
        }

        guard let i = Self.deckIndex(p[1]) else { return [] }
        let n = i + 1
        let path = p[2...].joined(separator: "/")
        var d = decks[i]
        defer { decks[i] = d }
        func track<T: Equatable>(_ kp: WritableKeyPath<DjayDeck, T>, _ v: T?) -> [DjayEvent] {
            guard let v = v, d[keyPath: kp] != v else { return [] }
            d[keyPath: kp] = v; return [.track(deck: n)]
        }
        switch path {
        // the ~47/s stream: bar, beat, phase, time, then barPhase LAST in each burst
        case "playback/bar": if let v = num { d.bar = int(v) }
        case "playback/beat": if let v = num { d.beat = int(v) }
        case "playback/phase": if let v = num { d.phase = v }
        case "playback/time": if let v = num { d.time = v }
        case "playback/barPhase":
            guard let v = num else { return [] }
            d.barPhase = v
            return d.loaded ? [.position(deck: n, trackBeat: d.trackBeat)] : []
        case "playback/playing":
            guard let v = num, (v >= 0.5) != d.playing else { return [] }
            d.playing = v >= 0.5; return [.playing(deck: n, d.playing)]
        case "playback/bpm":
            guard let v = num, v != d.bpm else { return [] }
            d.bpm = v; return [.bpm(deck: n, v)]
        case "playback/key": return track(\.key, num.map(int))
        case "song/key": return track(\.songKey, num.map(int))
        case "song/bpm": return track(\.songBpm, num)
        case "song/duration": return track(\.duration, num)
        case "song/loaded": return track(\.loaded, num.map { $0 >= 0.5 })
        case "song/title": return track(\.title, txt.map { $0 ?? "" })
        case "song/artist": return track(\.artist, txt.map { $0 ?? "" })
        case "song/album": return track(\.album, txt.map { $0 ?? "" })
        case "song/genre": return track(\.genre, txt.map { $0 ?? "" })
        case "playback/segment/type", "playback/segment/upcomingType":
            guard let t = txt else { return [] }
            let v = (t?.isEmpty ?? true) ? nil : t
            if path == "playback/segment/type" {
                guard v != d.segment else { return [] }
                d.segment = v
            } else {
                guard v != d.upcoming else { return [] }
                d.upcoming = v
            }
            return [.section(deck: n, now: d.segment, next: d.upcoming)]
        case "loop/active":
            guard let v = num, (v >= 0.5) != d.loopActive else { return [] }
            d.loopActive = v >= 0.5; return [.loop(deck: n, active: d.loopActive)]
        case "loop/beats": d.loopBeats = num      // a STRING ("4") from djay; .number parses it
        default: break                           // fx / neuralmix / loop in-out times: not ours
        }
        return []
    }

    private static func deckIndex(_ s: String) -> Int? {
        guard s.count == 10, s.hasPrefix("turntable"), let c = s.last?.wholeNumberValue, (1...4).contains(c) else { return nil }   // strict: no "turntable+1"
        return c - 1
    }

    /// lineFader × crossfader side. Decks 1,3 = left (crossfader 0), 2,4 = right (1).
    /// Side gain = 1 up to the middle, then linear to 0 at the far end (0.5 = both full).
    func gain(_ n: Int) -> Double {
        guard let d = deck(n) else { return 0 }
        let x = min(1, max(0, crossfader))
        let side = n % 2 == 1 ? (x <= 0.5 ? 1 : (1 - x) * 2) : (x >= 0.5 ? 1 : x * 2)
        return max(0, d.lineFader) * side
    }

    /// The deck the crowd hears. Sticky: a challenger must be clearly louder (+0.3) to take over,
    /// so a cued deck near center never flips the clock back and forth.
    func pickLive(current: Int?) -> Int? {
        let cands = decks.filter { $0.loaded && $0.playing && gain($0.n) > 0.05 }.map { ($0.n, gain($0.n)) }
        guard !cands.isEmpty else { return current }     // nobody playing: keep the last one
        if let c = current, let cg = cands.first(where: { $0.0 == c })?.1, !cands.contains(where: { $0.1 > cg + 0.3 }) { return c }
        // biggest gain; ties → lowest deck (cands are in deck order and max keeps the first)
        var best = cands[0]
        for x in cands.dropFirst() where x.1 > best.1 { best = x }
        return best.0
    }

    private static let majors = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    private static let minors = ["Cm", "C#m", "Dm", "Ebm", "Em", "Fm", "F#m", "Gm", "G#m", "Am", "Bbm", "Bm"]
    /// djay key number: even = major, root C + n/2 semitones; odd = relative minor of key n-1.
    static func keyName(_ n: Int) -> String? {
        guard (0...23).contains(n) else { return nil }
        let root = n / 2
        return n % 2 == 0 ? majors[root] : minors[(root + 9) % 12]
    }
    /// Camelot wheel: C = 8B, each fifth up +1; the relative minor shares the number with an A.
    static func camelot(_ n: Int) -> String? {
        guard (0...23).contains(n) else { return nil }
        let num = (n / 2 * 7 + 7) % 12 + 1
        return "\(num)\(n % 2 == 0 ? "B" : "A")"
    }

    /// djay escapes special chars as "\ooo" (3 octal digits, one per UTF-8 byte); "\\" = one backslash.
    static func unescape(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        let b = Array(s.utf8); var out: [UInt8] = []; out.reserveCapacity(b.count)
        func oct(_ c: UInt8) -> UInt8? { (48...55).contains(c) ? c - 48 : nil }
        var i = 0
        while i < b.count {
            if b[i] == 92, i + 1 < b.count {
                if b[i + 1] == 92 { out.append(92); i += 2; continue }
                if i + 3 < b.count, let a = oct(b[i + 1]), let c = oct(b[i + 2]), let e = oct(b[i + 3]), a <= 3 {
                    out.append(a << 6 | c << 3 | e); i += 4; continue
                }
            }
            out.append(b[i]); i += 1
        }
        return String(bytes: out, encoding: .utf8) ?? String(decoding: out, as: UTF8.self)
    }
}

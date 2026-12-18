import Foundation

/// v0.6 bar counter + phrases. Pure math on the clock's bar grid: no engine, no locks.
/// "Grid beat" = beats on the clock's bar grid: grid beat 0 = bar 1 beat 1.
public enum Phrase {
    public static let lengths = [4, 8, 16]
    static let eps = 1e-6

    /// 4 | 8 | 16 from JSON (NSNumber/Int/Double/String "8"); anything else → nil.
    public static func bars(_ any: Any?) -> Int? {
        guard let any = any, !(any is NSNull) else { return nil }
        var n: Int?
        if let s = any as? String {
            n = Int(s.trimmingCharacters(in: .whitespaces))
        } else if let i = any as? Int {
            n = i
        } else if let d = any as? Double, d.isFinite, d == d.rounded() {
            n = Int(exactly: d)
        }
        guard let v = n, lengths.contains(v) else { return nil }
        return v
    }

    public struct Count: Equatable {
        public let bar: Int        // 1...of  (bar inside the phrase)
        public let of: Int         // N
        public let beat: Int       // 1...quantum
        public let frac: Double    // 0..<1 inside the beat
        public let phrase: Int     // 1-based phrase number on the grid. Negative grid beats → ≤ 0
        public let barNo: Int      // absolute bar number on the grid (grid beat 0 = bar 1)
        public var downbeat: Bool { bar == 1 && beat == 1 }   // the phrase's first beat (the stronger tick)
        public var progress: Double // 0..<1 through the phrase
    }

    /// Uses floor with a 1e-6 epsilon (a beat of 31.9999999 counts as 32). Works for negative beats (Link can start below 0).
    public static func count(gridBeat b: Double, bars n: Int, quantum q: Double) -> Count {
        let n = max(1, min(n, 1 << 20)), q = q.isFinite && q > 0 ? q : 4
        let b = b.isFinite ? min(max(b, -1e12), 1e12) : 0   // bad clock value → never trap in Int()
        let whole = floor(b + eps)                       // whole grid beat we're in
        let frac = min(max(b - whole, 0), 1 - 1e-9)      // 31.9999999 → beat 32, frac 0
        let barIdx = floor((whole + eps) / q)            // 0-based absolute bar
        let beatIdx = max(0, min(Int(ceil(q)) - 1, Int(floor(whole - barIdx * q + eps))))
        let bi = Int(barIdx)
        let ph = Int(floor(Double(bi) / Double(n)))      // 0-based phrase (floor works for negatives)
        let barIn = bi - ph * n                          // 0..<n
        let prog = (Double(barIn) * q + Double(beatIdx) + frac) / (Double(n) * q)
        return Count(bar: barIn + 1, of: n, beat: beatIdx + 1, frac: frac, phrase: ph + 1, barNo: bi + 1,
                     progress: min(max(prog, 0), 1 - 1e-9))
    }

    /// First N-bar line STRICTLY after b (grid beats). Lines at grid beats k·N·q (bars 1, N+1, 2N+1 …).
    /// b exactly on a line (within 1e-6) → the NEXT one (callers pass now + lead, so "on a line" means it's already too late).
    public static func nextLine(after b: Double, bars n: Int, quantum q: Double) -> Double {
        let len = Double(max(1, n)) * (q.isFinite && q > 0 ? q : 4)
        guard b.isFinite else { return len }
        return (floor((b + eps) / len) + 1) * len
    }

    /// Start on / Stop on Phrase target, grid beats. `section` = grid beat of the next predicted djay section line (nil = no djay sections).
    /// Rule: the N-line, unless section is > b and ≤ that line → section wins (why "section"). Section ≤ b is ignored.
    public static func target(after b: Double, bars n: Int, quantum q: Double, section: Double?) -> (beat: Double, why: String) {
        let line = nextLine(after: b, bars: n, quantum: q)
        if let s = section, s.isFinite, s > b + eps, s <= line + eps { return (s, "section") }
        return (line, "phrase")
    }
}

/// Section history of ONE track on one deck (djay TrackSense). Not thread-safe (DjayClock calls it under its lock).
public struct SectionLog: Equatable {
    public static let cap = 256
    public private(set) var marks: [(bar: Int, type: String)] = []   // sorted by bar, at most one per bar (latest wins)
    public init() {}

    public static func == (a: SectionLog, b: SectionLog) -> Bool {
        a.marks.count == b.marks.count && zip(a.marks, b.marks).allSatisfy { $0.bar == $1.bar && $0.type == $1.type }
    }

    /// Section `type` started at track bar `bar`. nil/empty type ignored. A mark equal to the type already in force at that bar is not added.
    /// A mark at a bar that already has one replaces it. Keeps at most 256 marks (oldest bars dropped).
    public mutating func note(bar: Int, type: String?) {
        guard let t = type, !t.isEmpty else { return }
        if let i = marks.firstIndex(where: { $0.bar == bar }) { marks[i].type = t; return }
        if self.type(at: bar) == t { return }
        let at = marks.firstIndex(where: { $0.bar > bar }) ?? marks.count
        marks.insert((bar: bar, type: t), at: at)
        if marks.count > SectionLog.cap { marks.removeFirst(marks.count - SectionLog.cap) }
    }

    public mutating func reset() { marks.removeAll() }

    /// Type in force at `bar` = the last mark with mark.bar ≤ bar; nil if none.
    public func type(at bar: Int) -> String? { marks.last(where: { $0.bar <= bar })?.type }

    /// True if any mark is at a bar > `bar` (we played past here before, then seeked back).
    public func knows(after bar: Int) -> Bool { (marks.last?.bar ?? Int.min) > bar }
}

public struct PhraseBlock: Equatable {
    public let bar: Int          // first bar (1, 9, 17 …)
    public let bars: Int         // always `line` (8)
    public let type: String?     // nil = unknown
    public let state: String     // "past" | "now" | "next" | "seen" | "unknown"
    public let cont: Bool        // same section as the block before it
    public var json: [String: Any] { ["bar": bar, "bars": bars, "type": type ?? NSNull(), "state": state, "cont": cont] }
}

extension Phrase {
    /// Timeline of 8-bar blocks around the play position (bars 1, 9, 17 … like djay's own lines).
    public static func timeline(log: SectionLog, bar: Int, now: String?, next: String?, nextBar: Int?,
                                line: Int = 8, before: Int = 2, after: Int = 3) -> [PhraseBlock] {
        let line = min(max(1, line), 1 << 16), bar = min(max(1, bar), 1 << 30)
        let before = min(max(0, before), 64), after = min(max(0, after), 64)
        let cur = line * ((bar - 1) / line) + 1
        let first = max(1, cur - before * line)
        let last = cur + after * line
        let nowType = now ?? log.type(at: bar)
        let seen = log.knows(after: bar)
        var out: [PhraseBlock] = []
        var prev: String?
        for b in stride(from: first, through: last, by: line) {
            let type: String?, state: String
            if b < cur {
                type = log.type(at: b); state = "past"
            } else if b == cur {
                type = (nextBar == cur && next != nil) ? next : nowType; state = "now"
            } else if let nb = nextBar, let nx = next, b <= nb {
                if b < nb { type = nowType; state = "now" } else { type = nx; state = "next" }
            } else if seen {
                type = log.type(at: b); state = "seen"
            } else {
                type = nil; state = "unknown"
            }
            out.append(PhraseBlock(bar: b, bars: line, type: type, state: state, cont: !out.isEmpty && type != nil && type == prev))
            prev = type
        }
        return out
    }
}

import Foundation
import Darwin

/// Replays a djay Pro 6 OSC capture (a capture from tools/osc-listen.py: unix time TAB address TAB tag TAB JSON args)
/// to 127.0.0.1:port as real OSC/UDP, one packet per row, at real speed, on its own thread (mach-time schedule, no drift).
/// Before the window it sends the last value of every address seen before `from` ("prime"), like tools/djay-replay.py.
/// Own tiny OSC encoder (no dependency on OSC.swift). Used by the self-tests (SmokeD.swift).
final class DjayReplay {
    struct Row { let t: Double; let address: String; let packet: Data; let number: Double? }
    /// Last deck-1 position this replay SENT (barPhase is the last message of a burst).
    struct Deck1 { var bar = 0; var barPhase = 0.0; var host: UInt64 = 0; var playing = false; var loop = false }

    let path: String, port: UInt16, from: Double, to: Double
    private(set) var rows: [Row] = []          // whole capture (t = seconds from the first row)
    private(set) var loadError: String?
    private(set) var skipped = 0                // capture rows that could not be encoded
    private(set) var runError: String?          // socket / send failure (set on the replay thread, read after done)
    private let lock = NSLock()
    private var _done = false, _sent = 0, _t = 0.0, _deck1 = Deck1(), _late: [Double] = []
    private(set) var startHost: UInt64 = 0      // host time of capture second `from` (set by start(); 50 ms head start for the prime)
    private var stopFlag = false
    private static let tb: mach_timebase_info_data_t = { var i = mach_timebase_info_data_t(); mach_timebase_info(&i); return i }()

    var done: Bool { lock.lock(); defer { lock.unlock() }; return _done }
    var sent: Int { lock.lock(); defer { lock.unlock() }; return _sent }
    /// Capture seconds reached (time of the last row sent).
    var t: Double { lock.lock(); defer { lock.unlock() }; return _t }
    var deck1: Deck1 { lock.lock(); defer { lock.unlock() }; return _deck1 }
    /// Send lateness vs schedule, ms (p50, p95, max). Valid once done.
    var lateMs: (p50: Double, p95: Double, max: Double) {
        lock.lock(); defer { lock.unlock() }
        let s = _late.sorted(); guard !s.isEmpty else { return (0, 0, 0) }
        return (s[s.count / 2] * 1000, s[Int(Double(s.count) * 0.95)] * 1000, s.last! * 1000)
    }
    /// Window rows (packets that the run sends after the prime).
    var windowCount: Int { rows.filter { $0.t >= from && $0.t < to }.count }

    init(path: String, port: UInt16, from: Double, to: Double) {
        self.path = path; self.port = port; self.from = from; self.to = to
        load()
    }

    static func seconds(_ hostDelta: Int64) -> Double { Double(hostDelta) * Double(tb.numer) / Double(tb.denom) / 1e9 }
    static func hostDelta(_ s: Double) -> Int64 { Int64(s * 1e9 * Double(tb.denom) / Double(tb.numer)) }
    /// Capture second that host time `h` corresponds to (needs start()).
    func captureTime(host h: UInt64 = mach_absolute_time()) -> Double {
        from + DjayReplay.seconds(Int64(bitPattern: h &- startHost))
    }

    private func load() {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
            loadError = "capture not found: \(path)"; return
        }
        var t0: Double?
        var out: [Row] = []; out.reserveCapacity(340_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let p = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard p.count == 4, p[1] != "ERR", let ts = Double(p[0]), ts.isFinite else { skipped += 1; continue }
            if t0 == nil { t0 = ts }
            let addr = String(p[1]), tag = String(p[2]), js = p[3]
            var args: [Any] = []
            if tag.contains("s") || tag.contains("T") || tag.contains("F") {
                guard let a = try? JSONSerialization.jsonObject(with: Data(js.utf8), options: [.fragmentsAllowed]) as? [Any] else { skipped += 1; continue }
                args = a
            } else {
                let inner = js.dropFirst().dropLast()
                args = inner.isEmpty ? [] : inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            }
            guard let pkt = DjayReplay.encode(addr, tag, args) else { skipped += 1; continue }
            out.append(Row(t: ts - t0!, address: addr, packet: pkt, number: (args.first as? Double) ?? (args.first as? NSNumber)?.doubleValue))
        }
        rows = out
        if rows.isEmpty { loadError = "capture has no rows: \(path)" }
        else if skipped > 50 { loadError = "capture: \(skipped) rows could not be read: \(path)" }
    }

    // MARK: tiny OSC encoder (f i d h s T F N)
    static func pad(_ s: String) -> Data {
        var d = s.data(using: .isoLatin1) ?? Data(s.utf8)   // osc_listen.py decoded latin-1: get the original bytes back
        d.append(0); while d.count % 4 != 0 { d.append(0) }
        return d
    }
    static func encode(_ address: String, _ tag: String, _ args: [Any]) -> Data? {
        var d = pad(address); d.append(pad(tag))
        var i = 0
        func num() -> Double? { defer { i += 1 }; guard i < args.count else { return nil }
            let v = (args[i] as? Double) ?? (args[i] as? NSNumber)?.doubleValue; return v?.isFinite == true ? v : nil }
        for c in tag.dropFirst() {
            switch c {
            case "f": guard let v = num() else { return nil }; var b = Float32(v).bitPattern.bigEndian; d.append(Data(bytes: &b, count: 4))
            case "i": guard let v = num(), let n = Int32(exactly: v.rounded()) else { return nil }; var b = n.bigEndian; d.append(Data(bytes: &b, count: 4))
            case "d": guard let v = num() else { return nil }; var b = v.bitPattern.bigEndian; d.append(Data(bytes: &b, count: 8))
            case "h": guard let v = num(), let n = Int64(exactly: v.rounded()) else { return nil }; var b = n.bigEndian; d.append(Data(bytes: &b, count: 8))
            case "s": guard i < args.count else { return nil }; d.append(pad("\(args[i])")); i += 1
            case "T", "F": i += 1
            case "N": break
            default: return nil
            }
        }
        return d
    }

    // MARK: run
    func stop() { lock.lock(); stopFlag = true; lock.unlock() }

    /// Sends the prime at once, then the window on a background thread. Returns right away.
    func start() {
        guard loadError == nil else { lock.lock(); _done = true; lock.unlock(); return }
        var prime: [String: Int] = [:]                       // address → index of its last row before `from`
        var lo = rows.count, hi = rows.count
        for (k, r) in rows.enumerated() {
            if r.t < from { prime[r.address] = k } else if lo == rows.count { lo = k }
            if r.t >= to { hi = k; break }
        }
        let primeIdx = prime.values.sorted()
        let th = Thread { [self] in run(primeIdx: primeIdx, lo: lo, hi: min(max(lo, hi), rows.count)) }
        th.qualityOfService = .userInteractive
        th.name = "djay-replay"
        startHost = mach_absolute_time() &+ UInt64(DjayReplay.hostDelta(0.05))   // 50 ms head start for the prime
        th.start()
    }

    private func run(primeIdx: [Int], lo: Int, hi: Int) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        defer { if fd >= 0 { close(fd) }; lock.lock(); _done = true; lock.unlock() }
        guard fd >= 0 else { lock.lock(); runError = "socket() failed: errno \(errno)"; lock.unlock(); return }
        var bufSize: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        var sa = sockaddr_in(); sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = port.bigEndian; sa.sin_addr.s_addr = inet_addr("127.0.0.1")
        var sendErrors = 0
        func send(_ r: Row) {
            let n = r.packet.withUnsafeBytes { b in
                withUnsafePointer(to: &sa) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, b.baseAddress, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
            if n < 0 { sendErrors += 1 }
        }
        func track(_ r: Row, _ now: UInt64) {
            switch r.address {
            case "/djay/turntable1/playback/bar": if let v = r.number, let b = Int(exactly: v.rounded()) { _deck1.bar = b }
            case "/djay/turntable1/playback/barPhase": _deck1.barPhase = r.number ?? 0; _deck1.host = now
            case "/djay/turntable1/playback/playing": _deck1.playing = (r.number ?? 0) > 0.5
            case "/djay/turntable1/loop/active": _deck1.loop = (r.number ?? 0) > 0.5
            default: break
            }
        }
        for k in primeIdx { let r = rows[k]; send(r); lock.lock(); track(r, mach_absolute_time()); _sent += 1; lock.unlock() }
        let margin = DjayReplay.hostDelta(0.15)               // macOS oversleeps short waits (10-80 ms seen): sleep long gaps only, spin the rest
        var late: [Double] = []; late.reserveCapacity(max(0, hi - lo))
        for k in lo..<hi {
            let r = rows[k]
            let target = startHost &+ UInt64(DjayReplay.hostDelta(r.t - from))
            let now0 = mach_absolute_time()
            if target > now0, Int64(target - now0) > margin + DjayReplay.hostDelta(0.05) { mach_wait_until(target - UInt64(margin)) }
            while mach_absolute_time() < target {}
            send(r)
            let now = mach_absolute_time()
            late.append(DjayReplay.seconds(Int64(bitPattern: now &- target)))
            lock.lock(); track(r, now); _sent += 1; _t = r.t; let stop = stopFlag; lock.unlock()
            if stop { break }
        }
        lock.lock(); _late = late; if sendErrors > 0 { runError = "\(sendErrors) sendto() errors" }; lock.unlock()
    }
}

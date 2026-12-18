import Foundation
import Darwin

// Open Sound Control (OSC 1.0) parse/encode + a UDP listener for djay Pro 6's output.

public enum OSCArg: Equatable {
    case float(Double), int(Int), string(String), bool(Bool), blob(Data), none

    /// djay sends every number (bools too) as a float, and loop/beats as a string, so callers just want "a number".
    /// NaN / infinity → nil: they'd break de-dupe (NaN != NaN) and trap Int conversions downstream.
    var number: Double? {
        let v: Double?
        switch self {
        case .float(let x): v = x
        case .int(let x): v = Double(x)
        case .bool(let b): v = b ? 1 : 0
        case .string(let s): v = Double(s.trimmingCharacters(in: .whitespaces))
        default: v = nil
        }
        return v.flatMap { $0.isFinite ? $0 : nil }
    }
    var text: String? { if case .string(let s) = self { return s }; return nil }
}

public struct OSCMessage: Equatable {
    public let address: String
    public let args: [OSCArg]
    public init(address: String, args: [OSCArg]) { self.address = address; self.args = args }
}

public enum OSC {
    /// Messages and #bundles (nested). Anything malformed → [] for that packet: data comes off the network, never trust it.
    static func parse(_ data: Data) -> [OSCMessage] {
        let b = [UInt8](data)
        var out: [OSCMessage] = []
        return parsePacket(b, 0, b.count, depth: 0, into: &out) ? out : []
    }

    private static func parsePacket(_ b: [UInt8], _ start: Int, _ end: Int, depth: Int, into out: inout [OSCMessage]) -> Bool {
        guard start < end, end <= b.count, end - start >= 4, (end - start) % 4 == 0 else { return false }
        if b[start] == 0x23 {   // '#': only "#bundle" is legal
            guard depth < 8, end - start >= 16, Array(b[start..<start + 8]) == Array("#bundle\0".utf8) else { return false }
            var i = start + 16       // skip the 8-byte time tag (we act on arrival time, not scheduled time)
            while i < end {
                guard let n = int32(b, i, end), n >= 0, i + 4 + Int(n) <= end else { return false }
                if n > 0, !parsePacket(b, i + 4, i + 4 + Int(n), depth: depth + 1, into: &out) { return false }
                i += 4 + Int(n)
            }
            return true
        }
        guard let m = parseMessage(b, start, end) else { return false }
        out.append(m); return true
    }

    private static func int32(_ b: [UInt8], _ i: Int, _ end: Int) -> Int32? {
        guard i >= 0, i + 4 <= end else { return nil }
        return Int32(bitPattern: UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3]))
    }
    private static func int64(_ b: [UInt8], _ i: Int, _ end: Int) -> Int64? {
        guard let hi = int32(b, i, end), let lo = int32(b, i + 4, end) else { return nil }
        return Int64(hi) << 32 | Int64(UInt32(bitPattern: lo))
    }
    /// Null-terminated, padded to 4. Returns the string and the index after the padding.
    private static func string(_ b: [UInt8], _ i: Int, _ end: Int) -> (String, Int)? {
        guard i < end else { return nil }
        var j = i
        while j < end, b[j] != 0 { j += 1 }
        guard j < end else { return nil }                       // no terminator
        let next = (j + 4) & ~3
        guard next <= end else { return nil }
        let bytes = b[i..<j]
        let s = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
        return (s, next)
    }

    private static func parseMessage(_ b: [UInt8], _ start: Int, _ end: Int) -> OSCMessage? {
        guard b[start] == 0x2F, let (addr, i0) = string(b, start, end) else { return nil }   // address starts with '/'; tag string required (OSC 1.0)
        guard let (tags, i1) = string(b, i0, end), tags.first == "," else { return nil }
        var i = i1, args: [OSCArg] = []
        for t in tags.utf8.dropFirst() {
            switch t {
            case UInt8(ascii: "f"):
                guard let v = int32(b, i, end) else { return nil }
                args.append(.float(Double(Float(bitPattern: UInt32(bitPattern: v))))); i += 4
            case UInt8(ascii: "i"):
                guard let v = int32(b, i, end) else { return nil }
                args.append(.int(Int(v))); i += 4
            case UInt8(ascii: "d"):
                guard let v = int64(b, i, end) else { return nil }
                args.append(.float(Double(bitPattern: UInt64(bitPattern: v)))); i += 8
            case UInt8(ascii: "h"):
                guard let v = int64(b, i, end) else { return nil }
                args.append(.int(Int(v))); i += 8
            case UInt8(ascii: "s"), UInt8(ascii: "S"):
                guard let (s, n) = string(b, i, end) else { return nil }
                args.append(.string(s)); i = n
            case UInt8(ascii: "b"):
                guard let n = int32(b, i, end), n >= 0, i + 4 + Int(n) <= end else { return nil }
                args.append(.blob(Data(b[(i + 4)..<(i + 4 + Int(n))]))); i += 4 + ((Int(n) + 3) & ~3)
                guard i <= end else { return nil }
            case UInt8(ascii: "T"): args.append(.bool(true))
            case UInt8(ascii: "F"): args.append(.bool(false))
            case UInt8(ascii: "N"), UInt8(ascii: "I"): args.append(.none)
            default: return nil                                     // unknown tag = unknown size: can't go on safely
            }
        }
        return OSCMessage(address: addr, args: args)
    }

    /// One message. .float → 'f' (32-bit, like djay), .int → 'i', .bool → T/F, .none → N.
    static func encode(_ m: OSCMessage) -> Data {
        var d = Data(), tags = ","
        func pad() { while d.count % 4 != 0 { d.append(0) } }
        func str(_ s: String) { d.append(contentsOf: Array(s.utf8)); d.append(0); pad() }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        for a in m.args {
            switch a {
            case .float: tags += "f"
            case .int: tags += "i"
            case .string: tags += "s"
            case .bool(let v): tags += v ? "T" : "F"
            case .blob: tags += "b"
            case .none: tags += "N"
            }
        }
        str(m.address); str(tags)
        for a in m.args {
            switch a {
            case .float(let v): u32(Float(v).bitPattern)
            case .int(let v): u32(UInt32(bitPattern: Int32(truncatingIfNeeded: v)))
            case .string(let s): str(s)
            case .blob(let b): u32(UInt32(truncatingIfNeeded: b.count)); d.append(b); pad()
            case .bool, .none: break
            }
        }
        return d
    }
}

/// UDP listener on 127.0.0.1:port (BSD socket + DispatchSource, NO SO_REUSEPORT so a clash with another app is detected).
final class OSCReceiver {
    let port: UInt16
    /// Called on the receiver's own serial queue, once per packet. Int64 = Link µs at receive (right after recvfrom). Set before start().
    var onPackets: (([OSCMessage], Int64) -> Void)?
    private let queue: DispatchQueue
    private let qKey = DispatchSpecificKey<Bool>()
    private var source: DispatchSourceRead?
    private let lock = NSLock()

    init(port: UInt16) {
        self.port = port
        queue = DispatchQueue(label: "openpad.osc.\(port)", qos: .userInteractive)
        queue.setSpecific(key: qKey, value: true)
    }
    deinit { stop() }

    /// nil = listening. Else plain error text. Calling start() while running is a no-op.
    func start() -> String? {
        lock.lock(); defer { lock.unlock() }
        if source != nil { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return "OSC socket failed (\(String(cString: strerror(errno))))" }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 {
            let e = errno; close(fd)
            return e == EADDRINUSE ? "port \(port) is busy" : "port \(port): \(String(cString: strerror(e)))"
        }
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {   // a blocking recvfrom would hang the queue
            let e = errno; close(fd); return "port \(port): \(String(cString: strerror(e)))"
        }
        var rcv: Int32 = 1 << 20          // ~1,100 msgs/s in bursts: a roomy buffer rides out a slow callback
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        var buf = [UInt8](repeating: 0, count: 65536)
        src.setEventHandler { [weak self] in
            // Drain what's queued (one wake can carry many packets), capped so a flood can't starve cancel(); the source fires again.
            for _ in 0..<256 {
                let n = buf.withUnsafeMutableBytes { recvfrom(fd, $0.baseAddress, $0.count, 0, nil, nil) }
                if n <= 0 { break }
                let at = LinkClock.micros(fromHost: mach_absolute_time())
                let msgs = OSC.parse(Data(buf[0..<n]))
                if !msgs.isEmpty { self?.onPackets?(msgs, at) }
            }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
        log("OSC listening on 127.0.0.1:\(port)")
        return nil
    }

    /// Closes the socket and waits for the close (under the lock, so a racing start() can't see a half-closed port).
    /// From inside onPackets it can't wait (the close runs after the callback returns): re-bind from elsewhere.
    func stop() {
        lock.lock(); defer { lock.unlock() }
        guard let src = source else { return }
        source = nil
        let done = DispatchSemaphore(value: 0)
        src.setCancelHandler { close(Int32(src.handle)); done.signal() }
        src.cancel()
        if DispatchQueue.getSpecific(key: qKey) != true, done.wait(timeout: .now() + 2) == .timedOut {
            log("OSC stop on port \(port): socket close timed out (port may stay busy)")
        } else { log("OSC stopped on port \(port)") }
    }
}

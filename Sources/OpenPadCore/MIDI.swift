import Foundation
import CoreMIDI

/// One MIDI 1.0 message (channel 1-16).
public struct MIDIMsg: CustomStringConvertible {
    enum Kind { case noteOn, noteOff, cc }
    let kind: Kind, channel: Int, d1: Int, d2: Int
    public var description: String {
        switch kind {
        case .noteOn: return "ch\(channel) note \(d1) vel \(d2)"
        case .noteOff: return "ch\(channel) note \(d1) off"
        case .cc: return "ch\(channel) CC \(d1) = \(d2)"
        }
    }
    var word: UInt32 {
        let st: UInt32 = (kind == .noteOn ? 0x90 : kind == .noteOff ? 0x80 : 0xB0) | UInt32((channel - 1) & 0xF)
        return (0x2 << 28) | (st << 16) | (UInt32(d1 & 0x7F) << 8) | UInt32(d2 & 0x7F)
    }
    public static func on(_ ch: Int, _ n: Int, _ v: Int) -> MIDIMsg { MIDIMsg(kind: .noteOn, channel: ch, d1: n, d2: v) }
    public static func off(_ ch: Int, _ n: Int) -> MIDIMsg { MIDIMsg(kind: .noteOff, channel: ch, d1: n, d2: 0) }
    public static func cc(_ ch: Int, _ n: Int, _ v: Int) -> MIDIMsg { MIDIMsg(kind: .cc, channel: ch, d1: n, d2: v) }
}

/// What a device asks of CoreMIDI: its id and the port-name parts of its profile.
struct MIDIDeviceMatch { let id: String; let match: [String] }

/// CoreMIDI: reads the controllers (up to 2, matched by profile), writes their LEDs, and owns the virtual
/// source "OpenPad Out" (into Serato / djay / SoundSwitch) + destination "OpenPad In" (feedback).
/// Learn mode listens to every source that isn't ours.
final class MIDI {
    var onMessage: ((String, MIDIMsg) -> Void)?   // (device id, msg), on main
    var onAppMessage: ((MIDIMsg) -> Void)?        // MIDI the DJ app sends back into "OpenPad In" (main)
    var onLearn: ((String, MIDIMsg) -> Void)?     // (source name, msg) while learning, on main
    var onSources: (([String]) -> Void)?          // learn: the source list changed
    private var appIn = MIDIEndpointRef()
    let appInName = "OpenPad In" + TestPorts.suffix
    var onConnectionChange: (() -> Void)?

    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var virtualOut = MIDIEndpointRef()
    private var connectedSources: Set<MIDIEndpointRef> = []
    private var sourceDevice: [MIDIEndpointRef: String] = [:]      // read on main only
    private var sourceNames: [MIDIEndpointRef: String] = [:]
    private(set) var destsByDevice: [String: [MIDIEndpointRef]] = [:]
    private(set) var portByDevice: [String: String] = [:]
    private var devices: [MIDIDeviceMatch]
    var learning = false { didSet { if learning != oldValue { rescan() } } }
    private(set) var learnSources: [String] = []

    func connected(_ id: String) -> Bool { portByDevice[id] != nil }
    func controllerName(_ id: String) -> String { portByDevice[id] ?? "" }
    var anyConnected: Bool { !portByDevice.isEmpty }
    var connected: Bool { anyConnected }   // v0.2 name (any controller)

    init(devices: [MIDIDeviceMatch], virtualName: String) {
        self.devices = devices
        let virtualName = virtualName + TestPorts.suffix
        var st = MIDIClientCreateWithBlock("OpenPad" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.rescan() } }
        }
        if st != noErr { log("midi: client FAILED \(st)") }
        st = MIDIInputPortCreateWithProtocol(client, "OpenPad In" as CFString, ._1_0, &inPort) { [weak self] list, ref in
            let src = MIDIEndpointRef(UInt(bitPattern: ref))
            let msgs = MIDI.parse(list)
            guard !msgs.isEmpty else { return }
            DispatchQueue.main.async { self?.received(src, msgs) }
        }
        if st != noErr { log("midi: in port FAILED \(st)") }
        st = MIDIOutputPortCreate(client, "OpenPad LEDs" as CFString, &outPort)
        if st != noErr { log("midi: out port FAILED \(st)") }
        st = MIDISourceCreateWithProtocol(client, virtualName as CFString, ._1_0, &virtualOut)
        if st == noErr {
            // Fixed id so Serato / SoundSwitch remember the mapping across launches.
            let us = MIDIObjectSetIntegerProperty(virtualOut, kMIDIPropertyUniqueID, 0x4D463344)
            if us != noErr { log("midi: OpenPad Out unique id not set (\(us)); Serato may forget the mapping") }
            log("midi: virtual source '\(virtualName)' ready")
        } else { log("midi: virtual source FAILED \(st)") }
        // Virtual destination: Serato / djay send LED feedback here ("this loop roll is on").
        st = MIDIDestinationCreateWithProtocol(client, appInName as CFString, ._1_0, &appIn) { [weak self] list, _ in
            guard let self else { return }
            let msgs = MIDI.parse(list)
            if !msgs.isEmpty { DispatchQueue.main.async { msgs.forEach { self.onAppMessage?($0) } } }
        }
        if st == noErr { MIDIObjectSetIntegerProperty(appIn, kMIDIPropertyUniqueID, 0x4D463349) } else { log("midi: virtual destination FAILED \(st)") }
        rescan()
    }

    /// The device list changed (add / remove / profile reload).
    func setDevices(_ d: [MIDIDeviceMatch]) { devices = d; rescan() }

    static func parse(_ list: UnsafePointer<MIDIEventList>) -> [MIDIMsg] {
        var msgs: [MIDIMsg] = []
        for p in list.unsafeSequence() {
            for word in MIDI.words(p) {
                guard word >> 28 == 0x2 else { continue }
                let st = Int((word >> 16) & 0xFF), d1 = Int((word >> 8) & 0x7F), d2 = Int(word & 0x7F), ch = (st & 0xF) + 1
                switch st & 0xF0 {
                case 0x90: msgs.append(d2 == 0 ? .off(ch, d1) : .on(ch, d1, d2))
                case 0x80: msgs.append(.off(ch, d1))
                case 0xB0: msgs.append(MIDIMsg(kind: .cc, channel: ch, d1: d1, d2: d2))
                default: break
                }
            }
        }
        return msgs
    }

    /// Which device does this endpoint name belong to? Longest matching name part wins (most specific).
    private func matchDevice(_ name: String, among ds: [MIDIDeviceMatch]) -> MIDIDeviceMatch? {
        var best: (MIDIDeviceMatch, Int)?
        for d in ds { for m in d.match where !m.isEmpty && name.localizedCaseInsensitiveContains(m) { if m.count > (best?.1 ?? 0) { best = (d, m.count) } } }
        return best?.0
    }

    func rescan() {
        let allSrcs = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter { $0 != virtualOut }
        let allDsts = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.filter { $0 != appIn }
        // Same profile twice (two MF3Ds): the n-th matching port goes to the n-th device of that profile.
        var srcDev: [MIDIEndpointRef: String] = [:], ports: [String: String] = [:], dests: [String: [MIDIEndpointRef]] = [:]
        var taken: Set<String> = []
        func uid(_ e: MIDIEndpointRef) -> Int32 { var v: Int32 = 0; MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &v); return v }
        let byName: (MIDIEndpointRef, MIDIEndpointRef) -> Bool = { a, b in (MIDI.name(a), uid(a)) < (MIDI.name(b), uid(b)) }   // stable on ties
        for s in allSrcs.sorted(by: byName) {
            let n = MIDI.name(s)
            guard let m = matchDevice(n, among: devices.filter { !taken.contains($0.id) }) else { continue }
            srcDev[s] = m.id; ports[m.id] = n; taken.insert(m.id)
        }
        var usedDst: Set<MIDIEndpointRef> = []   // a destination belongs to ONE device (LEDs never fight)
        for d in devices {
            let twins = devices.filter { $0.match == d.match }
            let mine = allDsts.filter { !usedDst.contains($0) && matchDevice(MIDI.name($0), among: devices)?.match == d.match }.sorted(by: byName)
            var pick: [MIDIEndpointRef] = []
            if let port = ports[d.id] {
                let same = mine.filter { MIDI.name($0) == port }
                let sharedName = twins.filter { ports[$0.id] == port }.count > 1
                pick = same.isEmpty ? (twins.count == 1 ? mine : []) : (sharedName ? [same[0]] : same)
                if pick.isEmpty { log("midi: no LED output for \(d.id) on '\(port)'") }
            } else if !mine.isEmpty, !twins.contains(where: { ports[$0.id] != nil }) {
                pick = twins.count == 1 ? mine : [mine[0]]; ports[d.id] = MIDI.name(mine[0]); taken.insert(d.id)
            }
            if !pick.isEmpty { dests[d.id] = pick; usedDst.formUnion(pick) }
        }
        let want = Set(learning ? allSrcs : Array(srcDev.keys))
        for s in want where !connectedSources.contains(s) {
            MIDIPortConnectSource(inPort, s, UnsafeMutableRawPointer(bitPattern: UInt(s))); log("midi: listening to \(MIDI.name(s))")
        }
        for s in connectedSources where !want.contains(s) { MIDIPortDisconnectSource(inPort, s) }
        connectedSources = want
        sourceNames = Dictionary(uniqueKeysWithValues: want.map { ($0, MIDI.name($0)) })
        let was = portByDevice
        sourceDevice = srcDev; destsByDevice = dests; portByDevice = ports
        if was != ports { log("midi: devices = \(ports)") }
        let names = allSrcs.map(MIDI.name).sorted()
        if learning, names != learnSources { learnSources = names; onSources?(names) } else if !learning { learnSources = [] }
        onConnectionChange?()
    }

    // MARK: receive (main)
    private func received(_ src: MIDIEndpointRef, _ msgs: [MIDIMsg]) {
        if learning {
            let n = sourceNames[src] ?? MIDI.name(src)
            msgs.forEach { onLearn?(n, $0) }
            return   // while learning, pads don't fire (the wizard owns the controller)
        }
        guard let dev = sourceDevice[src] else { return }
        msgs.forEach { onMessage?(dev, $0) }
    }

    // MARK: send
    /// To one controller (LEDs).
    func toDevice(_ id: String, _ msgs: [MIDIMsg]) {
        guard let ds = destsByDevice[id], !ds.isEmpty, !msgs.isEmpty else { return }
        withEventList(msgs) { l in for d in ds { MIDISendEventList(outPort, d, l) } }
    }
    /// To the destination named like a source (Learn's LED probe). False = no such destination.
    @discardableResult func toPort(named name: String, _ msgs: [MIDIMsg]) -> Bool {
        let all = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.filter { $0 != appIn }
        let ds = all.filter { MIDI.name($0) == name }
        let pick = ds.isEmpty ? all.filter { MIDI.name($0).localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains(MIDI.name($0)) } : ds
        guard !pick.isEmpty else { return false }
        withEventList(msgs) { l in for d in pick { MIDISendEventList(outPort, d, l) } }
        return true
    }
    /// Out of the virtual port (Serato / djay / SoundSwitch).
    func toApps(_ msgs: [MIDIMsg]) {
        guard virtualOut != 0, !msgs.isEmpty else { return }
        withEventList(msgs) { l in MIDIReceivedEventList(virtualOut, l) }
    }

    private func withEventList(_ msgs: [MIDIMsg], _ f: (UnsafePointer<MIDIEventList>) -> Void) {
        // One packet per message; chunk so we never overflow the buffer.
        for chunk in stride(from: 0, to: msgs.count, by: 64).map({ Array(msgs[$0..<min($0 + 64, msgs.count)]) }) {
            let size = 4096
            let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8); defer { buf.deallocate() }
            let list = buf.bindMemory(to: MIDIEventList.self, capacity: 1)
            var pkt = MIDIEventListInit(list, ._1_0)
            for m in chunk {
                var w = m.word
                pkt = MIDIEventListAdd(list, size, pkt, 0, 1, &w)
                if pkt == UnsafeMutablePointer(bitPattern: 0) { log("midi: event list full"); break }
            }
            f(UnsafePointer(list))
        }
    }

    /// A packet's words. Packets can hold MORE than the 64 words the struct declares, so read by wordCount.
    static func words(_ p: UnsafePointer<MIDIEventPacket>) -> UnsafeBufferPointer<UInt32> {
        let off = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words)!
        let base = UnsafeRawPointer(p).advanced(by: off).assumingMemoryBound(to: UInt32.self)
        return UnsafeBufferPointer(start: base, count: Int(p.pointee.wordCount))
    }

    static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s) == noErr, let v = s?.takeRetainedValue() { return v as String }
        if MIDIObjectGetStringProperty(e, kMIDIPropertyName, &s) == noErr, let v = s?.takeRetainedValue() { return v as String }
        return "?"
    }
}

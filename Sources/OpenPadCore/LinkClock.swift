import Foundation
import CLink

/// Ableton Link session (tempo + bar phase shared with Serato / djay on the network or same Mac).
/// Link's clock on macOS = mach_absolute_time in microseconds, so we can turn beat times into AVAudioTime host times.
final class LinkClock {
    private let link: abl_link
    private let state: abl_link_session_state
    var quantum: Double
    private static let timebase: mach_timebase_info_data_t = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t }()

    init(bpm: Double, quantum: Double) {
        link = abl_link_create(bpm)
        state = abl_link_create_session_state()
        self.quantum = quantum
    }
    deinit { abl_link_enable(link, false); abl_link_destroy_session_state(state); abl_link_destroy(link) }

    var enabled: Bool {
        get { abl_link_is_enabled(link) }
        set { abl_link_enable(link, newValue); if newValue { abl_link_enable_start_stop_sync(link, false) }; log("link: \(newValue ? "on" : "off")") }
    }
    var peers: Int { Int(abl_link_num_peers(link)) }
    var nowMicros: Int64 { abl_link_clock_micros(link) }

    private func capture() { abl_link_capture_app_session_state(link, state) }

    var bpm: Double { capture(); return abl_link_tempo(state) }

    func setTempo(_ bpm: Double) {
        capture(); abl_link_set_tempo(state, max(20, min(999, bpm)), nowMicros); abl_link_commit_app_session_state(link, state)
    }

    /// Beat position now (continuous).
    func beatNow() -> Double { capture(); return abl_link_beat_at_time(state, nowMicros, quantum) }

    /// (bar 1-based, beat 1-based, phase 0..<1 within the beat) for the status line.
    func position() -> (bar: Int, beat: Int, frac: Double) {
        capture(); let t = nowMicros
        let ph = abl_link_phase_at_time(state, t, quantum)          // 0..<quantum
        let b = abl_link_beat_at_time(state, t, quantum)
        let bar = Int(floor(b / quantum)) % 4 + 1
        return (bar < 1 ? bar + 4 : bar, Int(floor(ph)) + 1, ph - floor(ph))
    }

    /// Link time (µs) of the next grid point. `every` = 1 for next beat, quantum for next bar.
    /// `lead` (s) = output latency + margin: a boundary closer than that is skipped, so we never schedule in the past.
    func nextBoundary(every: Double, lead: Double = 0.03) -> (beat: Double, micros: Int64) {
        capture(); let t = nowMicros + Int64(lead * 1_000_000)
        let b = abl_link_beat_at_time(state, t, quantum)
        // Bars line up with Link's phase, so step from the phase, not from beat 0.
        let ph = abl_link_phase_at_time(state, t, every)
        let target = ph < 1e-9 ? b : b - ph + every
        return (target, abl_link_time_at_beat(state, target, quantum))
    }

    func micros(atBeat beat: Double) -> Int64 { capture(); return abl_link_time_at_beat(state, beat, quantum) }

    static func hostTime(fromMicros us: Int64) -> UInt64 {
        let tb = timebase; return UInt64(max(0, us)) * 1000 * UInt64(tb.denom) / UInt64(tb.numer)
    }
    static func micros(fromHost h: UInt64) -> Int64 {
        let tb = timebase; return Int64(h * UInt64(tb.numer) / UInt64(tb.denom) / 1000)
    }
}

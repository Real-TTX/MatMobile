import Foundation
import MatRemoteCore
import Observation

/// The numbers of a session, once a second, the last minute kept (as Matgate's page – `#perf`, its status bar – and ThixGate's
/// `SessionView.Status`): the pictures this device showed (measured here, every protocol), and what the backend reports – only a session on
/// Matgate does (its `screen.stats`: the frames it sent, the round trip to Matgate and on to the remote desktop, the data rate, the encoder).
/// A direct RDP or VNC connection: the data rate from the bytes its `NetworkStream` counted, the latency = TCP's smoothed round trip the system
/// measured (`Traffic`); what is not known is left out, never guessed.
@MainActor
@Observable
final class SessionMeter {
    struct Sample: Equatable {
        /// Pictures with something new drawn on this device a second.
        var shown: Double
        /// What the backend reports (nil: it does not).
        var sent: Double?
        var rttMs: Double?
        var hostRttMs: Double?
        var kbps: Double?
        var agentMs: Double?
        var encoder: String?
        var fpsLimit: Double?

        /// The latency that counts: to Matgate and on to the remote desktop together when both are known.
        var latency: Double? {
            guard let rttMs else { return nil }
            return rttMs + (hostRttMs ?? 0)
        }
    }

    /// What a direct RDP or VNC connection measured in the last second.
    struct Direct: Equatable {
        var kbps: Double?
        var rttMs: Double?
    }

    static let seconds = 60

    private(set) var samples: [Sample] = []
    var latest: Sample? { samples.last }

    /// Counted by the renderer each time it shows a new picture (not observed: once a display frame).
    @ObservationIgnored var pictures = 0
    @ObservationIgnored private var counted = 0
    @ObservationIgnored private var countedAt: TimeInterval?

    /// One second: the pictures since the last sample, and the stats when the backend sent some within the last five seconds.
    func sample(stats: SessionStats?, direct: Direct? = nil, now: TimeInterval) {
        let pictures = self.pictures
        defer {
            counted = pictures
            countedAt = now
        }
        guard let countedAt, now > countedAt else { return }
        let shown = Double(max(0, pictures - counted)) / (now - countedAt)
        var sample = Sample(shown: shown.rounded())
        if let stats {
            sample.sent = stats.fps
            sample.rttMs = stats.rttMs.flatMap { $0 > 0 ? $0 : nil }
            sample.hostRttMs = stats.hostRttMs.flatMap { $0 > 0 ? $0 : nil }
            sample.kbps = stats.kbps
            sample.agentMs = stats.agentMs
            sample.encoder = stats.encoder.flatMap { $0.isEmpty ? nil : $0 }
            sample.fpsLimit = stats.fpsLimit.flatMap { $0 > 0 ? $0 : nil }
        } else if let direct {
            sample.kbps = direct.kbps
            sample.rttMs = direct.rttMs.flatMap { $0 > 0 ? $0 : nil }
        }
        samples.append(sample)
        if samples.count > Self.seconds {
            samples.removeFirst(samples.count - Self.seconds)
        }
    }

    /// A pause (the background, another view took it): the next second starts counting anew.
    func restart() {
        countedAt = nil
    }

    // MARK: - words

    /// "1.2 Mbit/s", "640 kbit/s".
    static func rate(_ kbps: Double) -> String {
        kbps >= 1000
            ? String(format: "%.1f Mbit/s", locale: Locale.current, kbps / 1000)
            : "\(Int(kbps.rounded())) kbit/s"
    }

    /// "12 ms", or "12 + 30 ms" (to Matgate + from there to the remote desktop) as ThixGate writes it.
    static func latency(_ sample: Sample) -> String? {
        guard let rtt = sample.rttMs else { return nil }
        if let host = sample.hostRttMs {
            return "\(Int(rtt.rounded())) + \(Int(host.rounded())) ms"
        }
        return "\(Int(rtt.rounded())) ms"
    }

    enum Tone { case good, fair, poor }

    /// Green under 60 ms, amber under 150, red above (Matgate's status bar, ThixGate).
    static func tone(_ latency: Double?) -> Tone? {
        guard let latency else { return nil }
        return latency < 60 ? .good : latency < 150 ? .fair : .poor
    }
}

import Foundation

// Reconnecting by itself (docs/MATGATE.md §8 "Network"): when the network changes or an IO error ends a live session, the view shows
// "reconnecting" and tries again after 1, 2, 4, 8 and then every 15 seconds; 60 seconds after the session broke it gives up and offers
// "Neu verbinden". Never after the session was taken elsewhere, a refused sign-in, a refused certificate or a close by the person. New for
// MatGate (Matgate's browser reconnects its socket by other rules); no UIKit, the clock is injected.

/// A clock in seconds that only goes forward (the system's uptime; a fake one in the tests).
public protocol SessionClock: Sendable {
    var now: TimeInterval { get }
    /// Waits so many seconds (throws when cancelled).
    func sleep(_ seconds: TimeInterval) async throws
}

public struct SystemSessionClock: SessionClock {
    public init() {}
    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    public func sleep(_ seconds: TimeInterval) async throws {
        // Clamped: UInt64(_:) traps on NaN, a negative number and anything past 584 years.
        let wait = seconds.isNaN ? 0 : min(max(0, seconds), 86_400)
        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }
}

public struct ReconnectPolicy: Sendable, Equatable {
    public static let defaultDelays: [TimeInterval] = [1, 2, 4, 8, 15]
    public static let defaultGiveUpAfter: TimeInterval = 60

    public enum GiveUpReason: Sendable, Equatable {
        /// The way the session ended does not allow trying again (taken, sign-in or certificate refused, closed by the person, …).
        case notRetryable(EndReason)
        /// It has been trying for longer than `giveUpAfter`.
        case timedOut
    }

    public enum Decision: Sendable, Equatable {
        /// Try again after so many seconds; `attempt` counts from 1.
        case retry(after: TimeInterval, attempt: Int)
        case giveUp(GiveUpReason)
    }

    public let delays: [TimeInterval]
    public let giveUpAfter: TimeInterval
    /// When the session broke (nil: connected, nothing to retry).
    public private(set) var brokeAt: TimeInterval?
    /// The attempts made since then.
    public private(set) var attempts = 0

    public init(delays: [TimeInterval] = ReconnectPolicy.defaultDelays, giveUpAfter: TimeInterval = ReconnectPolicy.defaultGiveUpAfter) {
        precondition(!delays.isEmpty)
        self.delays = delays
        self.giveUpAfter = giveUpAfter
    }

    /// Whether a session that ended so may be tried again by itself.
    public static func mayRetry(_ reason: EndReason) -> Bool {
        switch reason {
        case .taken, .authFailed, .certificateRejected, .userClosed, .signedOut:
            return false
        case .network, .remoteClosed, .error:
            return reason.mayReconnect
        }
    }

    /// Whether a failed attempt to connect again (the error `connect` threw) allows another one: only when the network was the fault.
    public static func mayRetry(_ error: ScreenError) -> Bool {
        error.kind == .network
    }

    /// The end reason that a failed attempt amounts to.
    public static func endReason(of error: ScreenError) -> EndReason {
        switch error.kind {
        case .logonFailure: return .authFailed(error.message)
        case .certificate: return .certificateRejected
        case .network: return .network(error.message)
        case .cancelled: return .userClosed
        case .signedOut: return .signedOut
        case .protocolError, .other: return .error(error.message)
        }
    }

    /// A live session ended at `now`: the first decision.
    public mutating func sessionEnded(_ reason: EndReason, at now: TimeInterval) -> Decision {
        guard Self.mayRetry(reason) else {
            brokeAt = nil
            attempts = 0
            return .giveUp(.notRetryable(reason))
        }
        brokeAt = now
        attempts = 0
        return next(at: now)
    }

    /// An attempt failed at `now` (as `reason`; see `endReason(of:)`): the next decision.
    public mutating func attemptFailed(_ reason: EndReason, at now: TimeInterval) -> Decision {
        guard brokeAt != nil else { return sessionEnded(reason, at: now) }
        guard Self.mayRetry(reason) else {
            brokeAt = nil
            return .giveUp(.notRetryable(reason))
        }
        return next(at: now)
    }

    /// Connected again: the next break starts from the first delay.
    public mutating func connected() {
        brokeAt = nil
        attempts = 0
    }

    private mutating func next(at now: TimeInterval) -> Decision {
        guard let brokeAt else { return .giveUp(.timedOut) }
        let delay = delays[min(attempts, delays.count - 1)]
        // The next attempt would start more than `giveUpAfter` after the break: give up now.
        if now + delay - brokeAt > giveUpAfter {
            self.brokeAt = nil
            return .giveUp(.timedOut)
        }
        attempts += 1
        return .retry(after: delay, attempt: attempts)
    }

    // ---- the loop ----------------------------------------------------------------------------------------------------

    public enum Outcome: Sendable, Equatable {
        /// Connected again after so many attempts.
        case reconnected(attempts: Int)
        case gaveUp(GiveUpReason)
        /// The task was cancelled (the person closed the session meanwhile).
        case cancelled
    }

    /// Reconnects after `reason` ended a session: waits, calls `attempt` (connect again; throw `ScreenError` when it fails), and so on,
    /// until it worked, may not be tried again or took too long. `waiting` is told before each wait (the view's "Neuer Versuch in 4 s").
    public mutating func reconnect(after reason: EndReason, clock: SessionClock,
                                   waiting: (_ seconds: TimeInterval, _ attempt: Int) -> Void = { _, _ in },
                                   attempt: () async throws -> Void) async -> Outcome {
        var decision = sessionEnded(reason, at: clock.now)
        while true {
            guard case .retry(let delay, let number) = decision else {
                if case .giveUp(let why) = decision { return .gaveUp(why) }
                return .gaveUp(.timedOut)
            }
            waiting(delay, number)
            do {
                try await clock.sleep(delay)
            } catch {
                connected()
                return .cancelled
            }
            if Task.isCancelled {
                connected()
                return .cancelled
            }
            do {
                try await attempt()
                let made = attempts
                connected()
                return .reconnected(attempts: made)
            } catch is CancellationError {
                connected()
                return .cancelled
            } catch let error as ScreenError {
                if error.kind == .cancelled {
                    connected()
                    return .cancelled
                }
                decision = attemptFailed(Self.endReason(of: error), at: clock.now)
            } catch {
                decision = attemptFailed(.network(String(describing: error)), at: clock.now)
            }
        }
    }
}

import XCTest
@testable import MatRemoteCore

/// A clock the test moves: sleeping moves it on at once.
final class FakeSessionClock: SessionClock, @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval
    private(set) var slept: [TimeInterval] = []
    init(_ start: TimeInterval = 100) { time = start }
    var now: TimeInterval { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
    func sleep(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        lock.withLock {
            slept.append(seconds)
            time += seconds
        }
    }
}

final class ReconnectPolicyTests: XCTestCase {
    func testItWaitsOneTwoFourEightThenFifteenSecondsAndGivesUpAfterAMinute() {
        var policy = ReconnectPolicy()
        var now = 0.0
        var decision = policy.sessionEnded(.network("Die Verbindung ist abgebrochen."), at: now)
        var waits: [TimeInterval] = []
        while case .retry(let delay, let attempt) = decision {
            XCTAssertEqual(attempt, waits.count + 1)
            waits.append(delay)
            now += delay
            decision = policy.attemptFailed(.network("timeout"), at: now)
        }
        // Tried at 1, 3, 7, 15, 30, 45 and 60 seconds; the next would be at 75.
        XCTAssertEqual(waits, [1, 2, 4, 8, 15, 15, 15])
        XCTAssertEqual(decision, .giveUp(.timedOut))
    }

    func testTheTimeAnAttemptTakesCountsToo() {
        var policy = ReconnectPolicy()
        XCTAssertEqual(policy.sessionEnded(.network("x"), at: 0), .retry(after: 1, attempt: 1))
        // The attempt hung for 20 seconds (a connect timeout).
        XCTAssertEqual(policy.attemptFailed(.network("x"), at: 21), .retry(after: 2, attempt: 2))
        XCTAssertEqual(policy.attemptFailed(.network("x"), at: 50), .retry(after: 4, attempt: 3))
        XCTAssertEqual(policy.attemptFailed(.network("x"), at: 54), .giveUp(.timedOut), "54 + 8 is past the minute")
    }

    func testNoRetryAfterTakenARefusedSignInARefusedCertificateOrAClose() {
        for reason: EndReason in [.taken, .authFailed("Anmeldung abgelehnt"), .authFailed(nil), .certificateRejected, .userClosed, .signedOut,
                                  .remoteClosed("Vom Administrator abgemeldet."), .error("Das Protokoll stimmt nicht.")] {
            var policy = ReconnectPolicy()
            XCTAssertEqual(policy.sessionEnded(reason, at: 0), .giveUp(.notRetryable(reason)), "\(reason)")
            XCTAssertNil(policy.brokeAt)
        }
        for reason: EndReason in [.network("weg"), .remoteClosed(nil)] {
            var policy = ReconnectPolicy()
            XCTAssertEqual(policy.sessionEnded(reason, at: 0), .retry(after: 1, attempt: 1), "\(reason)")
        }
    }

    func testAnAttemptRefusedForAnotherReasonThanTheNetworkEndsTheTrying() {
        var policy = ReconnectPolicy()
        _ = policy.sessionEnded(.network("x"), at: 0)
        let refused = ReconnectPolicy.endReason(of: ScreenError(.logonFailure, "Das Kennwort stimmt nicht."))
        XCTAssertEqual(refused, .authFailed("Das Kennwort stimmt nicht."))
        XCTAssertEqual(policy.attemptFailed(refused, at: 1), .giveUp(.notRetryable(refused)))
        XCTAssertEqual(ReconnectPolicy.endReason(of: ScreenError(.certificate, "anders")), .certificateRejected)
        XCTAssertEqual(ReconnectPolicy.endReason(of: ScreenError(.cancelled, "")), .userClosed)
        XCTAssertTrue(ReconnectPolicy.mayRetry(ScreenError(.network, "weg")))
        XCTAssertFalse(ReconnectPolicy.mayRetry(ScreenError(.protocolError, "kaputt")))
    }

    func testConnectingAgainStartsTheNextBreakFromTheFirstDelay() {
        var policy = ReconnectPolicy()
        _ = policy.sessionEnded(.network("x"), at: 0)
        _ = policy.attemptFailed(.network("x"), at: 1)
        _ = policy.attemptFailed(.network("x"), at: 3)
        policy.connected()
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertEqual(policy.sessionEnded(.network("x"), at: 500), .retry(after: 1, attempt: 1))
    }

    func testTheLoopWaitsAndTriesUntilItWorks() async {
        var policy = ReconnectPolicy()
        let clock = FakeSessionClock()
        var tries = 0
        var told: [String] = []
        let outcome = await policy.reconnect(after: .network("weg"), clock: clock, waiting: { told.append("\($1): \($0) s") }) {
            tries += 1
            if tries < 3 { throw ScreenError(.network, "noch weg") }
        }
        XCTAssertEqual(outcome, .reconnected(attempts: 3))
        XCTAssertEqual(clock.slept, [1, 2, 4])
        XCTAssertEqual(told, ["1: 1.0 s", "2: 2.0 s", "3: 4.0 s"])
        XCTAssertNil(policy.brokeAt)
    }

    func testTheLoopGivesUpAfterAMinuteOrWhenTheSignInIsRefused() async {
        var policy = ReconnectPolicy()
        let clock = FakeSessionClock()
        let outcome = await policy.reconnect(after: .network("weg"), clock: clock) { throw ScreenError(.network, "noch weg") }
        XCTAssertEqual(outcome, .gaveUp(.timedOut))
        XCTAssertEqual(clock.slept, [1, 2, 4, 8, 15, 15, 15])

        var refused = ReconnectPolicy()
        let other = FakeSessionClock()
        let outcome2 = await refused.reconnect(after: .network("weg"), clock: other) { throw ScreenError(.logonFailure, "nein") }
        XCTAssertEqual(outcome2, .gaveUp(.notRetryable(.authFailed("nein"))))
        XCTAssertEqual(other.slept, [1])

        var taken = ReconnectPolicy()
        let untouched = FakeSessionClock()
        let outcome3 = await taken.reconnect(after: .taken, clock: untouched) { XCTFail("no attempt after taken") }
        XCTAssertEqual(outcome3, .gaveUp(.notRetryable(.taken)))
        XCTAssertEqual(untouched.slept, [])
    }

    func testTheLoopStopsWhenItsTaskIsCancelled() async {
        let clock = FakeSessionClock()
        let task = Task { () -> ReconnectPolicy.Outcome in
            var policy = ReconnectPolicy()
            return await policy.reconnect(after: .network("weg"), clock: clock) {
                withUnsafeCurrentTask { $0?.cancel() }
                throw ScreenError(.network, "noch weg")
            }
        }
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(clock.slept, [1])
    }
}

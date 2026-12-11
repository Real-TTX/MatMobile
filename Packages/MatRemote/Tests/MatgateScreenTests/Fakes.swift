import Foundation
import XCTest
@testable import MatgateScreen
import MatRemoteCore

/// "Matgate": the far end of the socket, driven by the test (ThixGate's MatgateTests used a WebSocket pair the same way).
final class FakeChannel: ScreenChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [[UInt8]?] = []
    private var receiver: CheckedContinuation<[UInt8]?, Error>?
    private var sent: [ScreenMessage] = []
    private var sentWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var opened = false
    private(set) var closed = false
    var openError: ScreenError?

    func open() async throws {
        if let openError { throw openError }
        lock.withLock { opened = true }
    }

    func receive() async throws -> [UInt8]? {
        try await withCheckedThrowingContinuation { continuation in
            let next: [UInt8]?? = lock.withLock {
                if !inbound.isEmpty { return .some(inbound.removeFirst()) }
                if closed { return .some(nil) }
                receiver = continuation
                return .none
            }
            if let next { continuation.resume(returning: next) }
        }
    }

    func send(_ message: [UInt8]) {
        let decoded = try! ScreenWire.decode(message)
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            if closed { return [] }
            sent.append(decoded)
            let due = sentWaiters.filter { $0.count <= sent.count }.map(\.continuation)
            sentWaiters.removeAll { $0.count <= sent.count }
            return due
        }
        ready.forEach { $0.resume() }
    }

    func close() {
        let waiting: CheckedContinuation<[UInt8]?, Error>? = lock.withLock {
            closed = true
            let waiting = receiver
            receiver = nil
            return waiting
        }
        waiting?.resume(returning: nil)
    }

    // ---- the test's side ----

    /// Matgate sends a message (nil: Matgate closes the socket).
    func push(_ op: String, _ data: [String: ScreenJSON] = [:], payload: [UInt8] = []) {
        deliver(ScreenWire.encode(op, data, payload: payload))
    }

    func deliver(_ message: [UInt8]?) {
        let waiting: CheckedContinuation<[UInt8]?, Error>? = lock.withLock {
            if let receiver {
                self.receiver = nil
                return receiver
            }
            inbound.append(message)
            return nil
        }
        waiting?.resume(returning: message)
    }

    func fail(_ error: Error) {
        let waiting: CheckedContinuation<[UInt8]?, Error>? = lock.withLock {
            let waiting = receiver
            receiver = nil
            return waiting
        }
        waiting?.resume(throwing: error)
    }

    var messages: [ScreenMessage] { lock.withLock { sent } }

    /// Waits until `count` messages were sent (5 s at most) and returns them.
    func waitForSent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async -> [ScreenMessage] {
        let done = lock.withLock { sent.count >= count }
        if !done {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock {
                    if sent.count >= count { return true }
                    sentWaiters.append((count, continuation))
                    return false
                }
                if now { continuation.resume() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self else { return }
                    let late: CheckedContinuation<Void, Never>? = self.lock.withLock {
                        guard let index = self.sentWaiters.firstIndex(where: { $0.count == count }) else { return nil }
                        return self.sentWaiters.remove(at: index).continuation
                    }
                    late?.resume()
                }
            }
        }
        let all = messages
        XCTAssertGreaterThanOrEqual(all.count, count, "messages sent", file: file, line: line)
        return all
    }
}

/// The session view: what it was told, and the answers it gives.
final class RecordingHost: ScreenHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [BackendEvent] = []
    private var _asked: [CredentialRequest] = []
    let answer: Credentials?

    init(answer: Credentials? = nil) { self.answer = answer }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock { _asked.append(request) }
        return answer
    }

    func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }

    func event(_ event: BackendEvent) {
        lock.withLock { _events.append(event) }
    }

    var events: [BackendEvent] { lock.withLock { _events } }
    var asked: [CredentialRequest] { lock.withLock { _asked } }

    /// Waits (5 s at most) until an event matches.
    func waitFor(_ what: String, timeout: TimeInterval = 5, _ match: @escaping (BackendEvent) -> Bool) async throws -> BackendEvent {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let found = events.first(where: match) { return found }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("no \(what) in \(events)")
        throw XCTSkip("no \(what)")
    }
}

/// A backend over a fake channel, connected: Matgate's side sends screen.ready (with `ready`) once connect waits for it.
func connectedBackend(ready: [String: ScreenJSON] = ["width": 4, "height": 2, "colours": 32], host: RecordingHost = RecordingHost())
    async throws -> (MatgateScreenBackend, FakeChannel, RecordingHost) {
    let channel = FakeChannel()
    let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/app/api/screen/x")!, channel: channel, fit: PixelSize(width: 1280, height: 720))
    channel.push("screen.ready", ready)
    try await backend.connect(host: host)
    return (backend, channel, host)
}

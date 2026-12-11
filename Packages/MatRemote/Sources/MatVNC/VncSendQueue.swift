import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncSendQueue.cs: everything MatGate sends to the server once the handshake is over. Messages come from several threads
// – the pointer and the keyboard of the viewer, the read loop with its answers – and none of them may wait for a server that is slow to take
// them. So a message is only put behind the others here, under a short lock, and one loop writes what has gathered. The order of the messages is
// the order in which they were queued.
final class VncSendQueue: @unchecked Sendable {
    // A server that has let this much pile up is not taking anything any more; the client gives the connection up rather than let the queue grow
    // for as long as somebody moves the mouse. Large enough for the largest clipboard text (16 MB, twice over when every line break becomes two
    // bytes).
    static let limit = 48 * 1024 * 1024
    private static let idle = 16 * 1024

    private let gate = NSLock()
    private let wake = VncWakeSignal()
    private var pending: [UInt8] = []
    private var lastPointer = -1
    private var open = false
    private var overflowed = false

    init() {
        pending.reserveCapacity(Self.idle)
    }

    /// The queue ran over its limit: the server is gone as far as input is concerned.
    var hasOverflowed: Bool { gate.withLock { overflowed } }

    func openQueue() {
        gate.withLock { open = true }
    }

    func closeQueue() {
        gate.withLock {
            open = false
            pending = []
            lastPointer = -1
        }
    }

    /// Ends `run` (C#: the cancellation token of the write loop).
    func stopRunning() {
        wake.cancel()
    }

    /// False when the message was not taken: nothing is connected, or the queue is full.
    @discardableResult
    func enqueue(_ message: [UInt8]) -> Bool {
        var wakeUp = false
        let taken: Bool = gate.withLock {
            guard reserve(message.count) else { return false }
            wakeUp = pending.isEmpty
            pending.append(contentsOf: message)
            lastPointer = -1
            return true
        }
        if wakeUp { wake.release() }
        return taken
    }

    // A pointer event (message 5). While the one before it has not left yet and the buttons are the same, the new position takes its place: a
    // server that is slow gets the pointer where it is now, not a trail of where it has been.
    @discardableResult
    func enqueuePointer(buttons: UInt8, x: UInt16, y: UInt16) -> Bool {
        var wakeUp = false
        let taken: Bool = gate.withLock {
            if lastPointer >= 0 && pending[lastPointer + 1] == buttons {
                pending[lastPointer + 2] = UInt8(x >> 8)
                pending[lastPointer + 3] = UInt8(x & 0xFF)
                pending[lastPointer + 4] = UInt8(y >> 8)
                pending[lastPointer + 5] = UInt8(y & 0xFF)
                return true
            }

            guard reserve(6) else { return false }
            wakeUp = pending.isEmpty
            lastPointer = pending.count
            pending.append(contentsOf: [5, buttons, UInt8(x >> 8), UInt8(x & 0xFF), UInt8(y >> 8), UInt8(y & 0xFF)])
            return true
        }
        if wakeUp { wake.release() }
        return taken
    }

    /// The one writer. Ends with `stopRunning` (CancellationError), or with the error of a write that failed.
    func run(_ stream: ByteStream) async throws {
        while true {
            try await wake.wait()
            // What has gathered is written; a new buffer gathers meanwhile.
            let sending: [UInt8] = gate.withLock {
                let taken = pending
                pending = []
                pending.reserveCapacity(Self.idle)
                lastPointer = -1
                return taken
            }

            if !sending.isEmpty {
                try await stream.write(sending)
            }
        }
    }

    private func reserve(_ count: Int) -> Bool {
        if !open { return false }
        if pending.count + count > Self.limit {
            overflowed = true
            return false
        }
        return true
    }
}

/// C#'s SemaphoreSlim(0) for one waiter: `release` counts up, `wait` counts down or waits; `cancel` ends every wait for good.
final class VncWakeSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var cancelled = false
    private var waiter: CheckedContinuation<Void, Error>?

    func release() {
        let resumed: CheckedContinuation<Void, Error>? = lock.withLock {
            if let waiter {
                self.waiter = nil
                return waiter
            }
            count += 1
            return nil
        }
        resumed?.resume()
    }

    func cancel() {
        let resumed: CheckedContinuation<Void, Error>? = lock.withLock {
            cancelled = true
            defer { waiter = nil }
            return waiter
        }
        resumed?.resume(throwing: CancellationError())
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let outcome: Result<Void, Error>? = lock.withLock {
                if cancelled { return .failure(CancellationError()) }
                if count > 0 {
                    count -= 1
                    return .success(())
                }
                waiter = continuation
                return nil
            }
            if let outcome { continuation.resume(with: outcome) }
        }
    }
}

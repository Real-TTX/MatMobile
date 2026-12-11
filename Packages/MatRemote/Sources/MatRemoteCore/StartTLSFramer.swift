import Foundation
import Network

/// The plaintext part of a STARTTLS connection (docs/MATGATE.md section 2). With `tls:` the connection's stack is
/// `[NWProtocolTLS, StartTLSFramer, TCP]`: TLS (above) cannot start before the framer below it is ready, and the connection is not ready for
/// `send`/`receive` before TLS is. Until then the framer is the connection: `start` answers `.willMarkReady`, `handleInput` puts what arrived
/// into the link's buffer (the stream's plaintext reads), and the stream's plaintext writes go out with `writeOutput` on the framer's queue.
/// `startTLS` switches the framer to pass-through both ways and marks it ready – then TLS sends its ClientHello on the same TCP connection.
///
/// How a framer instance finds its stream: Network.framework makes the framer itself (`init(framer:)`, from the definition – a type, no
/// arguments of ours), so the stream's `StartTLSLink` rides in the framer's options: `NWProtocolFramer.Options[key]` is set when the
/// connection is made, and the instance reads it back through `NWProtocolFramer.Instance.options` (both macOS 12.3 / iOS 15.4, below our
/// minimum). One options object per connection, so one link per connection; one definition serves them all.
final class StartTLSFramer: NWProtocolFramerImplementation {
    static let label = "MatRemote STARTTLS"
    static let definition = NWProtocolFramer.Definition(implementation: StartTLSFramer.self)
    static let linkKey = "info.schmoldt.matremote.starttls.link"

    private var link: StartTLSLink?

    init(framer: NWProtocolFramer.Instance) {
        link = framer.options[Self.linkKey] as? StartTLSLink
    }

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        if link == nil { link = framer.options[Self.linkKey] as? StartTLSLink }
        guard let link else {
            framer.markFailed(error: .posix(.EINVAL))
            return .willMarkReady
        }
        link.attach(framer)
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        while true {
            var taken = 0
            var ended = false
            let parsed = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 65536) { buffer, isComplete in
                if let buffer, buffer.count > 0 {
                    link?.received(Array(buffer))
                    taken = buffer.count
                }
                ended = isComplete
                return taken
            }
            if ended && taken == 0 { link?.end(StreamClosed()) }
            if !parsed || taken == 0 { break }
        }
        return 0
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
        // Nothing above writes before the framer is ready (the connection is not); whatever comes goes on as it is.
        try? framer.writeOutputNoCopy(length: messageLength)
    }

    func wakeup(framer: NWProtocolFramer.Instance) {}

    func stop(framer: NWProtocolFramer.Instance) -> Bool {
        link?.end(StreamClosed())
        return true
    }

    func cleanup(framer: NWProtocolFramer.Instance) {
        link?.end(StreamClosed())
        link?.detach()
    }
}

/// What a STARTTLS connection's framer and stream share: the framer instance, the plaintext that arrived, the readers and writers waiting,
/// and what the TLS handshake learned of the server (the verify block runs on its own queue).
final class StartTLSLink: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var instance: NWProtocolFramer.Instance?
    private var buffer: [UInt8] = []
    private var ended: Error?
    private var reader: CheckedContinuation<Void, Never>?
    private var started: (() -> Void)?
    private var isStarted = false
    private var writes: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextWrite = 0

    // The handshake (set by the verify block).
    private var checking = false
    private var refused = false
    private var peer: TLSPeer?
    private var peerProblem: ScreenError?

    /// Called once the framer started (TCP is connected); at once when it already did.
    func whenStarted(_ block: @escaping () -> Void) {
        let now = lock.withLock { () -> Bool in
            if isStarted { return true }
            started = block
            return false
        }
        if now { block() }
    }

    func attach(_ framer: NWProtocolFramer.Instance) {
        let block = lock.withLock { () -> (() -> Void)? in
            instance = framer
            isStarted = true
            defer { started = nil }
            return started
        }
        block?()
    }

    func detach() {
        lock.withLock { instance = nil }
    }

    func received(_ bytes: [UInt8]) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            buffer.append(contentsOf: bytes)
            defer { reader = nil }
            return reader
        }
        waiting?.resume()
    }

    /// The end of the plaintext part: pending reads and writes learn it. The first reason stays.
    func end(_ error: Error) {
        let (waiting, pending) = lock.withLock { () -> (CheckedContinuation<Void, Never>?, [CheckedContinuation<Void, Error>]) in
            if ended == nil { ended = error }
            defer { reader = nil; writes = [:] }
            return (reader, Array(writes.values))
        }
        waiting?.resume()
        for write in pending { write.resume(throwing: error) }
    }

    /// Plaintext read: up to `max` bytes, at least one.
    func read(max: Int) async throws -> [UInt8] {
        while true {
            let result = lock.withLock { () -> Result<[UInt8], Error>? in
                if !buffer.isEmpty {
                    let count = Swift.min(max, buffer.count)
                    let out = Array(buffer[0..<count])
                    buffer.removeFirst(count)
                    return .success(out)
                }
                if let ended { return .failure(ended) }
                return nil
            }
            if let result { return try result.get() }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now = lock.withLock { () -> Bool in
                    if !buffer.isEmpty || ended != nil { return true }
                    reader = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        }
    }

    /// Plaintext write: handed to TCP below on the framer's queue.
    func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let state = lock.withLock { () -> (NWProtocolFramer.Instance?, Int, Error?) in
                if let ended { return (nil, 0, ended) }
                guard let instance else { return (nil, 0, StreamClosed()) }
                nextWrite += 1
                writes[nextWrite] = continuation
                return (instance, nextWrite, nil)
            }
            if let error = state.2 { continuation.resume(throwing: error); return }
            guard let framer = state.0 else { return }
            let id = state.1
            framer.async { [self] in
                framer.writeOutput(data: Data(bytes))
                let waiting = lock.withLock { writes.removeValue(forKey: id) }
                waiting?.resume()
            }
        }
    }

    /// Bytes that arrived in plaintext and were not read (TLS would never see them).
    var unread: Int { lock.withLock { buffer.count } }

    /// Lets TLS start: the framer passes everything through from now on and is ready, so TLS above it begins its handshake.
    func markReady() -> Bool {
        guard let framer = lock.withLock({ instance }) else { return false }
        framer.async {
            framer.passThroughOutput()
            framer.passThroughInput()
            framer.markReady()
        }
        return true
    }

    // MARK: the handshake

    func beginCheck() { lock.withLock { checking = true } }

    func endCheck(peer: TLSPeer?, problem: ScreenError?, accepted: Bool) {
        lock.withLock {
            checking = false
            self.peer = peer
            peerProblem = problem
            refused = !accepted
        }
    }

    var isChecking: Bool { lock.withLock { checking } }
    var wasRefused: Bool { lock.withLock { refused } }
    var handshakePeer: TLSPeer? { lock.withLock { peer } }
    var handshakeProblem: ScreenError? { lock.withLock { peerProblem } }
}

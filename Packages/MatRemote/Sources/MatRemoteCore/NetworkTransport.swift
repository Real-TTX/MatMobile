import Foundation
import Network

/// TCP through Network.framework (`NWConnection`): what the engines read and write. This first version is plain TCP only; the transport lane adds
/// `tls:` (the STARTTLS framer below TLS, docs/MATGATE.md section 2) behind the same signature.
public enum NetworkTransport {
    /// Connects to `host:port` within `timeout`. With `tls`, the connection can later turn into TLS (`startTLS`).
    public static func connect(host: String, port: Int, timeout: Duration = .seconds(10), tls: TLSSettings? = nil) async throws -> StartTLSStream {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else {
            throw ScreenError(.network, "The port \(port) is not valid.")
        }
        if tls != nil {
            throw ScreenError(.other, "TLS is not available yet.")
        }
        let parameters = NWParameters.tcp
        if let options = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            options.noDelay = true
            options.connectionTimeout = Int(timeout.components.seconds)
            options.enableKeepalive = true
            options.keepaliveIdle = 30
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        let stream = NetworkStream(connection: connection)
        try await stream.open(timeout: timeout)
        return stream
    }
}

/// A connection's bytes over an `NWConnection`.
public final class NetworkStream: StartTLSStream, @unchecked Sendable {
    let connection: NWConnection
    let queue = DispatchQueue(label: "info.schmoldt.matgate.stream")
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func open(timeout: Duration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .failed(let error):
                    once.run { continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error))) }
                case .waiting(let error):
                    // No route or refused: Network.framework would wait for a better path; the engines want an answer.
                    once.run { continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error))) }
                case .cancelled:
                    once.run { continuation.resume(throwing: ScreenError(.network, "The connection was closed.")) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) {
                once.run { continuation.resume(throwing: ScreenError(.network, "The host did not answer in time.")) }
            }
        }
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.markClosed() }
            if case .cancelled = state { self?.markClosed() }
        }
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .ECONNREFUSED: return "The host refused the connection."
        case .posix(let code) where code == .ETIMEDOUT: return "The host did not answer in time."
        case .posix(let code) where code == .EHOSTUNREACH || code == .ENETUNREACH: return "The host cannot be reached."
        case .dns: return "The host's name is not known."
        default: return error.localizedDescription
        }
    }

    private func markClosed() {
        lock.withLock { closed = true }
    }

    public func read(max: Int) async throws -> [UInt8] {
        if let ready: [UInt8] = lock.withLock({
            guard !buffer.isEmpty else { return nil }
            let count = Swift.min(max, buffer.count)
            let out = Array(buffer[0..<count])
            buffer.removeFirst(count)
            return out
        }) { return ready }
        let data: [UInt8] = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Swift.max(max, 65536)) { content, _, isComplete, error in
                if let content, !content.isEmpty {
                    continuation.resume(returning: [UInt8](content))
                } else if let error {
                    continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error)))
                } else if isComplete {
                    continuation.resume(throwing: StreamClosed())
                } else {
                    continuation.resume(throwing: StreamClosed())
                }
            }
        }
        if data.count <= max { return data }
        lock.withLock { buffer.append(contentsOf: data[max...]) }
        return Array(data[0..<max])
    }

    public func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error)))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func startTLS() async throws -> TLSPeer {
        throw ScreenError(.other, "This connection was opened without TLS.")
    }

    public func close() {
        markClosed()
        connection.cancel()
    }
}

/// Runs its block once – for continuations that several callbacks may want to resume.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ block: () -> Void) {
        let first = lock.withLock { () -> Bool in
            if done { return false }
            done = true
            return true
        }
        if first { block() }
    }
}

import Foundation
import MatRemoteCore
import Network

/// The way the messages of a session on Matgate go: a WebSocket in the app, a fake in the tests.
public protocol ScreenChannel: AnyObject, Sendable {
    /// Connects and upgrades. Throws ScreenError (401 = signed out, 404, 429, 502 … said as they are).
    func open() async throws
    /// The next binary message; nil when the other side closed. Text messages are skipped. Throws ScreenError when the connection broke.
    func receive() async throws -> [UInt8]?
    /// Queues one binary message; messages go out in the order queued. Never blocks; a message to a closed socket is dropped.
    func send(_ message: [UInt8])
    /// Closes the socket (a close frame, then the connection) – the way a session on Matgate ends.
    func close()
}

/// A WebSocket through Network.framework (docs/MATGATE.md, "WebSocket transport"): `NWProtocolWebSocket` above TLS (wss) or plain TCP (ws), the
/// device token as `Authorization: Bearer` (`setAdditionalHeaders` – URLSession reserves that header), messages up to 64 MiB.
///
/// Network.framework does not tell why an upgrade was refused (the connection only fails with ECONNABORTED), so then a probe asks once more by
/// hand – the same request over TCP/TLS, only the status line read – and the status says what happened.
public final class WebSocketChannel: ScreenChannel, @unchecked Sendable {
    public let url: URL
    private let token: String
    private let timeout: Duration
    private let queue = DispatchQueue(label: "info.schmoldt.matgate.screen-socket")
    private let lock = NSLock()
    private var connection: NWConnection?
    private var closed = false

    /// `url`: ws:// or wss:// (MatgateScreenBackend.screenURL).
    public init(url: URL, token: String, timeout: Duration = .seconds(15)) {
        self.url = url
        self.token = token
        self.timeout = timeout
    }

    var secure: Bool { url.scheme?.lowercased() == "wss" || url.scheme?.lowercased() == "https" }

    public func open() async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = ScreenWire.maxMessageBytes
        options.setAdditionalHeaders([("Authorization", "Bearer " + token)])
        let parameters = NWParameters(tls: secure ? NWProtocolTLS.Options() : nil, tcp: Self.tcpOptions(timeout: timeout))
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let connection = NWConnection(to: .url(url), using: parameters)
        // A close() before this point found no connection to cancel: it must not open one after it.
        let closedBefore: Bool = lock.withLock {
            if closed { return true }
            self.connection = connection
            return false
        }
        if closedBefore { throw ScreenError(.cancelled, "The session was closed.") }

        let failure: NWError? = await withCheckedContinuation { (continuation: CheckedContinuation<NWError?, Never>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.take() { continuation.resume(returning: nil) }
                case .failed(let error), .waiting(let error):
                    // .waiting: Network.framework would wait for a better path; the session wants an answer.
                    if once.take() { continuation.resume(returning: error) }
                case .cancelled:
                    if once.take() { continuation.resume(returning: .posix(.ECANCELED)) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(Self.milliseconds(timeout))) {
                if once.take() { continuation.resume(returning: .posix(.ETIMEDOUT)) }
            }
        }
        guard let failure else {
            connection.stateUpdateHandler = nil
            // close() while the upgrade ran saw a connection not yet ready and only cancelled it; one that became ready anyway is not kept.
            if lock.withLock({ closed }) {
                connection.cancel()
                throw ScreenError(.cancelled, "The session was closed.")
            }
            return
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        if lock.withLock({ closed }) {
            throw ScreenError(.cancelled, "The session was closed.")
        }
        throw await Self.explain(failure, url: url, token: token, timeout: timeout)
    }

    public func receive() async throws -> [UInt8]? {
        while true {
            switch try await receiveMessage() {
            case .binary(let bytes): return bytes
            case .text: continue
            case nil: return nil
            }
        }
    }

    /// A message of either kind (the terminal's wire has JSON in text messages beside the bytes); nil when the other side closed.
    public enum Message: Sendable, Equatable {
        case binary([UInt8])
        case text(String)
    }

    public func receiveMessage() async throws -> Message? {
        guard let connection = lock.withLock({ closed ? nil : self.connection }) else { return nil }
        while true {
            let (content, context, isComplete, error) = await withCheckedContinuation {
                (continuation: CheckedContinuation<(Data?, NWConnection.ContentContext?, Bool, NWError?), Never>) in
                connection.receiveMessage { content, context, isComplete, error in
                    continuation.resume(returning: (content, context, isComplete, error))
                }
            }
            if let error {
                if lock.withLock({ closed }) { return nil }
                throw ScreenError(.network, Self.describe(error))
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .binary:
                return .binary([UInt8](content ?? Data()))
            case .text:
                return .text(String(decoding: content ?? Data(), as: UTF8.self))
            case .close:
                return nil
            case .ping, .pong, .cont:
                continue
            default:
                if content == nil && isComplete { return nil }
                if let content, !content.isEmpty { return .binary([UInt8](content)) }
                if lock.withLock({ closed }) { return nil }
            }
        }
    }

    public func send(_ message: [UInt8]) {
        send(message, opcode: .binary)
    }

    /// Queues one text message (JSON of the terminal's wire).
    public func sendText(_ text: String) {
        send(Array(text.utf8), opcode: .text)
    }

    private func send(_ message: [UInt8], opcode: NWProtocolWebSocket.Opcode) {
        guard let connection = lock.withLock({ closed ? nil : self.connection }) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "screen", metadata: [metadata])
        connection.send(content: Data(message), contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            // A broken connection shows in receive().
        })
    }

    public func close() {
        guard let connection = lock.withLock({ () -> NWConnection? in
            if closed { return nil }
            closed = true
            return self.connection
        }) else { return }
        guard connection.state == .ready else {
            connection.cancel()
            return
        }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        connection.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
        queue.asyncAfter(deadline: .now() + .seconds(2)) { connection.cancel() }
    }

    // MARK: - Why it failed

    static func tcpOptions(timeout: Duration) -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = max(1, Int(timeout.components.seconds))
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        return tcp
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .ECONNREFUSED: return "Matgate refused the connection."
        case .posix(let code) where code == .ETIMEDOUT: return "Matgate did not answer in time."
        case .posix(let code) where code == .EHOSTUNREACH || code == .ENETUNREACH || code == .ENETDOWN: return "Matgate cannot be reached."
        case .posix(let code) where code == .ECONNRESET || code == .EPIPE: return "The connection to Matgate broke."
        case .dns: return "The name of the Matgate is not known."
        case .tls: return "The certificate of the Matgate is not trusted."
        default: return error.localizedDescription
        }
    }

    /// Failures of the way to Matgate itself: no probe needed.
    static let networkCodes: [POSIXErrorCode] = [.ECONNREFUSED, .ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH, .ENETDOWN, .ECANCELED]

    /// The error of a failed open: what the network says, or – when the upgrade itself was refused – what the probe's status says.
    static func explain(_ error: NWError, url: URL, token: String, timeout: Duration) async -> ScreenError {
        switch error {
        case .dns:
            return ScreenError(.network, describe(error))
        case .tls:
            return ScreenError(.certificate, describe(error))
        case .posix(let code) where networkCodes.contains(code):
            return ScreenError(.network, describe(error))
        default:
            break
        }
        guard let status = await UpgradeProbe.status(url: url, token: token, timeout: timeout) else {
            return ScreenError(.network, "Matgate did not open the session (\(describe(error))).")
        }
        return statusError(status)
    }

    /// What the answer to the upgrade means (docs/MATGATE.md, "Errors before the upgrade").
    public static func statusError(_ status: Int) -> ScreenError {
        switch status {
        case 401:
            return ScreenError(.signedOut, "This device is no longer signed in at Matgate.")
        case 403:
            return ScreenError(.other, "Matgate does not let this device open the session.")
        case 404:
            return ScreenError(.other, "The connection is no longer on Matgate, or this account may not use it.")
        case 429:
            return ScreenError(.other, "Matgate is busy. Please try again in a moment.")
        case 502, 503, 504:
            return ScreenError(.network, "Matgate cannot reach the remote desktop (\(status)).")
        case 400:
            return ScreenError(.protocolError, "Matgate did not take the request for a session (400).")
        case 101:
            return ScreenError(.network, "Matgate opened the session only on the second attempt; please connect again.")
        default:
            return ScreenError(.other, "Matgate answered \(status).")
        }
    }
}

/// The same upgrade request by hand, to read the HTTP status Network.framework keeps to itself.
enum UpgradeProbe {
    static func request(url: URL, token: String) -> [UInt8] {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var target = components?.percentEncodedPath ?? "/"
        if target.isEmpty { target = "/" }
        if let query = components?.percentEncodedQuery, !query.isEmpty { target += "?" + query }
        var host = url.host ?? ""
        if host.contains(":") { host = "[\(host)]" }
        if let port = url.port { host += ":\(port)" }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let lines = [
            "GET \(target) HTTP/1.1",
            "Host: \(host)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13",
            "Authorization: Bearer \(token)",
            "User-Agent: MatGate",
            "", "",
        ]
        return Array(lines.joined(separator: "\r\n").utf8)
    }

    /// "HTTP/1.1 404 Not Found" → 404.
    static func parseStatus(_ head: [UInt8]) -> Int? {
        let line = String(decoding: head.prefix { $0 != 0x0D && $0 != 0x0A }, as: UTF8.self)
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/") else { return nil }
        return Int(parts[1])
    }

    static func status(url: URL, token: String, timeout: Duration) async -> Int? {
        let secure = url.scheme?.lowercased() == "wss" || url.scheme?.lowercased() == "https"
        guard let host = url.host,
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: url.port ?? (secure ? 443 : 80))) else { return nil }
        let parameters = NWParameters(tls: secure ? NWProtocolTLS.Options() : nil, tcp: WebSocketChannel.tcpOptions(timeout: timeout))
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        let queue = DispatchQueue(label: "info.schmoldt.matgate.screen-probe")
        defer { connection.cancel() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            let once = OnceFlag()
            let finish: @Sendable (Int?) -> Void = { status in
                if once.take() { continuation.resume(returning: status) }
            }
            let head = HeadBuffer()
            @Sendable func readHead() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { content, _, isComplete, error in
                    queue.async {
                        if let content { head.bytes.append(contentsOf: content) }
                        if head.bytes.contains(0x0A) || isComplete || error != nil || head.bytes.count > 8192 {
                            finish(parseStatus(head.bytes))
                        } else {
                            readHead()
                        }
                    }
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: Data(request(url: url, token: token)), completion: .contentProcessed { error in
                        if error != nil { finish(nil) } else { readHead() }
                    })
                case .failed, .waiting, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(WebSocketChannel.milliseconds(timeout))) { finish(nil) }
        }
    }
}

/// The bytes of the probe's answer, touched only on its queue.
final class HeadBuffer: @unchecked Sendable {
    var bytes: [UInt8] = []
}

/// True the first time only – for continuations that several callbacks may want to resume.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}

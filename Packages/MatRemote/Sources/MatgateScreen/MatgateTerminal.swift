import Foundation
import MatRemoteCore

/// The way a terminal on Matgate talks: binary and text messages of a WebSocket (`WebSocketChannel`), a fake in the tests.
public protocol TerminalChannel: AnyObject, Sendable {
    func open() async throws
    func receiveMessage() async throws -> WebSocketChannel.Message?
    func send(_ message: [UInt8])
    func sendText(_ text: String)
    func close()
}

extension WebSocketChannel: TerminalChannel {}

/// An SSH connection of a Matgate as a terminal that runs ON Matgate (Matgate `GET /app/api/ssh/{id}/terminal`, docs/MATGATE.md › 16): Matgate
/// signs in with its own login – or asks IN the terminal ("login as:", "password:"), as its browser page does – and the login never comes here.
/// The wire is the browser page's: binary messages are the terminal's bytes both ways; text JSON from here `{"type":"resize","cols","rows"}` and
/// `{"type":"kill"}` (Trennen), from Matgate `{"type":"ready","attached"}`, `{"type":"error","message"}` and `{"type":"exit","code"}`.
/// `session` names the shell: Matgate keeps it while nobody shows it (the person's "keep session" setting), and the same `session` gets it back –
/// `attached` true, then what it printed last. `detach()` leaves it running there; `close()` ends it.
public final class MatgateTerminal: @unchecked Sendable {
    public let server: URL
    public let connection: String
    public let session: String
    private let channel: TerminalChannel
    private let lock = NSLock()
    private var _attached = false
    private var lastError: String?
    private var ended = false

    /// What the shell printed (on the channel's task; the receiver keeps the order).
    public var onOutput: (@Sendable ([UInt8]) -> Void)? {
        get { lock.withLock { _onOutput } }
        set { lock.withLock { _onOutput = newValue } }
    }
    private var _onOutput: (@Sendable ([UInt8]) -> Void)?

    /// `session`: [A-Za-z0-9-]{8,64}, one per device and connection (Matgate's `SessionIdPattern`; another one makes Matgate start a new shell).
    public init(server: URL, connection: String, token: String, session: String, columns: Int = 80, rows: Int = 24) {
        self.server = server
        self.connection = connection
        self.session = session
        channel = WebSocketChannel(url: Self.terminalURL(server: server, connection: connection, session: session, columns: columns, rows: rows),
                                   token: token)
    }

    /// The tests: any channel.
    public init(channel: TerminalChannel, server: URL = URL(string: "https://matgate.invalid")!, connection: String = "", session: String = "test-session") {
        self.server = server
        self.connection = connection
        self.session = session
        self.channel = channel
    }

    public static func terminalURL(server: URL, connection: String, session: String, columns: Int, rows: Int) -> URL {
        var base = server.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        // The id is ONE path segment (C#: a Guid): a "/" or "?" in it must not reach another endpoint.
        var segment = CharacterSet.urlPathAllowed
        segment.remove(charactersIn: "/;")
        var components = URLComponents(string: base + "/app/api/ssh/" + (connection.addingPercentEncoding(withAllowedCharacters: segment) ?? "")
                                       + "/terminal")!
        components.queryItems = [
            URLQueryItem(name: "cols", value: String(min(1000, max(10, columns)))),
            URLQueryItem(name: "rows", value: String(min(500, max(5, rows)))),
            URLQueryItem(name: "session", value: session),
        ]
        components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components.url!
    }

    /// A new id for a terminal's shell on Matgate.
    public static func newSession() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Matgate handed over a shell that was running (the same `session`): what it printed last follows.
    public var attached: Bool { lock.withLock { _attached } }

    /// Opens the socket and waits for Matgate's "ready" (sent BEFORE it signs in: a login it asks for comes as the terminal's text afterwards).
    /// Throws ScreenError: 401 = signed out, 404 = no such SSH connection for this person (or a Matgate without terminals for apps).
    public func connect(columns: Int, rows: Int) async throws {
        try await channel.open()
        while true {
            guard let message = try await channel.receiveMessage() else {
                throw ScreenError(.network, lock.withLock { lastError } ?? "Matgate closed the terminal.")
            }
            switch message {
            case .binary(let bytes):
                // Matgate says a refusal in the terminal too; the error that follows says it once more.
                if !bytes.isEmpty { onOutput?(bytes) }
            case .text(let text):
                switch Self.control(text) {
                case .ready(let attached):
                    lock.withLock { _attached = attached }
                    resize(columns: columns, rows: rows)
                    return
                case .error(let message):
                    throw ScreenError(.other, message)
                case .exit:
                    throw ScreenError(.other, "The terminal ended.")
                case nil:
                    continue
                }
            }
        }
    }

    /// The shell's bytes until it ends: `exit` = remoteClosed("exit N"), Matgate's error = its words, the socket gone = network (reconnecting
    /// gets the same shell).
    public func run() async -> EndReason {
        do {
            while let message = try await channel.receiveMessage() {
                switch message {
                case .binary(let bytes):
                    if !bytes.isEmpty { onOutput?(bytes) }
                case .text(let text):
                    switch Self.control(text) {
                    case .exit(let code):
                        lock.withLock { ended = true }
                        return .remoteClosed("exit \(code)")
                    case .error(let message):
                        lock.withLock { lastError = message }
                        if message.contains("Another window or device") { return .taken }
                    case .ready, nil:
                        continue
                    }
                }
            }
            if lock.withLock({ ended }) { return .userClosed }
            return .network(lock.withLock { lastError } ?? "The connection to Matgate broke.")
        } catch let error as ScreenError {
            return error.kind == .signedOut ? .signedOut : .network(error.message)
        } catch {
            return .network(error.localizedDescription)
        }
    }

    public func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        channel.send(bytes)
    }

    public func resize(columns: Int, rows: Int) {
        channel.sendText(#"{"type":"resize","cols":\#(min(1000, max(10, columns))),"rows":\#(min(500, max(5, rows)))}"#)
    }

    /// "Trennen": the shell ends on Matgate.
    public func close() {
        lock.withLock { ended = true }
        channel.sendText(#"{"type":"kill"}"#)
        channel.close()
    }

    /// The app goes away for a while: the socket closes, the shell stays on Matgate for the same `session`.
    public func detach() {
        channel.close()
    }

    enum Control: Equatable {
        case ready(attached: Bool)
        case error(String)
        case exit(Int)
    }

    static func control(_ text: String) -> Control? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        switch object["type"] as? String {
        case "ready": return .ready(attached: object["attached"] as? Bool ?? false)
        case "error": return .error(object["message"] as? String ?? "Matgate refused the terminal.")
        case "exit": return .exit((object["code"] as? NSNumber)?.intValue ?? 0)
        default: return nil
        }
    }
}

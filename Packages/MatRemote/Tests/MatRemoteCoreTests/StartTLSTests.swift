import Network
import XCTest
@testable import MatRemoteCore

/// The STARTTLS stream against a small TCP server on the loopback (no TLS server needed): the plaintext part through the framer, the end of
/// the connection, a handshake the server never answers, a refused port.
final class StartTLSTests: XCTestCase {
    static let accept: TLSSettings = TLSSettings(serverName: "localhost") { _ in true }

    func testThePlaintextPartGoesThroughTheFramer() async throws {
        let server = try await LoopbackServer.start { connection in
            LoopbackServer.echo(connection)
        }
        defer { server.stop() }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: Self.accept)
        defer { stream.close() }
        try await stream.write(Array("hello".utf8))
        let echoed = try await stream.readExactly(5)
        XCTAssertEqual(echoed, Array("hello".utf8))
        // More than one read's worth, read in small pieces.
        let big = (0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        try await stream.write(big)
        var back: [UInt8] = []
        while back.count < big.count { back += try await stream.read(max: 7_000) }
        XCTAssertEqual(back, big)
    }

    func testTheEndOfThePlaintextPartIsTheEndOfTheStream() async throws {
        let server = try await LoopbackServer.start { connection in
            connection.send(content: Data("bye".utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { server.stop() }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: Self.accept)
        defer { stream.close() }
        let bye = try await stream.readExactly(3)
        XCTAssertEqual(bye, Array("bye".utf8))
        do {
            _ = try await stream.read(max: 10)
            XCTFail("read after the end")
        } catch is StreamClosed {
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
    }

    func testAHandshakeTheServerNeverAnswersTimesOut() async throws {
        let server = try await LoopbackServer.start { connection in
            LoopbackServer.swallow(connection)
        }
        defer { server.stop() }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(2), tls: Self.accept)
        let started = ContinuousClock.now
        do {
            _ = try await stream.startTLS()
            XCTFail("TLS without a server")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(8))
        do {
            try await stream.write([1, 2, 3])
            _ = try await stream.read(max: 1)
            XCTFail("the stream still works after a failed handshake")
        } catch {}
    }

    func testBytesLeftBeforeTLSAreRefused() async throws {
        let server = try await LoopbackServer.start { connection in
            connection.send(content: Data([1, 2, 3, 4]), completion: .contentProcessed { _ in LoopbackServer.swallow(connection) })
        }
        defer { server.stop() }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: Self.accept)
        let first = try await stream.readExactly(2)
        XCTAssertEqual(first, [1, 2])
        // The four bytes came in one piece: the other two wait in the framer's buffer.
        try await Task.sleep(for: .milliseconds(300))
        do {
            _ = try await stream.startTLS()
            XCTFail("TLS with plaintext unread")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .protocolError)
        }
    }

    func testARefusedPortSaysSoWithTLSToo() async throws {
        let server = try await LoopbackServer.start { $0.cancel() }
        let port = server.port
        server.stop()
        try await Task.sleep(for: .milliseconds(200))
        do {
            _ = try await NetworkTransport.connect(host: "127.0.0.1", port: port, timeout: .seconds(3), tls: Self.accept)
            XCTFail("connected to a closed port")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
    }

    func testTLSOnAPlainConnectionIsRefusedAndOnlyOnce() async throws {
        let server = try await LoopbackServer.start { LoopbackServer.echo($0) }
        defer { server.stop() }
        let plain = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5))
        defer { plain.close() }
        do {
            _ = try await plain.startTLS()
            XCTFail("TLS on a plain connection")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .other)
        }
        try await plain.write([9])
        let nine = try await plain.readExactly(1)
        XCTAssertEqual(nine, [9])
    }

    func testAnInvalidPortIsRefusedAtOnce() async {
        do {
            _ = try await NetworkTransport.connect(host: "127.0.0.1", port: 0, tls: Self.accept)
            XCTFail("port 0")
        } catch {
            XCTAssertEqual((error as? ScreenError)?.kind, .network)
        }
    }
}

/// A TCP server on 127.0.0.1 for the tests: each connection goes to `handle`.
final class LoopbackServer: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "loopback-server")
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    private init(listener: NWListener) { self.listener = listener }

    static func start(_ handle: @escaping @Sendable (NWConnection) -> Void) async throws -> LoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let server = LoopbackServer(listener: try NWListener(using: parameters))
        server.listener.newConnectionHandler = { connection in
            connection.start(queue: server.queue)
            handle(connection)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume() }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    /// Sends back what arrives.
    static func echo(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                connection.send(content: data, completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil { connection.cancel(); return }
            echo(connection)
        }
    }

    /// Reads and never answers.
    static func swallow(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, isComplete, error in
            if isComplete || error != nil { return }
            swallow(connection)
        }
    }
}

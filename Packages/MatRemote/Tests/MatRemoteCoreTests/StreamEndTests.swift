import Network
import XCTest
@testable import MatRemoteCore

/// How a stream ends, with and without `tls:` (the review of the transport lane): a server that only half-closes (FIN, the connection stays
/// open) ends the stream at once instead of leaving the reader waiting; `close()` ends a pending read with `StreamClosed` (the `ByteStream`
/// contract), not with a network error; a port above 65535 is refused instead of being clamped to 65535.
final class StreamEndTests: XCTestCase {
    static let accept: TLSSettings = TLSSettings(serverName: "localhost") { _ in true }

    /// Closes the stream when `seconds` pass – so that a read that would wait forever ends the test instead of hanging it.
    final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private var task: Task<Void, Never>?
        var didFire: Bool { lock.withLock { fired } }
        init(_ stream: StartTLSStream, seconds: Int) {
            task = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if Task.isCancelled { return }
                self?.lock.withLock { self?.fired = true }
                stream.close()
            }
        }
        func cancel() { task?.cancel() }
    }

    func testAHalfClosedServerEndsTheStream() async throws {
        for tls in [nil, Self.accept] {
            let server = try await LoopbackServer.start { connection in
                // "bye" and FIN, and the connection stays open (the server still reads).
                connection.send(content: Data("bye".utf8), contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in })
                LoopbackServer.swallow(connection)
            }
            defer { server.stop() }
            let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: tls)
            defer { stream.close() }
            let watchdog = Watchdog(stream, seconds: 3)
            defer { watchdog.cancel() }
            let bye = try await stream.readExactly(3)
            XCTAssertEqual(bye, Array("bye".utf8))
            do {
                _ = try await stream.read(max: 10)
                XCTFail("read after the end (tls: \(tls != nil))")
            } catch is StreamClosed {
            } catch {
                XCTFail("the end is StreamClosed, not \(error) (tls: \(tls != nil))")
            }
            XCTAssertFalse(watchdog.didFire, "the reader waited for an end that had come (tls: \(tls != nil))")
        }
    }

    func testClosingEndsAPendingReadWithStreamClosed() async throws {
        for tls in [nil, Self.accept] {
            let server = try await LoopbackServer.start { LoopbackServer.swallow($0) }
            defer { server.stop() }
            let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: tls)
            let reader = Task { try await stream.read(max: 10) }
            try await Task.sleep(for: .milliseconds(200))
            stream.close()
            do {
                _ = try await reader.value
                XCTFail("a read after close (tls: \(tls != nil))")
            } catch is StreamClosed {
            } catch {
                XCTFail("close() ends a pending read with StreamClosed, not \(error) (tls: \(tls != nil))")
            }
            do {
                try await stream.write([1])
                XCTFail("a write after close (tls: \(tls != nil))")
            } catch is StreamClosed {
            } catch {
                XCTFail("a write after close() throws StreamClosed, not \(error) (tls: \(tls != nil))")
            }
        }
    }

    func testAPortAbove65535IsRefused() async {
        for port in [65536, 70_000, -1] {
            do {
                _ = try await NetworkTransport.connect(host: "127.0.0.1", port: port, timeout: .seconds(1))
                XCTFail("port \(port)")
            } catch {
                // Refused as invalid at once – not clamped to 65535 and tried (which a closed 65535 would also refuse).
                XCTAssertEqual((error as? ScreenError)?.kind, .network, "port \(port): \(error)")
                XCTAssertTrue((error as? ScreenError)?.message.contains("not valid") == true, "port \(port): \(error)")
            }
        }
    }
}

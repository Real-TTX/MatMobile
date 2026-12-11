import Foundation
import XCTest
@testable import MatRDP
import MatRemoteCore

/// How a session ends, without a server: what the read loop makes of the server's last words, that every channel hears `closed()` exactly
/// once – only after the read loop stopped handing it messages – and that `dispose` never waits for a writer stuck on a full connection.
/// (Not in Matgate's tests: the C# has none of these.)
final class RdpSessionEndTests: XCTestCase {
    /// A connection that gives what it was handed and then waits – until `close`, which ends every read as the network would.
    final class ScriptedStream: StartTLSStream, @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: [UInt8]
        private var closed = false
        private var waiting: CheckedContinuation<Void, Never>?
        private(set) var written: [[UInt8]] = []
        /// True: `write` never returns (a peer that takes nothing more).
        let stuckWrites: Bool

        init(_ bytes: [UInt8] = [], stuckWrites: Bool = false) {
            self.bytes = bytes
            self.stuckWrites = stuckWrites
        }

        var isClosed: Bool { lock.withLock { closed } }

        func read(max: Int) async throws -> [UInt8] {
            while true {
                let (chunk, isClosed): ([UInt8], Bool) = lock.withLock {
                    let count = min(max, bytes.count)
                    let chunk = Array(bytes.prefix(count))
                    bytes.removeFirst(count)
                    return (chunk, closed)
                }
                if !chunk.isEmpty { return chunk }
                if isClosed { throw StreamClosed() }
                await withCheckedContinuation { continuation in
                    let resumeNow: Bool = lock.withLock {
                        if closed { return true }
                        waiting = continuation
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            }
        }

        func write(_ bytes: [UInt8]) async throws {
            lock.withLock { written.append(bytes) }
            if stuckWrites {
                try await Task.sleep(for: .seconds(3600))
            }
        }

        func close() {
            let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
                closed = true
                defer { self.waiting = nil }
                return self.waiting
            }
            waiting?.resume()
        }

        func startTLS() async throws -> TLSPeer { throw ScreenError(.other, "no TLS here") }
    }

    final class CountingChannel: StaticChannel, @unchecked Sendable {
        private let lock = NSLock()
        private var _closed = 0
        var closedCount: Int { lock.withLock { _closed } }
        override var name: String { "testch" }
        override func closed() { lock.withLock { _closed += 1 } }
    }

    /// A slow-path message from the server on the session's own channel (1003): TPKT, X.224 data, MCS Send Data Indication.
    static func ioMessage(_ body: [UInt8]) -> [UInt8] {
        precondition(body.count < 0x80)
        let total = 4 + 3 + 6 + 1 + body.count
        return [0x03, 0x00, UInt8(total >> 8), UInt8(total & 0xFF), 0x02, 0xF0, 0x80, 0x68, 0x00, 0x06, 0x03, 0xEB, 0x70, UInt8(body.count)] + body
    }

    /// The server's Set Error Info data PDU (MS-RDPBCGR 2.2.5.1.1) with `code`.
    static func setErrorInfo(_ code: UInt32) -> [UInt8] {
        let le32 = { (value: UInt32) in [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)] }
        // Share control header (22 bytes, PDUTYPE_DATAPDU, source 1002), share data header (share 0x103EA, stream 1, PDUTYPE2_SET_ERROR_INFO_PDU).
        return [0x16, 0x00, 0x17, 0x00, 0xEA, 0x03] + le32(0x0001_03EA) + [0x00, 0x01, 0x08, 0x00, 0x2F, 0x00, 0x00, 0x00] + le32(code)
    }

    /// MCS Disconnect Provider Ultimatum.
    static let ultimatum: [UInt8] = [0x03, 0x00, 0x00, 0x09, 0x02, 0xF0, 0x80, 0x21, 0x80]

    static func client(_ stream: ScriptedStream, _ channel: StaticChannel) throws -> RdpClient {
        let client = RdpClient(options: RdpOptions(host: "server"), handler: nil)
        try client.addChannel(channel)
        client.lock.withLock { client.stream = stream }
        return client
    }

    func testASessionTakenOverEndsWithItsReasonAndClosesTheChannelsOnce() async throws {
        let stream = ScriptedStream(Self.ioMessage(Self.setErrorInfo(RdpErrorInfo.takenOver)) + Self.ultimatum)
        let channel = CountingChannel()
        let client = try Self.client(stream, channel)

        let end = try await client.run()
        XCTAssertEqual(end, .ended)
        XCTAssertEqual(client.endCode, RdpErrorInfo.takenOver)
        XCTAssertEqual(client.endReason, "Another connection took over this session.")
        XCTAssertEqual(channel.closedCount, 1)

        await client.dispose()
        XCTAssertEqual(channel.closedCount, 1, "closed() once, not again by dispose")
        XCTAssertTrue(stream.isClosed)
    }

    func testDisposeDuringTheReadLoopLeavesClosingTheChannelsToIt() async throws {
        let stream = ScriptedStream()
        let channel = CountingChannel()
        let client = try Self.client(stream, channel)
        let running = Task { try await client.run() }
        try await Task.sleep(for: .milliseconds(200))

        await client.dispose()
        let end = try await running.value
        XCTAssertEqual(end, .ended)
        XCTAssertEqual(channel.closedCount, 1)
    }

    func testDisposeWithoutAReadLoopClosesTheChannels() async throws {
        let channel = CountingChannel()
        let client = try Self.client(ScriptedStream(), channel)
        await client.dispose()
        XCTAssertEqual(channel.closedCount, 1)
    }

    func testAClientLetGoOfClosesItsChannels() throws {
        let channel = CountingChannel()
        var client: RdpClient? = try Self.client(ScriptedStream(), channel)
        XCTAssertNotNil(client)
        client = nil
        XCTAssertEqual(channel.closedCount, 1)
    }

    func testDisposeDoesNotWaitForAWriterThatIsStuck() async throws {
        // The writer as `startWriter` makes it, on a connection whose writes never return.
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(3600)) }
        let started = Date()
        await RdpClient.firstOf(never, orMilliseconds: 300)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        never.cancel()

        let quick = Task<Void, Never> {}
        let begun = Date()
        await RdpClient.firstOf(quick, orMilliseconds: 5000)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 2, "a writer that ended is not waited for longer")
    }
}

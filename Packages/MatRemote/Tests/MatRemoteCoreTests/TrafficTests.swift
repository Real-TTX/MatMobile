import Network
import XCTest
@testable import MatRemoteCore

/// The numbers of a direct RDP or VNC session: `NetworkStream` counts what the engine read and wrote, and asks the system for the round trip
/// since the last look (TCP's smoothed RTT of a data transfer report).
final class TrafficTests: XCTestCase {
    func testTheStreamCountsWhatWasReadAndWritten() async throws {
        let server = try await LoopbackServer.start { LoopbackServer.echo($0) }
        defer { server.stop() }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5))
        defer { stream.close() }
        guard let counting = stream as? TrafficCounting else { return XCTFail("NetworkStream counts its bytes") }

        let first = await counting.traffic()
        XCTAssertEqual(first, Traffic(received: 0, sent: 0, rttMs: nil), "nothing yet, and no round trip before a report ran")

        let message = [UInt8](repeating: 7, count: 5000)
        try await stream.write(message)
        // read in pieces smaller than what arrives: the rest waits in the buffer and is counted when it is read
        var echoed: [UInt8] = []
        while echoed.count < message.count {
            echoed += try await stream.read(max: 700)
        }
        XCTAssertEqual(echoed, message)

        let second = await counting.traffic()
        XCTAssertEqual(second.sent, 5000)
        XCTAssertEqual(second.received, 5000)
        if let rtt = second.rttMs {
            XCTAssertGreaterThan(rtt, 0)
            XCTAssertLessThan(rtt, 1000, "a round trip on this machine")
        }

        stream.close()
        let closed = await counting.traffic()
        XCTAssertEqual(closed.sent, 5000, "the numbers stay after the end")
    }

    func testABackendWithoutAConnectionCountsNothing() async {
        let backend = DemoBackend()
        let traffic = await backend.traffic()
        XCTAssertNil(traffic, "the demo invents no data rate")
    }
}

import XCTest
@testable import MatRemoteCore

/// Against the throwaway targets (docs/MATGATE.md): MATGATE_LIVE_VNC=host:port – the TigerVNC of Matgate's test desktop.
final class LiveTransportTests: XCTestCase {
    func testAPlainConnectionReadsTheVncGreeting() async throws {
        guard let target = ProcessInfo.processInfo.environment["MATGATE_LIVE_VNC"] else { throw XCTSkip("MATGATE_LIVE_VNC not set") }
        let parts = target.split(separator: ":")
        let stream = try await NetworkTransport.connect(host: String(parts[0]), port: Int(parts[1]) ?? 5900)
        defer { stream.close() }
        let greeting = try await stream.readExactly(12)
        XCTAssertEqual(String(decoding: greeting, as: UTF8.self).prefix(4), "RFB ")
    }

    func testARefusedPortSaysSo() async throws {
        guard let target = ProcessInfo.processInfo.environment["MATGATE_LIVE_VNC"] else { throw XCTSkip("MATGATE_LIVE_VNC not set") }
        let host = String(target.split(separator: ":")[0])
        do {
            _ = try await NetworkTransport.connect(host: host, port: 1, timeout: .seconds(3))
            XCTFail("connected to port 1")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
    }
}

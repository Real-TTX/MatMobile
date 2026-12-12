import XCTest
@testable import MatRemoteCore

/// A bare computer name the system cannot resolve is tried once more as "<name>.local" (multicast DNS: iOS never asks the network's DNS server
/// for a name under a search domain that ends in .local). Only bare names: an address, a full name or an IPv6 address is never changed.
final class LocalNameTests: XCTestCase {
    func testABareComputerNameGetsDotLocal() {
        XCTAssertEqual(NetworkTransport.localName(for: "pc-terminal"), "pc-terminal.local")
        XCTAssertEqual(NetworkTransport.localName(for: "PC-Terminal"), "PC-Terminal.local")
        XCTAssertEqual(NetworkTransport.localName(for: "Buero_PC2"), "Buero_PC2.local")
    }

    func testAnythingElseIsLeftAlone() {
        for host in ["10.10.255.224", "pc-terminal.schmoldt.local", "pc-terminal.local", "fe80::1", "[::1]", "", "1234", "pc terminal", "host.example.com"] {
            XCTAssertNil(NetworkTransport.localName(for: host), host)
        }
    }

    /// A name nobody answers ends with the first error, not the one of "<name>.local".
    func testANameNobodyKnowsSaysSoOnce() async throws {
        do {
            _ = try await NetworkTransport.connect(host: "matgate-no-such-host-4711", port: 3389, timeout: .seconds(5))
            XCTFail("connected to a name nobody has")
        } catch let error as ScreenError {
            XCTAssertEqual(error.message, NetworkTransport.unknownName)
        }
    }
}

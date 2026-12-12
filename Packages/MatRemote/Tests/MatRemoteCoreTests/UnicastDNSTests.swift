import XCTest
@testable import MatRemoteCore

/// The network's DNS servers asked directly for a name the system's resolver did not find (an iPhone with a router's search domain under .local
/// sends such names only to multicast DNS). `NetworkTransport.systemLookup = false` stands for that device: the system knows no name.
/// Live: MATGATE_UNICAST_DNS_NAME = a bare name the network's DNS server knows (with its search domain), MATGATE_UNICAST_DNS_PORT a port open
/// there (default 3389) – skipped without.
final class UnicastDNSTests: XCTestCase {
    override func tearDown() {
        NetworkTransport.systemLookup = true
    }

    func testAnAddressIsNeverLookedUp() {
        XCTAssertTrue(NetworkTransport.isAddress("10.10.255.224"))
        XCTAssertTrue(NetworkTransport.isAddress("fe80::1"))
        XCTAssertFalse(NetworkTransport.isAddress("pc-terminal"))
        XCTAssertTrue(NetworkTransport.asksFurther("pc-terminal"))
        XCTAssertTrue(NetworkTransport.asksFurther("PC-Terminal.local"))
        XCTAssertFalse(NetworkTransport.asksFurther("host.example.com"))
    }

    /// Nobody knows the name – not the system, not the DNS servers, not multicast DNS: "not known", and the servers asked are kept for the message.
    func testANameNobodyKnowsEndsAsNotKnown() async throws {
        NetworkTransport.systemLookup = false
        do {
            _ = try await NetworkTransport.connect(host: "matgate-no-such-host-4711", port: 3389, timeout: .seconds(4))
            XCTFail("connected to a name nobody has")
        } catch let error as ScreenError {
            XCTAssertEqual(error.message, NetworkTransport.unknownName)
        }
    }

    func testTheNetworksDNSServerKnowsTheBareName() async throws {
        guard let name = ProcessInfo.processInfo.environment["MATGATE_UNICAST_DNS_NAME"], !name.isEmpty else {
            throw XCTSkip("MATGATE_UNICAST_DNS_NAME not set")
        }
        let answer = await UnicastDNS.ipv4(for: name)
        XCTAssertNotNil(answer.address, "servers asked: \(answer.servers)")
        XCTAssertFalse(answer.servers.isEmpty)
        print("unicast DNS: \(name) -> \(answer.address ?? "-") from \(answer.servers)")
    }

    /// As on the iPhone: the system knows no name, the connection still stands – through the network's DNS server.
    func testABareNameConnectsWithoutTheSystemsResolver() async throws {
        guard let name = ProcessInfo.processInfo.environment["MATGATE_UNICAST_DNS_NAME"], !name.isEmpty else {
            throw XCTSkip("MATGATE_UNICAST_DNS_NAME not set")
        }
        let port = Int(ProcessInfo.processInfo.environment["MATGATE_UNICAST_DNS_PORT"] ?? "") ?? 3389
        NetworkTransport.systemLookup = false
        let stream = try await NetworkTransport.connect(host: name, port: port, timeout: .seconds(5))
        stream.close()
    }
}

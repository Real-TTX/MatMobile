import Foundation
import XCTest
@testable import MatRDP
import MatRemoteCore

/// Windows' own RDP certificate has no "digital signature" key usage; the system's TLS refuses it in TLS 1.3 ("illegal parameter", -9830) before
/// the certificate is shown to the check. After any failure of the system's TLS the engine connects again with TLS 1.2 and remembers the server
/// (docs/MATGATE.md › 2). Without a server:
/// a connector that hands out scripted connections. (Not in Matgate's tests: its TLS does not refuse such a certificate.)
final class RdpTLSFallbackTests: XCTestCase {
    /// An X.224 Connection Confirm choosing PROTOCOL_SSL (no CredSSP follows).
    static let confirmSSL: [UInt8] = [0x03, 0x00, 0x00, 0x13, 0x0E, 0xD0, 0x00, 0x00, 0x12, 0x34, 0x00,
                                      0x02, 0x00, 0x08, 0x00, 0x01, 0x00, 0x00, 0x00]

    static let peer = TLSPeer(certificate: [0x30], publicKey: [1, 2, 3],
                              info: CertificateInfo(host: "pc", port: 3389, sha256: "00", subject: "CN=PC", issuer: "CN=PC",
                                                    systemTrusted: false, der: [0x30]))

    /// A connection that answers the Connection Request and then fails or finishes TLS as told.
    final class Connection: StartTLSStream, @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = RdpTLSFallbackTests.confirmSSL
        let tlsFailure: ScreenError?
        private(set) var closed = false

        init(tlsFailure: ScreenError?) { self.tlsFailure = tlsFailure }

        func read(max: Int) async throws -> [UInt8] {
            try lock.withLock {
                if bytes.isEmpty { throw StreamClosed() }
                let chunk = Array(bytes.prefix(max))
                bytes.removeFirst(chunk.count)
                return chunk
            }
        }

        func write(_ bytes: [UInt8]) async throws {}
        func close() { lock.withLock { closed = true } }

        func startTLS() async throws -> TLSPeer {
            if let tlsFailure {
                close()
                throw tlsFailure
            }
            return RdpTLSFallbackTests.peer
        }
    }

    /// Hands out a connection per attempt and notes what TLS each was asked for.
    final class Connector: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [Bool] = []
        /// The failure of a TLS 1.3 handshake and of a TLS 1.2 one (nil: it succeeds).
        let tls13Failure: ScreenError?
        let tls12Failure: ScreenError?

        init(tls13Failure: ScreenError?, tls12Failure: ScreenError? = nil) {
            self.tls13Failure = tls13Failure
            self.tls12Failure = tls12Failure
        }

        var maximumTLS12: [Bool] { lock.withLock { asked } }

        var connector: RdpConnector {
            { _, _, _, tls in
                self.lock.withLock { self.asked.append(tls.maximumTLS12) }
                return Connection(tlsFailure: tls.maximumTLS12 ? self.tls12Failure : self.tls13Failure)
            }
        }
    }

    static func client(_ connector: Connector, host: String = "pc-terminal") -> RdpClient {
        var options = RdpOptions(host: host)
        options.connector = connector.connector
        options.ignoreCertificate = true
        return RdpClient(options: options, handler: nil)
    }

    static let keyUsageRefusal = ScreenError(.network, "TLS failed: illegal parameter (-9830)", tlsStatus: NetworkTransport.tlsIllegalParameter)

    override func setUp() {
        RdpClient.tls12Servers.removeAll()
    }

    override func tearDown() {
        RdpClient.tls12Servers.removeAll()
    }

    func testAServerRefusedInTLS13IsAskedAgainWithTLS12AndRemembered() async throws {
        let connector = Connector(tls13Failure: Self.keyUsageRefusal)
        let client = Self.client(connector)
        try await client.openTransport()
        XCTAssertEqual(connector.maximumTLS12, [false, true])
        XCTAssertEqual(client.selectedProtocol, RdpClient.protocolSsl)
        XCTAssertTrue(RdpClient.tls12Servers.contains("pc-terminal:3389"))
        await client.dispose()

        // The next connection (a reconnect) goes with TLS 1.2 at once; the name is the same in any case.
        let again = Self.client(connector, host: "PC-Terminal")
        try await again.openTransport()
        XCTAssertEqual(connector.maximumTLS12, [false, true, true])
        await again.dispose()
    }

    func testAServerThatSpeaksTLS13IsNotAskedTwice() async throws {
        let connector = Connector(tls13Failure: nil)
        let client = Self.client(connector)
        try await client.openTransport()
        XCTAssertEqual(connector.maximumTLS12, [false])
        XCTAssertFalse(RdpClient.tls12Servers.contains("pc-terminal:3389"))
        await client.dispose()
    }

    /// Any failure of the system's TLS itself gets the second try (a device may name the refusal with another code than the Mac).
    func testAnotherTLSFailureIsTriedAgainWithTLS12Too() async throws {
        let connector = Connector(tls13Failure: ScreenError(.network, "TLS failed: handshake failure (-9858)", tlsStatus: -9858))
        let client = Self.client(connector)
        try await client.openTransport()
        XCTAssertEqual(connector.maximumTLS12, [false, true])
        XCTAssertTrue(RdpClient.tls12Servers.contains("pc-terminal:3389"))
        await client.dispose()
    }

    /// A network failure (no TLS status: the host went away, the connection was closed) is told at once, without a second try.
    func testANetworkFailureIsNotTriedAgain() async throws {
        let connector = Connector(tls13Failure: ScreenError(.network, "The connection was closed."))
        let client = Self.client(connector)
        do {
            try await client.openTransport()
            XCTFail("connected")
        } catch let error as RdpError {
            XCTAssertEqual(error.message, "The secure connection to the RDP server failed (certificate or TLS settings): The connection was closed.")
            XCTAssertEqual(error.kind, .network)
        }
        XCTAssertEqual(connector.maximumTLS12, [false])
        XCTAssertFalse(RdpClient.tls12Servers.contains("pc-terminal:3389"))
        await client.dispose()
    }

    /// A certificate the check refused is no TLS failure to try again: told as a certificate error after one connection.
    func testARefusedCertificateIsNotTriedAgain() async throws {
        let connector = Connector(tls13Failure: ScreenError(.certificate, "The server's certificate was refused."))
        let client = Self.client(connector)
        do {
            try await client.openTransport()
            XCTFail("connected")
        } catch let error as RdpError {
            XCTAssertEqual(error.kind, .certificate)
        }
        XCTAssertEqual(connector.maximumTLS12, [false])
        await client.dispose()
    }

    /// A bare name nobody knows (nor as "<name>.local"): the message names what was tried – a report tells this build from an older one.
    func testAnUnknownBareNameSaysWhatWasTried() async throws {
        var options = RdpOptions(host: "matgate-no-such-host-4711")
        options.ignoreCertificate = true
        options.connectTimeout = .seconds(4)
        let client = RdpClient(options: options, handler: nil)
        do {
            try await client.openTransport()
            XCTFail("connected to a name nobody has")
        } catch let error as RdpError {
            XCTAssertTrue(error.message.hasPrefix("The host name could not be resolved (also tried: "), error.message)
            XCTAssertTrue(error.message.hasSuffix("; matgate-no-such-host-4711.local)."), error.message)
            XCTAssertEqual(error.kind, .network)
        }
        await client.dispose()
    }

    func testARefusalInTLS12TooIsToldAndNotTriedAThirdTime() async throws {
        let connector = Connector(tls13Failure: Self.keyUsageRefusal, tls12Failure: Self.keyUsageRefusal)
        let client = Self.client(connector)
        do {
            try await client.openTransport()
            XCTFail("connected")
        } catch let error as RdpError {
            XCTAssertEqual(error.message,
                           "The secure connection to the RDP server failed with TLS 1.2 too (certificate or TLS settings): TLS failed: illegal parameter (-9830)")
        }
        XCTAssertEqual(connector.maximumTLS12, [false, true])
        await client.dispose()
    }
}

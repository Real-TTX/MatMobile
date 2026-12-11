import Security
import XCTest
@testable import MatRemoteCore

/// The gate of the RDP plan (docs/MATGATE.md section 11, step 2): X.224 in plaintext, then TLS on the same connection.
/// MATGATE_LIVE_RDP_TLS=host:port – the throwaway xrdp (TLS, no NLA); MATGATE_LIVE_RDP_NLA=host:port – the FreeRDP shadow server with NLA.
final class LiveTLSTests: XCTestCase {
    /// X.224 Connection Request with RDP_NEG_REQ asking PROTOCOL_SSL (MS-RDPBCGR 2.2.1.1).
    static let connectionRequestSSL: [UInt8] = [0x03, 0x00, 0x00, 0x13, 0x0E, 0xE0, 0x00, 0x00, 0x00, 0x00, 0x00,
                                                0x01, 0x00, 0x08, 0x00, 0x01, 0x00, 0x00, 0x00]
    /// The same asking PROTOCOL_SSL | PROTOCOL_HYBRID.
    static let connectionRequestHybrid: [UInt8] = [0x03, 0x00, 0x00, 0x13, 0x0E, 0xE0, 0x00, 0x00, 0x00, 0x00, 0x00,
                                                   0x01, 0x00, 0x08, 0x00, 0x03, 0x00, 0x00, 0x00]

    static func target(_ name: String) throws -> (host: String, port: Int) {
        guard let value = ProcessInfo.processInfo.environment[name] else { throw XCTSkip("\(name) not set") }
        let parts = value.split(separator: ":")
        return (String(parts[0]), Int(parts[1]) ?? 3389)
    }

    /// Records what the check was asked.
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var infos: [CertificateInfo] = []
        func add(_ info: CertificateInfo) { lock.withLock { infos.append(info) } }
        var all: [CertificateInfo] { lock.withLock { infos } }
    }

    /// Connection Confirm: TPKT, X.224 CC (0xD0), RDP_NEG_RSP (type 2) – the selected protocol.
    static func selectedProtocol(_ confirm: [UInt8]) -> UInt32? {
        guard confirm.count == 19, confirm[0] == 3, confirm[5] == 0xD0, confirm[11] == 0x02 else { return nil }
        return UInt32(confirm[15]) | UInt32(confirm[16]) << 8 | UInt32(confirm[17]) << 16 | UInt32(confirm[18]) << 24
    }

    func testX224ThenTLSOnTheSameConnection() async throws {
        let (host, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let asked = Asked()
        let settings = TLSSettings(serverName: host) { info in
            asked.add(info)
            return true
        }
        let stream = try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(10), tls: settings)
        defer { stream.close() }
        try await stream.write(Self.connectionRequestSSL)
        let confirm = try await stream.readExactly(19)
        XCTAssertEqual(Self.selectedProtocol(confirm), 1, "Connection Confirm: \(confirm)")

        let peer = try await stream.startTLS()
        XCTAssertFalse(peer.certificate.isEmpty)
        XCTAssertFalse(peer.publicKey.isEmpty)
        XCTAssertEqual(peer.info.sha256, Certificate.sha256Hex(peer.certificate))
        XCTAssertEqual(peer.info.sha256.count, 64)
        XCTAssertEqual(peer.info.host, host)
        XCTAssertEqual(peer.info.port, port)
        XCTAssertFalse(peer.info.subject.isEmpty)
        XCTAssertEqual(asked.all.count, 1)
        XCTAssertEqual(asked.all.first?.sha256, peer.info.sha256)
        // The key CredSSP binds is the one the system sees in the certificate.
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(peer.certificate) as CFData))
        let key = try XCTUnwrap(SecCertificateCopyKey(certificate).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? })
        XCTAssertEqual(peer.publicKey, [UInt8](key))
        print("xrdp certificate: subject \(peer.info.subject), issuer \(peer.info.issuer), sha256 \(peer.info.sha256), "
              + "systemTrusted \(peer.info.systemTrusted), public key \(peer.publicKey.count) bytes")

        // Inside TLS now: an MCS Connect Initial would follow; a few bytes go out without error.
        try await stream.write([0x03, 0x00, 0x00, 0x07, 0x02, 0xF0, 0x80])
        do {
            _ = try await stream.startTLS()
            XCTFail("TLS twice")
        } catch {}
    }

    func testARefusedCertificateFailsCleanly() async throws {
        let (host, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let settings = TLSSettings(serverName: host) { _ in false }
        let stream = try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(10), tls: settings)
        defer { stream.close() }
        try await stream.write(Self.connectionRequestSSL)
        _ = try await stream.readExactly(19)
        do {
            _ = try await stream.startTLS()
            XCTFail("a refused certificate was taken")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .certificate, error.message)
        }
        do {
            try await stream.write([1])
            _ = try await stream.read(max: 1)
            XCTFail("the stream still works after a refused certificate")
        } catch {}
    }

    func testACheckThatTakesItsTimeIsNoTimeout() async throws {
        let (host, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        // The person decides for 3 s; the handshake's own timeout is 2 s.
        let settings = TLSSettings(serverName: host) { _ in
            try? await Task.sleep(for: .seconds(3))
            return true
        }
        let stream = try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(2), tls: settings)
        defer { stream.close() }
        try await stream.write(Self.connectionRequestSSL)
        _ = try await stream.readExactly(19)
        let peer = try await stream.startTLS()
        XCTAssertFalse(peer.publicKey.isEmpty)
    }

    /// Every connection shows its certificate and asks the check again – no TLS session resumed from an earlier connection (a resumed
    /// session would skip the verify block: no certificate for CredSSP, and no decision).
    func testEveryConnectionAsksTheCheckAgain() async throws {
        let (host, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let asked = Asked()
        let settings = TLSSettings(serverName: host) { info in
            asked.add(info)
            return true
        }
        var keys: [[UInt8]] = []
        for _ in 0..<3 {
            let stream = try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(10), tls: settings)
            try await stream.write(Self.connectionRequestSSL)
            _ = try await stream.readExactly(19)
            let peer = try await stream.startTLS()
            keys.append(peer.publicKey)
            // Something inside TLS that xrdp answers by closing: the read inside TLS ends cleanly.
            try await stream.write([0x03, 0x00, 0x00, 0x07, 0x02, 0xF0, 0x80])
            let watchdog = StreamEndTests.Watchdog(stream, seconds: 5)
            do {
                _ = try await stream.read(max: 100)
            } catch is StreamClosed {
            } catch let error as ScreenError where error.kind == .network {
            }
            XCTAssertFalse(watchdog.didFire, "a read inside TLS never ended")
            watchdog.cancel()
            stream.close()
        }
        XCTAssertEqual(asked.all.count, 3)
        XCTAssertEqual(Set(asked.all.map(\.sha256)).count, 1)
        XCTAssertTrue(keys.allSatisfy { !$0.isEmpty && $0 == keys[0] })
    }

    func testTheNlaServerToo() async throws {
        let (host, port) = try Self.target("MATGATE_LIVE_RDP_NLA")
        let stream = try await NetworkTransport.connect(host: host, port: port, timeout: .seconds(10),
                                                        tls: TLSSettings(serverName: host) { _ in true })
        defer { stream.close() }
        try await stream.write(Self.connectionRequestHybrid)
        let confirm = try await stream.readExactly(19)
        XCTAssertEqual(Self.selectedProtocol(confirm), 2, "Connection Confirm: \(confirm)")
        let peer = try await stream.startTLS()
        XCTAssertFalse(peer.publicKey.isEmpty)
        print("NLA server certificate: subject \(peer.info.subject), sha256 \(peer.info.sha256), public key \(peer.publicKey.count) bytes")
    }

    func testARefusedAndAnUnreachablePortWithTLS() async throws {
        let (host, _) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let settings = TLSSettings(serverName: host) { _ in true }
        do {
            _ = try await NetworkTransport.connect(host: host, port: 1, timeout: .seconds(3), tls: settings)
            XCTFail("connected to port 1")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
        let started = ContinuousClock.now
        do {
            // TEST-NET-1 (RFC 5737): never answers.
            _ = try await NetworkTransport.connect(host: "192.0.2.1", port: 3389, timeout: .seconds(2), tls: settings)
            XCTFail("connected to 192.0.2.1")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(6))
    }
}

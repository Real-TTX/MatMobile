import Network
import Security
import XCTest
@testable import MatRemoteCore

/// STARTTLS both ways on the loopback: a small server that speaks plaintext first and then TLS with the test identity (the certificate of
/// `CertificateTests.rsaCertificate` and its key – made for these tests only, `openssl pkcs12 -export … -passout pass:matremote`). The server
/// uses the same framer below its TLS. Data goes both ways inside TLS; the check sees the server's certificate; TLS older than 1.2 is refused.
final class LoopbackTLSTests: XCTestCase {
    static let identityP12 = """
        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
        zAQINHkhf2Kc/hACAggA
        """

    static func identity() throws -> SecIdentity {
        guard #available(macOS 15.0, iOS 18.0, *) else { throw XCTSkip("kSecImportToMemoryOnly needs macOS 15") }
        let data = try XCTUnwrap(Data(base64Encoded: identityP12, options: .ignoreUnknownCharacters))
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: "matremote", kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        XCTAssertEqual(status, errSecSuccess)
        let first = try XCTUnwrap((items as? [[String: Any]])?.first)
        let identity = try XCTUnwrap(first[kSecImportItemIdentity as String])
        return identity as! SecIdentity
    }

    /// A STARTTLS server for one connection: reads "STARTTLS\r\n" in plaintext, answers "GO\r\n", then TLS (through the same framer), then
    /// echoes what arrives inside TLS.
    final class Server: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "loopback-tls-server")
        let link = StartTLSLink()
        var port: Int { Int(listener.port?.rawValue ?? 0) }
        var connection: NWConnection?

        init(identity: SecIdentity, maximum: tls_protocol_version_t? = nil) throws {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
            if let maximum {
                sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, NetworkTransport.tlsVersion10)
                sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, maximum)
            }
            let framer = NWProtocolFramer.Options(definition: StartTLSFramer.definition)
            framer[StartTLSFramer.linkKey] = link
            let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
            parameters.defaultProtocolStack.applicationProtocols = [tls, framer]
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        func start() async throws {
            listener.newConnectionHandler = { [self] connection in
                self.connection = connection
                connection.stateUpdateHandler = { [self] state in
                    if case .ready = state { echo(connection) }
                }
                connection.start(queue: queue)
                Task {
                    do {
                        let hello = try await link.read(max: 10)
                        guard hello == Array("STARTTLS\r\n".utf8) else { connection.cancel(); return }
                        try await link.write(Array("GO\r\n".utf8))
                        _ = link.markReady()
                    } catch {
                        connection.cancel()
                    }
                }
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.run { continuation.resume() }
                    case .failed(let error): once.run { continuation.resume(throwing: error) }
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }

        func echo(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
                if let data, !data.isEmpty { connection.send(content: data, completion: .contentProcessed { _ in }) }
                if isComplete || error != nil { return }
                echo(connection)
            }
        }

        func stop() {
            connection?.cancel()
            listener.cancel()
        }
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var infos: [CertificateInfo] = []
        func add(_ info: CertificateInfo) { lock.withLock { infos.append(info) } }
        var all: [CertificateInfo] { lock.withLock { infos } }
    }

    func testTLSRunsBothWaysOnTheSameConnection() async throws {
        let server = try Server(identity: try Self.identity())
        try await server.start()
        defer { server.stop() }
        let asked = Asked()
        let settings = TLSSettings(serverName: "matremote-test.local") { info in
            asked.add(info)
            return true
        }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: settings)
        defer { stream.close() }
        try await stream.write(Array("STARTTLS\r\n".utf8))
        let go = try await stream.readExactly(4)
        XCTAssertEqual(go, Array("GO\r\n".utf8))

        let peer = try await stream.startTLS()
        XCTAssertEqual(peer.certificate, CertificateTests.rsaCertificate)
        XCTAssertEqual(CertificateTests.hex(peer.publicKey), CertificateTests.rsaPublicKeyHex)
        XCTAssertEqual(peer.info.sha256, "6f06bc2ab8ce873e51a727666bef88371bb4fc64b981fc8a2d1ccf38144e3c1b")
        XCTAssertEqual(peer.info.subject, "matremote-test.local")
        XCTAssertEqual(peer.info.host, "127.0.0.1")
        XCTAssertFalse(peer.info.systemTrusted, "a self-signed certificate")
        XCTAssertEqual(asked.all.map(\.sha256), [peer.info.sha256])

        // Inside TLS, both ways, more than one record.
        let message = (0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 13) }
        try await stream.write(message)
        var back: [UInt8] = []
        while back.count < message.count { back += try await stream.read(max: 4096) }
        XCTAssertEqual(back, message)
    }

    func testTLSOlderThan12IsRefused() async throws {
        let server = try Server(identity: try Self.identity(), maximum: tls_protocol_version_t(rawValue: 0x0302)!) // TLS 1.1
        try await server.start()
        defer { server.stop() }
        let asked = Asked()
        let settings = TLSSettings(serverName: "matremote-test.local") { info in
            asked.add(info)
            return true
        }
        let stream = try await NetworkTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(5), tls: settings)
        defer { stream.close() }
        try await stream.write(Array("STARTTLS\r\n".utf8))
        _ = try await stream.readExactly(4)
        do {
            _ = try await stream.startTLS()
            XCTFail("TLS 1.1 was taken")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network, error.message)
        }
        XCTAssertTrue(asked.all.isEmpty, "the check was asked though TLS failed before the certificate")
    }
}

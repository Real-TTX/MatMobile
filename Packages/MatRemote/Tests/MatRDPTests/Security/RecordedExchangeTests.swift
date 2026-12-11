import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/RecordedExchangeTests.cs.
// Two exchanges as they really happened, recorded from the test servers and replayed here without them: the
// server's public key and all five messages. With the few values a client makes up pinned to what they
// were in the recording, the client has to produce its three messages again byte for byte, and it has to
// accept what the real server sealed. That keeps what those servers agreed to from changing unnoticed.
//
//   exchange-freerdp.txt       FreeRDP 3.15 shadow server (nla-server), CredSSP 6: the hash of the public key
//   exchange-pyspnego-v2.txt   pyspnego 0.12.4 (nla-server-pyspnego) announcing CredSSP 2: the key itself
//
// Both were recorded with user "tester", domain "NLATEST", the host given as 127.0.0.1.
final class RecordedExchangeTests: XCTestCase {
    // What is random in a real client.
    static let fixedClient = CredSspClientOptions(
        workstation: "MATGATE",
        clientNonce: SecurityHex.bytes("202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"),
        ntlm: NtlmClientOptions(
            clientChallenge: SecurityHex.bytes("1122334455667788"),
            exportedSessionKey: SecurityHex.bytes("000102030405060708090a0b0c0d0e0f")))

    private static let recordings: [(name: String, text: String, serverVersion: Int)] = [
        ("exchange-freerdp.txt", SecurityTestData.exchangeFreeRdp, 6),
        ("exchange-pyspnego-v2.txt", SecurityTestData.exchangePyspnegoV2, 2),
    ]

    func testTheClientRepeatsTheExchangeByteForByte() throws {
        for (name, text, serverVersion) in Self.recordings {
            let (key, fromClient, fromServer) = Self.read(text)
            let client = try CredSspClient(user: "tester", domain: "NLATEST", password: "Matgate-NLA-2026", serverHost: "127.0.0.1",
                                           serverPublicKey: key, options: Self.fixedClient)

            XCTAssertEqual(SecurityHex.text(try client.start()), SecurityHex.text(fromClient[0]), name)
            XCTAssertEqual(SecurityHex.text(try client.next(fromServer[0]) ?? []), SecurityHex.text(fromClient[1]), name)
            XCTAssertEqual(client.serverVersion, serverVersion, name)
            XCTAssertEqual(SecurityHex.text(try client.next(fromServer[1]) ?? []), SecurityHex.text(fromClient[2]), name)
            XCTAssertTrue(client.isComplete, name)
        }
    }

    func testWithAnotherSessionKeyTheServersAnswerIsWorthless() throws {
        // The server sealed its confirmation with the session key the client had made up and sent to it
        // under the key from the password - which only a server that knows the password can unpack. For a
        // client with any other session key, which is every other run, the recorded answer is noise.
        for (name, text, _) in Self.recordings {
            let (key, _, fromServer) = Self.read(text)
            var options = Self.fixedClient
            options.ntlm?.exportedSessionKey = SecurityHex.bytes("0f0e0d0c0b0a09080706050403020100")

            let client = try CredSspClient(user: "tester", domain: "NLATEST", password: "Matgate-NLA-2026", serverHost: "127.0.0.1",
                                           serverPublicKey: key, options: options)
            _ = try client.start()
            _ = try client.next(fromServer[0])

            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(fromServer[1]) }
            XCTAssertTrue(error?.cause is NtlmError, name)
            XCTAssertEqual(error?.isLogonFailure, false, name)
        }
    }

    func testWithAnotherCertificateTheServersAnswerIsRefused() throws {
        // The same server, the same password - but the client saw a different key in its TLS handshake than
        // the one the server confirmed: somebody sits in between.
        for (name, text, _) in Self.recordings {
            var (key, _, fromServer) = Self.read(text)
            key[key.count - 1] ^= 0x01
            let client = try CredSspClient(user: "tester", domain: "NLATEST", password: "Matgate-NLA-2026", serverHost: "127.0.0.1",
                                           serverPublicKey: key, options: Self.fixedClient)
            _ = try client.start()
            _ = try client.next(fromServer[0])

            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(fromServer[1]) }
            XCTAssertNil(error?.cause, name)
            XCTAssertTrue(error?.message.contains("certificate") ?? false, name)
        }
    }

    private static func read(_ recording: String) -> (key: [UInt8], fromClient: [[UInt8]], fromServer: [[UInt8]]) {
        var key: [UInt8]?
        var fromClient: [[UInt8]] = []
        var fromServer: [[UInt8]] = []
        for line in recording.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts.count != 2 {
                continue
            }

            switch parts[0] {
            case "key": key = SecurityHex.bytes(parts[1])
            case "client": fromClient.append(SecurityHex.bytes(parts[1]))
            case "server": fromServer.append(SecurityHex.bytes(parts[1]))
            default: break
            }
        }

        XCTAssertNotNil(key)
        XCTAssertEqual(fromClient.count, 3)
        XCTAssertEqual(fromServer.count, 2)
        return (key ?? [], fromClient, fromServer)
    }
}

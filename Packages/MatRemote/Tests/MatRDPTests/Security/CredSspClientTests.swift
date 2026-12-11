import MatRemoteCore
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/CredSspClientTests.cs.
// The CredSSP exchange from its first message to the credentials, against the fake server: both ways of
// binding the public key, every way a server says no, and a server that is not who it claims to be.
final class CredSspClientTests: XCTestCase {
    private static let host = "server.example"

    func testACurrentServerGetsTheHashAndThenTheCredentials() throws {
        let server = FakeNlaServer()
        let (client, sent) = try Self.run(server)

        XCTAssertTrue(client.isComplete)
        XCTAssertEqual(client.serverVersion, 6)
        Self.assertDelegated(server, "", "tester", "secret")
        XCTAssertEqual(sent.count, 3)

        // First the NTLM NEGOTIATE alone.
        XCTAssertEqual(sent[0].version, 6)
        XCTAssertEqual(SecurityHex.text(sent[0].negoToken![0..<12]), "4e544c4d5353500001000000")
        XCTAssertTrue(sent[0].authInfo == nil && sent[0].pubKeyAuth == nil && sent[0].errorCode == nil && sent[0].clientNonce == nil)

        // Then the AUTHENTICATE message together with the binding to the public key and the nonce for it.
        // That the sealed value is the right hash is the fake server's check.
        XCTAssertEqual(SecurityHex.text(sent[1].negoToken![0..<12]), "4e544c4d5353500003000000")
        XCTAssertEqual(sent[1].pubKeyAuth?.count, 16 + 32)
        XCTAssertEqual(sent[1].clientNonce?.count, 32)
        XCTAssertTrue(sent[1].authInfo == nil && sent[1].errorCode == nil)

        // At last the credentials and nothing else.
        XCTAssertTrue(sent[2].version == 6 && sent[2].authInfo != nil && sent[2].negoToken == nil && sent[2].pubKeyAuth == nil
            && sent[2].errorCode == nil && sent[2].clientNonce == nil)

        // The service the client asked for is the terminal server of the host it connected to.
        XCTAssertEqual(server.clientAvPair(.targetName).map { String(utf16LE: $0) }, "TERMSRV/" + Self.host)
    }

    func testAnOldServerGetsThePublicKeyItself() throws {
        for version in [2, 3, 4] {
            let server = FakeNlaServer { $0.version = version }
            let (client, sent) = try Self.run(server)

            XCTAssertTrue(client.isComplete)
            XCTAssertEqual(client.serverVersion, version)
            Self.assertDelegated(server, "", "tester", "secret")

            // The client still says 6, seals the key as it is, and sends no nonce.
            XCTAssertEqual(sent.map(\.version), [6, 6, 6])
            XCTAssertEqual(sent[1].pubKeyAuth?.count, 16 + server.publicKey.count)
            XCTAssertNil(sent[1].clientNonce)
        }
    }

    func testFromVersionFiveOnItIsTheHashAlsoForVersionsYetToCome() throws {
        for version in [5, 6, 7, 1000] {
            let server = FakeNlaServer { $0.version = version }
            let (client, sent) = try Self.run(server)

            XCTAssertTrue(client.isComplete)
            XCTAssertEqual(client.serverVersion, version)
            XCTAssertEqual(sent[1].clientNonce?.count, 32)
        }
    }

    func testAVersionThatNeverExistedIsRefused() {
        for version in [0, 1, -3] {
            let server = FakeNlaServer { $0.version = version }
            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(server) }
            XCTAssertEqual(error?.isLogonFailure, false)

            // The logon was never sent.
            XCTAssertNil(server.authenticatedAs)
        }
    }

    func testTheCallerCanRefuseServersThatWantThePublicKeyItself() throws {
        let options = CredSspClientOptions(minimumServerVersion: 5)
        let old = FakeNlaServer { $0.version = 4 }
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(old, options: options) }
        XCTAssertEqual(error?.isLogonFailure, false)
        XCTAssertTrue(error?.message.contains("version 4") ?? false)
        XCTAssertNil(old.authenticatedAs)

        let current = FakeNlaServer { $0.version = 5 }
        XCTAssertTrue(try Self.run(current, options: options).client.isComplete)
    }

    func testTheCredentialsCarryTheNamesOfTheLogon() throws {
        let cases: [(String, String, String, String)] = [
            (#"CORP\tester"#, "", "CORP", "tester"),
            ("tester", "CORP", "CORP", "tester"),
            ("tester", "", "", "tester"),
            ("TESTER", "corp", "corp", "TESTER"),
        ]
        for (user, domain, expectedDomain, expectedUser) in cases {
            let server = FakeNlaServer()
            _ = try Self.run(server, user: user, domain: domain)

            XCTAssertEqual(server.authenticatedAs?.domain, expectedDomain)
            XCTAssertEqual(server.authenticatedAs?.user, expectedUser)
            Self.assertDelegated(server, expectedDomain, expectedUser, "secret")
        }
    }

    func testAPrincipalNameStaysWholeAllTheWay() throws {
        let server = FakeNlaServer { $0.user = "tester@corp.example" }
        _ = try Self.run(server, user: "tester@corp.example")

        XCTAssertEqual(server.authenticatedAs?.domain, "")
        XCTAssertEqual(server.authenticatedAs?.user, "tester@corp.example")
        Self.assertDelegated(server, "", "tester@corp.example", "secret")
    }

    func testAPasswordBeyondAsciiArrivesAsItWasTyped() throws {
        let password = "Grüße-€-2026 \u{1F511}"
        let server = FakeNlaServer {
            $0.user = "jürgen"
            $0.password = password
        }
        _ = try Self.run(server, user: "jürgen", password: password)
        Self.assertDelegated(server, "", "jürgen", password)
    }

    // The C#'s default is the machine's name (Environment.MachineName); MatGate's is "MatGate".
    func testTheWorkstationIsMatGateUnlessTheCallerSaysOtherwise() throws {
        var server = FakeNlaServer()
        _ = try Self.run(server)
        XCTAssertEqual(server.clientWorkstation, "MatGate")

        server = FakeNlaServer()
        _ = try Self.run(server, options: CredSspClientOptions(workstation: "MATGATE"))
        XCTAssertEqual(server.clientWorkstation, "MATGATE")
    }

    func testAGivenNonceIsTheOneThatIsSent() throws {
        let nonce = (1...32).map { UInt8($0) }
        let server = FakeNlaServer()
        let (_, sent) = try Self.run(server, options: CredSspClientOptions(clientNonce: nonce))
        XCTAssertEqual(sent[1].clientNonce, nonce)
        XCTAssertNotEqual(try Self.run(FakeNlaServer()).sent[1].clientNonce, nonce)
    }

    func testAWrongPasswordAndAnUnknownUserAreLogonFailures() {
        let wrongPassword = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(FakeNlaServer(), password: "guess") }
        XCTAssertEqual(wrongPassword?.isLogonFailure, true)
        XCTAssertEqual(wrongPassword?.status, 0xC000_006D)

        let unknownUser = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(FakeNlaServer(), user: "somebody") }
        XCTAssertEqual(unknownUser?.isLogonFailure, true)
    }

    // What the server says when it refuses a logon, and whether another password could change it.
    func testTheStatusOfTheServerBecomesASentence() {
        let cases: [(UInt32, Bool, String)] = [
            (0xC000_006D, true, "user name or the password is wrong"),
            (0xC000_006A, true, "password is wrong"),
            (0xC000_0064, true, "does not know this user"),
            (0xC000_0071, false, "password has expired"),
            (0xC000_0224, false, "password has to be changed"),
            (0xC000_0234, false, "locked out"),
            (0xC000_0072, false, "disabled"),
            (0xC000_0193, false, "account has expired"),
            (0xC000_015B, false, "not been granted the right"),
            (0xC000_006E, false, "restriction on the account"),
            (0xC000_006F, false, "time of day"),
            (0xC000_0070, false, "from this computer"),
            (0xC000_005E, false, "domain controller"),
            (0xC000_0022, false, "denied access"),
            (0xC000_00BB, false, "does not accept this logon"),
            (0xC000_0418, false, "does not accept this logon"),
            // FreeRDP's server wraps whatever Win32 error is lying around; this is what a wrong password gives there.
            (0xC007_00EA, true, "0xC00700EA"),
            (0x8009_030C, true, "0x8009030C"),
        ]
        for (status, isLogonFailure, fragment) in cases {
            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(FakeNlaServer { $0.refuseWith = status }) }
            XCTAssertEqual(error?.status, status)
            XCTAssertEqual(error?.isLogonFailure, isLogonFailure, fragment)
            XCTAssertTrue(error?.message.contains(fragment) ?? false, "\(fragment): \(String(describing: error))")
        }
    }

    func testAStatusBeforeTheLogonWasSentIsNoLogonFailure() throws {
        let client = try Self.newClient(FakeNlaServer())
        _ = try client.start()
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(TsRequest(version: 6, errorCode: 0xC000_006D).encode()) }
        XCTAssertEqual(error?.isLogonFailure, false)
        XCTAssertEqual(error?.status, 0xC000_006D)
    }

    func testAStatusOfZeroIsNoError() throws {
        // "Success" next to the confirmation of the public key changes nothing.
        let server = FakeNlaServer()
        let client = try Self.newClient(server)
        let logon = try client.next(try server.answer(try client.start())!)!
        let confirmation = try TsRequest.decode(try server.answer(logon)!)
        let withStatus = TsRequest(version: 6, pubKeyAuth: confirmation.pubKeyAuth, errorCode: 0).encode()

        XCTAssertNotNil(try client.next(withStatus))
        XCTAssertTrue(client.isComplete)
    }

    func testAnAnswerWithNothingInItIsALogonFailure() throws {
        // FreeRDP's server does this when its own bookkeeping has no status for the refusal.
        let server = FakeNlaServer()
        let client = try Self.newClient(server)
        _ = try client.next(try server.answer(try client.start())!)

        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(TsRequest(version: 6).encode()) }
        XCTAssertEqual(error?.isLogonFailure, true)
        XCTAssertNil(error?.status)
    }

    private struct ConnectionReset: Error, Equatable {}

    func testAConnectionThatClosesAfterTheLogonIsALogonFailure() throws {
        let server = FakeNlaServer()
        let client = try Self.newClient(server)

        // While the challenge is still due, a closed connection says nothing about the logon.
        let early = try Self.newClient(server)
        _ = try early.start()
        XCTAssertFalse(early.connectionClosed().isLogonFailure)
        SecurityAssert.misuse(.operation) { _ = try early.next(TsRequest(version: 6).encode()) }

        // Once the logon is out and the verdict is due, it is how old servers say no.
        _ = try client.next(try server.answer(try client.start())!)
        let error = client.connectionClosed(ConnectionReset())
        XCTAssertTrue(error.isLogonFailure)
        XCTAssertNil(error.status)
        XCTAssertEqual(error.cause as? ConnectionReset, ConnectionReset())
        XCTAssertFalse(client.isComplete)
    }

    func testAConnectionThatClosesAfterTheExchangeIsNotTheExchangesFault() throws {
        let (client, _) = try Self.run(FakeNlaServer())
        XCTAssertFalse(client.connectionClosed().isLogonFailure)
        XCTAssertTrue(client.isComplete)
    }

    func testAServerThatCannotConfirmThePublicKeyIsRefused() {
        for version in [6, 2] {
            // The right keys, the wrong answer: a server that relays the logon but showed a certificate of its own.
            let server = FakeNlaServer {
                $0.version = version
                $0.forgeConfirmation = { correct in
                    var forged = correct
                    forged[forged.count - 1] ^= 0x01
                    return forged
                }
            }

            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(server) }
            XCTAssertEqual(error?.isLogonFailure, false)
            XCTAssertTrue(error?.message.contains("certificate") ?? false)

            // No credentials left the client.
            XCTAssertNil(server.delegatedCredentials)
        }
    }

    func testAnOldServerThatSendsTheKeyBackUnchangedIsRefused() {
        // The one thing the increment is there for: the client's own value must not pass as the answer.
        let key = FakeNlaServer().publicKey
        let server = FakeNlaServer {
            $0.version = 3
            $0.forgeConfirmation = { _ in key }
        }
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(server) }
        XCTAssertEqual(error?.isLogonFailure, false)
        XCTAssertNil(server.delegatedCredentials)
    }

    func testAnAnswerThatIsNotSealedWithTheSessionKeyIsRefused() throws {
        // Whoever does not know the password cannot produce the signature - nor repair one after a change.
        let server = FakeNlaServer()
        let client = try Self.newClient(server)
        let logon = try client.next(try server.answer(try client.start())!)!
        var confirmation = try TsRequest.decode(try server.answer(logon)!)
        confirmation.pubKeyAuth![20] ^= 0x80

        let pubKeyAuth = confirmation.pubKeyAuth
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(TsRequest(version: 6, pubKeyAuth: pubKeyAuth).encode()) }
        XCTAssertEqual(error?.isLogonFailure, false)
        XCTAssertTrue(error?.cause is NtlmError)
        XCTAssertTrue(error?.message.contains("somebody sits in between") ?? false)
    }

    func testACertificateThatIsNotTheServersIsNoticedOnTheOtherSideToo() throws {
        // The client binds itself to the key it saw in the TLS handshake. When that is not the key of the
        // server the logon ends up at, that server finds out from the client's message.
        let server = FakeNlaServer()
        var seen = server.publicKey
        seen[5] ^= 0xFF
        let client = try CredSspClient(user: "tester", domain: "", password: "secret", serverHost: Self.host, serverPublicKey: seen)
        let logon = try client.next(try server.answer(try client.start())!)!
        SecurityAssert.throwsError(FakeNlaServer.Complaint.self) { _ = try server.answer(logon) }
    }

    func testAChallengeTheNtlmClientRefusesEndsTheExchange() {
        let server = FakeNlaServer { $0.withheldFlags = .seal }
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try Self.run(server) }
        XCTAssertEqual(error?.isLogonFailure, false)
        XCTAssertTrue(error?.cause is NtlmError)
    }

    func testMessagesThatMakeNoSenseEndTheExchange() throws {
        var server = FakeNlaServer()

        // No token where the challenge should be.
        var client = try Self.newClient(server)
        _ = try client.start()
        SecurityAssert.throwsError(CredSspError.self) { _ = try client.next(TsRequest(version: 6).encode()) }
        SecurityAssert.misuse(.operation) { _ = try client.next(TsRequest(version: 6).encode()) }

        // Something that is no NTLM message.
        client = try Self.newClient(server)
        _ = try client.start()
        let error = SecurityAssert.throwsError(CredSspError.self) {
            _ = try client.next(TsRequest(version: 6, negoToken: [UInt8](repeating: 0, count: 80)).encode())
        }
        XCTAssertTrue(error?.cause is NtlmError)

        // Something that is no TSRequest, at either point where the client listens.
        client = try Self.newClient(server)
        _ = try client.start()
        SecurityAssert.throwsError(CredSspError.self) { _ = try client.next([0x16, 0x03, 0x01, 0x00, 0x05]) }

        server = FakeNlaServer()
        client = try Self.newClient(server)
        _ = try client.next(try server.answer(try client.start())!)
        let late = SecurityAssert.throwsError(CredSspError.self) { _ = try client.next([0x30, 0x03, 0x02, 0x01]) }
        XCTAssertEqual(late?.isLogonFailure, false)
    }

    // Both messages a server gets to send, with random damage, five thousand times each: the client goes on or stops
    // with a CredSspError. Anything else would be a hole a hostile server could reach.
    func testRandomDamageToTheServersMessagesNeverGetsPastTheClient() throws {
        for secondMessage in [false, true] {
            var random = SecurityTestRandom(20_261_116)
            var accepted = 0
            var refused = 0
            for _ in 0..<5_000 {
                let server = FakeNlaServer()
                let client = try Self.newClient(server)
                var message = try server.answer(try client.start())!
                if secondMessage {
                    message = try server.answer(try client.next(message)!)!
                }

                if random.next(5) == 0 {
                    message = Array(message[0..<random.next(message.count)])
                }

                var flips = random.next(1, 4)
                while flips > 0 && !message.isEmpty {
                    message[random.next(message.count)] = UInt8(random.next(256))
                    flips -= 1
                }

                do {
                    _ = try client.next(message)
                    accepted += 1
                } catch is CredSspError {
                    refused += 1
                } catch {
                    XCTFail("\(type(of: error)): \(error)")
                }
            }

            XCTAssertGreaterThan(refused, 1_000, "only \(refused) damaged messages were refused")
            XCTAssertTrue(secondMessage || accepted > 500, "only \(accepted) damaged challenges were still answered")
        }
    }

    func testRefusesMisuse() throws {
        let key = FakeNlaServer().publicKey
        SecurityAssert.misuse(.argument) { _ = try CredSspClient(user: "tester", domain: "", password: "secret", serverHost: "", serverPublicKey: key) }
        SecurityAssert.misuse(.argument) { _ = try CredSspClient(user: "tester", domain: "", password: "secret", serverHost: Self.host, serverPublicKey: []) }
        SecurityAssert.misuse(.argument) { _ = try CredSspClient(user: "", domain: "", password: "secret", serverHost: Self.host, serverPublicKey: key) }
        SecurityAssert.misuse(.argument) {
            _ = try CredSspClient(user: "tester", domain: "", password: "secret", serverHost: Self.host, serverPublicKey: key,
                                  options: CredSspClientOptions(clientNonce: [UInt8](repeating: 0, count: 16)))
        }

        let server = FakeNlaServer()
        let client = try Self.newClient(server)
        XCTAssertFalse(client.isComplete)
        XCTAssertEqual(client.serverVersion, 0)
        SecurityAssert.misuse(.operation) { _ = try client.next(TsRequest(version: 6).encode()) }

        let first = try client.start()
        SecurityAssert.misuse(.operation) { _ = try client.start() }
        let last = try client.next(try server.answer(try client.next(try server.answer(first)!)!)!)
        XCTAssertNotNil(last)
        XCTAssertTrue(client.isComplete)
        SecurityAssert.misuse(.operation) { _ = try client.next(TsRequest(version: 6).encode()) }
        SecurityAssert.misuse(.operation) { _ = try client.start() }
    }

    private static func newClient(_ server: FakeNlaServer, user: String = "tester", domain: String = "", password: String = "secret",
                                  options: CredSspClientOptions? = nil) throws -> CredSspClient {
        try CredSspClient(user: user, domain: domain, password: password, serverHost: host, serverPublicKey: server.publicKey, options: options)
    }

    // Lets client and server talk until the server has nothing more to say, and keeps what the client sent.
    private static func run(_ server: FakeNlaServer, user: String = "tester", domain: String = "", password: String = "secret",
                            options: CredSspClientOptions? = nil) throws -> (client: CredSspClient, sent: [TsRequest]) {
        let client = try newClient(server, user: user, domain: domain, password: password, options: options)
        var sent: [TsRequest] = []
        var message = try client.start()
        while true {
            sent.append(try TsRequest.decode(message))
            guard let answer = try server.answer(message) else {
                XCTAssertTrue(client.isComplete, "The server is done and the client is not.")
                return (client, sent)
            }

            XCTAssertFalse(client.isComplete, "The client is done and the server is not.")
            guard let next = try client.next(answer) else {
                throw FakeNlaServer.Complaint("The client has nothing to send.")
            }

            message = next
        }
    }

    private static func assertDelegated(_ server: FakeNlaServer, _ domain: String, _ user: String, _ password: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(server.delegatedCredentials?.domain, domain, file: file, line: line)
        XCTAssertEqual(server.delegatedCredentials?.user, user, file: file, line: line)
        XCTAssertEqual(server.delegatedCredentials?.password, password, file: file, line: line)
    }
}

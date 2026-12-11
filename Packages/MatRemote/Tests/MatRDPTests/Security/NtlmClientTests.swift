import MatRemoteCore
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/NtlmClientTests.cs.
// What NtlmClient does beyond the example of the specification: the messages a current server gets, the forms
// of a user name, sealing in both directions - and what happens when the server's challenge is not what it
// should be (NtlmChallengeTests).
final class NtlmClientTests: XCTestCase {
    private static let target = "TERMSRV/server.example"

    func testNegotiateMessage() throws {
        let client = try Self.newClient()

        // Signature, type 1, the flags (56, KEY_EXCH, 128, VERSION, EXTENDED_SESSIONSECURITY, ALWAYS_SIGN,
        // NTLM, SEAL, SIGN, REQUEST_TARGET, UNICODE), empty domain and workstation fields pointing behind
        // the header, and the version: Windows 10.0 build 26100, NTLM revision 15.
        XCTAssertEqual(
            SecurityHex.text(try client.createNegotiate()),
            "4e544c4d5353500001000000358208e2000000002800000000000000280000000a00f4650000000f")
    }

    func testAnswerToAServerThatSendsItsTime() throws {
        let server = FakeNlaServer()
        let client = try NtlmClient(user: "tester", domain: "CORP", password: "secret", workstation: "WORKSTATION", targetName: Self.target)

        // The fake server checks the proof of the password, and throws when the integrity code is wrong.
        let authenticate = try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))
        XCTAssertTrue(try server.authenticate(authenticate))

        XCTAssertEqual(server.authenticatedAs?.domain, "CORP")
        XCTAssertEqual(server.authenticatedAs?.user, "tester")
        XCTAssertEqual(server.clientWorkstation, "WORKSTATION")
        XCTAssertTrue(server.clientSentIntegrityCode)
        XCTAssertEqual(server.clientLmResponse, [UInt8](repeating: 0, count: 24))
        XCTAssertEqual(server.clientFlags, NtlmFlags(rawValue: 0xE288_8235))

        // The server's pairs come back in its order, then the client's own.
        XCTAssertEqual(
            server.clientAvPairs.map(\.id),
            [.netBiosDomainName, .netBiosComputerName, .dnsDomainName, .dnsComputerName, .timestamp, .flags, .channelBindings, .targetName])
        XCTAssertEqual(server.clientAvPair(.channelBindings), [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(server.clientAvPair(.targetName).map { String(utf16LE: $0) }, Self.target)
        XCTAssertEqual(server.clientAvPair(.flags), [2, 0, 0, 0])

        // The time in the response is the server's, not the client's clock.
        let serverTime = UInt64(FakeNlaServer.timeAsFileTime)
        XCTAssertEqual(Self.u64(server.clientAvPair(.timestamp)!, 0), serverTime)
        XCTAssertEqual(Self.u64(authenticate.securityField(20), 16 + 8), serverTime)

        // Version and integrity code sit between the fixed fields and the payload.
        XCTAssertEqual(SecurityHex.text(authenticate[64..<72]), "0a00f4650000000f")
        XCTAssertEqual(SecurityPrimitives.u32(authenticate, 32), 88)
        XCTAssertNotEqual(Array(authenticate[72..<88]), [UInt8](repeating: 0, count: 16))
    }

    func testAnswerToAServerThatSendsNoTime() throws {
        let server = FakeNlaServer { $0.sendsTime = false }
        // 2030-01-02 03:04:05 UTC.
        let now = Date(timeIntervalSince1970: 1_893_553_445)
        let client = try NtlmClient(user: "tester", domain: "", password: "secret", workstation: "WORKSTATION", targetName: Self.target,
                                    options: NtlmClientOptions(now: { now }))

        let authenticate = try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))
        XCTAssertTrue(try server.authenticate(authenticate))

        // No integrity code, so no field for it: the payload starts right behind the version. The LM
        // response is the real LMv2 one, and the time is the client's own.
        XCTAssertFalse(server.clientSentIntegrityCode)
        XCTAssertNil(server.clientAvPair(.flags))
        XCTAssertEqual(SecurityPrimitives.u32(authenticate, 32), 72)
        XCTAssertNotEqual(server.clientLmResponse, [UInt8](repeating: 0, count: 24))
        XCTAssertEqual(Self.u64(authenticate.securityField(20), 16 + 8), 135_380_270_450_000_000)

        // The session works all the same.
        XCTAssertEqual(try server.serverSession.decrypt(try client.encrypt(Array("there".utf8))), Array("there".utf8))
        XCTAssertEqual(try client.decrypt(try server.serverSession.encrypt(Array("back".utf8))), Array("back".utf8))
    }

    func testWithoutKeyExchangeTheSessionKeyIsTheOneFromThePassword() throws {
        let server = FakeNlaServer { $0.withheldFlags = .keyExchange }
        let client = try Self.newClient()

        let authenticate = try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))
        XCTAssertTrue(try server.authenticate(authenticate))

        // No encrypted session key in the message, the flag is gone, and both ends still agree on the keys.
        XCTAssertTrue(authenticate.securityField(52).isEmpty)
        XCTAssertFalse(server.clientFlags.contains(.keyExchange))
        XCTAssertEqual(try server.serverSession.decrypt(try client.encrypt(Array("there".utf8))), Array("there".utf8))
        XCTAssertEqual(try client.decrypt(try server.serverSession.encrypt(Array("back".utf8))), Array("back".utf8))
    }

    func testAWrongPasswordDoesNotGetPastTheServer() throws {
        let server = FakeNlaServer { $0.password = "another" }
        let client = try Self.newClient()
        XCTAssertFalse(try server.authenticate(try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))))
    }

    func testRandomValuesDifferFromRunToRun() throws {
        let server = FakeNlaServer()
        let probe = try Self.newClient()
        let challenge = try server.createChallenge(try probe.createNegotiate())

        func authenticate() throws -> [UInt8] {
            let client = try Self.newClient()
            _ = try client.createNegotiate()
            return try client.createAuthenticate(challenge)
        }

        let first = try authenticate()
        let second = try authenticate()

        // The client challenge (inside the NT response) and the encrypted session key.
        XCTAssertNotEqual(SecurityHex.text(first.securityField(20)[32..<40]), SecurityHex.text(second.securityField(20)[32..<40]))
        XCTAssertNotEqual(SecurityHex.text(first.securityField(52)), SecurityHex.text(second.securityField(52)))
    }

    func testMessagesAreSealedInOrderInBothDirections() throws {
        let (client, server) = try Self.session()
        for i in 0..<5 {
            let fromClient = Array("client \(i)".utf8)
            let fromServer = Array("server \(i)".utf8)
            let sealedByClient = try client.encrypt(fromClient)
            let sealedByServer = try server.encrypt(fromServer)

            // 16 bytes of signature: version 1, the checksum, the sequence number of this direction.
            XCTAssertEqual(sealedByClient.count, 16 + fromClient.count)
            XCTAssertEqual(SecurityPrimitives.u32(sealedByClient, 0), 1)
            XCTAssertEqual(SecurityPrimitives.u32(sealedByClient, 12), UInt32(i))
            XCTAssertEqual(SecurityPrimitives.u32(sealedByServer, 12), UInt32(i))
            XCTAssertEqual(try server.decrypt(sealedByClient), fromClient)
            XCTAssertEqual(try client.decrypt(sealedByServer), fromServer)
        }
    }

    func testATamperedMessageIsRefused() throws {
        for position in [0, 5, 12, 16, 20] {
            let (client, server) = try Self.session()
            var message = try server.encrypt(Array("the server's public key".utf8))
            message[position] ^= 0x01
            SecurityAssert.throwsError(NtlmError.self) { _ = try client.decrypt(message) }
        }
    }

    func testAMessageOfTheWrongDirectionOrOutOfOrderIsRefused() throws {
        var (client, server) = try Self.session()
        // What the client sealed itself must not pass as the server's.
        let echo = try client.encrypt(Array("echo".utf8))
        SecurityAssert.throwsError(NtlmError.self) { _ = try client.decrypt(echo) }

        (client, server) = try Self.session()
        _ = try server.encrypt(Array("first".utf8))
        let second = try server.encrypt(Array("second".utf8))
        SecurityAssert.throwsError(NtlmError.self) { _ = try client.decrypt(second) }

        (client, _) = try Self.session()
        SecurityAssert.throwsError(NtlmError.self) { _ = try client.decrypt([UInt8](repeating: 0, count: 15)) }
    }

    func testUserNameForms() throws {
        let cases: [(String, String?, String, String)] = [
            ("tester", "", "tester", ""),
            ("tester", "CORP", "tester", "CORP"),
            (#"CORP\tester"#, "", "tester", "CORP"),
            (#"CORP\tester"#, nil, "tester", "CORP"),
            (#".\tester"#, "", "tester", "."),
            ("tester@corp.example", "", "tester@corp.example", ""),
            (#"AzureAD\tester@corp.example"#, "", "tester@corp.example", "AzureAD"),
            // A domain given separately wins, and the name stays as it was typed.
            (#"OTHER\tester"#, "CORP", #"OTHER\tester"#, "CORP"),
            ("tester@corp.example", "CORP", "tester@corp.example", "CORP"),
            (#"\tester"#, "", #"\tester"#, ""),
        ]
        for (user, domain, expectedUser, expectedDomain) in cases {
            let split = NtlmClient.splitUserName(user, domain)
            XCTAssertEqual(split.user, expectedUser, user)
            XCTAssertEqual(split.domain, expectedDomain, user)

            let client = try NtlmClient(user: user, domain: domain, password: "secret", workstation: "WORKSTATION", targetName: Self.target)
            XCTAssertEqual(client.user, expectedUser, user)
            XCTAssertEqual(client.domain, expectedDomain, user)
        }
    }

    func testTheNamesInTheMessageAreTheOnesTheKeyWasMadeFrom() throws {
        // The server computes the key from the names it reads in the message. A principal name goes in whole,
        // with no domain at all.
        let server = FakeNlaServer { $0.user = "tester@corp.example" }
        let client = try NtlmClient(user: "tester@corp.example", domain: "", password: "secret", workstation: "WORKSTATION", targetName: Self.target)
        let authenticate = try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))

        XCTAssertTrue(try server.authenticate(authenticate))
        XCTAssertEqual(server.authenticatedAs?.domain, "")
        XCTAssertEqual(server.authenticatedAs?.user, "tester@corp.example")
        XCTAssertTrue(authenticate.securityField(28).isEmpty)
    }

    func testTheResponseKeyFoldsTheUserToUpperCaseButNotTheDomain() {
        let key = NtlmClient.ntOwfV2("secret", "tester", "Corp")
        XCTAssertEqual(key, NtlmClient.ntOwfV2("secret", "TESTER", "Corp"))
        XCTAssertEqual(key, NtlmClient.ntOwfV2("secret", "TeStEr", "Corp"))
        XCTAssertNotEqual(key, NtlmClient.ntOwfV2("secret", "tester", "CORP"))
        XCTAssertNotEqual(key, NtlmClient.ntOwfV2("Secret", "tester", "Corp"))

        // Beyond ASCII too.
        XCTAssertEqual(NtlmClient.ntOwfV2("secret", "JÜRGEN", ""), NtlmClient.ntOwfV2("secret", "jürgen", ""))

        // Spelled out once: HMAC-MD5 with the MD4 of the password over the upper-cased user and the domain.
        let expected = SecurityPrimitives.hmacMD5(key: Md4.hashData("secret".utf16LE), "TESTERCorp".utf16LE)
        XCTAssertEqual(key, expected)
    }

    // Not in the C#: ToUpperInvariant folds one character to one character, so "ß" stays (Swift's uppercased() would make it "SS").
    func testTheUpperCaseIsTheSimpleOneOfDotNet() {
        XCTAssertEqual(SecurityPrimitives.upperInvariant("straße"), "STRAßE")
        XCTAssertEqual(SecurityPrimitives.upperInvariant("jürgen"), "JÜRGEN")
        // Where the full mapping has several characters, the simple one is the titlecase letter or the character itself.
        XCTAssertEqual(SecurityPrimitives.upperInvariant("\u{1F80}\u{1FB3}"), "\u{1F88}\u{1FBC}")
        XCTAssertEqual(SecurityPrimitives.upperInvariant("\u{0149}\u{FB00}\u{0390}"), "\u{0149}\u{FB00}\u{0390}")
        XCTAssertEqual(SecurityPrimitives.upperInvariant("\u{01C6}\u{01C5}"), "\u{01C4}\u{01C4}")
        // .NET's invariant upper case keeps the dotless i (Windows' table), and maps the dotted one as usual.
        XCTAssertEqual(SecurityPrimitives.upperInvariant("\u{0131}i"), "\u{0131}I")
    }

    // The hashes winpr-hash writes into the SAM file of nla-server/Dockerfile are MD4 over the UTF-16
    // password: a second implementation (FreeRDP's, on top of OpenSSL) that agrees with Md4, umlauts and
    // euro sign included.
    func testPasswordHashesMatchTheSamFileOfTheTestServer() {
        XCTAssertEqual(SecurityHex.text(Md4.hashData("Matgate-NLA-2026".utf16LE)), "c2be9453a7197203c9d0457324321b33")
        XCTAssertEqual(SecurityHex.text(Md4.hashData("Grüße-€-2026".utf16LE)), "45972d32e210c68efec62c2da76e5d63")
    }

    func testRefusesMisuse() throws {
        SecurityAssert.misuse(.argument) { _ = try NtlmClient(user: "", domain: "", password: "secret", workstation: "W", targetName: Self.target) }
        SecurityAssert.misuse(.argument) { _ = try NtlmClient(user: #"CORP\"#, domain: "", password: "secret", workstation: "W", targetName: Self.target) }
        SecurityAssert.misuse(.argument) {
            _ = try NtlmClient(user: String(repeating: "u", count: 1025), domain: "", password: "secret", workstation: "W", targetName: Self.target)
        }
        SecurityAssert.misuse(.argument) {
            _ = try NtlmClient(user: "tester", domain: "", password: "secret", workstation: "W", targetName: Self.target,
                               options: NtlmClientOptions(clientChallenge: [UInt8](repeating: 0, count: 7)))
        }
        SecurityAssert.misuse(.argument) {
            _ = try NtlmClient(user: "tester", domain: "", password: "secret", workstation: "W", targetName: Self.target,
                               options: NtlmClientOptions(exportedSessionKey: [UInt8](repeating: 0, count: 8)))
        }

        let server = FakeNlaServer()
        let client = try Self.newClient()
        SecurityAssert.misuse(.operation) { _ = try client.createAuthenticate([UInt8](repeating: 0, count: 64)) }
        SecurityAssert.misuse(.operation) { _ = try client.encrypt(Array("x".utf8)) }
        XCTAssertFalse(client.hasSession)

        let challenge = try server.createChallenge(try client.createNegotiate())
        SecurityAssert.misuse(.operation) { _ = try client.createNegotiate() }
        _ = try client.createAuthenticate(challenge)
        XCTAssertTrue(client.hasSession)
        SecurityAssert.misuse(.operation) { _ = try client.createAuthenticate(challenge) }

        client.dispose()
        SecurityAssert.misuse(.disposed) { _ = try client.encrypt(Array("x".utf8)) }
        client.dispose()
    }

    private static func newClient() throws -> NtlmClient {
        try NtlmClient(user: "tester", domain: "", password: "secret", workstation: "WORKSTATION", targetName: target)
    }

    // A client that has completed the handshake with the fake server, and the server's end of the session.
    private static func session() throws -> (client: NtlmClient, server: NtlmSession) {
        let server = FakeNlaServer()
        let client = try newClient()
        XCTAssertTrue(try server.authenticate(try client.createAuthenticate(try server.createChallenge(try client.createNegotiate()))))
        return (client, try server.serverSession)
    }

    private static func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        UInt64(SecurityPrimitives.u32(bytes, at)) | UInt64(SecurityPrimitives.u32(bytes, at + 4)) << 32
    }
}

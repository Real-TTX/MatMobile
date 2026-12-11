import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/NtlmSpecificationTests.cs.
// The example of MS-NLMP 4.2.4 ("NTLMv2 Authentication") with the common values of 4.2.1, byte for byte as
// the specification prints it. Every value in here is copied from there, none is computed by this code.
final class NtlmSpecificationTests: XCTestCase {
    // 4.2.1 Common Values.
    private static let user = "User"
    private static let userDom = "Domain"
    private static let passwd = "Password"
    private static let workstationName = "COMPUTER"
    private static let randomSessionKey = SecurityHex.bytes("55 55 55 55 55 55 55 55 55 55 55 55 55 55 55 55")
    private static let clientChallenge = SecurityHex.bytes("aa aa aa aa aa aa aa aa")
    private static let serverChallenge = SecurityHex.bytes("01 23 45 67 89 ab cd ef")

    // 4.2.4.1.1 NTOWFv2() and LMOWFv2().
    private static let responseKey = SecurityHex.bytes("0c 86 8a 40 3b fd 7a 93 a3 00 1e f2 2e f0 2e 3f")

    // 4.2.4.1.2 Session Base Key.
    private static let sessionBaseKey = SecurityHex.bytes("8d e4 0c ca db c1 4a 82 f1 5c b0 ad 0d e9 5c a3")

    // 4.2.4.1.3 temp.
    private static let temp = SecurityHex.bytes("""
        01 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        aa aa aa aa aa aa aa aa 00 00 00 00
        02 00 0c 00 44 00 6f 00 6d 00 61 00 69 00 6e 00
        01 00 0c 00 53 00 65 00 72 00 76 00 65 00 72 00
        00 00 00 00 00 00 00 00
        """)

    // 4.2.4.2.1 LMv2 Response.
    private static let lmV2Response = SecurityHex.bytes("86 c3 50 97 ac 9c ec 10 25 54 76 4a 57 cc cc 19 aa aa aa aa aa aa aa aa")

    // 4.2.4.2.2 NTLMv2 Response (the NTProofStr).
    private static let ntProof = SecurityHex.bytes("68 cd 0a b8 51 e5 1c 96 aa bc 92 7b eb ef 6a 1c")

    // 4.2.4.2.3 Encrypted Session Key.
    private static let encryptedSessionKey = SecurityHex.bytes("c5 da d2 54 4f c9 79 90 94 ce 1c e9 0b c9 d0 3e")

    // 4.2.4.3 Messages: the CHALLENGE_MESSAGE.
    private static let challengeMessage = SecurityHex.bytes("""
        4e 54 4c 4d 53 53 50 00 02 00 00 00 0c 00 0c 00
        38 00 00 00 33 82 8a e2 01 23 45 67 89 ab cd ef
        00 00 00 00 00 00 00 00 24 00 24 00 44 00 00 00
        06 00 70 17 00 00 00 0f 53 00 65 00 72 00 76 00
        65 00 72 00 02 00 0c 00 44 00 6f 00 6d 00 61 00
        69 00 6e 00 01 00 0c 00 53 00 65 00 72 00 76 00
        65 00 72 00 00 00 00 00
        """)

    // 4.2.4.3 Messages: the AUTHENTICATE_MESSAGE.
    private static let authenticateMessage = SecurityHex.bytes("""
        4e 54 4c 4d 53 53 50 00 03 00 00 00 18 00 18 00
        6c 00 00 00 54 00 54 00 84 00 00 00 0c 00 0c 00
        48 00 00 00 08 00 08 00 54 00 00 00 10 00 10 00
        5c 00 00 00 10 00 10 00 d8 00 00 00 35 82 88 e2
        05 01 28 0a 00 00 00 0f 44 00 6f 00 6d 00 61 00
        69 00 6e 00 55 00 73 00 65 00 72 00 43 00 4f 00
        4d 00 50 00 55 00 54 00 45 00 52 00 86 c3 50 97
        ac 9c ec 10 25 54 76 4a 57 cc cc 19 aa aa aa aa
        aa aa aa aa 68 cd 0a b8 51 e5 1c 96 aa bc 92 7b
        eb ef 6a 1c 01 01 00 00 00 00 00 00 00 00 00 00
        00 00 00 00 aa aa aa aa aa aa aa aa 00 00 00 00
        02 00 0c 00 44 00 6f 00 6d 00 61 00 69 00 6e 00
        01 00 0c 00 53 00 65 00 72 00 76 00 65 00 72 00
        00 00 00 00 00 00 00 00 c5 da d2 54 4f c9 79 90
        94 ce 1c e9 0b c9 d0 3e
        """)

    // 4.2.4.4 GSS_WrapEx Examples.
    private static let plaintext = SecurityHex.bytes("50 00 6c 00 61 00 69 00 6e 00 74 00 65 00 78 00 74 00")
    private static let sealKey = SecurityHex.bytes("59 f6 00 97 3c c4 96 0a 25 48 0a 7c 19 6e 4c 58")
    private static let signKey = SecurityHex.bytes("47 88 dc 86 1b 47 82 f3 5d 43 fd 98 fe 1a 2d 39")
    private static let sealedData = SecurityHex.bytes("54 e5 01 65 bf 19 36 dc 99 60 20 c1 81 1b 0f 06 fb 5f")
    private static let plainChecksum = SecurityHex.bytes("70 35 28 51 f2 56 43 09")
    private static let signature = SecurityHex.bytes("01 00 00 00 7f b3 8e c5 c5 5d 49 76 00 00 00 00")

    // The flags of the AUTHENTICATE_MESSAGE above (35 82 88 e2), which are the negotiated ones.
    private static let negotiatedFlags = NtlmFlags(rawValue: 0xE288_8235)

    func testNtOwfV2() {
        XCTAssertEqual(NtlmClient.ntOwfV2(Self.passwd, Self.user, Self.userDom), Self.responseKey)
    }

    func testTempIsWhatTheResponseCarriesBehindTheProof() {
        // The specification's "temp" is in the message it prints, right behind the 16 bytes of the proof.
        XCTAssertEqual(Array(Self.authenticateMessage[(0x84 + 16)..<(0x84 + 0x54)]), Self.temp)
    }

    func testNtProofStr() {
        XCTAssertEqual(NtlmClient.ntProof(Self.responseKey, Self.serverChallenge, Self.temp), Self.ntProof)
    }

    func testSessionBaseKeyFromTheProof() {
        XCTAssertEqual(NtlmClient.sessionBaseKey(Self.responseKey, Self.ntProof), Self.sessionBaseKey)
    }

    func testLmV2ResponseFromBothChallenges() {
        XCTAssertEqual(NtlmClient.lmV2Response(Self.responseKey, Self.serverChallenge, Self.clientChallenge), Self.lmV2Response)
    }

    func testEncryptedSessionKeyIsTheRandomKeyUnderTheSessionBaseKey() throws {
        let cipher = try Rc4(key: Self.sessionBaseKey)
        XCTAssertEqual(try cipher.process(Self.randomSessionKey), Self.encryptedSessionKey)
    }

    func testAuthenticateMessageByteForByte() throws {
        let client = try Self.specificationClient()
        _ = try client.createNegotiate()
        let message = try client.createAuthenticate(Self.challengeMessage)
        XCTAssertEqual(SecurityHex.text(message), SecurityHex.text(Self.authenticateMessage))
    }

    func testSealKeyAndSignKey() {
        XCTAssertEqual(NtlmSession.deriveKey(Self.randomSessionKey, "session key to client-to-server sealing key magic constant"), Self.sealKey)
        XCTAssertEqual(NtlmSession.deriveKey(Self.randomSessionKey, "session key to client-to-server signing key magic constant"), Self.signKey)
    }

    func testGssWrapExOfTheClientAfterTheHandshake() throws {
        let client = try Self.specificationClient()
        _ = try client.createNegotiate()
        _ = try client.createAuthenticate(Self.challengeMessage)

        // EncryptMessage puts the signature in front of the sealed data.
        XCTAssertEqual(SecurityHex.text(try client.encrypt(Self.plaintext)), SecurityHex.text(Self.signature + Self.sealedData))
    }

    func testGssWrapExFromTheSessionKeyAlone() throws {
        let session = try NtlmSession(exportedSessionKey: Self.randomSessionKey, negotiated: Self.negotiatedFlags)
        XCTAssertEqual(SecurityHex.text(try session.encrypt(Self.plaintext)), SecurityHex.text(Self.signature + Self.sealedData))
    }

    // The specification also prints the checksum before RC4 goes over it. That is the whole signature when no
    // key exchange was negotiated (MS-NLMP 3.4.4.2), and the sealed data is the same either way.
    func testChecksumStaysPlainWithoutKeyExchange() throws {
        let session = try NtlmSession(exportedSessionKey: Self.randomSessionKey, negotiated: Self.negotiatedFlags.subtracting(.keyExchange))
        let expected: [UInt8] = [1, 0, 0, 0] + Self.plainChecksum + [0, 0, 0, 0] + Self.sealedData
        XCTAssertEqual(SecurityHex.text(try session.encrypt(Self.plaintext)), SecurityHex.text(expected))
    }

    func testTheServerSideOfTheSessionUnwrapsTheExample() throws {
        let server = try NtlmSession(exportedSessionKey: Self.randomSessionKey, negotiated: Self.negotiatedFlags, asServer: true)
        XCTAssertEqual(try server.decrypt(Self.signature + Self.sealedData), Self.plaintext)
    }

    // The client of the example: Windows XP (5.1.2600), which knew neither channel bindings nor the target
    // name, talking to a server that sends no time - so the client's own clock, set to zero, goes in.
    private static func specificationClient() throws -> NtlmClient {
        try NtlmClient(user: user, domain: userDom, password: passwd, workstation: workstationName, targetName: "TERMSRV/Server", options: NtlmClientOptions(
            clientChallenge: clientChallenge,
            exportedSessionKey: randomSessionKey,
            now: { Date(timeIntervalSince1970: -11_644_473_600) },
            operatingSystemVersion: (5, 1, 2600),
            extendedProtection: false))
    }

    func testTheValuesOfTheExampleAreWhatTheyClaimToBe() {
        // Guards the transcription itself: the strings of 4.2.1 as the specification spells them in UTF-16.
        XCTAssertEqual(SecurityHex.bytes("55 00 73 00 65 00 72 00"), Self.user.utf16LE)
        XCTAssertEqual(SecurityHex.bytes("44 00 6f 00 6d 00 61 00 69 00 6e 00"), Self.userDom.utf16LE)
        XCTAssertEqual(SecurityHex.bytes("50 00 61 00 73 00 73 00 77 00 6f 00 72 00 64 00"), Self.passwd.utf16LE)
        XCTAssertEqual(SecurityHex.bytes("43 00 4f 00 4d 00 50 00 55 00 54 00 45 00 52 00"), Self.workstationName.utf16LE)
        XCTAssertEqual(Self.plaintext, "Plaintext".utf16LE)
        XCTAssertEqual(SecurityHex.bytes("33 82 8a e2"), Array(Self.challengeMessage[20..<24]))
    }
}

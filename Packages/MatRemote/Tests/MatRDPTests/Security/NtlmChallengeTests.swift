import MatRemoteCore
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/NtlmChallengeTests.cs.
// The CHALLENGE message is the first thing a server - any server, also a hostile one - gets to say. Whatever
// it contains, the client either answers it or stops with an NtlmError; it never trips over an offset.
final class NtlmChallengeTests: XCTestCase {
    private static let granted: NtlmFlags = [
        .key56, .keyExchange, .key128, .version, .targetInfo, .extendedSessionSecurity, .targetTypeServer, .alwaysSign, .ntlm,
        .seal, .sign, .requestTarget, .unicode,
    ]

    func testAWellFormedChallengeIsAnswered() throws {
        XCTAssertFalse(try Self.answer(Self.challenge(Self.granted, Self.standardPairs())).isEmpty)
    }

    func testEveryTruncationIsRefusedCleanly() {
        let challenge = Self.challenge(Self.granted, Self.standardPairs())
        for length in 0..<challenge.count {
            SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Array(challenge[0..<length])) }
        }
    }

    func testSomethingThatIsNotAChallengeIsRefused() {
        for (signature, type) in [("4e544c4d53535000", UInt32(1)), ("4e544c4d53535000", 3), ("4e544c4d53535001", 2), ("4e544c4d20202000", 2)] {
            var challenge = Self.challenge(Self.granted, Self.standardPairs())
            challenge.replaceSubrange(0..<8, with: SecurityHex.bytes(signature))
            SecurityPrimitives.putU32(&challenge, 8, type)
            SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(challenge) }
        }
    }

    func testTargetInformationOutsideTheMessageIsRefused() {
        let offsets: [UInt32] = [
            0,            // into the signature
            47,           // into the header
            1_000,        // behind the end
            0x7FFF_FFFF,
            0x8000_0000,  // negative, were it read as a signed number
            0xFFFF_FFFF,
        ]
        for offset in offsets {
            var challenge = Self.challenge(Self.granted, Self.standardPairs())
            SecurityPrimitives.putU32(&challenge, 44, offset)
            SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(challenge) }
        }
    }

    func testTargetInformationLongerThanTheMessageIsRefused() {
        var challenge = Self.challenge(Self.granted, Self.standardPairs())
        SecurityPrimitives.putU16(&challenge, 40, 0xFFFF)
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(challenge) }

        // One byte too many is as wrong as sixty thousand.
        let pairs = Self.standardPairs()
        challenge = Self.challenge(Self.granted, pairs)
        SecurityPrimitives.putU16(&challenge, 40, UInt16(pairs.count + 1))
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(challenge) }
    }

    func testAnAvPairThatRunsPastTheEndIsRefused() {
        // The last pair claims 0x200 bytes where there are four.
        let pairs = Self.pairs((.netBiosDomainName, Self.name("DOMAIN")), (.netBiosComputerName, Self.name("SERVER")))
        let broken = Array(pairs.dropLast(4)) + [0x03, 0x00, 0x00, 0x02, 1, 2, 3, 4]
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, broken)) }

        // Fewer than four bytes left cannot be a pair at all.
        let stray = Array(pairs.dropLast(4)) + [0x03, 0x00, 0x00]
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, stray)) }
    }

    func testAListWithoutItsTerminatorIsStillAnswered() throws {
        // Careless, but nothing is out of bounds: the pairs simply end where the field ends.
        let authenticate = try Self.answer(Self.challenge(Self.granted, Array(Self.standardPairs().dropLast(4))))

        // The response carries a proper list all the same: all five pairs of the server, the client's three,
        // and behind them the terminator and the four zero bytes that close the structure.
        XCTAssertEqual(Self.pairsOf(authenticate).count, 8)
        XCTAssertEqual(Array(authenticate.securityField(20).suffix(8)), [UInt8](repeating: 0, count: 8))
    }

    func testAServerThatWithholdsWhatTheSessionNeedsIsRefused() {
        for withheld: NtlmFlags in [.unicode, .extendedSessionSecurity, .key128, .seal, .sign] {
            let error = SecurityAssert.throwsError(NtlmError.self) {
                _ = try Self.answer(Self.challenge(Self.granted.subtracting(withheld), Self.standardPairs()))
            }
            XCTAssertTrue(error?.message.contains(withheld.description) ?? false, "\(withheld): \(String(describing: error))")
        }
    }

    func testWhatTheSessionDoesNotDependOnMayBeMissing() throws {
        for withheld: NtlmFlags in [.key56, .alwaysSign, .ntlm, .version, .requestTarget, .targetTypeServer] {
            XCTAssertFalse(try Self.answer(Self.challenge(Self.granted.subtracting(withheld), Self.standardPairs())).isEmpty, "\(withheld)")
        }
    }

    func testAChallengeThatDoesNotNameItsServerIsRefused() {
        let time: (NtlmAvId, [UInt8]) = (.timestamp, [UInt8](repeating: 0, count: 8))
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, Self.pairs((.netBiosComputerName, Self.name("SERVER")), time))) }
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, Self.pairs((.netBiosDomainName, Self.name("DOMAIN")), time))) }
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, Self.pairs())) }

        // Without the flag the target information does not count, whatever the fields say.
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted.subtracting(.targetInfo), Self.standardPairs())) }
    }

    func testAMalformedTimeOrFlagsValueIsRefused() {
        // A time has eight bytes and the flags have four.
        for (timeLength, flagsLength) in [(4, 4), (9, 4), (8, 2), (8, 8)] {
            let pairs = Self.pairs(
                (.netBiosDomainName, Self.name("DOMAIN")),
                (.netBiosComputerName, Self.name("SERVER")),
                (.timestamp, [UInt8](repeating: 0, count: timeLength)),
                (.flags, [UInt8](repeating: 0, count: flagsLength)))
            SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, pairs)) }
        }
    }

    func testMoreTargetInformationThanAResponseCanHoldIsRefused() {
        // A response has a 16-bit length; sixty thousand bytes of pairs plus the client's own do not fit.
        let pairs = Self.pairs(
            (.netBiosDomainName, Self.name("DOMAIN")),
            (.netBiosComputerName, Self.name("SERVER")),
            (.dnsTreeName, [UInt8](repeating: 0, count: 60_000)),
            (.dnsDomainName, [UInt8](repeating: 0, count: 5_400)))
        SecurityAssert.throwsError(NtlmError.self) { _ = try Self.answer(Self.challenge(Self.granted, pairs)) }
    }

    func testTheServersFlagsPairIsKeptAndGetsTheIntegrityBit() throws {
        // 0x1 says the account is constrained; the client adds 0x2 for its integrity code to the same pair.
        let pairs = Self.pairs(
            (.netBiosDomainName, Self.name("DOMAIN")),
            (.netBiosComputerName, Self.name("SERVER")),
            (.flags, [1, 0, 0, 0]),
            (.timestamp, [UInt8](repeating: 0, count: 8)))
        let sent = Self.pairsOf(try Self.answer(Self.challenge(Self.granted, pairs)))

        XCTAssertEqual(sent.map(\.id), [.netBiosDomainName, .netBiosComputerName, .flags, .timestamp, .channelBindings, .targetName])
        XCTAssertEqual(sent.first { $0.id == .flags }?.value, [3, 0, 0, 0])
    }

    func testChannelBindingsAndTargetNameAreTheClientsToSay() throws {
        // A server has no business sending these two; if it does, only the client's own go back.
        let pairs = Self.pairs(
            (.netBiosDomainName, Self.name("DOMAIN")),
            (.netBiosComputerName, Self.name("SERVER")),
            (.targetName, Self.name("cifs/elsewhere")),
            (.channelBindings, [UInt8](repeating: 0xEE, count: 16)),
            (.timestamp, [UInt8](repeating: 0, count: 8)))
        let sent = Self.pairsOf(try Self.answer(Self.challenge(Self.granted, pairs)))

        XCTAssertEqual(sent.filter { $0.id == .targetName }.map { String(utf16LE: $0.value) }, ["TERMSRV/server.example"])
        XCTAssertEqual(sent.filter { $0.id == .channelBindings }.map(\.value), [[UInt8](repeating: 0, count: 16)])
    }

    // Twenty thousand challenges with random damage: bytes flipped, cut short, grown. The client answers or
    // refuses with its own error; anything else - an index out of range above all, which would crash - fails the test.
    func testRandomDamageNeverGetsPastTheChecks() {
        var random = SecurityTestRandom(20_261_116)
        let valid = Self.challenge(Self.granted, Self.standardPairs())
        var answered = 0
        var refused = 0
        for _ in 0..<20_000 {
            var damaged = valid
            switch random.next(4) {
            case 0:
                damaged = Array(damaged[0..<random.next(damaged.count)])
            case 1:
                damaged += [UInt8](repeating: 0, count: random.next(1, 64))
            default:
                break
            }

            var flips = random.next(1, 6)
            while flips > 0 && !damaged.isEmpty {
                damaged[random.next(damaged.count)] = UInt8(random.next(256))
                flips -= 1
            }

            do {
                _ = try Self.answer(damaged)
                answered += 1
            } catch is NtlmError {
                refused += 1
            } catch {
                XCTFail("\(type(of: error)): \(error)")
            }
        }

        // Both must have happened, or the damage was not the kind that tests anything.
        XCTAssertGreaterThan(answered, 500, "only \(answered) damaged challenges were answered")
        XCTAssertGreaterThan(refused, 5_000, "only \(refused) damaged challenges were refused")
    }

    private static func newClient() throws -> NtlmClient {
        try NtlmClient(user: "tester", domain: "", password: "secret", workstation: "WORKSTATION", targetName: "TERMSRV/server.example")
    }

    private static func answer(_ challenge: [UInt8]) throws -> [UInt8] {
        let client = try newClient()
        _ = try client.createNegotiate()
        return try client.createAuthenticate(challenge)
    }

    // What a Windows server sends: its names and its time.
    private static func standardPairs() -> [UInt8] {
        pairs(
            (.netBiosDomainName, name("DOMAIN")),
            (.netBiosComputerName, name("SERVER")),
            (.dnsDomainName, name("domain.example")),
            (.dnsComputerName, name("server.domain.example")),
            (.timestamp, SecurityHex.bytes("0090d336b734c301")))
    }

    private static func name(_ name: String) -> [UInt8] { name.utf16LE }

    // AV pairs with their terminator.
    private static func pairs(_ pairs: (NtlmAvId, [UInt8])...) -> [UInt8] {
        var stream: [UInt8] = []
        for (id, value) in pairs {
            stream += [UInt8(id.rawValue & 0xFF), UInt8(id.rawValue >> 8), UInt8(value.count & 0xFF), UInt8(value.count >> 8)]
            stream += value
        }

        stream += [0, 0, 0, 0]
        return stream
    }

    // A CHALLENGE_MESSAGE as in MS-NLMP 2.2.1.2: header, version, target name, target information.
    private static func challenge(_ flags: NtlmFlags, _ targetInfo: [UInt8]) -> [UInt8] {
        let targetName = name("SERVER")
        var message = [UInt8](repeating: 0, count: 56 + targetName.count + targetInfo.count)
        message.replaceSubrange(0..<8, with: Array("NTLMSSP\0".utf8))
        SecurityPrimitives.putU32(&message, 8, 2)
        SecurityPrimitives.putU16(&message, 12, UInt16(targetName.count))
        SecurityPrimitives.putU16(&message, 14, UInt16(targetName.count))
        SecurityPrimitives.putU32(&message, 16, 56)
        SecurityPrimitives.putU32(&message, 20, flags.rawValue)
        message.replaceSubrange(24..<32, with: SecurityHex.bytes("0123456789abcdef"))
        SecurityPrimitives.putU16(&message, 40, UInt16(truncatingIfNeeded: targetInfo.count))
        SecurityPrimitives.putU16(&message, 42, UInt16(truncatingIfNeeded: targetInfo.count))
        SecurityPrimitives.putU32(&message, 44, UInt32(56 + targetName.count))
        message.replaceSubrange(48..<56, with: SecurityHex.bytes("0a00f4650000000f"))
        message.replaceSubrange(56..<(56 + targetName.count), with: targetName)
        message.replaceSubrange((56 + targetName.count)..., with: targetInfo)
        return message
    }

    // The AV pairs inside the NT response of an AUTHENTICATE message, without the terminator.
    static func pairsOf(_ authenticate: [UInt8]) -> [(id: NtlmAvId, value: [UInt8])] {
        var result: [(id: NtlmAvId, value: [UInt8])] = []
        let rest = Array(authenticate.securityField(20)[(16 + 28)...])
        var position = 0
        while true {
            let id = NtlmAvId(rawValue: SecurityPrimitives.u16(rest, position))
            let length = Int(SecurityPrimitives.u16(rest, position + 2))
            if id == .endOfList {
                return result
            }

            result.append((id, Array(rest[(position + 4)..<(position + 4 + length)])))
            position += 4 + length
        }
    }
}

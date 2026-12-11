import MatRemoteCore
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/TsRequestTests.cs.
// TSRequest on the wire (MS-CSSP 2.2.1): what the client writes, what it reads - also when an encoder on the
// other side is less strict than DER - and what it makes of bytes that are no TSRequest at all.
final class TsRequestTests: XCTestCase {
    private static func hex(_ text: String) -> [UInt8] { SecurityHex.bytes(text) }

    func testEncodesTheFirstMessageAsDer() {
        let encoded = TsRequest(version: 6, negoToken: [1, 2, 3]).encode()

        // SEQUENCE { [0] INTEGER 6, [1] SEQUENCE OF SEQUENCE { [0] OCTET STRING 01 02 03 } }
        XCTAssertEqual(SecurityHex.text(encoded), "3012 a003 020106 a10b 3009 3007 a005 0403 010203".replacingOccurrences(of: " ", with: ""))
    }

    func testEncodesEveryFieldInItsPlace() {
        let encoded = TsRequest(version: 6, negoToken: [0x11], authInfo: [0x22], pubKeyAuth: [0x33], errorCode: 0xC000_006D, clientNonce: [0x55]).encode()

        // The status is written the way servers write it: as the signed 32-bit number it is, four bytes.
        XCTAssertEqual(
            SecurityHex.text(encoded),
            "3027 a003 020106 a109 3007 3005 a003 0401 11 a203 0401 22 a303 0401 33 a406 0204 c000006d a503 0401 55".replacingOccurrences(of: " ", with: ""))
    }

    func testRoundTrips() throws {
        var random = SecurityTestRandom(1)
        for size in [0, 1, 127, 128, 255, 256, 1000, 20_000] {
            let token = random.bytes(size)
            let authInfo = random.bytes(size + 3)
            let pubKeyAuth = random.bytes(size + 7)
            let nonce = random.bytes(32)

            let original = TsRequest(version: 6, negoToken: token, authInfo: authInfo, pubKeyAuth: pubKeyAuth, errorCode: 0xC000_0234, clientNonce: nonce)
            let encoded = original.encode()
            let decoded = try TsRequest.decode(encoded)

            XCTAssertEqual(decoded.version, 6)
            XCTAssertEqual(decoded.negoToken, token)
            XCTAssertEqual(decoded.authInfo, authInfo)
            XCTAssertEqual(decoded.pubKeyAuth, pubKeyAuth)
            XCTAssertEqual(decoded.errorCode, 0xC000_0234)
            XCTAssertEqual(decoded.clientNonce, nonce)
            XCTAssertEqual(try TsRequest.messageLength(encoded), encoded.count)
        }
    }

    func testAbsentFieldsStayAbsent() throws {
        let decoded = try TsRequest.decode(TsRequest(version: 3).encode())
        XCTAssertEqual(decoded.version, 3)
        XCTAssertNil(decoded.negoToken)
        XCTAssertNil(decoded.authInfo)
        XCTAssertNil(decoded.pubKeyAuth)
        XCTAssertNil(decoded.errorCode)
        XCTAssertNil(decoded.clientNonce)
        XCTAssertEqual(SecurityHex.text(TsRequest(version: 3).encode()), "3005a003020103")
    }

    // Hand-made encodings with lengths in the long form, also where the short form would have done. DER
    // forbids that, BER allows it, and a client that is picky here only loses servers.
    func testReadsLongFormLengths() throws {
        for hex in [
            "30 81 05 a0 03 02 01 06",                // the message
            "30 82 00 05 a0 03 02 01 06",
            "30 83 00 00 05 a0 03 02 01 06",
            "30 84 00 00 00 05 a0 03 02 01 06",
            "30 06 a0 81 03 02 01 06",                // the field
            "30 07 a0 82 00 03 02 01 06",
            "30 06 a0 04 02 81 01 06",                // the number in it
            "30 83 00 00 08 a0 82 00 04 02 81 01 06", // all three
        ] {
            XCTAssertEqual(try TsRequest.decode(Self.hex(hex)).version, 6, hex)
        }
    }

    func testReadsAHandMadeMessageWithLongFormLengthsThroughout() throws {
        // SEQUENCE (82 01 1d: 285 bytes) {
        //   [0] (81 03) INTEGER 4
        //   [1] (82 01 0e: 270) SEQUENCE (82 01 0a: 266) { SEQUENCE (82 01 06: 262) {
        //         [0] (82 01 02: 258) OCTET STRING (81 ff: 255 bytes) } }
        //   [3] (81 02) OCTET STRING, empty }
        let token = (0..<255).map { UInt8($0) }
        let message: [UInt8] = [0x30, 0x82, 0x01, 0x1d, 0xa0, 0x81, 0x03, 0x02, 0x01, 0x04]
            + [0xa1, 0x82, 0x01, 0x0e, 0x30, 0x82, 0x01, 0x0a, 0x30, 0x82, 0x01, 0x06, 0xa0, 0x82, 0x01, 0x02, 0x04, 0x81, 0xff] + token
            + [0xa3, 0x81, 0x02, 0x04, 0x00]

        let decoded = try TsRequest.decode(message)
        XCTAssertEqual(decoded.version, 4)
        XCTAssertEqual(decoded.negoToken, token)
        XCTAssertEqual(decoded.pubKeyAuth, [])
        XCTAssertNil(decoded.authInfo)
        XCTAssertEqual(try TsRequest.messageLength(message), message.count)
    }

    // 0xC000006D as servers encode it - the signed 32-bit number it is, negative, in four bytes - and as an
    // encoder that takes it for unsigned would: positive, with a leading zero.
    func testReadsTheStatusInEitherEncoding() throws {
        for hex in ["300d a003 020106 a406 0204 c000006d", "300e a003 020106 a407 0205 00c000006d"] {
            XCTAssertEqual(try TsRequest.decode(Self.hex(hex)).errorCode, 0xC000_006D, hex)
        }
    }

    func testIgnoresFieldsOfALaterVersion() throws {
        // [6] with something in it, behind the fields this client knows.
        let decoded = try TsRequest.decode(Self.hex("300f a003 020106 a303 0401 33 a603 0401 77"))
        XCTAssertEqual(decoded.version, 6)
        XCTAssertEqual(decoded.pubKeyAuth, [0x33])
    }

    func testRefusesWhatIsNotATsRequest() {
        for hex in [
            "",                                             // nothing
            "30",                                           // a tag and no length
            "3000",                                         // no version
            "3005 a003 020106 00",                          // a byte behind the message
            "3105 a003 020106",                             // a SET
            "3005 a003 040106",                             // the version is no INTEGER
            "3005 8003 020106",                             // the tag of the version is not constructed
            "3005 0203 020106",                             // no context tag at all
            "300a a003 020106 a003 020106",                 // the version twice
            "300a a003 020106 a303 020133",                 // pubKeyAuth is no OCTET STRING
            "3006 a004 0204 7fff",                          // a number that claims four bytes and has two
            "300d a003 020106 a406 0203 010000 00",         // a byte behind the status, inside its field
            "3012 a003 020106 a40b 0209 010000000000000000", // a status of nine bytes
            "3011 a003 020106 a40a 0208 00000000c000006d",  // a number padded with zeros, which no rule allows
            "3009 a007 0205 0100000000",                    // a version that does not fit 32 bits
            "300b a003 020106 a104 3002 3000",              // a token entry without a token
            "3012 a003 020106 a10b 3009 3007 a005 0403 0102", // the token shorter than its length
            "3080 a003 020106 0000 00",                     // no stated length, and a byte behind the end
        ] {
            SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.decode(Self.hex(hex)) }
        }
    }

    // Not in the C#, where System.Formats.Asn1 is trusted with it: what the hand-written reader takes of BER beyond long lengths.
    func testReadsWhatBerAllowsBeyondLongLengths() throws {
        // An indefinite length, closed by end-of-contents.
        XCTAssertEqual(try TsRequest.decode(Self.hex("3080 a003 020106 0000")).version, 6)
        // pubKeyAuth as a constructed OCTET STRING of two segments.
        XCTAssertEqual(try TsRequest.decode(Self.hex("3010 a003 020106 a309 2407 0402 3344 0401 55")).pubKeyAuth, [0x33, 0x44, 0x55])
        // A primitive value cannot have an indefinite length, and end-of-contents is no value.
        SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.decode(Self.hex("300b a003 020106 a304 0480 0000")) }
        SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.decode(Self.hex("3007 0000 a003 020106")) }
    }

    func testRefusesMoreThanOneToken() throws {
        // negoTokens with two entries, each an empty token. Nobody sends that, and guessing which one is
        // meant would be worse than saying so.
        let error = SecurityAssert.throwsError(CredSspError.self) {
            _ = try TsRequest.decode(Self.hex("3015 a003 020106 a10e 300c 3004 a002 0400 3004 a002 0400"))
        }
        XCTAssertTrue(error?.message.contains("more than one") ?? false)

        // One such entry is fine.
        let token = try TsRequest.decode(Self.hex("300f a003 020106 a108 3006 3004 a002 0400")).negoToken
        XCTAssertEqual(token, [])
    }

    func testEveryTruncationIsRefusedCleanly() {
        let encoded = TsRequest(version: 6, negoToken: [UInt8](repeating: 0, count: 300), pubKeyAuth: [UInt8](repeating: 0, count: 200),
                                clientNonce: [UInt8](repeating: 0, count: 32)).encode()
        for length in 0..<encoded.count {
            SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.decode(Array(encoded[0..<length])) }
        }
    }

    func testAMessageBeyondTheLimitIsRefusedBeforeItIsParsed() {
        SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.decode([UInt8](repeating: 0, count: TsRequest.maxLength + 1)) }
    }

    // Garbage of every kind: pure noise, and valid messages with random damage. Whatever comes in, the
    // decoder returns a message or throws CredSspError - nothing else ever reaches the caller.
    func testRandomBytesAndRandomDamageNeverGetPastTheDecoder() {
        var random = SecurityTestRandom(20_261_116)
        let valid = TsRequest(version: 6, negoToken: [UInt8](repeating: 0, count: 120), pubKeyAuth: [UInt8](repeating: 0, count: 48),
                              errorCode: 0xC000_006D, clientNonce: [UInt8](repeating: 0, count: 32)).encode()
        var decoded = 0
        var refused = 0
        for round in 0..<30_000 {
            var bytes: [UInt8]
            if round % 3 == 0 {
                bytes = random.bytes(random.next(0, 64))
                if !bytes.isEmpty && round % 2 == 0 {
                    bytes[0] = 0x30
                }
            } else {
                bytes = valid
                if random.next(4) == 0 {
                    bytes = Array(bytes[0..<random.next(bytes.count)])
                }

                var flips = random.next(1, 4)
                while flips > 0 && !bytes.isEmpty {
                    bytes[random.next(bytes.count)] = UInt8(random.next(256))
                    flips -= 1
                }
            }

            do {
                _ = try TsRequest.decode(bytes)
                decoded += 1
            } catch is CredSspError {
                refused += 1
            } catch {
                XCTFail("\(type(of: error)): \(error)")
            }

            do {
                let length = try TsRequest.messageLength(bytes)
                XCTAssertTrue((0...TsRequest.maxLength).contains(length))
            } catch is CredSspError {
            } catch {
                XCTFail("\(type(of: error)): \(error)")
            }
        }

        XCTAssertGreaterThan(decoded, 1_000, "only \(decoded) damaged messages were still readable")
        XCTAssertGreaterThan(refused, 10_000, "only \(refused) damaged messages were refused")
    }

    func testMessageLengthFromTheFirstBytes() throws {
        let cases: [(String, Int)] = [
            ("", 0), ("30", 0), ("3000", 2), ("3005", 7), ("307f", 129), ("3081", 0), ("308180", 131), ("3082", 0), ("308201", 0),
            ("30820102", 262), ("30820102ffff", 262), ("3083", 0), ("30830001", 0), ("3083000102", 263), ("308400000102", 264),
            ("30840000ff", 0), ("3082fffc", 65536),
        ]
        for (start, expected) in cases {
            XCTAssertEqual(try TsRequest.messageLength(Self.hex(start)), expected, start)
            XCTAssertEqual(try CredSspClient.messageLength(Self.hex(start)), expected, start)
        }
    }

    func testMessageLengthRefusesWhatCannotBeATsRequest() {
        for start in [
            "00",           // not a sequence
            "a003020106",   // a field without the message around it
            "160301",       // a TLS record
            "0300000b",     // an RDP packet
            "3080",         // no stated end
            "3085",         // a length of five bytes
            "30ff",
            "3082fffd",     // one byte over the limit
            "308400010000",
            "3084ffffffff",
        ] {
            SecurityAssert.throwsError(CredSspError.self) { _ = try TsRequest.messageLength(Self.hex(start)) }
        }
    }

    func testPasswordCredentials() {
        let encoded = TsRequest.encodePasswordCredentials(domain: "D", user: "u", password: [0x70, 0x00, 0x77, 0x00])

        // TSCredentials { credType [0] INTEGER 1, credentials [1] OCTET STRING {
        //   TSPasswordCreds { domainName [0] OCTET STRING "D", userName [1] OCTET STRING "u", password [2] OCTET STRING "pw" } } }
        // with the strings in UTF-16 and no terminators.
        XCTAssertEqual(
            SecurityHex.text(encoded),
            "301f a003 020101 a118 0416 3014 a004 0402 4400 a104 0402 7500 a206 0404 70007700".replacingOccurrences(of: " ", with: ""))
    }

    func testPasswordCredentialsWithoutADomainAndWithALongPassword() throws {
        let encoded = TsRequest.encodePasswordCredentials(domain: "", user: "tester@corp.example", password: [UInt8](repeating: 0, count: 400))

        // An empty domain is an empty OCTET STRING, not a missing field.
        XCTAssertTrue(SecurityHex.text(encoded).contains("a0020400"))
        XCTAssertEqual(try TsRequest.messageLength(encoded), encoded.count)
    }
}

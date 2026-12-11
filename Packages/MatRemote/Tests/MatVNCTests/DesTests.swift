import CommonCrypto
@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/DesTests.cs.
final class DesTests: XCTestCase {
    // The worked example every description of DES uses, the first line of the NBS "variable plaintext" table, and the first block of the example
    // in FIPS 81.
    func testEncryptsThePublishedExamples() {
        let cases = [
            ("133457799BBCDFF1", "0123456789ABCDEF", "85E813540F0AB405"),
            ("0101010101010101", "95F8A5E5DD31D900", "8000000000000000"),
            ("0123456789ABCDEF", "4E6F772069732074", "3FA40E8A984D4815"),
            ("0123456789ABCDEF", "68652074696D6520", "6A271787AB8883F9"),
            ("0123456789ABCDEF", "666F7220616C6C20", "893D51EC4B563B53"),
        ]
        for (key, block, expected) in cases {
            XCTAssertEqual(hex(VncDes.encrypt(key: fromHex(key), block: fromHex(block))), expected, key)
        }
    }

    // Challenges and the answers a VNC server expects, worked out with the DES of Windows (CNG) and the key's bits mirrored by hand – nothing of
    // Matgate's code was involved.
    func testAnswersAChallengeTheWayVncWantsIt() {
        let cases = [
            ("password", "00112233445566778899AABBCCDDEEFF", "B7B9C87777661A7A2299733209BFDFCE"),
            ("secret", "0123456789ABCDEFFEDCBA9876543210", "2D2A0DD383426C2EBF1186809BBA0F9C"),
            ("a-much-longer-password", "A5A5A5A5A5A5A5A55A5A5A5A5A5A5A5A", "ED7EFD77730059EAC15C79B6DF477C74"),
        ]
        for (password, challenge, expected) in cases {
            XCTAssertEqual(hex(VncDes.respond(password: Array(password.utf8), challenge: fromHex(challenge))), expected, password)
        }
    }

    func testOnlyTheFirstEightBytesOfAPasswordCount() {
        let challenge = fromHex("00112233445566778899AABBCCDDEEFF")
        let first = VncDes.respond(password: Array("12345678".utf8), challenge: challenge)
        XCTAssertEqual(first, VncDes.respond(password: Array("12345678 and whatever follows".utf8), challenge: challenge))
        XCTAssertNotEqual(first, VncDes.respond(password: Array("1234567".utf8), challenge: challenge))
    }

    // Every entry of every table gets its turn here: a thousand random blocks against the DES the platform brings (CommonCrypto).
    func testAgreesWithThePlatformsDes() {
        var random = SeededRandom(4711)
        var compared = 0
        for _ in 0..<1000 {
            let key = random.bytes(8)
            let block = random.bytes(8)
            var output = [UInt8](repeating: 0, count: 8)
            var moved = 0
            let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode), key, 8, nil, block, 8,
                                 &output, 8, &moved)
            if status != kCCSuccess { continue }
            XCTAssertEqual(hex(VncDes.encrypt(key: key, block: block)), hex(output))
            compared += 1
        }
        XCTAssertGreaterThan(compared, 900)
    }
}

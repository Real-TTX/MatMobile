import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/Md4Tests.cs.
final class Md4Tests: XCTestCase {
    // The test suite of RFC 1320, appendix A.5.
    func testRfc1320TestSuite() {
        let cases: [(String, String)] = [
            ("", "31d6cfe0d16ae931b73c59d7e0c089c0"),
            ("a", "bde52cb31de33e46245e05fbdbd6fb24"),
            ("abc", "a448017aaf21d8525fc10ae87aa6729d"),
            ("message digest", "d9130a8164549fe818874806e1c7014b"),
            ("abcdefghijklmnopqrstuvwxyz", "d79e1c308aa5bbcdeea8ed63df412da9"),
            ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "043f8582f241db351ce627e153e7f0e4"),
            ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "e33b4ddc9c38f2199c3e7b164fcc0536"),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(SecurityHex.text(Md4.hashData(Array(text.utf8))), expected, text)
        }
    }

    // The RFC has no message that ends right at the edges of the padding. These are 'a' repeated, hashed with
    // OpenSSL 3.5 (openssl dgst -md4 -provider legacy): 55 bytes are the most that fit into one block with
    // the padding, 56 the first that need a second one.
    func testBlockBoundaries() {
        let cases: [(Int, String)] = [
            (55, "c889c81dd86c4d2e025778944ea02881"),
            (56, "d5f9a9e9257077a5f08b0b92f348b0ad"),
            (57, "872097e6f78e3b53f890459d03bc6fb7"),
            (63, "7ea3da77432d44c323671097d1348fc8"),
            (64, "52f5076fabd22680234a3fa9f9dc5732"),
            (65, "330e377bf231f3cacfecc2c182fe7e5b"),
            (119, "e65dd227ccef97fa1d34d70189120f76"),
            (120, "b03ddbd470b47c013e0c7ab2ddd763db"),
            (128, "cb4a20a561558e29460190c91dced59f"),
            (1000, "5f1bf26a8067c9159b91f1440f7c9e8a"),
        ]
        for (length, expected) in cases {
            XCTAssertEqual(SecurityHex.text(Md4.hashData([UInt8](repeating: UInt8(ascii: "a"), count: length))), expected, "\(length)")
        }
    }

    func testWritesIntoTheDestinationAndRefusesOneThatIsTooShort() throws {
        var destination = [UInt8](repeating: 0, count: 20)
        try Md4.hashData(Array("abc".utf8), into: &destination[2...])
        XCTAssertEqual(SecurityHex.text(destination), "0000a448017aaf21d8525fc10ae87aa6729d0000")
        var tooShort = [UInt8](repeating: 0, count: 15)[...]
        SecurityAssert.misuse(.argument) { try Md4.hashData(Array("abc".utf8), into: &tooShort) }
    }
}

import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/Rc4Tests.cs.
final class Rc4Tests: XCTestCase {
    // All of RFC 6229: fourteen keys from 40 to 256 bits, each with 16 bytes of key stream at eighteen
    // offsets up to 4096. SecurityTestData.rfc6229Rc4 is the RFC's tables reduced to "key" and "offset" lines.
    func testRfc6229KeyStreams() throws {
        var keys = 0
        var rows = 0
        var stream: [UInt8] = []
        for line in SecurityTestData.rfc6229Rc4.split(separator: "\n") where !line.isEmpty {
            let parts = line.split(separator: " ").map(String.init)
            if parts[0] == "key" {
                let cipher = try Rc4(key: SecurityHex.bytes(parts[1]))
                stream = try cipher.process([UInt8](repeating: 0, count: 4112))
                keys += 1
                continue
            }

            let offset = Int(parts[0])!
            XCTAssertEqual(SecurityHex.text(stream[offset..<offset + 16]), parts[1], "offset \(offset)")
            rows += 1
        }

        XCTAssertEqual(keys, 14)
        XCTAssertEqual(rows, 252)
    }

    // NTLM seals one message after the other with the same cipher, so pieces must add up to the whole.
    func testTheStreamContinuesAcrossCalls() throws {
        let key = SecurityHex.bytes("0102030405060708090a0b0c0d0e0f10")
        var random = SecurityTestRandom(7)
        let data = random.bytes(1000)

        let expected = try Rc4(key: key).process(data)

        let pieces = try Rc4(key: key)
        var actual = [UInt8](repeating: 0, count: data.count)
        var position = 0
        for size in [1, 15, 16, 0, 255, 256, 457] {
            try pieces.process(data[position..<position + size], into: &actual[position...])
            position += size
        }

        XCTAssertEqual(position, data.count)
        XCTAssertEqual(actual, expected)
    }

    func testDecryptsWhatItEncryptedAndWorksInPlace() throws {
        let key = SecurityHex.bytes("ebb46227c6cc8b37641910833222772a")
        let plaintext = Array("Network Level Authentication".utf8)
        var buffer = plaintext

        let encrypt = try Rc4(key: key)
        try encrypt.process(inPlace: &buffer)
        encrypt.dispose()

        XCTAssertNotEqual(buffer, plaintext)
        let decrypt = try Rc4(key: key)
        XCTAssertEqual(try decrypt.process(buffer), plaintext)
    }

    func testRefusesImpossibleKeysAndUseAfterDispose() throws {
        SecurityAssert.misuse(.argument) { _ = try Rc4(key: []) }
        SecurityAssert.misuse(.argument) { _ = try Rc4(key: [UInt8](repeating: 0, count: 257)) }

        // A cleared state would return the input unchanged - plain text where a cipher text is expected.
        let cipher = try Rc4(key: [1, 2, 3, 4, 5])
        cipher.dispose()
        SecurityAssert.misuse(.disposed) { _ = try cipher.process([UInt8](repeating: 0, count: 4)) }
    }
}

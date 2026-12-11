import CryptoKit
import MatRemoteCore
@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/SecurityAndClipboardTests.cs.
final class SecurityTests: XCTestCase {
    private let none = VncSecurity.none
    private let vncAuth = VncSecurity.vncAuthentication
    private let apple = VncSecurity.appleRemoteDesktop

    // What is taken when a server offers several ways in: the strongest – and between ways that are a match for each other, the one that fits
    // what the connection carries.
    func testTheOuterList() {
        let cases: [([Int], Bool, Bool, Int)] = [
            ([none, vncAuth], false, false, vncAuth),
            ([vncAuth, none], false, true, vncAuth),
            ([none, vncAuth, apple], false, false, apple),
            ([none, vncAuth, apple], true, true, apple),
            ([none, vncAuth, apple], false, true, vncAuth), // a password alone is the VNC password
            ([none, apple], false, true, apple),
            ([none, 5, 6, 16, 129], true, true, none),
            ([5, 6, 16, 129, 130], true, true, 0), // nothing MatGate knows
        ]
        for (offered, username, password, expected) in cases {
            XCTAssertEqual(best(offered, inVeNCrypt: false, username, password), expected, "\(offered) \(username) \(password)")
        }
    }

    func testTheListInsideVeNCrypt() {
        let all = [256, 257, 258, 259, 260, 261, 262]
        let cases: [([Int], Bool, Bool, Int)] = [
            (all, false, true, 261), // X509Vnc for a password alone
            (all, true, true, 262), // X509Plain for a user name
            (all, false, false, 261),
            ([260, 262], false, true, 262),
            ([260, 2, 1], false, true, 260), // encrypted before anything that is not
            ([258, 2], false, true, 2), // TigerVNC's default: TLS without a certificate cannot be done
            ([257, 258, 259], true, true, 0),
            ([256, 2], true, true, 256), // Plain where there is a user name to sign in with
            ([256, 2], false, true, 2),
            ([256, 1], false, false, 256),
            ([263, 264], true, true, 0), // SASL
        ]
        for (offered, username, password, expected) in cases {
            XCTAssertEqual(best(offered, inVeNCrypt: true, username, password), expected, "\(offered) \(username) \(password)")
        }
    }

    func testATypeCountsTheSameInsideVeNCryptAndOutside() {
        // Once inside VeNCrypt, taking the same type there saves connecting again for the one outside.
        for type in [none, vncAuth] {
            XCTAssertEqual(VncSecurity.rank(type, inVeNCrypt: false, haveUsername: false, havePassword: true),
                           VncSecurity.rank(type, inVeNCrypt: true, haveUsername: false, havePassword: true))
        }

        // The types that only exist inside mean nothing outside, and Apple's nothing inside.
        XCTAssertEqual(VncSecurity.rank(VncSecurity.x509Plain, inVeNCrypt: false, haveUsername: true, havePassword: true), 0)
        XCTAssertEqual(VncSecurity.rank(VncSecurity.plain, inVeNCrypt: false, haveUsername: true, havePassword: true), 0)
        XCTAssertEqual(VncSecurity.rank(apple, inVeNCrypt: true, haveUsername: true, havePassword: true), 0)
    }

    func testThePlainLoginIsTwoLengthsAndTwoTexts() {
        let expected = Packet().u32(5).u32(9).bytes(Array("jörg".utf8)).text("pass word").bytes
        XCTAssertEqual(VncSecurity.plainLogin(username: "jörg", password: "pass word"), expected)
    }

    // The big numbers of the key agreement against what can be worked out by hand.
    func testTheBigNumbersOfTheKeyAgreement() {
        XCTAssertEqual(VncBigInteger.modPow(VncBigInteger(4), VncBigInteger(13), VncBigInteger(497)), VncBigInteger(445))
        XCTAssertEqual(VncBigInteger.modPow(VncBigInteger(2), VncBigInteger(0), VncBigInteger(7)), VncBigInteger(1))
        // 2^127 - 1 is prime: Fermat says a^(p-1) = 1.
        let p = VncBigInteger(bigEndian: fromHex("7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"))
        let pMinus1 = VncBigInteger(bigEndian: fromHex("7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFE"))
        XCTAssertEqual(VncBigInteger.modPow(VncBigInteger(3), pMinus1, p), VncBigInteger(1))
        XCTAssertEqual(VncBigInteger.modPow(VncBigInteger(123_456_789), pMinus1, p), VncBigInteger(1))
        // A product that needs the division of several limbs, checked against UInt64 arithmetic limb by limb.
        var random = SeededRandom(17)
        for _ in 0..<200 {
            let a = UInt64.random(in: 1...UInt64.max, using: &random)
            let b = UInt64.random(in: 1...UInt64.max, using: &random)
            let m = UInt64.random(in: 2...UInt64.max, using: &random)
            let expected = a.multipliedFullWidth(by: b)
            let remainder = m.dividingFullWidth((expected.high % m, expected.low)).remainder
            XCTAssertEqual(VncBigInteger(a) * VncBigInteger(b) % VncBigInteger(m), VncBigInteger(remainder))
        }
        // Diffie-Hellman agrees with itself: (g^a)^b = (g^b)^a.
        let modulus = modulus(128)
        let a = VncBigInteger(bigEndian: random.bytes(128)), b = VncBigInteger(bigEndian: random.bytes(128))
        let g = VncBigInteger(5)
        XCTAssertEqual(VncBigInteger.modPow(VncBigInteger.modPow(g, a, modulus), b, modulus),
                       VncBigInteger.modPow(VncBigInteger.modPow(g, b, modulus), a, modulus))
    }

    // Apple Remote Desktop cannot be tried against a Mac here. This is the server's side of it as the specification describes it, worked out
    // separately: its own key pair, the shared secret, MD5, AES.
    func testTheAppleLoginCanBeReadByAServer() throws {
        let cases: [(Int, Int, String, String)] = [
            (128, 2, "admin", "secret"),
            (128, 5, "", ""),
            (128, 2, "jörg", "pässwörd – mit Umlauten"),
            (64, 3, "u23456789012345678901234567890123456789012345678901234567890123", "p"), // 63 bytes: just fits
            (160, 2, "u234567890123456789012345678901234567890123456789012345678901234",
             "a password that is longer than sixty-three bytes and so has to be cut off there"),
        ]
        for (keySize, generator, username, password) in cases {
            let modulus = modulus(keySize)
            let serverSecret = VncBigInteger(bigEndian: VncSecurity.randomBytes(keySize))
            let serverKey = VncBigInteger.modPow(VncBigInteger(UInt64(generator)), serverSecret, modulus)

            let answer = try VncSecurity.appleLogin(generator: generator, prime: modulus.bigEndianBytes(size: keySize),
                                                    serverKey: serverKey.bigEndianBytes(size: keySize), username: username, password: password)

            XCTAssertEqual(answer.count, 128 + keySize)
            let clientKey = VncBigInteger(bigEndian: answer[128...])
            let shared = VncBigInteger.modPow(clientKey, serverSecret, modulus)
            let key = Array(Insecure.MD5.hash(data: shared.bigEndianBytes(size: keySize)))
            let block = try VncSecurity.aesEcb(key: key, Array(answer[0..<128]), encrypt: false)

            XCTAssertEqual(field(Array(block[0..<64])), cut(username))
            XCTAssertEqual(field(Array(block[64..<128])), cut(password))

            // The rest of both fields is noise, and so is MatGate's key: other bytes every time.
            let again = try VncSecurity.appleLogin(generator: generator, prime: modulus.bigEndianBytes(size: keySize),
                                                   serverKey: serverKey.bigEndianBytes(size: keySize), username: username, password: password)
            XCTAssertNotEqual(Array(answer[0..<128]), Array(again[0..<128]))
            XCTAssertNotEqual(Array(answer[128...]), Array(again[128...]))
        }
    }

    func testTheAppleLoginRefusesNumbersThatMakeNoKey() {
        let prime = modulus(128).bigEndianBytes(size: 128)
        XCTAssertThrowsError(try VncSecurity.appleLogin(generator: 2, prime: [UInt8](repeating: 0, count: 128), serverKey: [UInt8](repeating: 0, count: 128),
                                                        username: "a", password: "b"))
        XCTAssertThrowsError(try VncSecurity.appleLogin(generator: 0, prime: prime, serverKey: [UInt8](repeating: 0, count: 128), username: "a", password: "b"))
        XCTAssertThrowsError(try VncSecurity.appleLogin(generator: 1, prime: prime, serverKey: [UInt8](repeating: 0, count: 128), username: "a", password: "b"))
    }

    private func best(_ offered: [Int], inVeNCrypt: Bool, _ haveUsername: Bool, _ havePassword: Bool) -> Int {
        var best = 0
        var bestRank = 0
        for type in offered {
            let rank = VncSecurity.rank(type, inVeNCrypt: inVeNCrypt, haveUsername: haveUsername, havePassword: havePassword)
            if rank > bestRank {
                best = type
                bestRank = rank
            }
        }
        return best
    }

    // The text a server finds in a field: up to the zero, at most 63 bytes.
    private func field(_ field: [UInt8]) -> String {
        let end = field.firstIndex(of: 0) ?? -1
        XCTAssertTrue((0...63).contains(end))
        return hex(Array(field[0..<max(0, end)]))
    }

    private func cut(_ text: String) -> String {
        hex(Array(Array(text.utf8).prefix(63)))
    }

    // An odd number that fills `size` bytes. A real server sends a prime; that both sides arrive at the same secret does not depend on it, and
    // that is what is looked at here.
    private func modulus(_ size: Int) -> VncBigInteger {
        var random = SeededRandom(size)
        var bytes = random.bytes(size)
        bytes[0] |= 0x80
        bytes[size - 1] |= 1
        return VncBigInteger(bigEndian: bytes)
    }
}

final class ClipboardTests: XCTestCase {
    func testTextForAnOldServerIsLatin1WithLineFeeds() {
        let message = VncClipboard.plainMessage("Grüße\r\nzweite Zeile\rdritte\n€")
        XCTAssertEqual(message, Packet().u8(6).zeros(3).u32(27).text("Grüße\nzweite Zeile\ndritte\n?").bytes)
    }

    func testTextFromAnOldServerLosesItsZerosAndCarriageReturns() {
        XCTAssertEqual(VncClipboard.plainText(Packet().text("Grüße\r\nzwei\rdrei\0\0").bytes), "Grüße\nzwei\ndrei")
        XCTAssertEqual(VncClipboard.plainText([]), "")
    }

    func testTheCapsMessageNamesTextAndEveryAction() {
        // ClientCutText, a length of minus eight, the flags, and one size – zero – for the one format.
        XCTAssertEqual(VncClipboard.capsMessage(), Packet().u8(6).zeros(3).s32(-8).u32(0x1F00_0001).u32(0).bytes)
    }

    func testAnActionIsItsFlagsAndNothingElse() {
        XCTAssertEqual(VncClipboard.actionMessage(VncClipboard.notify | VncClipboard.text), Packet().u8(6).zeros(3).s32(-4).u32(0x0800_0001).bytes)
    }

    func testAProvideMessageCarriesTheTextAsTheExtensionWantsIt() throws {
        for text in ["hello", "", "Zeile eins\nZeile zwei\r\nZeile drei\rvier – mit ‚Sonderzeichen‘ und 🙂"] {
            let message = try XCTUnwrap(VncClipboard.provideMessage(text))
            XCTAssertEqual(message[0], 6)
            let length = Int32(bitPattern: UInt32(message[4]) << 24 | UInt32(message[5]) << 16 | UInt32(message[6]) << 8 | UInt32(message[7]))
            XCTAssertEqual(Int(length), -(message.count - 8))
            XCTAssertEqual(ClientMessage(type: 6, bytes: message).u32(8), VncClipboard.provide | VncClipboard.text)

            // Unpacked the way a server does it: the size, then that many bytes – UTF-8, CR LF, a zero at the end.
            let unpacked = unpack(Array(message[12...]))
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            XCTAssertEqual(unpacked, lines.replacingOccurrences(of: "\n", with: "\r\n") + "\0")

            // And back again through the client's own reading: line feeds, no zero.
            XCTAssertEqual(VncClipboard.providedText(flags: VncClipboard.provide | VncClipboard.text, packed: Array(message[12...])), lines)
        }
    }

    func testAProvideFromAServerThatDoesNotCloseItsStream() {
        // TigerVNC flushes its zlib stream and leaves it open; the text is all there nevertheless.
        let packer = Packer()
        let text = Array("von TigerVNC\r\nzweite Zeile\0".utf8)
        let packed = packer.pack(Packet().u32(UInt32(text.count)).bytes(text).bytes)
        XCTAssertEqual(VncClipboard.providedText(flags: VncClipboard.provide | VncClipboard.text, packed: packed), "von TigerVNC\nzweite Zeile")
    }

    func testAProvideThatIsBrokenGivesNoText() {
        let packer = Packer()
        let text = Array("text\0".utf8)
        let good = packer.pack(Packet().u32(UInt32(text.count)).bytes(text).bytes)
        let flags = VncClipboard.provide | VncClipboard.text

        // No text among the formats; nothing at all; noise; a size that the data does not keep; one that is absurd.
        XCTAssertNil(VncClipboard.providedText(flags: VncClipboard.provide | 2, packed: good))
        XCTAssertNil(VncClipboard.providedText(flags: flags, packed: []))
        XCTAssertNil(VncClipboard.providedText(flags: flags, packed: [1, 2, 3, 4, 5, 6, 7, 8]))
        XCTAssertNil(VncClipboard.providedText(flags: flags, packed: Array(good[0..<(good.count / 2)])))
        XCTAssertNil(VncClipboard.providedText(flags: flags, packed: Packer().pack(Packet().u32(1000).bytes(text).bytes)))
        XCTAssertNil(VncClipboard.providedText(flags: flags, packed: Packer().pack(Packet().u32(0xFFFF_FFFF).bytes(text).bytes)))
    }

    func testTextThatIsTooLongIsNotSent() {
        let huge = String(repeating: "x", count: VncClipboard.maxTextBytes + 1)
        XCTAssertNil(VncClipboard.plainMessage(huge))
        XCTAssertNil(VncClipboard.provideMessage(huge))
        XCTAssertNotNil(VncClipboard.plainMessage(String(repeating: "x", count: VncClipboard.maxTextBytes)))
    }

    // What a server finds in a "provide": the size, and that many bytes.
    private func unpack(_ packed: [UInt8]) -> String? {
        // MatRemoteCore's zlib, not the client's own unpacker.
        guard let plain = try? MatRemoteCore.Inflater().inflateAvailable(packed), plain.count >= 4 else { return nil }
        let size = Int(plain[0]) << 24 | Int(plain[1]) << 16 | Int(plain[2]) << 8 | Int(plain[3])
        guard plain.count >= 4 + size else { return nil }
        return String(decoding: plain[4..<(4 + size)], as: UTF8.self)
    }
}

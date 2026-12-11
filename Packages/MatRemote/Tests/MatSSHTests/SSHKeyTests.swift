import CryptoKit
import Foundation
import NIOSSH
import XCTest
@testable import MatSSH

/// The key files as `ssh-keygen` (and `openssl`) of the Mac write them, made fresh in a temporary folder: every format, with and without a
/// passphrase; the public key the parser derives must be the `.pub` the tool wrote.
final class SSHKeyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("matssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw XCTSkip("\(tool) \(arguments.joined(separator: " ")) failed: \(output)") }
        return output
    }

    private func keygen(_ name: String, _ arguments: [String], passphrase: String = "") throws -> (key: String, pub: String) {
        try run("/usr/bin/ssh-keygen", ["-q", "-N", passphrase, "-C", name, "-f", name] + arguments)
        let key = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        let pub = try String(contentsOf: folder.appendingPathComponent(name + ".pub"), encoding: .utf8)
        return (key, pub)
    }

    private func publicPart(_ line: String) -> String {
        line.split(separator: " ").prefix(2).joined(separator: " ")
    }

    private func assertParses(_ file: (key: String, pub: String), kind: SSHPrivateKey.Kind, passphrase: String? = nil,
                              file line: StaticString = #filePath, line number: UInt = #line) throws {
        let key = try SSHPrivateKey(text: file.key, passphrase: passphrase)
        XCTAssertEqual(key.kind, kind, file: line, line: number)
        XCTAssertEqual(String(openSSHPublicKey: key.key.publicKey), publicPart(file.pub), file: line, line: number)
    }

    func testEd25519() throws {
        let file = try keygen("ed", ["-t", "ed25519"])
        XCTAssertFalse(SSHPrivateKey.isEncrypted(file.key))
        XCTAssertTrue(SSHPrivateKey.looksLikeKey(file.key))
        try assertParses(file, kind: .ed25519)
        XCTAssertEqual(try SSHPrivateKey(text: file.key).comment, "ed")
    }

    func testEd25519WithAPassphraseAes256CtrBcrypt() throws {
        let file = try keygen("edpass", ["-t", "ed25519", "-a", "4"], passphrase: "geheim mit Leerzeichen")
        XCTAssertTrue(SSHPrivateKey.isEncrypted(file.key))
        XCTAssertThrowsError(try SSHPrivateKey(text: file.key)) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .needsPassphrase) }
        XCTAssertThrowsError(try SSHPrivateKey(text: file.key, passphrase: "falsch")) {
            XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .wrongPassphrase)
        }
        try assertParses(file, kind: .ed25519, passphrase: "geheim mit Leerzeichen")
    }

    func testOtherCiphersOfTheKeyFile() throws {
        for cipher in ["aes128-ctr", "aes256-cbc", "aes192-ctr"] {
            let file = try keygen("c-\(cipher)", ["-t", "ed25519", "-a", "2", "-Z", cipher], passphrase: "pass1234")
            try assertParses(file, kind: .ed25519, passphrase: "pass1234")
        }
    }

    func testEcdsaOfEverySize() throws {
        try assertParses(try keygen("p256", ["-t", "ecdsa", "-b", "256"]), kind: .p256)
        try assertParses(try keygen("p384", ["-t", "ecdsa", "-b", "384"], passphrase: "x-y-z-1"), kind: .p384, passphrase: "x-y-z-1")
        try assertParses(try keygen("p521", ["-t", "ecdsa", "-b", "521"]), kind: .p521)
    }

    func testPkcs8AndSec1() throws {
        // ssh-keygen -p -m PKCS8 / PEM rewrites an ECDSA key in those formats
        var file = try keygen("pk8", ["-t", "ecdsa", "-b", "256"])
        try run("/usr/bin/ssh-keygen", ["-q", "-p", "-N", "", "-m", "PKCS8", "-f", "pk8"])
        file.key = try String(contentsOf: folder.appendingPathComponent("pk8"), encoding: .utf8)
        XCTAssertTrue(file.key.contains("BEGIN PRIVATE KEY"))
        try assertParses(file, kind: .p256)

        var sec1 = try keygen("sec1", ["-t", "ecdsa", "-b", "384"])
        try run("/usr/bin/ssh-keygen", ["-q", "-p", "-N", "", "-m", "PEM", "-f", "sec1"])
        sec1.key = try String(contentsOf: folder.appendingPathComponent("sec1"), encoding: .utf8)
        XCTAssertTrue(sec1.key.contains("BEGIN EC PRIVATE KEY"))
        try assertParses(sec1, kind: .p384)
    }

    func testEd25519Pkcs8AsOpenSSLWritesIt() throws {
        // `openssl genpkey -algorithm ed25519` (LibreSSL of the Mac has none): RFC 8410's fixed prefix and the 32-byte seed
        let seed = Curve25519.Signing.PrivateKey()
        let der = [0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20] + [UInt8](seed.rawRepresentation)
        let pem = "-----BEGIN PRIVATE KEY-----\n" + Data(der).base64EncodedString(options: .lineLength64Characters) + "\n-----END PRIVATE KEY-----\n"
        let key = try SSHPrivateKey(text: pem)
        XCTAssertEqual(key.kind, .ed25519)
        XCTAssertEqual(key.key.publicKey, NIOSSHPrivateKey(ed25519Key: seed).publicKey)
    }

    func testRsaAndRubbishAreRefusedWithWords() throws {
        let rsa = try keygen("rsa", ["-t", "rsa", "-b", "2048"])
        XCTAssertThrowsError(try SSHPrivateKey(text: rsa.key)) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .unsupportedType("RSA")) }
        XCTAssertTrue(SSHTerminal.keyProblem(SSHPrivateKey.ParseError.unsupportedType("RSA")).contains("Ed25519"))
        XCTAssertThrowsError(try SSHPrivateKey(text: "hello")) { XCTAssertEqual($0 as? SSHPrivateKey.ParseError, .notAKey) }
        XCTAssertFalse(SSHPrivateKey.looksLikeKey(rsa.pub))
        let cut = String(rsa.key.prefix(200)) + "\n-----END OPENSSH PRIVATE KEY-----\n"
        XCTAssertThrowsError(try SSHPrivateKey(text: cut))
    }

    func testAKeyWithWindowsLineEndsAndIndentation() throws {
        let file = try keygen("crlf", ["-t", "ed25519"])
        let mangled = file.key.split(separator: "\n").map { "  " + $0 }.joined(separator: "\r\n")
        try assertParses((mangled, file.pub), kind: .ed25519)
    }

    func testFingerprintsAsSshKeygenWritesThem() throws {
        for (name, arguments) in [("fp-ed", ["-t", "ed25519"]), ("fp-ec", ["-t", "ecdsa", "-b", "256"]), ("fp-rsa", ["-t", "rsa", "-b", "2048"])] {
            let file = try keygen(name, arguments)
            let listed = try run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", name + ".pub"])
            let expected = listed.split(separator: " ")[1]
            let info = SSHHostKey(host: "h", port: 22, openSSH: file.pub)
            XCTAssertEqual(info.fingerprint, String(expected), name)
            XCTAssertEqual(SSHHostKey.openSSHFingerprint(hex: info.sha256), info.fingerprint)
            XCTAssertEqual(info.sha256.count, 64)
        }
        XCTAssertEqual(SSHHostKey(host: "h", port: 22, openSSH: "ssh-ed25519 AAAA").algorithmName, "Ed25519")
        XCTAssertNil(SSHHostKey.openSSHFingerprint(hex: "abc"))
    }

    func testBlowfishIsTheReferenceCipher() {
        // Schneier's test vector: key 0x0000000000000000, plaintext 0x0000000000000000 → 0x4EF997456198DD78 (the standard key schedule)
        var blowfish = Blowfish()
        blowfish.expand0(key: [0, 0, 0, 0, 0, 0, 0, 0])
        let (l, r) = blowfish.encipher(0, 0)
        XCTAssertEqual(String(format: "%08X%08X", l, r), "4EF997456198DD78")
    }

    func testBcryptPbkdfSpreadsTheOutputWithAStride() {
        let key = BcryptPBKDF.derive(password: Array("password".utf8), salt: Array("salt".utf8), keyLength: 48, rounds: 2)
        XCTAssertEqual(key?.count, 48)
        XCTAssertNotEqual(key, BcryptPBKDF.derive(password: Array("password".utf8), salt: Array("salt".utf8), keyLength: 48, rounds: 3))
        XCTAssertNil(BcryptPBKDF.derive(password: [], salt: [1], keyLength: 32, rounds: 1))
        XCTAssertNil(BcryptPBKDF.derive(password: [1], salt: [1], keyLength: 32, rounds: 0))
    }
}

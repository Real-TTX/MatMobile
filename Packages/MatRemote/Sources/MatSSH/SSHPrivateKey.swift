import CommonCrypto
import CryptoKit
import Foundation
import NIOSSH

/// A private key for SSH as a person has it in a file: OpenSSH's own format (`-----BEGIN OPENSSH PRIVATE KEY-----`, `ssh-keygen`'s default, with or
/// without a passphrase – bcrypt and AES-CTR/CBC), PKCS#8 (`BEGIN PRIVATE KEY`: Ed25519, ECDSA) and SEC1 (`BEGIN EC PRIVATE KEY`). Ed25519 and ECDSA
/// (P-256, P-384, P-521) – what SwiftNIO SSH signs with. RSA and DSA are recognised and refused with a sentence that says so.
public struct SSHPrivateKey: Sendable {
    public enum Kind: String, Sendable, Equatable {
        case ed25519 = "ssh-ed25519"
        case p256 = "ecdsa-sha2-nistp256"
        case p384 = "ecdsa-sha2-nistp384"
        case p521 = "ecdsa-sha2-nistp521"
    }

    public enum ParseError: Error, Equatable, Sendable {
        /// Not a key file this understands.
        case notAKey
        /// The key needs a passphrase (none was given).
        case needsPassphrase
        /// The passphrase does not open it.
        case wrongPassphrase
        /// A key type MatGate cannot sign with yet ("RSA", "DSA", …).
        case unsupportedType(String)
        /// An encryption of the key file not supported ("aes256-gcm@openssh.com", "PKCS#8 encrypted", …).
        case unsupportedCipher(String)
        case damaged
    }

    public let kind: Kind
    public let key: NIOSSHPrivateKey
    /// The comment of an OpenSSH key ("me@laptop"), else empty.
    public let comment: String

    /// Whether the text is a key file that needs a passphrase (asked before trying it).
    public static func isEncrypted(_ text: String) -> Bool {
        guard let (label, der) = pem(text) else { return false }
        if label == "ENCRYPTED PRIVATE KEY" { return true }
        if label == "OPENSSH PRIVATE KEY", let header = try? OpenSSHKeyFile(der) { return header.cipher != "none" }
        return text.contains("Proc-Type: 4,ENCRYPTED")
    }

    /// Whether the text looks like a private key at all (the form checks a pasted or imported file).
    public static func looksLikeKey(_ text: String) -> Bool {
        pem(text) != nil
    }

    public init(text: String, passphrase: String? = nil) throws {
        guard let (label, der) = Self.pem(text) else { throw ParseError.notAKey }
        switch label {
        case "OPENSSH PRIVATE KEY":
            let file = try OpenSSHKeyFile(der)
            (kind, key, comment) = try file.privateKey(passphrase: passphrase)
        case "PRIVATE KEY":
            (kind, key) = try Self.pkcs8(der)
            comment = ""
        case "EC PRIVATE KEY":
            if text.contains("Proc-Type: 4,ENCRYPTED") { throw ParseError.unsupportedCipher("PEM") }
            (kind, key) = try Self.sec1(der)
            comment = ""
        case "RSA PRIVATE KEY":
            throw ParseError.unsupportedType("RSA")
        case "DSA PRIVATE KEY":
            throw ParseError.unsupportedType("DSA")
        case "ENCRYPTED PRIVATE KEY":
            throw ParseError.unsupportedCipher("PKCS#8")
        default:
            throw ParseError.notAKey
        }
    }

    /// The label and the bytes of the first PEM block.
    static func pem(_ text: String) -> (String, [UInt8])? {
        let lines = text.replacingOccurrences(of: "\r", with: "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("-----BEGIN ") && $0.hasSuffix("-----") }) else { return nil }
        let label = String(lines[start].dropFirst(11).dropLast(5))
        guard let end = lines[(start + 1)...].firstIndex(of: "-----END \(label)-----") else { return nil }
        // headers of an old encrypted PEM ("Proc-Type: …", "DEK-Info: …") are no base64
        let body = lines[(start + 1)..<end].filter { !$0.contains(":") }.joined()
        guard let data = Data(base64Encoded: body), !data.isEmpty else { return nil }
        return (label, [UInt8](data))
    }

    // MARK: - PKCS#8 and SEC1

    /// The OID of Ed25519 (1.3.101.112) in a PKCS#8 key: `30 2e 02 01 00 30 05 06 03 2b 65 70 04 22 04 20 <seed>`.
    private static let ed25519PKCS8Prefix: [UInt8] = [0x30, 0x2E, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]

    static func pkcs8(_ der: [UInt8]) throws -> (Kind, NIOSSHPrivateKey) {
        if der.count == 48, Array(der.prefix(16)) == ed25519PKCS8Prefix {
            let seed = Data(der.suffix(32))
            return (.ed25519, NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: seed)))
        }
        let data = Data(der)
        if let key = try? P256.Signing.PrivateKey(derRepresentation: data) { return (.p256, NIOSSHPrivateKey(p256Key: key)) }
        if let key = try? P384.Signing.PrivateKey(derRepresentation: data) { return (.p384, NIOSSHPrivateKey(p384Key: key)) }
        if let key = try? P521.Signing.PrivateKey(derRepresentation: data) { return (.p521, NIOSSHPrivateKey(p521Key: key)) }
        // rsaEncryption 1.2.840.113549.1.1.1
        if der.windowContains([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]) { throw ParseError.unsupportedType("RSA") }
        throw ParseError.notAKey
    }

    /// SEC1 (RFC 5915) `ECPrivateKey ::= SEQUENCE { version 1, privateKey OCTET STRING, [0] parameters, [1] publicKey }`: the curve by the length
    /// of the private key (CryptoKit's PEM reader wants the PKCS#8 wrapping on some systems).
    static func sec1(_ der: [UInt8]) throws -> (Kind, NIOSSHPrivateKey) {
        var index = 0
        func length() -> Int? {
            guard index < der.count else { return nil }
            let first = Int(der[index]); index += 1
            if first < 0x80 { return first }
            let count = first & 0x7F
            guard count <= 3, index + count <= der.count else { return nil }
            var value = 0
            for _ in 0..<count { value = (value << 8) | Int(der[index]); index += 1 }
            return value
        }
        guard der.first == 0x30 else { throw ParseError.damaged }
        index = 1
        guard length() != nil, index + 3 <= der.count, der[index] == 0x02, der[index + 1] == 0x01, der[index + 2] == 0x01 else { throw ParseError.damaged }
        index += 3
        guard index < der.count, der[index] == 0x04 else { throw ParseError.damaged }
        index += 1
        guard let size = length(), index + size <= der.count else { throw ParseError.damaged }
        let scalar = Data(der[index..<index + size])
        switch size {
        case 32: return (.p256, NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: scalar)))
        case 48: return (.p384, NIOSSHPrivateKey(p384Key: try P384.Signing.PrivateKey(rawRepresentation: scalar)))
        case 65, 66: return (.p521, NIOSSHPrivateKey(p521Key: try P521.Signing.PrivateKey(rawRepresentation: OpenSSHKeyFile.fixed(Array(scalar), 66))))
        default: throw ParseError.damaged
        }
    }
}

/// `openssh-key-v1` (OpenSSH `PROTOCOL.key`): magic, cipher, kdf, kdf options, the public keys and the private section (encrypted with the
/// passphrase through bcrypt_pbkdf when the cipher is not "none").
struct OpenSSHKeyFile {
    let cipher: String
    let kdf: String
    let kdfOptions: [UInt8]
    let privateSection: [UInt8]

    static let magic = Array("openssh-key-v1".utf8) + [0]

    init(_ bytes: [UInt8]) throws {
        guard bytes.starts(with: Self.magic) else { throw SSHPrivateKey.ParseError.notAKey }
        var reader = SSHReader(Array(bytes.dropFirst(Self.magic.count)))
        guard let cipher = reader.string(), let kdf = reader.string(), let options = reader.bytes(), let count = reader.uint32(), count == 1,
              reader.bytes() != nil, let section = reader.bytes() else { throw SSHPrivateKey.ParseError.damaged }
        self.cipher = cipher
        self.kdf = kdf
        kdfOptions = options
        privateSection = section
    }

    /// Key length and IV length of a cipher of OpenSSH's key files.
    static func cipherSizes(_ cipher: String) -> (key: Int, iv: Int, mode: CCMode)? {
        switch cipher {
        case "aes128-ctr": return (16, 16, CCMode(kCCModeCTR))
        case "aes192-ctr": return (24, 16, CCMode(kCCModeCTR))
        case "aes256-ctr": return (32, 16, CCMode(kCCModeCTR))
        case "aes128-cbc": return (16, 16, CCMode(kCCModeCBC))
        case "aes192-cbc": return (24, 16, CCMode(kCCModeCBC))
        case "aes256-cbc": return (32, 16, CCMode(kCCModeCBC))
        default: return nil
        }
    }

    func privateKey(passphrase: String?) throws -> (SSHPrivateKey.Kind, NIOSSHPrivateKey, String) {
        var plain = privateSection
        if cipher != "none" {
            guard let sizes = Self.cipherSizes(cipher) else { throw SSHPrivateKey.ParseError.unsupportedCipher(cipher) }
            guard kdf == "bcrypt" else { throw SSHPrivateKey.ParseError.unsupportedCipher(kdf) }
            guard let passphrase, !passphrase.isEmpty else { throw SSHPrivateKey.ParseError.needsPassphrase }
            var options = SSHReader(kdfOptions)
            guard let salt = options.bytes(), let rounds = options.uint32(), rounds > 0, rounds < 1 << 16,
                  let derived = BcryptPBKDF.derive(password: Array(passphrase.utf8), salt: salt, keyLength: sizes.key + sizes.iv, rounds: Int(rounds))
            else { throw SSHPrivateKey.ParseError.damaged }
            guard privateSection.count % 16 == 0,
                  let decrypted = Self.aes(privateSection, key: Array(derived.prefix(sizes.key)), iv: Array(derived.suffix(sizes.iv)), mode: sizes.mode)
            else { throw SSHPrivateKey.ParseError.damaged }
            plain = decrypted
        }

        var reader = SSHReader(plain)
        guard let check1 = reader.uint32(), let check2 = reader.uint32() else { throw SSHPrivateKey.ParseError.damaged }
        // the two check words differ when the passphrase was wrong
        guard check1 == check2 else { throw cipher == "none" ? SSHPrivateKey.ParseError.damaged : SSHPrivateKey.ParseError.wrongPassphrase }
        guard let type = reader.string() else { throw SSHPrivateKey.ParseError.damaged }
        switch type {
        case "ssh-ed25519":
            guard let pub = reader.bytes(), pub.count == 32, let secret = reader.bytes(), secret.count == 64 else { throw SSHPrivateKey.ParseError.damaged }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret.prefix(32)))
            guard [UInt8](key.publicKey.rawRepresentation) == pub else { throw SSHPrivateKey.ParseError.damaged }
            return (.ed25519, NIOSSHPrivateKey(ed25519Key: key), reader.string() ?? "")
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard reader.string() != nil, reader.bytes() != nil, let scalar = reader.bytes() else { throw SSHPrivateKey.ParseError.damaged }
            let comment = reader.string() ?? ""
            switch type {
            case "ecdsa-sha2-nistp256":
                return (.p256, NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: Self.fixed(scalar, 32))), comment)
            case "ecdsa-sha2-nistp384":
                return (.p384, NIOSSHPrivateKey(p384Key: try P384.Signing.PrivateKey(rawRepresentation: Self.fixed(scalar, 48))), comment)
            default:
                return (.p521, NIOSSHPrivateKey(p521Key: try P521.Signing.PrivateKey(rawRepresentation: Self.fixed(scalar, 66))), comment)
            }
        case "ssh-rsa":
            throw SSHPrivateKey.ParseError.unsupportedType("RSA")
        case "ssh-dss":
            throw SSHPrivateKey.ParseError.unsupportedType("DSA")
        default:
            throw SSHPrivateKey.ParseError.unsupportedType(type)
        }
    }

    /// An mpint as a big-endian number of exactly `length` bytes (the sign byte dropped, short ones padded).
    static func fixed(_ mpint: [UInt8], _ length: Int) -> Data {
        var bytes = Array(mpint.drop { $0 == 0 })
        if bytes.count < length { bytes = [UInt8](repeating: 0, count: length - bytes.count) + bytes }
        return Data(bytes.suffix(length))
    }

    static func aes(_ input: [UInt8], key: [UInt8], iv: [UInt8], mode: CCMode) -> [UInt8]? {
        var cryptor: CCCryptorRef?
        var status = CCCryptorCreateWithMode(CCOperation(kCCDecrypt), mode, CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), iv, key, key.count,
                                             nil, 0, 0, mode == CCMode(kCCModeCTR) ? CCModeOptions(kCCModeOptionCTR_BE) : 0, &cryptor)
        guard status == kCCSuccess, let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: input.count + 16)
        var moved = 0
        status = CCCryptorUpdate(cryptor, input, input.count, &output, output.count, &moved)
        guard status == kCCSuccess else { return nil }
        var finished = 0
        status = CCCryptorFinal(cryptor, &output[moved], output.count - moved, &finished)
        guard status == kCCSuccess else { return nil }
        return Array(output.prefix(moved + finished))
    }
}

/// SSH's wire types (RFC 4251 § 5): uint32, string, mpint as bytes.
struct SSHReader {
    private let data: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) { data = bytes }

    mutating func uint32() -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let value = data[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        offset += 4
        return value
    }

    mutating func bytes() -> [UInt8]? {
        guard let length = uint32(), Int(length) <= data.count - offset else { return nil }
        let value = Array(data[offset..<offset + Int(length)])
        offset += Int(length)
        return value
    }

    mutating func string() -> String? {
        bytes().flatMap { String(bytes: $0, encoding: .utf8) }
    }
}

extension Array where Element == UInt8 {
    func windowContains(_ needle: [UInt8]) -> Bool {
        guard needle.count <= count else { return false }
        for start in 0...(count - needle.count) where self[start..<start + needle.count].elementsEqual(needle) { return true }
        return false
    }
}

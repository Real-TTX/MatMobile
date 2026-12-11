import CommonCrypto
import CryptoKit
import Foundation

// Matgate Mat.Remote/Vnc/VncSecurity.cs: the ways a server lets a client in ("security types"), which of them MatGate can do, and which it
// takes when a server offers several.
enum VncSecurity {
    static let none = 1
    static let vncAuthentication = 2
    static let veNCrypt = 19
    static let appleRemoteDesktop = 30

    // VeNCrypt's own types. Its list may also name the plain ones above.
    static let plain = 256
    static let tlsNone = 257
    static let tlsVnc = 258
    static let tlsPlain = 259
    static let x509None = 260
    static let x509Vnc = 261
    static let x509Plain = 262

    static func needsUsername(_ type: Int) -> Bool { type == plain || type == x509Plain || type == appleRemoteDesktop }

    static func needsPassword(_ type: Int) -> Bool { !(type == none || type == x509None) }

    static func usesTls(_ type: Int) -> Bool { type == x509None || type == x509Vnc || type == x509Plain }

    // How much a type is wanted – the highest wins, 0 cannot be used at all. Strongest first: encrypted with a certificate, then Apple's login
    // (the password travels encrypted), then the VNC password (a challenge to answer), then none. Between two that are equally strong the one
    // that fits what the connection carries wins: a user name means a login that takes one, a password alone means the VNC password – on a Mac
    // that offers both its own login and a VNC password, a password alone is the VNC password.
    //
    // VeNCrypt's types with "TLS" in their name encrypt without any certificate (anonymous Diffie-Hellman), which the system's TLS cannot do:
    // they count as not offered. Plain sends the password as it is; it only goes ahead of the VNC password when there is a user name to sign in
    // with.
    //
    // The plain types count the same inside VeNCrypt as outside: once VeNCrypt has been entered, taking one of them there saves connecting
    // again for the same thing outside.
    static func rank(_ type: Int, inVeNCrypt: Bool, haveUsername: Bool, havePassword: Bool) -> Int {
        let passwordOnly = havePassword && !haveUsername
        switch type {
        case x509Plain where inVeNCrypt: return haveUsername ? 102 : 100
        case x509Vnc where inVeNCrypt: return 101
        case x509None where inVeNCrypt: return 90
        case appleRemoteDesktop where !inVeNCrypt: return passwordOnly ? 55 : 80
        case plain where inVeNCrypt: return haveUsername ? 70 : 50
        case vncAuthentication: return 60
        case none: return 10
        default: return 0
        }
    }

    static func name(_ type: Int) -> String {
        switch type {
        case none: return "none"
        case vncAuthentication: return "VNC password"
        case 5, 6, 129, 130: return "RealVNC's RSA-AES"
        case 13, 133: return "RealVNC's two-step RSA-AES"
        case 16: return "TightVNC's own"
        case 17: return "UltraVNC's own"
        case 18: return "TLS"
        case veNCrypt: return "VeNCrypt"
        case 20: return "SASL"
        case 22: return "xvp"
        case appleRemoteDesktop: return "Apple Remote Desktop"
        case 113, 114: return "UltraVNC's Windows login"
        case plain: return "VeNCrypt Plain"
        case tlsNone, tlsVnc, tlsPlain: return "VeNCrypt with TLS without a certificate"
        case x509None, x509Vnc, x509Plain: return "VeNCrypt with a certificate"
        case 263, 264: return "VeNCrypt with SASL"
        default: return "unknown"
        }
    }

    static func describe<S: Sequence>(_ types: S) -> String where S.Element == Int {
        types.map { "\(name($0)) (\($0))" }.joined(separator: ", ")
    }

    /// The message of the Plain login: both lengths, then the user name and the password.
    static func plainLogin(username: String, password: String) -> [UInt8] {
        let name = Array(username.utf8)
        let secret = Array(password.utf8)
        var message: [UInt8] = []
        message.reserveCapacity(8 + name.count + secret.count)
        message.append(contentsOf: bigEndian32(UInt32(name.count)))
        message.append(contentsOf: bigEndian32(UInt32(secret.count)))
        message.append(contentsOf: name)
        message.append(contentsOf: secret)
        return message
    }

    // Apple Remote Desktop (30). The server sends a generator, a prime and its public key; both sides agree on a secret the Diffie-Hellman way,
    // and the MD5 of that secret is the AES key under which user name and password travel – 64 bytes each, ended by a zero, the rest filled with
    // noise so that the encrypted block says nothing about their length. The answer is that block followed by MatGate's public key.
    static func appleLogin(generator: Int, prime: [UInt8], serverKey: [UInt8], username: String, password: String) throws -> [UInt8] {
        let size = prime.count
        let modulus = VncBigInteger(bigEndian: prime)
        if modulus <= VncBigInteger(2) || generator < 2 {
            throw VncError("The VNC server sent numbers no key can be agreed on with (Apple Remote Desktop).")
        }

        let secret = VncBigInteger(bigEndian: randomBytes(size))
        let publicKey = VncBigInteger.modPow(VncBigInteger(UInt64(generator)), secret, modulus)
        let shared = VncBigInteger.modPow(VncBigInteger(bigEndian: serverKey), secret, modulus)

        var block = randomBytes(128)
        putCredential(&block, at: 0, username)
        putCredential(&block, at: 64, password)

        let key = Array(Insecure.MD5.hash(data: shared.bigEndianBytes(size: size)))
        var answer = try aesEcb(key: key, block, encrypt: true)
        answer.append(contentsOf: publicKey.bigEndianBytes(size: size))
        return answer
    }

    private static func putCredential(_ block: inout [UInt8], at offset: Int, _ text: String) {
        let encoded = Array(text.utf8)
        let length = min(encoded.count, 63)
        for index in 0..<length { block[offset + index] = encoded[index] }
        block[offset + length] = 0
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    /// AES-128 in ECB without padding (CommonCrypto) – blocks of 16.
    static func aesEcb(key: [UInt8], _ data: [UInt8], encrypt: Bool) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        let status = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                             key, key.count, nil, data, data.count, &output, output.count, &moved)
        guard status == kCCSuccess, moved == data.count else {
            throw VncError("The login for Apple Remote Desktop could not be encrypted.")
        }
        return output
    }

    static func bigEndian32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}

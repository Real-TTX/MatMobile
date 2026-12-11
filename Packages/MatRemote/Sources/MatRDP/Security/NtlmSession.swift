// Matgate Mat.Remote/Rdp/Security/NtlmSession.cs.

/// Signing and sealing after the NTLM handshake, with extended session security (MS-NLMP 3.4): one signing key
/// and one RC4 stream per direction, both derived from the exported session key. The ciphers are not restarted
/// between messages, and each direction counts its own messages.
final class NtlmSession {
    static let signatureLength = 16

    private var sendSigningKey: [UInt8]
    private var receiveSigningKey: [UInt8]
    private let sendCipher: Rc4
    private let receiveCipher: Rc4
    private let encryptChecksum: Bool
    private var sendSequence: UInt32 = 0
    private var receiveSequence: UInt32 = 0
    private var disposed = false

    /// asServer swaps the directions: that is the other end of the same session, which the tests play.
    init(exportedSessionKey: [UInt8], negotiated: NtlmFlags, asServer: Bool = false) throws {
        if exportedSessionKey.count != 16 {
            throw SecurityUsageError(.argument, "The exported session key has 16 bytes.")
        }

        if !negotiated.contains(.extendedSessionSecurity) {
            throw NtlmError("The server does not offer NTLM's extended session security.")
        }

        // With a key exchange the checksum in the signature is sealed as well (MS-NLMP 3.4.4.2).
        encryptChecksum = negotiated.contains(.keyExchange)

        let sealingLength = negotiated.contains(.key128) ? 16 : negotiated.contains(.key56) ? 7 : 5
        let clientSigningKey = Self.deriveKey(exportedSessionKey, "session key to client-to-server signing key magic constant")
        let serverSigningKey = Self.deriveKey(exportedSessionKey, "session key to server-to-client signing key magic constant")
        var clientSealingKey = Self.deriveKey(Array(exportedSessionKey[0..<sealingLength]), "session key to client-to-server sealing key magic constant")
        var serverSealingKey = Self.deriveKey(Array(exportedSessionKey[0..<sealingLength]), "session key to server-to-client sealing key magic constant")

        sendSigningKey = asServer ? serverSigningKey : clientSigningKey
        receiveSigningKey = asServer ? clientSigningKey : serverSigningKey
        sendCipher = try Rc4(key: asServer ? serverSealingKey : clientSealingKey)
        receiveCipher = try Rc4(key: asServer ? clientSealingKey : serverSealingKey)
        SecurityPrimitives.zeroMemory(&clientSealingKey)
        SecurityPrimitives.zeroMemory(&serverSealingKey)
    }

    deinit {
        dispose()
    }

    /// What SSPI's EncryptMessage returns for NTLM: the 16 bytes of signature, then the sealed message.
    func encrypt(_ plaintext: [UInt8]) throws -> [UInt8] {
        try checkNotDisposed()
        let sealed = try sendCipher.process(plaintext)
        let signature = try makeSignature(sendSigningKey, sendCipher, sendSequence, plaintext)
        sendSequence &+= 1
        return signature + sealed
    }

    /// The reverse, for a message of the other side: checks the signature and returns the plain message.
    func decrypt(_ message: [UInt8]) throws -> [UInt8] {
        try checkNotDisposed()
        if message.count < Self.signatureLength {
            throw NtlmError("A sealed NTLM message is shorter than its signature.")
        }

        var plaintext = try receiveCipher.process(Array(message[Self.signatureLength...]))
        let expected = try makeSignature(receiveSigningKey, receiveCipher, receiveSequence, plaintext)
        if !SecurityPrimitives.fixedTimeEquals(expected, message[0..<Self.signatureLength]) {
            SecurityPrimitives.zeroMemory(&plaintext)
            throw NtlmError("The signature of a sealed NTLM message does not match.")
        }

        receiveSequence &+= 1
        return plaintext
    }

    func dispose() {
        if disposed {
            return
        }

        disposed = true
        SecurityPrimitives.zeroMemory(&sendSigningKey)
        SecurityPrimitives.zeroMemory(&receiveSigningKey)
        sendCipher.dispose()
        receiveCipher.dispose()
    }

    private func checkNotDisposed() throws {
        if disposed {
            throw SecurityUsageError(.disposed, "The NTLM session has been disposed.")
        }
    }

    // NTLMSSP_MESSAGE_SIGNATURE for extended session security: version 1, the first eight bytes of
    // HMAC_MD5(signing key, sequence number + message), the sequence number. The cipher has to be the one
    // that just processed the message - the checksum takes the next eight bytes of its stream.
    private func makeSignature(_ signingKey: [UInt8], _ cipher: Rc4, _ sequence: UInt32, _ message: [UInt8]) throws -> [UInt8] {
        var mac = SecurityPrimitives.hmacMD5(key: signingKey, SecurityPrimitives.le32(sequence), message)
        var signature = [UInt8](repeating: 0, count: Self.signatureLength)
        SecurityPrimitives.putU32(&signature, 0, 1)
        if encryptChecksum {
            var checksum = signature[4..<12]
            try cipher.process(mac[0..<8], into: &checksum)
            signature.replaceSubrange(4..<12, with: checksum)
        } else {
            signature.replaceSubrange(4..<12, with: mac[0..<8])
        }

        SecurityPrimitives.putU32(&signature, 12, sequence)
        SecurityPrimitives.zeroMemory(&mac)
        return signature
    }

    /// SIGNKEY and SEALKEY of MS-NLMP 3.4.5: MD5 over the key and a constant, whose terminating zero counts.
    static func deriveKey(_ key: [UInt8], _ constant: String) -> [UInt8] {
        var input = key + Array(constant.utf8) + [0]
        let derived = SecurityPrimitives.md5(input)
        SecurityPrimitives.zeroMemory(&input)
        return derived
    }
}

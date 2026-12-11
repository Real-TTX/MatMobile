import Foundation

// Matgate Mat.Remote/Rdp/Security/NtlmClient.cs.

/// What the examples of MS-NLMP 4.2 have to pin down. Nobody else needs to set any of it.
public struct NtlmClientOptions: Sendable {
    /// The client's half of the challenge in the NTLMv2 response, 8 bytes. Random unless given.
    public var clientChallenge: [UInt8]?

    /// The session key the client makes up for the key exchange, 16 bytes. Random unless given.
    public var exportedSessionKey: [UInt8]?

    /// Where the time in the response comes from when the server's challenge carries none of its own (the C#'s TimeProvider).
    public var now: @Sendable () -> Date

    /// The VERSION structure: the Windows this client says it is (here 11 24H2). Servers use it for their logs only.
    public var operatingSystemVersion: (major: UInt8, minor: UInt8, build: UInt16)

    /// Whether the response names the service the client wants to reach (MsvAvTargetName) and carries channel
    /// bindings (MsvAvChannelBindings, all zero: none), as every Windows since 7 does. The example in the
    /// specification is from a client older than that, which is the one reason to switch it off.
    public var extendedProtection: Bool

    public init(
        clientChallenge: [UInt8]? = nil,
        exportedSessionKey: [UInt8]? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        operatingSystemVersion: (major: UInt8, minor: UInt8, build: UInt16) = (10, 0, 26100),
        extendedProtection: Bool = true
    ) {
        self.clientChallenge = clientChallenge
        self.exportedSessionKey = exportedSessionKey
        self.now = now
        self.operatingSystemVersion = operatingSystemVersion
        self.extendedProtection = extendedProtection
    }
}

/// The client side of NTLMv2 (MS-NLMP, connection-oriented) with signing and sealing: NEGOTIATE, then the answer
/// to the server's CHALLENGE, then messages protected with the session key both sides now have. NTLMv1 and LM
/// are left out on purpose: every Windows that can do Network Level Authentication does NTLMv2.
///
/// How a user name goes into the messages, the way Windows does it:
///   user          with the domain that was given separately, or with none, which leaves it to the server
///                 where it looks for the account.
///   DOMAIN\user   the part before the backslash is the domain, the rest the user - unless a domain was given
///                 separately, which wins, and the name stays as it is.
///   user@domain   a principal name. It is sent whole as the user with an empty domain; splitting it would
///                 turn the DNS name behind the @ into a NetBIOS domain, which it is not.
/// The key that proves the password is HMAC_MD5(MD4(password), UPPERCASE(user) + domain): only the user is
/// folded to upper case, the domain goes in as it was typed, and both go into the message the way they were
/// typed too. The server computes the same from the names in the message, so these must be the same strings.
///
/// Not safe for use from several threads at once.
public final class NtlmClient {
    private static let maxNameLength = 1024

    // What a current Windows offers for CredSSP, minus the two flags that only matter when Unicode or extended
    // session security are missing (OEM, LM_KEY).
    static let requested: NtlmFlags = [
        .key56, .keyExchange, .key128, .version, .extendedSessionSecurity, .alwaysSign, .ntlm, .seal, .sign, .requestTarget, .unicode,
    ]

    // Without these there is no NTLMv2 session worth having. Windows has refused anything below 128 bits
    // since 7, and a server has to grant signing and sealing when the client asks.
    static let required: NtlmFlags = [.unicode, .extendedSessionSecurity, .key128, .sign, .seal]

    static let signature: [UInt8] = Array("NTLMSSP\0".utf8)

    private let workstation: String
    private let targetName: String
    private let options: NtlmClientOptions
    private var responseKey: [UInt8]?
    private var negotiate: [UInt8]?
    private var session: NtlmSession?
    private var disposed = false

    /// User and domain as they are sent to the server.
    public let user: String

    public let domain: String

    /// True once the answer to the challenge exists: from then on encrypt and decrypt work.
    public var hasSession: Bool { session != nil }

    /// targetName is the service principal name of the server, for a remote desktop "TERMSRV/<host>".
    public init(user: String, domain: String?, password: String, workstation: String, targetName: String, options: NtlmClientOptions? = nil) throws {
        (self.user, self.domain) = Self.splitUserName(user, domain)
        if self.user.isEmpty {
            throw SecurityUsageError(.argument, "A user name is required.")
        }

        // Every one of them is written with a 16-bit length; nothing sensible comes near this limit.
        if self.user.utf16.count > Self.maxNameLength || self.domain.utf16.count > Self.maxNameLength
            || workstation.utf16.count > Self.maxNameLength || targetName.utf16.count > Self.maxNameLength {
            throw SecurityUsageError(.argument, "User, domain, workstation and target name are limited to 1024 characters each.")
        }

        self.options = options ?? NtlmClientOptions()
        if let challenge = self.options.clientChallenge, challenge.count != 8 {
            throw SecurityUsageError(.argument, "The client challenge has 8 bytes.")
        }

        if let key = self.options.exportedSessionKey, key.count != 16 {
            throw SecurityUsageError(.argument, "The exported session key has 16 bytes.")
        }

        self.workstation = workstation
        self.targetName = targetName

        // The password itself is not kept: this key is all the exchange needs from it.
        responseKey = Self.ntOwfV2(password, self.user, self.domain)
    }

    deinit {
        dispose()
    }

    /// See the comment on the class for the three forms of a user name.
    public static func splitUserName(_ user: String, _ domain: String?) -> (user: String, domain: String) {
        if let domain, !domain.isEmpty {
            return (user, domain)
        }

        // Positions in UTF-16 units, as the C#'s IndexOf.
        let units = Array(user.utf16)
        if let backslash = units.firstIndex(of: 0x5C), backslash > 0 {
            return (String(decoding: units[(backslash + 1)...], as: UTF16.self), String(decoding: units[..<backslash], as: UTF16.self))
        }

        return (user, "")
    }

    /// The first message: what this client can do.
    public func createNegotiate() throws -> [UInt8] {
        try checkNotDisposed()
        if negotiate != nil {
            throw SecurityUsageError(.operation, "The NEGOTIATE message has been created already.")
        }

        // No domain and no workstation name here (a client that sends a version leaves both empty); the two
        // fields then point to where the names would start.
        var message = [UInt8](repeating: 0, count: 40)
        message.replaceSubrange(0..<8, with: Self.signature)
        SecurityPrimitives.putU32(&message, 8, 1)
        SecurityPrimitives.putU32(&message, 12, Self.requested.rawValue)
        SecurityPrimitives.putU32(&message, 20, UInt32(message.count))
        SecurityPrimitives.putU32(&message, 28, UInt32(message.count))
        writeVersion(&message, 32)

        // The integrity code of the last message covers this one, so what was sent must stay as it is.
        negotiate = message
        return message
    }

    /// The third message, in answer to the server's CHALLENGE. Afterwards the session keys exist.
    public func createAuthenticate(_ challengeMessage: [UInt8]) throws -> [UInt8] {
        try checkNotDisposed()
        guard let negotiate, var responseKey else {
            throw SecurityUsageError(.operation, "The NEGOTIATE message comes first, and the challenge is answered once.")
        }

        let challenge = try NtlmChallenge.parse(challengeMessage)
        let missing = Self.required.subtracting(challenge.flags)
        if !missing.isEmpty {
            throw NtlmError("The server does not grant what this client needs from NTLM (\(missing)).")
        }

        // MS-NLMP 3.1.5.1.2: an NTLMv2 client that signs or seals refuses a challenge that does not name its server.
        if challenge.find(.netBiosComputerName) == nil || challenge.find(.netBiosDomainName) == nil {
            throw NtlmError("The server's NTLM challenge does not name the server.")
        }

        let serverTime = challenge.find(.timestamp)
        if let serverTime, serverTime.count != 8 {
            throw NtlmError("The time in the server's NTLM challenge is malformed.")
        }

        // A server that sends its time gets it back, an integrity code over all three messages, and no LM
        // response. One that does not (before Vista) gets the client's time and the LMv2 response instead.
        let withIntegrityCode = serverTime != nil
        let targetInfo = try buildTargetInfo(challenge, withIntegrityCode)

        // "temp" of MS-NLMP 3.3.2, the NTLMv2_CLIENT_CHALLENGE: versions, time, client challenge, AV pairs.
        var temp = [UInt8](repeating: 0, count: 28 + targetInfo.count + 4)
        if 16 + temp.count > Int(UInt16.max) {
            throw NtlmError("The server's NTLM challenge carries more target information than a response can hold.")
        }

        let clientChallenge = options.clientChallenge ?? SecurityPrimitives.randomBytes(8)
        temp[0] = 1
        temp[1] = 1
        if let serverTime {
            temp.replaceSubrange(8..<16, with: serverTime)
        } else {
            SecurityPrimitives.putU64(&temp, 8, UInt64(bitPattern: SecurityPrimitives.fileTime(options.now())))
        }

        temp.replaceSubrange(16..<24, with: clientChallenge)
        temp.replaceSubrange(28..<(28 + targetInfo.count), with: targetInfo)

        let proof = Self.ntProof(responseKey, challenge.serverChallenge, temp)
        let ntResponse = proof + temp
        let lmResponse = withIntegrityCode ? [UInt8](repeating: 0, count: 24) : Self.lmV2Response(responseKey, challenge.serverChallenge, clientChallenge)
        var sessionBaseKey = Self.sessionBaseKey(responseKey, proof)

        let negotiated = Self.negotiatedFlags(challenge.flags)
        var exportedSessionKey: [UInt8]
        let encryptedSessionKey: [UInt8]
        if negotiated.contains(.keyExchange) {
            exportedSessionKey = options.exportedSessionKey ?? SecurityPrimitives.randomBytes(16)
            let cipher = try Rc4(key: sessionBaseKey)
            encryptedSessionKey = try cipher.process(exportedSessionKey)
            cipher.dispose()
        } else {
            exportedSessionKey = sessionBaseKey
            encryptedSessionKey = []
        }

        let domainBytes = domain.utf16LE
        let userBytes = user.utf16LE
        let workstationBytes = workstation.utf16LE

        // The fixed part ends after the version; the integrity code follows it only when there is one.
        let headerLength = 72 + (withIntegrityCode ? 16 : 0)
        var message = [UInt8](repeating: 0, count: headerLength)
        message.replaceSubrange(0..<8, with: Self.signature)
        SecurityPrimitives.putU32(&message, 8, 3)
        Self.writePayload(&message, 28, domainBytes)
        Self.writePayload(&message, 36, userBytes)
        Self.writePayload(&message, 44, workstationBytes)
        Self.writePayload(&message, 12, lmResponse)
        Self.writePayload(&message, 20, ntResponse)
        Self.writePayload(&message, 52, encryptedSessionKey)
        SecurityPrimitives.putU32(&message, 60, negotiated.rawValue)
        writeVersion(&message, 64)

        if withIntegrityCode {
            // Over the three messages as they go over the wire, this one with the code's own field still zero.
            let code = SecurityPrimitives.hmacMD5(key: exportedSessionKey, negotiate, challengeMessage, message)
            message.replaceSubrange(72..<88, with: code)
        }

        session = try NtlmSession(exportedSessionKey: exportedSessionKey, negotiated: negotiated)

        SecurityPrimitives.zeroMemory(&responseKey)
        SecurityPrimitives.zeroMemory(&self.responseKey!)
        SecurityPrimitives.zeroMemory(&sessionBaseKey)
        SecurityPrimitives.zeroMemory(&exportedSessionKey)
        self.responseKey = nil
        return message
    }

    /// Like SSPI's EncryptMessage for NTLM: the 16 bytes of signature, then the sealed message.
    public func encrypt(_ plaintext: [UInt8]) throws -> [UInt8] {
        try currentSession().encrypt(plaintext)
    }

    /// Like SSPI's DecryptMessage: takes signature plus sealed message of the server, checks the signature and
    /// returns the plain message. Throws NtlmError when the signature does not match.
    public func decrypt(_ message: [UInt8]) throws -> [UInt8] {
        try currentSession().decrypt(message)
    }

    public func dispose() {
        if disposed {
            return
        }

        disposed = true
        if responseKey != nil {
            SecurityPrimitives.zeroMemory(&responseKey!)
            responseKey = nil
        }

        session?.dispose()
    }

    /// NTOWFv2 of MS-NLMP 3.3.2; LMOWFv2 is the same value.
    static func ntOwfV2(_ password: String, _ user: String, _ domain: String) -> [UInt8] {
        var passwordBytes = password.utf16LE
        var passwordHash = Md4.hashData(passwordBytes)
        defer {
            SecurityPrimitives.zeroMemory(&passwordBytes)
            SecurityPrimitives.zeroMemory(&passwordHash)
        }

        return SecurityPrimitives.hmacMD5(key: passwordHash, (SecurityPrimitives.upperInvariant(user) + domain).utf16LE)
    }

    /// NTProofStr: what proves the password, over the server's challenge and everything the client adds.
    static func ntProof(_ responseKey: [UInt8], _ serverChallenge: [UInt8], _ temp: [UInt8]) -> [UInt8] {
        SecurityPrimitives.hmacMD5(key: responseKey, serverChallenge, temp)
    }

    static func lmV2Response(_ responseKey: [UInt8], _ serverChallenge: [UInt8], _ clientChallenge: [UInt8]) -> [UInt8] {
        SecurityPrimitives.hmacMD5(key: responseKey, serverChallenge, clientChallenge) + clientChallenge
    }

    /// With NTLMv2 this is the key exchange key as well.
    static func sessionBaseKey(_ responseKey: [UInt8], _ proof: [UInt8]) -> [UInt8] {
        SecurityPrimitives.hmacMD5(key: responseKey, proof)
    }

    // What goes into the flags of the last message and decides the session keys: of the abilities both sides
    // have to share, those the server granted; what only the client says about itself stays as it was asked.
    private static func negotiatedFlags(_ granted: NtlmFlags) -> NtlmFlags {
        let shared: NtlmFlags = [.key56, .keyExchange, .key128, .extendedSessionSecurity, .alwaysSign, .ntlm, .seal, .sign, .unicode]
        return requested.intersection(granted).intersection(shared)
            .union(requested.intersection([.requestTarget, .version]))
            .union(granted.intersection(.targetInfo))
    }

    // The AV pairs of the response: the server's own, in its order, and behind them what the client adds -
    // that an integrity code is there, the channel bindings and the name of the service it means to reach.
    private func buildTargetInfo(_ challenge: NtlmChallenge, _ withIntegrityCode: Bool) throws -> [UInt8] {
        let integrityCodePresent: UInt32 = 0x0000_0002
        var pairs: [(id: NtlmAvId, value: [UInt8])] = []
        var flagsSeen = false
        for (id, value) in challenge.targetInfo {
            if options.extendedProtection && (id == .channelBindings || id == .targetName) {
                // These two are the client's to say; a server that sent them would only make them ambiguous.
                continue
            }

            if id == .flags && withIntegrityCode {
                if value.count != 4 {
                    throw NtlmError("The flags in the server's NTLM challenge are malformed.")
                }

                pairs.append((id, SecurityPrimitives.le32(SecurityPrimitives.u32(value, 0) | integrityCodePresent)))
                flagsSeen = true
                continue
            }

            pairs.append((id, value))
        }

        if withIntegrityCode && !flagsSeen {
            pairs.append((.flags, SecurityPrimitives.le32(integrityCodePresent)))
        }

        if options.extendedProtection {
            pairs.append((.channelBindings, [UInt8](repeating: 0, count: 16)))
            pairs.append((.targetName, targetName.utf16LE))
        }

        var result: [UInt8] = []
        for (id, value) in pairs {
            result.append(UInt8(truncatingIfNeeded: id.rawValue))
            result.append(UInt8(truncatingIfNeeded: id.rawValue >> 8))
            result.append(UInt8(truncatingIfNeeded: value.count))
            result.append(UInt8(truncatingIfNeeded: value.count >> 8))
            result.append(contentsOf: value)
        }

        // The four bytes left over are MsvAvEOL, which is all zero.
        result.append(contentsOf: [0, 0, 0, 0])
        return result
    }

    // One of the length/offset fields of a message, and the bytes it points to (appended at the end of the message).
    private static func writePayload(_ message: inout [UInt8], _ field: Int, _ data: [UInt8]) {
        SecurityPrimitives.putU16(&message, field, UInt16(truncatingIfNeeded: data.count))
        SecurityPrimitives.putU16(&message, field + 2, UInt16(truncatingIfNeeded: data.count))
        SecurityPrimitives.putU32(&message, field + 4, UInt32(message.count))
        message.append(contentsOf: data)
    }

    private func writeVersion(_ destination: inout [UInt8], _ at: Int) {
        let ntlmRevision: UInt8 = 0x0F
        let (major, minor, build) = options.operatingSystemVersion
        destination[at] = major
        destination[at + 1] = minor
        SecurityPrimitives.putU16(&destination, at + 2, build)
        destination[at + 7] = ntlmRevision
    }

    private func checkNotDisposed() throws {
        if disposed {
            throw SecurityUsageError(.disposed, "The NTLM client has been disposed.")
        }
    }

    private func currentSession() throws -> NtlmSession {
        try checkNotDisposed()
        guard let session else {
            throw SecurityUsageError(.operation, "There is no NTLM session before the challenge has been answered.")
        }

        return session
    }
}

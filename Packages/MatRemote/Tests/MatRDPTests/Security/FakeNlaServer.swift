import Foundation
import MatRemoteCore
@testable import MatRDP

// Matgate tests/unit/Security.Tests/FakeNlaServer.cs.
// The other end of the exchange, for tests without a network: an NTLM server that knows one account, and the
// CredSSP server around it. It takes the client's messages apart and builds its own with code written for
// this purpose, following the server's rules of MS-NLMP 3.2.5 and MS-CSSP 3.1.5; what it shares with the
// client are the primitives (MD4, RC4, the key derivation), which the examples of the specification pin down.
//
// It proves that the client is consistent with a second reading of the specification by the same author.
// That a real server agrees is what NlaServerTests is for.
final class FakeNlaServer {
    /// What this fake server finds wrong with a client - the C#'s InvalidOperationException.
    struct Complaint: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // The time the server puts into its challenge - not the time of the test run, so that a client which
    // takes its own clock instead is caught. 2026-11-16 12:00:00 UTC.
    static let time = Date(timeIntervalSince1970: 1_794_830_400)
    static let timeAsFileTime: Int64 = 134_393_040_000_000_000

    private static let serverChallenge = SecurityHex.bytes("0123456789abcdef")
    private var ntlmMessages: [[UInt8]] = []
    private var session: NtlmSession?
    private var step = 0

    var user = "tester"

    var password = "secret"

    // The SubjectPublicKey of the certificate the server showed. Any bytes do for the exchange.
    var publicKey = SecurityHex.bytes("3082010a0282010100c1d2e3f4a5b60718293a4b5c6d7e8f900203010001")

    var version = 6

    // Servers before Vista sent no time; then the client must not send an integrity code either.
    var sendsTime = true

    var withheldFlags: NtlmFlags = []

    // Instead of confirming the public key, answer the logon with this status.
    var refuseWith: UInt32?

    // Gets what a correct server seals as its confirmation of the public key and returns what this one seals
    // instead - a server that is not the one the certificate belongs to cannot produce the right answer.
    var forgeConfirmation: (([UInt8]) -> [UInt8])?

    private(set) var clientNonce: [UInt8]?

    private(set) var clientSentIntegrityCode = false

    private(set) var clientLmResponse: [UInt8]?

    private(set) var clientFlags: NtlmFlags = []

    private(set) var clientWorkstation: String?

    // The AV pairs of the client's response, in the order it sent them.
    private(set) var clientAvPairs: [(id: NtlmAvId, value: [UInt8])] = []

    // What the client sent in the NTLM message: the names the response key was computed from.
    private(set) var authenticatedAs: (domain: String, user: String)?

    // What arrived in TSCredentials at the end.
    private(set) var delegatedCredentials: (domain: String, user: String, password: String)?

    private(set) var challenge: [UInt8] = []

    init(configure: (FakeNlaServer) -> Void = { _ in }) {
        configure(self)
    }

    // Takes a message of the client and returns the server's answer, or nil after the last one.
    func answer(_ clientMessage: [UInt8]) throws -> [UInt8]? {
        let request = try TsRequest.decode(clientMessage)
        if request.version != 6 {
            throw Complaint("The client sent version \(request.version).")
        }

        defer { step += 1 }
        switch step {
        case 0:
            guard let negotiate = request.negoToken else { throw Complaint("No NEGOTIATE message.") }
            return TsRequest(version: version, negoToken: try createChallenge(negotiate)).encode()

        case 1:
            guard let authenticate = request.negoToken else { throw Complaint("No AUTHENTICATE message.") }
            if !(try self.authenticate(authenticate)) {
                return TsRequest(version: version, errorCode: 0xC000_006D).encode()
            }

            if let status = refuseWith {
                return TsRequest(version: version, errorCode: status).encode()
            }

            clientNonce = request.clientNonce
            return TsRequest(version: version, pubKeyAuth: try confirmPublicKey(request)).encode()

        case 2:
            if request.negoToken != nil || request.pubKeyAuth != nil {
                throw Complaint("The last message carries more than the credentials.")
            }

            guard let authInfo = request.authInfo else { throw Complaint("No authInfo.") }
            delegatedCredentials = try Self.readCredentials(try session!.decrypt(authInfo))
            return nil

        default:
            throw Complaint("The exchange is over.")
        }
    }

    // The server's half of the session, for tests that want to play further tricks.
    var serverSession: NtlmSession {
        get throws {
            guard let session else { throw Complaint("No session yet.") }
            return session
        }
    }

    func clientAvPair(_ id: NtlmAvId) -> [UInt8]? {
        clientAvPairs.first { $0.id == id }?.value
    }

    // The NTLM server on its own: the CHALLENGE in answer to the client's NEGOTIATE.
    func createChallenge(_ negotiate: [UInt8]) throws -> [UInt8] {
        ntlmMessages.append(negotiate)
        challenge = try buildChallenge(negotiate)
        ntlmMessages.append(challenge)
        return challenge
    }

    private func buildChallenge(_ negotiate: [UInt8]) throws -> [UInt8] {
        if !negotiate[0..<8].elementsEqual(Array("NTLMSSP\0".utf8)) || SecurityPrimitives.u32(negotiate, 8) != 1 {
            throw Complaint("Not a NEGOTIATE message.")
        }

        // A server grants what it was asked for and adds what it has to say about itself.
        let requested = NtlmFlags(rawValue: SecurityPrimitives.u32(negotiate, 12))
        let flags = requested.union([.targetInfo, .targetTypeServer]).subtracting(withheldFlags)

        let targetName = "FAKESERVER".utf16LE
        var info: [UInt8] = []
        Self.writePair(&info, .netBiosDomainName, "FAKESERVER".utf16LE)
        Self.writePair(&info, .netBiosComputerName, "FAKESERVER".utf16LE)
        Self.writePair(&info, .dnsDomainName, "fakeserver.test".utf16LE)
        Self.writePair(&info, .dnsComputerName, "fakeserver.test".utf16LE)
        if sendsTime {
            var time = [UInt8](repeating: 0, count: 8)
            SecurityPrimitives.putU64(&time, 0, UInt64(Self.timeAsFileTime))
            Self.writePair(&info, .timestamp, time)
        }

        Self.writePair(&info, .endOfList, [])

        var message = [UInt8](repeating: 0, count: 56 + targetName.count + info.count)
        message.replaceSubrange(0..<8, with: Array("NTLMSSP\0".utf8))
        SecurityPrimitives.putU32(&message, 8, 2)
        Self.writeField(&message, 12, targetName, 56)
        SecurityPrimitives.putU32(&message, 20, flags.rawValue)
        message.replaceSubrange(24..<32, with: Self.serverChallenge)
        Self.writeField(&message, 40, info, 56 + targetName.count)
        message.replaceSubrange(48..<56, with: SecurityHex.bytes("0a00f4650000000f"))
        return message
    }

    // The NTLM server on its own: checks the client's AUTHENTICATE message. False when the user is unknown or
    // the password wrong; an error when the message is not what a correct client sends.
    func authenticate(_ message: [UInt8]) throws -> Bool {
        if !message[0..<8].elementsEqual(Array("NTLMSSP\0".utf8)) || SecurityPrimitives.u32(message, 8) != 3 {
            throw Complaint("Not an AUTHENTICATE message.")
        }

        clientLmResponse = try Self.readField(message, 12)
        let ntResponse = try Self.readField(message, 20)
        let domain = String(utf16LE: try Self.readField(message, 28), stopAtNul: false)
        let user = String(utf16LE: try Self.readField(message, 36), stopAtNul: false)
        clientWorkstation = String(utf16LE: try Self.readField(message, 44), stopAtNul: false)
        let encryptedSessionKey = try Self.readField(message, 52)
        clientFlags = NtlmFlags(rawValue: SecurityPrimitives.u32(message, 60))
        authenticatedAs = (domain, user)

        // An unknown user: the server has no key to check anything with.
        if user.uppercased() != self.user.uppercased() {
            return false
        }

        // NTLMv2_RESPONSE: the proof, then the client's challenge structure with the AV pairs from offset 28 on.
        let proof = Array(ntResponse[0..<16])
        let temp = Array(ntResponse[16...])
        let responseKey = NtlmClient.ntOwfV2(password, user, domain)
        if NtlmClient.ntProof(responseKey, Self.serverChallenge, temp) != proof {
            return false
        }

        try readPairs(Array(temp[28..<(temp.count - 4)]))
        let sessionBaseKey = NtlmClient.sessionBaseKey(responseKey, proof)
        let exportedSessionKey: [UInt8]
        if clientFlags.contains(.keyExchange) {
            exportedSessionKey = try Rc4(key: sessionBaseKey).process(encryptedSessionKey)
        } else {
            exportedSessionKey = sessionBaseKey
        }

        if let avFlags = clientAvPair(.flags) {
            clientSentIntegrityCode = SecurityPrimitives.u32(avFlags, 0) & 2 != 0
        } else {
            clientSentIntegrityCode = false
        }

        if clientSentIntegrityCode {
            // Over all three messages, the last one with the field of the code itself set to zero.
            let sent = Array(message[72..<88])
            var cleared = message
            cleared.replaceSubrange(72..<88, with: [UInt8](repeating: 0, count: 16))
            if SecurityPrimitives.hmacMD5(key: exportedSessionKey, ntlmMessages[0], ntlmMessages[1], cleared) != sent {
                throw Complaint("The integrity code of the AUTHENTICATE message is wrong.")
            }
        }

        session = try NtlmSession(exportedSessionKey: exportedSessionKey, negotiated: clientFlags, asServer: true)
        return true
    }

    // Step 4 of MS-CSSP 3.1.5: check that the client bound itself to the key of this server's certificate,
    // and prove in return that this server holds the session key.
    private func confirmPublicKey(_ request: TsRequest) throws -> [UInt8] {
        guard let pubKeyAuth = request.pubKeyAuth else { throw Complaint("No pubKeyAuth.") }
        let sent = try session!.decrypt(pubKeyAuth)
        var confirmation: [UInt8]
        if version >= 5 {
            guard let nonce = request.clientNonce else { throw Complaint("No client nonce.") }
            if nonce.count != 32 {
                throw Complaint("The client nonce has not 32 bytes.")
            }

            if sent != Self.bindingHash("CredSSP Client-To-Server Binding Hash\0", nonce, publicKey) {
                throw Complaint("The client did not seal the hash over this server's public key.")
            }

            confirmation = Self.bindingHash("CredSSP Server-To-Client Binding Hash\0", nonce, publicKey)
        } else {
            if request.clientNonce != nil {
                throw Complaint("A client nonce in the old version of the exchange.")
            }

            if sent != publicKey {
                throw Complaint("The client did not seal this server's public key.")
            }

            confirmation = publicKey
            confirmation[0] &+= 1
        }

        return try session!.encrypt(forgeConfirmation?(confirmation) ?? confirmation)
    }

    // SHA-256 over the magic string with its terminating zero, the client's nonce and the public key.
    private static func bindingHash(_ magic: String, _ nonce: [UInt8], _ publicKey: [UInt8]) -> [UInt8] {
        SecurityPrimitives.sha256(Array(magic.utf8), nonce, publicKey)
    }

    private static func readCredentials(_ credentials: [UInt8]) throws -> (domain: String, user: String, password: String) {
        var reader = DerReader(credentials)
        var outer = try reader.readSequence()
        try reader.throwIfNotEmpty()
        var typeField = try outer.readSequence(.context(0))
        let type = try typeField.tryReadInt64()
        if type != 1 {
            throw Complaint("Credentials of type \(String(describing: type)).")
        }

        var credentialsField = try outer.readSequence(.context(1))
        var inner = DerReader(try credentialsField.readOctetString())
        try outer.throwIfNotEmpty()
        var password = try inner.readSequence()
        try inner.throwIfNotEmpty()
        var domainField = try password.readSequence(.context(0))
        let domain = String(utf16LE: try domainField.readOctetString(), stopAtNul: false)
        var userField = try password.readSequence(.context(1))
        let user = String(utf16LE: try userField.readOctetString(), stopAtNul: false)
        var secretField = try password.readSequence(.context(2))
        let secret = String(utf16LE: try secretField.readOctetString(), stopAtNul: false)
        try password.throwIfNotEmpty()
        return (domain, user, secret)
    }

    private func readPairs(_ pairs: [UInt8]) throws {
        var position = 0
        while true {
            let id = NtlmAvId(rawValue: SecurityPrimitives.u16(pairs, position))
            let length = Int(SecurityPrimitives.u16(pairs, position + 2))
            if id == .endOfList {
                if pairs.count - position != 4 {
                    throw Complaint("Bytes behind the end of the AV pairs.")
                }

                return
            }

            clientAvPairs.append((id, Array(pairs[(position + 4)..<(position + 4 + length)])))
            position += 4 + length
        }
    }

    private static func readField(_ message: [UInt8], _ field: Int) throws -> [UInt8] {
        let length = Int(SecurityPrimitives.u16(message, field))
        let maximum = Int(SecurityPrimitives.u16(message, field + 2))
        let offset = Int(SecurityPrimitives.u32(message, field + 4))
        if maximum != length {
            throw Complaint("A field whose two lengths differ.")
        }

        return Array(message[offset..<offset + length])
    }

    private static func writeField(_ message: inout [UInt8], _ field: Int, _ data: [UInt8], _ offset: Int) {
        SecurityPrimitives.putU16(&message, field, UInt16(data.count))
        SecurityPrimitives.putU16(&message, field + 2, UInt16(data.count))
        SecurityPrimitives.putU32(&message, field + 4, UInt32(offset))
        message.replaceSubrange(offset..<offset + data.count, with: data)
    }

    private static func writePair(_ stream: inout [UInt8], _ id: NtlmAvId, _ value: [UInt8]) {
        stream.append(contentsOf: [UInt8(id.rawValue & 0xFF), UInt8(id.rawValue >> 8), UInt8(value.count & 0xFF), UInt8(value.count >> 8)])
        stream.append(contentsOf: value)
    }
}

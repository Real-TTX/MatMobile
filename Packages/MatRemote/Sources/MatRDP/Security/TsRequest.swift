// Matgate Mat.Remote/Rdp/Security/TsRequest.cs.

/// TSRequest (MS-CSSP 2.2.1), the one message CredSSP knows:
///
///   TSRequest ::= SEQUENCE {
///       version     [0] INTEGER,
///       negoTokens  [1] SEQUENCE OF SEQUENCE { negoToken [0] OCTET STRING } OPTIONAL,
///       authInfo    [2] OCTET STRING OPTIONAL,
///       pubKeyAuth  [3] OCTET STRING OPTIONAL,
///       errorCode   [4] INTEGER OPTIONAL,
///       clientNonce [5] OCTET STRING OPTIONAL }
///
/// Written as DER. Read with the laxer rules of BER, because nothing says every server's encoder is as strict
/// as DER - a longer form of a length does no harm. The parsing (DerReader, in place of the runtime's System.Formats.Asn1)
/// checks every length against the data; whatever it rejects leaves here as a CredSspError.
struct TsRequest {
    /// Far above anything NTLM needs (a few hundred bytes) and still nothing a server can exhaust memory with.
    static let maxLength = 64 * 1024

    var version: Int = 0

    /// The one token in negoTokens. The list could hold several; no implementation sends more than one, and
    /// the decoder refuses a second rather than guess which is meant.
    var negoToken: [UInt8]?

    var authInfo: [UInt8]?

    var pubKeyAuth: [UInt8]?

    /// An NTSTATUS. Servers write it as a signed 32-bit number, so 0xC000006D arrives as a negative INTEGER.
    var errorCode: UInt32?

    var clientNonce: [UInt8]?

    init(version: Int, negoToken: [UInt8]? = nil, authInfo: [UInt8]? = nil, pubKeyAuth: [UInt8]? = nil, errorCode: UInt32? = nil, clientNonce: [UInt8]? = nil) {
        self.version = version
        self.negoToken = negoToken
        self.authInfo = authInfo
        self.pubKeyAuth = pubKeyAuth
        self.errorCode = errorCode
        self.clientNonce = clientNonce
    }

    func encode() -> [UInt8] {
        let writer = DerWriter()
        writer.sequence {
            writer.sequence(.context(0)) {
                writer.writeInteger(Int64(Int32(truncatingIfNeeded: version)))
            }

            if let negoToken {
                writer.sequence(.context(1)) {
                    writer.sequence {
                        writer.sequence {
                            Self.writeOctets(writer, 0, negoToken)
                        }
                    }
                }
            }

            Self.writeOctets(writer, 2, authInfo)
            Self.writeOctets(writer, 3, pubKeyAuth)
            if let status = errorCode {
                writer.sequence(.context(4)) {
                    writer.writeInteger(Int64(Int32(bitPattern: status)))
                }
            }

            Self.writeOctets(writer, 5, clientNonce)
        }

        return writer.encode()
    }

    static func decode(_ message: [UInt8]) throws -> TsRequest {
        if message.count > maxLength {
            throw CredSspError("The server sent a CredSSP message that is far too long.")
        }

        do {
            var reader = DerReader(message)
            var fields = try reader.readSequence()
            try reader.throwIfNotEmpty()

            var version: Int?
            var negoToken: [UInt8]?
            var authInfo: [UInt8]?
            var pubKeyAuth: [UInt8]?
            var errorCode: UInt32?
            var clientNonce: [UInt8]?
            var seen = 0
            while fields.hasData {
                let tag = try fields.peekTag()
                if tag.tagClass != .contextSpecific || !tag.isConstructed {
                    throw CredSspError("The server sent a message that is not valid CredSSP.")
                }

                var field = try fields.readSequence(tag)
                if tag.number > 5 {
                    // A field of a later version of the protocol: nothing this client acts on.
                    continue
                }

                if seen & (1 << tag.number) != 0 {
                    throw CredSspError("The server sent a CredSSP message with the same field twice.")
                }

                seen |= 1 << tag.number
                switch tag.number {
                case 0:
                    guard let number = try field.tryReadInt32() else {
                        throw CredSspError("The server sent a CredSSP message with an impossible version.")
                    }

                    version = Int(number)
                case 1:
                    negoToken = try readNegoToken(&field)
                case 2:
                    authInfo = try field.readOctetString()
                case 3:
                    pubKeyAuth = try field.readOctetString()
                case 4:
                    // Four bytes with the top bit set (negative) or five with a leading zero - both are the same status.
                    guard let status = try field.tryReadInt64() else {
                        throw CredSspError("The server sent a CredSSP message with an impossible status.")
                    }

                    errorCode = UInt32(truncatingIfNeeded: status)
                default:
                    clientNonce = try field.readOctetString()
                }

                try field.throwIfNotEmpty()
            }

            guard let version else {
                throw CredSspError("The server sent a CredSSP message without a version.")
            }

            return TsRequest(version: version, negoToken: negoToken, authInfo: authInfo, pubKeyAuth: pubKeyAuth, errorCode: errorCode, clientNonce: clientNonce)
        } catch let error as DerError {
            throw CredSspError("The server sent a message that is not valid CredSSP.", cause: error)
        }
    }

    /// How long the TSRequest beginning with these bytes is in total, or 0 when the bytes do not yet show it.
    static func messageLength(_ start: [UInt8]) throws -> Int {
        if start.isEmpty {
            return 0
        }

        if start[0] != 0x30 {
            throw CredSspError("The server sent something that is not a CredSSP message.")
        }

        if start.count < 2 {
            return 0
        }

        let first = Int(start[1])
        if first < 0x80 {
            return 2 + first
        }

        // 0x80 alone would be a message without a stated end, which nobody sends and nobody could size.
        let lengthBytes = first & 0x7F
        if lengthBytes == 0 || lengthBytes > 4 {
            throw CredSspError("The server sent a CredSSP message with an impossible length.")
        }

        if start.count < 2 + lengthBytes {
            return 0
        }

        var length: Int64 = 0
        for i in 0..<lengthBytes {
            length = (length << 8) | Int64(start[2 + i])
        }

        let total = 2 + Int64(lengthBytes) + length
        if total > Int64(maxLength) {
            throw CredSspError("The server sent a CredSSP message that is far too long.")
        }

        return Int(total)
    }

    /// TSCredentials with a TSPasswordCreds inside (MS-CSSP 2.2.1.2): the credentials the server logs the user
    /// on with. Strings are UTF-16 without a terminator. The caller clears the result once it is encrypted.
    static func encodePasswordCredentials(domain: String, user: String, password: [UInt8]) -> [UInt8] {
        let passwordCredentials: Int64 = 1
        let domainBytes = domain.utf16LE
        let userBytes = user.utf16LE
        // Room for the inner TSPasswordCreds and the TSCredentials around them, headers included (at most 6 bytes per tag and length),
        // so the buffer that holds the password never moves.
        let writer = DerWriter(capacity: 2 * (domainBytes.count + userBytes.count + password.count) + 128)
        // Reset wipes the writer's own buffer, which held the password too.
        defer { writer.reset() }

        writer.sequence {
            writeOctets(writer, 0, domainBytes)
            writeOctets(writer, 1, userBytes)
            writeOctets(writer, 2, password)
        }

        var inner = writer.encode()
        defer { SecurityPrimitives.zeroMemory(&inner) }
        writer.reset()
        writer.sequence {
            writer.sequence(.context(0)) {
                writer.writeInteger(passwordCredentials)
            }

            writeOctets(writer, 1, inner)
        }

        return writer.encode()
    }

    private static func readNegoToken(_ field: inout DerReader) throws -> [UInt8] {
        var tokens = try field.readSequence()
        var token = try tokens.readSequence()
        var content = try token.readSequence(.context(0))
        let value = try content.readOctetString()
        try content.throwIfNotEmpty()
        try token.throwIfNotEmpty()
        if tokens.hasData {
            throw CredSspError("The server sent a CredSSP message with more than one authentication token.")
        }

        return value
    }

    // The fields are explicitly tagged: a constructed context-specific wrapper around the value itself.
    private static func writeOctets(_ writer: DerWriter, _ number: Int, _ value: [UInt8]?) {
        guard let value else { return }
        writer.sequence(.context(number)) {
            writer.writeOctetString(value)
        }
    }
}

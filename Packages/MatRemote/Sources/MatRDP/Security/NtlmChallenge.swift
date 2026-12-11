// Matgate Mat.Remote/Rdp/Security/NtlmChallenge.cs.

/// The CHALLENGE_MESSAGE of MS-NLMP 2.2.1.2, reduced to what a client needs from it. All of it comes from the
/// server and is taken as hostile: every offset and length is checked against the message before it is used.
struct NtlmChallenge {
    // Signature, type, TargetNameFields, flags, challenge, reserved, TargetInfoFields. Windows has sent all of
    // that since Vista; the shorter forms of NT and 2000 cannot carry what NTLMv2 with a session key needs.
    private static let headerLength = 48

    let flags: NtlmFlags

    let serverChallenge: [UInt8]

    /// The AV pairs in the order the server sent them, without the terminating MsvAvEOL.
    let targetInfo: [(id: NtlmAvId, value: [UInt8])]

    func find(_ id: NtlmAvId) -> [UInt8]? {
        for pair in targetInfo where pair.id == id {
            return pair.value
        }

        return nil
    }

    static func parse(_ message: [UInt8]) throws -> NtlmChallenge {
        if message.count < headerLength {
            throw NtlmError("The server's NTLM challenge is too short.")
        }

        if !message[0..<8].elementsEqual(NtlmClient.signature) || SecurityPrimitives.u32(message, 8) != 2 {
            throw NtlmError("The server did not answer with an NTLM challenge.")
        }

        let flags = NtlmFlags(rawValue: SecurityPrimitives.u32(message, 20))
        let serverChallenge = Array(message[24..<32])
        var targetInfo: [(id: NtlmAvId, value: [UInt8])] = []

        // Without the flag the two fields are to be ignored, whatever they contain.
        if flags.contains(.targetInfo) {
            let length = Int(SecurityPrimitives.u16(message, 40))
            let offset = SecurityPrimitives.u32(message, 44)
            if offset < UInt32(headerLength) || offset > UInt32(message.count) || length > message.count - Int(offset) {
                throw NtlmError("The target information of the server's NTLM challenge lies outside the message.")
            }

            var position = Int(offset)
            let end = position + length
            while position < end {
                if end - position < 4 {
                    throw NtlmError("The target information of the server's NTLM challenge is cut off.")
                }

                let id = NtlmAvId(rawValue: SecurityPrimitives.u16(message, position))
                let valueLength = Int(SecurityPrimitives.u16(message, position + 2))
                if id == .endOfList {
                    break
                }

                if valueLength > end - position - 4 {
                    throw NtlmError("The target information of the server's NTLM challenge is cut off.")
                }

                targetInfo.append((id, Array(message[(position + 4)..<(position + 4 + valueLength)])))
                position += 4 + valueLength
            }
        }

        return NtlmChallenge(flags: flags, serverChallenge: serverChallenge, targetInfo: targetInfo)
    }
}

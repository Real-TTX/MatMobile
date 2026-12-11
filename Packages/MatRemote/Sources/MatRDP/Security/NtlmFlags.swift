// Matgate Mat.Remote/Rdp/Security/NtlmFlags.cs.

/// The NegotiateFlags of MS-NLMP 2.2.2.5, as far as this client sets or reads them.
struct NtlmFlags: OptionSet, Hashable, Sendable, CustomStringConvertible {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    static let none: NtlmFlags = []
    static let unicode = NtlmFlags(rawValue: 0x0000_0001)
    static let oem = NtlmFlags(rawValue: 0x0000_0002)
    static let requestTarget = NtlmFlags(rawValue: 0x0000_0004)
    static let sign = NtlmFlags(rawValue: 0x0000_0010)
    static let seal = NtlmFlags(rawValue: 0x0000_0020)
    static let lmKey = NtlmFlags(rawValue: 0x0000_0080)
    static let ntlm = NtlmFlags(rawValue: 0x0000_0200)
    static let alwaysSign = NtlmFlags(rawValue: 0x0000_8000)
    static let targetTypeDomain = NtlmFlags(rawValue: 0x0001_0000)
    static let targetTypeServer = NtlmFlags(rawValue: 0x0002_0000)
    static let extendedSessionSecurity = NtlmFlags(rawValue: 0x0008_0000)
    static let targetInfo = NtlmFlags(rawValue: 0x0080_0000)
    static let version = NtlmFlags(rawValue: 0x0200_0000)
    static let key128 = NtlmFlags(rawValue: 0x2000_0000)
    static let keyExchange = NtlmFlags(rawValue: 0x4000_0000)
    static let key56 = NtlmFlags(rawValue: 0x8000_0000)

    // The names as the C# enum spells them, for messages ("Seal, Sign" - what [Flags] ToString gives).
    private static let names: [(NtlmFlags, String)] = [
        (.unicode, "Unicode"), (.oem, "Oem"), (.requestTarget, "RequestTarget"), (.sign, "Sign"), (.seal, "Seal"), (.lmKey, "LmKey"),
        (.ntlm, "Ntlm"), (.alwaysSign, "AlwaysSign"), (.targetTypeDomain, "TargetTypeDomain"), (.targetTypeServer, "TargetTypeServer"),
        (.extendedSessionSecurity, "ExtendedSessionSecurity"), (.targetInfo, "TargetInfo"), (.version, "Version"), (.key128, "Key128"),
        (.keyExchange, "KeyExchange"), (.key56, "Key56"),
    ]

    var description: String {
        if isEmpty { return "None" }
        var rest = rawValue
        var parts: [String] = []
        for (flag, name) in Self.names where contains(flag) {
            parts.append(name)
            rest &= ~flag.rawValue
        }
        // Bits without a name: .NET then gives the number alone.
        if rest != 0 { return String(rawValue) }
        return parts.joined(separator: ", ")
    }
}

/// The AvId values of MS-NLMP 2.2.2.1. A server may send any number, so this is not a closed enum.
struct NtlmAvId: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    let rawValue: UInt16

    init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    static let endOfList = NtlmAvId(rawValue: 0)
    static let netBiosComputerName = NtlmAvId(rawValue: 1)
    static let netBiosDomainName = NtlmAvId(rawValue: 2)
    static let dnsComputerName = NtlmAvId(rawValue: 3)
    static let dnsDomainName = NtlmAvId(rawValue: 4)
    static let dnsTreeName = NtlmAvId(rawValue: 5)
    static let flags = NtlmAvId(rawValue: 6)
    static let timestamp = NtlmAvId(rawValue: 7)
    static let singleHost = NtlmAvId(rawValue: 8)
    static let targetName = NtlmAvId(rawValue: 9)
    static let channelBindings = NtlmAvId(rawValue: 10)

    var description: String { "AvId(\(rawValue))" }
}

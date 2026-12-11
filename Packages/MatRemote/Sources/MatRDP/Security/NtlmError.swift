// Matgate Mat.Remote/Rdp/Security/NtlmException.cs.

/// Something is wrong with what the server sent in the NTLM exchange: a message that does not parse, a feature
/// this client insists on that the server did not grant, or a signature that does not verify.
public struct NtlmError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

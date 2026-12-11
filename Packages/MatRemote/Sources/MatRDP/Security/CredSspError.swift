// Matgate Mat.Remote/Rdp/Security/CredSspException.cs.

/// Network Level Authentication did not get through. The message is a sentence a person can be shown.
public struct CredSspError: Error, CustomStringConvertible {
    public let message: String

    /// True when the server turned down the user name or the password, so that asking for them again makes
    /// sense. False for everything another password would not change: an account that is locked or disabled,
    /// a server that is not the one it claims to be, a message that does not parse.
    public let isLogonFailure: Bool

    /// The NTSTATUS the server gave as its reason, when it gave one.
    public let status: UInt32?

    /// What led to it (the C#'s InnerException): an NtlmError, a broken connection, or nothing.
    public let cause: (any Error)?

    public init(_ message: String, isLogonFailure: Bool = false, status: UInt32? = nil, cause: (any Error)? = nil) {
        self.message = message
        self.isLogonFailure = isLogonFailure
        self.status = status
        self.cause = cause
    }

    public var description: String { message }

    /// As the RDP client passes it on (RdpClient.Connection.cs: `new RdpException(exception.Message, exception.IsLogonFailure, exception)`).
    public var rdpError: RdpError { RdpError(message, isLogonFailure: isLogonFailure) }
}

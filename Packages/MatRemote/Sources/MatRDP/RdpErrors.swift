import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpWire.cs: RdpException and RdpProtocolException. The byte reader and writer are MatRemoteCore's WireReader/WireWriter
// (ProtocolError for "the server's bytes do not hold what the protocol says").

/// What went wrong, as a sentence a person can read. `isLogonFailure`: the server refused the user name or the password, so asking for them again
/// makes sense. `kind` (not in the C#, which had only the sentence): what a session makes of it – the certificate refused, the network, a
/// cancel, a server that does not speak RDP as expected; `.other` for the rest.
public struct RdpError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let isLogonFailure: Bool
    public let kind: ScreenError.Kind

    public init(_ message: String, isLogonFailure: Bool = false, kind: ScreenError.Kind = .other) {
        self.message = message
        self.isLogonFailure = isLogonFailure
        self.kind = isLogonFailure ? .logonFailure : kind
    }

    public var description: String { message }

    /// As a session shows it.
    public var screenError: ScreenError { ScreenError(kind, message) }
}

extension WireReader {
    /// A reader for the RDP server's messages ("A message from the RDP server ended early.").
    static func rdp(_ data: [UInt8], from start: Int = 0, count: Int? = nil) -> WireReader {
        WireReader(data, from: start, count: count, endedEarly: "A message from the RDP server ended early.")
    }
}

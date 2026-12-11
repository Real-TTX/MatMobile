import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpWire.cs: RdpException and RdpProtocolException. The byte reader and writer are MatRemoteCore's WireReader/WireWriter
// (ProtocolError for "the server's bytes do not hold what the protocol says").

/// What went wrong, as a sentence a person can read. `isLogonFailure`: the server refused the user name or the password, so asking for them again
/// makes sense.
public struct RdpError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let isLogonFailure: Bool
    public init(_ message: String, isLogonFailure: Bool = false) {
        self.message = message
        self.isLogonFailure = isLogonFailure
    }
    public var description: String { message }
}

extension WireReader {
    /// A reader for the RDP server's messages ("A message from the RDP server ended early.").
    static func rdp(_ data: [UInt8], from start: Int = 0, count: Int? = nil) -> WireReader {
        WireReader(data, from: start, count: count, endedEarly: "A message from the RDP server ended early.")
    }
}

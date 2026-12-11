import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncException.cs: whatever goes wrong between MatGate and a VNC server ends here. The message is a sentence for the
// person in front of the screen: it is shown as it is.
//
// Swift: an error value with a kind, so that VncBackend can tell the host what to do (ask for the password again, a certificate, the network) –
// the C# backend made that out of the message.
public struct VncError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The password (or user name) was refused: asking again makes sense.
        case logonFailure
        /// The server's certificate was not trusted.
        case certificate
        /// Could not reach the server, or the connection broke.
        case network
        /// The server sent something that is not the protocol.
        case protocolError
    }

    public let message: String
    public let kind: Kind

    public init(_ message: String, kind: Kind = .protocolError) {
        self.message = message
        self.kind = kind
    }

    public var description: String { message }

    /// The same as the ScreenError of the session contract.
    public var screenError: ScreenError {
        switch kind {
        case .logonFailure: return ScreenError(.logonFailure, message)
        case .certificate: return ScreenError(.certificate, message)
        case .network: return ScreenError(.network, message)
        case .protocolError: return ScreenError(.protocolError, message)
        }
    }
}

/// A VncClient was used against its rules (connected twice, run before connecting) – C#'s InvalidOperationException.
public struct VncMisuse: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

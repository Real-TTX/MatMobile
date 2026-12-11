import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncOptions.cs.

/// The ways a server may pack a rectangle of pixels, by their number in the protocol.
public enum VncEncoding: Int32, Sendable, CaseIterable {
    case raw = 0
    case copyRect = 1
    case rre = 2
    case hextile = 5
    case tight = 7
    case zrle = 16

    var name: String {
        switch self {
        case .raw: return "Raw"
        case .copyRect: return "CopyRect"
        case .rre: return "Rre"
        case .hextile: return "Hextile"
        case .tight: return "Tight"
        case .zrle: return "Zrle"
        }
    }
}

/// How a VncClient reaches its server: a TCP connection that may later turn into TLS (VeNCrypt's X509 types). NetworkTransport.connect by
/// default; the tests hand in an in-memory pair.
public typealias VncConnector = @Sendable (_ host: String, _ port: Int, _ timeout: Duration, _ tls: TLSSettings?) async throws -> StartTLSStream

public struct VncOptions: Sendable {
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?

    /// For reaching the server and for every step of the handshake; the time a person takes to type a password does not count.
    public var connectTimeout: Duration

    /// Encodings in order of preference; nil = the default order. Lets a test force one decoder.
    public var encodings: [VncEncoding]?

    /// Where a server encrypts with a certificate (VeNCrypt's X509 types): who decides on that certificate (the host's trust: trust on first
    /// use, a warning when it changed). Nil: the X509 types count as not offered – MatGate never signs in over TLS with a certificate nobody
    /// checked. (C#: `ValidateCertificate`, off by default, which took any certificate; Matgate's connections decided on their own.)
    public var certificateCheck: CertificateCheck?

    /// How the connection is made.
    public var connector: VncConnector

    public init(host: String, port: Int = 5900, username: String? = nil, password: String? = nil, connectTimeout: Duration = .seconds(10),
                encodings: [VncEncoding]? = nil, certificateCheck: CertificateCheck? = nil, connector: VncConnector? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.connectTimeout = connectTimeout
        self.encodings = encodings
        self.certificateCheck = certificateCheck
        self.connector = connector ?? { host, port, timeout, tls in
            try await NetworkTransport.connect(host: host, port: port, timeout: timeout, tls: tls)
        }
    }
}

public struct VncCredentials: Sendable, Equatable {
    public var username: String?
    public var password: String
    public init(username: String?, password: String) {
        self.username = username
        self.password = password
    }
}

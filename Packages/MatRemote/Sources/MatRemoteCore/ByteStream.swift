import Foundation

/// A connection's bytes, both ways (the engines' `Stream`). Reads never return an empty array: the end of the stream throws `StreamClosed`.
/// One reader and one writer at a time (the engines have one read loop and one writer).
public protocol ByteStream: AnyObject, Sendable {
    /// Up to `max` bytes, at least one; waits until some arrive.
    func read(max: Int) async throws -> [UInt8]
    /// Exactly `count` bytes.
    func readExactly(_ count: Int) async throws -> [UInt8]
    /// Every byte written before it returns (handed to the system).
    func write(_ bytes: [UInt8]) async throws
    /// Closes both ways; pending reads throw `StreamClosed`.
    func close()
}

/// The other side closed the connection (or `close()` was called).
public struct StreamClosed: Error, Sendable, Equatable {
    public init() {}
}

public extension ByteStream {
    func readExactly(_ count: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            out.append(contentsOf: try await read(max: count - out.count))
        }
        return out
    }
}

/// What TLS showed of the server, for CredSSP and the person's decision.
public struct TLSPeer: Sendable, Equatable {
    /// The server's certificate, DER.
    public var certificate: [UInt8]
    /// The contents of the certificate's subjectPublicKey BIT STRING (for RSA: the PKCS#1 RSAPublicKey) – what .NET's
    /// `X509Certificate.GetPublicKey()` gives and CredSSP binds to (MS-CSSP 3.1.5).
    public var publicKey: [UInt8]
    public var info: CertificateInfo
    public init(certificate: [UInt8], publicKey: [UInt8], info: CertificateInfo) {
        self.certificate = certificate; self.publicKey = publicKey; self.info = info
    }
}

/// How a STARTTLS connection decides on the server's certificate: asked with what the server showed (and whether the system trusts it);
/// false refuses the connection.
public typealias CertificateCheck = @Sendable (CertificateInfo) async -> Bool

/// A TCP connection that may later turn into TLS on the same connection (RDP after X.224, VNC's VeNCrypt): the plaintext part goes through
/// `read`/`write` first, then `startTLS` – and from then on `read`/`write` are inside TLS. Made by `NetworkTransport.connect`.
public protocol StartTLSStream: ByteStream {
    /// Turns the connection into TLS. Only once, and only when it was opened with `tls:`.
    func startTLS() async throws -> TLSPeer
}

/// The settings of the TLS a connection may later start.
public struct TLSSettings: Sendable {
    /// The name the server is asked for (SNI) and the certificate is checked against.
    public var serverName: String
    /// The oldest TLS accepted (RDP servers: 1.2 nearly always; xrdp may offer 1.0 – it is refused).
    public var minimumTLS12: Bool
    /// The newest TLS offered is 1.2, not 1.3: for an RDP server whose certificate the system's TLS 1.3 refuses (Windows' own RDP certificate,
    /// `NetworkTransport.isTLSHandshakeFailure`).
    public var maximumTLS12: Bool
    public var check: CertificateCheck
    public init(serverName: String, minimumTLS12: Bool = true, maximumTLS12: Bool = false, check: @escaping CertificateCheck) {
        self.serverName = serverName; self.minimumTLS12 = minimumTLS12; self.maximumTLS12 = maximumTLS12; self.check = check
    }
}

/// What a connection carried so far, and its round trip as the system measured it – the numbers of a direct RDP or VNC session (a session on
/// Matgate reports its own `screen.stats`). Counted by `NetworkStream`; a stream of the tests has none.
public struct Traffic: Sendable, Equatable {
    /// Bytes read and written since the connection was opened.
    public var received: UInt64
    public var sent: UInt64
    /// The smoothed round trip in milliseconds since the last look; nil when the system did not say.
    public var rttMs: Double?
    public init(received: UInt64 = 0, sent: UInt64 = 0, rttMs: Double? = nil) {
        self.received = received; self.sent = sent; self.rttMs = rttMs
    }
}

/// A stream that counts its bytes (`NetworkStream`).
public protocol TrafficCounting: AnyObject, Sendable {
    /// The bytes so far and the round trip since the last call.
    func traffic() async -> Traffic
}

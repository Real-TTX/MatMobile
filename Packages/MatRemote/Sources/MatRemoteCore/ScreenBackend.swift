import Foundation

// The contract between a session view and a protocol – Matgate Mat.Remote/ScreenBackend.cs (IScreenHost, IScreenBackend) in Swift. A backend
// (local RDP, local VNC, a session on Matgate, the demo) keeps its picture in a Framebuffer, tells the host what happens (events), asks it for
// credentials and for trust in a certificate, and takes input from any thread without waiting for the network.

public enum MouseButton: Int, Sendable, Codable {
    case left = 0, middle, right, back, forward
}

/// Input as Matgate's engines take it (the browser's screen.input `t` = m, b, w, k, u, r).
public enum RemoteInput: Sendable, Equatable {
    /// The pointer, in the desktop's pixels.
    case move(x: Int, y: Int)
    case button(MouseButton, down: Bool)
    /// Windows wheel units, 120 a notch; dy > 0 = up (away from the user), dx > 0 = right.
    case wheel(dy: Int, dx: Int)
    /// A key: set-1 scancode with the E0 flag (RDP) and the X11 keysym (VNC); `altGr`: a character typed with AltGr (VNC releases Ctrl/AltR first).
    case key(scancode: UInt16, extended: Bool, keysym: UInt32, down: Bool, altGr: Bool = false)
    /// Typed text (the on-screen keyboard): RDP as Unicode events, VNC as keysyms.
    case text(String)
    /// Releases every key and button held.
    case releaseAll
}

public enum Quality: String, Sendable, Codable, CaseIterable {
    case auto, medium, low, fast
}

public enum CredentialField: String, Sendable, Hashable, Codable {
    case username, password, domain
}

public struct CredentialRequest: Sendable, Equatable {
    public var need: Set<CredentialField>
    public var userName: String
    public var domain: String
    /// The ones given before were refused.
    public var failed: Bool
    public init(need: Set<CredentialField>, userName: String = "", domain: String = "", failed: Bool = false) {
        self.need = need; self.userName = userName; self.domain = domain; self.failed = failed
    }
}

public struct Credentials: Sendable, Equatable {
    public var userName: String
    public var password: String
    public var domain: String
    /// Keep the password for this connection (the app's keychain; never for a session on Matgate).
    public var remember: Bool
    public init(userName: String, password: String, domain: String = "", remember: Bool = false) {
        self.userName = userName; self.password = password; self.domain = domain; self.remember = remember
    }
}

/// The certificate a server showed: what the person decides on (trust on first use, a warning when it changed).
public struct CertificateInfo: Sendable, Equatable {
    public var host: String
    public var port: Int
    /// SHA-256 of the DER, lowercase hex.
    public var sha256: String
    public var subject: String
    public var issuer: String
    /// Whether the system trusts it (a chain to a known root, the right name).
    public var systemTrusted: Bool
    public var der: [UInt8]
    public init(host: String, port: Int, sha256: String, subject: String, issuer: String, systemTrusted: Bool, der: [UInt8]) {
        self.host = host; self.port = port; self.sha256 = sha256; self.subject = subject; self.issuer = issuer
        self.systemTrusted = systemTrusted; self.der = der
    }
}

public enum TrustDecision: Sendable, Equatable {
    case trustAndRemember, trustOnce, reject
}

public struct CursorImage: Sendable, Equatable {
    public var hotX: Int, hotY: Int, width: Int, height: Int
    /// RGBA, R first, straight alpha, top-down.
    public var rgba: [UInt8]
    public init(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {
        self.hotX = hotX; self.hotY = hotY; self.width = width; self.height = height; self.rgba = rgba
    }
}

public struct BackendCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// The desktop can take another size while connected.
    public static let canResize = BackendCapabilities(rawValue: 1)
    public static let clipboardText = BackendCapabilities(rawValue: 2)
    public static let sound = BackendCapabilities(rawValue: 4)
    /// The quality changes while connected (else: on the next connect).
    public static let liveQuality = BackendCapabilities(rawValue: 8)
    /// Only watching: no input goes through (a session on Matgate with "Nur lesen").
    public static let watchOnly = BackendCapabilities(rawValue: 16)
    public static let secureAttention = BackendCapabilities(rawValue: 32)
}

public struct SessionStats: Sendable, Equatable {
    public var fps: Double
    public var kbps: Double
    /// Round trip in milliseconds, when known.
    public var rttMs: Double?
    /// Matgate's screen.stats (nil where the backend does not say): the way on from Matgate to the remote desktop (hostRtt), what one picture
    /// cost to make (agentMs), the encoder, the frames a second asked for (fpsLimit).
    public var hostRttMs: Double?
    public var agentMs: Double?
    public var encoder: String?
    public var fpsLimit: Double?
    public init(fps: Double = 0, kbps: Double = 0, rttMs: Double? = nil, hostRttMs: Double? = nil, agentMs: Double? = nil, encoder: String? = nil,
                fpsLimit: Double? = nil) {
        self.fps = fps; self.kbps = kbps; self.rttMs = rttMs
        self.hostRttMs = hostRttMs; self.agentMs = agentMs; self.encoder = encoder; self.fpsLimit = fpsLimit
    }
}

/// What a backend tells its host. Called on any thread; the host hops to its own.
public enum BackendEvent: Sendable, Equatable {
    /// The desktop has a new size (the framebuffer already has it).
    case resized(PixelSize)
    /// The pointer's shape; nil = the plain arrow.
    case cursor(CursorImage?)
    case cursorHidden(Bool)
    /// The server moved the pointer itself (desktop pixels).
    case pointerMoved(x: Int, y: Int)
    /// Text on the remote clipboard.
    case clipboardText(String)
    case capabilities(BackendCapabilities)
    /// A state worth a line in the view ("clipfailed", "nosound", …) with an optional message.
    case status(String, message: String?)
    case stats(SessionStats)
    /// Sound: interleaved 16-bit little-endian samples.
    case audio(pcm: [UInt8], rate: Int, channels: Int)
    case log(String)
}

/// Why a session ended.
public enum EndReason: Sendable, Equatable {
    case userClosed
    /// The remote side ended it (with its reason, when it said one).
    case remoteClosed(String?)
    /// The session is now shown somewhere else (RDP: another sign-in took it; Matgate: "taken").
    case taken
    case authFailed(String?)
    case certificateRejected
    case network(String)
    /// The Matgate account is no longer signed in.
    case signedOut
    case error(String)

    /// Whether reconnecting by itself makes sense.
    public var mayReconnect: Bool {
        switch self {
        case .network, .remoteClosed(nil): return true
        default: return false
        }
    }
}

/// An error to show as it is.
public struct ScreenError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        /// The user name or password was refused: asking again makes sense.
        case logonFailure
        case certificate
        /// Could not reach the host, or the connection broke.
        case network
        /// The other side does not speak the protocol as expected.
        case protocolError
        case cancelled
        case signedOut
        case other
    }
    public var kind: Kind
    public var message: String
    /// The system's code when the TLS handshake failed (`NWError.tls`), else nil – RDP falls back to TLS 1.2 on any of them
    /// (`NetworkTransport.isTLSHandshakeFailure`).
    public var tlsStatus: Int32?
    public init(_ kind: Kind, _ message: String, tlsStatus: Int32? = nil) { self.kind = kind; self.message = message; self.tlsStatus = tlsStatus }
    public var description: String { message }
}

public protocol ScreenHost: AnyObject, Sendable {
    /// Asks for what is missing to sign in; nil = cancelled.
    func credentials(_ request: CredentialRequest) async -> Credentials?
    /// A certificate to decide on (only asked when the system does not trust it, or when the backend wants every one checked).
    func trust(_ certificate: CertificateInfo) async -> TrustDecision
    /// Something happened (any thread).
    func event(_ event: BackendEvent)
}

public protocol ScreenBackend: AnyObject, Sendable {
    /// "rdp", "vnc", "matgate", "demo".
    var name: String { get }
    var framebuffer: Framebuffer { get }
    var capabilities: BackendCapabilities { get }
    /// Connects and signs in, asking the host where needed. Throws ScreenError.
    func connect(host: ScreenHost) async throws
    /// Runs until the session ends; returns why.
    func run() async -> EndReason
    /// Never blocks; ignored while not connected or watching only.
    func send(_ input: RemoteInput)
    /// The size the viewer wants (desktop pixels); ignored where the server cannot change it.
    func resize(to size: PixelSize)
    /// Puts text on the remote clipboard; `paste`: and presses Ctrl+V.
    func setClipboard(_ text: String, paste: Bool)
    /// Ctrl+Alt+Del.
    func secureAttention()
    /// Asks for the whole picture again (after the app comes back).
    func requestFullUpdate()
    func setQuality(_ quality: Quality)
    /// The bytes and the round trip of the connection, for the numbers in the picture.
    func traffic() async -> Traffic?
    /// Ends the session; `run` returns `.userClosed`.
    func close()
}

public extension ScreenBackend {
    func requestFullUpdate() {}
    func setQuality(_ quality: Quality) {}
    /// What the connection carried and its round trip (a direct RDP or VNC connection: `NetworkStream`); nil where the backend does not
    /// count (Matgate reports `.stats` itself, the demo invents none).
    func traffic() async -> Traffic? { nil }
}

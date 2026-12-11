import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpOptions.cs: what an RdpClient connects to and asks for, and what it tells whoever shows the session.

/// How the connection is made (tests hand in a stream of their own); nil = `NetworkTransport.connect`.
public typealias RdpConnector = @Sendable (_ host: String, _ port: Int, _ timeout: Duration, _ tls: TLSSettings) async throws -> StartTLSStream

public struct RdpOptions: Sendable {
    public var host: String

    public var port = 3389

    /// "user", "DOMAIN\user" or "user@domain"; a separate `domain` wins over one written into the name.
    public var userName = ""

    public var domain = ""

    public var password = ""

    /// The size asked for. The server decides; RdpClient.width and height say what it became.
    public var width = 1280

    public var height = 800

    /// Windows' keyboard layout id, e.g. 0x407 for German.
    public var keyboardLayout: UInt32 = 0x409

    /// RDP servers nearly always present a certificate they made themselves. True: any certificate is taken. False: `certificateCheck`
    /// decides (MatGate: the person, trust on first use) – without one, only a certificate the system trusts (the C#: `SslPolicyErrors.None`).
    public var ignoreCertificate = true

    /// Asked about the server's certificate when `ignoreCertificate` is false; false refuses the connection.
    public var certificateCheck: CertificateCheck?

    public var clientName = "Matgate"

    public var connectTimeout: Duration = .seconds(10)

    /// Whether the remote desktop should send its sound at all (the sound channel has to be added as well).
    public var sound = false

    /// Bits a pixel asked for: 32 is full colour, as every session had it; 16 (or 15, 24) asks for fewer colours – less for the server to draw
    /// and to send. The server decides; RdpClient.colorDepth says what it became.
    public var colorDepth = 32

    /// What the desktop may spend on looks (the Client Info's performanceFlags): 0x180 has smoothed fonts and desktop composition, and leaves
    /// wallpaper, animations and visual styles on. 0x01 no wallpaper, 0x02 no window contents while dragging, 0x04 no menu animations, 0x08 no
    /// visual styles, 0x20 no cursor shadow, 0x40 no blinking cursor, 0x80 smoothed fonts, 0x100 desktop composition.
    public var performanceFlags: UInt32 = 0x180

    /// Two or more: the desktop spans these monitors (Client Monitor Data, MS-RDPBCGR 2.2.1.3.6), at most 16; the desktop is then the rectangle
    /// around them. Fewer: one monitor of width by height.
    public var monitors: [RdpMonitor] = []

    /// How the connection is made; nil = NetworkTransport (not in the C#: the tests' seam).
    public var connector: RdpConnector?

    public init(host: String) {
        self.host = host
    }
}

/// One monitor of this device in its pixels; left and top place it among the others.
public struct RdpMonitor: Sendable, Equatable {
    public var left: Int
    public var top: Int
    public var width: Int
    public var height: Int
    public var primary: Bool
    public init(left: Int, top: Int, width: Int, height: Int, primary: Bool) {
        self.left = left; self.top = top; self.width = width; self.height = height; self.primary = primary
    }
}

/// What the session tells whoever shows it. All of these are called on the session's read loop: they must return quickly and must not call
/// back into the client in a way that waits for the server.
public protocol RdpHandler: AnyObject {
    /// A rectangle of the framebuffer changed (it is already in the Framebuffer, marked dirty).
    func updated(x: Int, y: Int, width: Int, height: Int)

    /// The desktop has a new size; the Framebuffer has it.
    func resized(width: Int, height: Int)

    /// The pointer's shape: RGBA, R first, straight alpha, top-down.
    func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8])

    func cursorHidden()

    func cursorDefault()

    /// The server moved the pointer by itself (MS-RDPBCGR: fast-path update 8, TS_FP_POINTERPOSATTRIBUTE; slow-path TS_PTRMSGTYPE_POSITION 3) –
    /// a program set it, or somebody else steers the session. In the desktop's pixels.
    func pointerMoved(x: Int, y: Int)
}

public extension RdpHandler {
    func pointerMoved(x: Int, y: Int) {}
}

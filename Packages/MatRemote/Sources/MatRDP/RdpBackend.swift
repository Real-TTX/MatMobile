import Foundation
import MatRemoteCore

// Matgate Mat.Remote/RdpBackend.cs: RDP for a screen session. THIS FILE IS THE INTERFACE STUB of 11.12.2026 – the rdp-core lane replaces the body with
// the port of RdpClient (+Connection, +Session, +Input) and RdpBackend.cs and keeps this public API, so the app can be built against it meanwhile.
public final class RdpBackend: ScreenBackend, @unchecked Sendable {
    /// Where to connect and with what (C#: ScreenTarget + RdpOptions). Empty user name or password = none given (the host is asked).
    public struct Target: Sendable {
        public var host: String
        public var port: Int
        /// "user", "DOMAIN\user" or "user@domain"; a separate `domain` wins over one written into the name.
        public var userName: String
        public var password: String
        public var domain: String
        /// Windows' keyboard layout id (KLID), e.g. 0x407 German.
        public var keyboardLayout: UInt32
        /// "fast" asks for 16 bits a pixel and fewer looks (performance flags 0x6F); the others 32 bits.
        public var quality: Quality
        /// "auto" (the viewer's size, resized live through DisplayControl), "native" (as the server likes) or "WxH".
        public var resolution: String
        /// True: every certificate is accepted without asking (connections imported with ignoreCertificate). False: the host decides
        /// (`ScreenHost.trust`, trust on first use).
        public var ignoreCertificate: Bool
        /// The name the server sees for this device.
        public var clientName: String
        /// Whether the remote desktop sends its sound (rdpsnd).
        public var sound: Bool

        public init(host: String, port: Int = 3389, userName: String = "", password: String = "", domain: String = "",
                    keyboardLayout: UInt32 = 0x407, quality: Quality = .auto, resolution: String = "auto",
                    ignoreCertificate: Bool = false, clientName: String = "MatGate", sound: Bool = false) {
            self.host = host; self.port = port; self.userName = userName; self.password = password; self.domain = domain
            self.keyboardLayout = keyboardLayout; self.quality = quality; self.resolution = resolution
            self.ignoreCertificate = ignoreCertificate; self.clientName = clientName; self.sound = sound
        }
    }

    public let name = "rdp"
    public let framebuffer = Framebuffer()
    private let target: Target
    private let initialSize: PixelSize
    private let connectTimeout: Duration

    /// `initialSize`: the viewer's size in desktop pixels (used when `resolution` is "auto"; else 1280×800 or the WxH asked for).
    public init(target: Target, initialSize: PixelSize, connectTimeout: Duration = .seconds(10)) {
        self.target = target
        self.initialSize = initialSize
        self.connectTimeout = connectTimeout
    }

    public var capabilities: BackendCapabilities { [.clipboardText, .secureAttention] }

    public func connect(host: ScreenHost) async throws {
        throw ScreenError(.other, "RDP is not built yet.")
    }

    public func run() async -> EndReason { .error("RDP is not built yet.") }
    public func send(_ input: RemoteInput) {}
    public func resize(to size: PixelSize) {}
    public func setClipboard(_ text: String, paste: Bool) {}
    public func secureAttention() {}
    public func close() {}
}

import Foundation
import MatRemoteCore

// Matgate Mat.Remote/VncBackend.cs: VNC for a screen session – MatGate's own VNC client plus what a viewer needs around it: asking for the
// password, the text clipboard, and a desktop that follows the viewer's window where the server can do that.
public final class VncBackend: ScreenBackend, VncHandler, @unchecked Sendable {
    static let controlLeft: UInt32 = 0xFFE3
    static let altLeft: UInt32 = 0xFFE9
    static let altRight: UInt32 = 0xFFEA
    static let level3Shift: UInt32 = 0xFE03

    /// Where to connect and with what (C#: ScreenTarget). Empty user name or password = none given.
    public struct Target: Sendable {
        public var host: String
        public var port: Int
        public var userName: String
        public var password: String
        public init(host: String, port: Int = 5900, userName: String = "", password: String = "") {
            self.host = host; self.port = port; self.userName = userName; self.password = password
        }
    }

    public let name = "vnc"
    public let framebuffer = Framebuffer()

    private let target: Target
    private let connector: VncConnector?
    private let connectTimeout: Duration
    private let lock = NSLock()
    private weak var host: ScreenHost?
    private var client: VncClient?
    private var keysDown: [UInt32] = []
    private var x = 0
    private var y = 0
    private var buttons = 0
    private var wheelY = 0
    private var wheelX = 0
    private var wantWidth = 0
    private var wantHeight = 0
    private var askedWidth = 0
    private var askedHeight = 0
    private var askedAt: ContinuousClock.Instant?
    private var userClosed = false
    private var cursorHidden = false
    private var toldCanResize = false

    /// `connector`: how the connection is made (tests); nil = NetworkTransport.
    public init(target: Target, connectTimeout: Duration = .seconds(10), connector: VncConnector? = nil) {
        self.target = target
        self.connector = connector
        self.connectTimeout = connectTimeout
    }

    // VNC knows text on the clipboard and nothing else, and has no sound; True colour, 8 bits for each of red, green and blue, whatever the
    // quality: fewer colours would need every decoder to read other pixel formats.
    public var capabilities: BackendCapabilities {
        var capabilities: BackendCapabilities = [.clipboardText, .secureAttention]
        if currentClient?.canResize == true { capabilities.insert(.canResize) }
        return capabilities
    }

    /// Bytes that came from the server.
    public var bytesReceived: Int64 { currentClient?.bytesReceived ?? 0 }

    private var currentClient: VncClient? { lock.withLock { client } }

    public func traffic() async -> Traffic? {
        await currentClient?.traffic()
    }

    public func connect(host: ScreenHost) async throws {
        lock.withLock { self.host = host }
        let options = VncOptions(
            host: target.host,
            port: target.port > 0 ? target.port : 5900,
            username: target.userName.isEmpty ? nil : target.userName,
            password: target.password.isEmpty ? nil : target.password,
            connectTimeout: connectTimeout,
            // VeNCrypt's certificates: the person decides (trust on first use, a warning when it changed) – never one nobody checked.
            certificateCheck: { [weak host] info in
                guard let host else { return false }
                return await host.trust(info) != .reject
            },
            connector: connector)
        // The client keeps its handler; the backend keeps the client. Swift counts references, so the client gets a stand-in that does not keep
        // the backend – else neither (nor the framebuffer) would ever be freed. (C#'s garbage collector took care of that cycle.)
        let client = VncClient(options: options, handler: HandlerProxy(self), framebuffer: framebuffer, log: { [weak host] message in
            host?.event(.log(message))
        })
        lock.withLock { self.client = client }
        do {
            try await client.connect()
        } catch let error as VncError {
            await client.dispose()
            throw error.screenError
        } catch is CancellationError {
            await client.dispose()
            throw ScreenError(.cancelled, "The connection was cancelled.")
        } catch {
            await client.dispose()
            throw ScreenError(.other, "\(error)")
        }

        if lock.withLock({ userClosed }) { client.close() }
        host.event(.resized(PixelSize(width: client.width, height: client.height)))
        host.event(.capabilities(capabilities))
    }

    public func run() async -> EndReason {
        guard let client = currentClient else { return .error("The VNC session was not connected.") }
        let following = Task.detached { [weak self] in await self?.followSize(client) }
        defer { following.cancel() }
        do {
            try await client.run()
            return lock.withLock({ userClosed }) ? .userClosed : .remoteClosed(nil)
        } catch let error as VncError {
            if lock.withLock({ userClosed }) { return .userClosed }
            return error.kind == .network ? .network(error.message) : .error(error.message)
        } catch {
            return lock.withLock({ userClosed }) ? .userClosed : .error("\(error)")
        }
    }

    public func close() {
        let client: VncClient? = lock.withLock {
            userClosed = true
            return self.client
        }
        client?.close()
    }

    // ---- from the client ------------------------------------------------------------------------------------------------------------------

    public func updated(x: Int, y: Int, width: Int, height: Int) {
        // The framebuffer has it, marked dirty: the renderer takes it from there.
    }

    public func resized(width: Int, height: Int) {
        host?.event(.resized(PixelSize(width: width, height: height)))
    }

    public func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {
        guard let host else { return }
        if width == 0 || height == 0 {
            lock.withLock { cursorHidden = true }
            host.event(.cursorHidden(true))
            return
        }

        if lock.withLock({ () -> Bool in defer { cursorHidden = false }; return cursorHidden }) {
            host.event(.cursorHidden(false))
        }
        host.event(.cursor(CursorImage(hotX: hotX, hotY: hotY, width: width, height: height, rgba: rgba)))
    }

    public func clipboardText(_ text: String) {
        host?.event(.clipboardText(text))
    }

    public func credentials(needUsername: Bool, failed: Bool) async -> VncCredentials? {
        guard let host else { return nil }
        let need: Set<CredentialField> = needUsername ? [.username, .password] : [.password]
        guard let answer = await host.credentials(CredentialRequest(need: need, userName: target.userName, failed: failed)) else { return nil }
        return VncCredentials(username: answer.userName.isEmpty ? nil : answer.userName, password: answer.password)
    }

    // ---- the size of the viewer's window --------------------------------------------------------------------------------------------------

    public func resize(to size: PixelSize) {
        lock.withLock {
            wantWidth = size.width
            wantHeight = size.height
        }
    }

    // The window has another size than the desktop: the server is asked to follow (it can once it has told its screen layout – not every VNC
    // server does). A new size at most every 300 ms, the same one again only after a while.
    private func followSize(_ client: VncClient) async {
        let clock = ContinuousClock()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }

            let canResize = client.canResize
            if canResize != lock.withLock({ toldCanResize }) {
                lock.withLock { toldCanResize = canResize }
                host?.event(.capabilities(capabilities))
            }

            let (width, height) = lock.withLock { (wantWidth, wantHeight) }
            if width <= 0 || !canResize || (client.width == width && client.height == height) { continue }

            let now = clock.now
            let ask: Bool = lock.withLock {
                let fresh = width != askedWidth || height != askedHeight
                if let askedAt, now - askedAt <= .milliseconds(fresh ? 300 : 5000) { return false }
                askedWidth = width
                askedHeight = height
                askedAt = now
                return true
            }
            if ask { client.requestSize(width: width, height: height) }
        }
    }

    // ---- mouse and keyboard ---------------------------------------------------------------------------------------------------------------

    public func send(_ input: RemoteInput) {
        guard let client = currentClient else { return }
        switch input {
        case let .move(x, y):
            let buttons: Int = lock.withLock {
                self.x = x
                self.y = y
                return self.buttons
            }
            client.pointer(x: x, y: y, buttonMask: buttons)
        case let .button(button, down):
            let mask: Int
            switch button {
            case .left: mask = 1
            case .middle: mask = 2
            case .right: mask = 4
            default: mask = 0
            }
            let (x, y, buttons): (Int, Int, Int) = lock.withLock {
                self.buttons = down ? self.buttons | mask : self.buttons & ~mask
                return (self.x, self.y, self.buttons)
            }
            client.pointer(x: x, y: y, buttonMask: buttons)
        case let .wheel(dy, dx):
            wheel(client, vertical: true, dy, up: 8, down: 16)
            wheel(client, vertical: false, dx, up: 64, down: 32)
        case let .key(_, _, keysym, down, altGr):
            if keysym == 0 { return }
            if down && altGr {
                // A character typed with AltGr: the keysym says it all – the Ctrl+Alt a Windows keyboard reports for AltGr must not turn it into a
                // shortcut on the server.
                for modifier in [Self.controlLeft, Self.altRight, Self.level3Shift] where lock.withLock({ keysDown.contains(modifier) }) {
                    key(client, modifier, down: false)
                }
            }
            key(client, keysym, down: down)
        case let .text(text):
            // One keysym per Unicode scalar (C# went by UTF-16 units and sent the halves of a surrogate pair). Latin-1 has keysyms of its own;
            // everything else is "Unicode keysym".
            for scalar in text.unicodeScalars {
                let value = scalar.value
                tap(client, value < 0x100 ? value : 0x0100_0000 | value)
            }
        case .releaseAll:
            let held = lock.withLock { keysDown }
            for key in held {
                self.key(client, key, down: false)
            }
            let (x, y): (Int, Int) = lock.withLock {
                buttons = 0
                wheelX = 0
                wheelY = 0
                return (self.x, self.y)
            }
            client.pointer(x: x, y: y, buttonMask: 0)
        }
    }

    private func key(_ client: VncClient, _ keysym: UInt32, down: Bool) {
        lock.withLock {
            if down {
                if keysDown.count < 64 && !keysDown.contains(keysym) { keysDown.append(keysym) }
            } else {
                keysDown.removeAll { $0 == keysym }
            }
        }
        client.key(keysym, down: down)
    }

    private func tap(_ client: VncClient, _ keysym: UInt32) {
        key(client, keysym, down: true)
        key(client, keysym, down: false)
    }

    // The wheel is two more mouse buttons in VNC: a click per notch of 120. What is less than a notch is kept for the next step (a trackpad sends
    // small steps; C# made a whole notch of every one), at most 10 notches a step.
    private func wheel(_ client: VncClient, vertical: Bool, _ value: Int, up: Int, down: Int) {
        if value == 0 { return }
        let (notches, x, y, buttons): (Int, Int, Int, Int) = lock.withLock {
            var total = (vertical ? wheelY : wheelX) + value
            let notches = total / 120
            total -= notches * 120
            if vertical { wheelY = total } else { wheelX = total }
            return (notches, self.x, self.y, self.buttons)
        }
        if notches == 0 { return }

        let button = notches > 0 ? up : down
        for _ in 0..<min(abs(notches), 10) {
            client.pointer(x: x, y: y, buttonMask: buttons | button)
            client.pointer(x: x, y: y, buttonMask: buttons)
        }
    }

    public func secureAttention() {
        guard let client = currentClient else { return }
        key(client, Self.controlLeft, down: true)
        key(client, Self.altLeft, down: true)
        tap(client, 0xFFFF)
        key(client, Self.altLeft, down: false)
        key(client, Self.controlLeft, down: false)
    }

    // ---- the clipboard --------------------------------------------------------------------------------------------------------------------

    public func setClipboard(_ text: String, paste: Bool) {
        guard let client = currentClient else { return }
        client.setClipboardText(text)
        if paste {
            // Ctrl+V on the remote desktop.
            key(client, Self.controlLeft, down: true)
            tap(client, 0x76)
            key(client, Self.controlLeft, down: false)
        }
    }

    public func requestFullUpdate() {
        currentClient?.requestRefresh()
    }
}

/// The handler the backend hands its VncClient: everything goes on to the backend, which it does not keep alive.
private final class HandlerProxy: VncHandler, @unchecked Sendable {
    private weak var backend: VncBackend?

    init(_ backend: VncBackend) { self.backend = backend }

    func updated(x: Int, y: Int, width: Int, height: Int) {
        backend?.updated(x: x, y: y, width: width, height: height)
    }

    func resized(width: Int, height: Int) {
        backend?.resized(width: width, height: height)
    }

    func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {
        backend?.cursor(hotX: hotX, hotY: hotY, width: width, height: height, rgba: rgba)
    }

    func clipboardText(_ text: String) {
        backend?.clipboardText(text)
    }

    func credentials(needUsername: Bool, failed: Bool) async -> VncCredentials? {
        await backend?.credentials(needUsername: needUsername, failed: failed)
    }
}

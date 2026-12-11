import Foundation
import MatRemoteCore

/// "Sitzung auf Matgate" (ThixGate MatgateScreen, Matgate's docs/thixgate-plan.md stage 3): the remote desktop runs in Matgate – with Matgate's
/// login, the one only Matgate knows – and this backend shows it. It is a ScreenBackend like the engines' own RDP and VNC clients, so the session
/// view does not know the difference. The WebSocket (`/app/api/screen/<connection>`) speaks Matgate's screen protocol (ScreenWire: frames of a
/// 4-byte header length, a JSON header and a payload); the picture comes as "screen.tiles" – pieces of the screen, BGRX rows in zlib – each
/// acknowledged at once, which paces Matgate. Keys and pointer go as "screen.input" in the engine's own form; for a connection the user may only
/// watch, Matgate passes nothing on (and this backend sends nothing). Matgate asks for a login it does not have ("screen.auth"): the answer goes to
/// Matgate, never into the app's keychain. The clipboard as text both ways; the quality and the size change while it runs ("screen.config").
/// Sound is not asked for this round. The session ends with the socket.
public final class MatgateScreenBackend: ScreenBackend, @unchecked Sendable {
    public let name = "matgate"
    public let framebuffer = Framebuffer()
    public let url: URL
    private let channel: ScreenChannel
    private let lock = NSLock()
    private let configQueue = DispatchQueue(label: "info.schmoldt.matgate.screen-config")

    private var host: ScreenHost?
    private var reading: Task<Void, Never>?
    private var ready = false
    private var readyWaiter: CheckedContinuation<Void, Error>?
    private var readyFailure: ScreenError?
    private var endReason: EndReason?
    private var endWaiters: [CheckedContinuation<EndReason, Never>] = []
    private var closing = false
    private var _watchOnly = false
    private var _colours = 0
    private var _received: Int64 = 0
    private var authCancelled = false
    private var fit: PixelSize
    private var resizeGeneration = 0
    private var pendingFit: PixelSize?

    /// How long a new size waits for the next one (a window being dragged, the device turning) before Matgate is asked.
    public static let resizeDelay: Duration = .milliseconds(400)

    /// A session of the connection `connection` (its id in Matgate's library) on the Matgate at `server` (https://… or http://…, with a path
    /// base if it has one), signed in with the device token `token` (mgd_…), sized for `fit` (the view in desktop pixels; zero = Matgate's
    /// default).
    public convenience init(server: URL, connection: String, token: String, quality: Quality = .auto, resolution: String = "auto",
                            fit: PixelSize) {
        let url = Self.screenURL(server: server, connection: connection, quality: quality, resolution: resolution,
                                 fitWidth: fit.width, fitHeight: fit.height)
        self.init(url: url, channel: WebSocketChannel(url: url, token: token), fit: fit)
    }

    /// Over any channel (the tests' fake).
    public init(url: URL, channel: ScreenChannel, fit: PixelSize = .zero) {
        self.url = url
        self.channel = channel
        self.fit = fit
    }

    /// `wss://<server>/app/api/screen/<connection>?quality=&resolution=&fitWidth=&fitHeight=` (ThixGate's ScreenUri): https becomes wss,
    /// anything else ws.
    public static func screenURL(server: URL, connection: String, quality: Quality, resolution: String, fitWidth: Int, fitHeight: Int) -> URL {
        var base = server.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        // The id is ONE path segment (C#: a Guid): a "/" or "?" in it must not reach another endpoint.
        var segment = CharacterSet.urlPathAllowed
        segment.remove(charactersIn: "/;")
        var components = URLComponents(string: base + "/app/api/screen/" + (connection.addingPercentEncoding(withAllowedCharacters: segment) ?? ""))!
        components.queryItems = [
            URLQueryItem(name: "quality", value: quality.rawValue),
            URLQueryItem(name: "resolution", value: resolution),
            URLQueryItem(name: "fitWidth", value: String(max(0, fitWidth))),
            URLQueryItem(name: "fitHeight", value: String(max(0, fitHeight))),
        ]
        components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components.url!
    }

    // MARK: - What the session view reads

    /// Only to watch: Matgate passes no key and no pointer on (screen.ready's watchOnly).
    public var watchOnly: Bool { lock.withLock { _watchOnly } }

    /// Bits a pixel as the remote desktop sends them (screen.ready's colours).
    public var colourDepth: Int { lock.withLock { _colours } }

    /// Bytes of Matgate's messages (the picture comes compressed).
    public var bytesReceived: Int64 { lock.withLock { _received } }

    public var capabilities: BackendCapabilities {
        lock.withLock { Self.capabilities(watchOnly: _watchOnly) }
    }

    static func capabilities(watchOnly: Bool) -> BackendCapabilities {
        // While watching Matgate takes only ack, key, config, audio and auth: the size and the quality still change.
        watchOnly ? [.canResize, .liveQuality, .watchOnly] : [.canResize, .liveQuality, .clipboardText, .secureAttention]
    }

    // MARK: - Connecting and running

    public func connect(host: ScreenHost) async throws {
        lock.withLock { self.host = host }
        try await withTaskCancellationHandler {
            do {
                try await channel.open()
            } catch {
                // Refused before the session began (401, 404, 429, 502, no network): a `run` returns the same.
                let failure = error as? ScreenError ?? ScreenError(.network, "\(error)")
                finish(Self.endReason(for: failure), failure)
                throw failure
            }
            let task = Task { [weak self] in
                guard let self else { return }
                await self.read()
            }
            lock.withLock { reading = task }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let settled: Result<Void, Error>? = lock.withLock {
                    if ready { return .success(()) }
                    if let readyFailure { return .failure(readyFailure) }
                    readyWaiter = continuation
                    return nil
                }
                if let settled { continuation.resume(with: settled) }
            }
        } onCancel: {
            self.close()
        }
    }

    static func endReason(for error: ScreenError) -> EndReason {
        switch error.kind {
        case .signedOut: return .signedOut
        case .cancelled: return .userClosed
        case .network: return .network(error.message)
        case .certificate: return .certificateRejected
        case .logonFailure: return .authFailed(error.message)
        case .protocolError, .other: return .error(error.message)
        }
    }

    public func run() async -> EndReason {
        await withCheckedContinuation { (continuation: CheckedContinuation<EndReason, Never>) in
            let ended: EndReason? = lock.withLock {
                if let endReason { return endReason }
                endWaiters.append(continuation)
                return nil
            }
            if let ended { continuation.resume(returning: ended) }
        }
    }

    public func close() {
        lock.withLock { closing = true }
        finish(.userClosed, ScreenError(.cancelled, "The session was closed."))
        channel.close()
    }

    // MARK: - To Matgate

    public func send(_ input: RemoteInput) {
        guard lock.withLock({ ready && !_watchOnly && endReason == nil }) else { return }
        post("screen.input", Self.inputData(input))
    }

    /// The browser's screen.input (AgentScreenPage): m {x,y}, b {b,d}, w {dy,dx}, k {s,e,d,ks,ag}, u {text}, r {}.
    public static func inputData(_ input: RemoteInput) -> [String: ScreenJSON] {
        switch input {
        case .move(let x, let y):
            return ["t": "m", "x": .int(Int64(x)), "y": .int(Int64(y))]
        case .button(let button, let down):
            return ["t": "b", "b": .int(Int64(button.rawValue)), "d": .bool(down)]
        case .wheel(let dy, let dx):
            return ["t": "w", "dy": .int(Int64(dy)), "dx": .int(Int64(dx))]
        case .key(let scancode, let extended, let keysym, let down, let altGr):
            return ["t": "k", "s": .int(Int64(scancode)), "e": .bool(extended), "d": .bool(down), "ks": .int(Int64(keysym)), "ag": .bool(down && altGr)]
        case .text(let text):
            return ["t": "u", "text": .string(text)]
        case .releaseAll:
            return ["t": "r"]
        }
    }

    /// Matgate resizes the remote desktop (RDP: Display Control, VNC: SetDesktopSize) and answers with screen.monitor and a key tile. Sizes
    /// that come quickly one after the other are sent once, the last one, after `resizeDelay`.
    public func resize(to size: PixelSize) {
        guard !size.isEmpty else { return }
        let generation: Int = lock.withLock {
            resizeGeneration += 1
            return resizeGeneration
        }
        configQueue.asyncAfter(deadline: .now() + .milliseconds(WebSocketChannel.milliseconds(Self.resizeDelay))) { [weak self] in
            self?.sendFit(size, generation: generation)
        }
    }

    private func sendFit(_ size: PixelSize, generation: Int) {
        let send: Bool = lock.withLock {
            guard generation == resizeGeneration, endReason == nil else { return false }
            // Before screen.ready Matgate drops it: it goes when the session is there. Back at the size of the address = nothing to send
            // (an earlier size held must not go either).
            guard ready else {
                pendingFit = size == fit ? nil : size
                return false
            }
            guard size != fit else { return false }
            fit = size
            return true
        }
        if send { postFit(size) }
    }

    private func postFit(_ size: PixelSize) {
        post("screen.config", ["resolution": "auto", "fitWidth": .int(Int64(size.width)), "fitHeight": .int(Int64(size.height))])
    }

    public func setClipboard(_ text: String, paste: Bool) {
        guard lock.withLock({ ready && !_watchOnly && endReason == nil }) else { return }
        post("screen.clip.set", ["kind": "text", "paste": .bool(paste)], payload: Array(text.utf8))
    }

    public func secureAttention() {
        guard lock.withLock({ ready && !_watchOnly && endReason == nil }) else { return }
        post("screen.sas", [:])
    }

    /// A whole key tile again (after the app comes back).
    public func requestFullUpdate() {
        post("screen.key", [:])
    }

    /// Another picture quality while the session runs: Matgate changes its pace at once.
    public func setQuality(_ quality: Quality) {
        post("screen.config", ["quality": .string(quality.rawValue)])
    }

    private func post(_ op: String, _ data: [String: ScreenJSON], payload: [UInt8] = []) {
        if lock.withLock({ endReason != nil }) { return }
        channel.send(ScreenWire.encode(op, data, payload: payload))
    }

    // MARK: - Matgate's messages

    private func read() async {
        var reason = EndReason.remoteClosed(nil)
        var failure = ScreenError(.other, "Matgate ended the session.")
        do {
            while true {
                guard let message = try await channel.receive() else { break }
                lock.withLock { _received += Int64(message.count) }
                let decoded = try ScreenWire.decode(message)
                if decoded.op == "screen.ended" {
                    if let message = decoded.data.text("message") {
                        reason = .remoteClosed(message)
                        failure = ScreenError(.other, message)
                    } else if decoded.data.text("reason") == "taken" {
                        reason = .taken
                        failure = ScreenError(.other, "The session is now shown somewhere else.")
                    }
                    break
                }
                if decoded.op == "screen.error" {
                    let message = decoded.data.text("message") ?? "Matgate could not open the session."
                    let cancelled = lock.withLock { authCancelled }
                    failure = ScreenError(cancelled ? .cancelled : .other, message)
                    // The user cancelled the login: the session ends as closed by the user, as a cancelled connect does (endReason(for:)).
                    reason = Self.endReason(for: failure)
                    break
                }
                try handle(decoded)
            }
        } catch {
            if !lock.withLock({ closing }) {
                let detail = (error as? ScreenError)?.message ?? (error as? ProtocolError)?.message ?? "\(error)"
                reason = .network("The connection to Matgate broke (\(detail)).")
                failure = ScreenError(.network, "The connection to Matgate broke (\(detail)).")
            }
        }
        if lock.withLock({ closing }) {
            reason = .userClosed
        }
        finish(reason, failure)
        channel.close()
    }

    private func handle(_ message: ScreenMessage) throws {
        let data = message.data
        switch message.op {
        case "screen.ready":
            let watchOnly = data.flag("watchOnly")
            let resized = TileDecoder.allocate(framebuffer, width: data.number("width"), height: data.number("height"))
            let (waiter, fitLater): (CheckedContinuation<Void, Error>?, PixelSize?) = lock.withLock {
                _watchOnly = watchOnly
                _colours = data.number("colours")
                ready = true
                let waiter = readyWaiter
                readyWaiter = nil
                let fitLater = pendingFit
                pendingFit = nil
                if let fitLater { fit = fitLater }
                return (waiter, fitLater)
            }
            if let resized { emit(.resized(resized)) }
            emit(.capabilities(Self.capabilities(watchOnly: watchOnly)))
            waiter?.resume()
            if let fitLater { postFit(fitLater) }
        case "screen.monitor":
            if let resized = TileDecoder.allocate(framebuffer, width: data.number("width"), height: data.number("height")) {
                emit(.resized(resized))
            }
        case "screen.tiles":
            // Acknowledged whatever became of it: Matgate holds back once too many are unacknowledged.
            defer { post("screen.ack", ["seq": .int(data["seq"]?.integer ?? 0)]) }
            let outcome = try TileDecoder.apply(data, payload: message.payload, to: framebuffer)
            if let resized = outcome.resized { emit(.resized(resized)) }
        case "screen.cursor":
            if data.text("format") == "rgba" {
                let (width, height) = (data.number("width"), data.number("height"))
                // width * height * 4 of two Int32 numbers can pass Int64 (C# wraps, Swift traps): only a product that fits is a picture.
                let (pixels, overflowed) = width.multipliedReportingOverflow(by: height)
                let (count, overflowed4) = pixels.multipliedReportingOverflow(by: 4)
                if width > 0, height > 0, !overflowed, !overflowed4, message.payload.count >= count {
                    emit(.cursor(CursorImage(hotX: data.number("x"), hotY: data.number("y"), width: width, height: height,
                                             rgba: Array(message.payload[0..<count]))))
                }
            } else {
                emit(.cursor(nil))
            }
        case "screen.pointer":
            if data.flag("server") {
                // The remote desktop moved the pointer itself.
                emit(.pointerMoved(x: data.number("x"), y: data.number("y")))
            } else {
                emit(.cursorHidden(data["visible"] == .bool(false) || data["visible"] == .int(0)))
            }
        case "screen.audio":
            if message.payload.count >= 4 {
                emit(.audio(pcm: message.payload, rate: 48000, channels: 2))
            }
        case "screen.status":
            emit(.status(data.text("state") ?? "", message: data.text("message")))
        case "screen.stats":
            emit(.stats(SessionStats(fps: data["fps"]?.number ?? 0, kbps: data["kbps"]?.number ?? 0, rttMs: data["rtt"]?.number,
                                     hostRttMs: data["hostRtt"]?.number, agentMs: data["agentMs"]?.number, encoder: data.text("encoder"),
                                     fpsLimit: data["fpsLimit"]?.number)))
        case "screen.clip":
            if data.text("kind") == "text" {
                emit(.clipboardText(String(decoding: message.payload, as: UTF8.self)))
            }
        case "screen.auth":
            answer(data)
        default:
            break
        }
    }

    // Matgate asks for what is missing to sign in; the answer goes to Matgate (which signs in), never into the app's keychain.
    private func answer(_ data: [String: ScreenJSON]) {
        let need = Set((data["need"]?.items ?? []).compactMap { $0.text.flatMap(CredentialField.init(rawValue:)) })
        let request = CredentialRequest(need: need, userName: data.text("username") ?? "", domain: data.text("domain") ?? "",
                                        failed: data.flag("failed"))
        guard let host = lock.withLock({ self.host }) else { return }
        Task { [weak self] in
            let answer = await host.credentials(request)
            guard let self else { return }
            self.lock.withLock { self.authCancelled = answer == nil }
            if let answer {
                self.post("screen.auth", ["username": .string(answer.userName), "password": .string(answer.password), "domain": .string(answer.domain)])
            } else {
                self.post("screen.auth", ["cancel": true])
            }
        }
    }

    private func emit(_ event: BackendEvent) {
        lock.withLock { host }?.event(event)
    }

    /// The end, once: `run` returns `reason`, a `connect` still waiting throws `failure`.
    private func finish(_ reason: EndReason, _ failure: ScreenError) {
        let (waiter, waiters): (CheckedContinuation<Void, Error>?, [CheckedContinuation<EndReason, Never>]) = lock.withLock {
            if endReason != nil { return (nil, []) }
            endReason = reason
            if !ready { readyFailure = failure }
            let waiter = readyWaiter
            readyWaiter = nil
            let waiters = endWaiters
            endWaiters = []
            return (waiter, waiters)
        }
        waiter?.resume(throwing: failure)
        for waiter in waiters { waiter.resume(returning: reason) }
    }
}

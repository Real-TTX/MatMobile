import Foundation
import MatRemoteCore
import Observation

/// One session (docs/MATGATE.md › 6–8): makes its backend from the target, is its `ScreenHost` (the credentials sheet, trust on first use with the
/// known hosts, the events), runs it and reconnects by itself (`ReconnectPolicy`) when the network broke or changed; the app's going to the background
/// pauses it and, once iOS's time is up, suspends it until the app is back. The views only attach to it (a tab, a window of its own): the model is the
/// manager's and outlives them.
@MainActor
@Observable
final class SessionModel: Identifiable, ScreenHost {
    enum Phase: Equatable {
        /// Opened, waiting for the view to say its size.
        case waiting
        case connecting
        /// Asking for a user name or password.
        case authenticating
        /// Asking whether to trust a certificate.
        case certificate
        case live
        /// The connection broke: the next attempt (`attempt`, from 1) in `seconds` (0: now).
        case reconnecting(attempt: Int, seconds: Int)
        /// The app was in the background too long: connected again when it is back.
        case suspended
        /// Over (`SessionModel.endReason` says why); "Neu verbinden" starts it again.
        case ended
    }

    struct CredentialPrompt: Identifiable, Equatable {
        let id = UUID()
        let request: CredentialRequest
        /// "Passwort speichern": only for an own connection, never for a session on Matgate.
        let canRemember: Bool
    }

    struct CertificatePrompt: Identifiable, Equatable {
        enum Kind: Equatable {
            case unknown
            /// Another certificate than the one trusted before: a blocking warning.
            case changed(previous: String)
        }

        let id = UUID()
        let certificate: CertificateInfo
        let kind: Kind
    }

    enum CertificateAnswer {
        /// "Vertrauen": kept in the known hosts.
        case trust
        /// "Nur diesmal": this session only.
        case once
        case cancel
    }

    let target: SessionTarget
    let opened = Date()
    var id: String { target.id }

    private(set) var phase = Phase.waiting
    private(set) var endReason: EndReason?
    /// The backend of the current connection (a new one after each reconnect); its framebuffer is what the view shows.
    private(set) var backend: ScreenBackend?
    /// + 1 with every new backend.
    private(set) var backendGeneration = 0
    private(set) var desktopSize = PixelSize.zero
    private(set) var capabilities: BackendCapabilities = []
    private(set) var cursor: CursorImage?
    private(set) var cursorHidden = false
    private(set) var stats = SessionStats()
    /// When the backend last sent its stats (only a session on Matgate does).
    @ObservationIgnored private(set) var statsAt: Date?
    /// The numbers of the last minute (the status line, the numbers in the picture).
    let meter = SessionMeter()
    /// A line of the backend worth showing ("clipfailed", Matgate's status …).
    private(set) var note: String?
    private(set) var credentialPrompt: CredentialPrompt?
    private(set) var certificatePrompt: CertificatePrompt?

    /// The quality and resolution of this session (from the connection; changed in the toolbar).
    private(set) var quality: Quality
    private(set) var resolution: String
    /// The scale of "fit to window" (`resolution` "auto"), as Matgate's page (`matgate.screen.scale.<id>`, 25–300 %): 100 = one pixel of the
    /// computer per point of this screen, 50 = a desktop twice as large shown smaller, 150 = a smaller one shown larger. Kept per connection on this
    /// device; the default 50 % on a phone, 100 % on a tablet (as Matgate's page).
    private(set) var scale: Int
    var pointerMode: PointerMode {
        didSet {
            if pointerMode != oldValue { context.savePointerMode(target, pointerMode) }
        }
    }

    // what the views of this session share
    /// The on-screen keyboard is wanted.
    var keyboardShown = false
    /// The toolbar (and the key bar) is shown.
    var controlsShown = true
    /// + 1: the view resets its zoom.
    private(set) var zoomResetToken = 0
    /// Which view shows the session (a tab or a window – one at a time: the framebuffer has one reader).
    private(set) var owner: UUID?
    /// The app is in the background: the view does not draw.
    private(set) var renderingPaused = false

    /// The server moved the pointer (the view's touchpad and cursor follow).
    @ObservationIgnored var onPointerMoved: ((Int, Int) -> Void)?

    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var startFallback: Task<Void, Never>?
    @ObservationIgnored private var credentialWaiter: CheckedContinuation<Credentials?, Never>?
    @ObservationIgnored private var pendingCertificate: CheckedContinuation<CertificateAnswer, Never>?
    /// What the person typed into the sheet this session: a reconnect uses it again (never written anywhere for a session on Matgate).
    @ObservationIgnored private var given: Credentials?
    /// Certificates trusted "Nur diesmal": a reconnect of this session does not ask again.
    @ObservationIgnored private var trustedOnce: Set<String> = []
    @ObservationIgnored private var viewSize: CGSize?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var suspending = false
    @ObservationIgnored private var restartRequested = false
    @ObservationIgnored private var askedSize: PixelSize?

    init(target: SessionTarget, context: SessionContext) {
        self.target = target
        self.context = context
        var quality = Quality.auto
        var resolution = "auto"
        var mode: PointerMode?
        if target.kind == .local, let id = target.connectionID, let connection = context.connection(id) {
            quality = Quality(connection.quality)
            resolution = connection.resolution.isEmpty ? "auto" : connection.resolution
            mode = connection.pointerMode.flatMap(PointerMode.init(rawValue:))
        } else if target.kind == .matgate {
            mode = context.defaults.string(forKey: "pointerMode." + target.id).flatMap(PointerMode.init(rawValue:))
            if context.networkIsExpensive() { quality = .low }
        }
        if mode == nil {
            switch context.defaults.string(forKey: Preferences.pointerMode) {
            case "touchpad": mode = .touchpad
            case "direct": mode = .direct
            default: break
            }
        }
        let screen = context.screenSize()
        self.quality = quality
        self.resolution = resolution
        let saved = context.defaults.integer(forKey: Self.scaleKey(target))
        self.scale = saved > 0 ? Self.clampScale(saved) : Self.defaultScale(screenWidth: screen.width, screenHeight: screen.height)
        self.pointerMode = mode ?? PointerMode.defaultMode(screenWidth: screen.width, screenHeight: screen.height)
    }

    // MARK: - what the views read

    var name: String { target.name }

    /// No input goes through: a connection of a Matgate the person may only watch.
    var isWatchOnly: Bool { target.watchOnly || capabilities.contains(.watchOnly) }

    var isLive: Bool { phase == .live }

    /// ⌘ of a hardware keyboard is Ctrl (else Win): the connection's choice, else the setting.
    var commandIsControl: Bool {
        if target.kind == .local, let id = target.connectionID, let key = context.connection(id)?.cmdKey {
            return key != "win"
        }
        return context.defaults.string(forKey: Preferences.cmdKey) != "win"
    }

    /// The view says which one shows the session (the last one to claim it); the other shows "in another window".
    func claim(_ view: UUID) {
        owner = view
    }

    func release(_ view: UUID) {
        if owner == view { owner = nil }
    }

    func resetZoom() {
        zoomResetToken += 1
    }

    /// One second of the meter (the view that shows the session calls it): the stats only while the backend still sends them; without them
    /// (a direct RDP or VNC connection) what the connection counted – the data rate from its bytes, the system's round trip.
    func measure(now: Date = Date()) async {
        let fresh = statsAt.map { now.timeIntervalSince($0) < 5 } ?? false
        var direct: SessionMeter.Direct?
        if !fresh, let backend {
            let generation = backendGeneration
            if let traffic = await backend.traffic() {
                direct = directNumbers(traffic, generation: generation, now: Date())
            } else {
                lastTraffic = nil
            }
        }
        meter.sample(stats: fresh ? stats : nil, direct: direct, now: now.timeIntervalSinceReferenceDate)
    }

    /// The bytes of the connection at the last second: a data rate needs two looks at the same connection (a reconnect, the TLS 1.2 retry or
    /// VeNCrypt's second connection start at zero again).
    @ObservationIgnored private var lastTraffic: (bytes: UInt64, at: Date, generation: Int)?

    func directNumbers(_ traffic: Traffic, generation: Int, now: Date) -> SessionMeter.Direct {
        let bytes = traffic.received + traffic.sent
        var kbps: Double?
        if let last = lastTraffic, last.generation == generation, bytes >= last.bytes, now > last.at {
            kbps = Double(bytes - last.bytes) * 8 / 1000 / now.timeIntervalSince(last.at)
        }
        lastTraffic = (bytes, now, generation)
        return SessionMeter.Direct(kbps: kbps, rttMs: traffic.rttMs)
    }

    // MARK: - starting

    /// The view's size in points (the first one starts the session; later ones resize an "auto" desktop, 400 ms after the last change).
    func viewSizeChanged(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        let first = viewSize == nil
        viewSize = size
        if first && phase == .waiting {
            start()
            return
        }

        guard resolution == "auto" else { return }
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            self.applyAutoSize()
        }
    }

    /// No view said its size within a moment (a session opened for a window that did not come): start with the screen's.
    func startSoon() {
        startFallback?.cancel()
        startFallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.phase == .waiting else { return }
            self.start()
        }
    }

    /// The steps of the menu (any 25–300 % a connection kept is offered too).
    nonisolated static let scales = [50, 75, 100, 125, 150, 200]

    nonisolated static func scaleKey(_ target: SessionTarget) -> String { "screen.scale." + target.id }

    nonisolated static func clampScale(_ value: Int) -> Int { min(300, max(25, value)) }

    /// Matgate's page: 50 % on a phone, 100 % on a tablet (the shorter side of the screen 640 points or more).
    nonisolated static func defaultScale(screenWidth: Double, screenHeight: Double) -> Int {
        min(screenWidth, screenHeight) < 640 ? 50 : 100
    }

    /// The view at a scale: 50 % = twice the points as desktop pixels.
    nonisolated static func scaled(_ size: CGSize, by scale: Int) -> CGSize {
        let factor = 100 / CGFloat(clampScale(scale))
        return CGSize(width: size.width * factor, height: size.height * factor)
    }

    /// The view in desktop pixels as the engines want it: points, even, 320×200 … 4096×2304 (Matgate's `ScreenSession.WantedSize` since 0.21.1:
    /// a phone upright at 100 % gets its own shape, not a desktop wider than the phone).
    nonisolated static func fitSize(_ size: CGSize) -> PixelSize {
        func even(_ value: CGFloat, _ low: Int, _ high: Int) -> Int {
            let whole = value.isFinite ? Int(value.rounded(.down)) : low
            return min(high, max(low, whole - whole % 2))
        }
        return PixelSize(width: even(size.width, 320, 4096), height: even(size.height, 200, 2304))
    }

    /// "1920x1080" → its size; nil for "auto", "native" or anything else.
    nonisolated static func parseResolution(_ text: String) -> PixelSize? {
        let parts = text.lowercased().split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        return PixelSize(width: min(4096, width), height: min(2304, height))
    }

    private var fit: PixelSize {
        Self.fitSize(Self.scaled(viewSize ?? context.screenSize(), by: scale))
    }

    func start() {
        guard runner == nil else { return }
        startFallback?.cancel()
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run(resume: false)
        }
    }

    /// "Neu verbinden": a session that ended (or was suspended) starts again.
    func reconnect() {
        guard phase == .ended || phase == .suspended else { return }
        runner?.cancel()
        runner = nil
        endReason = nil
        let resume = phase == .suspended
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run(resume: resume)
        }
    }

    /// "Trennen": the session ends for good (the manager forgets it).
    func close() {
        closing = true
        startFallback?.cancel()
        resizeTask?.cancel()
        runner?.cancel()
        runner = nil
        answerCredentials(nil)
        answerCertificate(.cancel)
        backend?.close()
        if phase != .ended {
            endReason = .userClosed
            phase = .ended
        }
    }

    // MARK: - running

    private func run(resume: Bool) async {
        do {
            try await connect(resume: resume)
        } catch {
            if closing || suspending || Task.isCancelled { return }
            end(Self.reason(of: error))
            return
        }
        await runLive()
    }

    private func runLive() async {
        while let backend, !closing {
            var reason = await backend.run()
            if closing || Task.isCancelled { return }
            if suspending {
                phase = .suspended
                return
            }
            if restartRequested {
                restartRequested = false
                reason = .network(String(localized: "The network changed."))
            }
            guard ReconnectPolicy.mayRetry(reason) else {
                end(reason)
                return
            }

            // the last picture stays, frozen, under "Verbinde neu…"
            var policy = ReconnectPolicy()
            var decision = policy.sessionEnded(reason, at: context.clock.now)
            var reconnected = false
            while case .retry(let delay, let attempt) = decision {
                phase = .reconnecting(attempt: attempt, seconds: Int(delay.rounded(.up)))
                do {
                    try await context.clock.sleep(delay)
                } catch {
                    return
                }
                if closing || suspending || Task.isCancelled { return }
                phase = .reconnecting(attempt: attempt, seconds: 0)
                do {
                    try await connect(resume: true)
                    policy.connected()
                    reconnected = true
                    break
                } catch {
                    if closing || suspending || Task.isCancelled { return }
                    let failure = Self.reason(of: error)
                    if let screen = error as? ScreenError, screen.kind == .cancelled {
                        end(.userClosed)
                        return
                    }
                    decision = policy.attemptFailed(failure, at: context.clock.now)
                    if case .giveUp(.notRetryable(let why)) = decision {
                        end(why)
                        return
                    }
                }
            }
            if !reconnected {
                end(reason)
                return
            }
        }
    }

    /// One connection: a new backend, connected and signed in (asking through the sheets). `resume`: after a break or the background – the
    /// whole picture is asked for again (Matgate: a new socket and `screen.key`).
    private func connect(resume: Bool) async throws {
        phase = .connecting
        endReason = nil
        let request = try await makeRequest()
        // a runner cancelled meanwhile (suspended, then back: `reconnect` started a new one) must not make a second backend
        if closing || suspending || Task.isCancelled { throw CancellationError() }
        let backend = context.makeBackend(request)
        self.backend?.close()
        self.backend = backend
        backendGeneration += 1
        askedSize = nil
        do {
            // the backend gets a host of its own: it holds the model weakly (a backend keeps its host, the model its backend – no cycle) and
            // drops what this backend still asks or says once a newer one replaced it or the session closed
            try await backend.connect(host: SessionHost(model: self, generation: backendGeneration))
        } catch {
            backend.close()
            throw error
        }
        if closing || suspending || Task.isCancelled {
            backend.close()
            throw CancellationError()
        }
        capabilities = backend.capabilities
        phase = .live
        if resume {
            backend.requestFullUpdate()
        }
        applyAutoSize()
    }

    private func makeRequest() async throws -> BackendRequest {
        let size = fit
        if context.isDemo(target) {
            return BackendRequest(kind: .demo, size: size)
        }

        switch target.kind {
        case .local:
            guard let id = target.connectionID, let connection = context.connection(id) else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            var request = BackendRequest(kind: connection.protocolKind == .vnc ? .vnc : .rdp, size: size)
            request.host = connection.host
            request.port = connection.effectivePort
            request.userName = given?.userName ?? connection.userName
            request.password = given?.password ?? context.vault.password(for: id) ?? ""
            request.domain = given?.domain ?? connection.domain
            request.keyboardLayout = connection.keyboardLayout
            request.quality = quality
            request.resolution = resolution
            request.ignoreCertificate = connection.ignoreCertificate
            return request
        case .matgate:
            guard let account = target.matgateAccountID, let connection = target.matgateConnectionID else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            guard let signIn = await context.matgate(account) else {
                throw ScreenError(.signedOut, String(localized: "The Matgate signed this device out."))
            }
            var request = BackendRequest(kind: .matgate, size: size)
            request.server = signIn.server
            request.connection = connection.uuidString.lowercased()
            request.token = signIn.token
            request.quality = quality
            request.resolution = resolution == "auto" || Self.parseResolution(resolution) != nil ? resolution : "auto"
            return request
        }
    }

    private func end(_ reason: EndReason) {
        endReason = reason
        phase = .ended
        runner = nil
        if reason == .signedOut, let account = target.matgateAccountID {
            context.signedOut(account)
        }
    }

    nonisolated static func reason(of error: Error) -> EndReason {
        if let screen = error as? ScreenError {
            if screen.kind == .cancelled { return .userClosed }
            return ReconnectPolicy.endReason(of: screen)
        }
        if error is CancellationError { return .userClosed }
        return .error(String(describing: error))
    }

    /// The desktop follows the view ("auto"), where the engine can.
    private func applyAutoSize() {
        guard phase == .live, resolution == "auto", let backend, backend.capabilities.contains(.canResize) else { return }
        let wanted = fit
        guard wanted != desktopSize, wanted != askedSize else { return }
        askedSize = wanted
        backend.resize(to: wanted)
    }

    // MARK: - the toolbar

    func setQuality(_ value: Quality) {
        guard value != quality else { return }
        quality = value
        guard let backend, phase == .live else { return }
        if backend.capabilities.contains(.liveQuality) {
            backend.setQuality(value)
        } else {
            restart()
        }
    }

    /// Another scale of "fit to window": the desktop gets the size of the view at that scale (a new connection where the engine cannot resize).
    func setScale(_ value: Int) {
        let value = Self.clampScale(value)
        guard value != scale else { return }
        scale = value
        context.defaults.set(value, forKey: Self.scaleKey(target))
        resetZoom()
        guard resolution == "auto", let backend, phase == .live else { return }
        if backend.capabilities.contains(.canResize) {
            askedSize = nil
            applyAutoSize()
        } else {
            restart()
        }
    }

    func setResolution(_ value: String) {
        guard value != resolution else { return }
        resolution = value
        guard let backend, phase == .live else { return }
        if value == "auto" {
            askedSize = nil
            applyAutoSize()
        } else if let size = Self.parseResolution(value), backend.capabilities.contains(.canResize), target.kind != .matgate {
            backend.resize(to: size)
        } else {
            restart()
        }
    }

    /// Connects again now (a setting that needs a new connection, the network changed).
    func restart() {
        guard phase == .live, let backend else { return }
        restartRequested = true
        backend.close()
    }

    // MARK: - input (never while watching only)

    func send(_ input: RemoteInput) {
        guard !isWatchOnly, phase == .live else { return }
        backend?.send(input)
    }

    func secureAttention() {
        guard !isWatchOnly, phase == .live else { return }
        backend?.secureAttention()
    }

    /// Text of this device onto the remote clipboard and Ctrl+V – only after the person pasted (the paste control, ⌘V).
    func paste(_ text: String) {
        guard !isWatchOnly, phase == .live, !text.isEmpty else { return }
        backend?.setClipboard(text, paste: true)
    }

    // MARK: - the app's life

    /// The app went to the background: keys and buttons let go, nothing drawn.
    func enterBackground() {
        backend?.send(.releaseAll)
        renderingPaused = true
    }

    /// iOS's time in the background is up: the session closes and connects again when the app is back.
    func backgroundExpired() {
        guard phase != .ended, phase != .suspended, phase != .waiting else { return }
        suspending = true
        answerCredentials(nil)
        answerCertificate(.cancel)
        backend?.close()
        runner?.cancel()
        runner = nil
        phase = .suspended
    }

    func enterForeground() {
        renderingPaused = false
        if phase == .suspended {
            reconnect()
        } else if phase == .live {
            backend?.requestFullUpdate()
        }
    }

    /// The device's network changed (another Wi-Fi, mobile data): a live session connects again at once.
    func networkChanged() {
        restart()
    }

    // MARK: - ScreenHost

    // The model as the host of its CURRENT backend (the tests call these); a backend itself is given a `SessionHost` bound to its generation.

    nonisolated func credentials(_ request: CredentialRequest) async -> Credentials? {
        await askCredentials(request, generation: nil)
    }

    nonisolated func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        await decideTrust(certificate, generation: nil)
    }

    nonisolated func event(_ event: BackendEvent) {
        // in the order the backend said them
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.handle(event, generation: nil)
            }
        }
    }

    /// Whether a backend of this generation (nil: the current one) may still ask or tell: not after the session closed, not once a reconnect
    /// replaced it.
    private func isCurrent(_ generation: Int?) -> Bool {
        !closing && (generation == nil || generation == backendGeneration)
    }

    fileprivate func askCredentials(_ request: CredentialRequest, generation: Int?) async -> Credentials? {
        if suspending || !isCurrent(generation) { return nil }
        // a reconnect: what was typed into the sheet this session, once (a refusal asks again)
        if !request.failed, let given {
            return given
        }

        let before = phase
        phase = .authenticating
        let answer: Credentials? = await withCheckedContinuation { continuation in
            credentialWaiter?.resume(returning: nil)
            credentialWaiter = continuation
            credentialPrompt = CredentialPrompt(request: request, canRemember: target.kind == .local)
        }
        if phase == .authenticating {
            phase = before == .authenticating ? .connecting : before
        }
        return answer
    }

    /// The sheet's answer (nil: Abbrechen).
    func answerCredentials(_ answer: Credentials?) {
        credentialPrompt = nil
        guard let waiter = credentialWaiter else { return }
        credentialWaiter = nil
        var answer = answer
        if target.kind == .matgate {
            // Matgate's login goes to Matgate and nowhere else
            answer?.remember = false
        }
        if let answer {
            given = answer
            if answer.remember, target.kind == .local, let id = target.connectionID, !answer.password.isEmpty {
                context.vault.setPassword(answer.password, for: id)
            }
        }
        waiter.resume(returning: answer)
    }

    fileprivate func decideTrust(_ certificate: CertificateInfo, generation: Int?) async -> TrustDecision {
        if suspending || !isCurrent(generation) { return .reject }
        let fingerprint = KnownHosts.normalized(certificate.sha256)
        let verdict = context.knownHosts.verdict(host: certificate.host, port: certificate.port, sha256: certificate.sha256)
        let kind: CertificatePrompt.Kind
        switch verdict {
        case .known:
            return .trustAndRemember
        case .unknown:
            if trustedOnce.contains(fingerprint) { return .trustOnce }
            kind = .unknown
        case .changed(let previous):
            kind = .changed(previous: previous)
        }

        let before = phase
        phase = .certificate
        let answer: CertificateAnswer = await withCheckedContinuation { continuation in
            pendingCertificate?.resume(returning: .cancel)
            pendingCertificate = continuation
            certificatePrompt = CertificatePrompt(certificate: certificate, kind: kind)
        }
        if phase == .certificate {
            phase = before == .certificate ? .connecting : before
        }
        switch answer {
        case .trust:
            context.knownHosts.trust(host: certificate.host, port: certificate.port, sha256: certificate.sha256, subject: certificate.subject)
            return .trustAndRemember
        case .once:
            trustedOnce.insert(fingerprint)
            return .trustOnce
        case .cancel:
            return .reject
        }
    }

    /// The certificate sheet's answer.
    func answerCertificate(_ answer: CertificateAnswer) {
        certificatePrompt = nil
        guard let pending = pendingCertificate else { return }
        pendingCertificate = nil
        pending.resume(returning: answer)
    }

    fileprivate func handle(_ event: BackendEvent, generation: Int?) {
        // a backend replaced by a reconnect, or the one of a closed session: nothing of it reaches the views or the clipboard any more
        guard isCurrent(generation) else { return }
        switch event {
        case .resized(let size):
            desktopSize = size
        case .cursor(let image):
            cursor = image
            cursorHidden = false
        case .cursorHidden(let hidden):
            cursorHidden = hidden
        case .pointerMoved(let x, let y):
            onPointerMoved?(x, y)
        case .clipboardText(let text):
            guard !text.isEmpty else { return }
            context.copyToDevice(text, context.defaults.bool(forKey: Preferences.universalClipboard))
        case .capabilities(let value):
            capabilities = value
            applyAutoSize()
        case .status(let state, let message):
            if state == "demo" { return }
            note = message ?? state
        case .stats(let value):
            stats = value
            statsAt = Date()
        case .audio, .log:
            break
        }
    }
}

/// The `ScreenHost` one backend is given: the model while that backend is its current one. A backend keeps its host for its whole life
/// (`MatgateScreenBackend` strongly) and the model keeps its backend, so the model is held weakly here – a closed session is freed with its framebuffer.
/// What an older backend (replaced by a reconnect) or the backend of a closed session still asks or says is dropped: no sheet, no clipboard, no size.
final class SessionHost: ScreenHost, @unchecked Sendable {
    // set once in init, then only read; a weak reference is safe to read from any thread
    private weak var model: SessionModel?
    let generation: Int

    @MainActor
    init(model: SessionModel, generation: Int) {
        self.model = model
        self.generation = generation
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        guard let model else { return nil }
        return await model.askCredentials(request, generation: generation)
    }

    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        guard let model else { return .reject }
        return await model.decideTrust(certificate, generation: generation)
    }

    func event(_ event: BackendEvent) {
        let generation = generation
        // in the order the backend said them
        DispatchQueue.main.async { [weak model = self.model] in
            MainActor.assumeIsolated {
                model?.handle(event, generation: generation)
            }
        }
    }
}

extension Quality {
    /// A connection's quality (ThixGate's names).
    init(_ quality: SessionQuality) {
        switch quality {
        case .auto: self = .auto
        case .medium: self = .medium
        case .low: self = .low
        case .fast: self = .fast
        }
    }
}

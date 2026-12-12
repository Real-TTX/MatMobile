import MatRemoteCore
import XCTest
@testable import MatGate

/// The session model with a fake backend (docs/MATGATE.md › 8): what it asks for (the password from the vault, the Matgate token), the credentials
/// sheet (saved only for an own connection, never for Matgate), trust on first use with the known hosts, reconnecting with a fake clock, the
/// background, the soft caps.
@MainActor
final class SessionModelTests: XCTestCase {
    private let fingerprint = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)

    // MARK: - the fakes

    /// A backend whose `connect` runs a script (asking the host as an engine would) and whose `run` ends when the test says.
    final class FakeBackend: ScreenBackend, @unchecked Sendable {
        let name = "fake"
        let framebuffer = Framebuffer()
        let request: BackendRequest
        var capabilities: BackendCapabilities = [.canResize, .clipboardText]
        private let script: @Sendable (FakeBackend, ScreenHost) async throws -> Void
        private let lock = NSLock()
        private var waiter: CheckedContinuation<EndReason, Never>?
        private var ended: EndReason?
        private(set) var sent: [RemoteInput] = []
        private(set) var resized: [PixelSize] = []
        private(set) var fullUpdates = 0
        private(set) var closed = false
        private(set) var asked: Credentials?
        private(set) var decision: TrustDecision?
        /// Kept strongly for the backend's life, as MatgateScreenBackend keeps its host.
        private(set) var host: ScreenHost?

        init(request: BackendRequest, script: @escaping @Sendable (FakeBackend, ScreenHost) async throws -> Void) {
            self.request = request
            self.script = script
        }

        func connect(host: ScreenHost) async throws {
            lock.withLock { self.host = host }
            try await script(self, host)
            framebuffer.resize(PixelSize(width: 64, height: 48))
            host.event(.resized(PixelSize(width: 64, height: 48)))
        }

        func remember(_ credentials: Credentials?) { lock.withLock { asked = credentials } }
        func remember(_ decision: TrustDecision) { lock.withLock { self.decision = decision } }

        func run() async -> EndReason {
            await withCheckedContinuation { continuation in
                let done: EndReason? = lock.withLock {
                    if let ended { return ended }
                    waiter = continuation
                    return nil
                }
                if let done { continuation.resume(returning: done) }
            }
        }

        /// The session ends (the network broke, the server hung up …).
        func end(_ reason: EndReason) {
            let waiting: CheckedContinuation<EndReason, Never>? = lock.withLock {
                if ended != nil { return nil }
                ended = reason
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume(returning: reason)
        }

        func send(_ input: RemoteInput) { lock.withLock { sent.append(input) } }
        func resize(to size: PixelSize) { lock.withLock { resized.append(size) } }
        func setClipboard(_ text: String, paste: Bool) { lock.withLock { sent.append(.text("clip:" + text)) } }
        func secureAttention() {}
        func requestFullUpdate() { lock.withLock { fullUpdates += 1 } }

        func close() {
            lock.withLock { closed = true }
            end(.userClosed)
        }
    }

    /// Time that passes only when the model waits.
    final class FakeClock: SessionClock, @unchecked Sendable {
        private let lock = NSLock()
        private var time: TimeInterval = 1000
        private(set) var waits: [TimeInterval] = []

        var now: TimeInterval { lock.withLock { time } }

        func sleep(_ seconds: TimeInterval) async throws {
            lock.withLock {
                time += seconds
                waits.append(seconds)
            }
            await Task.yield()
            try Task.checkCancellation()
        }
    }

    final class Made: @unchecked Sendable {
        var backends: [FakeBackend] = []
        var copied: [(String, Bool)] = []
        var signedOut: [UUID] = []
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private struct Setup {
        let context: SessionContext
        let made: Made
        let vault: Vault
        let hosts: KnownHosts
        let clock: FakeClock
        let defaults: UserDefaults
    }

    private func setup(connections: [RemoteConnection] = [], matgate: (URL, String)? = nil, demo: Bool = false, vault: [String: String] = [:],
                       script: @escaping @Sendable (Int, FakeBackend, ScreenHost) async throws -> Void = { _, _, _ in }) -> Setup {
        let made = Made()
        let secrets = Vault(secrets: MemorySecrets(vault))
        let hosts = KnownHosts(folder: folder())
        let clock = FakeClock()
        let defaults = UserDefaults(suiteName: "SessionModelTests-" + UUID().uuidString)!
        let context = SessionContext(
            connection: { id in connections.first { $0.id == id } },
            matgate: { _ in matgate.map { (server: $0.0, token: $0.1) } },
            vault: secrets,
            knownHosts: hosts,
            defaults: defaults,
            clock: clock,
            makeBackend: { request in
                let number = made.backends.count + 1
                let backend = FakeBackend(request: request) { backend, host in try await script(number, backend, host) }
                made.backends.append(backend)
                return backend
            },
            copyToDevice: { text, universal in made.copied.append((text, universal)) },
            isDemo: { _ in demo },
            savePointerMode: { _, _ in },
            signedOut: { made.signedOut.append($0) },
            screenSize: { CGSize(width: 430, height: 932) },
            networkIsExpensive: { false })
        return Setup(context: context, made: made, vault: secrets, hosts: hosts, clock: clock, defaults: defaults)
    }

    private func connection(_ kind: RemoteProtocol = .vnc, user: String = "anna") -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "Werkstatt"
        c.protocolKind = kind
        c.host = "pc.local"
        c.port = 0
        c.userName = user
        c.ignoreCertificate = false
        return c
    }

    private func target(_ c: RemoteConnection) -> SessionTarget {
        SessionTarget(.local(c))!
    }

    private func matgateTarget(account: UUID, item: UUID) -> SessionTarget {
        SessionTarget(.matgate(account: account, item: MatgateConnectionItem(id: item, name: "Test RDP", protocolName: "rdp", host: "10.0.0.1")))!
    }

    private func certificate(_ sha: String) -> CertificateInfo {
        CertificateInfo(host: "pc.local", port: 3389, sha256: sha, subject: "CN=pc", issuer: "CN=pc", systemTrusted: false, der: [])
    }

    /// Waits until the condition holds (the model works through tasks on the main actor).
    private func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end {
                XCTFail("timed out: \(what)")
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - what a session asks for

    func testAnOwnConnectionTakesItsPasswordFromTheVaultAndTheViewsSize() async {
        let c = connection(.rdp)
        let s = setup(connections: [c], vault: [Vault.account(c.id): "geheim"])
        let model = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(model.phase, .waiting)
        model.viewSizeChanged(CGSize(width: 1001, height: 300))
        await eventually("live") { model.phase == .live }
        let request = s.made.backends[0].request
        XCTAssertEqual(request.kind, .rdp)
        XCTAssertEqual(request.host, "pc.local")
        XCTAssertEqual(request.port, 3389, "the default port of RDP")
        XCTAssertEqual(request.userName, "anna")
        XCTAssertEqual(request.password, "geheim")
        XCTAssertEqual(request.size, PixelSize(width: 2002, height: 600), "a phone: 50 % – twice the points, even")
        await eventually("the desktop's size") { model.desktopSize == PixelSize(width: 64, height: 48) }
        model.close()
        XCTAssertEqual(model.phase, .ended)
        XCTAssertEqual(model.endReason, .userClosed)
        XCTAssertTrue(s.made.backends[0].closed)
    }

    /// Matgate's "fit to window" with a scale: 50 % on a phone, 100 % on a tablet, kept per connection; a change resizes the live desktop.
    func testTheScaleOfFitToWindowSetsTheDesktopsSizeAndIsKeptPerConnection() async {
        XCTAssertEqual(SessionModel.defaultScale(screenWidth: 430, screenHeight: 932), 50)
        XCTAssertEqual(SessionModel.defaultScale(screenWidth: 1194, screenHeight: 834), 100)
        XCTAssertEqual(SessionModel.scaled(CGSize(width: 400, height: 300), by: 50), CGSize(width: 800, height: 600))
        XCTAssertEqual(SessionModel.scaled(CGSize(width: 1500, height: 900), by: 150), CGSize(width: 1000, height: 600))
        XCTAssertEqual(SessionModel.clampScale(10), 25)
        XCTAssertEqual(SessionModel.clampScale(900), 300)

        let c = connection(.rdp)
        let s = setup(connections: [c], vault: [Vault.account(c.id): "geheim"])
        let model = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(model.scale, 50, "the test's screen is a phone")
        model.viewSizeChanged(CGSize(width: 1000, height: 700))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].request.size, PixelSize(width: 2000, height: 1400))

        model.setScale(100)
        XCTAssertEqual(s.defaults.integer(forKey: SessionModel.scaleKey(target(c))), 100, "kept for this connection")
        // the live desktop follows where the engine can resize (the fake one can't: a new connection with the new size)
        await eventually("the new size") {
            s.made.backends.last?.resized.last == PixelSize(width: 1000, height: 700) || s.made.backends.last?.request.size == PixelSize(width: 1000, height: 700)
        }
        model.close()

        let again = SessionModel(target: target(c), context: s.context)
        XCTAssertEqual(again.scale, 100, "the connection keeps its scale")
    }

    func testTheSizeOfTheViewIsEvenAndClamped() {
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 430, height: 932)), PixelSize(width: 430, height: 932))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 101, height: 99)), PixelSize(width: 320, height: 200))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 1367, height: 1025)), PixelSize(width: 1366, height: 1024))
        XCTAssertEqual(SessionModel.fitSize(CGSize(width: 9000, height: 9000)), PixelSize(width: 4096, height: 2304))
        XCTAssertEqual(SessionModel.parseResolution("1920x1080"), PixelSize(width: 1920, height: 1080))
        XCTAssertNil(SessionModel.parseResolution("auto"))
    }

    /// A direct RDP or VNC connection: the data rate from the bytes counted between two looks at the same connection, the system's round trip;
    /// a new connection (a reconnect, the TLS 1.2 retry) starts counting anew – never a rate across two connections.
    func testADirectConnectionsBytesGiveTheDataRateAndItsRoundTripTheLatency() {
        let c = connection()
        let model = SessionModel(target: target(c), context: setup(connections: [c]).context)
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(model.directNumbers(Traffic(received: 4000, sent: 1000), generation: 1, now: start), SessionMeter.Direct(kbps: nil, rttMs: nil))
        XCTAssertEqual(model.directNumbers(Traffic(received: 104_000, sent: 26_000, rttMs: 12), generation: 1, now: start.addingTimeInterval(1)),
                       SessionMeter.Direct(kbps: 1000, rttMs: 12), "125,000 bytes in a second = 1 Mbit/s")
        XCTAssertEqual(model.directNumbers(Traffic(received: 10, sent: 0), generation: 1, now: start.addingTimeInterval(2)).kbps, nil,
                       "fewer bytes: another connection")
        XCTAssertEqual(model.directNumbers(Traffic(received: 50_000, sent: 0), generation: 2, now: start.addingTimeInterval(3)).kbps, nil,
                       "a new backend")

        let meter = SessionMeter()
        meter.sample(stats: nil, now: 0)
        meter.sample(stats: nil, direct: SessionMeter.Direct(kbps: 640, rttMs: 18), now: 1)
        XCTAssertEqual(meter.latest?.kbps, 640)
        XCTAssertEqual(meter.latest?.rttMs, 18)
        XCTAssertNil(meter.latest?.sent, "no frames sent are invented for a direct connection")
        XCTAssertNil(meter.latest?.hostRttMs)
        meter.sample(stats: nil, direct: SessionMeter.Direct(kbps: nil, rttMs: 0), now: 2)
        XCTAssertNil(meter.latest?.rttMs, "a round trip of 0 is no measurement")
    }

    func testTheDemoOpensTheInventedDesktop() async {
        let c = connection()
        let s = setup(connections: [c], demo: true)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].request.kind, .demo)
        XCTAssertTrue(SessionBackends.make(BackendRequest(kind: .demo, size: PixelSize(width: 800, height: 600))) is DemoBackend)
        model.close()
    }

    // MARK: - credentials

    func testAPasswordTypedIntoTheSheetIsSavedOnlyWhenWantedAndUsedAgainOnAReconnect() async {
        let c = connection()
        let s = setup(connections: [c]) { number, backend, host in
            if number == 1 {
                let answer = await host.credentials(CredentialRequest(need: [.password], userName: "anna"))
                backend.remember(answer)
                guard answer != nil else { throw ScreenError(.cancelled, "cancelled") }
            }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        XCTAssertEqual(model.phase, .authenticating)
        XCTAssertEqual(model.credentialPrompt?.canRemember, true, "an own connection may keep its password")
        XCTAssertEqual(model.credentialPrompt?.request.userName, "anna")
        model.answerCredentials(Credentials(userName: "anna", password: "pw1", remember: true))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].asked?.password, "pw1")
        XCTAssertEqual(s.vault.password(for: c.id), "pw1", "saved in the vault")

        // the connection breaks: the reconnect uses what was typed (the second backend asks nothing)
        s.made.backends[0].end(.network("gone"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertEqual(s.made.backends[1].request.password, "pw1")
        model.close()
    }

    func testAPasswordNotToBeSavedStaysOutOfTheVault() async {
        let c = connection()
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.credentials(CredentialRequest(need: [.password])))
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        model.answerCredentials(Credentials(userName: "", password: "pw1", remember: false))
        await eventually("live") { model.phase == .live }
        XCTAssertNil(s.vault.password(for: c.id))
        model.close()
    }

    func testCancellingTheSheetEndsTheSession() async {
        let c = connection()
        let s = setup(connections: [c]) { _, _, host in
            guard await host.credentials(CredentialRequest(need: [.password])) != nil else { throw ScreenError(.cancelled, "cancelled") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.credentialPrompt != nil }
        model.answerCredentials(nil)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .userClosed)
    }

    func testMatgatesLoginIsNeverKeptAndTheTokenGoesToTheBackend() async {
        let account = UUID(), item = UUID()
        let s = setup(matgate: (URL(string: "https://gate.example.invalid")!, "mgd_token")) { _, backend, host in
            backend.remember(await host.credentials(CredentialRequest(need: [.username, .password])))
        }
        let model = SessionModel(target: matgateTarget(account: account, item: item), context: s.context)
        model.viewSizeChanged(CGSize(width: 1200, height: 800))
        await eventually("the sheet") { model.credentialPrompt != nil }
        XCTAssertEqual(model.credentialPrompt?.canRemember, false, "never for a session on Matgate")
        model.answerCredentials(Credentials(userName: "admin", password: "pw", remember: true))
        await eventually("live") { model.phase == .live }
        let request = s.made.backends[0].request
        XCTAssertEqual(request.kind, .matgate)
        XCTAssertEqual(request.token, "mgd_token")
        XCTAssertEqual(request.connection, item.uuidString.lowercased())
        XCTAssertEqual(request.size, PixelSize(width: 2400, height: 1600), "a phone: 50 %")
        XCTAssertEqual(s.made.backends[0].asked?.remember, false, "Matgate's login is passed on, not kept")
        XCTAssertEqual(s.made.backends[0].asked?.password, "pw")
        model.close()
    }

    func testASignedOutMatgateEndsTheSessionAndSaysSo() async {
        let account = UUID()
        let s = setup(matgate: nil)
        let model = SessionModel(target: matgateTarget(account: account, item: UUID()), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .signedOut)
        XCTAssertEqual(s.made.signedOut, [account])
        XCTAssertTrue(s.made.backends.isEmpty)
    }

    // MARK: - certificates

    func testAKnownCertificateIsAcceptedWithoutAQuestion() async {
        let c = connection(.rdp)
        let sha = fingerprint
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.trust(CertificateInfo(host: "pc.local", port: 3389, sha256: sha, subject: "", issuer: "", systemTrusted: false,
                                                              der: [])))
        }
        s.hosts.trust(host: "pc.local", port: 3389, sha256: fingerprint)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertNil(model.certificatePrompt)
        XCTAssertEqual(s.made.backends[0].decision, .trustAndRemember)
        model.close()
    }

    func testAnUnknownCertificateIsAskedForAndTrustingItKeepsIt() async {
        let c = connection(.rdp)
        let info = certificate(fingerprint)
        let s = setup(connections: [c]) { _, backend, host in
            let decision = await host.trust(info)
            backend.remember(decision)
            if decision == .reject { throw ScreenError(.certificate, "refused") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.certificatePrompt != nil }
        XCTAssertEqual(model.phase, .certificate)
        XCTAssertEqual(model.certificatePrompt?.kind, .unknown)
        model.answerCertificate(.trust)
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].decision, .trustAndRemember)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint), .known)
        model.close()
    }

    func testOnlyThisTimeIsNotKeptButNotAskedAgainOnAReconnect() async {
        let c = connection(.rdp)
        let info = certificate(fingerprint)
        let s = setup(connections: [c]) { _, backend, host in
            backend.remember(await host.trust(info))
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the sheet") { model.certificatePrompt != nil }
        model.answerCertificate(.once)
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].decision, .trustOnce)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: fingerprint), .unknown, "not kept")

        s.made.backends[0].end(.network("gone"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertNil(model.certificatePrompt)
        XCTAssertEqual(s.made.backends[1].decision, .trustOnce)
        model.close()
    }

    func testAChangedCertificateIsABlockingWarningAndCancellingRefusesIt() async {
        let c = connection(.rdp)
        let info = certificate(other)
        let s = setup(connections: [c]) { _, backend, host in
            let decision = await host.trust(info)
            backend.remember(decision)
            if decision == .reject { throw ScreenError(.certificate, "refused") }
        }
        s.hosts.trust(host: "pc.local", port: 3389, sha256: fingerprint)
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("the warning") { model.certificatePrompt != nil }
        XCTAssertEqual(model.certificatePrompt?.kind, .changed(previous: fingerprint))
        model.answerCertificate(.cancel)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(s.made.backends[0].decision, .reject)
        XCTAssertEqual(model.endReason, .certificateRejected)
        XCTAssertEqual(s.hosts.verdict(host: "pc.local", port: 3389, sha256: other), .changed(previous: fingerprint), "the old one stays trusted")
        XCTAssertEqual(s.made.backends.count, 1, "a refused certificate is never retried")
    }

    // MARK: - reconnecting

    func testABrokenConnectionReconnectsAfterTheFirstDelayAndAsksForTheWholePicture() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.made.backends[0].fullUpdates, 0)
        s.made.backends[0].end(.network("reset"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertEqual(s.clock.waits, [1], "1 s first")
        XCTAssertEqual(s.made.backends[1].fullUpdates, 1, "the picture again after the break")
        model.close()
    }

    func testReconnectingGivesUpAfterAMinute() async {
        let c = connection()
        let s = setup(connections: [c]) { number, _, _ in
            if number > 1 { throw ScreenError(.network, "unreachable") }
        }
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        s.made.backends[0].end(.network("reset"))
        await eventually("gave up") { model.phase == .ended }
        XCTAssertEqual(s.clock.waits, [1, 2, 4, 8, 15, 15, 15], "1, 2, 4, 8, 15 … – no attempt starts later than 60 s after the break")
        XCTAssertEqual(model.endReason, .network("reset"))
        XCTAssertEqual(s.made.backends.count, 8)
    }

    func testARefusedSignInOrASessionTakenElsewhereIsNotRetried() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        s.made.backends[0].end(.taken)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .taken)
        XCTAssertTrue(s.clock.waits.isEmpty)

        // "Neu verbinden"
        model.reconnect()
        await eventually("live again") { model.phase == .live && s.made.backends.count == 2 }
        model.close()
    }

    func testANetworkChangeReconnectsALiveSession() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.networkChanged()
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }
        XCTAssertTrue(s.made.backends[0].closed)
        model.close()
    }

    func testTheBackgroundSuspendsAndTheForegroundConnectsAgain() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.enterBackground()
        XCTAssertTrue(model.renderingPaused)
        XCTAssertEqual(s.made.backends[0].sent.last, .releaseAll)
        model.backgroundExpired()
        XCTAssertEqual(model.phase, .suspended)
        XCTAssertTrue(s.made.backends[0].closed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.phase, .suspended, "stays suspended while in the background")
        model.enterForeground()
        XCTAssertFalse(model.renderingPaused)
        await eventually("live again") { model.phase == .live && s.made.backends.count == 2 }
        XCTAssertEqual(s.made.backends[1].fullUpdates, 1)
        model.close()
    }

    // MARK: - events and input

    func testTheRemoteClipboardStaysOnThisDeviceUnlessAllowed() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.event(.clipboardText("hallo"))
        await eventually("copied") { s.made.copied.count == 1 }
        XCTAssertEqual(s.made.copied.first?.0, "hallo")
        XCTAssertEqual(s.made.copied.first?.1, false, "this device only")
        s.defaults.set(true, forKey: Preferences.universalClipboard)
        model.event(.clipboardText("welt"))
        await eventually("copied") { s.made.copied.count == 2 }
        XCTAssertEqual(s.made.copied.last?.1, true)

        model.paste("text")
        XCTAssertEqual(s.made.backends[0].sent.last, .text("clip:text"))
        model.close()
    }

    func testAWatchOnlySessionSendsNothing() async {
        let account = UUID()
        var item = MatgateConnectionItem(id: UUID(), name: "Empfang", protocolName: "rdp", host: "x", level: "ReadOnly")
        item.hasStoredLogin = true
        let s = setup(matgate: (URL(string: "https://gate.example.invalid")!, "t"))
        let target = SessionTarget(.matgate(account: account, item: item))!
        XCTAssertTrue(target.watchOnly)
        let model = SessionModel(target: target, context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        model.send(.move(x: 1, y: 1))
        model.paste("x")
        XCTAssertTrue(s.made.backends[0].sent.isEmpty)
        model.close()
    }

    func testAnAutoDesktopFollowsTheViewAfterItSettles() async {
        let c = connection()
        let s = setup(connections: [c])
        s.defaults.set(100, forKey: SessionModel.scaleKey(target(c)))
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        await eventually("asked for the view's size") { s.made.backends[0].resized == [PixelSize(width: 800, height: 600)] }
        model.viewSizeChanged(CGSize(width: 700, height: 900))
        model.viewSizeChanged(CGSize(width: 1000, height: 700))
        await eventually("resized once, after 400 ms") { s.made.backends[0].resized.count == 2 }
        XCTAssertEqual(s.made.backends[0].resized.last, PixelSize(width: 1000, height: 700))
        model.close()
    }

    // MARK: - a backend's host

    func testWhatAReplacedBackendStillSaysIsDroppedAndItsQuestionsAreNotAsked() async {
        let c = connection()
        let s = setup(connections: [c])
        let model = SessionModel(target: target(c), context: s.context)
        model.viewSizeChanged(CGSize(width: 800, height: 600))
        await eventually("live") { model.phase == .live }
        let old = s.made.backends[0]
        old.end(.network("reset"))
        await eventually("reconnected") { s.made.backends.count == 2 && model.phase == .live }

        // the old backend's reader still had something on its way
        old.host?.event(.clipboardText("alt"))
        old.host?.event(.resized(PixelSize(width: 9, height: 9)))
        s.made.backends[1].host?.event(.clipboardText("neu"))
        await eventually("the new one's text") { !s.made.copied.isEmpty }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(s.made.copied.map { $0.0 }, ["neu"], "nothing of the replaced backend reaches the clipboard")
        XCTAssertEqual(model.desktopSize, PixelSize(width: 64, height: 48))
        let asked = await old.host?.credentials(CredentialRequest(need: [.password]))
        XCTAssertNil(asked)
        XCTAssertNil(model.credentialPrompt, "no sheet for a backend that is gone")
        let trusted = await old.host?.trust(certificate(fingerprint))
        XCTAssertEqual(trusted, .reject)
        XCTAssertNil(model.certificatePrompt)

        // closed: the current backend is silenced too
        model.close()
        s.made.backends[1].host?.event(.clipboardText("danach"))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(s.made.copied.map { $0.0 }, ["neu"])
    }

    func testAClosedSessionIsFreedWithItsBackend() async {
        let c = connection()
        let s = setup(connections: [c])
        weak var weakModel: SessionModel?
        do {
            let model = SessionModel(target: target(c), context: s.context)
            weakModel = model
            model.viewSizeChanged(CGSize(width: 800, height: 600))
            await eventually("live") { model.phase == .live }
            model.close()
        }
        // the backend (still kept by the test, as an engine keeps its host) must not keep the model: no cycle model → backend → model
        XCTAssertNotNil(s.made.backends[0].host)
        await eventually("freed") { weakModel == nil }
    }

    // MARK: - the manager

    func testOneSessionPerTargetAndAWarningAboveTheSoftCap() {
        let connections = (0..<5).map { index -> RemoteConnection in
            var c = connection()
            c.name = "PC \(index)"
            return c
        }
        let s = setup(connections: connections)
        let manager = SessionManager(context: s.context)
        manager.softCap = SessionManager.softCapPhone
        for c in connections.prefix(4) {
            manager.open(target(c))
        }
        XCTAssertNil(manager.capWarning, "4 are fine on a phone")
        manager.open(target(connections[0]))
        XCTAssertEqual(manager.sessions.count, 4, "opening one again shows it")
        XCTAssertEqual(manager.presented, target(connections[0]).id)
        manager.open(target(connections[4]), present: false)
        XCTAssertEqual(manager.sessions.count, 5)
        XCTAssertNotNil(manager.capWarning, "a warning above the cap – nothing refused")
        XCTAssertEqual(manager.presented, target(connections[0]).id, "present: false leaves the one shown")
        XCTAssertNotNil(manager.model(target(connections[4]).id))

        manager.close(target(connections[0]).id)
        XCTAssertNil(manager.presented)
        XCTAssertNil(manager.model(target(connections[0]).id))
        XCTAssertEqual(manager.sessions.count, 4)
        for session in manager.sessions { manager.close(session.id) }
        XCTAssertEqual(SessionManager.softCapPad, 8)
    }
}

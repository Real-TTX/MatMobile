import Foundation
import MatgateScreen
import MatRemoteCore
import MatSSH
import Observation
import SwiftTerm
import UIKit

/// What a terminal session runs on: MatSSH's `SSHTerminal`, a terminal on Matgate (`MatgateTerminal`), or the invented shell of the demo (DEBUG
/// `MATGATE_DEMO`, the tours).
protocol TerminalBackend: AnyObject, Sendable {
    var onOutput: (@Sendable ([UInt8]) -> Void)? { get set }
    func connect(host: SSHHost, columns: Int, rows: Int) async throws
    func run() async -> EndReason
    func send(_ bytes: [UInt8])
    func resize(columns: Int, rows: Int)
    /// "Trennen": the shell ends.
    func close()
    /// iOS's time in the background is up: the connection goes. A terminal on Matgate leaves its shell running there; SSH of this device closes.
    func detach()
    /// The shell was running already and is shown again (Matgate handed over a kept one, with what it printed last).
    var reattached: Bool { get }
}

extension TerminalBackend {
    func detach() { close() }
    var reattached: Bool { false }
}

extension SSHTerminal: TerminalBackend {}

/// Matgate signs in itself – or asks IN the terminal –, and it does not check host keys against this device's list: the sheets are never asked.
extension MatgateTerminal: TerminalBackend {
    func connect(host: SSHHost, columns: Int, rows: Int) async throws {
        try await connect(columns: columns, rows: rows)
    }

    var reattached: Bool { attached }
}

/// What a terminal is made from: the SSH target with what the session knows (the password and key from the keychain or the sheets), a
/// connection of a Matgate (its terminal runs there), or the demo.
struct TerminalRequest: Equatable, Sendable {
    struct OnMatgate: Equatable, Sendable {
        var server: URL
        var connection: String
        var token: String
        /// The shell's id on Matgate, one per terminal of this device: the same one gets a kept shell back.
        var session: String
        var columns = 80
        var rows = 24
    }

    var target: SSHTerminal.Target
    var demo = false
    var matgate: OnMatgate?
}

enum TerminalBackends {
    static func make(_ request: TerminalRequest) -> TerminalBackend {
        if request.demo { return DemoTerminal() }
        if let on = request.matgate {
            return MatgateTerminal(server: on.server, connection: on.connection, token: on.token, session: on.session, columns: on.columns,
                                   rows: on.rows)
        }
        return SSHTerminal(target: request.target)
    }
}

/// One terminal (docs/MATGATE.md › 16): an SSH connection of this device in SwiftTerm's emulator. The model keeps the terminal view itself, so the
/// screen and its scrollback stay while views come and go (the phone's full screen, an iPad tab, a window of its own – one shows it at a time,
/// `claim`). Like `SessionModel` it asks through sheets (user name and password, the key's passphrase, the host key – trust on first use, the same
/// known hosts as the certificates, under `ssh://host:port`), is suspended when iOS's time in the background is up and connects again when the
/// app is back. A shell that ended (`exit`) or a connection that broke is not opened again by itself: a new connection is a new shell –
/// "Neu verbinden" does that, the old screen stays above a line.
@MainActor
@Observable
final class TerminalModel: Identifiable {
    enum Phase: Equatable {
        case waiting
        case connecting
        case authenticating
        case hostKey
        case live
        case suspended
        case ended
    }

    struct PassphrasePrompt: Identifiable, Equatable {
        let id = UUID()
        /// The passphrase given before did not open the key.
        let failed: Bool
        /// The name of the key file (`RemoteConnection.keyFile`).
        let keyName: String
    }

    struct HostKeyPrompt: Identifiable, Equatable {
        let id = UUID()
        let key: SSHHostKey
        let kind: SessionModel.CertificatePrompt.Kind
    }

    static let knownHostsScheme = "ssh"
    /// The text size of the terminal (points), kept for all terminals.
    static let fontSizeKey = "terminal.fontSize"
    static let fontSizes: ClosedRange<CGFloat> = 9...28

    let target: SessionTarget
    let opened = Date()
    /// The id of this terminal's shell on Matgate (a connection of a Matgate): away and back, the same shell.
    let matgateSession = MatgateTerminal.newSession()
    var id: String { target.id }
    var name: String { target.name }

    private(set) var phase = Phase.waiting
    private(set) var endReason: EndReason?
    private(set) var credentialPrompt: SessionModel.CredentialPrompt?
    private(set) var passphrasePrompt: PassphrasePrompt?
    private(set) var hostKeyPrompt: HostKeyPrompt?
    /// What the shell called its window (OSC 0/2), else empty.
    private(set) var title = ""
    /// The user name the server accepted.
    private(set) var signedInAs = ""
    private(set) var fontSize: CGFloat
    private(set) var columns = 0
    private(set) var rows = 0
    /// A key that could not be used (RSA, damaged): said once in the terminal, the password was asked instead.
    private(set) var keyNote: String?

    /// The on-screen keyboard is wanted.
    var keyboardShown = true
    /// Which view shows the terminal (one at a time: the terminal view has one superview).
    private(set) var owner: UUID?
    private(set) var ownerChanges = 0

    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private var backend: TerminalBackend?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var startFallback: Task<Void, Never>?
    @ObservationIgnored private var credentialWaiter: CheckedContinuation<Credentials?, Never>?
    @ObservationIgnored private var passphraseWaiter: CheckedContinuation<(String, Bool)?, Never>?
    @ObservationIgnored private var hostKeyWaiter: CheckedContinuation<SessionModel.CertificateAnswer, Never>?
    /// What was typed into the sheets this session: a reconnect uses it again.
    @ObservationIgnored private var given: Credentials?
    @ObservationIgnored private var givenPassphrase: String?
    @ObservationIgnored private var trustedOnce: Set<String> = []
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var suspending = false
    @ObservationIgnored private var everConnected = false
    /// The size the engine was last told (`syncSize` tells only a change).
    @ObservationIgnored private var sentColumns = 0
    @ObservationIgnored private var sentRows = 0
    #if DEBUG
    var sentSize: String { "\(sentColumns)x\(sentRows)" }
    #endif
    @ObservationIgnored private var bridge: TerminalBridge?
    @ObservationIgnored private var _terminalView: MatTerminalView?

    init(target: SessionTarget, context: SessionContext) {
        self.target = target
        self.context = context
        let stored = context.defaults.double(forKey: Self.fontSizeKey)
        fontSize = stored > 0 ? min(Self.fontSizes.upperBound, max(Self.fontSizes.lowerBound, stored))
            : (UIDevice.current.userInterfaceIdiom == .pad ? 15 : 13)
    }

    // MARK: - the terminal view (the model's own)

    /// SwiftTerm's view: the emulator, the screen and the scrollback, the keyboard; the views of the app only show it.
    var terminalView: MatTerminalView {
        if let view = _terminalView { return view }
        let screen = context.screenSize()
        let view = MatTerminalView(frame: CGRect(origin: .zero, size: screen), font: Self.font(fontSize))
        let bridge = TerminalBridge(model: self)
        view.terminalDelegate = bridge
        view.model = self
        self.bridge = bridge
        _terminalView = view
        let terminal = view.getTerminal()
        columns = terminal.cols
        rows = terminal.rows
        return view
    }

    static func font(_ size: CGFloat) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func claim(_ view: UUID) {
        owner = view
        ownerChanges += 1
    }

    func release(_ view: UUID) {
        if owner == view {
            owner = nil
            ownerChanges += 1
        }
    }

    func setFontSize(_ size: CGFloat) {
        let size = min(Self.fontSizes.upperBound, max(Self.fontSizes.lowerBound, size.rounded()))
        guard size != fontSize else { return }
        fontSize = size
        context.defaults.set(Double(size), forKey: Self.fontSizeKey)
        _terminalView?.font = Self.font(size)
    }

    // MARK: - starting

    /// The terminal view was laid out: its size in characters is known – the first one starts the session.
    func viewLaidOut() {
        if phase == .waiting { start() }
    }

    /// No view came within a moment (a session opened for a window that did not come): start with the screen's size.
    func startSoon() {
        startFallback?.cancel()
        startFallback = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.phase == .waiting else { return }
            self.start()
        }
    }

    func start() {
        guard runner == nil else { return }
        startFallback?.cancel()
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run()
        }
    }

    /// "Neu verbinden": a new connection and a new shell below what the old one printed.
    func reconnect() {
        guard phase == .ended || phase == .suspended else { return }
        runner?.cancel()
        runner = nil
        endReason = nil
        closing = false
        suspending = false
        runner = Task { [weak self] in
            await self?.run()
        }
    }

    /// "Trennen": the session ends for good.
    func close() {
        closing = true
        startFallback?.cancel()
        runner?.cancel()
        runner = nil
        answerCredentials(nil)
        answerPassphrase(nil)
        answerHostKey(.cancel)
        backend?.close()
        if phase != .ended {
            endReason = .userClosed
            phase = .ended
        }
    }

    private func run() async {
        phase = .connecting
        endReason = nil
        keyNote = nil
        let request: TerminalRequest
        do {
            request = try await makeRequest()
        } catch {
            end(SessionModel.reason(of: error))
            return
        }
        let backend = context.makeTerminal(request)
        self.backend?.close()
        self.backend = backend
        generation += 1
        let pump = OutputPump(model: self, generation: generation)
        backend.onOutput = { bytes in pump.append(bytes) }
        let view = terminalView
        // On Matgate the line waits for its answer: a shell it kept comes back with its screen instead.
        let onMatgate = request.matgate != nil
        if everConnected && !onMatgate {
            feed(Array(("\r\n\u{1b}[2m— " + String(localized: "New connection") + " —\u{1b}[0m\r\n").utf8))
        }
        do {
            try await backend.connect(host: TerminalHost(model: self, generation: generation), columns: view.getTerminal().cols,
                                      rows: view.getTerminal().rows)
        } catch {
            backend.close()
            if closing || suspending || Task.isCancelled { return }
            end(SessionModel.reason(of: error))
            return
        }
        if closing || suspending || Task.isCancelled {
            backend.close()
            return
        }
        if onMatgate {
            if backend.reattached {
                // what the shell printed last comes next and draws the screen again: from a clean emulator
                feed(Array("\u{1b}c".utf8))
            } else if everConnected {
                feed(Array(("\r\n\u{1b}[2m— " + String(localized: "New connection") + " —\u{1b}[0m\r\n").utf8))
            }
        }
        everConnected = true
        phase = .live
        if let ssh = backend as? SSHTerminal { signedInAs = ssh.signedInAs }
        // the view may have changed its size while the sign-in ran
        sentColumns = view.getTerminal().cols
        sentRows = view.getTerminal().rows
        backend.resize(columns: sentColumns, rows: sentRows)
        let reason = await backend.run()
        if closing || Task.isCancelled { return }
        if suspending {
            phase = .suspended
            runner = nil
            return
        }
        end(reason)
    }

    private func makeRequest() async throws -> TerminalRequest {
        if context.isDemo(target) {
            return TerminalRequest(target: SSHTerminal.Target(host: "demo"), demo: true)
        }
        if target.kind == .matgate {
            guard let account = target.matgateAccountID, let connection = target.matgateConnectionID else {
                throw ScreenError(.other, String(localized: "The connection no longer exists."))
            }
            guard let signIn = await context.matgate(account) else {
                throw ScreenError(.signedOut, String(localized: "The Matgate signed this device out."))
            }
            let size = terminalView.getTerminal()
            return TerminalRequest(target: SSHTerminal.Target(host: ""),
                                   matgate: .init(server: signIn.server, connection: connection.uuidString.lowercased(), token: signIn.token,
                                                  session: matgateSession, columns: size.cols, rows: size.rows))
        }
        guard target.kind == .local, let id = target.connectionID, let connection = context.connection(id) else {
            throw ScreenError(.other, String(localized: "The connection no longer exists."))
        }
        var ssh = SSHTerminal.Target(host: connection.host, port: connection.effectivePort)
        ssh.userName = given?.userName.isEmpty == false ? given!.userName : connection.userName
        ssh.password = given?.password ?? context.vault.password(for: id) ?? ""
        ssh.privateKey = context.vault.privateKey(for: id)
        ssh.passphrase = givenPassphrase ?? context.vault.passphrase(for: id)
        return TerminalRequest(target: ssh)
    }

    private func end(_ reason: EndReason) {
        if reason == .signedOut, let account = target.matgateAccountID {
            context.signedOut(account)
        }
        endReason = reason
        phase = .ended
        runner = nil
    }

    // MARK: - input and output

    /// What the shell printed (on the main thread, in order).
    fileprivate func received(_ bytes: [UInt8], generation: Int) {
        guard generation == self.generation, !closing else { return }
        feed(bytes)
    }

    private func feed(_ bytes: [UInt8]) {
        terminalView.feed(byteArray: bytes[...])
    }

    /// Keys and text of the person (SwiftTerm's encoding: UTF-8, escape sequences).
    func send(_ bytes: [UInt8]) {
        guard phase == .live else { return }
        // the size first: a key after the view changed must find the shell at the new size
        syncSize()
        backend?.send(bytes)
    }

    /// The view's size in characters changed: the server is told (a window-change request).
    func terminalResized(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        guard phase == .live else { return }
        sentColumns = columns
        sentRows = rows
        backend?.resize(columns: columns, rows: rows)
    }

    /// The terminal's size as the emulator has it now, told to the engine if it is not the size told last (after every layout of the container
    /// and before every key – a belt to SwiftTerm's own callback; only a change is sent).
    func syncSize() {
        guard let view = _terminalView else { return }
        let terminal = view.getTerminal()
        guard phase == .live, terminal.cols != sentColumns || terminal.rows != sentRows else { return }
        terminalResized(columns: terminal.cols, rows: terminal.rows)
    }

    func setTitle(_ title: String) {
        self.title = String(title.prefix(200))
    }

    /// OSC 52 of the shell: text onto this device's clipboard (as the remote clipboard of a desktop: never a prompt).
    func copyToDevice(_ text: String) {
        guard !text.isEmpty else { return }
        context.copyToDevice(text, context.defaults.bool(forKey: Preferences.universalClipboard))
    }

    // MARK: - the app's life

    func enterBackground() {}

    /// iOS's time in the background is up: the connection closes; it connects again when the app is back.
    func backgroundExpired() {
        guard phase != .ended, phase != .suspended, phase != .waiting else { return }
        suspending = true
        answerCredentials(nil)
        answerPassphrase(nil)
        answerHostKey(.cancel)
        backend?.detach()
        runner?.cancel()
        runner = nil
        phase = .suspended
    }

    func enterForeground() {
        if phase == .suspended { reconnect() }
    }

    // MARK: - the sheets

    fileprivate func isCurrent(_ generation: Int) -> Bool {
        !closing && !suspending && generation == self.generation
    }

    fileprivate func askCredentials(_ request: CredentialRequest, generation: Int) async -> Credentials? {
        guard isCurrent(generation) else { return nil }
        // a reconnect: what was typed into the sheet this session, once (a refusal asks again)
        if !request.failed, let given, request.need.contains(.password) ? !given.password.isEmpty : !given.userName.isEmpty {
            return given
        }
        let before = phase
        phase = .authenticating
        let answer: Credentials? = await withCheckedContinuation { continuation in
            credentialWaiter?.resume(returning: nil)
            credentialWaiter = continuation
            credentialPrompt = SessionModel.CredentialPrompt(request: request, canRemember: target.kind == .local)
        }
        if phase == .authenticating { phase = before == .authenticating ? .connecting : before }
        return answer
    }

    func answerCredentials(_ answer: Credentials?) {
        credentialPrompt = nil
        guard let waiter = credentialWaiter else { return }
        credentialWaiter = nil
        if let answer {
            var kept = given ?? Credentials(userName: "", password: "")
            if !answer.userName.isEmpty { kept.userName = answer.userName }
            if !answer.password.isEmpty { kept.password = answer.password }
            given = kept
            if answer.remember, target.kind == .local, let id = target.connectionID, !answer.password.isEmpty {
                context.vault.setPassword(answer.password, for: id)
            }
        }
        waiter.resume(returning: answer)
    }

    fileprivate func askPassphrase(failed: Bool, generation: Int) async -> String? {
        guard isCurrent(generation) else { return nil }
        if !failed, let givenPassphrase { return givenPassphrase }
        let keyName = target.connectionID.flatMap { context.connection($0)?.keyFile } ?? ""
        let before = phase
        phase = .authenticating
        let answer: (String, Bool)? = await withCheckedContinuation { continuation in
            passphraseWaiter?.resume(returning: nil)
            passphraseWaiter = continuation
            passphrasePrompt = PassphrasePrompt(failed: failed, keyName: keyName)
        }
        if phase == .authenticating { phase = before == .authenticating ? .connecting : before }
        guard let (passphrase, remember) = answer else { return nil }
        givenPassphrase = passphrase
        if remember, let id = target.connectionID {
            context.vault.setPassphrase(passphrase, for: id)
        }
        return passphrase
    }

    /// The passphrase sheet's answer (nil: Abbrechen – the key is left out, the password may still do).
    func answerPassphrase(_ answer: (passphrase: String, remember: Bool)?) {
        passphrasePrompt = nil
        guard let waiter = passphraseWaiter else { return }
        passphraseWaiter = nil
        waiter.resume(returning: answer.map { ($0.passphrase, $0.remember) })
    }

    fileprivate func decideHostKey(_ key: SSHHostKey, generation: Int) async -> TrustDecision {
        guard isCurrent(generation) else { return .reject }
        let fingerprint = KnownHosts.normalized(key.sha256)
        let kind: SessionModel.CertificatePrompt.Kind
        switch context.knownHosts.verdict(host: key.host, port: key.port, sha256: key.sha256, scheme: Self.knownHostsScheme) {
        case .known:
            return .trustAndRemember
        case .unknown:
            if trustedOnce.contains(fingerprint) { return .trustOnce }
            kind = .unknown
        case .changed(let previous):
            kind = .changed(previous: previous)
        }
        let before = phase
        phase = .hostKey
        let answer: SessionModel.CertificateAnswer = await withCheckedContinuation { continuation in
            hostKeyWaiter?.resume(returning: .cancel)
            hostKeyWaiter = continuation
            hostKeyPrompt = HostKeyPrompt(key: key, kind: kind)
        }
        if phase == .hostKey { phase = before == .hostKey ? .connecting : before }
        switch answer {
        case .trust:
            context.knownHosts.trust(host: key.host, port: key.port, sha256: key.sha256, subject: key.algorithmName, scheme: Self.knownHostsScheme)
            return .trustAndRemember
        case .once:
            trustedOnce.insert(fingerprint)
            return .trustOnce
        case .cancel:
            return .reject
        }
    }

    func answerHostKey(_ answer: SessionModel.CertificateAnswer) {
        hostKeyPrompt = nil
        guard let waiter = hostKeyWaiter else { return }
        hostKeyWaiter = nil
        waiter.resume(returning: answer)
    }

    // MARK: - words

    var status: String {
        switch phase {
        case .waiting, .connecting: return String(localized: "Connecting…")
        case .authenticating: return String(localized: "Signing in…")
        case .hostKey: return String(localized: "Checking the host key…")
        case .live:
            let size = columns > 0 ? " · \(columns) × \(rows)" : ""
            return signedInAs.isEmpty ? String(localized: "Connected") + size : String(localized: "Connected as \(signedInAs)") + size
        case .suspended: return String(localized: "Paused")
        case .ended: return Self.endText(endReason)
        }
    }

    static func endText(_ reason: EndReason?) -> String {
        switch reason {
        case .remoteClosed(let message?) where message.hasPrefix("exit "):
            let code = message.dropFirst(5)
            return code == "0" ? String(localized: "The shell has ended.") : String(localized: "The shell has ended (exit code \(String(code))).")
        case .remoteClosed(let message?) where message.hasPrefix("signal "):
            let signal = String(message.dropFirst(7))
            return String(localized: "The shell was ended by a signal (\(signal)).")
        case .remoteClosed:
            return String(localized: "The server closed the connection.")
        case .certificateRejected:
            return String(localized: "The host key was not trusted.")
        default:
            return SessionScreen.endText(reason)
        }
    }
}

/// The SSH engine's host of one connection: the model while that connection is its current one (held weakly; what an older connection or one of a
/// closed session still asks is refused).
final class TerminalHost: SSHHost, @unchecked Sendable {
    private weak var model: TerminalModel?
    let generation: Int

    @MainActor
    init(model: TerminalModel, generation: Int) {
        self.model = model
        self.generation = generation
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        guard let model else { return nil }
        return await model.askCredentials(request, generation: generation)
    }

    func passphrase(failed: Bool) async -> String? {
        guard let model else { return nil }
        return await model.askPassphrase(failed: failed, generation: generation)
    }

    func trust(_ key: SSHHostKey) async -> TrustDecision {
        guard let model else { return .reject }
        return await model.decideHostKey(key, generation: generation)
    }
}

/// What the shell prints comes on NIO's thread in many small pieces: gathered and handed to the main thread at most once per turn of its run loop.
final class OutputPump: @unchecked Sendable {
    private weak var model: TerminalModel?
    private let generation: Int
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var scheduled = false

    @MainActor
    init(model: TerminalModel, generation: Int) {
        self.model = model
        self.generation = generation
    }

    func append(_ bytes: [UInt8]) {
        let schedule: Bool = lock.withLock {
            pending += bytes
            if scheduled { return false }
            scheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.flush()
            }
        }
    }

    @MainActor
    private func flush() {
        let bytes: [UInt8] = lock.withLock {
            scheduled = false
            defer { pending = [] }
            return pending
        }
        guard !bytes.isEmpty else { return }
        model?.received(bytes, generation: generation)
    }
}

/// SwiftTerm's delegate (UIKit calls it on the main thread) to the model.
final class TerminalBridge: NSObject, TerminalViewDelegate {
    private weak var model: TerminalModel?

    @MainActor
    init(model: TerminalModel) {
        self.model = model
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { model?.terminalResized(columns: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { model?.setTitle(title) }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { model?.send(bytes) }
    }

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { UIApplication.shared.open(url) }
    }

    func bell(source: TerminalView) {
        MainActor.assumeIsolated { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        let text = String(decoding: content, as: UTF8.self)
        MainActor.assumeIsolated { model?.copyToDevice(text) }
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// SwiftTerm's view with what MatGate adds: iOS's paste control as a paste target (the key bar's "Einfügen" – no question of iOS), the Option key
/// left to the keyboard layout (a German Mac keyboard types @, |, {, } with it), dark colours.
final class MatTerminalView: TerminalView {
    weak var model: TerminalModel?

    override init(frame: CGRect, font: UIFont?) {
        super.init(frame: frame, font: font)
        optionAsMetaKey = false
        nativeBackgroundColor = UIColor(white: 0.06, alpha: 1)
        nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        caretColor = UIColor(red: 0.36, green: 0.76, blue: 0.66, alpha: 1)
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        // a steady cursor: a blinking one is an endless animation (battery; XCUITest waits for the app to be idle) – a shell may still ask for one
        getTerminal().setCursorStyle(.steadyBlock)
        accessibilityIdentifier = "terminal"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func paste(itemProviders: [NSItemProvider]) {
        for provider in itemProviders where provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
                guard let text = value as? String, !text.isEmpty else { return }
                DispatchQueue.main.async {
                    self?.pasteText(text)
                }
            }
            return
        }
    }

    /// Text as a paste: bracketed when the shell asked for it (a pasted command does not run line by line).
    func pasteText(_ text: String) {
        let terminal = getTerminal()
        if terminal.bracketedPasteMode { send(data: EscapeSequences.bracketedPasteStart[...]) }
        send(txt: text)
        if terminal.bracketedPasteMode { send(data: EscapeSequences.bracketedPasteEnd[...]) }
    }

    /// Sends a key of the key bar (arrows, Home/End as the shell's cursor mode wants them).
    func sendKey(_ key: TerminalKey) {
        let app = getTerminal().applicationCursor
        switch key {
        case .escape: send(data: EscapeSequences.cmdEsc[...])
        case .tab: send(data: EscapeSequences.cmdTab[...])
        case .up: send(data: (app ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)[...])
        case .down: send(data: (app ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)[...])
        case .left: send(data: (app ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal)[...])
        case .right: send(data: (app ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal)[...])
        case .home: send(data: (app ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal)[...])
        case .end: send(data: (app ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal)[...])
        case .pageUp: send(data: EscapeSequences.cmdPageUp[...])
        case .pageDown: send(data: EscapeSequences.cmdPageDown[...])
        case .delete: send(data: EscapeSequences.cmdDelKey[...])
        case .function(let n): send(data: EscapeSequences.cmdF[max(0, min(11, n - 1))][...])
        case .text(let text):
            // through SwiftTerm's own path, so a sticky Ctrl or Alt of the bar applies
            insertText(text)
        }
    }

    #if DEBUG
    /// The screen in words for the UI tests: "phase=live size=80x24 text=<the last lines, joined by ␤>" (`accessibilityValue` of `terminal`).
    var probe: String {
        let terminal = getTerminal()
        var lines: [String] = []
        for row in 0..<terminal.rows {
            if let line = terminal.getLine(row: row)?.translateToString(trimRight: true), !line.isEmpty { lines.append(line) }
        }
        return "phase=\(model.map { "\($0.phase)" } ?? "?") size=\(terminal.cols)x\(terminal.rows) sent=\(model?.sentSize ?? "") text=" + lines.suffix(12).joined(separator: "\u{2424}")
    }

    override var accessibilityValue: String? {
        get { probe }
        set {}
    }
    #endif
}

/// A key of the terminal's key bar.
enum TerminalKey: Equatable {
    case escape, tab, up, down, left, right, home, end, pageUp, pageDown, delete
    case function(Int)
    case text(String)
}

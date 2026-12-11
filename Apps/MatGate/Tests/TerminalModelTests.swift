import MatRemoteCore
import MatSSH
import XCTest
@testable import MatGate

/// The terminal model with a fake SSH backend (docs/MATGATE.md › 16): what it asks the engine for (password, key and passphrase from the keychain),
/// the sheets (password saved only when asked, the passphrase), the host key on first use under `ssh://` in the known hosts (a changed one is a
/// warning), the output into SwiftTerm, a resize to the server, the end words, "Neu verbinden", the manager, the library and the key in the vault.
@MainActor
final class TerminalModelTests: XCTestCase {
    final class FakeTerminal: TerminalBackend, @unchecked Sendable {
        var onOutput: (@Sendable ([UInt8]) -> Void)?
        let request: TerminalRequest
        private let script: @Sendable (FakeTerminal, SSHHost) async throws -> Void
        private let lock = NSLock()
        private var waiter: CheckedContinuation<EndReason, Never>?
        private var ended: EndReason?
        private(set) var sent: [[UInt8]] = []
        private(set) var sizes: [String] = []
        private(set) var closed = false
        private(set) var detached = false
        /// What a terminal on Matgate says after its "ready": a kept shell was handed over.
        var reattached = false

        init(request: TerminalRequest, script: @escaping @Sendable (FakeTerminal, SSHHost) async throws -> Void) {
            self.request = request
            self.script = script
        }

        func connect(host: SSHHost, columns: Int, rows: Int) async throws {
            lock.withLock { sizes.append("\(columns)x\(rows)") }
            try await script(self, host)
        }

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

        func end(_ reason: EndReason) {
            let waiting: CheckedContinuation<EndReason, Never>? = lock.withLock {
                if ended != nil { return nil }
                ended = reason
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume(returning: reason)
        }

        func print(_ text: String) { onOutput?(Array(text.utf8)) }
        func send(_ bytes: [UInt8]) { lock.withLock { sent.append(bytes) } }
        func resize(columns: Int, rows: Int) { lock.withLock { sizes.append("\(columns)x\(rows)") } }

        func close() {
            lock.withLock { closed = true }
            end(.userClosed)
        }

        /// As the engines: SSH of this device closes (the protocol's default), a terminal on Matgate only lets go.
        func detach() {
            guard request.matgate != nil else { return close() }
            lock.withLock { detached = true }
            end(.network("detached"))
        }
    }

    final class Made: @unchecked Sendable {
        var terminals: [FakeTerminal] = []
        var copied: [String] = []
    }

    private struct Setup {
        let context: SessionContext
        let made: Made
        let vault: Vault
        let hosts: KnownHosts
    }

    private let hostKey = SSHHostKey(host: "nas.local", port: 22, algorithm: "ssh-ed25519", sha256: String(repeating: "ab", count: 32),
                                     fingerprint: "SHA256:q6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s", publicKey: "ssh-ed25519 AAAA")

    private func setup(_ connections: [RemoteConnection], vault: [String: String] = [:], demo: Bool = false, matgate: URL? = nil,
                       script: @escaping @Sendable (Int, FakeTerminal, SSHHost) async throws -> Void = { _, _, _ in }) -> Setup {
        let made = Made()
        let secrets = Vault(secrets: MemorySecrets(vault))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalTests-" + UUID().uuidString, isDirectory: true)
        let hosts = KnownHosts(folder: folder)
        var context = SessionContext(
            connection: { id in connections.first { $0.id == id } },
            matgate: { _ in matgate.map { ($0, "device-token") } },
            vault: secrets,
            knownHosts: hosts,
            defaults: UserDefaults(suiteName: "TerminalModelTests-" + UUID().uuidString)!,
            clock: SystemSessionClock(),
            makeBackend: { _ in DemoBackend(size: PixelSize(width: 64, height: 48)) },
            copyToDevice: { text, _ in made.copied.append(text) },
            isDemo: { _ in demo },
            savePointerMode: { _, _ in },
            signedOut: { _ in },
            screenSize: { CGSize(width: 430, height: 932) },
            networkIsExpensive: { false })
        context.makeTerminal = { request in
            let number = made.terminals.count + 1
            let terminal = FakeTerminal(request: request) { terminal, host in try await script(number, terminal, host) }
            made.terminals.append(terminal)
            return terminal
        }
        return Setup(context: context, made: made, vault: secrets, hosts: hosts)
    }

    private func connection(user: String = "admin", port: Int = 0) -> RemoteConnection {
        var c = RemoteConnection()
        c.name = "NAS-Konsole"
        c.protocolKind = .ssh
        c.host = "nas.local"
        c.port = port
        c.userName = user
        return c
    }

    private func target(_ c: RemoteConnection) -> SessionTarget {
        SessionTarget(.local(c))!
    }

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

    private func screenText(_ model: TerminalModel) -> String {
        let terminal = model.terminalView.getTerminal()
        return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }.joined(separator: "\n")
    }

    // MARK: - connecting

    func testTheRequestTakesPasswordKeyAndPassphraseFromTheVault() async {
        let c = connection(port: 2222)
        let s = setup([c], vault: [Vault.account(c.id): "pw", Vault.keyAccount(c.id): "-----BEGIN OPENSSH PRIVATE KEY-----",
                                   Vault.passphraseAccount(c.id): "pp"]) { _, terminal, _ in
            terminal.print("Willkommen\r\n$ ")
        }
        let model = TerminalModel(target: target(c), context: s.context)
        XCTAssertEqual(model.phase, .waiting)
        model.start()
        await eventually("live") { model.phase == .live }
        let request = s.made.terminals[0].request
        XCTAssertFalse(request.demo)
        XCTAssertEqual(request.target.host, "nas.local")
        XCTAssertEqual(request.target.port, 2222)
        XCTAssertEqual(request.target.userName, "admin")
        XCTAssertEqual(request.target.password, "pw")
        XCTAssertEqual(request.target.privateKey, "-----BEGIN OPENSSH PRIVATE KEY-----")
        XCTAssertEqual(request.target.passphrase, "pp")
        XCTAssertEqual(request.target.term, "xterm-256color")
        await eventually("the greeting on the screen") { screenText(model).contains("Willkommen") }
        XCTAssertEqual(model.status.hasPrefix(String(localized: "Connected")), true)
    }

    func testTheDefaultPortIs22AndTheDemoOpensTheInventedShell() async {
        let c = connection()
        XCTAssertEqual(c.effectivePort, 22)
        let s = setup([c], demo: true)
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        XCTAssertTrue(s.made.terminals[0].request.demo)
    }

    func testTypingAndAResizeGoToTheServer() async {
        let c = connection()
        let s = setup([c])
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        model.send(Array("ls\r".utf8))
        XCTAssertEqual(s.made.terminals[0].sent, [Array("ls\r".utf8)])
        model.terminalResized(columns: 120, rows: 40)
        XCTAssertEqual(s.made.terminals[0].sizes.last, "120x40")
        XCTAssertEqual(model.columns, 120)
    }

    func testThePasswordSheetSavesOnlyWhenAskedAndAReconnectUsesWhatWasTyped() async {
        let c = connection()
        let s = setup([c]) { number, terminal, host in
            let answer = await host.credentials(CredentialRequest(need: [.password], userName: "admin"))
            guard answer?.password == "typed" else { throw ScreenError(.logonFailure, "refused") }
            terminal.print("ok\r\n")
        }
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("the sheet") { model.credentialPrompt != nil }
        XCTAssertEqual(model.phase, .authenticating)
        XCTAssertTrue(model.credentialPrompt?.canRemember ?? false)
        model.answerCredentials(Credentials(userName: "admin", password: "typed", remember: false))
        await eventually("live") { model.phase == .live }
        XCTAssertNil(s.vault.password(for: c.id), "not saved without the switch")

        // the shell ends; "Neu verbinden" does not ask again and writes a line between the shells
        s.made.terminals[0].end(.remoteClosed("exit 0"))
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(TerminalModel.endText(model.endReason), String(localized: "The shell has ended."))
        model.reconnect()
        await eventually("live again") { model.phase == .live && s.made.terminals.count == 2 }
        XCTAssertNil(model.credentialPrompt)
        await eventually("the line") { screenText(model).contains(String(localized: "New connection")) }

        // saved when asked
        s.made.terminals[1].end(.network("gone"))
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .network("gone"))
    }

    func testRememberingThePasswordAndThePassphrase() async {
        let c = connection()
        let s = setup([c]) { _, _, host in
            _ = await host.passphrase(failed: false)
            _ = await host.credentials(CredentialRequest(need: [.password], userName: "admin", failed: true))
        }
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("the passphrase sheet") { model.passphrasePrompt != nil }
        XCTAssertFalse(model.passphrasePrompt?.failed ?? true)
        model.answerPassphrase((passphrase: "pp", remember: true))
        await eventually("the password sheet") { model.credentialPrompt != nil }
        model.answerCredentials(Credentials(userName: "admin", password: "pw", remember: true))
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(s.vault.passphrase(for: c.id), "pp")
        XCTAssertEqual(s.vault.password(for: c.id), "pw")
    }

    func testCancellingThePasswordEndsTheSession() async {
        let c = connection()
        let s = setup([c]) { _, _, host in
            guard await host.credentials(CredentialRequest(need: [.password])) != nil else { throw ScreenError(.cancelled, "cancelled") }
        }
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("the sheet") { model.credentialPrompt != nil }
        model.answerCredentials(nil)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .userClosed)
    }

    // MARK: - the host key

    func testAnUnknownHostKeyIsAskedTrustedAndThenKnown() async {
        let c = connection()
        let key = hostKey
        let decisions = Decisions()
        let s = setup([c]) { _, _, host in
            let decision = await host.trust(key)
            decisions.append(decision)
            if decision == .reject { throw ScreenError(.certificate, "refused") }
        }
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("the host key sheet") { model.hostKeyPrompt != nil }
        XCTAssertEqual(model.phase, .hostKey)
        XCTAssertEqual(model.hostKeyPrompt?.kind, .unknown)
        model.answerHostKey(.trust)
        await eventually("live") { model.phase == .live }
        XCTAssertEqual(decisions.all, [.trustAndRemember])
        XCTAssertEqual(s.hosts.verdict(host: "nas.local", port: 22, sha256: key.sha256, scheme: "ssh"), .known)
        XCTAssertEqual(s.hosts.verdict(host: "nas.local", port: 22, sha256: key.sha256), .unknown, "a host key is no certificate")
        XCTAssertEqual(s.hosts.all().first?.key, "ssh://nas.local:22")
        XCTAssertEqual(s.hosts.all().first?.entry.subject, "Ed25519")
        XCTAssertEqual(KnownHosts.display(key: "ssh://nas.local:22", sha256: key.sha256), SSHHostKey.openSSHFingerprint(hex: key.sha256))

        // known: not asked again
        s.made.terminals[0].end(.remoteClosed("exit 0"))
        await eventually("ended") { model.phase == .ended }
        model.reconnect()
        await eventually("live again") { model.phase == .live && s.made.terminals.count == 2 }
        XCTAssertEqual(decisions.all, [.trustAndRemember, .trustAndRemember])
    }

    func testAChangedHostKeyIsAWarningAndCancelEnds() async {
        let c = connection()
        var key = hostKey
        key.sha256 = String(repeating: "cd", count: 32)
        let changed = key
        let s = setup([c]) { _, _, host in
            if await host.trust(changed) == .reject { throw ScreenError(.certificate, "The host key was not trusted.") }
        }
        s.hosts.trust(host: "nas.local", port: 22, sha256: hostKey.sha256, scheme: "ssh")
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("the warning") { model.hostKeyPrompt != nil }
        XCTAssertEqual(model.hostKeyPrompt?.kind, .changed(previous: hostKey.sha256))
        model.answerHostKey(.cancel)
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .certificateRejected)
        XCTAssertEqual(TerminalModel.endText(model.endReason), String(localized: "The host key was not trusted."))
    }

    // MARK: - the app's life and the manager

    func testTheBackgroundSuspendsAndTheForegroundConnectsAgain() async {
        let c = connection()
        let s = setup([c])
        let model = TerminalModel(target: target(c), context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        model.backgroundExpired()
        XCTAssertEqual(model.phase, .suspended)
        XCTAssertTrue(s.made.terminals[0].closed)
        model.enterForeground()
        await eventually("live again") { model.phase == .live && s.made.terminals.count == 2 }
    }

    func testTheManagerOpensATerminalForSSHAndClosesIt() async {
        let c = connection()
        let s = setup([c])
        let manager = SessionManager(context: s.context)
        let id = manager.open(target(c))
        XCTAssertNotNil(manager.terminal(id))
        XCTAssertNil(manager.model(id), "no desktop session for SSH")
        XCTAssertEqual(manager.sessions.map(\.id), [id])
        XCTAssertEqual(manager.presented, id)
        manager.terminal(id)?.start()
        await eventually("live") { manager.terminal(id)?.phase == .live }
        XCTAssertEqual(manager.open(target(c)), id, "opened again: the same terminal")
        XCTAssertEqual(manager.sessions.count, 1)
        manager.close(id)
        XCTAssertNil(manager.terminal(id))
        XCTAssertTrue(manager.sessions.isEmpty)
        XCTAssertTrue(s.made.terminals[0].closed)
    }

    func testOSC52CopiesToTheDeviceAndTheEndTexts() {
        let c = connection()
        let s = setup([c])
        let model = TerminalModel(target: target(c), context: s.context)
        model.copyToDevice("kopiert")
        XCTAssertEqual(s.made.copied, ["kopiert"])
        let code = "3", signal = "KILL"
        XCTAssertEqual(TerminalModel.endText(.remoteClosed("exit 3")), String(localized: "The shell has ended (exit code \(code))."))
        XCTAssertEqual(TerminalModel.endText(.remoteClosed("signal KILL")), String(localized: "The shell was ended by a signal (\(signal))."))
        XCTAssertEqual(TerminalModel.endText(.remoteClosed(nil)), String(localized: "The server closed the connection."))
        model.setFontSize(100)
        XCTAssertEqual(model.fontSize, TerminalModel.fontSizes.upperBound)
    }

    // MARK: - the library and the vault

    func testAMatgateSSHConnectionOpensOnlyOnAMatgateWithTerminalsForApps() {
        var item = MatgateConnectionItem(name: "Router", protocolName: "ssh", host: "router")
        let entry = ConnectionEntry.matgate(account: UUID(), item: item)
        XCTAssertEqual(entry.protocolKind, .ssh)
        XCTAssertFalse(entry.isSupported, "a Matgate before 0.75.0 has no terminal for a device token")
        XCTAssertNil(SessionTarget(entry))
        item.opensTerminal = true
        XCTAssertTrue(ConnectionEntry.matgate(account: UUID(), item: item).isSupported)
        XCTAssertTrue(ConnectionEntry.local(connection()).isSupported)

        XCTAssertTrue(MatgateAccount.version("0.75.0-ci.720", isAtLeast: [0, 75, 0]))
        XCTAssertTrue(MatgateAccount.version("1.0", isAtLeast: [0, 75, 0]))
        XCTAssertFalse(MatgateAccount.version("0.74.0-ci.716", isAtLeast: [0, 75, 0]))
        XCTAssertFalse(MatgateAccount.version("", isAtLeast: [0, 75, 0]))
        var account = MatgateAccount(name: "Matgate", serverUrl: "https://gate.example.invalid")
        account.lastVersion = "0.75.0-app-ssh"
        XCTAssertTrue(account.hasTerminals)
    }

    func testATerminalOnMatgateGetsItsShellBackAfterTheBackground() async throws {
        let account = UUID()
        let connectionID = UUID()
        let item = MatgateConnectionItem(id: connectionID, name: "Router", protocolName: "ssh", host: "router")
        var withTerminals = item
        withTerminals.opensTerminal = true
        let target = try XCTUnwrap(SessionTarget(.matgate(account: account, item: withTerminals)))
        let s = setup([], matgate: URL(string: "https://gate.example.invalid")!) { number, terminal, _ in
            if number == 2 { terminal.reattached = true }
        }
        let model = TerminalModel(target: target, context: s.context)
        model.start()
        await eventually("live") { model.phase == .live }
        let first = s.made.terminals[0]
        let on = try XCTUnwrap(first.request.matgate)
        XCTAssertEqual(on.connection, connectionID.uuidString.lowercased())
        XCTAssertEqual(on.token, "device-token")
        XCTAssertEqual(on.session, model.matgateSession)
        XCTAssertNil(model.credentialPrompt, "Matgate signs in itself")
        first.print("demo@router:~$ ")

        model.backgroundExpired()
        XCTAssertEqual(model.phase, .suspended)
        XCTAssertTrue(first.detached, "the shell stays on Matgate")
        XCTAssertFalse(first.closed)
        model.enterForeground()
        await eventually("live again") { model.phase == .live && s.made.terminals.count == 2 }
        XCTAssertEqual(s.made.terminals[1].request.matgate?.session, on.session, "the same shell")

        model.close()
        XCTAssertTrue(s.made.terminals[1].closed, "Trennen ends the shell on Matgate")
    }

    func testATerminalOnASignedOutMatgateEndsSignedOut() async throws {
        var item = MatgateConnectionItem(name: "Router", protocolName: "ssh", host: "router")
        item.opensTerminal = true
        let target = try XCTUnwrap(SessionTarget(.matgate(account: UUID(), item: item)))
        let s = setup([])
        let model = TerminalModel(target: target, context: s.context)
        model.start()
        await eventually("ended") { model.phase == .ended }
        XCTAssertEqual(model.endReason, .signedOut)
        XCTAssertTrue(s.made.terminals.isEmpty)
    }

    func testTheKeyFileStaysOnAnSSHConnectionAndTheKeyLivesInTheVault() async throws {
        var c = connection()
        c.keyFile = "id_ed25519"
        c.domain = "nope"
        c.sessionOnMatgate = true
        let normalized = LibraryRules.normalize(c)
        XCTAssertEqual(normalized.keyFile, "id_ed25519")
        XCTAssertEqual(normalized.domain, "")
        XCTAssertFalse(normalized.sessionOnMatgate)

        var rdp = c
        rdp.protocolKind = .rdp
        XCTAssertEqual(LibraryRules.normalize(rdp).keyFile, "", "an RDP connection has no key")

        let vault = Vault(secrets: MemorySecrets())
        vault.setPassword("pw", for: c.id)
        vault.setPrivateKey("KEY", for: c.id)
        vault.setPassphrase("pp", for: c.id)
        vault.forgetPassword(c.id)
        XCTAssertNil(vault.password(for: c.id))
        XCTAssertEqual(vault.privateKey(for: c.id), "KEY", "forgetting the password keeps the key")
        vault.setPrivateKey("NEW", for: c.id)
        XCTAssertNil(vault.passphrase(for: c.id), "a new key drops the old passphrase")
        vault.forget(c.id)
        XCTAssertNil(vault.privateKey(for: c.id))
    }

    func testThixGatesSshNameRoundTrips() throws {
        XCTAssertEqual(RemoteProtocol(name: "Ssh"), .ssh)
        XCTAssertEqual(RemoteProtocol(matgateName: "ssh"), .ssh)
        XCTAssertEqual(RemoteProtocol.ssh.name, "Ssh")
        XCTAssertEqual(RemoteProtocol.ssh.label, "SSH")
        XCTAssertEqual(RemoteProtocol.ssh.symbol, "terminal")
        XCTAssertTrue(RemoteProtocol.ssh.isTerminal)
        let data = try JSONEncoder().encode([RemoteProtocol.ssh])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["Ssh"]"#)
        XCTAssertEqual(try JSONDecoder().decode([RemoteProtocol].self, from: Data("[2]".utf8)), [.ssh], "ThixGate's number of Ssh")
    }
}

final class Decisions: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TrustDecision] = []
    func append(_ value: TrustDecision) { lock.withLock { values.append(value) } }
    var all: [TrustDecision] { lock.withLock { values } }
}

import Foundation
import MatRemoteCore
import Network
import NIOCore
import NIOSSH
import NIOTransportServices

/// What an SSH session asks of the app while it connects: the host key (trust on first use, as an RDP certificate), a user name and password, the
/// passphrase of a key. All of them may take as long as the person needs (a sheet).
public protocol SSHHost: AnyObject, Sendable {
    /// The user name and/or password (`request.need`); nil = cancelled.
    func credentials(_ request: CredentialRequest) async -> Credentials?
    /// The passphrase of the key file (`failed`: the one before did not open it); nil = go on without the key.
    func passphrase(failed: Bool) async -> String?
    func trust(_ key: SSHHostKey) async -> TrustDecision
}

/// A terminal on an SSH server (docs/MATGATE.md › SSH): SwiftNIO SSH over Network.framework (`NIOTransportServices`), a session channel with a PTY
/// (`xterm-256color`) and a shell; the bytes both ways, the window size when the view changes. Signs in with a key (Ed25519, ECDSA – OpenSSH,
/// PKCS#8, SEC1; a passphrase asked) and/or a password (asked when none is stored or the one stored was refused; three tries, as OpenSSH).
/// No agent, no port forwarding, no keyboard-interactive (SwiftNIO SSH offers only public key and password).
public final class SSHTerminal: @unchecked Sendable {
    public struct Target: Sendable, Equatable {
        public var host: String
        public var port: Int
        public var userName: String
        /// The stored password ("" = none: asked when the server wants one).
        public var password: String
        /// The text of the key file, if any.
        public var privateKey: String?
        /// The stored passphrase of the key, if any.
        public var passphrase: String?
        public var term: String

        public init(host: String, port: Int = 22, userName: String = "", password: String = "", privateKey: String? = nil, passphrase: String? = nil,
                    term: String = "xterm-256color") {
            self.host = host
            self.port = port
            self.userName = userName
            self.password = password
            self.privateKey = privateKey
            self.passphrase = passphrase
            self.term = term
        }
    }

    public let target: Target
    /// The bytes the shell printed (stdout and stderr), on NIO's thread in the order they came.
    public var onOutput: (@Sendable ([UInt8]) -> Void)?
    public var connectTimeout: TimeAmount = .seconds(15)

    private let lock = NSLock()
    private var parent: Channel?
    private var shell: Channel?
    private var closedByUser = false
    private var exitStatus: Int?
    private var exitSignal: String?
    private var failure: String?
    private var size: (columns: Int, rows: Int) = (80, 24)

    public init(target: Target) {
        self.target = target
    }

    deinit {
        parent?.close(promise: nil)
    }

    /// The user name the server accepted (asked when none was stored), once connected.
    public var signedInAs: String { lock.withLock { _signedInAs } }
    private var _signedInAs = ""

    // MARK: - connecting

    /// Connects, checks the host key and signs in, then opens the shell. Throws ScreenError: `.network`, `.certificate` (host key refused),
    /// `.logonFailure` (refused three times or no way to sign in), `.cancelled` (a sheet was cancelled, `close()`), `.protocolError`.
    public func connect(host: SSHHost, columns: Int, rows: Int) async throws {
        lock.withLock { size = (Self.clampColumns(columns), Self.clampRows(rows)) }
        let hostKeys = HostKeyCheck(host: host, address: target.host, port: target.port)
        let auth = SignIn(target: target, host: host)
        let bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
            .connectTimeout(connectTimeout)
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .tcpOptions(Self.tcpOptions())
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    auth.connection = channel
                    let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: hostKeys)),
                                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, ConnectionWatch(terminal: self)])
                }
            }

        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: target.host, port: target.port).get()
        } catch {
            throw ScreenError(.network, Self.describe(error, host: target.host, port: target.port))
        }
        let cancelled: Bool = lock.withLock {
            if closedByUser { return true }
            parent = channel
            return false
        }
        if cancelled {
            channel.close(promise: nil)
            throw ScreenError(.cancelled, "The session was closed.")
        }

        do {
            let shell = try await openShell(on: channel)
            let closed: Bool = lock.withLock {
                self.shell = shell
                return closedByUser
            }
            if closed {
                channel.close(promise: nil)
                throw ScreenError(.cancelled, "The session was closed.")
            }
            lock.withLock { _signedInAs = auth.userName }
        } catch {
            channel.close(promise: nil)
            if lock.withLock({ closedByUser }) { throw ScreenError(.cancelled, "The session was closed.") }
            if hostKeys.rejected { throw ScreenError(.certificate, "The host key was not trusted.") }
            if auth.cancelled { throw ScreenError(.cancelled, "The sign-in was cancelled.") }
            if let words = auth.refusal { throw ScreenError(.logonFailure, words) }
            if let screen = error as? ScreenError { throw screen }
            let said = lock.withLock { failure }
            throw ScreenError(.network, said ?? Self.describe(error, host: target.host, port: target.port))
        }
    }

    /// A session channel with a PTY and a shell; fails when the connection ends before (refused sign-in, a host key not trusted, the network).
    private func openShell(on channel: Channel) async throws -> Channel {
        let (columns, rows) = lock.withLock { size }
        let started = channel.eventLoop.makePromise(of: Void.self)
        let opened = channel.eventLoop.makePromise(of: Channel.self)
        let term = target.term
        channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
            switch result {
            case .failure(let error):
                opened.fail(error)
            case .success(let ssh):
                ssh.createChannel(opened, channelType: .session) { child, type in
                    guard type == .session else { return child.eventLoop.makeFailedFuture(ScreenError(.protocolError, "Not a session channel.")) }
                    return child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(ShellHandler(terminal: self, started: started, term: term,
                                                                                      columns: columns, rows: rows))
                        }
                    }
                }
            }
        }
        // the connection ending first (a refusal, the network) fails both
        channel.closeFuture.whenComplete { _ in
            opened.fail(ChannelError.ioOnClosedChannel)
            started.fail(ChannelError.ioOnClosedChannel)
        }
        let child = try await opened.futureResult.get()
        child.closeFuture.whenComplete { _ in started.fail(ChannelError.ioOnClosedChannel) }
        try await started.futureResult.get()
        return child
    }

    // MARK: - running

    /// Waits until the shell ends: `exit` on the server (`.remoteClosed("exit N")` – never reconnected by itself), the connection broke
    /// (`.network`), `close()` (`.userClosed`).
    public func run() async -> EndReason {
        guard let (shell, parent) = lock.withLock({ () -> (Channel, Channel)? in
            guard let shell = self.shell, let parent = self.parent else { return nil }
            return (shell, parent)
        }) else {
            return lock.withLock { closedByUser } ? .userClosed : .error("Not connected.")
        }
        // whichever ends first: the shell's channel or the whole connection
        let done = shell.eventLoop.makePromise(of: Void.self)
        shell.closeFuture.whenComplete { _ in done.succeed(()) }
        parent.closeFuture.whenComplete { _ in done.succeed(()) }
        try? await done.futureResult.get()
        parent.close(promise: nil)
        return lock.withLock {
            if closedByUser { return .userClosed }
            if let exitSignal { return .remoteClosed("signal \(exitSignal)") }
            if let exitStatus { return .remoteClosed("exit \(exitStatus)") }
            return .network(failure ?? "The connection was closed.")
        }
    }

    /// Bytes typed (UTF-8, escape sequences); dropped while not connected.
    public func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let shell = lock.withLock({ self.shell }) else { return }
        var buffer = shell.allocator.buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        shell.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    /// The terminal's size in characters (the view changed: a window-change request).
    public func resize(columns: Int, rows: Int) {
        let wanted = (Self.clampColumns(columns), Self.clampRows(rows))
        guard let shell = lock.withLock({ () -> Channel? in
            guard size != wanted else { return nil }
            size = wanted
            return self.shell
        }) else { return }
        let request = SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: wanted.0, terminalRowHeight: wanted.1,
                                                                terminalPixelWidth: 0, terminalPixelHeight: 0)
        shell.triggerUserOutboundEvent(request, promise: nil)
    }

    public var columns: Int { lock.withLock { size.columns } }
    public var rows: Int { lock.withLock { size.rows } }

    public func close() {
        let parent: Channel? = lock.withLock {
            closedByUser = true
            return self.parent
        }
        parent?.close(promise: nil)
    }

    // MARK: - what the handlers say

    fileprivate func received(_ bytes: [UInt8]) {
        onOutput?(bytes)
    }

    fileprivate func exited(status: Int?, signal: String?) {
        lock.withLock {
            if let status { exitStatus = status }
            if let signal { exitSignal = signal }
        }
    }

    fileprivate func failed(_ error: Error) {
        lock.withLock {
            if failure == nil { failure = Self.describe(error, host: target.host, port: target.port) }
        }
    }

    // MARK: - helpers

    static func clampColumns(_ value: Int) -> Int { min(1000, max(10, value)) }
    static func clampRows(_ value: Int) -> Int { min(500, max(5, value)) }

    /// Keep-alive as Matgate's sockets: after 30 s idle, every 10 s, 3 tries.
    static func tcpOptions() -> NWProtocolTCP.Options {
        let options = NWProtocolTCP.Options()
        options.enableKeepalive = true
        options.keepaliveIdle = 30
        options.keepaliveInterval = 10
        options.keepaliveCount = 3
        options.noDelay = true
        return options
    }

    static func describe(_ error: Error, host: String, port: Int) -> String {
        if let screen = error as? ScreenError { return screen.message }
        if let nw = error as? NWError {
            switch nw {
            case .posix(let code) where code == .ECONNREFUSED:
                return "\(host):\(port) refused the connection (no SSH server there?)."
            case .posix(let code) where code == .ETIMEDOUT:
                return "\(host):\(port) did not answer."
            case .dns:
                return "The name \(host) was not found."
            default:
                return nw.debugDescription
            }
        }
        if error is ChannelError {
            if case ChannelError.connectTimeout = error { return "\(host):\(port) did not answer." }
            return "\(host):\(port) could not be reached."
        }
        if let ssh = error as? NIOSSHError {
            return "SSH: \(ssh)"
        }
        return String(describing: error)
    }
}

// MARK: - the delegates

/// The host key against what the app trusts (it asks the person when it is new or changed).
private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private weak var host: SSHHost?
    private let address: String
    private let port: Int
    private let lock = NSLock()
    private var _rejected = false

    init(host: SSHHost, address: String, port: Int) {
        self.host = host
        self.address = address
        self.port = port
    }

    var rejected: Bool { lock.withLock { _rejected } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let info = SSHHostKey(host: address, port: port, key: hostKey)
        let host = self.host
        Task {
            let decision = await host?.trust(info) ?? .reject
            if decision == .reject {
                lock.withLock { _rejected = true }
                validationCompletePromise.fail(ScreenError(.certificate, "The host key was not trusted."))
            } else {
                validationCompletePromise.succeed(())
            }
        }
    }
}

/// The sign-in: the key first (asking for its passphrase), then the password stored, then the password asked – three tries, as OpenSSH.
private final class SignIn: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private enum Offered { case none, key, password }

    private weak var host: SSHHost?
    private let target: SSHTerminal.Target
    private let lock = NSLock()
    private var _userName: String
    private var password: String
    private var passwordTried = false
    private var keyTried = false
    private var asked = 0
    private var last = Offered.none
    private var _cancelled = false
    private var _refusal: String?
    /// The connection: closed when the sign-in gives up (SwiftNIO SSH would wait for the server to give up – its LoginGraceTime, two minutes).
    private var _connection: Channel?
    var connection: Channel? {
        get { lock.withLock { _connection } }
        set { lock.withLock { _connection = newValue } }
    }

    init(target: SSHTerminal.Target, host: SSHHost) {
        self.target = target
        self.host = host
        _userName = target.userName
        password = target.password
    }

    var userName: String { lock.withLock { _userName } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    /// Why the sign-in failed, in words (nil while it did not).
    var refusal: String? { lock.withLock { _refusal } }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        Task {
            let offer = await next(availableMethods)
            nextChallengePromise.succeed(offer)
            if case .none = offer { connection?.close(promise: nil) }
        }
    }

    private func next(_ available: NIOSSHAvailableUserAuthenticationMethods) async -> NIOSSHUserAuthenticationOffer? {
        guard let host else { return nil }
        let refusedBefore = lock.withLock { last == .password }

        // no user name stored: ask for it (with the password, when that is what will be needed)
        if userName.isEmpty {
            let needsPassword = password.isEmpty && (target.privateKey ?? "").isEmpty
            guard let answer = await host.credentials(CredentialRequest(need: needsPassword ? [.username, .password] : [.username])),
                  !answer.userName.isEmpty else {
                return cancel()
            }
            lock.withLock {
                _userName = answer.userName
                if needsPassword { password = answer.password }
            }
        }

        // 1. the key
        if available.contains(.publicKey), let text = target.privateKey, !text.isEmpty, !lock.withLock({ keyTried }) {
            lock.withLock { keyTried = true }
            if let key = await unlock(text, host: host) {
                lock.withLock { last = .key }
                return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .privateKey(.init(privateKey: key.key)))
            }
            if cancelled { return nil }
        }

        // 2. the password: the stored one once, then asked (three times at most)
        if available.contains(.password) {
            let stored: String? = lock.withLock {
                if !passwordTried && !password.isEmpty {
                    passwordTried = true
                    return password
                }
                return nil
            }
            if let stored {
                lock.withLock { last = .password }
                return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .password(.init(password: stored)))
            }
            guard lock.withLock({ asked < 3 }) else {
                return refuse("The sign-in was refused.")
            }
            lock.withLock { asked += 1 }
            let request = CredentialRequest(need: [.password], userName: userName, failed: refusedBefore)
            guard let answer = await host.credentials(request), !answer.password.isEmpty else {
                return cancel()
            }
            lock.withLock {
                password = answer.password
                passwordTried = true
                last = .password
                if !answer.userName.isEmpty { _userName = answer.userName }
            }
            return NIOSSHUserAuthenticationOffer(username: userName, serviceName: "", offer: .password(.init(password: answer.password)))
        }

        if lock.withLock({ last }) != .none {
            return refuse("The sign-in was refused.")
        }
        if available.isEmpty {
            return refuse("The server offers no way of signing in that MatGate supports (only keyboard-interactive?).")
        }
        if available.contains(.publicKey) && (target.privateKey ?? "").isEmpty {
            return refuse("The server only accepts a key. Add a key file to the connection.")
        }
        return refuse("The sign-in was refused.")
    }

    /// The key, asking for its passphrase when it has one and none is stored (three times at most); nil: not used.
    private func unlock(_ text: String, host: SSHHost) async -> SSHPrivateKey? {
        var passphrase = target.passphrase
        var failed = false
        for _ in 0..<3 {
            do {
                return try SSHPrivateKey(text: text, passphrase: passphrase)
            } catch SSHPrivateKey.ParseError.needsPassphrase {
            } catch SSHPrivateKey.ParseError.wrongPassphrase {
                failed = true
            } catch {
                // a key that cannot be used (RSA, damaged): the password may still do
                lock.withLock { if _refusal == nil { _refusal = SSHTerminal.keyProblem(error) } }
                return nil
            }
            guard let answer = await host.passphrase(failed: failed) else { return nil }
            passphrase = answer
        }
        return nil
    }

    private func cancel() -> NIOSSHUserAuthenticationOffer? {
        lock.withLock { _cancelled = true }
        return nil
    }

    private func refuse(_ words: String) -> NIOSSHUserAuthenticationOffer? {
        lock.withLock { if _refusal == nil || last != .none { _refusal = words } }
        return nil
    }
}

extension SSHTerminal {
    /// A key that cannot be used, in words.
    public static func keyProblem(_ error: Error) -> String {
        switch error as? SSHPrivateKey.ParseError {
        case .unsupportedType(let type)?:
            return "\(type) keys are not supported yet; use an Ed25519 or ECDSA key."
        case .unsupportedCipher(let cipher)?:
            return "The key file is encrypted with \(cipher), which is not supported."
        case .notAKey?:
            return "The key file is not a private key."
        case .wrongPassphrase?:
            return "The passphrase does not open the key."
        case .needsPassphrase?:
            return "The key needs its passphrase."
        default:
            return "The key file is damaged."
        }
    }
}

// MARK: - the handlers

/// Notes an error of the connection (the words for `run`'s end).
private final class ConnectionWatch: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    private weak var terminal: SSHTerminal?

    init(terminal: SSHTerminal) {
        self.terminal = terminal
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        terminal?.failed(error)
        context.close(promise: nil)
    }
}

/// The session channel: asks for the PTY and the shell, hands on what the shell prints, notes how it ended.
private final class ShellHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private weak var terminal: SSHTerminal?
    private let started: EventLoopPromise<Void>
    private let term: String
    private let columns: Int
    private let rows: Int
    private var shellAsked = false

    init(terminal: SSHTerminal, started: EventLoopPromise<Void>, term: String, columns: Int, rows: Int) {
        self.terminal = terminal
        self.started = started
        self.term = term
        self.columns = columns
        self.rows = rows
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // the PTY without a reply (a server that refuses it still gives a shell), then the shell with one
        let pty = SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: false, term: term, terminalCharacterWidth: columns, terminalRowHeight: rows,
                                                               terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: SSHTerminalModes([:]))
        context.triggerUserOutboundEvent(pty, promise: nil)
        shellAsked = true
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data, buffer.readableBytes > 0 else { return }
        terminal?.received(Array(buffer.readableBytesView))
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            started.succeed(())
        case is ChannelFailureEvent:
            started.fail(ScreenError(.protocolError, "The server refused a shell."))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            terminal?.exited(status: status.exitStatus, signal: nil)
        case let signal as SSHChannelRequestEvent.ExitSignal:
            terminal?.exited(status: nil, signal: signal.signalName)
        case let channel as ChannelEvent where channel == .inputClosed:
            // the server sent EOF: the channel closes when it says close
            break
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        terminal?.failed(error)
        started.fail(error)
        context.close(promise: nil)
    }
}

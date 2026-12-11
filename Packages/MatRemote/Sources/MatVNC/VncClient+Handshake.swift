import CryptoKit
import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncClient.Handshake.cs: from the first byte to the server's ServerInit – the version, the way to sign in, the signing in
// itself.
//
// TLS (VeNCrypt's X509 types): C# turns the open connection into TLS in place after the server's one-byte "go ahead". Here a connection can only
// turn into TLS when it was opened for that (NetworkTransport.connect with `tls:`, the STARTTLS framer), so: a plain connection first – nearly
// every VNC server is plain, and plain VNC never depends on the TLS framer –, and when VeNCrypt with a certificate is the choice, that connection
// is closed and the handshake made again on a new one opened with `tls:`, which replays the plain prelude (version, type 19, VeNCrypt 0.2, the
// sub-type, the "go ahead") before `startTLS`. One connection more, only for the servers with a certificate. The certificate goes to
// `options.certificateCheck` (the host's trust); without one the X509 types count as not offered.
extension VncClient {
    // How often a server may say no to a password before MatGate stops asking for another one. Kept low: servers count failed logins by address
    // and lock the address out after a handful (TigerVNC after five).
    static let maxLogins = 3

    static let maxNameBytes = 1024 * 1024

    enum Outcome {
        case connected
        // The server said no to the user name or password.
        case refused
        // The server hung up while the handler was being asked for a password: it did not want to wait.
        case gaveUpWaiting
        // VeNCrypt was offered, but with nothing in it for MatGate: the same again, without it.
        case withoutVeNCrypt
        // VeNCrypt with a certificate was chosen on a connection that cannot turn into TLS: the same again on one that can.
        case needsTLS
    }

    // What carries over from one attempt at signing in to the next.
    final class Login {
        var credentials: VncCredentials?
        var withoutVeNCrypt = false
        var tls = false
        // The handler was asked while the connection of this attempt was open.
        var asked = false
        // The way of signing in that was used; for VeNCrypt its sub-type.
        var type = 0
    }

    // The line cannot be used any more; why is decided by whoever knows what was going on.
    struct LineClosed: Error {}

    // The line during the handshake. Reads and writes are exact – nothing is read ahead.
    struct Wire {
        let stream: StartTLSStream
        let tls: Bool

        func read(_ count: Int) async throws -> [UInt8] {
            if count == 0 { return [] }
            do {
                return try await stream.readExactly(count)
            } catch {
                // The server closed the connection, or it broke, or it was cut.
                throw LineClosed()
            }
        }

        func readUInt32() async throws -> UInt32 {
            let bytes = try await read(4)
            return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        }

        func write(_ bytes: [UInt8]) async throws {
            do {
                try await stream.write(bytes)
            } catch {
                throw LineClosed()
            }
        }
    }

    func signIn() async throws {
        let login = Login()
        if let password = options.password, !password.isEmpty {
            login.credentials = VncCredentials(username: (options.username ?? "").isEmpty ? nil : options.username, password: password)
        }

        var refusals = 0
        var gaveUp = 0
        while true {
            login.asked = false
            let outcome = try await attempt(login)
            if case .connected = outcome { return }

            // A server that refused a login closes the connection; the next attempt needs a new one anyway.
            closeLine()
            try checkCancelled()
            switch outcome {
            case .withoutVeNCrypt:
                login.withoutVeNCrypt = true
            case .needsTLS:
                login.tls = true
            case .gaveUpWaiting:
                // The password is there now: once more, this time without making the server wait.
                gaveUp += 1
                if gaveUp > 1 {
                    throw VncError("The VNC server at \(target) closed the connection while signing in.", kind: .network)
                }
            default:
                refusals += 1
                if refusals >= Self.maxLogins {
                    throw VncError("The password was refused.", kind: .logonFailure)
                }

                guard let credentials = await handler.credentials(needUsername: VncSecurity.needsUsername(login.type), failed: true) else {
                    try checkCancelled()
                    throw VncError("The password was refused.", kind: .logonFailure)
                }
                login.credentials = credentials
            }
        }
    }

    func checkCancelled() throws {
        if Task.isCancelled || lock.withLock({ connectCancelled || disposed }) { throw CancellationError() }
    }

    private func attempt(_ login: Login) async throws -> Outcome {
        let deadline = VncDeadline(options.connectTimeout) { [weak self] in self?.cutLine() }
        deadline.start()
        defer { deadline.stop() }
        do {
            let wire = try await open(tls: login.tls)
            let version = try await exchangeVersions(wire)
            let offered = try await readSecurityTypes(wire, version)
            var type = try pickType(offered, login)
            if version >= 7 {
                try await wire.write([UInt8(type)])
            }

            if type == VncSecurity.veNCrypt {
                type = try await enterVeNCrypt(wire, offered, login)
                if type == 0 { return .withoutVeNCrypt }
                if type < 0 { return .needsTLS }
            }

            login.type = type
            if VncSecurity.usesTls(type) {
                try await startTLS(wire)
            }

            var credentials = login.credentials
            let named = VncSecurity.needsUsername(type)
            if VncSecurity.needsPassword(type) && (credentials == nil || (named && (credentials?.username ?? "").isEmpty)) {
                // A person is typing now, for as long as that takes; the clock starts again afterwards.
                deadline.stop()
                login.asked = true
                guard let answer = await handler.credentials(needUsername: named, failed: false) else {
                    try checkCancelled()
                    throw VncError(named
                        ? "The VNC server asks for a user name and a password, and none were given."
                        : "The VNC server asks for a password, and none was given.", kind: .logonFailure)
                }
                try checkCancelled()
                credentials = answer
                login.credentials = answer
                deadline.start()
            }

            switch type {
            case VncSecurity.vncAuthentication, VncSecurity.x509Vnc:
                let challenge = try await wire.read(16)
                try await wire.write(VncDes.respond(password: Array(credentials!.password.utf8), challenge: challenge))
            case VncSecurity.plain, VncSecurity.x509Plain:
                try await wire.write(VncSecurity.plainLogin(username: credentials!.username ?? "", password: credentials!.password))
            case VncSecurity.appleRemoteDesktop:
                try await appleLogin(wire, credentials!)
            default:
                break
            }

            // The server says whether that was right – except for "none" before version 3.8, where there is nothing to be right about.
            if version >= 8 || type != VncSecurity.none {
                let result = try await wire.readUInt32()
                if result != 0 {
                    return try await refused(wire, version, type, result)
                }
            }

            try await initialise(wire, version, type)
            return .connected
        } catch is LineClosed {
            try checkCancelled()
            if deadline.expired {
                throw VncError("The VNC server at \(target) did not answer in time.", kind: .network)
            }
            if login.asked { return .gaveUpWaiting }
            throw VncError("The VNC server at \(target) closed the connection during the handshake.", kind: .network)
        } catch let error as VncError {
            if deadline.expired, error.kind == .network {
                try checkCancelled()
                throw VncError("The VNC server at \(target) did not answer in time.", kind: .network)
            }
            throw error
        }
    }

    private func open(tls: Bool) async throws -> Wire {
        try checkCancelled()
        let settings: TLSSettings? = tls ? TLSSettings(serverName: options.host, minimumTLS12: true, check: { [weak self] info in
            guard let self, let check = self.options.certificateCheck else { return false }
            let trusted = await check(info)
            if !trusted { self.lock.withLock { self.certificateRefused = true } }
            return trusted
        }) : nil
        let stream: StartTLSStream
        do {
            stream = try await options.connector(options.host, options.port, options.connectTimeout, settings)
        } catch {
            try checkCancelled()
            let message = (error as? ScreenError)?.message ?? "\(error)"
            if message == "The host did not answer in time." {
                throw VncError("The VNC server at \(target) did not answer in time.", kind: .network)
            }
            throw VncError("The VNC server at \(target) cannot be reached: \(Self.describe(message)).", kind: .network)
        }

        // Closed while connecting: the connection is not wanted any more.
        let wanted: Bool = lock.withLock {
            if connectCancelled || disposed { return false }
            line = stream
            return true
        }
        if !wanted {
            stream.close()
            throw CancellationError()
        }
        return Wire(stream: stream, tls: tls)
    }

    // NetworkTransport's sentences in the words of C#'s Describe(SocketError).
    private static func describe(_ message: String) -> String {
        switch message {
        case "The host refused the connection.": return "nothing answers on that port"
        case "The host's name is not known.": return "the name is not known"
        case "The host did not answer in time.": return "it does not answer"
        case "The host cannot be reached.": return "there is no way to that address"
        default: return "the connection failed (\(message.hasSuffix(".") ? String(message.dropLast()) : message))"
        }
    }

    // "RFB 003.008\n" from the server, MatGate's answer in the same form. Returns the minor version both speak.
    private func exchangeVersions(_ wire: Wire) async throws -> Int {
        let bytes = try await wire.read(12)
        let text = String(decoding: bytes, as: UTF8.self)
        func number(_ range: Range<Int>) -> Int? {
            let digits = bytes[range]
            guard digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
            return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }
        guard bytes[0..<4] == [0x52, 0x46, 0x42, 0x20][...], bytes[7] == 0x2E, bytes[11] == 0x0A,
              let major = number(4..<7), let minor = number(8..<11) else {
            throw VncError("\(target) does not answer like a VNC server.")
        }

        // 3.3, 3.7 and 3.8 are all there is. Whatever a server calls itself beyond that (4.x, 5.x, Apple's 3.889) speaks 3.8; anything in
        // between is 3.3 under another name.
        let version: Int
        if major > 3 || (major == 3 && minor >= 8) {
            version = 8
        } else if major == 3 && minor == 7 {
            version = 7
        } else if major == 3 && minor >= 3 {
            version = 3
        } else {
            throw VncError("The VNC server at \(target) speaks a version of the protocol that is too old (\(text.trimmingCharacters(in: .whitespacesAndNewlines))).")
        }

        try await wire.write(Array("RFB 003.00\(version)\n".utf8))
        return version
    }

    private func readSecurityTypes(_ wire: Wire, _ version: Int) async throws -> [UInt8] {
        if version == 3 {
            // The oldest version does not offer: the server decides.
            let decided = try await wire.readUInt32()
            if decided == 0 {
                throw VncError("The VNC server at \(target) refused the connection: \(await readReason(wire))")
            }
            guard decided <= 255 else {
                throw VncError("The VNC server at \(target) wants a way of signing in that MatGate does not know (\(decided)).")
            }
            return [UInt8(decided)]
        }

        let count = Int(try await wire.read(1)[0])
        if count == 0 {
            throw VncError("The VNC server at \(target) refused the connection: \(await readReason(wire))")
        }
        return try await wire.read(count)
    }

    // Why the server says no, in its own words – made a sentence.
    private func readReason(_ wire: Wire) async -> String {
        do {
            let length = try await wire.readUInt32()
            let bytes = try await wire.read(Int(min(length, 1024)))
            let reason = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n"))
            return reason.isEmpty ? "no reason given." : reason.hasSuffix(".") ? reason : reason + "."
        } catch {
            return "no reason given."
        }
    }

    private func pickType(_ offered: [UInt8], _ login: Login) throws -> Int {
        var best = 0
        var bestRank = 0
        for raw in offered {
            let type = Int(raw)
            // VeNCrypt first where it is offered: what is in it only shows after it has been chosen.
            let rank = type == VncSecurity.veNCrypt ? (login.withoutVeNCrypt ? 0 : Int.max) : rank(type, inVeNCrypt: false, login)
            if rank > bestRank {
                best = type
                bestRank = rank
            }
        }

        if best == 0 {
            throw VncError("The VNC server at \(target) offers no way of signing in that MatGate knows (it offers: \(VncSecurity.describe(offered.map { Int($0) }))).")
        }
        return best
    }

    private func rank(_ type: Int, inVeNCrypt: Bool, _ login: Login) -> Int {
        // Never a certificate nobody checks (C# took any where ValidateCertificate was off).
        if VncSecurity.usesTls(type) && options.certificateCheck == nil { return 0 }
        return VncSecurity.rank(type, inVeNCrypt: inVeNCrypt, haveUsername: !(login.credentials?.username ?? "").isEmpty,
                                havePassword: login.credentials != nil)
    }

    // VeNCrypt (19) is a second list inside the first: the encrypted ways of signing in, and often the plain ones once more. Returns the one to go
    // on with – or 0 when nothing in it is as good as what the first list has besides, and the connection has to be made again for that; -1
    // when the one to go on with needs TLS and this connection cannot do it.
    private func enterVeNCrypt(_ wire: Wire, _ offered: [UInt8], _ login: Login) async throws -> Int {
        var best = 0
        var bestRank = 0
        var inside: [Int] = []
        let serverVersion = try await wire.read(2)

        // 0.2 is the version there is; a server that only has 0.1 speaks something else.
        if serverVersion[0] > 0 || serverVersion[1] >= 2 {
            try await wire.write([0, 2])
            if try await wire.read(1)[0] == 0 {
                let count = Int(try await wire.read(1)[0])
                let types = try await wire.read(count * 4)
                for index in 0..<count {
                    let raw = UInt32(types[index * 4]) << 24 | UInt32(types[index * 4 + 1]) << 16 | UInt32(types[index * 4 + 2]) << 8 | UInt32(types[index * 4 + 3])
                    let type = Int(min(raw, UInt32(Int32.max)))
                    inside.append(type)
                    let rank = rank(type, inVeNCrypt: true, login)
                    if rank > bestRank {
                        best = type
                        bestRank = rank
                    }
                }
            }
        }

        var otherRank = 0
        for raw in offered where Int(raw) != VncSecurity.veNCrypt {
            otherRank = max(otherRank, rank(Int(raw), inVeNCrypt: false, login))
        }

        if bestRank > 0 && bestRank >= otherRank {
            if VncSecurity.usesTls(best) && !wire.tls {
                write(log: "VNC: \(target) wants TLS with a certificate (\(VncSecurity.name(best))); connecting again ready for it.")
                return -1
            }
            try await wire.write(VncSecurity.bigEndian32(UInt32(best)))
            return best
        }

        if otherRank == 0 {
            throw VncError("The VNC server at \(target) offers no way of signing in that MatGate knows (it offers: \(VncSecurity.describe(offered.map { Int($0) })); within VeNCrypt: \(VncSecurity.describe(inside))).")
        }

        write(log: "VNC: VeNCrypt has nothing better to offer at \(target) (\(VncSecurity.describe(inside))); connecting again without it.")
        return 0
    }

    private func startTLS(_ wire: Wire) async throws {
        if try await wire.read(1)[0] != 1 {
            throw VncError("The VNC server at \(target) could not start the encryption.")
        }

        lock.withLock { certificateRefused = false }
        do {
            _ = try await wire.stream.startTLS()
        } catch {
            if lock.withLock({ certificateRefused }) || (error as? ScreenError)?.kind == .certificate {
                throw VncError("The certificate of the VNC server at \(target) is not trusted.", kind: .certificate)
            }
            try checkCancelled()
            if let error = error as? ScreenError, error.kind == .network { throw LineClosed() }
            throw VncError("The encryption with the VNC server at \(target) could not be set up: \(error)", kind: .network)
        }
    }

    private func appleLogin(_ wire: Wire, _ credentials: VncCredentials) async throws {
        let header = try await wire.read(4)
        let generator = Int(header[0]) << 8 | Int(header[1])
        let size = Int(header[2]) << 8 | Int(header[3])

        // Apple uses 1024 bits. The limit keeps a server from handing out sums that take minutes.
        if size < 8 || size > 512 {
            throw VncError("The VNC server sent a key of a size nothing can be done with (Apple Remote Desktop).")
        }

        let numbers = try await wire.read(size * 2)
        let answer = try VncSecurity.appleLogin(generator: generator, prime: Array(numbers[0..<size]), serverKey: Array(numbers[size...]),
                                                username: credentials.username ?? "", password: credentials.password)
        try await wire.write(answer)
    }

    private func refused(_ wire: Wire, _ version: Int, _ type: Int, _ result: UInt32) async throws -> Outcome {
        // Only version 3.8 says why.
        let reason = version >= 8 ? await readReason(wire) : "no reason given."
        if result == 2 {
            throw VncError("The VNC server at \(target) does not take any more logins for now: there were too many wrong ones.", kind: .logonFailure)
        }

        if !VncSecurity.needsPassword(type) {
            throw VncError("The VNC server at \(target) refused the connection: \(reason)")
        }

        write(log: "VNC: \(target) refused the login (\(VncSecurity.name(type))): \(reason)")
        return .refused
    }

    // ClientInit – shared, so that whoever else looks at this desktop stays connected – and ServerInit: the desktop's size and name. The pixel
    // format the server would like is of no interest: MatGate names its own.
    private func initialise(_ wire: Wire, _ version: Int, _ type: Int) async throws {
        try await wire.write([1])
        let initial = try await wire.read(24)
        let width = Int(initial[0]) << 8 | Int(initial[1])
        let height = Int(initial[2]) << 8 | Int(initial[3])
        let nameLength = UInt32(initial[20]) << 24 | UInt32(initial[21]) << 16 | UInt32(initial[22]) << 8 | UInt32(initial[23])
        if nameLength > UInt32(Self.maxNameBytes) {
            throw VncError("\(target) does not answer like a VNC server (the name of its desktop would be \(nameLength) bytes long).")
        }

        let name = Self.decodeName(try await wire.read(Int(nameLength)))
        let back = try VncFramebuffer(width: width, height: height)
        self.back = back
        present(whole: back)
        lock.withLock {
            _name = name
            _width = width
            _height = height
        }

        let reader = VncReader(VncStreamSource(wire.stream))
        lock.withLock { self.reader = reader }
        write(log: "VNC: connected to \(target) (protocol 3.\(version), signed in with: \(VncSecurity.name(type))), \"\(name)\", \(width) x \(height).")
    }

    // UTF-8 from today's servers, Latin-1 from old ones – which is what bytes that are no UTF-8 are read as.
    private static func decodeName(_ bytes: [UInt8]) -> String {
        let name = String(bytes: bytes, encoding: .utf8) ?? String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        var scalars = name.unicodeScalars
        while let last = scalars.last, last == "\0" { scalars.removeLast() }
        return String(scalars)
    }
}

/// The clock of one attempt at signing in (C#: CancelAfter on a linked token): `start` sets it going anew, `stop` stops it; when it runs out
/// the line is cut and `expired` says why the line ended.
final class VncDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private let timeout: Duration
    private let onExpire: @Sendable () -> Void
    private var generation = 0
    private var _expired = false

    init(_ timeout: Duration, onExpire: @escaping @Sendable () -> Void) {
        self.timeout = timeout
        self.onExpire = onExpire
    }

    var expired: Bool { lock.withLock { _expired } }

    func start() {
        let current: Int = lock.withLock {
            generation += 1
            return generation
        }
        let timeout = self.timeout
        Task.detached { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.fire(current)
        }
    }

    func stop() {
        lock.withLock { generation += 1 }
    }

    // The line is cut while the lock is held: once `stop` has returned, a clock that ran out a moment before can no longer cut the line of an
    // attempt that succeeded meanwhile. (onExpire must not call back into the deadline.)
    private func fire(_ generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == self.generation, !_expired else { return }
        _expired = true
        onExpire()
    }
}

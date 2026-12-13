import Foundation
import Network
import Security

/// TCP through Network.framework (`NWConnection`): what the engines read and write. Without `tls:` plain TCP; with `tls:` the stack is
/// `[NWProtocolTLS, StartTLSFramer, TCP]` (docs/MATGATE.md section 2): the plaintext part (RDP's X.224, VNC's VeNCrypt choice) goes through
/// the framer, `startTLS()` lets TLS run on the same connection – the system's TLS, SNI = `TLSSettings.serverName`, the certificate to
/// `TLSSettings.check`.
public enum NetworkTransport {
    /// Connects to `host:port` within `timeout`. With `tls`, the connection can later turn into TLS (`startTLS`); the TLS handshake gets the same
    /// `timeout` (not counting the time `TLSSettings.check` takes – a person may be deciding).
    public static func connect(host: String, port: Int, timeout: Duration = .seconds(10), tls: TLSSettings? = nil) async throws -> StartTLSStream {
        do {
            if !systemLookup && !isAddress(host) { throw ScreenError(.network, unknownName) }
            return try await open(host: host, name: host, port: port, timeout: timeout, tls: tls)
        } catch let error as ScreenError where error.message == unknownName || (error.message == noAnswer && asksFurther(host)) {
            // A name the system could not resolve (or whose lookup only hung until the timeout). iOS asks every *.local name only by multicast
            // DNS, never the network's DNS server: with a router's search domain "Schmoldt.local", "pc-terminal" becomes
            // "pc-terminal.schmoldt.local", which no one answers by multicast, while the router's DNS server knows it (the Mac asks the server
            // and gets it). So, as Microsoft's RDP client finds it:
            // 1. the network's DNS servers asked directly (`UnicastDNS`), with the search domains – an answer in milliseconds;
            // 2. a bare name once more as "<name>.local" – the computer answers it itself (Windows 10/11 and macOS by multicast DNS).
            // The certificate, the known hosts and SNI keep the name given.
            if let address = await UnicastDNS.ipv4(for: host).address {
                // found: what this connection then says (refused, no answer, TLS) is the answer
                return try await open(host: host, name: address, port: port, timeout: timeout, tls: tls)
            }
            guard let local = localName(for: host) else { throw error }
            do {
                return try await open(host: host, name: local, port: port, timeout: timeout, tls: tls)
            } catch let second as ScreenError where second.message == unknownName || second.message == noAnswer {
                // nobody answered "<name>.local" either (multicast DNS gives no "no such name": it waits): the name is not known
                throw error
            }
        }
    }

    /// The message of a name the system could not resolve (`NWError.dns`).
    static let unknownName = "The host's name is not known."
    static let noAnswer = "The host did not answer in time."

    /// Tests only: false = the system's resolver "does not know" any name (as an iPhone with a .local search domain), so the fallbacks run.
    nonisolated(unsafe) static var systemLookup = true

    /// An IPv4 or IPv6 address as typed – never looked up.
    static func isAddress(_ host: String) -> Bool {
        IPv4Address(host) != nil || IPv6Address(host) != nil
    }

    /// A hanging lookup is worth the fallbacks only for a bare name or a name under .local (the cases iOS sends to multicast DNS).
    static func asksFurther(_ host: String) -> Bool {
        localName(for: host) != nil || host.lowercased().hasSuffix(".local")
    }

    /// "<name>.local" for a bare computer name – no dot, no colon (IPv6), not only digits; nil for anything else. Public: an engine names it in
    /// its message when neither name was found, so a report says this build asked for it.
    public static func localName(for host: String) -> String? {
        let name = host.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("."), !name.contains(":"), !name.allSatisfy(\.isNumber),
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return name + ".local"
    }

    /// One try: `name` is what is resolved, `host` what the certificate is checked for.
    private static func open(host: String, name: String, port: Int, timeout: Duration, tls: TLSSettings?) async throws -> StartTLSStream {
        // 1…65535 – a port out of range is refused, not clamped to 65535.
        guard (1...65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw ScreenError(.network, "The port \(port) is not valid.")
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Swift.max(1, Int(timeout.components.seconds))
        tcp.enableKeepalive = true
        // As Matgate's VNC socket (VncClient.Handshake.cs): a server that vanished without a word is noticed – 30 s idle, then every 10 s,
        // 3 tries.
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3

        let parameters: NWParameters
        var link: StartTLSLink?
        if let tls {
            let shared = StartTLSLink()
            link = shared
            parameters = NWParameters(tls: nil, tcp: tcp)
            let framer = NWProtocolFramer.Options(definition: StartTLSFramer.definition)
            framer[StartTLSFramer.linkKey] = shared
            // Top first: TLS above the framer above TCP.
            parameters.defaultProtocolStack.applicationProtocols = [tlsOptions(tls, host: host, port: port, link: shared), framer]
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        let connection = NWConnection(host: NWEndpoint.Host(name), port: nwPort, using: parameters)
        let stream = NetworkStream(connection: connection, link: link, timeout: timeout)
        try await stream.open(timeout: timeout)
        return stream
    }

    /// errSSLIllegalParam: the system's TLS ended the handshake with "illegal parameter" (BoringSSL's KEY_USAGE_BIT_INCORRECT among others).
    public static let tlsIllegalParameter: Int32 = -9830

    /// True when the system's TLS itself ended the handshake (`NWError.tls`: an OSStatus in `ScreenError.tlsStatus`) – not a certificate the
    /// check refused, not the network. The case it is for: a TLS 1.3 handshake with a server whose certificate has no "digital signature" key
    /// usage – Windows' own self-signed RDP certificate has only "key encipherment, data encipherment". In TLS 1.3 the server signs with that key;
    /// the system's TLS (BoringSSL) holds the key usage to it and aborts with "illegal parameter" (-9830) before the certificate is even shown to
    /// the check, where OpenSSL (Matgate's .NET on Linux) and Schannel (mstsc) do not look. In TLS 1.2 Windows then picks RSA key exchange
    /// (TLS_RSA_WITH_AES_256_GCM_SHA384), which needs "key encipherment" only: the RDP engine tries again with 1.2 after ANY such failure, as a
    /// device may say it with another code than the Mac and the simulator.
    public static func isTLSHandshakeFailure(_ error: Error) -> Bool {
        (error as? ScreenError)?.tlsStatus != nil
    }

    /// What a TLS 1.2 connection (`TLSSettings.maximumTLS12`) offers, in order: ECDHE (forward secrecy) first, then RSA key exchange for a
    /// certificate that cannot sign (Windows' own RDP certificate) – the suites Windows 11 enables, AEAD before CBC.
    static let tls12Suites: [tls_ciphersuite_t] = [
        .ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, .ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256,
        .ECDHE_RSA_WITH_AES_256_GCM_SHA384, .ECDHE_RSA_WITH_AES_128_GCM_SHA256, .ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
        .RSA_WITH_AES_256_GCM_SHA384, .RSA_WITH_AES_128_GCM_SHA256, .RSA_WITH_AES_256_CBC_SHA256, .RSA_WITH_AES_128_CBC_SHA256,
        .RSA_WITH_AES_256_CBC_SHA, .RSA_WITH_AES_128_CBC_SHA,
    ]

    /// TLS 1.0 (0x0301) without the deprecation warning of its name: only when `minimumTLS12` is off.
    static let tlsVersion10 = tls_protocol_version_t(rawValue: 0x0301)!

    static let verifyQueue = DispatchQueue(label: "info.schmoldt.matgate.tls-verify", attributes: .concurrent)

    /// The TLS of the system: SNI, the oldest version accepted, and our own check of the certificate (the verify block replaces the
    /// system's decision: the system's trust is only reported as `systemTrusted`, the check decides).
    static func tlsOptions(_ settings: TLSSettings, host: String, port: Int, link: StartTLSLink) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        if !settings.serverName.isEmpty {
            sec_protocol_options_set_tls_server_name(security, settings.serverName)
        }
        sec_protocol_options_set_min_tls_protocol_version(security, settings.minimumTLS12 ? .TLSv12 : tlsVersion10)
        if settings.maximumTLS12 {
            sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12)
            // The suites named, not the system's default: Windows' own RDP certificate cannot sign ("digital signature" missing), so in TLS 1.2
            // Windows picks RSA key exchange (TLS_RSA_WITH_AES_256_GCM_SHA384), which needs "key encipherment" only. The Mac and the simulator
            // offer it by default; a device whose default list leaves it out would get an ECDHE suite signed with that key – refused again with
            // -9830. ECDHE first: a server whose certificate can sign keeps forward secrecy.
            for suite in NetworkTransport.tls12Suites {
                sec_protocol_options_append_tls_ciphersuite(security, suite)
            }
        }
        // Every connection shows its certificate: a session resumed from an earlier connection may skip the verify block – no decision
        // asked and no public key for CredSSP.
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_tls_tickets_enabled(security, false)
        let check = settings.check
        sec_protocol_options_set_verify_block(security, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            var error: CFError?
            let trusted = SecTrustEvaluateWithError(secTrust, &error)
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first else {
                link.endCheck(peer: nil, problem: ScreenError(.certificate, "The server showed no certificate."), accepted: false)
                complete(false)
                return
            }
            let der = [UInt8](SecCertificateCopyData(leaf) as Data)
            let info = Certificate.info(der: der, host: host, port: port, systemTrusted: trusted)
            let publicKey: [UInt8]
            do {
                publicKey = try Certificate.subjectPublicKey(der)
            } catch {
                link.endCheck(peer: nil, problem: ScreenError(.certificate, "The server's certificate could not be read."), accepted: false)
                complete(false)
                return
            }
            link.beginCheck()
            Task {
                let accepted = await check(info)
                link.endCheck(peer: TLSPeer(certificate: der, publicKey: publicKey, info: info), problem: nil, accepted: accepted)
                complete(accepted)
            }
        }, verifyQueue)
        return options
    }
}

/// A connection's bytes over an `NWConnection`; with a `StartTLSLink`, through the STARTTLS framer until `startTLS`.
public final class NetworkStream: StartTLSStream, TrafficCounting, @unchecked Sendable {
    let connection: NWConnection
    let queue = DispatchQueue(label: "info.schmoldt.matgate.stream")
    private let link: StartTLSLink?
    private let timeout: Duration
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var closed = false
    /// Why the stream ended: `StreamClosed` (closed here or by the server) or the connection's failure; reads and writes after it throw it.
    private var closedReason: Error?
    /// Read and write through the framer (a `tls:` connection before `startTLS`).
    private var framed: Bool
    private var tlsAsked = false
    private var opening: ((Result<Void, Error>) -> Void)?
    private var handshaking: ((Result<Void, Error>) -> Void)?
    /// The bytes read and written so far (inside TLS: what the engine saw, not the records on the wire).
    private var received: UInt64 = 0
    private var sent: UInt64 = 0
    /// The data transfer report running since the last `traffic()`: the system's smoothed round trip of this connection.
    private var report: NWConnection.PendingDataTransferReport?

    init(connection: NWConnection, link: StartTLSLink? = nil, timeout: Duration = .seconds(10)) {
        self.connection = connection
        self.link = link
        self.timeout = timeout
        self.framed = link != nil
    }

    func open(timeout: Duration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            let finish: (Result<Void, Error>) -> Void = { result in once.run { continuation.resume(with: result) } }
            lock.withLock { opening = finish }
            connection.stateUpdateHandler = { [weak self] state in self?.changed(state) }
            // A TLS connection is never `.ready` before TLS: TCP is connected once the framer started.
            link?.whenStarted { [weak self] in self?.opened(.success(())) }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(Self.milliseconds(timeout))) { [weak self] in
                guard let self else { return }
                if self.opened(.failure(ScreenError(.network, "The host did not answer in time."))) {
                    self.connection.cancel()
                }
            }
        }
    }

    /// Resolves the opening once; true when this call did.
    @discardableResult
    private func opened(_ result: Result<Void, Error>) -> Bool {
        guard let finish = lock.withLock({ () -> ((Result<Void, Error>) -> Void)? in
            defer { opening = nil }
            return opening
        }) else { return false }
        finish(result)
        return true
    }

    @discardableResult
    private func handshaken(_ result: Result<Void, Error>) -> Bool {
        guard let finish = lock.withLock({ () -> ((Result<Void, Error>) -> Void)? in
            defer { handshaking = nil }
            return handshaking
        }) else { return false }
        finish(result)
        return true
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if link == nil { opened(.success(())) }
            handshaken(.success(()))
        case .failed(let error):
            let failure = failure(error)
            opened(.failure(failure))
            handshaken(.failure(failure))
            markClosed(failure)
        case .waiting(let error):
            // No route or refused: Network.framework would wait for a better path; the engines want an answer.
            let failure = failure(error)
            if opened(.failure(failure)) || handshaken(.failure(failure)) {
                connection.cancel()
            }
        case .cancelled:
            let failure = ScreenError(.network, "The connection was closed.")
            opened(.failure(failure))
            handshaken(.failure(failure))
            markClosed(StreamClosed())
        default:
            break
        }
    }

    /// The error of a failed connection – a certificate refused by the check says so.
    private func failure(_ error: NWError) -> ScreenError {
        if let link {
            if let problem = link.handshakeProblem { return problem }
            if link.wasRefused { return ScreenError(.certificate, "The server's certificate was refused.") }
        }
        if case .tls(let status) = error {
            return ScreenError(.network, NetworkStream.describe(error), tlsStatus: status)
        }
        return ScreenError(.network, NetworkStream.describe(error))
    }

    static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .ECONNREFUSED: return "The host refused the connection."
        case .posix(let code) where code == .ETIMEDOUT: return "The host did not answer in time."
        case .posix(let code) where code == .EHOSTUNREACH || code == .ENETUNREACH: return "The host cannot be reached."
        case .dns: return NetworkTransport.unknownName
        case .tls(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            // The code too: the text is the system's, in its language, and two codes may read alike.
            return "TLS failed: \(text) (\(status))"
        default: return error.localizedDescription
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }

    private func markClosed(_ reason: Error) {
        lock.withLock {
            closed = true
            if closedReason == nil { closedReason = reason }
        }
        link?.end(reason)
    }

    /// The reason the stream ended, once it did.
    private var ended: Error? { lock.withLock { closed ? closedReason ?? StreamClosed() : nil } }

    deinit {
        // A started NWConnection lives until it is cancelled: a stream dropped without close() must not leave its socket open.
        connection.cancel()
    }

    public func read(max: Int) async throws -> [UInt8] {
        if let link, lock.withLock({ framed }) {
            let bytes = try await link.read(max: max)
            lock.withLock { received += UInt64(bytes.count) }
            return bytes
        }
        if let ready: [UInt8] = lock.withLock({
            guard !buffer.isEmpty else { return nil }
            let count = Swift.min(max, buffer.count)
            let out = Array(buffer[0..<count])
            buffer.removeFirst(count)
            received += UInt64(count)
            return out
        }) { return ready }
        if let ended { throw ended }
        let data: [UInt8] = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Swift.max(max, 65536)) { [weak self] content, _, isComplete, error in
                if let content, !content.isEmpty {
                    continuation.resume(returning: [UInt8](content))
                } else if error != nil, let ended = self?.ended {
                    // close() cancelled the connection under a pending read: the end, not a network error.
                    continuation.resume(throwing: ended)
                } else if let error {
                    continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error)))
                } else if isComplete {
                    continuation.resume(throwing: StreamClosed())
                } else {
                    continuation.resume(throwing: StreamClosed())
                }
            }
        }
        if data.count <= max {
            lock.withLock { received += UInt64(data.count) }
            return data
        }
        lock.withLock {
            buffer.append(contentsOf: data[max...])
            received += UInt64(max)
        }
        return Array(data[0..<max])
    }

    public func write(_ bytes: [UInt8]) async throws {
        if let link, lock.withLock({ framed }) {
            try await link.write(bytes)
            lock.withLock { sent += UInt64(bytes.count) }
            return
        }
        if let ended { throw ended }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
                if error != nil, let ended = self?.ended {
                    continuation.resume(throwing: ended)
                } else if let error {
                    continuation.resume(throwing: ScreenError(.network, NetworkStream.describe(error)))
                } else {
                    continuation.resume()
                }
            })
        }
        lock.withLock { sent += UInt64(bytes.count) }
    }

    /// The bytes so far and the round trip the system measured since the last call (TCP's smoothed RTT of the data transfer report – nil the
    /// first time, before the connection stands, after it ended, or when the system says nothing within a second).
    public func traffic() async -> Traffic {
        let now = counts()
        let running = now.report, received = now.received, sent = now.sent, open = now.open
        var rtt: Double?
        if let running {
            rtt = await NetworkStream.roundTrip(of: running, on: queue)
        }
        let ready: Bool
        if case .ready = connection.state { ready = true } else { ready = false }
        let next = open && ready ? connection.startDataTransferReport() : nil
        lock.withLock { report = next }
        return Traffic(received: received, sent: sent, rttMs: rtt)
    }

    private struct Counts {
        let report: NWConnection.PendingDataTransferReport?
        let received: UInt64
        let sent: UInt64
        let open: Bool
    }

    /// The counts under the lock as a named struct, outside of the async function: the compiler of Xcode 26 crashed on a tuple out of withLock there.
    private func counts() -> Counts {
        lock.lock()
        defer { lock.unlock() }
        return Counts(report: report, received: received, sent: sent, open: !closed)
    }

    /// The smoothed round trip of a running report in milliseconds, nil when the system says nothing within a second. Kept apart and
    /// spelled out: the compiler of Xcode 26 crashed on it inline.
    private static func roundTrip(of running: NWConnection.PendingDataTransferReport, on queue: DispatchQueue) async -> Double? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Double?, Never>) in
            let once = Once()
            running.collect(queue: queue) { (report: NWConnection.DataTransferReport) in
                let milliseconds: Double? = NetworkStream.milliseconds(of: report)
                once.run { continuation.resume(returning: milliseconds) }
            }
            queue.asyncAfter(deadline: .now() + 1) { once.run { continuation.resume(returning: nil) } }
        }
    }

    private static func milliseconds(of report: NWConnection.DataTransferReport) -> Double? {
        guard let path = report.pathReports.first else { return nil }
        let seconds: TimeInterval = path.transportSmoothedRTT
        return seconds > 0 ? seconds * 1000 : nil
    }

    /// Lets TLS run on this connection: the framer passes through and marks itself ready, TLS shakes hands (the verify block asks
    /// `TLSSettings.check`), and once the connection is `.ready` reads and writes are inside TLS. A refused certificate throws
    /// `ScreenError(.certificate)`; the connection is closed after any failure.
    public func startTLS() async throws -> TLSPeer {
        guard let link else { throw ScreenError(.other, "This connection was opened without TLS.") }
        let already = lock.withLock { () -> Bool in
            defer { tlsAsked = true }
            return tlsAsked
        }
        if already { throw ScreenError(.other, "TLS was already started on this connection.") }
        if lock.withLock({ closed }) { throw ScreenError(.network, "The connection was closed.") }
        if link.unread > 0 {
            close()
            throw ScreenError(.protocolError, "The server sent more than expected before TLS.")
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                lock.withLock { handshaking = { result in once.run { continuation.resume(with: result) } } }
                if case .ready = connection.state {
                    handshaken(.success(()))
                    return
                }
                guard link.markReady() else {
                    handshaken(.failure(ScreenError(.network, "The connection was closed.")))
                    return
                }
                armHandshakeTimer()
            }
        } catch {
            close()
            throw error
        }
        guard let peer = link.handshakePeer else {
            close()
            throw link.handshakeProblem ?? ScreenError(.certificate, "The server showed no certificate.")
        }
        lock.withLock { framed = false }
        return peer
    }

    /// The handshake gets `timeout`; while the check runs (a person may be deciding) the clock waits.
    private func armHandshakeTimer() {
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.milliseconds(timeout))) { [weak self] in
            guard let self, self.lock.withLock({ self.handshaking != nil }) else { return }
            if self.link?.isChecking == true {
                self.armHandshakeTimer()
                return
            }
            if self.handshaken(.failure(ScreenError(.network, "The server did not finish the TLS handshake in time."))) {
                self.connection.cancel()
            }
        }
    }

    public func close() {
        markClosed(StreamClosed())
        connection.cancel()
    }

    /// This side's address of the connection ("10.0.0.5", "fe80::1"; without an IPv6 zone) and whether it is IPv6 – RDP's Client Info names it
    /// (the C#: `TcpClient.Client.LocalEndPoint`). Nil before the connection stands or when the system does not say.
    public var localAddress: (address: String, isIPv6: Bool)? {
        guard case let .hostPort(host, _)? = connection.currentPath?.localEndpoint else { return nil }
        switch host {
        case let .ipv4(address):
            return ("\(address)".split(separator: "%").first.map(String.init) ?? "\(address)", false)
        case let .ipv6(address):
            return ("\(address)".split(separator: "%").first.map(String.init) ?? "\(address)", true)
        default:
            return nil
        }
    }
}

/// Runs its block once – for continuations that several callbacks may want to resume.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ block: () -> Void) {
        let first = lock.withLock { () -> Bool in
            if done { return false }
            done = true
            return true
        }
        if first { block() }
    }
}

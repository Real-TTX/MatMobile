import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpClient.Connection.cs.
//
// Getting to the server: the X.224 negotiation that settles how the connection is secured, TLS, the sign-in before the session (Network Level
// Authentication), and the MCS layer that carries the channels. TLS runs on the same connection after the plaintext negotiation: the transport's
// STARTTLS stream (NetworkTransport with `tls:`, then `startTLS()`), where the C# wrapped its NetworkStream in an SslStream.
extension RdpClient {
    static let protocolSsl: UInt32 = 0x1
    static let protocolHybrid: UInt32 = 0x2
    static let protocolHybridEx: UInt32 = 0x8

    /// The MCS channel every session has for its own messages.
    static let defaultIoChannel: UInt16 = 1003

    /// True when the options carry what a sign-in before the session needs.
    var hasCredentials: Bool { !Self.trimmed(options.userName).isEmpty && !options.password.isEmpty }

    /// .NET's String.Trim: white space at both ends.
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func account() -> (domain: String, user: String) {
        var user = Self.trimmed(options.userName)
        var domain = Self.trimmed(options.domain)
        if domain.isEmpty {
            // "DOMAIN\user" in the name field; "user@domain" stays whole – that is a name of its own kind.
            if let slash = user.firstIndex(of: "\\"), slash > user.startIndex {
                domain = String(user[..<slash])
                user = String(user[user.index(after: slash)...])
            }
        }

        return (domain, user)
    }

    /// The servers (`host:port`) that needed TLS 1.2, for as long as the app runs: a reconnect goes there with 1.2 at once.
    static let tls12Servers = ServerSet()

    final class ServerSet: @unchecked Sendable {
        private let lock = NSLock()
        private var servers = Set<String>()
        func contains(_ server: String) -> Bool { lock.withLock { servers.contains(server) } }
        func insert(_ server: String) { _ = lock.withLock { servers.insert(server) } }
        func removeAll() { lock.withLock { servers.removeAll() } }
    }

    /// The system's TLS ended the TLS 1.3 handshake (`NetworkTransport.isTLSHandshakeFailure`): try again with TLS 1.2.
    struct TLS13Refused: Error {
        let message: String
    }

    func openTransport() async throws {
        // The certificate: any when it is to be ignored, else the check decides (MatGate: the person, trust on first use), else only one the
        // system trusts (the C#'s SslPolicyErrors.None).
        let check: CertificateCheck
        if options.ignoreCertificate {
            check = { _ in true }
        } else if let given = options.certificateCheck {
            check = given
        } else {
            check = { $0.systemTrusted }
        }

        // Windows' own RDP certificate is not fit for TLS 1.3 in the eyes of the system's TLS (no "digital signature" key usage): a server whose
        // TLS 1.3 handshake the system's TLS ends is asked again over a new connection with TLS 1.2 – the certificate is checked there as always.
        // Not in Matgate's C# (its TLS does not hold the key usage to the certificate): docs/MATGATE.md › 2 and 14.
        let server = "\(options.host.lowercased()):\(options.port)"
        if Self.tls12Servers.contains(server) {
            try await openTransport(check, maximumTLS12: true)
            return
        }
        do {
            try await openTransport(check, maximumTLS12: false)
        } catch let refused as TLS13Refused {
            trace("TLS 1.3 ended by the system's TLS (\(refused.message)): TLS 1.2")
            Self.tls12Servers.insert(server)
            try await openTransport(check, maximumTLS12: true)
        }
    }

    private func openTransport(_ check: @escaping CertificateCheck, maximumTLS12: Bool) async throws {
        let tls = TLSSettings(serverName: options.host, maximumTLS12: maximumTLS12, check: check)
        let connector: RdpConnector = options.connector ?? { host, port, timeout, tls in
            try await NetworkTransport.connect(host: host, port: port, timeout: timeout, tls: tls)
        }

        let stream: StartTLSStream
        do {
            stream = try await connector(options.host, options.port, options.connectTimeout, tls)
        } catch let error as ScreenError {
            switch error.message {
            case "The host's name is not known.":
                // names what was asked besides the system (the network's DNS servers, "<name>.local"), so a report tells this build and
                // what it tried from an older one
                let servers = UnicastDNS.lastServers
                var tried = [servers.isEmpty ? "no DNS server known" : "DNS server " + servers.joined(separator: ", ")]
                if let local = NetworkTransport.localName(for: options.host) { tried.append(local) }
                throw RdpError("The host name could not be resolved (also tried: \(tried.joined(separator: "; "))).", kind: .network)
            case "The host did not answer in time.":
                throw RdpError("The RDP server did not answer in time.", kind: .network)
            default:
                throw RdpError("The RDP server could not be reached.", kind: error.kind == .cancelled ? .cancelled : .network)
            }
        }

        let cancelled: Bool = lock.withLock {
            self.stream = stream
            return self.cancelled || self.disposed
        }
        if cancelled {
            stream.close()
            throw CancellationError()
        }

        if let local = (stream as? NetworkStream)?.localAddress {
            localAddress = local
        }

        try await withDeadline(seconds: 60) {
            try await self.negotiate(stream)
        }

        let peer: TLSPeer
        do {
            peer = try await stream.startTLS()
        } catch let error as ScreenError where error.kind == .certificate {
            throw RdpError("The RDP server's certificate is not trusted (\(error.message))", kind: .certificate)
        } catch let error as ScreenError where !maximumTLS12 && NetworkTransport.isTLSHandshakeFailure(error) {
            throw TLS13Refused(message: error.message)
        } catch let error as ScreenError where error.kind == .network {
            // With TLS 1.2 only after TLS 1.3 failed: says so, which also tells a report of this text from one of a build without the retry.
            let failed = maximumTLS12 ? "failed with TLS 1.2 too" : "failed"
            throw RdpError("The secure connection to the RDP server \(failed) (certificate or TLS settings): " + error.message, kind: .network)
        }

        if selectedProtocol & (Self.protocolHybrid | Self.protocolHybridEx) != 0 {
            try await withDeadline(seconds: 60) {
                try await self.signInBeforeSession(stream, peer)
            }
        }
    }

    /// The X.224 connection request with what MatGate can do, and the server's choice.
    func negotiate(_ network: StartTLSStream) async throws {
        // Without a user name and password there is nothing to sign in with beforehand: ask for TLS alone, and the server shows its own sign-in
        // screen – unless it insists (see the failure code below).
        let wanted = hasCredentials ? Self.protocolSsl | Self.protocolHybrid | Self.protocolHybridEx : Self.protocolSsl

        // Load balancers in front of terminal servers route by this line; servers themselves ignore it.
        let (_, user) = account()
        var cookie: [UInt8] = []
        let name = String(String.UnicodeScalarView(user.unicodeScalars.filter { $0.value > 0x20 && $0.value < 127 }.prefix(9)))
        if !name.isEmpty {
            cookie = Array("Cookie: mstshash=\(name)\r\n".utf8)
        }

        let total = 4 + 7 + cookie.count + 8
        let request = WireWriter(capacity: total)
        request.u8(0x03).u8(0).u16be(total)
        request.u8(total - 5).u8(0xE0).u16(0).u16(0).u8(0)
        request.bytes(cookie)
        request.u8(0x01).u8(0).u16(8).u32(wanted)
        try await network.write(request.bytes)

        let header = try await network.readExactly(4)
        let length = Int(header[2]) << 8 | Int(header[3])
        if header[0] != 0x03 || length < 11 || length > 1024 {
            throw RdpError("The server did not answer like an RDP server.", kind: .protocolError)
        }

        let body = try await network.readExactly(length - 4)
        var reader = WireReader.rdp(body)
        _ = try reader.u8()
        if try reader.u8() & 0xF0 != 0xD0 {
            throw RdpError("The server did not answer like an RDP server.", kind: .protocolError)
        }

        try reader.skip(5)
        if reader.remaining < 8 {
            // No negotiation at all: a server that only knows RDP's own, old encryption.
            throw RdpError("The RDP server only offers the old RDP encryption, which MatGate's own engine does not support.", kind: .protocolError)
        }

        let type = try reader.u8()
        _ = try reader.u8()
        _ = try reader.u16()
        let value = try reader.u32()
        if type == 0x03 {
            switch value {
            case 2:
                throw RdpError("The RDP server only allows the old RDP encryption, which MatGate's own engine does not support.", kind: .protocolError)
            case 3:
                throw RdpError("The RDP server has no certificate for a secure connection.", kind: .protocolError)
            // Network Level Authentication is required and MatGate did not offer it for want of a password.
            case 5 where !hasCredentials:
                throw RdpError("The RDP server wants a user name and password before it shows anything.", isLogonFailure: true)
            case 5:
                throw RdpError("The RDP server wants a kind of sign-in MatGate's own engine does not support.", kind: .protocolError)
            case 6:
                throw RdpError("The RDP server wants a client certificate, which MatGate's own engine does not support.", kind: .protocolError)
            default:
                throw RdpError("The RDP server and MatGate found no common way to secure the connection.", kind: .protocolError)
            }
        }

        if type != 0x02 || value & (Self.protocolSsl | Self.protocolHybrid | Self.protocolHybridEx) == 0 {
            throw RdpError("The RDP server and MatGate found no common way to secure the connection.", kind: .protocolError)
        }

        selectedProtocol = value
    }

    /// Network Level Authentication (CredSSP): the user name and password are proven before the server spends anything on a session. The
    /// messages are bare DER structures on the TLS connection.
    func signInBeforeSession(_ stream: StartTLSStream, _ peer: TLSPeer) async throws {
        let (domain, user) = account()
        // Servers that only know the scheme from before 2018 are refused, as a current Windows client refuses them: with it, whoever sits
        // between MatGate and the server could have MatGate seal data of his choosing (CVE-2018-0886) – and could claim the old scheme to get
        // there.
        let signIn: CredSspClient
        do {
            signIn = try CredSspClient(user: user, domain: domain, password: options.password, serverHost: options.host,
                                       serverPublicKey: peer.publicKey, options: CredSspClientOptions(minimumServerVersion: 5))
        } catch let error as SecurityUsageError {
            throw RdpError("The sign-in could not start: " + error.message)
        }
        defer { signIn.dispose() }

        do {
            try await stream.write(try signIn.start())
            while !signIn.isComplete {
                let message = try await Self.readDer(stream)
                if let next = try signIn.next(message) {
                    try await stream.write(next)
                }
            }

            if selectedProtocol & Self.protocolHybridEx != 0 {
                // The server says at once whether this user may sign in over Remote Desktop at all.
                let result = try await stream.readExactly(4)
                if result != [0, 0, 0, 0] {
                    throw RdpError("This user is not allowed to sign in over Remote Desktop on this server.")
                }
            }
        } catch let error as CredSspError {
            throw error.rdpError
        } catch let error as SecurityUsageError {
            throw RdpError("The sign-in failed: " + error.message)
        } catch let error where error is StreamClosed || (error as? ScreenError)?.kind == .network {
            // Servers hang up on a wrong password instead of saying so – but a connection that drops before the password was even sent is
            // something else. The sign-in knows where it stood. (A deadline that ran out is said as such.)
            if lock.withLock({ cancelled || disposed || timedOut }) { throw error }
            throw signIn.connectionClosed(error).rdpError
        }
    }

    /// One DER structure (a sequence): the tag, a length of one to three bytes, the content.
    static func readDer(_ stream: ByteStream) async throws -> [UInt8] {
        var message = try await stream.readExactly(2)
        var length = Int(message[1])
        if length & 0x80 != 0 {
            let extra = length & 0x7F
            if extra < 1 || extra > 2 {
                throw ProtocolError("a sign-in message of impossible length")
            }

            let more = try await stream.readExactly(extra)
            message += more
            length = extra == 1 ? Int(more[0]) : Int(more[0]) << 8 | Int(more[1])
        }

        if length > 0 {
            message += try await stream.readExactly(length)
        }
        return message
    }

    func readTpkt() async throws -> [UInt8] {
        guard let stream = lock.withLock({ self.stream }) else { throw StreamClosed() }
        var pdu = try await stream.readExactly(4)
        let length = Int(pdu[2]) << 8 | Int(pdu[3])
        if pdu[0] != 0x03 || length < 7 {
            throw ProtocolError("an answer that is not an RDP message")
        }

        pdu += try await stream.readExactly(length - 4)
        if pdu[5] != 0xF0 {
            throw SessionEnded()
        }

        return pdu
    }

    /// The MCS layer: one "connect" that carries what client and server are (GCC conference data), then the user and the channels – the
    /// session's own and one per virtual channel.
    func mcsConnect() async throws {
        send(connectInitial())
        var pdu = try await readTpkt()
        try connectResponse(WireReader.rdp(pdu, from: 7))

        // Erect Domain Request and Attach User Request.
        send([0x03, 0x00, 0x00, 0x0C, 0x02, 0xF0, 0x80, 0x04, 0x01, 0x00, 0x01, 0x00])
        send([0x03, 0x00, 0x00, 0x08, 0x02, 0xF0, 0x80, 0x28])
        pdu = try await readTpkt()
        var confirm = WireReader.rdp(pdu, from: 7)
        if try confirm.u8() >> 2 != 11 || confirm.u8() != 0 {
            throw ProtocolError("the server refused the session's user")
        }

        let userChannel = UInt16(truncatingIfNeeded: Int(try confirm.u16be()) + 1001)
        let ioChannel: UInt16 = lock.withLock {
            _userChannel = userChannel
            return _ioChannel
        }

        let joins = [userChannel, ioChannel] + channelOrder
        for channel in joins {
            let join = WireWriter(capacity: 12)
            join.u8(0x03).u8(0).u16be(12).u8(0x02).u8(0xF0).u8(0x80)
            join.u8(0x38).u16be(Int(userChannel) - 1001).u16be(channel)
            send(join.bytes)
            pdu = try await readTpkt()
            var joined = WireReader.rdp(pdu, from: 7)
            if try joined.u8() >> 2 != 15 || joined.u8() != 0 {
                throw ProtocolError("the server refused a channel")
            }
        }

        trace("channels: " + channelOrder.map { "\(channelsById[$0]?.channel.name ?? "?") = \($0)" }.joined(separator: ", "))
        for id in channelOrder {
            guard let joined = channelsById[id] else { continue }
            let channel = joined.channel
            channel.log = log
            joined.reassembler.log = log
            // Weak both ways: the channel keeps its closure, the client keeps the channel.
            channel.send = { [weak self, weak channel] message in
                guard let self, let channel else { return }
                try self.sendChannel(id, channel, message)
            }
        }
    }

    func connectInitial() -> [UInt8] {
        let blocks = clientData()

        // GCC Conference Create Request, as every RDP client sends it: only the two lengths vary.
        let conference = WireWriter(capacity: blocks.count + 32)
        conference.bytes([0x00, 0x05, 0x00, 0x14, 0x7C, 0x00, 0x01])
        conference.u16be((blocks.count + 14) | 0x8000)
        conference.bytes([0x00, 0x08, 0x00, 0x10, 0x00, 0x01, 0xC0, 0x00, 0x44, 0x75, 0x63, 0x61])
        conference.u16be(blocks.count | 0x8000)
        conference.bytes(blocks)

        // MCS Connect Initial (BER). The three sets of domain parameters are the ones Microsoft's client sends.
        let body = WireWriter(capacity: conference.count + 128)
        body.bytes([0x04, 0x01, 0x01, 0x04, 0x01, 0x01, 0x01, 0x01, 0xFF])
        body.bytes([0x30, 0x19, 0x02, 0x01, 0x22, 0x02, 0x01, 0x02, 0x02, 0x01, 0x00, 0x02, 0x01, 0x01, 0x02, 0x01, 0x00, 0x02, 0x01, 0x01, 0x02,
                    0x02, 0xFF, 0xFF, 0x02, 0x01, 0x02])
        body.bytes([0x30, 0x19, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01, 0x02, 0x01, 0x00, 0x02, 0x01, 0x01, 0x02,
                    0x02, 0x04, 0x20, 0x02, 0x01, 0x02])
        body.bytes([0x30, 0x1C, 0x02, 0x02, 0xFF, 0xFF, 0x02, 0x02, 0xFC, 0x17, 0x02, 0x02, 0xFF, 0xFF, 0x02, 0x01, 0x01, 0x02, 0x01, 0x00, 0x02,
                    0x01, 0x01, 0x02, 0x02, 0xFF, 0xFF, 0x02, 0x01, 0x02])
        body.u8(0x04).u8(0x82).u16be(conference.count)
        body.bytes(conference.bytes)

        let total = 4 + 3 + 5 + body.count
        let message = WireWriter(capacity: total)
        message.u8(0x03).u8(0).u16be(total).u8(0x02).u8(0xF0).u8(0x80)
        message.u8(0x7F).u8(0x65).u8(0x82).u16be(body.count)
        message.bytes(body.bytes)
        return message.bytes
    }

    /// What this client is: the screen it wants, its keyboard, and the virtual channels it brings. (Internal for the tests, which read the
    /// bytes.)
    func clientData() -> [UInt8] {
        let data = WireWriter(capacity: 1024)
        let monitors = Self.monitorLayout(options.monitors)
        let (width, height) = monitors.count > 1
            ? (monitors.map(\.right).max()! - monitors.map(\.left).min()! + 1, monitors.map(\.bottom).max()! - monitors.map(\.top).min()! + 1)
            : (options.width, options.height)

        // Core data.
        data.u16(0xC001).u16(216)
        data.u32(0x0008_0004)
        data.u16(width).u16(height)
        data.u16(0xCA01).u16(0xAA03)
        data.u32(options.keyboardLayout)
        data.u32(19041)
        data.utf16Field(options.clientName, size: 32)
        // An enhanced keyboard with twelve function keys.
        data.u32(4).u32(0).u32(12)
        data.zero(64)
        data.u16(0xCA01).u16(1).u32(0)
        let (depth, depths, flags) = Self.colourFields(options.colorDepth)
        data.u16(depth).u16(depths)
        data.u16(flags)
        data.zero(64)
        // The connection type "LAN": the server spends bandwidth on quality.
        data.u8(6).u8(0)
        data.u32(selectedProtocol)

        // Cluster data: no redirection to another server of a farm (MatGate cannot follow one yet).
        data.u16(0xC004).u16(12).u32(0).u32(0)

        // Security data: nothing of RDP's own encryption – TLS secures the connection.
        data.u16(0xC002).u16(12).u32(0).u32(0)

        // Network data: the virtual channels.
        data.u16(0xC003).u16(8 + channels.count * 12).u32(channels.count)
        for channel in channels {
            // ASCII, at most seven characters (C#: Encoding.ASCII – anything else becomes "?").
            var name = [UInt8](repeating: 0, count: 8)
            for (index, unit) in channel.name.utf16.prefix(7).enumerated() {
                name[index] = unit < 0x80 ? UInt8(unit) : 0x3F
            }
            data.bytes(name).u32(channel.options)
        }

        // Monitor data: every monitor as its edges (right and bottom inclusive), the primary one marked.
        if monitors.count > 1 {
            data.u16(0xC005).u16(12 + monitors.count * 20).u32(0).u32(monitors.count)
            for monitor in monitors {
                data.i32(Int32(truncatingIfNeeded: monitor.left)).i32(Int32(truncatingIfNeeded: monitor.top))
                data.i32(Int32(truncatingIfNeeded: monitor.right)).i32(Int32(truncatingIfNeeded: monitor.bottom)).u32(monitor.primary ? 1 : 0)
            }
        }

        return data.bytes
    }

    struct MonitorEdges: Equatable {
        let left: Int, top: Int, right: Int, bottom: Int
        let primary: Bool
    }

    /// The monitors as the server takes them: at most 16, exactly one primary, and the primary's top left corner at 0,0 – the others are placed
    /// relative to it, as Windows' own client does (MS-RDPBCGR 2.2.1.3.6.1).
    static func monitorLayout(_ monitors: [RdpMonitor]) -> [MonitorEdges] {
        let usable = Array(monitors.filter { $0.width >= 200 && $0.height >= 200 }.prefix(16))
        if usable.count < 2 {
            return []
        }

        let primaryIndex = usable.firstIndex { $0.primary } ?? 0
        let primary = usable[primaryIndex]
        return usable.enumerated().map { index, monitor in
            MonitorEdges(left: monitor.left - primary.left,
                         top: monitor.top - primary.top,
                         right: monitor.left - primary.left + monitor.width - 1,
                         bottom: monitor.top - primary.top + monitor.height - 1,
                         primary: index == primaryIndex)
        }
    }

    /// The colour fields of the core data: the depth asked for, the depths this client takes, and the early capability flags. 24 bits and
    /// "32 bits wanted" in the flags: that is how a client asks for full colour. Fewer colours are asked for as that many bits, with 24, 16 and
    /// 15 as what this client takes as well, should the server not want to; the flags are the same without "32 bits wanted". The flags: error
    /// details, 32 bits, status messages, strong keys, a connection type that counts, monitor layouts.
    static func colourFields(_ colorDepth: Int) -> (depth: Int, depths: Int, flags: Int) {
        colorDepth >= 32 ? (24, 0x000F, 0x006F) : (colorDepth == 15 || colorDepth == 24 ? colorDepth : 16, 0x0007, 0x006D)
    }

    func connectResponse(_ response: WireReader) throws {
        var reader = response
        if try reader.u8() != 0x7F || reader.u8() != 0x66 {
            throw ProtocolError("an unexpected answer to the connect request")
        }

        _ = try reader.berLength()
        // The result (an enumerated value); zero is success.
        if try reader.u8() != 0x0A || reader.berLength() != 1 || reader.u8() != 0 {
            throw RdpError("The RDP server refused the connection.")
        }

        // The connect id and the domain parameters are of no use here.
        _ = try reader.u8()
        try reader.skip(try reader.berLength())
        _ = try reader.u8()
        try reader.skip(try reader.berLength())
        if try reader.u8() != 0x04 {
            throw ProtocolError("the connect answer carries no conference data")
        }

        _ = try reader.berLength()

        // GCC Conference Create Response (PER), up to the server's data blocks.
        _ = try reader.u8()
        try reader.skip(Int(try reader.u8()))
        _ = try reader.perLength()
        _ = try reader.u8()
        _ = try reader.u16be()
        try reader.skip(try reader.perLength())
        _ = try reader.u8()
        _ = try reader.u8()
        _ = try reader.u8()
        try reader.skip(try reader.perLength() + 4)
        _ = try reader.perLength()

        while reader.remaining >= 4 {
            let type = try reader.u16()
            let length = Int(try reader.u16())
            if length < 4 {
                throw ProtocolError("a data block of impossible length")
            }

            var block = try reader.sub(min(length - 4, reader.remaining))
            switch type {
            case 0x0C02:
                if block.remaining >= 8, try block.u32() != 0 || block.u32() != 0 {
                    throw RdpError("The RDP server insists on the old RDP encryption, which MatGate's own engine does not support.",
                                   kind: .protocolError)
                }
            case 0x0C03:
                let io = try block.u16()
                lock.withLock { _ioChannel = io }
                let count = Int(try block.u16())
                var i = 0
                while i < count && i < channels.count {
                    let id = try block.u16()
                    // Zero: the server did not make this channel.
                    if id != 0 {
                        if channelsById[id] == nil {
                            channelOrder.append(id)
                        }
                        channelsById[id] = JoinedChannel(channels[i])
                    }
                    i += 1
                }
            default:
                break
            }
        }
    }

    func sendClientInfo() {
        let io = lock.withLock { _ioChannel }
        if let message = try? mcsData(io, clientInfo()) {
            send(message)
        }
    }

    /// The Client Info message: who signs in, and how the session should look and behave. (Internal for the tests, which read the bytes.)
    func clientInfo() -> [UInt8] {
        let (domain, user) = account()
        let password = options.password
        let mouse: UInt32 = 0x1, disableCtrlAltDel: UInt32 = 0x2, autoLogon: UInt32 = 0x8, unicode: UInt32 = 0x10, maximizeShell: UInt32 = 0x20
        let logonNotify: UInt32 = 0x40, enableWindowsKey: UInt32 = 0x100, logonErrors: UInt32 = 0x10000, mouseHasWheel: UInt32 = 0x20000
        let noAudioPlayback: UInt32 = 0x80000
        var flags = mouse | disableCtrlAltDel | unicode | maximizeShell | logonNotify | enableWindowsKey | logonErrors | mouseHasWheel
        if !user.isEmpty && !password.isEmpty {
            flags |= autoLogon
        }

        if !options.sound {
            flags |= noAudioPlayback
        }

        let info = WireWriter(capacity: 512)
        // The security header that says "this is the Client Info message".
        info.u16(0x0040).u16(0)
        info.u32(0).u32(flags)
        info.u16(domain.utf16.count * 2).u16(user.utf16.count * 2).u16(password.utf16.count * 2).u16(0).u16(0)
        info.utf16(domain, terminate: true).utf16(user, terminate: true).utf16(password, terminate: true)
        info.utf16("", terminate: true).utf16("", terminate: true)

        // The extended part: where the client is, its time zone, and what the desktop may spend on looks.
        let address = localAddress.address
        let directory = "C:\\Windows\\System32\\mstscax.dll"
        info.u16(localAddress.isIPv6 ? 0x0017 : 0x0002)
        info.u16((address.utf16.count + 1) * 2).utf16(address, terminate: true)
        info.u16((directory.utf16.count + 1) * 2).utf16(directory, terminate: true)
        // The time zone: UTC, no daylight saving time.
        info.i32(0).utf16Field("UTC", size: 64).zero(16).i32(0).utf16Field("UTC", size: 64).zero(16).i32(0)
        info.u32(0)
        // What the desktop may spend on looks: smooth fonts and desktop composition, as the network between MatGate and the server can take it –
        // or, for the fastest response, nothing that only costs pictures.
        info.u32(options.performanceFlags)
        info.u16(0)
        return info.bytes
    }
}

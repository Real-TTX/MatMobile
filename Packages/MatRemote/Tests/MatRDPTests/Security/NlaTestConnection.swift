#if os(macOS)
import Foundation
import Security
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/NlaTestConnection.cs and NlaServerFactAttribute.cs.
// The C# uses TcpClient and SslStream. MatRemoteCore's TLS (NetworkTransport with the STARTTLS framer) is another lane's work and not there
// yet, so this test-only connection takes the system's oldest way of starting TLS on an open socket: a CFStream pair whose security level is
// set after the X.224 exchange (macOS only; deprecated API, fine for a test, never for the app). Blocking calls run on a thread of their own
// with a deadline, as the C#'s CancellationToken does.

/// What a sign-in against a real server came to.
struct NlaOutcome {
    let selectedProtocol: UInt32
    let serverVersion: Int
    let accepted: Bool
    let evidence: String
    let credentialsDigest: [UInt8]?
}

struct NlaTestOptions {
    var requestedProtocols: UInt32 = NlaTestConnection.protocolHybridEx | NlaTestConnection.protocolHybrid | NlaTestConnection.protocolSsl

    // The "Cookie: mstshash=" of the connection request. Real servers ignore it; the pyspnego server takes
    // its variant from it.
    var cookie: String?

    // Flip one bit of the sealed credentials on their way to the server.
    var damageCredentials = false

    // The pyspnego server answers a completed exchange with SHA-256 over the credentials it was handed.
    var serverReportsCredentials = false

    var client: CredSspClientOptions?

    // Receives the server's public key and every message of the exchange, in order: "key", "client", "server".
    var trace: ((String, [UInt8]) -> Void)?
}

/// The test's own errors: the C#'s InvalidOperationException, and IOException/EndOfStreamException.
enum NlaTestError: Error {
    case failed(String)
    case closed(String)
    case timedOut
}

/// NlaServerFact: a test that needs a real NLA server is skipped unless the environment variable names one.
enum NlaServer {
    static func host(_ variable: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment[variable], !value.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw XCTSkip("\(variable) is not set; the Dockerfiles next to Matgate's Security.Tests build the servers.")
        }
        return value
    }

    /// For tests that sign in with the accounts of nla-server/Dockerfile, which another server does not have.
    static func ownAccountsOnly() throws {
        if let user = ProcessInfo.processInfo.environment["MATGATE_NLA_TEST_USER"], !user.isEmpty {
            throw XCTSkip("Needs the accounts of nla-server/Dockerfile, and MATGATE_NLA_TEST_USER names another account.")
        }
    }
}

// CredSspClient on a real connection. Around it there is only what an RDP connection has before and after
// Network Level Authentication: the X.224 connection request that asks for CredSSP, TLS that accepts any
// certificate, and a look at what the server does when the exchange is over.
enum NlaTestConnection {
    static let protocolSsl: UInt32 = 0x1
    static let protocolHybrid: UInt32 = 0x2
    static let protocolHybridEx: UInt32 = 0x8

    // The machine this runs on is shared with dozens of containers; a slow answer is not a failure.
    private static let patience: TimeInterval = 90

    // server is "host" or "host:port".
    static func signIn(_ server: String, _ user: String, _ domain: String, _ password: String, _ options: NlaTestOptions = NlaTestOptions()) throws -> NlaOutcome {
        let (host, port) = hostAndPort(server)
        let socket = try TestSocket(host: host, port: port)
        defer { socket.close() }

        // X.224 Connection Request with an RDP Negotiation Request (MS-RDPBCGR 2.2.1.1): the TPKT header,
        // seven bytes of X.224, the optional cookie line, and type 1 with the protocols the client offers.
        let cookie: [UInt8] = options.cookie.map { Array("Cookie: mstshash=\($0)\r\n".utf8) } ?? []
        var request = [UInt8](repeating: 0, count: 4 + 7 + cookie.count + 8)
        request[0] = 0x03
        request[2] = UInt8(request.count >> 8)
        request[3] = UInt8(request.count & 0xFF)
        request[4] = UInt8(request.count - 5)
        request[5] = 0xe0
        request.replaceSubrange(11..<(11 + cookie.count), with: cookie)
        request[11 + cookie.count] = 0x01
        request[13 + cookie.count] = 0x08
        SecurityPrimitives.putU32(&request, 15 + cookie.count, options.requestedProtocols)
        try socket.write(request)

        // X.224 Connection Confirm with the RDP Negotiation Response: type 2 and the protocol the server chose.
        let confirm = try socket.readExactly(19, timeout: patience)
        if confirm[0] != 0x03 || confirm[5] != 0xd0 || confirm[11] != 0x02 {
            throw NlaTestError.failed("The server did not confirm the connection request: " + SecurityHex.text(confirm))
        }

        let selected = SecurityPrimitives.u32(confirm, 15)
        if selected & (protocolHybrid | protocolHybridEx) == 0 {
            throw NlaTestError.failed("The server did not choose CredSSP but protocol \(selected).")
        }

        let publicKey = try socket.startTLS(timeout: patience)
        options.trace?("key", publicKey)

        let client = try CredSspClient(user: user, domain: domain, password: password, serverHost: host, serverPublicKey: publicKey, options: options.client)
        var message = try client.start()
        while true {
            options.trace?("client", message)
            if options.damageCredentials && client.isComplete {
                // Somewhere in the sealed TSCredentials, which are the end of the last message.
                message[message.count - 8] ^= 0x01
            }

            // One write per message: a Windows server wants each TSRequest in a single TLS record.
            try socket.write(message)
            if client.isComplete {
                break
            }

            let answer: [UInt8]
            do {
                answer = try readTsRequest(socket)
            } catch let error as NlaTestError {
                throw client.connectionClosed(error)
            }

            options.trace?("server", answer)
            guard let next = try client.next(answer) else {
                throw NlaTestError.failed("The exchange stopped without its last message.")
            }
            message = next
        }

        var evidence = "TLS, protocol \(selected), CredSSP \(client.serverVersion)"
        if selected & protocolHybridEx != 0 {
            // Early User Authorization Result (MS-RDPBCGR 2.2.10.2): 0 means the user may log on.
            let result = try socket.readExactly(4, timeout: patience)
            let authorization = SecurityPrimitives.u32(result, 0)
            evidence += ", early user authorization result \(authorization)"
            if authorization != 0 {
                return NlaOutcome(selectedProtocol: selected, serverVersion: client.serverVersion, accepted: false, evidence: evidence, credentialsDigest: nil)
            }
        }

        if options.serverReportsCredentials {
            let digest = try socket.readExactly(32, timeout: patience)
            return NlaOutcome(selectedProtocol: selected, serverVersion: client.serverVersion, accepted: true,
                              evidence: evidence + ", the server reported the credentials", credentialsDigest: digest)
        }

        // Otherwise the server says nothing more: it waits for the connection sequence to go on. A server
        // that rejects the credentials it was handed hangs up instead.
        let reaction = reactionOf(socket)
        return NlaOutcome(selectedProtocol: selected, serverVersion: client.serverVersion, accepted: reaction == nil,
                          evidence: evidence + ", " + (reaction ?? "the server waits for the connection sequence"), credentialsDigest: nil)
    }

    static func hostAndPort(_ server: String) -> (host: String, port: Int) {
        let address = server.trimmingCharacters(in: .whitespaces)
        if let colon = address.lastIndex(of: ":"), colon > address.startIndex, let port = Int(address[address.index(after: colon)...]) {
            return (String(address[..<colon]), port)
        }
        return (address, 3389)
    }

    // Reads one TSRequest, however the server spreads it over TLS records.
    private static func readTsRequest(_ socket: TestSocket) throws -> [UInt8] {
        // A sequence tag and a length of at most five bytes: enough to know how long the message is.
        let header = 6
        var buffer: [UInt8] = []
        while true {
            let length = try CredSspClient.messageLength(buffer)
            if length != 0 && buffer.count >= length {
                return Array(buffer[0..<length])
            }

            let wanted = (length == 0 ? header : length) - buffer.count
            buffer += try socket.read(max: wanted, timeout: patience)
        }
    }

    // What the server does within three seconds of the last message, or nil when it does nothing - which is
    // what a server does that accepted the credentials and now waits for the client.
    private static func reactionOf(_ socket: TestSocket) -> String? {
        do {
            _ = try socket.read(max: 1, timeout: 3)
            return "the server sent something after the credentials"
        } catch NlaTestError.timedOut {
            return nil
        } catch NlaTestError.closed(let why) {
            return "the server closed the connection after the credentials (\(why))"
        } catch {
            return "the server broke the connection off after the credentials: \(error)"
        }
    }
}

/// A TCP connection through a CFStream pair that can turn into TLS (accepting any certificate) on the same socket.
final class TestSocket: @unchecked Sendable {
    private let input: InputStream
    private let output: OutputStream
    private let queue = DispatchQueue(label: "matgate.test.nla-socket")

    init(host: String, port: Int) throws {
        var input: InputStream?
        var output: OutputStream?
        Stream.getStreamsToHost(withName: host, port: port, inputStream: &input, outputStream: &output)
        guard let input, let output else { throw NlaTestError.failed("No streams to \(host):\(port).") }
        self.input = input
        self.output = output
        input.open()
        output.open()
        let deadline = Date().addingTimeInterval(15)
        while input.streamStatus == .opening || output.streamStatus == .opening {
            if Date() > deadline { throw NlaTestError.failed("\(host):\(port) did not answer.") }
            usleep(5_000)
        }
        if input.streamStatus == .error || output.streamStatus == .error {
            throw NlaTestError.failed("\(host):\(port): \(String(describing: input.streamError ?? output.streamError))")
        }
    }

    func write(_ bytes: [UInt8]) throws {
        try blocking(timeout: 90) {
            var written = 0
            while written < bytes.count {
                let count = bytes[written...].withUnsafeBufferPointer { self.output.write($0.baseAddress!, maxLength: $0.count) }
                if count <= 0 {
                    throw NlaTestError.closed("write: \(String(describing: self.output.streamError))")
                }
                written += count
            }
        }
    }

    func read(max: Int, timeout: TimeInterval) throws -> [UInt8] {
        try blocking(timeout: timeout) {
            var buffer = [UInt8](repeating: 0, count: max)
            let count = self.input.read(&buffer, maxLength: max)
            if count == 0 {
                throw NlaTestError.closed("end of stream")
            }
            if count < 0 {
                throw NlaTestError.closed("read: \(String(describing: self.input.streamError))")
            }
            return Array(buffer[0..<count])
        }
    }

    func readExactly(_ count: Int, timeout: TimeInterval) throws -> [UInt8] {
        var result: [UInt8] = []
        while result.count < count {
            result += try read(max: count - result.count, timeout: timeout)
        }
        return result
    }

    /// Starts TLS on the open socket and returns the SubjectPublicKey of the server's certificate (the BIT STRING contents: for RSA the
    /// PKCS#1 key, which is what SecKeyCopyExternalRepresentation gives).
    func startTLS(timeout: TimeInterval) throws -> [UInt8] {
        let settings: [String: Any] = [kCFStreamSSLValidatesCertificateChain as String: false]
        _ = input.setProperty(StreamSocketSecurityLevel.negotiatedSSL.rawValue, forKey: .socketSecurityLevelKey)
        CFReadStreamSetProperty(input as CFReadStream, CFStreamPropertyKey(kCFStreamPropertySSLSettings), settings as CFDictionary)

        // The handshake runs inside the calls on the streams; asking whether there is room to write drives it.
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let value = CFReadStreamCopyProperty(input as CFReadStream, CFStreamPropertyKey(kCFStreamPropertySSLPeerTrust)) {
                let trust = value as! SecTrust
                guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = chain.first,
                      let key = SecCertificateCopyKey(certificate),
                      let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
                    throw NlaTestError.failed("The server's certificate has no key this test can read.")
                }
                return [UInt8](data)
            }
            if input.streamStatus == .error || output.streamStatus == .error {
                throw NlaTestError.failed("TLS: \(String(describing: input.streamError ?? output.streamError))")
            }
            if Date() > deadline {
                throw NlaTestError.timedOut
            }
            _ = output.hasSpaceAvailable
            usleep(10_000)
        }
    }

    func close() {
        input.close()
        output.close()
    }

    // Runs a blocking call on the socket's thread and waits for it at most `timeout` seconds; then the streams are closed, which ends it.
    private func blocking<T>(timeout: TimeInterval, _ body: @escaping () throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        var result: Result<T, Error>?
        queue.async {
            result = Result { try body() }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            close()
            _ = done.wait(timeout: .now() + 5)
            throw NlaTestError.timedOut
        }
        return try result!.get()
    }
}
#endif

// Matgate Mat.Remote/Rdp/Security/CredSspClient.cs.

/// What a caller may want to say beyond the credentials. The defaults are right for a normal connection.
public struct CredSspClientOptions: Sendable {
    /// The name this computer gives itself in the logon; servers write it into their security log. (Matgate takes the machine's
    /// name; an iPhone's name is personal and not a computer name, so MatGate says "MatGate".)
    public var workstation: String

    /// The oldest version of the protocol to accept from a server. Up to version 4 the client seals the
    /// server's public key itself, which lets a machine in the middle have it seal data of its own choosing
    /// (CVE-2018-0886); from 5 on it is a hash. A patched Windows refuses anything below 5 unless a policy
    /// says otherwise; servers that never got their update of May 2018 answer with 2 to 4.
    public var minimumServerVersion: Int

    /// The 32 random bytes of the public key binding, for tests that need the exchange to repeat.
    public var clientNonce: [UInt8]?

    /// For tests as well: fixed values for the NTLM exchange underneath.
    public var ntlm: NtlmClientOptions?

    public init(workstation: String = "MatGate", minimumServerVersion: Int = 2, clientNonce: [UInt8]? = nil, ntlm: NtlmClientOptions? = nil) {
        self.workstation = workstation
        self.minimumServerVersion = minimumServerVersion
        self.clientNonce = clientNonce
        self.ntlm = ntlm
    }
}

/// The client side of CredSSP (MS-CSSP), which is what Network Level Authentication is: inside the TLS
/// connection and before the RDP connection sequence goes on, the user is authenticated with NTLM, the server
/// proves that the certificate of this very TLS connection is its own, and the client hands over the
/// credentials for the logon - all of it in TSRequest messages.
///
///   client  TSRequest { NTLM NEGOTIATE }                                   start()
///   server  TSRequest { NTLM CHALLENGE }
///   client  TSRequest { NTLM AUTHENTICATE, pubKeyAuth, clientNonce }       next()
///   server  TSRequest { pubKeyAuth }            or { errorCode }, or it just closes the connection
///   client  TSRequest { authInfo = the credentials }                       next(), isComplete
///
/// The NTLM messages go into negoTokens as they are, without a SPNEGO wrapper - the way FreeRDP 2 did it
/// against every version of Windows. Kerberos is not in here.
///
/// Each TSRequest has to reach the server in one piece - one write on the TLS stream per message - because
/// Windows expects a whole message in a single TLS record (MS-CSSP, product behaviour note on 2.2.1). In the
/// other direction messageLength says how many bytes belong to the message that is arriving.
///
/// Not safe for use from several threads at once.
public final class CredSspClient {
    /// The version this client speaks; it puts it into every message.
    public static let version = 6

    /// No message of this exchange is longer, in either direction.
    public static let maxMessageLength = TsRequest.maxLength

    private let ntlm: NtlmClient
    private let publicKey: [UInt8]
    private var password: [UInt8]
    private let options: CredSspClientOptions
    private var nonce: [UInt8]?
    private var step = Step.start

    /// serverHost is the name the connection was made to; serverPublicKey is the SubjectPublicKey of the
    /// certificate the server showed in the TLS handshake - what X509Certificate.GetPublicKey() returns (MatRemoteCore's
    /// `TLSPeer.publicKey`). For the forms a user name can have see NtlmClient.
    public init(user: String, domain: String, password: String, serverHost: String, serverPublicKey: [UInt8], options: CredSspClientOptions? = nil) throws {
        if serverHost.isEmpty {
            throw SecurityUsageError(.argument, "The server's host name is required.")
        }

        if serverPublicKey.isEmpty {
            throw SecurityUsageError(.argument, "The public key of the server's certificate is required.")
        }

        self.options = options ?? CredSspClientOptions()
        if let nonce = self.options.clientNonce, nonce.count != 32 {
            throw SecurityUsageError(.argument, "The client nonce has 32 bytes.")
        }

        ntlm = try NtlmClient(user: user, domain: domain, password: password, workstation: self.options.workstation,
                              targetName: "TERMSRV/" + serverHost, options: self.options.ntlm)
        publicKey = serverPublicKey

        // Kept as bytes rather than as the string so that it can be wiped when it has been sent.
        self.password = password.utf16LE
    }

    deinit {
        dispose()
    }

    private enum Step {
        case start
        case challengeExpected
        case publicKeyExpected
        case complete
        case failed
    }

    /// True when next has returned the last message. Once that is sent, the RDP connection sequence goes on
    /// (after the four bytes of the Early User Authorization Result, if PROTOCOL_HYBRID_EX was negotiated).
    public var isComplete: Bool { step == .complete }

    /// The version the server answered with, 0 before its first message.
    public private(set) var serverVersion = 0

    // From version 5 on, what is sealed is SHA-256 over one of these two (with its terminating zero), the
    // client's nonce and the public key.
    private static let clientToServerMagic: [UInt8] = Array("CredSSP Client-To-Server Binding Hash\0".utf8)

    private static let serverToClientMagic: [UInt8] = Array("CredSSP Server-To-Client Binding Hash\0".utf8)

    // The server's version decides how the public key is bound; a version this client does not know yet
    // counts as its own.
    private var usesBindingHash: Bool { min(serverVersion, Self.version) >= 5 }

    /// How many bytes the TSRequest starting with these bytes has in total, or 0 when more of its beginning is
    /// needed to tell. Throws CredSspError when the bytes cannot be the start of a TSRequest.
    public static func messageLength(_ start: [UInt8]) throws -> Int {
        try TsRequest.messageLength(start)
    }

    /// The first message to send.
    public func start() throws -> [UInt8] {
        if step != .start {
            throw SecurityUsageError(.operation, "The exchange has been started already.")
        }

        let request = TsRequest(version: Self.version, negoToken: try ntlm.createNegotiate())
        step = .challengeExpected
        return request.encode()
    }

    /// Takes one complete message of the server and returns the next one to send; after the last one
    /// isComplete is true. With NTLM the client always has the last word, so the result is never nil - the
    /// type leaves room for an exchange that ends with a message of the server.
    /// Throws CredSspError when the server refuses the logon, when it cannot prove that it is the server
    /// of this TLS connection, or when what it sent makes no sense.
    public func next(_ serverTsRequest: [UInt8]) throws -> [UInt8]? {
        if step != .challengeExpected && step != .publicKeyExpected {
            throw SecurityUsageError(.operation, "The exchange is not waiting for a message of the server.")
        }

        do {
            let request = try TsRequest.decode(serverTsRequest)
            if let status = request.errorCode, status != 0 {
                throw Self.fromStatus(status, logonSent: step == .publicKeyExpected)
            }

            return step == .challengeExpected ? try answerChallenge(request) : try sendCredentials(request)
        } catch let error as CredSspError {
            fail()
            throw error
        } catch let error as NtlmError {
            fail()
            throw CredSspError(error.message, cause: error)
        }
    }

    /// For the caller whose connection ended instead of delivering the server's next message: the error
    /// that says what that means at this point. Servers too old to send a status (before Windows 8.1) simply
    /// close the connection when they refuse the user name or the password.
    public func connectionClosed(_ cause: (any Error)? = nil) -> CredSspError {
        if step == .complete {
            return CredSspError("The server closed the connection after Network Level Authentication had succeeded.", cause: cause)
        }

        let waitingForVerdict = step == .publicKeyExpected
        fail()
        return waitingForVerdict
            ? CredSspError("The server closed the connection when it received the logon. It does that when the user name or the password is wrong.", isLogonFailure: true, cause: cause)
            : CredSspError("The server closed the connection during Network Level Authentication.", cause: cause)
    }

    public func dispose() {
        SecurityPrimitives.zeroMemory(&password)
        ntlm.dispose()
    }

    private func answerChallenge(_ request: TsRequest) throws -> [UInt8] {
        guard let negoToken = request.negoToken else {
            throw CredSspError("The server did not answer with an NTLM challenge.")
        }

        // Versions below 2 never left Microsoft.
        if request.version < max(2, options.minimumServerVersion) {
            throw CredSspError("The server only speaks version \(request.version) of CredSSP, which is older than this connection accepts.")
        }

        serverVersion = request.version
        let authenticate = try ntlm.createAuthenticate(negoToken)

        let publicKeyAuth: [UInt8]
        if usesBindingHash {
            nonce = options.clientNonce ?? SecurityPrimitives.randomBytes(32)
            publicKeyAuth = try ntlm.encrypt(bindingHash(Self.clientToServerMagic))
        } else {
            publicKeyAuth = try ntlm.encrypt(publicKey)
        }

        step = .publicKeyExpected
        return TsRequest(version: Self.version, negoToken: authenticate, pubKeyAuth: publicKeyAuth, clientNonce: nonce).encode()
    }

    private func sendCredentials(_ request: TsRequest) throws -> [UInt8] {
        guard let pubKeyAuth = request.pubKeyAuth else {
            // Neither the confirmation nor a status: the only thing a server can mean by that is no.
            throw CredSspError("The server did not accept the logon. It gave no reason; usually the user name or the password is wrong.", isLogonFailure: true)
        }

        let answer: [UInt8]
        do {
            answer = try ntlm.decrypt(pubKeyAuth)
        } catch let error as NtlmError {
            // Only somebody who knows the password can produce this signature - that is what makes it a proof.
            throw CredSspError("The server's answer is not signed with the key that follows from the password. This is not the server that knows this account, or somebody sits in between.", cause: error)
        }

        let expected = usesBindingHash ? bindingHash(Self.serverToClientMagic) : incrementedPublicKey()
        if !SecurityPrimitives.fixedTimeEquals(answer, expected) {
            throw CredSspError("The server could not confirm that the certificate of this connection is its own. Somebody may sit in between.")
        }

        // Only now, with the server proven, do the credentials leave.
        var credentials = TsRequest.encodePasswordCredentials(domain: ntlm.domain, user: ntlm.user, password: password)
        defer {
            SecurityPrimitives.zeroMemory(&credentials)
            SecurityPrimitives.zeroMemory(&password)
        }

        let message = TsRequest(version: Self.version, authInfo: try ntlm.encrypt(credentials)).encode()
        step = .complete
        return message
    }

    private func bindingHash(_ magic: [UInt8]) -> [UInt8] {
        SecurityPrimitives.sha256(magic, nonce!, publicKey)
    }

    // What a server up to version 4 sends back: the public key with one added to its first byte, so that the
    // client's own message cannot simply be played back to it. Taken as a little-endian number, the way other
    // implementations do; an RSA or elliptic-curve key never starts with 0xFF, so nothing is carried over.
    private func incrementedPublicKey() -> [UInt8] {
        var key = publicKey
        for i in key.indices {
            key[i] &+= 1
            if key[i] != 0 {
                break
            }
        }

        return key
    }

    private func fail() {
        step = .failed
        SecurityPrimitives.zeroMemory(&password)
    }

    // The NTSTATUS values a server gives for a logon it refuses (MS-ERREF 2.3.1), as sentences. Asking for
    // the password again is worth it for the first three, and for a status this table does not know: the
    // server has looked at the logon and said no, and servers that are not Windows say it with codes of
    // their own. Before the logon was sent, nothing is a logon failure.
    private static func fromStatus(_ status: UInt32, logonSent: Bool) -> CredSspError {
        let hex = String(status, radix: 16, uppercase: true)
        let code = "0x" + String(repeating: "0", count: max(0, 8 - hex.count)) + hex
        let (message, isLogonFailure): (String, Bool)
        switch status {
        case 0xC000_006D: (message, isLogonFailure) = ("The user name or the password is wrong.", true)
        case 0xC000_006A: (message, isLogonFailure) = ("The password is wrong.", true)
        case 0xC000_0064: (message, isLogonFailure) = ("The server does not know this user.", true)
        case 0xC000_0071: (message, isLogonFailure) = ("The password has expired. It has to be changed before this user can log on.", false)
        case 0xC000_0224: (message, isLogonFailure) = ("The password has to be changed before this user can log on.", false)
        case 0xC000_0234: (message, isLogonFailure) = ("The account is locked out.", false)
        case 0xC000_0072: (message, isLogonFailure) = ("The account is disabled.", false)
        case 0xC000_0193: (message, isLogonFailure) = ("The account has expired.", false)
        case 0xC000_015B: (message, isLogonFailure) = ("This user has not been granted the right to log on to this computer this way.", false)
        case 0xC000_006E: (message, isLogonFailure) = ("A restriction on the account prevents the logon - an empty password, for example.", false)
        case 0xC000_006F: (message, isLogonFailure) = ("The account is not allowed to log on at this time of day.", false)
        case 0xC000_0070: (message, isLogonFailure) = ("The account is not allowed to log on from this computer.", false)
        case 0xC000_005E: (message, isLogonFailure) = ("The server cannot reach a domain controller to check the logon.", false)
        case 0xC000_0022: (message, isLogonFailure) = ("The server denied access.", false)
        case 0xC000_00BB, 0xC000_0418: (message, isLogonFailure) = ("The server does not accept this logon: it rejects NTLM or this version of CredSSP.", false)
        default:
            (message, isLogonFailure) = logonSent
                ? ("The server refused the logon (status \(code)). Usually the user name or the password is wrong.", true)
                : ("The server refused Network Level Authentication (status \(code)).", false)
        }

        return CredSspError(message, isLogonFailure: isLogonFailure && logonSent, status: status)
    }
}

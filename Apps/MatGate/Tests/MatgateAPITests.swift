import MatKit
import XCTest
@testable import MatGate

/// Answers the requests of a URLSession from a table ("GET /app/api/library" → status, headers, body); records what was asked.
final class MatgateStub: URLProtocol {
    struct Answer {
        var status: Int
        var body: String = ""
        var headers: [String: String] = [:]
        /// Seconds before the answer comes (a request still under way while the test does something else).
        var delay: TimeInterval = 0
    }

    nonisolated(unsafe) static var answers: [String: [Answer]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            answers = [:]
            requests = []
        }
    }

    static func answer(_ key: String, _ answer: Answer) {
        lock.withLock { answers[key, default: []].append(answer) }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MatgateStub.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            recorded.httpBody = data
        }

        let key = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        let answer: Answer? = Self.lock.withLock {
            Self.requests.append(recorded)
            guard var list = Self.answers[key], !list.isEmpty else { return nil }
            let first = list.removeFirst()
            // the last answer stays for every further request
            Self.answers[key] = list.isEmpty ? [first] : list
            return first
        }

        guard let answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }

        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        let send = { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if answer.delay > 0 {
            // later, without holding the loading thread (other requests of the session go on meanwhile)
            DispatchQueue.global().asyncAfter(deadline: .now() + answer.delay, execute: send)
        } else {
            send()
        }
    }

    override func stopLoading() {}
}

final class MatgateAPITests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!

    /// Matgate's library as `AppLibrary.Build` writes it (`JsonSerializerDefaults.Web`).
    private let library = #"""
    {"revision":"r1","user":{"id":"9b2c1e7a-0000-4000-8000-000000000001","userName":"anna","displayName":"Anna Beispiel","canCreatePrivate":true,"canCreateShared":false},
     "folders":[{"path":"Server","name":"Server","parent":""},{"path":"Server/Linux","name":"Linux","parent":"Server"}],
     "connections":[
      {"id":"22222222-0000-4000-8000-000000000001","name":"Dateiserver","protocol":"rdp","host":"fs01.intern","port":3389,"userName":"","domain":"","folder":"Server","notes":"","level":"Connect","keyboardLayout":"de-de-qwertz","ignoreCertificate":true,"hasStoredLogin":true,"credentialName":"Admin","isPrivate":false,"canDelete":false,"url":"","rootPath":"","database":""},
      {"id":"22222222-0000-4000-8000-000000000002","name":"Empfang","protocol":"vnc","host":"empfang","port":5900,"userName":"","domain":"","folder":"","notes":"","level":"ReadOnly","keyboardLayout":"","ignoreCertificate":true,"hasStoredLogin":true,"credentialName":"","isPrivate":false,"canDelete":false,"url":"","rootPath":"","database":"","newerField":1}
     ]}
    """#

    /// What a Matgate answers at /health (every refresh asks it first, as ThixGate).
    private let health = MatgateStub.Answer(status: 200, body: #"{"status":"ok","app":"matgate","version":"0.74.0"}"#)

    private let me = #"{"user":{"id":"9b2c1e7a-0000-4000-8000-000000000001","userName":"anna","displayName":"Anna Beispiel"},"deviceId":"5f0c0000-0000-4000-8000-0000000000aa","deviceName":"iPad von Anna","version":"0.74.0"}"#

    override func setUp() {
        MatgateStub.reset()
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func api(token: String? = "mgd_test") -> MatgateAPI {
        MatgateAPI(server: server, token: token, session: MatgateStub.session())
    }

    func testAMatgateIsRecognisedByItsHealth() async throws {
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"status":"ok","app":"matgate","version":"0.74.0"}"#))
        let health = try await api(token: nil).health()
        XCTAssertEqual(health.version, "0.74.0")

        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"status":"ok","app":"matphoto"}"#))
        do {
            _ = try await api(token: nil).health()
            XCTFail("another app")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .notMatgate)
        }

        // another server's page (no /health of its own): no Matgate here
        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 404, body: "<html>Not found</html>"))
        do {
            _ = try await api(token: nil).health()
            XCTFail("a 404")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .notMatgate)
        }

        // a Matgate restarting behind its proxy: not reachable now – not "no Matgate"
        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 502, body: "<html>Bad Gateway</html>"))
        do {
            _ = try await api(token: nil).health()
            XCTFail("a 502")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .unreachable)
        }

        MatgateStub.reset()
        do {
            _ = try await api(token: nil).health()
            XCTFail("nothing answers")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .unreachable)
        }
    }

    func testTheDeviceSignInStartsAsMatGate() async throws {
        MatgateStub.answer("POST /app/api/device/start", .init(status: 200, body: #"{"deviceCode":"dc","userCode":"KQPM-4821","verificationUrl":"https://gate.example.invalid/app/device?code=KQPM-4821","interval":5,"expiresIn":600}"#))
        let start = try await api(token: nil).startSignIn(deviceName: "iPad von Anna")
        XCTAssertEqual(start.userCode, "KQPM-4821")
        let request = try XCTUnwrap(MatgateStub.requests.last)
        let body = try JSONValue.parse(XCTUnwrap(request.httpBody))
        XCTAssertEqual(body["client"], .string("matgate-ios"))
        XCTAssertEqual(body["deviceName"], .string("iPad von Anna"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

        MatgateStub.reset()
        MatgateStub.answer("POST /app/api/device/start", .init(status: 400, body: #"{"error":"invalid_client","message":"Unbekannte App.","field":"client"}"#))
        do {
            _ = try await api(token: nil).startSignIn(deviceName: "x")
            XCTFail("refused")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .server(status: 400, message: "Unbekannte App."))
        }
    }

    func testMeCarriesTheToken() async throws {
        MatgateStub.answer("GET /app/api/me", .init(status: 200, body: me))
        let answer = try await api().me()
        XCTAssertEqual(answer.user.displayName, "Anna Beispiel")
        XCTAssertEqual(answer.deviceId, "5f0c0000-0000-4000-8000-0000000000aa")
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_test")

        MatgateStub.reset()
        MatgateStub.answer("GET /app/api/me", .init(status: 401))
        do {
            _ = try await api().me()
            XCTFail("401")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
    }

    func testTheLibraryWithItsRevisionAsETag() async throws {
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library, headers: ["ETag": "\"r1\""]))
        guard case .changed(let fresh, _) = try await api().library(revision: nil) else {
            return XCTFail("the first read brings the library")
        }
        XCTAssertEqual(fresh.revision, "r1")
        XCTAssertEqual(fresh.connections.count, 2)
        XCTAssertEqual(fresh.connections[0].protocolKind, .rdp)
        XCTAssertTrue(fresh.connections[1].isWatchOnly)
        XCTAssertNil(MatgateStub.requests.last?.value(forHTTPHeaderField: "If-None-Match"))

        MatgateStub.reset()
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 304))
        let again = try await api().library(revision: "r1")
        XCTAssertEqual(again, .notModified)
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"r1\"")
    }

    /// The accounts: a sign-in keeps the token in the keychain (not in the file), a 304 keeps the copy, a 401 signs the account out here.
    func testAnAccountReadsItsLibraryKeepsTheCopyAndIsSignedOutBy401() async throws {
        let place = folder()
        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: place, secrets: secrets, session: MatgateStub.session())
        let meAnswer = try JSONDecoder().decode(MatgateMe.self, from: Data(me.utf8))
        let account = try await accounts.signedIn(server: server, token: "mgd_secret", me: meAnswer, version: "0.74.0")
        XCTAssertEqual(account.name, "Matgate", "never the address")
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(secrets.read(account.id.uuidString.lowercased()), "mgd_secret")
        let file = try String(contentsOf: place.appendingPathComponent("accounts.json"), encoding: .utf8)
        XCTAssertFalse(file.contains("mgd_secret"), "no token in a file")

        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library))
        let first = try await accounts.refresh(account.id)
        XCTAssertEqual(first.connections.count, 2)
        let copy = place.appendingPathComponent("matgate/\(account.id.uuidString.lowercased()).json")
        XCTAssertTrue(try String(contentsOf: copy, encoding: .utf8).contains("newerField"), "the bytes as Matgate sent them")
        var stored = await accounts.account(account.id)
        XCTAssertEqual(stored?.libraryRevision, "r1")

        MatgateStub.reset()
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 304))
        let second = try await accounts.refresh(account.id)
        XCTAssertEqual(second, first, "304 keeps the copy")
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"r1\"")

        // the copy is there after a new start too
        let restarted = MatgateAccounts(folder: place, secrets: secrets, session: MatgateStub.session())
        let reread = await restarted.library(account.id)
        XCTAssertEqual(reread?.revision, "r1")

        MatgateStub.reset()
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 401))
        do {
            try await accounts.refresh(account.id)
            XCTFail("401")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        XCTAssertNil(secrets.read(account.id.uuidString.lowercased()), "the token is deleted")
        stored = await accounts.account(account.id)
        XCTAssertEqual(stored?.isSignedIn, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "the copy goes")
        let left = await accounts.all().count
        XCTAssertEqual(left, 1, "the account stays to sign in again")
    }

    func testSigningOutTellsMatgateAndASecondSignInOfTheSamePersonKeepsTheAccount() async throws {
        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: folder(), secrets: secrets, session: MatgateStub.session())
        let meAnswer = try JSONDecoder().decode(MatgateMe.self, from: Data(me.utf8))
        let account = try await accounts.signedIn(server: server, token: "mgd_one", me: meAnswer, version: "0.74.0")
        MatgateStub.answer("POST /app/api/logout", .init(status: 204))
        await accounts.signOut(account.id)
        XCTAssertEqual(MatgateStub.requests.last?.url?.path, "/app/api/logout")
        XCTAssertEqual(MatgateStub.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer mgd_one")
        XCTAssertNil(secrets.read(account.id.uuidString.lowercased()))

        let again = try await accounts.signedIn(server: server, token: "mgd_two", me: meAnswer, version: "0.74.0")
        XCTAssertEqual(again.id, account.id)
        XCTAssertEqual(secrets.read(account.id.uuidString.lowercased()), "mgd_two")
        let second = try await accounts.signedIn(server: URL(string: "https://other.example.invalid")!, token: "mgd_three", me: meAnswer, version: "")
        XCTAssertEqual(second.name, "Matgate 2")
    }

    /// The actor is free while Matgate answers: an account removed (or signed out) meanwhile is neither brought back nor marked signed in again by
    /// the answer that comes late, and its copy is not written.
    func testARefreshUnderWayDoesNotBringBackARemovedAccount() async throws {
        let place = folder()
        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: place, secrets: secrets, session: MatgateStub.session())
        let meAnswer = try JSONDecoder().decode(MatgateMe.self, from: Data(me.utf8))
        let account = try await accounts.signedIn(server: server, token: "mgd_one", me: meAnswer, version: "0.74.0")
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library, delay: 0.6))
        MatgateStub.answer("POST /app/api/logout", .init(status: 204))

        let refresh = Task { try await accounts.refresh(account.id) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await accounts.remove(account.id)
        do {
            _ = try await refresh.value
            XCTFail("the account was removed")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }

        let left = await accounts.all()
        XCTAssertTrue(left.isEmpty, "not brought back")
        let copy = place.appendingPathComponent("matgate/\(account.id.uuidString.lowercased()).json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "no copy of a removed account")
        let file = try String(contentsOf: place.appendingPathComponent("accounts.json"), encoding: .utf8)
        XCTAssertFalse(file.contains(account.id.uuidString.lowercased()))

        // signed out (not removed) while the library was under way: it stays signed out
        let second = try await accounts.signedIn(server: server, token: "mgd_two", me: meAnswer, version: "0.74.0")
        MatgateStub.reset()
        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library, delay: 0.6))
        MatgateStub.answer("POST /app/api/logout", .init(status: 204))
        let again = Task { try await accounts.refresh(second.id) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await accounts.signOut(second.id)
        _ = try? await again.value
        let stored = await accounts.account(second.id)
        XCTAssertEqual(stored?.isSignedIn, false)
        XCTAssertEqual(stored?.libraryRevision, "")
    }

    /// The page of the sign-in is a web page of the Matgate signed in to – never another scheme (SFSafariViewController stops the app on one) or
    /// another host.
    func testTheSignInPageIsAWebPageOfThatMatgate() {
        let own = "https://gate.example.invalid/app/device?code=KQPM-4821"
        XCTAssertEqual(SignInView.page(own, server: server, code: "KQPM-4821")?.absoluteString, own)
        let fallback = "https://gate.example.invalid/app/device?code=KQPM-4821"
        XCTAssertEqual(SignInView.page("javascript:alert(1)", server: server, code: "KQPM-4821")?.absoluteString, fallback)
        XCTAssertEqual(SignInView.page("https://elsewhere.example.invalid/app/device", server: server, code: "KQPM-4821")?.absoluteString, fallback)
        XCTAssertEqual(SignInView.page("", server: server, code: "KQPM-4821")?.absoluteString, fallback)
        let lan = URL(string: "http://10.0.0.5:8080")!
        XCTAssertEqual(SignInView.page("https://gate.example.invalid/app/device?code=A", server: lan, code: "A")?.absoluteString,
                       "http://10.0.0.5:8080/app/device?code=A", "a public address of Matgate other than the one used: the one used")
    }
}

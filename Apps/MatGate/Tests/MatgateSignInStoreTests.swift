import MatKit
import XCTest
@testable import MatGate

/// The end of a device sign-in (`MatgateAccounts.signIn`) and the check of the address before every read of the library (`refresh` asks `/health`
/// first, as ThixGate's `RefreshLibraryAsync`), against `MatgateStub`.
final class MatgateSignInStoreTests: XCTestCase {
    private let server = URL(string: "https://gate.example.invalid")!
    private let health = MatgateStub.Answer(status: 200, body: #"{"status":"ok","app":"matgate","version":"0.74.1"}"#)
    private let me = #"{"user":{"id":"9b2c1e7a-0000-4000-8000-000000000001","userName":"anna","displayName":"Anna Beispiel"},"deviceId":"5f0c0000-0000-4000-8000-0000000000aa","deviceName":"iPad von Anna","version":"0.74.0"}"#
    private let library = #"{"revision":"r1","user":{"id":"9b2c1e7a-0000-4000-8000-000000000001","userName":"anna","displayName":"Anna Beispiel"},"folders":[],"connections":[]}"#

    override func setUp() {
        MatgateStub.reset()
    }

    private func store(_ secrets: MemorySecrets) -> MatgateAccounts {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateTests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return MatgateAccounts(folder: folder, secrets: secrets, session: MatgateStub.session())
    }

    func testASignInReadsMeAndKeepsTheToken() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 200, body: me))
        let account = try await accounts.signIn(server: server, token: "mgd_new", accountName: "anna", version: "0.74.0", retryDelays: [0, 0])
        XCTAssertEqual(account.userName, "anna")
        XCTAssertEqual(account.displayName, "Anna Beispiel")
        XCTAssertEqual(account.deviceId, "5f0c0000-0000-4000-8000-0000000000aa")
        XCTAssertEqual(secrets.read(account.id.uuidString.lowercased()), "mgd_new")
    }

    /// Matgate gave the token, so the device is listed there: a `me` that cannot be read (here three 503s) must not lose it – the account is kept
    /// with the name of the sign-in (Matgate's `accountName` = the DISPLAY name, never taken as the user name), and the next read of the library
    /// fills in the person.
    func testATokenIsKeptWhenMeCannotBeRead() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 503, body: #"{"message":"busy"}"#))
        let account = try await accounts.signIn(server: server, token: "mgd_new", accountName: "Anna Beispiel", version: "0.74.0", retryDelays: [0, 0])
        XCTAssertEqual(MatgateStub.requests.filter { $0.url?.path == "/app/api/me" }.count, 3, "asked once and again twice")
        XCTAssertTrue(account.isSignedIn)
        XCTAssertEqual(account.displayName, "Anna Beispiel")
        XCTAssertEqual(account.userName, "", "the person is not known yet")
        XCTAssertEqual(secrets.read(account.id.uuidString.lowercased()), "mgd_new", "the token is kept")
        XCTAssertFalse(MatgateStub.requests.contains { $0.url?.path == "/app/api/logout" }, "the device is not signed out")

        MatgateStub.answer("GET /health", health)
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library))
        _ = try await accounts.refresh(account.id)
        let stored = await accounts.account(account.id)
        XCTAssertEqual(stored?.displayName, "Anna Beispiel", "the library names the person")
        XCTAssertEqual(stored?.userName, "anna")
        XCTAssertEqual(stored?.lastVersion, "0.74.1", "the version of /health")
    }

    /// Signed out earlier (the account stays with its person), signed in again while `me` cannot be read: the same account gets the token – no
    /// "Matgate 2" beside it; with another account of that server signed in, the account of the person is still the one found.
    func testASignInWithoutMeFindsTheSignedOutAccountOfTheServer() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 200, body: me))
        let first = try await accounts.signIn(server: server, token: "mgd_old", accountName: nil, version: "", retryDelays: [0, 0])
        await accounts.forgetSignIn(first.id)

        MatgateStub.reset()
        MatgateStub.answer("GET /app/api/me", .init(status: 503))
        let again = try await accounts.signIn(server: server, token: "mgd_new", accountName: "Anna Beispiel", version: "", retryDelays: [0, 0])
        XCTAssertEqual(again.id, first.id, "the same account")
        XCTAssertEqual(again.userName, "anna", "its person kept")
        XCTAssertTrue(again.isSignedIn)
        let all = await accounts.all()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(secrets.read(first.id.uuidString.lowercased()), "mgd_new")

        // a second sign-in without `me` while that account is signed in: never into it (it could be another person's) – an account of its own
        let other = try await accounts.signIn(server: server, token: "mgd_other", accountName: "Ben", version: "", retryDelays: [0, 0])
        XCTAssertNotEqual(other.id, first.id)
        XCTAssertEqual(secrets.read(first.id.uuidString.lowercased()), "mgd_new", "the token of the account signed in stays")
        XCTAssertEqual(other.name, "Matgate 2")
    }

    /// A `me` that answers once the network is back: the second try counts.
    func testMeIsAskedAgainAfterAMomentWithoutNetwork() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 502))
        MatgateStub.answer("GET /app/api/me", .init(status: 200, body: me))
        let account = try await accounts.signIn(server: server, token: "mgd_new", accountName: nil, version: "", retryDelays: [0, 0])
        XCTAssertEqual(account.displayName, "Anna Beispiel")
        XCTAssertEqual(account.lastVersion, "0.74.0", "the version of me")
    }

    /// A token Matgate refuses at once (401) is no sign-in: nothing is kept.
    func testARefusedTokenKeepsNothing() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 401))
        do {
            _ = try await accounts.signIn(server: server, token: "mgd_new", accountName: "anna", version: "", retryDelays: [0, 0])
            XCTFail("401")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        let all = await accounts.all()
        XCTAssertTrue(all.isEmpty)
        XCTAssertEqual(MatgateStub.requests.filter { $0.url?.path == "/app/api/me" }.count, 1, "a 401 is not asked again")
    }

    /// The refresh asks /health first: an address that answers as another app gets no token, one that cannot be reached is not asked further; the
    /// account stays signed in either way (only a 401 signs it out).
    func testARefreshSendsTheTokenOnlyToAMatgate() async throws {
        let secrets = MemorySecrets()
        let accounts = store(secrets)
        MatgateStub.answer("GET /app/api/me", .init(status: 200, body: me))
        let account = try await accounts.signIn(server: server, token: "mgd_new", accountName: nil, version: "", retryDelays: [0, 0])

        MatgateStub.reset()
        MatgateStub.answer("GET /health", .init(status: 200, body: #"{"status":"ok","app":"matphoto"}"#))
        MatgateStub.answer("GET /app/api/library", .init(status: 200, body: library))
        do {
            _ = try await accounts.refresh(account.id)
            XCTFail("not a Matgate")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .notMatgate)
        }
        XCTAssertFalse(MatgateStub.requests.contains { $0.url?.path == "/app/api/library" }, "the library is not asked")
        XCTAssertFalse(MatgateStub.requests.contains { $0.value(forHTTPHeaderField: "Authorization") != nil }, "no token went out")

        MatgateStub.reset()
        do {
            _ = try await accounts.refresh(account.id)
            XCTFail("nothing answers")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .unreachable)
        }
        XCTAssertEqual(MatgateStub.requests.count, 1, "only /health")
        let stored = await accounts.account(account.id)
        XCTAssertEqual(stored?.isSignedIn, true, "still signed in")
        XCTAssertEqual(secrets.read(account.id.uuidString.lowercased()), "mgd_new")
    }
}

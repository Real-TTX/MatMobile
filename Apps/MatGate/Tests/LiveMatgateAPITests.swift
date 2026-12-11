import MatKit
import XCTest
@testable import MatGate

/// `MatgateAPI` and `MatgateAccounts` against a real TEST Matgate (`MATGATE_SERVER` + `MATGATE_TOKEN`: the throwaway of
/// `node scripts/matgate-test-token.mjs <server> --seed`, a token of the test account admin@example.com; skipped without): `/health`, `me`, the
/// library with its revision as the ETag (the second read is a 304), and a token revoked by `logout` = `signedOut` everywhere – for that the test signs
/// in a device of its own (`MatgateWebSignIn` allows the code as a person would), so the token of the run is not touched.
final class LiveMatgateAPITests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// What `matgate-test-token.mjs --seed` puts into the folder "Labor".
    private let seeded = ["Test RDP", "Test RDP NLA", "Test VNC", "Test RDP ohne Passwort"]

    private func target() throws -> (server: URL, token: String) {
        guard let address = environment["MATGATE_SERVER"], let server = MatServer.normalize(address),
              let token = environment["MATGATE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("no test Matgate (MATGATE_SERVER + MATGATE_TOKEN)")
        }
        return (server, token)
    }

    func testHealthAndMe() async throws {
        let (server, token) = try target()
        let api = MatgateAPI(server: server, token: token)
        let health = try await api.health()
        XCTAssertEqual(health.app, "matgate")
        XCTAssertFalse((health.version ?? "").isEmpty)

        let me = try await api.me()
        XCTAssertFalse(me.user.userName.isEmpty)
        XCTAssertFalse(me.user.id.isEmpty)
        XCTAssertFalse((me.deviceId ?? "").isEmpty, "a device token names its device")
    }

    func testTheLibraryAndItsETag() async throws {
        let (server, token) = try target()
        let api = MatgateAPI(server: server, token: token)
        guard case .changed(let library, let bytes) = try await api.library(revision: nil) else {
            return XCTFail("the first read brings the library")
        }
        XCTAssertFalse(library.revision.isEmpty)
        XCTAssertFalse(bytes.isEmpty)
        XCTAssertTrue(library.folders.contains { $0.path == "Labor" }, "the folder of the seed")
        let labor = library.connections.filter { $0.folder == "Labor" }
        for name in seeded {
            let item = try XCTUnwrap(labor.first { $0.name == name }, name)
            XCTAssertNotNil(item.protocolKind, "\(name): a protocol the app knows")
        }
        XCTAssertEqual(labor.first { $0.name == "Test VNC" }?.protocolKind, .vnc)
        XCTAssertEqual(labor.first { $0.name == "Test RDP ohne Passwort" }?.hasStoredLogin, false)

        let again = try await api.library(revision: library.revision)
        XCTAssertEqual(again, .notModified, "the same revision: 304")

        guard case .changed(let other, _) = try await api.library(revision: "not-" + library.revision) else {
            return XCTFail("another revision brings the library again")
        }
        XCTAssertEqual(other.revision, library.revision)

        // the store: the copy, then a 304 keeps it
        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: folder(), secrets: secrets)
        let account = try await accounts.signIn(server: server, token: token, accountName: nil, version: "")
        let first = try await accounts.refresh(account.id)
        XCTAssertEqual(first.revision, library.revision)
        let second = try await accounts.refresh(account.id)
        XCTAssertEqual(second, first)
        let stored = await accounts.account(account.id)
        XCTAssertFalse(stored?.lastVersion.isEmpty ?? true, "the version of /health")
    }

    /// A device signed in by the test itself, then signed out at Matgate (`logout` revokes its token): `me`, the library and the store all say
    /// `signedOut`, and the store forgets token and copy.
    func testARevokedTokenIsSignedOut() async throws {
        let (server, _) = try target()
        let anonymous = MatgateAPI(server: server, token: nil)
        let start = try await anonymous.startSignIn(deviceName: environment["MATGATE_REVOKE_DEVICE"] ?? "MatGate-Test (revoked)")
        XCTAssertNotNil(start.userCode.range(of: #"^[A-Z]{4}-[0-9]{4}$"#, options: .regularExpression), start.userCode)
        let page = try XCTUnwrap(SignInView.page(start.verificationUrl, server: server, code: start.userCode))
        XCTAssertEqual(page.path, "/app/device")

        try MatgateWebSignIn(server: server).allow(code: start.userCode)
        let token = try await anonymous.waitForToken(start)
        XCTAssertTrue(token.token.hasPrefix("mgd_"))

        let secrets = MemorySecrets()
        let accounts = MatgateAccounts(folder: folder(), secrets: secrets)
        let account = try await accounts.signIn(server: server, token: token.token, accountName: token.accountName, version: "")
        XCTAssertTrue(account.isSignedIn)
        _ = try await accounts.refresh(account.id)

        let api = MatgateAPI(server: server, token: token.token)
        try await api.logout()

        do {
            _ = try await api.me()
            XCTFail("me with a revoked token")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        do {
            _ = try await api.library(revision: nil)
            XCTFail("the library with a revoked token")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        do {
            _ = try await accounts.refresh(account.id)
            XCTFail("the store with a revoked token")
        } catch let error as MatgateError {
            XCTAssertEqual(error, .signedOut)
        }
        XCTAssertNil(secrets.read(account.id.uuidString.lowercased()), "the token is forgotten")
        let stored = await accounts.account(account.id)
        XCTAssertEqual(stored?.isSignedIn, false)
        let copy = await accounts.library(account.id)
        XCTAssertNil(copy, "the copy goes")
    }

    /// A code refused on Matgate's page ends the wait with Matgate's 400 (`access_denied`).
    func testARefusedCodeEndsTheWait() async throws {
        let (server, _) = try target()
        let anonymous = MatgateAPI(server: server, token: nil)
        let start = try await anonymous.startSignIn(deviceName: "MatGate-Test (refused)")
        try MatgateWebSignIn(server: server).deny(code: start.userCode)
        do {
            _ = try await anonymous.waitForToken(start)
            XCTFail("refused")
        } catch let error as MatAPIError {
            XCTAssertEqual(error.status, 400)
        }
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MatGateLive-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

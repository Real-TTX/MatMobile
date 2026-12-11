#if os(macOS)
import MatRemoteCore
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/SecondNlaServerTests.cs.
// CredSspClient against a second server that shares no code with FreeRDP: the CredSSP acceptor and the NTLM
// implementation of pyspnego (Matgate's nla-server-pyspnego). Skipped unless MATGATE_NLA_TEST_SECOND_HOST names it.
//
// This server does three things FreeRDP's does not: it can announce the old versions of CredSSP, so the
// public key itself is sealed instead of its hash; in versions 2 and 5 it has no way to give a reason and
// just closes the connection when it refuses a logon; and it reports back what credentials it was handed.
final class SecondNlaServerTests: XCTestCase {
    static let hostVariable = "MATGATE_NLA_TEST_SECOND_HOST"

    private static let password = "Matgate-NLA-2026"

    func testEveryVersionOfTheExchangeHandsOverTheCredentials() throws {
        _ = try NlaServer.host(Self.hostVariable)
        for (variant, version) in [("v6", 6), ("v5", 5), ("v4", 4), ("v3", 3), ("v2", 2)] {
            let outcome = try signIn(variant, "tester", "", Self.password)
            XCTAssertEqual(outcome.serverVersion, version, variant)
            XCTAssertEqual(outcome.selectedProtocol, NlaTestConnection.protocolHybrid, variant)
            XCTAssertEqual(outcome.credentialsDigest, Self.digest("", "tester", Self.password), variant)
        }
    }

    func testTheExtendedProtocolEndsWithTheAuthorizationResult() throws {
        _ = try NlaServer.host(Self.hostVariable)
        let outcome = try signIn("v6ex", "tester", "", Self.password)
        XCTAssertEqual(outcome.selectedProtocol, NlaTestConnection.protocolHybridEx)
        XCTAssertTrue(outcome.accepted, outcome.evidence)
        XCTAssertEqual(outcome.credentialsDigest, Self.digest("", "tester", Self.password))
    }

    func testTheFormsOfAUserNameArriveAsTheSameAccount() throws {
        _ = try NlaServer.host(Self.hostVariable)
        for (user, domain, expectedDomain, expectedUser) in [
            ("tester", "NLATEST", "NLATEST", "tester"),
            (#"NLATEST\tester"#, "", "NLATEST", "tester"),
            ("tester@nla.test", "", "", "tester@nla.test"),
            ("TeSTer", "", "", "TeSTer"),
            ("TESTER", "nlatest", "nlatest", "TESTER"),
        ] {
            let outcome = try signIn("v6", user, domain, Self.password)
            XCTAssertEqual(outcome.credentialsDigest, Self.digest(expectedDomain, expectedUser, Self.password), user)
        }
    }

    func testNamesAndPasswordsBeyondAsciiArriveUnharmed() throws {
        _ = try NlaServer.host(Self.hostVariable)
        for variant in ["v6", "v2"] {
            let outcome = try signIn(variant, "jürgen", "", "Grüße-€-2026")
            XCTAssertEqual(outcome.credentialsDigest, Self.digest("", "jürgen", "Grüße-€-2026"), variant)
        }
    }

    // Versions 3, 4 and 6 answer with a status, versions 2 and 5 by closing the connection.
    func testAWrongPasswordIsALogonFailureHoweverTheServerSaysIt() throws {
        _ = try NlaServer.host(Self.hostVariable)
        for (variant, withStatus) in [("v6", true), ("v5", false), ("v4", true), ("v3", true), ("v2", false)] {
            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try self.signIn(variant, "tester", "", Self.password + "x") }
            print("\(variant): \(error?.message ?? "-")")
            XCTAssertEqual(error?.isLogonFailure, true, variant)
            XCTAssertEqual(error.map { $0.status != nil }, withStatus, variant)
        }
    }

    func testAnUnknownUserIsALogonFailure() throws {
        _ = try NlaServer.host(Self.hostVariable)
        for variant in ["v6", "v2"] {
            let error = SecurityAssert.throwsError(CredSspError.self) { _ = try self.signIn(variant, "nobody", "", Self.password) }
            XCTAssertEqual(error?.isLogonFailure, true, variant)
        }
    }

    func testAnOldServerCanBeRefused() throws {
        let server = try NlaServer.host(Self.hostVariable)
        var options = NlaTestOptions()
        options.cookie = "v4"
        options.serverReportsCredentials = true
        options.client = CredSspClientOptions(minimumServerVersion: 5)
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try NlaTestConnection.signIn(server, "tester", "", Self.password, options) }
        XCTAssertEqual(error?.isLogonFailure, false)
    }

    private func signIn(_ variant: String, _ user: String, _ domain: String, _ password: String) throws -> NlaOutcome {
        var options = NlaTestOptions()
        options.cookie = variant
        options.serverReportsCredentials = true
        let outcome = try NlaTestConnection.signIn(try NlaServer.host(Self.hostVariable), user, domain, password, options)
        print("\(variant): \(outcome.evidence)")
        return outcome
    }

    // What the server sends back: SHA-256 over the three parts of the credentials it decrypted.
    private static func digest(_ domain: String, _ user: String, _ password: String) -> [UInt8] {
        SecurityPrimitives.sha256(Array("\(domain)\n\(user)\n\(password)".utf8))
    }
}
#endif

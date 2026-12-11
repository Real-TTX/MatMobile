#if os(macOS)
import XCTest
@testable import MatRDP

// Matgate tests/unit/Security.Tests/NlaServerTests.cs.
// CredSspClient against a real server that requires Network Level Authentication. Skipped unless
// MATGATE_NLA_TEST_HOST names one ("host" or "host:port"); Matgate's nla-server/Dockerfile builds the server these
// tests were written against - FreeRDP's shadow server - with the accounts used below.
//
// For another server: MATGATE_NLA_TEST_USER, MATGATE_NLA_TEST_PASSWORD and, if it has one,
// MATGATE_NLA_TEST_DOMAIN name an account there. The tests for the further accounts of the Dockerfile are
// then skipped. (The throwaway FreeRDP shadow of docs/MATGATE.md on ve-docker-2 is such another server.)
//
// FreeRDP's server always chooses PROTOCOL_HYBRID, also when the client offers the extended protocol, and
// then waits for the connection sequence. "Accepted" therefore means here: the server took the credentials
// and keeps the connection open - and testDamagedCredentialsAreNotAccepted shows that it does look at them.
final class NlaServerTests: XCTestCase {
    static let hostVariable = "MATGATE_NLA_TEST_HOST"

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    private static var user: String { environment["MATGATE_NLA_TEST_USER"] ?? "tester" }

    private static var password: String { environment["MATGATE_NLA_TEST_PASSWORD"] ?? "Matgate-NLA-2026" }

    private static var domain: String { environment["MATGATE_NLA_TEST_DOMAIN"] ?? "" }

    func testTheAccountIsAccepted() throws {
        let server = try NlaServer.host(Self.hostVariable)
        accepted(try NlaTestConnection.signIn(server, Self.user, Self.domain, Self.password))
    }

    func testTheAccountIsAcceptedWithoutTheExtendedProtocol() throws {
        let server = try NlaServer.host(Self.hostVariable)
        var options = NlaTestOptions()
        options.requestedProtocols = NlaTestConnection.protocolHybrid | NlaTestConnection.protocolSsl
        let outcome = try NlaTestConnection.signIn(server, Self.user, Self.domain, Self.password, options)
        XCTAssertEqual(outcome.selectedProtocol, NlaTestConnection.protocolHybrid)
        accepted(outcome)
    }

    func testTheAccountIsAcceptedWithADomain() throws {
        let server = try NlaServer.host(Self.hostVariable)
        try NlaServer.ownAccountsOnly()
        accepted(try NlaTestConnection.signIn(server, "tester", "NLATEST", "Matgate-NLA-2026"))
    }

    func testTheAccountIsAcceptedWithTheDomainInTheName() throws {
        let server = try NlaServer.host(Self.hostVariable)
        try NlaServer.ownAccountsOnly()
        accepted(try NlaTestConnection.signIn(server, #"NLATEST\tester"#, "", "Matgate-NLA-2026"))
    }

    func testAPrincipalNameIsAccepted() throws {
        let server = try NlaServer.host(Self.hostVariable)
        try NlaServer.ownAccountsOnly()
        accepted(try NlaTestConnection.signIn(server, "tester@nla.test", "", "Matgate-NLA-2026"))
    }

    func testNamesAndPasswordsBeyondAsciiAreAccepted() throws {
        let server = try NlaServer.host(Self.hostVariable)
        try NlaServer.ownAccountsOnly()
        accepted(try NlaTestConnection.signIn(server, "jürgen", "", "Grüße-€-2026"))
    }

    // The proof that "accepted" means something: the same exchange with one bit of the sealed credentials
    // flipped on the way. A server that reads what it is handed cannot take that.
    func testDamagedCredentialsAreNotAccepted() throws {
        let server = try NlaServer.host(Self.hostVariable)
        var options = NlaTestOptions()
        options.damageCredentials = true
        do {
            let outcome = try NlaTestConnection.signIn(server, Self.user, Self.domain, Self.password, options)
            print(outcome.evidence)
            XCTAssertFalse(outcome.accepted, outcome.evidence)
        } catch NlaTestError.closed(let why) {
            print("the server hung up: \(why)")
        }
    }

    func testAWrongPasswordIsALogonFailure() throws {
        let server = try NlaServer.host(Self.hostVariable)
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try NlaTestConnection.signIn(server, Self.user, Self.domain, Self.password + "x") }
        print("\(error?.message ?? "-") [status \(error?.status.map { String($0, radix: 16) } ?? "none")]")
        XCTAssertEqual(error?.isLogonFailure, true, error?.message ?? "")
    }

    func testAnUnknownUserIsALogonFailure() throws {
        let server = try NlaServer.host(Self.hostVariable)
        let nobody = "nobody-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let error = SecurityAssert.throwsError(CredSspError.self) { _ = try NlaTestConnection.signIn(server, nobody, Self.domain, Self.password) }
        print("\(error?.message ?? "-") [status \(error?.status.map { String($0, radix: 16) } ?? "none")]")
        XCTAssertEqual(error?.isLogonFailure, true, error?.message ?? "")
    }

    private func accepted(_ outcome: NlaOutcome, file: StaticString = #filePath, line: UInt = #line) {
        print(outcome.evidence)
        XCTAssertTrue(outcome.accepted, outcome.evidence, file: file, line: line)
    }
}
#endif

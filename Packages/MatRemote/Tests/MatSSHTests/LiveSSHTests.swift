import Foundation
import MatRemoteCore
import XCTest
@testable import MatSSH

/// Against the throwaway SSH server of docs/MATGATE.md › 15 (ve-docker-2, linuxserver/openssh-server): `MATGATE_LIVE_SSH=10.10.238.204:14854`,
/// `MATGATE_LIVE_SSH_USER` (demo), `MATGATE_LIVE_SSH_PASSWORD` (demo-ssh-pw), `MATGATE_LIVE_SSH_KEYS` (the folder of the Mac's test keys, whose
/// public halves the server has: id_ed25519, id_ed25519_pass, id_p256, id_p384_pass, id_p521, id_rsa; passphrase "test-passphrase").
final class LiveSSHTests: XCTestCase {
    private var host = ""
    private var port = 22
    private var user = "demo"
    private var password = ""
    private var keys: URL?

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MATGATE_LIVE_SSH"], !address.isEmpty else { throw XCTSkip("MATGATE_LIVE_SSH not set") }
        let parts = address.split(separator: ":")
        host = String(parts[0])
        port = parts.count > 1 ? Int(parts[1]) ?? 22 : 22
        user = environment["MATGATE_LIVE_SSH_USER"] ?? "demo"
        password = environment["MATGATE_LIVE_SSH_PASSWORD"] ?? "demo-ssh-pw"
        keys = environment["MATGATE_LIVE_SSH_KEYS"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }

    private func key(_ name: String) throws -> String {
        guard let keys else { throw XCTSkip("MATGATE_LIVE_SSH_KEYS not set") }
        return try String(contentsOf: keys.appendingPathComponent(name), encoding: .utf8)
    }

    /// Runs a command in the shell and waits for a line after it; returns all output.
    private func shell(_ terminal: SSHTerminal, _ output: Output, command: String, until marker: String, seconds: Double = 10) async throws -> String {
        terminal.send(Array((command + "\n").utf8))
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if output.text.contains(marker) { return output.text }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("no \(marker) in: \(output.text.suffix(400))")
        return output.text
    }

    func testPasswordTheHostKeyAShellAResizeAndExit() async throws {
        let answers = Answers(passwords: [password])
        let terminal = SSHTerminal(target: .init(host: host, port: port, userName: user))
        let output = Output()
        terminal.onOutput = { output.append($0) }
        try await terminal.connect(host: answers, columns: 100, rows: 30)
        XCTAssertEqual(terminal.signedInAs, user)
        let asked = answers.hostKeys
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked.first?.fingerprint.hasPrefix("SHA256:") ?? false)
        XCTAssertEqual(asked.first?.host, host)
        XCTAssertEqual(answers.requests.first?.need, [.password])
        XCTAssertEqual(answers.requests.first?.failed, false)

        let running = Task { await terminal.run() }
        _ = try await shell(terminal, output, command: "echo SIZE $(stty size) TERM=$TERM", until: "SIZE 30 100 TERM=xterm-256color")
        terminal.resize(columns: 132, rows: 40)
        try await Task.sleep(nanoseconds: 300_000_000)
        _ = try await shell(terminal, output, command: "echo NOW $(stty size)", until: "NOW 40 132")
        _ = try await shell(terminal, output, command: "printf 'umlaut: \\303\\244\\n'", until: "umlaut: ä")
        terminal.send(Array("exit 3\n".utf8))
        let reason = await running.value
        XCTAssertEqual(reason, .remoteClosed("exit 3"))
        XCTAssertFalse(reason.mayReconnect)
    }

    func testAWrongPasswordIsAskedAgainAndCancelEnds() async throws {
        let answers = Answers(passwords: ["wrong-one", password])
        let terminal = SSHTerminal(target: .init(host: host, port: port, userName: user))
        try await terminal.connect(host: answers, columns: 80, rows: 24)
        XCTAssertEqual(answers.requests.map(\.failed), [false, true])
        terminal.close()
        let reason = await terminal.run()
        XCTAssertEqual(reason, .userClosed)

        let cancelling = Answers(passwords: [])
        let second = SSHTerminal(target: .init(host: host, port: port, userName: user))
        do {
            try await second.connect(host: cancelling, columns: 80, rows: 24)
            XCTFail("signed in without a password")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .cancelled)
        }
    }

    func testAStoredPasswordRefusedThreeTimesIsALogonFailure() async throws {
        let answers = Answers(passwords: ["no1", "no2", "no3"])
        let terminal = SSHTerminal(target: .init(host: host, port: port, userName: user, password: "stored-wrong"))
        do {
            try await terminal.connect(host: answers, columns: 80, rows: 24)
            XCTFail("signed in")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .logonFailure, error.message)
        }
        // the stored one first, then asked – each ask after a refusal says so
        XCTAssertEqual(answers.requests.map(\.failed), [true, true, true])
    }

    func testARefusedHostKeyEndsBeforeTheSignIn() async throws {
        let answers = Answers(passwords: [password], trust: .reject)
        let terminal = SSHTerminal(target: .init(host: host, port: port, userName: user))
        do {
            try await terminal.connect(host: answers, columns: 80, rows: 24)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .certificate)
        }
        XCTAssertTrue(answers.requests.isEmpty)
    }

    func testAUserNameIsAskedWhenNoneIsStored() async throws {
        let answers = Answers(passwords: [password], user: user)
        let terminal = SSHTerminal(target: .init(host: host, port: port))
        try await terminal.connect(host: answers, columns: 80, rows: 24)
        XCTAssertEqual(answers.requests.first?.need, [.username, .password])
        XCTAssertEqual(terminal.signedInAs, user)
        terminal.close()
    }

    func testKeysOfEveryKindAndAPassphrase() async throws {
        for (name, passphrase) in [("id_ed25519", nil), ("id_p256", nil), ("id_p521", nil), ("id_ed25519_pass", "test-passphrase"),
                                   ("id_p384_pass", "test-passphrase")] as [(String, String?)] {
            let answers = Answers(passwords: [], passphrases: passphrase.map { ["wrong", $0] } ?? [])
            let terminal = SSHTerminal(target: .init(host: host, port: port, userName: user, privateKey: try key(name)))
            let output = Output()
            terminal.onOutput = { output.append($0) }
            try await terminal.connect(host: answers, columns: 80, rows: 24)
            XCTAssertTrue(answers.requests.isEmpty, "\(name) asked for a password")
            XCTAssertEqual(answers.passphraseAsks, passphrase == nil ? [] : [false, true], name)
            let running = Task { await terminal.run() }
            _ = try await shell(terminal, output, command: "echo KEY-$((40+2))", until: "KEY-42")
            terminal.close()
            let reason = await running.value
            XCTAssertEqual(reason, .userClosed, name)
        }
    }

    func testAStoredPassphraseAndAnRsaKeyFallsBackToThePassword() async throws {
        let stored = SSHTerminal(target: .init(host: host, port: port, userName: user, privateKey: try key("id_ed25519_pass"),
                                               passphrase: "test-passphrase"))
        let quiet = Answers(passwords: [])
        try await stored.connect(host: quiet, columns: 80, rows: 24)
        XCTAssertEqual(quiet.passphraseAsks, [])
        stored.close()

        let answers = Answers(passwords: [password])
        let rsa = SSHTerminal(target: .init(host: host, port: port, userName: user, privateKey: try key("id_rsa")))
        try await rsa.connect(host: answers, columns: 80, rows: 24)
        XCTAssertEqual(answers.requests.count, 1)
        rsa.close()
    }

    func testANoSshPortIsANetworkError() async throws {
        let terminal = SSHTerminal(target: .init(host: host, port: 1, userName: user))
        terminal.connectTimeout = .seconds(5)
        do {
            try await terminal.connect(host: Answers(passwords: []), columns: 80, rows: 24)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .network)
        }
    }
}

/// What the shell printed so far.
final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []

    func append(_ more: [UInt8]) {
        lock.withLock { bytes += more }
    }

    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
}

/// A host answering from a list: the passwords and passphrases in order (none left = cancel), the host key as told.
final class Answers: SSHHost, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [String]
    private var passphrases: [String]
    private let user: String
    private let decision: TrustDecision
    private(set) var requests: [CredentialRequest] = []
    private(set) var hostKeys: [SSHHostKey] = []
    private(set) var passphraseAsks: [Bool] = []

    init(passwords: [String], passphrases: [String] = [], user: String = "", trust: TrustDecision = .trustOnce) {
        self.passwords = passwords
        self.passphrases = passphrases
        self.user = user
        decision = trust
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock {
            requests.append(request)
            guard !passwords.isEmpty else { return nil }
            return Credentials(userName: request.need.contains(.username) ? user : request.userName, password: passwords.removeFirst())
        }
    }

    func passphrase(failed: Bool) async -> String? {
        lock.withLock {
            passphraseAsks.append(failed)
            return passphrases.isEmpty ? nil : passphrases.removeFirst()
        }
    }

    func trust(_ key: SSHHostKey) async -> TrustDecision {
        lock.withLock { hostKeys.append(key) }
        return decision
    }
}

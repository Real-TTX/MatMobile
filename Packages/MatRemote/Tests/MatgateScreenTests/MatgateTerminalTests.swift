import Foundation
import XCTest
@testable import MatgateScreen
import MatRemoteCore

/// "Matgate" of a terminal: text and binary messages, driven by the test.
final class FakeTerminalChannel: TerminalChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [WebSocketChannel.Message?] = []
    private var receiver: CheckedContinuation<WebSocketChannel.Message?, Error>?
    private(set) var sentBytes: [[UInt8]] = []
    private(set) var sentTexts: [String] = []
    private(set) var closed = false
    var openError: ScreenError?

    func open() async throws {
        if let openError { throw openError }
    }

    func receiveMessage() async throws -> WebSocketChannel.Message? {
        try await withCheckedThrowingContinuation { continuation in
            let next: WebSocketChannel.Message?? = lock.withLock {
                if !inbound.isEmpty { return .some(inbound.removeFirst()) }
                if closed { return .some(nil) }
                receiver = continuation
                return .none
            }
            if let next { continuation.resume(returning: next) }
        }
    }

    /// Matgate sends this.
    func push(_ message: WebSocketChannel.Message?) {
        let waiting: CheckedContinuation<WebSocketChannel.Message?, Error>? = lock.withLock {
            if let receiver {
                self.receiver = nil
                return receiver
            }
            inbound.append(message)
            return nil
        }
        waiting?.resume(returning: message)
    }

    func text(_ json: String) { push(.text(json)) }

    func send(_ message: [UInt8]) { lock.withLock { sentBytes.append(message) } }
    func sendText(_ text: String) { lock.withLock { sentTexts.append(text) } }

    func close() {
        let waiting: CheckedContinuation<WebSocketChannel.Message?, Error>? = lock.withLock {
            closed = true
            defer { receiver = nil }
            return receiver
        }
        waiting?.resume(returning: nil)
    }
}

final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []
    func append(_ more: [UInt8]) { lock.withLock { bytes += more } }
    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
}

final class MatgateTerminalTests: XCTestCase {
    func testTheURLIsTheAppsTerminalOfThatConnectionWithSizeAndSession() {
        let url = MatgateTerminal.terminalURL(server: URL(string: "https://gate.example.invalid/")!, connection: "a/b?c", session: "abc12345",
                                              columns: 5000, rows: 3)
        XCTAssertEqual(url.absoluteString, "wss://gate.example.invalid/app/api/ssh/a%2Fb%3Fc/terminal?cols=1000&rows=5&session=abc12345")
        XCTAssertEqual(MatgateTerminal.terminalURL(server: URL(string: "http://10.0.0.1:8088")!, connection: "x", session: "s1234567", columns: 80,
                                                   rows: 24).scheme, "ws")
        let session = MatgateTerminal.newSession()
        XCTAssertNotNil(session.range(of: "^[A-Za-z0-9-]{8,64}$", options: .regularExpression))
    }

    func testReadyThenThePromptOfMatgateThenTheShellThenExit() async throws {
        let channel = FakeTerminalChannel()
        let terminal = MatgateTerminal(channel: channel)
        let output = Collected()
        terminal.onOutput = { output.append($0) }
        channel.text(#"{"type":"ready","attached":false}"#)
        try await terminal.connect(columns: 100, rows: 30)
        XCTAssertFalse(terminal.attached)
        XCTAssertEqual(channel.sentTexts, [#"{"type":"resize","cols":100,"rows":30}"#])

        channel.push(.binary(Array("login as: ".utf8)))
        channel.push(.binary(Array("demo@host:~$ ".utf8)))
        channel.text(#"{"type":"exit","code":0}"#)
        let reason = await terminal.run()
        XCTAssertEqual(reason, .remoteClosed("exit 0"))
        XCTAssertEqual(output.text, "login as: demo@host:~$ ")

        terminal.send(Array("ls\r".utf8))
        terminal.resize(columns: 132, rows: 40)
        XCTAssertEqual(channel.sentBytes, [Array("ls\r".utf8)])
        XCTAssertEqual(channel.sentTexts.last, #"{"type":"resize","cols":132,"rows":40}"#)
    }

    func testAShellKeptOnMatgateIsAttachedAgain() async throws {
        let channel = FakeTerminalChannel()
        let terminal = MatgateTerminal(channel: channel)
        channel.text(#"{"type":"ready","attached":true}"#)
        try await terminal.connect(columns: 80, rows: 24)
        XCTAssertTrue(terminal.attached)
    }

    func testARefusalBeforeReadyIsThrownWithMatgatesWords() async {
        let channel = FakeTerminalChannel()
        let terminal = MatgateTerminal(channel: channel)
        channel.push(.binary(Array("\u{1b}[31mThis session belongs to another connection.\u{1b}[0m\r\n".utf8)))
        channel.text(#"{"type":"error","message":"This session belongs to another connection."}"#)
        do {
            try await terminal.connect(columns: 80, rows: 24)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.message, "This session belongs to another connection.")
        } catch {
            XCTFail("\(error)")
        }

        let refused = FakeTerminalChannel()
        refused.openError = WebSocketChannel.statusError(404)
        do {
            try await MatgateTerminal(channel: refused).connect(columns: 80, rows: 24)
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .other)
        } catch {
            XCTFail("\(error)")
        }
    }

    func testTheSocketGoneIsANetworkEndAndAnotherDeviceTakingItIsTaken() async throws {
        let lost = FakeTerminalChannel()
        let first = MatgateTerminal(channel: lost)
        lost.text(#"{"type":"ready","attached":false}"#)
        try await first.connect(columns: 80, rows: 24)
        lost.push(nil)
        let lostReason = await first.run()
        if case .network = lostReason {} else { XCTFail("not a network end") }

        let taken = FakeTerminalChannel()
        let second = MatgateTerminal(channel: taken)
        taken.text(#"{"type":"ready","attached":true}"#)
        try await second.connect(columns: 80, rows: 24)
        taken.text(#"{"type":"error","message":"Another window or device shows this terminal now."}"#)
        let takenReason = await second.run()
        XCTAssertEqual(takenReason, .taken)
    }

    func testTrennenKillsTheShellAndDetachLeavesIt() async throws {
        let channel = FakeTerminalChannel()
        let terminal = MatgateTerminal(channel: channel)
        channel.text(#"{"type":"ready","attached":false}"#)
        try await terminal.connect(columns: 80, rows: 24)
        terminal.close()
        XCTAssertEqual(channel.sentTexts.last, #"{"type":"kill"}"#)
        XCTAssertTrue(channel.closed)
        let closedReason = await terminal.run()
        XCTAssertEqual(closedReason, .userClosed)

        let kept = FakeTerminalChannel()
        let other = MatgateTerminal(channel: kept)
        kept.text(#"{"type":"ready","attached":false}"#)
        try await other.connect(columns: 80, rows: 24)
        other.detach()
        XCTAssertTrue(kept.closed)
        XCTAssertFalse(kept.sentTexts.contains(#"{"type":"kill"}"#))
    }
}

/// Against the throwaway Matgate of the branch with terminals for apps (docs/MATGATE.md › 16): MATGATE_LIVE_SERVER, MATGATE_LIVE_TOKEN and
/// MATGATE_LIVE_SSH_CONNECTION = the id of "Test SSH" (the throwaway SSH server, its login stored in Matgate). Skipped without them.
final class LiveMatgateTerminalTests: XCTestCase {
    func testAShellOnMatgateRunsACommandAndComesBackWithTheSameSession() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["MATGATE_LIVE_SERVER"].flatMap(URL.init(string:)),
              let token = environment["MATGATE_LIVE_TOKEN"], !token.isEmpty,
              let connection = environment["MATGATE_LIVE_SSH_CONNECTION"], !connection.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_SERVER, MATGATE_LIVE_TOKEN and MATGATE_LIVE_SSH_CONNECTION are not set")
        }
        let session = MatgateTerminal.newSession()
        let output = Collected()
        let first = MatgateTerminal(server: server, connection: connection, token: token, session: session, columns: 100, rows: 30)
        first.onOutput = { output.append($0) }
        try await first.connect(columns: 100, rows: 30)
        XCTAssertFalse(first.attached)
        let running = Task { await first.run() }
        first.send(Array("stty size; echo marker-$((6*7))\r".utf8))
        try await waitFor({ output.text.contains("marker-42") }, "the command's output: \(output.text)")
        XCTAssertTrue(output.text.contains("30 100"), output.text)

        // away and back: the same shell, with what it printed
        first.detach()
        _ = await running.value
        let again = Collected()
        let second = MatgateTerminal(server: server, connection: connection, token: token, session: session, columns: 132, rows: 40)
        second.onOutput = { again.append($0) }
        try await second.connect(columns: 132, rows: 40)
        XCTAssertTrue(second.attached)
        let back = Task { await second.run() }
        try await waitFor({ again.text.contains("marker-42") }, "the backlog: \(again.text)")
        second.send(Array("stty size\r".utf8))
        try await waitFor({ again.text.contains("40 132") }, "the new size: \(again.text)")
        second.send(Array("exit\r".utf8))
        let reason = await back.value
        XCTAssertEqual(reason, .remoteClosed("exit 0"))
    }

    func waitFor(_ condition: @escaping () -> Bool, _ what: @escaping @autoclosure () -> String, seconds: Double = 20) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { XCTFail("timed out waiting for " + what()); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

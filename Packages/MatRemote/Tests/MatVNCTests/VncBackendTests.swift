import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

/// A host that keeps what a backend tells it.
final class RecordingHost: ScreenHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [BackendEvent] = []
    private var _requests: [CredentialRequest] = []
    private var _certificates: [CertificateInfo] = []

    var answer: Credentials?
    var decision: TrustDecision = .reject
    var printsLog = false

    var events: [BackendEvent] { lock.withLock { _events } }
    var requests: [CredentialRequest] { lock.withLock { _requests } }
    var certificates: [CertificateInfo] { lock.withLock { _certificates } }

    var sizes: [PixelSize] {
        events.compactMap { if case let .resized(size) = $0 { return size } else { return nil } }
    }

    var texts: [String] {
        events.compactMap { if case let .clipboardText(text) = $0 { return text } else { return nil } }
    }

    var lastCapabilities: BackendCapabilities? {
        events.compactMap { if case let .capabilities(capabilities) = $0 { return capabilities } else { return nil } }.last
    }

    func credentials(_ request: CredentialRequest) async -> Credentials? {
        lock.withLock { _requests.append(request) }
        return answer
    }

    func trust(_ certificate: CertificateInfo) async -> TrustDecision {
        lock.withLock { _certificates.append(certificate) }
        return decision
    }

    func event(_ event: BackendEvent) {
        if printsLog, case let .log(line) = event { print(line) }
        lock.withLock { _events.append(event) }
    }

    func until(_ what: String, seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line,
               _ condition: (RecordingHost) -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition(self) {
            if ContinuousClock.now > deadline {
                XCTFail("Waited \(seconds) seconds in vain for: \(what).", file: file, line: line)
                throw TimedOut(what: what)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

// Matgate Mat.Remote/VncBackend.cs has no unit tests of its own; these check what the port does with the session contract: the input of the
// browser's screen.input as RFB messages, Ctrl+Alt+Del, paste, the size that follows the viewer, the password asked of the host.
final class VncBackendTests: XCTestCase {
    func testInputGoesToTheServerAsTheProtocolWantsIt() async throws {
        let received = Box<[String]>([])
        let server = ScriptedServer { side in
            _ = try await side.greet()
            equal(try await side.offer(2), 2)
            isTrue(try await side.challenge("kennwort"))
            try await side.result(0)
            try await side.initialise(64, 48)
            _ = try await side.readSetup(64, 48)

            // Its layout: the server can change its size.
            try await side.update(1, Packet().rectangle(0, 0, 64, 48, -308).u8(1).zeros(3).u32(7).u16(0).u16(0).u16(64).u16(48).u32(0))

            // Everything up to SetDesktopSize, without the requests for updates.
            while true {
                let message = try await side.readMessage()
                if message.type == 3 { continue }
                received.update { $0.append(message.hex) }
                if message.type == 251 { break }
            }
            try await side.update(1, Packet().rectangle(1, 0, 100, 70, -308).u8(1).zeros(3).u32(7).u16(0).u16(0).u16(100).u16(70).u32(0))
            await side.drain()
        }

        let host = RecordingHost()
        let backend = VncBackend(target: .init(host: "127.0.0.1", port: server.port, password: "kennwort"), connector: server.connector)
        try await within { try await backend.connect(host: host) }
        XCTAssertEqual(host.sizes, [PixelSize(width: 64, height: 48)])
        XCTAssertEqual(host.requests, [])
        let running = Task { await backend.run() }
        try await host.until("the server's layout") { $0.lastCapabilities?.contains(.canResize) == true }

        backend.send(.move(x: 10, y: 20))
        backend.send(.button(.left, down: true))
        backend.send(.button(.left, down: false))
        backend.send(.button(.right, down: true))
        backend.send(.button(.right, down: false))
        // Half a notch twice is one notch up; a big turn down is ten clicks at most; to the right is button 7.
        backend.send(.wheel(dy: 60, dx: 0))
        backend.send(.wheel(dy: 60, dx: 0))
        backend.send(.wheel(dy: -2400, dx: 0))
        backend.send(.wheel(dy: 0, dx: 120))
        // AltGr: the Ctrl held for it is let go before the character.
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: true))
        backend.send(.key(scancode: 0x10, extended: false, keysym: 0x40, down: true, altGr: true))
        backend.send(.key(scancode: 0, extended: false, keysym: 0, down: true)) // no keysym: nothing
        // One keysym per Unicode scalar – an emoji is one key, not two halves.
        backend.send(.text("a€😀"))
        // Everything held is let go.
        backend.send(.releaseAll)
        backend.secureAttention()
        backend.setClipboard("hi\r\nthere", paste: true)
        backend.resize(to: PixelSize(width: 100, height: 70))

        try await host.until("the new size") { $0.sizes.last == PixelSize(width: 100, height: 70) }
        let expected: [String] = [
            "0500000A0014",
            "0501000A0014", "0500000A0014",
            "0504000A0014", "0500000A0014",
            "0508000A0014", "0500000A0014",
        ] + Array([[String]](repeating: ["0510000A0014", "0500000A0014"], count: 10).joined()) + [
            "0540000A0014", "0500000A0014",
            "040100000000FFE3",
            "040000000000FFE3",
            "0401000000000040",
            "0401000000000061", "0400000000000061",
            "04010000010020AC", "04000000010020AC",
            "040100000101F600", "040000000101F600",
            "0400000000000040",
            "0500000A0014",
            "040100000000FFE3", "040100000000FFE9",
            "040100000000FFFF", "040000000000FFFF",
            "040000000000FFE9", "040000000000FFE3",
            hex(Packet().u8(6).zeros(3).u32(8).text("hi\nthere").bytes),
            "040100000000FFE3",
            "0401000000000076", "0400000000000076",
            "040000000000FFE3",
            hex(Packet().u8(251).u8(0).u16(100).u16(70).u8(1).u8(0).u32(7).u16(0).u16(0).u16(100).u16(70).u32(0).bytes),
        ]
        XCTAssertEqual(received.value, expected)

        backend.close()
        let reason = try await within { await running.value }
        XCTAssertEqual(reason, .userClosed)
        await server.finish()
    }

    func testAPasswordTheTargetDoesNotCarryIsAskedOfTheHostAndARefusedOneAgain() async throws {
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            _ = try await side.offer(2)
            if try await side.challenge("richtig") {
                try await side.result(0)
                try await side.initialise(32, 16)
                _ = try await side.readSetup(32, 16)
                try await side.send(Packet().u8(3).zeros(3).u32(5).text("hallo"))
                await side.drain()
            } else {
                try await side.result(1, "Authentication failed")
            }
        })

        let host = RecordingHost()
        host.answer = Credentials(userName: "", password: "falsch")
        let backend = VncBackend(target: .init(host: "127.0.0.1", port: server.port, userName: "anna"), connector: server.connector)
        let refused = await failure { try await backend.connect(host: host) } as? ScreenError
        XCTAssertEqual(refused?.kind, .logonFailure)
        XCTAssertEqual(host.requests.map(\.failed), [false, true, true])
        XCTAssertEqual(host.requests.first?.need, [.password])
        XCTAssertEqual(host.requests.first?.userName, "anna")

        let again = RecordingHost()
        again.answer = Credentials(userName: "", password: "richtig")
        let second = VncBackend(target: .init(host: "127.0.0.1", port: server.port), connector: server.connector)
        try await within { try await second.connect(host: again) }
        let running = Task { await second.run() }
        try await again.until("the text from the server") { $0.texts == ["hallo"] }
        second.close()
        let reason = try await within { await running.value }
        XCTAssertEqual(reason, .userClosed)
    }

    func testTheServerHangingUpEndsTheSessionSoThatItMayBeOpenedAgain() async throws {
        let server = ScriptedServer { side in _ = try await side.accept(32, 16) }
        let host = RecordingHost()
        let backend = VncBackend(target: .init(host: "127.0.0.1", port: server.port), connector: server.connector)
        try await within { try await backend.connect(host: host) }
        let reason = try await within { await backend.run() }
        XCTAssertEqual(reason, .remoteClosed(nil))
        XCTAssertTrue(reason.mayReconnect)
        await server.finish()
    }

    // The backend keeps its client and the client its handler: a session that has ended must not keep the two (and the picture) for ever.
    func testABackendWhoseSessionEndedIsFreed() async throws {
        final class Weak: @unchecked Sendable { weak var backend: VncBackend?; weak var framebuffer: Framebuffer? }
        let server = ScriptedServer { side in _ = try await side.accept(32, 16) }
        let host = RecordingHost()
        let gone = Weak()
        do {
            let backend = VncBackend(target: .init(host: "127.0.0.1", port: server.port), connector: server.connector)
            gone.backend = backend
            gone.framebuffer = backend.framebuffer
            try await within { try await backend.connect(host: host) }
            let reason = try await within { await backend.run() }
            XCTAssertEqual(reason, .remoteClosed(nil))
        }
        // The read loop's thread and the writer let go a moment after the end.
        let deadline = ContinuousClock.now + .seconds(5)
        while gone.backend != nil || gone.framebuffer != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(gone.backend, "the backend was not freed")
        XCTAssertNil(gone.framebuffer, "the framebuffer was not freed")
        await server.finish()
    }

    func testACertificateIsDecidedByTheHost() async throws {
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            _ = try await side.offer(19)
            try await ClientHandshakeTests.veNCryptList(side, 260)
            if connection == 0 {
                _ = await side.closed()
                return
            }
            _ = try await side.read(4)
            try await side.send([1])
            _ = try await side.tlsStarted()
        })

        let host = RecordingHost()
        host.decision = .reject
        let backend = VncBackend(target: .init(host: "127.0.0.1", port: server.port), connector: server.connector)
        let error = await failure { try await backend.connect(host: host) } as? ScreenError
        XCTAssertEqual(error?.kind, .certificate)
        XCTAssertEqual(host.certificates.map(\.subject), ["CN=some.other.name"])
        await server.finish()
    }
}

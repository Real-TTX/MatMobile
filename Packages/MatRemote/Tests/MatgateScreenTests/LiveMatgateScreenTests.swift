import Foundation
import XCTest
@testable import MatgateScreen
import MatRemoteCore

/// Against the throwaway Matgate (docs/MATGATE.md): MATGATE_LIVE_SERVER=http://10.10.238.204:14850, MATGATE_LIVE_TOKEN = a device token
/// (`node scripts/matgate-test-token.mjs --seed`, kept in a scratchpad), MATGATE_LIVE_CONNECTION = the id of "Test RDP" (xrdp of the test
/// desktop with the password stored in Matgate). Skipped without them.
final class LiveMatgateScreenTests: XCTestCase {
    struct Live {
        let server: URL
        let token: String
        let connection: String
    }

    func live() throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["MATGATE_LIVE_SERVER"].flatMap(URL.init(string:)),
              let token = environment["MATGATE_LIVE_TOKEN"], !token.isEmpty,
              let connection = environment["MATGATE_LIVE_CONNECTION"], !connection.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_SERVER, MATGATE_LIVE_TOKEN and MATGATE_LIVE_CONNECTION not set")
        }
        return Live(server: server, token: token, connection: connection)
    }

    func waitUntil(_ what: String, timeout: TimeInterval, state: @escaping () -> String = { "" }, _ condition: @escaping () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("timed out waiting for \(what) \(state())")
        throw XCTSkip("timed out waiting for \(what)")
    }

    func state(_ backend: MatgateScreenBackend, _ host: RecordingHost) -> String {
        let events = host.events.map { event -> String in
            if case .cursor(let image) = event { return "cursor(\(image.map { "\($0.width)x\($0.height)" } ?? "default"))" }
            if case .audio = event { return "audio" }
            return "\(event)"
        }
        return "(size \(backend.framebuffer.size), \(backend.framebuffer.frames) frames, variety \(backend.framebuffer.varietyShare()), "
            + "\(backend.bytesReceived) bytes; events \(events.suffix(12)))"
    }

    /// The pixels that differ between two snapshots of the same size.
    func changedPixels(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return max(a.count, b.count) / 4 }
        var changed = 0
        var index = 0
        while index + 2 < a.count {
            if a[index] != b[index] || a[index + 1] != b[index + 1] || a[index + 2] != b[index + 2] { changed += 1 }
            index += 4
        }
        return changed
    }

    func testASessionOnMatgateShowsTheDesktopTakesInputAndResizes() async throws {
        let live = try live()
        let host = RecordingHost(answer: nil)
        let backend = MatgateScreenBackend(server: live.server, connection: live.connection, token: live.token, quality: .auto,
                                           fit: PixelSize(width: 1024, height: 768))
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }
        XCTAssertFalse(backend.watchOnly)
        XCTAssertTrue(host.asked.isEmpty, "Matgate has the login of Test RDP")
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 1024, height: 768))

        // The picture: tiles come (each acknowledged, or Matgate would stop after three), and it is not one colour.
        try await waitUntil("a picture", timeout: 30, state: { self.state(backend, host) }) {
            backend.framebuffer.frames > 1 && backend.framebuffer.varietyShare() > 0.02
        }
        print("live: picture \(state(backend, host))")

        // Input goes through: the pointer moved over the desktop and text typed change the picture (xrdp draws its own pointer
        // into the picture or the desktop answers; either way something changes).
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let before = backend.framebuffer.snapshot().bytes
        let framesBefore = backend.framebuffer.frames
        for step in 0..<20 {
            backend.send(.move(x: 200 + step * 20, y: 300 + step * 10))
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        backend.send(.button(.left, down: true))
        backend.send(.button(.left, down: false))
        backend.send(.text("matgate ios live"))
        backend.send(.key(scancode: 0x1C, extended: false, keysym: 0xFF0D, down: true))
        backend.send(.key(scancode: 0x1C, extended: false, keysym: 0xFF0D, down: false))
        try await waitUntil("the picture to answer the input", timeout: 15) {
            backend.framebuffer.frames > framesBefore && self.changedPixels(before, backend.framebuffer.snapshot().bytes) > 20
        }
        print("live: input changed \(changedPixels(before, backend.framebuffer.snapshot().bytes)) pixels")

        // screen.config: Matgate resizes the remote desktop and says so with screen.monitor (and a key tile of the new size).
        backend.resize(to: PixelSize(width: 900, height: 700))
        _ = try await host.waitFor("screen.monitor of 900x700", timeout: 20) { $0 == .resized(PixelSize(width: 900, height: 700)) }
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 900, height: 700))
        try await waitUntil("a picture of the new size", timeout: 15) { backend.framebuffer.varietyShare() > 0.02 }

        // Stats come about once a second.
        _ = try await host.waitFor("screen.stats", timeout: 5) { if case .stats = $0 { return true } else { return false } }

        backend.close()
        let reason = await running.value
        XCTAssertEqual(reason, .userClosed)
    }

    /// MATGATE_LIVE_CONNECTION_ASK = the id of "Test RDP ohne Passwort": Matgate asks for the password (screen.auth), the host's answer goes to
    /// Matgate, which signs in with it; a wrong one is asked again with failed.
    func testMatgateAsksForTheLoginItDoesNotHave() async throws {
        let live = try live()
        guard let connection = ProcessInfo.processInfo.environment["MATGATE_LIVE_CONNECTION_ASK"], !connection.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_CONNECTION_ASK not set")
        }
        let host = RecordingHost(answer: Credentials(userName: "demo", password: "demo-only-pw"))
        let backend = MatgateScreenBackend(server: live.server, connection: connection, token: live.token, fit: PixelSize(width: 800, height: 600))
        try await backend.connect(host: host)
        defer { backend.close() }
        XCTAssertEqual(host.asked.first?.need.contains(.password), true, "\(host.asked)")
        XCTAssertEqual(host.asked.first?.userName, "demo")
        try await waitUntil("a picture", timeout: 30, state: { self.state(backend, host) }) {
            backend.framebuffer.frames > 1 && backend.framebuffer.varietyShare() > 0.02
        }
        print("live: asked \(host.asked.count)x, picture \(state(backend, host))")
    }

    func testAWrongTokenIsSignedOutAndAnUnknownConnectionIsNotFound() async throws {
        let live = try live()
        let wrong = MatgateScreenBackend(server: live.server, connection: live.connection, token: "mgd_not-a-token", fit: PixelSize(width: 800, height: 600))
        do {
            try await wrong.connect(host: RecordingHost())
            XCTFail("connected with a wrong token")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .signedOut, error.message)
        }

        let gone = MatgateScreenBackend(server: live.server, connection: "00000000-0000-4000-8000-000000000000", token: live.token,
                                        fit: PixelSize(width: 800, height: 600))
        do {
            try await gone.connect(host: RecordingHost())
            XCTFail("connected to a connection that is not there")
        } catch let error as ScreenError {
            XCTAssertEqual(error, WebSocketChannel.statusError(404))
        }
    }
}

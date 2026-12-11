import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

// Against the throwaway TigerVNC of Matgate's test desktop (docs/MATGATE.md; Matgate tests/desktop: openbox and one xterm with xclip at
// +20+20 on 1024 x 768, VNC password "demo-pw1"): MATGATE_LIVE_VNC=host:port, MATGATE_LIVE_VNC_PASSWORD (default demo-pw1). Skipped without.
// What the test does on the desktop it checks through the desktop itself, as Matgate's ServerTests: a command typed into the xterm puts its
// result on the clipboard, and the clipboard comes back through VNC.
final class LiveVncTests: XCTestCase {
    private func target() throws -> VncBackend.Target {
        guard let live = ProcessInfo.processInfo.environment["MATGATE_LIVE_VNC"], !live.isEmpty else {
            throw XCTSkip("MATGATE_LIVE_VNC is not set: there is no VNC server to test against.")
        }
        let parts = live.split(separator: ":")
        let password = ProcessInfo.processInfo.environment["MATGATE_LIVE_VNC_PASSWORD"] ?? "demo-pw1"
        return VncBackend.Target(host: String(parts[0]), port: parts.count > 1 ? Int(parts[1]) ?? 5900 : 5900, password: password)
    }

    private static let returnKey = RemoteInput.key(scancode: 0x1C, extended: false, keysym: 0xFF0D, down: true)
    private static let returnUp = RemoteInput.key(scancode: 0x1C, extended: false, keysym: 0xFF0D, down: false)

    func testASessionWithPictureKeysPointerSizeAndClipboard() async throws {
        let target = try target()
        let host = RecordingHost()
        host.printsLog = true
        let backend = VncBackend(target: target, connectTimeout: .seconds(30))
        try await within(.seconds(60)) { try await backend.connect(host: host) }
        let running = Task { await backend.run() }
        let original = backend.framebuffer.size
        print("LIVE: connected, \(original)")

        // A picture that is not one colour, within 10 seconds.
        let started = ContinuousClock.now
        while backend.framebuffer.varietyShare() < 0.01 {
            XCTAssertLessThan(ContinuousClock.now - started, .seconds(10), "no picture within 10 s")
            if ContinuousClock.now - started > .seconds(10) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        print("LIVE: picture after \(ContinuousClock.now - started), variety \(backend.framebuffer.varietyShare()), frames \(backend.framebuffer.frames)")

        let token = String(UUID().uuidString.prefix(8)).lowercased()

        // The pointer gives the xterm the keyboard, Ctrl+C an empty command line; then a command typed – its output comes back as the
        // server's clipboard: keys, pointer and the cut text from the server.
        try await terminal(backend)
        try await run(backend, "printf matgate-\(token) | xclip -quiet -selection clipboard &")
        try await host.until("the output of printf on the clipboard", seconds: 30) { $0.texts.contains("matgate-\(token)") }
        print("LIVE: text from the server arrived")

        // From MatGate to the server: UTF-8, two lines – changed there and sent back.
        let text = "Grüße von MatGate – \(token)\nzweite Zeile"
        backend.setClipboard(text, paste: false)
        try await Task.sleep(for: .milliseconds(300))
        try await run(backend, "xclip -o -selection clipboard | tr a-z A-Z | xclip -quiet -selection clipboard &")
        let upper = String(text.map { $0.isASCII && $0.isLowercase ? Character($0.uppercased()) : $0 })
        try await host.until("the clipboard changed on the server", seconds: 30) { $0.texts.contains(upper) }
        print("LIVE: text to the server arrived and came back")

        // SetDesktopSize: 1280 x 800, acknowledged by the server; then back.
        XCTAssertTrue(backend.capabilities.contains(.canResize))
        backend.resize(to: PixelSize(width: 1280, height: 800))
        try await host.until("the desktop at 1280 x 800", seconds: 30) { $0.sizes.last == PixelSize(width: 1280, height: 800) }
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 1280, height: 800))
        print("LIVE: resized to 1280x800")
        backend.resize(to: original)
        try await host.until("the desktop back at \(original)", seconds: 30) { $0.sizes.last == original }

        // Leaves the desktop as it was found: the clipboard empty (which ends the xclip that held it), the terminal clear.
        backend.setClipboard("", paste: false)
        try await Task.sleep(for: .milliseconds(300))
        try await run(backend, "clear")
        try await Task.sleep(for: .milliseconds(300))

        backend.close()
        let reason = try await within { await running.value }
        XCTAssertEqual(reason, .userClosed)
        print("LIVE: \(backend.bytesReceived) bytes received")
    }

    func testAWrongPasswordIsRefused() async throws {
        var target = try target()
        target.password = "wrong-pw"
        let host = RecordingHost()
        let backend = VncBackend(target: target, connectTimeout: .seconds(30))
        let error = await failure { try await backend.connect(host: host) } as? ScreenError
        XCTAssertEqual(error?.kind, .logonFailure)
        XCTAssertEqual(error?.message, "The password was refused.")

        // The host was asked for another one and had none.
        XCTAssertEqual(host.requests.map(\.failed), [true])
    }

    private func terminal(_ backend: VncBackend) async throws {
        backend.send(.move(x: 300, y: 300))
        backend.send(.button(.left, down: true))
        backend.send(.button(.left, down: false))
        try await Task.sleep(for: .milliseconds(100))
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: true))
        backend.send(.key(scancode: 0x2E, extended: false, keysym: 0x63, down: true))
        backend.send(.key(scancode: 0x2E, extended: false, keysym: 0x63, down: false))
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: false))
        try await Task.sleep(for: .milliseconds(200))
    }

    private func run(_ backend: VncBackend, _ command: String) async throws {
        backend.send(.text(command))
        backend.send(Self.returnKey)
        backend.send(Self.returnUp)
        try await Task.sleep(for: .milliseconds(150))
    }
}

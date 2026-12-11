import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import MatRDP
import MatRemoteCore

/// The RDP backend against the throwaway targets (docs/MATGATE.md section 11, step 4): MATGATE_LIVE_RDP_TLS=host:port – xrdp (TLS, no NLA);
/// MATGATE_LIVE_RDP_NLA=host:port – FreeRDP's shadow server with NLA (it shows the TigerVNC desktop, 1024 × 768). The account: demo / demo-only-pw
/// (MATGATE_LIVE_RDP_USER / MATGATE_LIVE_RDP_PASSWORD). Each desktop has an xterm at 20,20 under openbox. Skipped without the variables.
final class LiveRdpTests: XCTestCase {
    static func target(_ name: String) throws -> (host: String, port: Int) {
        guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { throw XCTSkip("\(name) not set") }
        let parts = value.split(separator: ":")
        return (String(parts[0]), parts.count > 1 ? Int(parts[1]) ?? 3389 : 3389)
    }

    static var user: String { ProcessInfo.processInfo.environment["MATGATE_LIVE_RDP_USER"] ?? "demo" }
    static var password: String { ProcessInfo.processInfo.environment["MATGATE_LIVE_RDP_PASSWORD"] ?? "demo-only-pw" }

    /// A host as the session view is one: it trusts (or refuses) the certificate, answers the sign-in from a list, and keeps every event.
    final class Host: ScreenHost, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Credentials?]
        private let decision: TrustDecision
        private var _requests: [CredentialRequest] = []
        private var _certificates: [CertificateInfo] = []
        private var _events: [BackendEvent] = []

        init(trust decision: TrustDecision = .trustOnce, answers: [Credentials?] = []) {
            self.decision = decision
            self.answers = answers
        }

        var requests: [CredentialRequest] { lock.withLock { _requests } }
        var certificates: [CertificateInfo] { lock.withLock { _certificates } }
        var events: [BackendEvent] { lock.withLock { _events } }

        func credentials(_ request: CredentialRequest) async -> Credentials? {
            lock.withLock {
                _requests.append(request)
                return answers.isEmpty ? nil : answers.removeFirst()
            }
        }

        func trust(_ certificate: CertificateInfo) async -> TrustDecision {
            lock.withLock { _certificates.append(certificate) }
            return decision
        }

        func event(_ event: BackendEvent) {
            if case let .log(line) = event, ProcessInfo.processInfo.environment["MATGATE_LIVE_RDP_LOG"] == "1" {
                print("rdp log: \(line)")
            }
            lock.withLock { _events.append(event) }
        }

        func count(where predicate: (BackendEvent) -> Bool) -> Int { events.filter(predicate).count }
    }

    static func backend(_ host: String, _ port: Int, size: PixelSize = PixelSize(width: 1280, height: 800), password: String? = nil) -> RdpBackend {
        RdpBackend(target: RdpBackend.Target(host: host, port: port, userName: user, password: password ?? Self.password,
                                             keyboardLayout: 0x407, ignoreCertificate: false),
                   initialSize: size)
    }

    /// Waits up to `seconds` for `condition`; true when it held.
    static func wait(_ seconds: Double, _ condition: @escaping () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    /// Waits up to `seconds` until the picture stayed the same for 1.5 s; true when it did.
    static func settle(_ framebuffer: Framebuffer, seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        var last = framebuffer.snapshot().bytes
        var sameSince = Date()
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(250))
            let now = framebuffer.snapshot().bytes
            if now != last {
                last = now
                sameSince = Date()
            } else if Date().timeIntervalSince(sameSince) >= 1.5 {
                return true
            }
        }
        return false
    }

    /// The share of pixels that differ between two pictures of the same size (every 3rd pixel).
    static func changed(_ before: [UInt8], _ after: [UInt8]) -> Double {
        guard before.count == after.count, !before.isEmpty else { return 1 }
        var differing = 0, total = 0
        var index = 0
        while index + 3 < before.count {
            total += 1
            if before[index] != after[index] || before[index + 1] != after[index + 1] || before[index + 2] != after[index + 2] { differing += 1 }
            index += 12
        }
        return Double(differing) / Double(total)
    }

    /// MATGATE_LIVE_RDP_SHOTS=<folder on the Mac>: the picture as a PNG there (to look at what the test saw).
    static func shot(_ framebuffer: Framebuffer, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["MATGATE_LIVE_RDP_SHOTS"], !folder.isEmpty else { return }
        let (size, bytes) = framebuffer.snapshot()
        guard !size.isEmpty, let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    /// A shape of the pointer (or that it is hidden): what the server says when the pointer moved over something else.
    static func isPointerShape(_ event: BackendEvent) -> Bool {
        switch event {
        case .cursor, .cursorHidden: return true
        default: return false
        }
    }

    static func tap(_ backend: RdpBackend, _ scancode: UInt16, extended: Bool = false) {
        backend.send(.key(scancode: scancode, extended: extended, keysym: 0, down: true))
        backend.send(.key(scancode: scancode, extended: extended, keysym: 0, down: false))
    }

    static func click(_ backend: RdpBackend, _ x: Int, _ y: Int, _ button: MouseButton = .left) {
        backend.send(.move(x: x, y: y))
        backend.send(.button(button, down: true))
        backend.send(.button(button, down: false))
    }

    /// Connects, shows a picture within 15 s, takes keys, pointer moves and clicks, and ends with `close` as `.userClosed`.
    func session(_ variable: String) async throws {
        let (address, port) = try Self.target(variable)
        let host = Host()
        let backend = Self.backend(address, port)
        let started = Date()
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }

        XCTAssertEqual(host.certificates.count, 1, "the host decides on the certificate once")
        let size = backend.framebuffer.size
        print("rdp \(variable): connected in \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(size), \(backend.colorDepth) bits")
        XCTAssertTrue(host.events.contains { if case .resized = $0 { return true } else { return false } }, "the viewer heard the size")

        let picture = await Self.wait(15) { backend.framebuffer.varietyShare() > 0.05 }
        XCTAssertTrue(picture, "a picture within 15 s (variety \(backend.framebuffer.varietyShare()))")
        print("rdp \(variable): a picture after \(String(format: "%.2f", Date().timeIntervalSince(started))) s, variety "
              + String(format: "%.3f", backend.framebuffer.varietyShare()))
        try await Task.sleep(for: .seconds(1))

        // The pointer: from the bare desktop into the xterm and back – the shape changes (openbox's arrow, xterm's I-beam), which only the
        // server can tell.
        Self.shot(backend.framebuffer, "\(variable)-1-picture")
        // (The size now: the shadow server first takes the size asked for, then brings its own.)
        let now = backend.framebuffer.size
        let empty = (now.width - 40, now.height - 60)  // right of and below the xterm (20,20, about 905 x 570)
        let cursorsBefore = host.count(where: Self.isPointerShape)
        // (A Debug build decodes the shadow server's full-screen pictures slowly, and that server takes input only as fast as its pictures
        // leave: the waits are long enough for that; a Release build sees each of these within a second.)
        var shapes = false
        for _ in 0..<12 where !shapes {
            backend.send(.move(x: empty.0, y: empty.1))
            try await Task.sleep(for: .milliseconds(400))
            backend.send(.move(x: 200, y: 150))
            shapes = await Self.wait(0.8) { host.count(where: Self.isPointerShape) > cursorsBefore }
        }
        let cursors = host.count(where: Self.isPointerShape) - cursorsBefore
        print("rdp \(variable): \(cursors) pointer shapes while moving")
        XCTAssertGreaterThan(cursors, 0, "moving the pointer between desktop and xterm changes its shape")

        // A click: the right button on the bare desktop opens openbox's menu – the picture changes there.
        var before = backend.framebuffer.snapshot().bytes
        Self.click(backend, empty.0, empty.1, .right)
        let menu = await Self.wait(20) { Self.changed(before, backend.framebuffer.snapshot().bytes) > 0.001 }
        Self.shot(backend.framebuffer, "\(variable)-2-menu")
        XCTAssertTrue(menu, "a right click on the desktop opens the menu")
        Self.tap(backend, 0x01)  // Esc closes it
        try await Task.sleep(for: .milliseconds(500))

        // Keys: a click into the xterm, then "echo hi" and Enter – the terminal shows it.
        // (Twice: a menu still open takes the first click.)
        Self.click(backend, 200, 150)
        try await Task.sleep(for: .milliseconds(500))
        Self.click(backend, 200, 150)
        // The picture first has to settle – the menu going away (a Debug build is seconds behind the shadow server) is a change too, and
        // would pass for the typing below.
        let settled = await Self.settle(backend.framebuffer, seconds: 25)
        XCTAssertTrue(settled, "the picture settles after the menu closed")
        before = backend.framebuffer.snapshot().bytes
        for scancode: UInt16 in [0x12, 0x2E, 0x23, 0x18, 0x39, 0x23, 0x17, 0x1C] {
            Self.tap(backend, scancode)
        }
        let typed = await Self.wait(20) { Self.changed(before, backend.framebuffer.snapshot().bytes) > 0.0005 }
        _ = await Self.settle(backend.framebuffer, seconds: 10)
        Self.shot(backend.framebuffer, "\(variable)-3-typed")
        XCTAssertTrue(typed, "keys typed into the xterm change the picture")

        // Text (Unicode events) and a release of everything held do not break the session.
        backend.send(.text("ok"))
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: true))
        backend.send(.releaseAll)
        Self.tap(backend, 0x1C)
        try await Task.sleep(for: .milliseconds(500))

        print("rdp \(variable): \(backend.bytesReceived) bytes, \(backend.framebuffer.frames) frames")
        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }

    /// The value of `body`, or nil after `seconds`.
    /// (Not a task group: that waits for every child before it returns – a `run` that never ended would hang the test instead of failing it.)
    static func within<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async -> T) async -> T? {
        let first = LiveRdpFirst()
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            Task {
                let value = await body()
                if first.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if first.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    func testTheTLSServerShowsItsDesktopAndTakesInput() async throws {
        try await session("MATGATE_LIVE_RDP_TLS")
    }

    func testTheNLAServerShowsItsDesktopAndTakesInput() async throws {
        try await session("MATGATE_LIVE_RDP_NLA")
    }

    /// DisplayControl: once the channel is open the backend can resize; the server comes back in the size asked for.
    func testTheDesktopFollowsTheViewersSize() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let host = Host()
        let backend = Self.backend(address, port)
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }

        let canResize = await Self.wait(15) { backend.capabilities.contains(.canResize) }
        if !canResize {
            // The C#: without DisplayControl a resize is not asked for at all – the desktop stays as it is.
            backend.resize(to: PixelSize(width: 1024, height: 768))
            try await Task.sleep(for: .seconds(3))
            XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 1280, height: 800))
            print("rdp resize: the server opened no DisplayControl channel")
        } else {
            let told = await Self.wait(2) { host.events.contains(.capabilities(backend.capabilities)) }
            XCTAssertTrue(told, "the viewer heard that the desktop can be resized")
            let started = Date()
            backend.resize(to: PixelSize(width: 1024, height: 768))
            let resized = await Self.wait(15) { host.events.contains(.resized(PixelSize(width: 1024, height: 768))) }
            XCTAssertTrue(resized, "BackendEvent.resized(1024x768)")
            XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 1024, height: 768))
            print("rdp resize: 1024x768 after \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            let picture = await Self.wait(10) { backend.framebuffer.varietyShare() > 0.05 }
            XCTAssertTrue(picture, "a picture in the new size")

            // And back, so the next test finds the session as it was.
            backend.resize(to: PixelSize(width: 1280, height: 800))
            _ = await Self.wait(15) { backend.framebuffer.size == PixelSize(width: 1280, height: 800) }
        }

        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }

    /// cliprdr, both ways: text put on the remote clipboard is read there by xclip, turned round and copied again – it comes back as
    /// BackendEvent.clipboardText.
    func testTheClipboardGoesBothWays() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let host = Host()
        let backend = Self.backend(address, port)
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }
        _ = await Self.wait(15) { backend.framebuffer.varietyShare() > 0.05 }
        try await Task.sleep(for: .seconds(2))

        let text = "matgate-\(Int.random(in: 100_000...999_999))"
        backend.setClipboard(text, paste: false)
        try await Task.sleep(for: .seconds(1))
        Self.click(backend, 200, 150)
        try await Task.sleep(for: .milliseconds(300))
        backend.send(.text("xclip -o -selection clipboard -t UTF8_STRING | rev | xclip -selection clipboard"))
        Self.tap(backend, 0x1C)
        let reversed = String(text.reversed())
        let back = await Self.wait(15) { host.events.contains(.clipboardText(reversed)) }
        Self.shot(backend.framebuffer, "clipboard")
        XCTAssertTrue(back, "the text came back turned round (events: \(host.events.filter { if case .clipboardText = $0 { return true } else { return false } }))")
        XCTAssertFalse(host.events.contains(.status("clipfailed", message: nil)))

        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }

    /// Quality "fast": 16 bits a pixel asked for and settled on, and a picture in them. (On the NLA server: xrdp would start a second session
    /// for another colour depth.)
    func testTheFastestResponseGetsSixteenBits() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_NLA")
        let host = Host()
        let backend = RdpBackend(target: RdpBackend.Target(host: address, port: port, userName: Self.user, password: Self.password,
                                                           quality: .fast, ignoreCertificate: true),
                                 initialSize: PixelSize(width: 1024, height: 768))
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }
        XCTAssertEqual(host.certificates.count, 0, "ignoreCertificate asks nobody")
        let picture = await Self.wait(15) { backend.framebuffer.varietyShare() > 0.05 }
        Self.shot(backend.framebuffer, "fast-16-bits")
        XCTAssertTrue(picture)
        print("rdp fast: \(backend.colorDepth) bits, \(backend.bytesReceived) bytes")
        XCTAssertEqual(backend.colorDepth, 16)

        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }

    /// A wrong password on the NLA server: a logon failure, the host is asked again with `failed`, and the right one gets in.
    func testAWrongPasswordAsksAgainAndTheRightOneWorks() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_NLA")
        let host = Host(answers: [Credentials(userName: Self.user, password: Self.password)])
        let backend = Self.backend(address, port, size: PixelSize(width: 1024, height: 768), password: "not-the-password")
        try await backend.connect(host: host)
        let running = Task { await backend.run() }

        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.requests.first?.failed, true)
        XCTAssertEqual(host.requests.first?.userName, Self.user)
        XCTAssertEqual(host.certificates.count, 1, "the certificate trusted once is not asked about again for the second connection")
        let picture = await Self.wait(15) { backend.framebuffer.varietyShare() > 0.05 }
        XCTAssertTrue(picture)

        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }

    /// Without an answer to the second question the login ends as cancelled; a wrong password that the host keeps giving ends after the C#'s
    /// three tries as a logon failure.
    func testAPasswordRefusedEveryTimeEndsAsALogonFailure() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_NLA")
        let wrong = Credentials(userName: Self.user, password: "still-not-it")
        let host = Host(answers: [wrong, wrong, wrong])
        let backend = Self.backend(address, port, size: PixelSize(width: 1024, height: 768), password: "not-the-password")
        do {
            try await backend.connect(host: host)
            XCTFail("a refused password must not connect")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .logonFailure, error.message)
        }
        XCTAssertEqual(host.requests.count, 3)
        XCTAssertEqual(host.requests.map(\.failed), [true, true, true])
    }

    /// A certificate the person refuses: no connection, ScreenError(.certificate).
    func testARefusedCertificateIsACertificateError() async throws {
        let variables = ["MATGATE_LIVE_RDP_TLS", "MATGATE_LIVE_RDP_NLA"].filter { ProcessInfo.processInfo.environment[$0]?.isEmpty == false }
        if variables.isEmpty { throw XCTSkip("MATGATE_LIVE_RDP_TLS and MATGATE_LIVE_RDP_NLA not set") }
        for variable in variables {
            guard let (address, port) = try? Self.target(variable) else { continue }
            let host = Host(trust: .reject)
            let backend = Self.backend(address, port)
            do {
                try await backend.connect(host: host)
                XCTFail("\(variable): a refused certificate must not connect")
                backend.close()
            } catch let error as ScreenError {
                XCTAssertEqual(error.kind, .certificate, "\(variable): \(error.message)")
            }
            XCTAssertEqual(host.certificates.count, 1)
            XCTAssertTrue(host.requests.isEmpty)
        }
    }

    /// How fast the picture comes: 10 s of an xterm printing "y" as fast as it can (`yes`), frames a second and bytes.
    func testSpeedOfAMovingPicture() async throws {
        let (address, port) = try Self.target("MATGATE_LIVE_RDP_TLS")
        let host = Host()
        let backend = Self.backend(address, port)
        try await backend.connect(host: host)
        let running = Task { await backend.run() }
        defer { backend.close() }
        _ = await Self.wait(15) { backend.framebuffer.varietyShare() > 0.05 }
        try await Task.sleep(for: .seconds(1))

        Self.click(backend, 200, 150)
        try await Task.sleep(for: .milliseconds(300))
        // "yes" and Enter.
        for scancode: UInt16 in [0x2C, 0x12, 0x1F, 0x1C] {  // y on a German layout is the key of Z (0x2C)
            Self.tap(backend, scancode)
        }
        try await Task.sleep(for: .seconds(1))

        let frames0 = backend.framebuffer.frames
        let bytes0 = backend.bytesReceived
        let start = Date()
        var dirtyRects = 0
        var takes = 0
        while Date().timeIntervalSince(start) < 10 {
            // As the renderer would: take the dirty rectangles about 60 times a second.
            let taken = backend.framebuffer.takeDirty()
            if !taken.isEmpty { takes += 1 }
            dirtyRects += taken.count
            try await Task.sleep(for: .milliseconds(16))
        }
        let seconds = Date().timeIntervalSince(start)
        let frames = backend.framebuffer.frames - frames0
        let bytes = backend.bytesReceived - bytes0
        print(String(format: "rdp speed: %.1f s, %d updates (%.1f/s), %d renderer frames with changes (%.1f/s), %d rectangles, %d bytes (%.1f kB/s)",
                     seconds, frames, Double(frames) / seconds, takes, Double(takes) / seconds, dirtyRects, bytes, Double(bytes) / seconds / 1024))

        // Ctrl+C ends "yes".
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: true))
        Self.tap(backend, 0x2E)
        backend.send(.key(scancode: 0x1D, extended: false, keysym: 0xFFE3, down: false))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThan(frames, 10, "the picture moved")

        backend.close()
        let ended = await Self.within(5) { await running.value }
        XCTAssertEqual(ended, .userClosed)
    }
}

/// Whichever comes first of two (`LiveRdpTests.within`).
private final class LiveRdpFirst: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

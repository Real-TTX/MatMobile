import XCTest
@testable import MatRemoteCore

/// A host that writes down what it is told.
final class RecordingHost: ScreenHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [BackendEvent] = []
    var events: [BackendEvent] { lock.withLock { _events } }
    func credentials(_ request: CredentialRequest) async -> Credentials? { nil }
    func trust(_ certificate: CertificateInfo) async -> TrustDecision { .reject }
    func event(_ event: BackendEvent) { lock.withLock { _events.append(event) } }
}

final class DemoBackendTests: XCTestCase {
    /// 14:32:05 on 12.11.2026 in UTC.
    static let fixed = Date(timeIntervalSince1970: 1_794_493_925)

    private func connected(_ size: PixelSize = DemoBackend.defaultSize, now: @escaping @Sendable () -> Date = { DemoBackendTests.fixed })
        async throws -> (DemoBackend, RecordingHost) {
        let backend = DemoBackend(size: size, now: now, tickInterval: 0.05, timeZone: TimeZone(identifier: "UTC")!)
        let host = RecordingHost()
        try await backend.connect(host: host)
        return (backend, host)
    }

    private func pixel(_ backend: DemoBackend, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let (size, bytes) = backend.framebuffer.snapshot()
        let index = (y * size.width + x) * 4
        return (bytes[index + 2], bytes[index + 1], bytes[index])
    }

    func testItDrawsADesktopAndSaysItsSize() async throws {
        let (backend, host) = try await connected()
        XCTAssertEqual(backend.name, "demo")
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 1280, height: 800))
        XCTAssertTrue(host.events.contains(.resized(PixelSize(width: 1280, height: 800))))
        XCTAssertTrue(host.events.contains(.capabilities([.canResize, .clipboardText])))
        XCTAssertGreaterThan(backend.framebuffer.varietyShare(), 0.3, "a picture, not one colour")
        XCTAssertGreaterThan(backend.framebuffer.frames, 0)
        // The window is white, the taskbar dark.
        XCTAssertTrue(pixel(backend, 400, 500) == (0xFF, 0xFF, 0xFF))
        XCTAssertTrue(pixel(backend, 640, 790) == (0x1F, 0x29, 0x33))
    }

    func testThePointerLeavesATrailAndAClickAMark() async throws {
        let (backend, _) = try await connected()
        _ = backend.framebuffer.takeDirty()
        backend.send(.move(x: 900, y: 650))
        XCTAssertTrue(pixel(backend, 900, 650) == (0xF2, 0x99, 0x4A))
        XCTAssertEqual(backend.framebuffer.takeDirty(), [PixelRect(x: 897, y: 647, width: 7, height: 7)])
        backend.send(.button(.left, down: true))
        XCTAssertEqual(backend.buttonsDown, [.left])
        XCTAssertTrue(pixel(backend, 892, 650) == (0xEB, 0x57, 0x57), "the mark of a left click around the pointer")
        backend.send(.button(.left, down: false))
        backend.send(.move(x: -40, y: 5000))
        XCTAssertEqual(backend.trailCount, 2)
        XCTAssertTrue(pixel(backend, 0, 799) == (0xF2, 0x99, 0x4A), "kept on the desktop")
        backend.send(.button(.right, down: true))
        backend.send(.releaseAll)
        XCTAssertEqual(backend.buttonsDown, [])
    }

    func testTypedTextAppearsAsBlocks() async throws {
        let (backend, _) = try await connected()
        let window = backend.framebuffer.snapshot().bytes
        backend.send(.text("Hallo"))
        let h = KeyTables.hardwareKey(hidUsage: 0x0B, characters: "!")!
        backend.send(h.input(down: true))
        backend.send(h.input(down: false))
        backend.send(.key(scancode: 0x1C, extended: false, keysym: 0xff0d, down: true))
        backend.send(.text("Welt €"))
        backend.send(.key(scancode: 0x0E, extended: false, keysym: 0xff08, down: true))
        XCTAssertEqual(backend.text, "Hallo!\nWelt ")
        XCTAssertNotEqual(backend.framebuffer.snapshot().bytes, window, "the blocks are drawn")
        backend.setClipboard("kopiert", paste: false)
        XCTAssertEqual(backend.clipboardText, "kopiert")
        XCTAssertEqual(backend.text, "Hallo!\nWelt ")
        backend.setClipboard("+1", paste: true)
        XCTAssertEqual(backend.text, "Hallo!\nWelt +1")
    }

    func testItTakesTheSizeTheViewAsksForWithinLimits() async throws {
        let (backend, host) = try await connected()
        let generation = backend.framebuffer.generation
        backend.resize(to: PixelSize(width: 844, height: 390))
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 844, height: 390))
        XCTAssertGreaterThan(backend.framebuffer.generation, generation)
        XCTAssertEqual(host.events.last, .resized(PixelSize(width: 844, height: 390)))
        XCTAssertGreaterThan(backend.framebuffer.varietyShare(), 0.3)
        backend.resize(to: PixelSize(width: 100, height: 9000))
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 320, height: 2304))
        let count = host.events.count
        backend.resize(to: PixelSize(width: 320, height: 2304))
        XCTAssertEqual(host.events.count, count, "the same size again: nothing")
    }

    func testTheClockMovesWithTheTime() async throws {
        let clock = Clock(DemoBackendTests.fixed)
        let (backend, _) = try await connected(now: { clock.now })
        let before = backend.framebuffer.snapshot().bytes
        clock.now = DemoBackendTests.fixed.addingTimeInterval(20)
        backend.drawClock()
        let after = backend.framebuffer.snapshot().bytes
        XCTAssertNotEqual(before, after)
        // Only the clock and the moving rectangle changed, nothing else.
        let size = backend.framebuffer.size
        var changedRows = Set<Int>()
        for index in stride(from: 0, to: before.count, by: 4) where before[index..<index + 3] != after[index..<index + 3] {
            changedRows.insert(index / 4 / size.width)
        }
        XCTAssertFalse(changedRows.isEmpty)
        XCTAssertLessThan(changedRows.count, 40)
    }

    func testRunTicksUntilClosed() async throws {
        let (backend, host) = try await connected()
        let task = Task { await backend.run() }
        try await Task.sleep(nanoseconds: 200_000_000)
        backend.close()
        let reason = await task.value
        XCTAssertEqual(reason, .userClosed)
        XCTAssertTrue(host.events.contains { if case .stats = $0 { return true } else { return false } })
        // Closed: input is ignored.
        backend.send(.text("nach dem Ende"))
        XCTAssertEqual(backend.text, "")
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}

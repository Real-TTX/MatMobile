import XCTest
@testable import MatRDP

// Matgate tests/unit/Rdp.Tests/PointerPositionTests.cs.
//
// The server moving the session's pointer by itself (MS-RDPBCGR 2.2.9.1.2.1.4 fast-path TS_FP_POINTERPOSATTRIBUTE, update code 8;
// 2.2.9.1.1.4.2 slow-path TS_PTRMSGTYPE_POSITION, 3): the client tells whoever shows the session, so the viewer can draw the pointer where it
// really is (a program set it, or somebody steers the session another way).
final class PointerPositionTests: XCTestCase {
    final class Handler: RdpHandler {
        var moves: [[Int]] = []
        var calls: [String] = []
        func updated(x: Int, y: Int, width: Int, height: Int) {}
        func resized(width: Int, height: Int) {}
        func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {}
        func cursorHidden() { calls.append("hidden") }
        func cursorDefault() { calls.append("default") }
        func pointerMoved(x: Int, y: Int) { moves.append([x, y]) }
    }

    static func client(_ handler: Handler) -> RdpClient {
        var options = RdpOptions(host: "server")
        options.width = 1280
        options.height = 800
        return RdpClient(options: options, handler: handler)
    }

    func testAFastPathPositionUpdateMovesThePointer() throws {
        let handler = Handler()
        // xPos 0x0123 = 291, yPos 0x0456 = 1110, little-endian.
        try Self.client(handler).fastUpdate(8, [0x23, 0x01, 0x56, 0x04])
        XCTAssertEqual(handler.moves, [[291, 1110]])
    }

    func testASlowPathPositionMessageMovesThePointer() throws {
        let handler = Handler()
        // messageType 3 (TS_PTRMSGTYPE_POSITION), pad2Octets, then xPos 640, yPos 400.
        try Self.client(handler).slowPointer([0x03, 0x00, 0x00, 0x00, 0x80, 0x02, 0x90, 0x01])
        XCTAssertEqual(handler.moves, [[640, 400]])
    }

    func testAShortPositionUpdateIsDroppedAndTheOtherPointerMessagesStillWork() throws {
        let handler = Handler()
        let client = Self.client(handler)
        try client.fastUpdate(8, [0x23, 0x01])
        try client.slowPointer([0x03, 0x00, 0x00, 0x00, 0x80])
        XCTAssertEqual(handler.moves, [])

        // System pointer hidden (slow path, type 1, 0) and the default pointer (fast path 6): as before.
        try client.slowPointer([0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        try client.fastUpdate(6, [])
        XCTAssertEqual(handler.calls, ["hidden", "default"])
    }
}

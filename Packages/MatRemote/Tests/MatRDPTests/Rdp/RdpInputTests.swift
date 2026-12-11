import XCTest
@testable import MatRDP
import MatRemoteCore

/// What the input calls put on the wire (RdpClient.Input.cs, MS-RDPBCGR 2.2.8.1.2 fast-path and 2.2.8.1.1.3 slow-path input), the MCS wrapping,
/// and the backend's choices that need no server (the keys a letter sits on, the size asked for). Not in Matgate's tests: the C# has none of these.
final class RdpInputTests: XCTestCase {
    /// A client as after activation: 1280 × 800, the user channel 1007, the share 0x103EA.
    static func activeClient(fastPath: Bool) -> RdpClient {
        let client = RdpClient(options: RdpOptions(host: "server"), handler: nil)
        client.lock.withLock {
            client._width = 1280
            client._height = 800
            client._active = true
            client._serverFastPathInput = fastPath
            client._userChannel = 1007
            client._shareId = 0x0001_03EA
        }
        return client
    }

    /// Everything queued so far.
    static func sent(_ client: RdpClient) async -> [[UInt8]] {
        client.disconnect()  // no connection: only ends the queue
        var messages: [[UInt8]] = []
        for await message in client.outgoing {
            messages.append(message)
        }
        return messages
    }

    func testFastPathMouseKeysAndUnicode() async {
        let client = Self.activeClient(fastPath: true)
        client.mouseMove(x: 100, y: 200)
        client.mouseMove(x: 5000, y: -3)
        client.mouseButton(0, down: true)
        client.mouseButton(3, down: true)
        client.key(0x1E, extended: false, down: true)
        client.key(0x48, extended: true, down: false)
        client.unicode(0xE9)
        client.syncLocks(scrollLock: false, numLock: true, capsLock: true)

        let messages = await Self.sent(client)
        XCTAssertEqual(messages.map { hex($0) }, [
            "0409" + "20" + "0008" + "6400" + "C800",       // move to 100,200
            "0409" + "20" + "0008" + "FF04" + "0000",       // clamped to 1279,0
            "0409" + "20" + "0090" + "FF04" + "0000",       // left down at the pointer
            "0409" + "40" + "0180" + "FF04" + "0000",       // back down (extended mouse event)
            "0404" + "00" + "1E",                           // key down
            "0404" + "03" + "48",                           // extended key up
            "0405" + "80" + "E900", "0405" + "81" + "E900", // é pressed and released
            "0403" + "66",                                  // sync: Num Lock and Caps Lock
        ])
    }

    func testTheWheelIsCutIntoStepsOfAtMost255() async {
        let client = Self.activeClient(fastPath: true)
        client.mouseMove(x: 10, y: 20)
        client.mouseWheel(-300, horizontal: false)
        client.mouseWheel(120, horizontal: true)
        client.mouseWheel(0, horizontal: true)

        let messages = await Self.sent(client)
        XCTAssertEqual(messages.dropFirst().map { hex($0) }, [
            "0409" + "20" + "0103" + "0A00" + "1400",  // -255: negative, 0x100 - 255 = 1
            "0409" + "20" + "D303" + "0A00" + "1400",  // -45: 0x100 - 45 = 0xD3
            "0409" + "20" + "7804" + "0A00" + "1400",  // +120 horizontal
        ])
    }

    func testSlowPathInputGoesAsAnInputPdu() async {
        let client = Self.activeClient(fastPath: false)
        client.key(0x1E, extended: true, down: false)

        let messages = await Self.sent(client)
        XCTAssertEqual(messages.count, 1)
        // TPKT (48 bytes), X.224 data, MCS Send Data Request from user 6 on channel 1003, length 34; share control (34, PDUTYPE_DATAPDU,
        // source 1007); share data (share 0x103EA, stream 1, length 20, PDUTYPE2_INPUT); one slow-path keyboard event, released, extended.
        XCTAssertEqual(hex(messages[0]), "03000030" + "02F080" + "64" + "0006" + "03EB" + "70" + "22"
                       + "2200" + "1700" + "EF03"
                       + "EA030100" + "00" + "01" + "1400" + "1C" + "00" + "0000"
                       + "0100" + "0000" + "00000000" + "0400" + "0081" + "1E00" + "0000")
    }

    func testNothingGoesOutBeforeTheSessionIsActive() async {
        let client = RdpClient(options: RdpOptions(host: "server"), handler: nil)
        client.mouseMove(x: 1, y: 1)
        client.key(0x1E, extended: false, down: true)
        client.unicode(0x41)
        let messages = await Self.sent(client)
        XCTAssertEqual(messages, [])
    }

    func testMcsDataTakesTwoLengthBytesFrom128On() throws {
        let client = Self.activeClient(fastPath: true)
        let short = try client.mcsData(1004, [UInt8](repeating: 0xAA, count: 0x7F))
        XCTAssertEqual(hex(short.prefix(14)), "0300008D02F0806400060" + "3EC707F")
        let long = try client.mcsData(1004, [UInt8](repeating: 0xAA, count: 0x80))
        XCTAssertEqual(hex(long.prefix(15)), "0300008F02F0806400060" + "3EC708080")
        XCTAssertThrowsError(try client.mcsData(1004, [UInt8](repeating: 0, count: 0x8000)))
    }

    func testTheKeyALetterSitsOnFollowsTheLayout() {
        func backend(_ layout: UInt32) -> RdpBackend {
            RdpBackend(target: RdpBackend.Target(host: "server", keyboardLayout: layout), initialSize: .zero)
        }
        func unit(_ character: Character) -> UInt16 { character.utf16.first! }

        let german = backend(0x407)
        XCTAssertEqual(german.keyOf(unit("y")), 0x2C)  // QWERTZ: Y is where Z is on QWERTY
        XCTAssertEqual(german.keyOf(unit("Z")), 0x15)
        XCTAssertEqual(german.keyOf(unit("a")), 0x1E)
        XCTAssertEqual(german.keyOf(unit("1")), 0x02)
        XCTAssertEqual(german.keyOf(unit("9")), 0x0A)
        XCTAssertEqual(german.keyOf(unit("0")), 0x0B)
        XCTAssertNil(german.keyOf(unit("é")))
        XCTAssertNil(german.keyOf(unit("-")))

        let french = backend(0x40C)
        XCTAssertEqual(french.keyOf(unit("a")), 0x10)  // AZERTY
        XCTAssertEqual(french.keyOf(unit("w")), 0x2C)
        XCTAssertEqual(french.keyOf(unit("m")), 0x27)
        XCTAssertNil(french.keyOf(unit("1")))

        let american = backend(0x409)
        XCTAssertEqual(american.keyOf(unit("Q")), 0x10)
        XCTAssertEqual(american.keyOf(unit("y")), 0x15)
        XCTAssertEqual(american.keyOf(unit(";")), 0x27)
    }

    func testTheSizeAskedForWhenConnecting() {
        func size(_ resolution: String, _ viewer: PixelSize) -> PixelSize {
            RdpBackend(target: RdpBackend.Target(host: "server", resolution: resolution), initialSize: viewer).desktopSize
        }
        XCTAssertEqual(size("auto", PixelSize(width: 1920, height: 1080)), PixelSize(width: 1920, height: 1080))
        XCTAssertEqual(size("auto", .zero), PixelSize(width: 1280, height: 800))
        XCTAssertEqual(size("1024x768", PixelSize(width: 1920, height: 1080)), PixelSize(width: 1024, height: 768))
        XCTAssertEqual(size("native", PixelSize(width: 1920, height: 1080)), PixelSize(width: 1280, height: 800))
        XCTAssertEqual(size("100x9000", .zero), PixelSize(width: 200, height: 8192))
    }

    func testTheErrorInfoInWords() {
        XCTAssertNil(RdpErrorInfo.describe(0))
        XCTAssertEqual(RdpErrorInfo.describe(5), "Another connection took over this session.")
        XCTAssertEqual(RdpErrorInfo.describe(0x0101), "The server found no licence server for Remote Desktop.")
        XCTAssertEqual(RdpErrorInfo.describe(0x0105), "The server ended the connection for licensing reasons.")
        XCTAssertEqual(RdpErrorInfo.describe(0x0410), "The connection broker of the server farm could not place this session.")
        XCTAssertEqual(RdpErrorInfo.describe(0x10C9), "The server ended the connection because of a protocol error (code 0x10C9).")
    }

    func testTheAccountSplitsDomainAndUser() {
        func account(_ user: String, _ domain: String = "") -> [String] {
            var options = RdpOptions(host: "server")
            options.userName = user
            options.domain = domain
            let (d, u) = RdpClient(options: options, handler: nil).account()
            return [d, u]
        }
        XCTAssertEqual(account("demo"), ["", "demo"])
        XCTAssertEqual(account(" OFFICE\\anna "), ["OFFICE", "anna"])
        XCTAssertEqual(account("OFFICE\\anna", "OTHER"), ["OTHER", "OFFICE\\anna"])
        XCTAssertEqual(account("anna@office.example"), ["", "anna@office.example"])
        XCTAssertEqual(account("\\anna"), ["", "\\anna"])
    }
}

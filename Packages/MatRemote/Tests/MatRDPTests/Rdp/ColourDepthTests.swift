import XCTest
@testable import MatRDP
@testable import MatRemoteCore

// Matgate tests/unit/Rdp.Tests/ColourDepthTests.cs.
//
// What the client tells a server about colours and looks. Full colour – every session until "fast" came – has to stay what it was to the byte:
// the three messages below were taken from the C# client as it was before (commit 20f88c9) with the same options. The fastest response asks for
// 16 bits a pixel and a desktop without what only costs pictures, and confirms the depth the server settled on.
final class ColourDepthTests: XCTestCase {
    // GCC client data: the core block (TS_UD_CS_CORE, 216 bytes), cluster, security and the four channels of a session of Matgate's.
    static let fullColourClientData =
        "01C0D800040008000005200301CA03AA07040000614A00004D0061007400670061007400650000000000000000000000" +
        "000000000000000004000000000000000C00000000000000000000000000000000000000000000000000000000000000" +
        "00000000000000000000000000000000000000000000000000000000000000000000000001CA01000000000018000F00" +
        "6F0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" +
        "00000000000000000000000000000000000006000000000004C00C00000000000000000002C00C000000000000000000" +
        "03C0380004000000636C697072647200000020C0647264796E766300000000C0726470736E640000000000C072647064" +
        "72000000000000C0"

    // The Client Info (TS_INFO_PACKET with its security header), before the client knows its own address.
    static let fullColourClientInfo =
        "40000000000000007B010300000008000400000000000000640065006D006F0000007000770000000000000002001000" +
        "30002E0030002E0030002E0030000000400043003A005C00570069006E0064006F00770073005C005300790073007400" +
        "65006D00330032005C006D007300740073006300610078002E0064006C006C0000000000000055005400430000000000" +
        "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" +
        "000000000000000000000000000000000000000000000000000055005400430000000000000000000000000000000000" +
        "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" +
        "000000000000000000000000000000000000800100000000"

    // The Confirm Active PDU's body for a desktop of 1280 x 800, whatever depth the server settled on.
    static let fullColourConfirmActive =
        "00000000EA030600B4014D53545343001200000001001800010003000002000000001504000000000000000002001C00" +
        "200001000100010000052003000001000100000801000000030058000000000000000000000000000000000000000000" +
        "010014000000010000002A00010101010100000000000000000000000000010000000000000000000000000000000000" +
        "000000000000000000000000000000001300280000000003580200005802000000040000000000000000000000000000" +
        "000000000000000008000A000100200020000D0058003D0100000704000004000000000000000C000000000000000000" +
        "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" +
        "000000000000000000000F00080000000000100034000000000000000000000000000000000000000000000000000000" +
        "0000000000000000000000000000000000000000000011000C00000000000000000014000C0000000000400600000C00" +
        "08000100000009000800000000000E0008000100000005000C00000000000200020007000C0000000000000000000A00" +
        "0800060000001A000800000080001B0006000300"

    // Where the core block has highColorDepth; supportedColorDepths and earlyCapabilityFlags follow it.
    static let highColorDepth = 140

    func testFullColourIsAskedForByteForByteAsBefore() throws {
        let client = Self.activated(try Self.client(Self.options()))

        XCTAssertEqual(hex(client.clientData()), Self.fullColourClientData)
        XCTAssertEqual(hex(client.clientInfo()), Self.fullColourClientInfo)
        // 32 bits in the bitmap capability, as always – also where a server limited by policy settled on fewer.
        for serverDepth in [32, 24, 16, 15, 8] {
            XCTAssertEqual(hex(client.confirmActiveBody(serverDepth: serverDepth)), Self.fullColourConfirmActive, "server depth \(serverDepth)")
        }
    }

    func testFewerColoursAreSixteenBitsWithoutThirtyTwoWanted() throws {
        let data = try Self.client(Self.fewer()).clientData()

        // highColorDepth 16; supportedColorDepths 24, 16 and 15, should the server not want 16; the early capability flags without
        // RNS_UD_CS_WANT_32BPP_SESSION. Full colour has 24, 32 among the depths, and "32 bits wanted".
        XCTAssertEqual(hex(data[Self.highColorDepth..<Self.highColorDepth + 6]), "10000700" + "6D00")
        let full = SecurityHex.bytes(Self.fullColourClientData)
        XCTAssertEqual(hex(full[Self.highColorDepth..<Self.highColorDepth + 6]), "18000F00" + "6F00")
        XCTAssertEqual(Self.differences(full, data), [Self.highColorDepth, Self.highColorDepth + 2, Self.highColorDepth + 4])
    }

    func testTheFastestResponseAsksTheDesktopToLeaveOutWhatOnlyCostsPictures() throws {
        let info = try Self.client(Self.fewer()).clientInfo()
        let full = SecurityHex.bytes(Self.fullColourClientInfo)

        // performanceFlags, right before the length of the (absent) auto-reconnect cookie: smoothed fonts and desktop composition (0x180) for full
        // colour; no wallpaper, window contents while dragging, menu animations, visual styles, cursor shadow or blinking, and neither of the two
        // (0x6F) for the fastest.
        XCTAssertEqual(Self.u32(full, full.count - 6), 0x180)
        XCTAssertEqual(Self.u32(info, info.count - 6), 0x6F)
        XCTAssertEqual(info.count, full.count)
        for offset in Self.differences(full, info) {
            XCTAssert((full.count - 6...full.count - 3).contains(offset), "offset \(offset)")
        }
    }

    func testFewerColoursConfirmTheDepthTheServerSettledOn() throws {
        for (serverDepth, confirmed) in [(16, 16), (15, 15), (24, 24), (32, 32), (8, 8), (0, 16), (12, 16)] {
            let body = Self.activated(try Self.client(Self.fewer())).confirmActiveBody(serverDepth: serverDepth)
            let full = SecurityHex.bytes(Self.fullColourConfirmActive)

            XCTAssertEqual(try Self.bitmapDepth(full), 32)
            XCTAssertEqual(try Self.bitmapDepth(body), confirmed, "server depth \(serverDepth)")
            // Nothing else differs from full colour.
            XCTAssertEqual(body.count, full.count)
            for offset in Self.differences(full, body) {
                XCTAssert((48...49).contains(offset), "server depth \(serverDepth): offset \(offset)")
            }
        }
    }

    func testTheColourFieldsOfTheCoreData() {
        let rows: [(asked: Int, depth: Int, depths: Int, flags: Int)] = [
            (32, 24, 0x000F, 0x006F),
            (64, 24, 0x000F, 0x006F),
            (24, 24, 0x0007, 0x006D),
            (16, 16, 0x0007, 0x006D),
            (15, 15, 0x0007, 0x006D),
            (8, 16, 0x0007, 0x006D),
        ]
        for row in rows {
            let fields = RdpClient.colourFields(row.asked)
            XCTAssertEqual(fields.depth, row.depth, "asked \(row.asked)")
            XCTAssertEqual(fields.depths, row.depths, "asked \(row.asked)")
            XCTAssertEqual(fields.flags, row.flags, "asked \(row.asked)")
        }
    }

    // As RdpBackend makes them – without the two options of the fastest response.
    static func options() -> RdpOptions {
        var options = RdpOptions(host: "rdp.example")
        options.userName = "demo"
        options.password = "pw"
        options.width = 1280
        options.height = 800
        options.keyboardLayout = 0x407
        options.sound = true
        return options
    }

    // What the fastest response ("fast") asks for.
    static func fewer() -> RdpOptions {
        var options = options()
        options.colorDepth = 16
        options.performanceFlags = 0x6F
        return options
    }

    // With the channels a session of Matgate's has (RdpBackend): they are part of the client data.
    static func client(_ options: RdpOptions) throws -> RdpClient {
        let client = RdpClient(options: options, handler: nil)
        try client.addChannel(ClipboardChannel())
        let dynamic = DynamicChannels()
        try dynamic.register(DisplayControlChannel())
        try client.addChannel(dynamic)
        try client.addChannel(SoundChannel())
        try client.addChannel(try RdpdrChannel())
        return client
    }

    // What the server's Demand Active sets before the client confirms it: the desktop's size.
    static func activated(_ client: RdpClient) -> RdpClient {
        client.lock.withLock {
            client._width = 1280
            client._height = 800
        }
        return client
    }

    // preferredBitsPerPixel of the bitmap capability set in a Confirm Active body.
    static func bitmapDepth(_ body: [UInt8]) throws -> Int {
        // shareId, originatorId, lengthSourceDescriptor, lengthCombinedCapabilities, the source; then the number of sets and a pad.
        var at = 10 + Int(u16(body, 6))
        let count = Int(u16(body, at))
        at += 4
        for _ in 0..<count {
            let type = u16(body, at)
            if type == 0x0002 {
                return Int(u16(body, at + 4))
            }

            at += Int(u16(body, at + 2))
        }

        XCTFail("The Confirm Active has no bitmap capability.")
        return -1
    }

    static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }

    static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }

    static func differences(_ before: [UInt8], _ after: [UInt8]) -> [Int] {
        (0..<min(before.count, after.count)).filter { before[$0] != after[$0] }
    }
}

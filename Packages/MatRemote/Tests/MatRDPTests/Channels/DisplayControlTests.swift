import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/DisplayControlTests.cs: the display control channel (MS-RDPEDISP). The specification has no annotated
// examples (section 4 reads "None"), so the bytes here are the ones FreeRDP 3.15.0's own client plugin reads and writes - see
// FreeRdpCrossCheckTests - and the fields are placed as sections 2.2.1.1, 2.2.2.1 and 2.2.2.2 lay them out.
final class DisplayControlTests: XCTestCase {
    // DISPLAYCONTROL_CAPS_PDU: type 5, 20 bytes, 16 monitors, area factors 8192 and 8192 (what Windows sends).
    private let windowsCapabilities = "05 00 00 00 14 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00"

    // DISPLAYCONTROL_MONITOR_LAYOUT_PDU for one primary monitor of 1920 x 1080 at 0,0: type 2, 56 bytes, entries
    // of 40 bytes, one entry; flags 1, left 0, top 0, width, height, physical size 0 x 0, orientation 0,
    // desktop and device scale factor 100.
    private let layout1920x1080 = """
        02 00 00 00 38 00 00 00 28 00 00 00 01 00 00 00
        01 00 00 00 00 00 00 00 00 00 00 00 80 07 00 00
        38 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        64 00 00 00 64 00 00 00
        """

    private func capabilities(_ monitors: UInt32, _ factorA: UInt32, _ factorB: UInt32) -> [UInt8] {
        B.le32(5) + B.le32(20) + B.le32(monitors) + B.le32(factorA) + B.le32(factorB)
    }

    private final class Sent {
        var messages: [[UInt8]] = []
        var log: [String] = []
    }

    private func opened() -> (display: DisplayControlChannel, sent: Sent) {
        let display = DisplayControlChannel()
        let sent = Sent()
        display.send = { sent.messages.append($0) }
        display.log = { sent.log.append($0) }
        return (display, sent)
    }

    private func size(_ sent: Sent, file: StaticString = #filePath, line: UInt = #line) -> [Int] {
        guard let layout = sent.messages.last else {
            XCTFail("nothing was sent", file: file, line: line)
            return []
        }
        XCTAssertEqual(layout.count, 56, file: file, line: line)
        return [Int(B.read32(layout, 28)), Int(B.read32(layout, 32))]
    }

    func testTheWholeWayThroughTheDynamicChannel() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let display = DisplayControlChannel()
        var ready = 0
        display.onReady = { ready += 1 }
        try channels.register(display)

        // The server asks for the capabilities and opens the channel by its name.
        channels.receive(DvcServer.capabilities(3))
        channels.receive(DvcServer.create(7, "Microsoft::Windows::RDS::DisplayControl"))
        XCTAssertEqual(wire.take().count, 2)
        XCTAssertFalse(display.isReady)
        XCTAssertFalse(display.setSize(width: 1920, height: 1080))
        wire.nothing()

        // It says what it takes ...
        channels.receive(DvcServer.data(7, ChannelHex.bytes(windowsCapabilities)))
        XCTAssertTrue(display.isReady)
        XCTAssertEqual(ready, 1)
        XCTAssertEqual(display.maxMonitors, 16)
        XCTAssertEqual(display.maxAreaFactorA, 8192)
        XCTAssertEqual(display.maxAreaFactorB, 8192)
        XCTAssertEqual(display.maxArea, 16 * 8192 * 8192)
        XCTAssertEqual(display.maxWidth, 8192)
        XCTAssertEqual(display.maxHeight, 8192)

        // ... and the client asks for another size: one Data PDU on channel 7 with the layout in it.
        XCTAssertTrue(display.setSize(width: 1920, height: 1080))
        ChannelHex.same("30 07 " + layout1920x1080, wire.one())

        // The server closes the channel: no more requests.
        channels.receive(DvcServer.close(7))
        _ = wire.take()
        XCTAssertFalse(display.isReady)
        XCTAssertFalse(display.setSize(width: 1920, height: 1080))
        XCTAssertEqual(display.maxWidth, 0)
        wire.nothing()
        XCTAssertTrue(wire.log.isEmpty)
    }

    func testASizeIsBroughtWithinWhatTheProtocolAllows() {
        let cases: [(Int, Int, Int, Int)] = [
            (1920, 1080, 1920, 1080),
            (1921, 1080, 1920, 1080),       // the width has to be even
            (1919, 1079, 1918, 1079),
            (200, 200, 200, 200),
            (199, 199, 200, 200),
            (201, 201, 200, 201),
            (0, 0, 200, 200),
            (-5, -5, 200, 200),
            (8192, 8192, 8192, 8192),
            (8193, 8193, 8192, 8192),
            (Int(Int32.max), Int(Int32.max), 8192, 8192),
            (100, 5000, 200, 5000),
        ]
        for (width, height, sentWidth, sentHeight) in cases {
            let (display, sent) = opened()
            display.receive(ChannelHex.bytes(windowsCapabilities))

            XCTAssertTrue(display.setSize(width: width, height: height))

            XCTAssertEqual(size(sent), [sentWidth, sentHeight])
            let fit = display.fit(width: width, height: height)
            XCTAssertEqual([fit.width, fit.height], [sentWidth, sentHeight])
        }
    }

    // The area of all monitors together must not exceed MaxNumMonitors * MaxMonitorAreaFactorA *
    // MaxMonitorAreaFactorB (MS-RDPEDISP 2.2.2.1 and 3.2.5.2).
    func testASizeIsBroughtWithinTheAreaTheServerTakes() {
        let cases: [(UInt32, UInt32, UInt32, Int, Int, Int, Int)] = [
            (1, 1920, 1080, 1920, 1080, 1920, 1080),     // exactly the area
            (1, 1920, 1080, 3840, 2160, 1920, 1080),     // four times the area: half of each side
            (1, 1920, 1080, 1922, 1080, 1920, 1079),     // just over it
            (1, 1024, 768, 8192, 200, 3932, 200),        // the height cannot shrink any further
            (1, 1024, 768, 200, 8192, 200, 3932),        // the width cannot
            (1, 200, 200, 1920, 1080, 200, 200),         // room for the smallest monitor only
            (2, 100, 200, 1920, 1080, 200, 200),
            (2, 400, 300, 1920, 1080, 652, 367),         // the proportions stay as far as whole pixels allow
            (16, 4096, 2048, 8192, 8192, 8192, 8192),
        ]
        for (monitors, factorA, factorB, width, height, sentWidth, sentHeight) in cases {
            let (display, sent) = opened()
            display.receive(capabilities(monitors, factorA, factorB))

            XCTAssertTrue(display.setSize(width: width, height: height))

            let size = self.size(sent)
            XCTAssertEqual(size, [sentWidth, sentHeight])
            XCTAssertLessThanOrEqual(Int64(size[0]) * Int64(size[1]), display.maxArea)
        }
    }

    func testWhateverIsAskedForWhatGoesOutIsASizeTheServerCanTake() {
        var random = ChannelRandom(11)
        for _ in 0..<20000 {
            let (display, sent) = opened()
            let monitors = UInt32(random.next(1, 20))
            let factorA = UInt32(random.next(1, 9000))
            let factorB = UInt32(random.next(1, 9000))
            display.receive(capabilities(monitors, factorA, factorB))
            if Int64(monitors) * Int64(factorA) * Int64(factorB) < 40000 {
                XCTAssertFalse(display.isReady)
                continue
            }

            XCTAssertTrue(display.setSize(width: random.next(-100, 20000), height: random.next(-100, 20000)))
            let size = self.size(sent)
            let (width, height) = (size[0], size[1])

            XCTAssertTrue((200...8192).contains(width))
            XCTAssertTrue((200...8192).contains(height))
            XCTAssertEqual(width % 2, 0)
            XCTAssertLessThanOrEqual(Int64(width) * Int64(height), display.maxArea)
            XCTAssertTrue((200...8192).contains(display.maxWidth))
            XCTAssertTrue((200...8192).contains(display.maxHeight))
        }
    }

    func testLimitsFollowFromTheArea() {
        let (display, _) = opened()
        XCTAssertEqual([Int64(display.maxWidth), Int64(display.maxHeight), display.maxArea], [0, 0, 0])

        // With room for 1024 x 768 a monitor can be 3932 wide when it is only 200 high, and the other way round.
        display.receive(capabilities(1, 1024, 768))
        XCTAssertEqual([Int64(display.maxWidth), Int64(display.maxHeight), display.maxArea], [3932, 3932, 786432])

        // Factors that multiply beyond 64 bits stay a number.
        display.receive(capabilities(UInt32.max, UInt32.max, UInt32.max))
        XCTAssertEqual([Int64(display.maxWidth), Int64(display.maxHeight), display.maxArea], [8192, 8192, Int64.max])
        XCTAssertEqual(display.maxMonitors, Int(Int32.max))
    }

    func testCapabilitiesMayComeAgain() {
        let (display, sent) = opened()
        var ready = 0
        display.onReady = { ready += 1 }

        display.receive(capabilities(1, 1024, 768))
        display.receive(ChannelHex.bytes(windowsCapabilities))

        XCTAssertEqual(ready, 2)
        XCTAssertTrue(display.setSize(width: 1920, height: 1080))
        XCTAssertEqual(size(sent), [1920, 1080])
        XCTAssertTrue(sent.log.isEmpty)
    }

    func testMessagesThatAreNotCapabilitiesChangeNothing() {
        let (display, sent) = opened()
        let capabilities = ChannelHex.bytes(windowsCapabilities)

        // Every truncation of the capabilities.
        for length in 0..<capabilities.count {
            display.receive(Array(capabilities[0..<length]))
        }

        // A length that says less than the fields need, or more than was sent.
        display.receive(ChannelHex.bytes("05 00 00 00 13 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00"))
        display.receive(ChannelHex.bytes("05 00 00 00 15 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00"))
        display.receive(ChannelHex.bytes("05 00 00 00 ff ff ff ff 10 00 00 00 00 20 00 00 00 20 00 00"))

        // A monitor layout is the client's message; anything else is unknown.
        display.receive(ChannelHex.bytes(layout1920x1080))
        display.receive(ChannelHex.bytes("07 00 00 00 08 00 00 00"))

        // An area that no monitor fits into.
        display.receive(self.capabilities(0, 8192, 8192))
        display.receive(self.capabilities(1, 199, 200))

        XCTAssertFalse(display.isReady)
        XCTAssertFalse(display.setSize(width: 1920, height: 1080))
        XCTAssertTrue(sent.messages.isEmpty)
        XCTAssertEqual(sent.log.count, capabilities.count + 7)

        // More bytes than the length counts are not looked at.
        display.receive(capabilities + [0xAA, 0xBB])
        XCTAssertTrue(display.isReady)
    }

    func testAHandlerOrASendThatThrowsIsReported() {
        let (display, sent) = opened()
        display.onReady = { throw ChannelTestError("not ready for this") }
        display.receive(ChannelHex.bytes(windowsCapabilities))
        XCTAssertTrue(display.isReady)
        XCTAssertTrue(ChannelBytes.single(sent.log)?.contains("not ready for this") ?? false)

        display.send = { _ in throw ChannelTestError("gone") }
        XCTAssertFalse(display.setSize(width: 1920, height: 1080))
        XCTAssertEqual(sent.log.count, 2)

        display.send = nil
        XCTAssertFalse(display.setSize(width: 1920, height: 1080))
    }
}

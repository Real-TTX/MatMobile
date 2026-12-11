import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/DynamicChannelTests.cs: dynamic virtual channels - the annotated examples of MS-RDPEDYC section 4,
// whole conversations, and what a server can get wrong.
final class DynamicChannelTests: XCTestCase {
    // 4.1.1 DVC Capabilities Request (Version2) PDU, with the Sp bits Windows leaves as they were.
    private let capabilitiesRequest = "58 00 02 00 33 33 11 11 3d 0a a7 04"

    // 4.1.2 DVC Capabilities Response PDU.
    private let capabilitiesResponse = "50 00 02 00"

    // 4.2.1 DVC Create Request PDU: channel 3, "testdvc".
    private let createRequest = "10 03 74 65 73 74 64 76 63 00"

    // 4.2.2 DVC Create Response PDU.
    private let createResponse = "10 03 00 00 00 00"

    // 4.4.1 DVC Close PDU.
    private let closePdu = "40 03"

    // 4.3.3 DVC Data First Compressed PDU and the first PDU of 4.3.4 DVC Data Compressed PDU.
    private let dataFirstCompressed = "64 03 7b 0c e0 26 38 c4 3f f4 74 01"
    private let dataCompressed = "70 03 e0 26 88 7f e8 f4 02"

    // The message of 4.3: 3195 bytes of 'q' on channel 3.
    private let queues = [UInt8](repeating: 0x71, count: 3195)

    // 4.3.1 DVC Data First PDU: the length in two bytes, then 1600 - 4 bytes of the message.
    private var dataFirstExample: [UInt8] { [0x24, 0x03, 0x7b, 0x0c] + queues[0..<1596] }

    // 4.3.2 DVC Data PDU: 1600 - 2 bytes, and the last packet with the one byte that is left. The example's
    // header byte is 0x34 - the Sp bits are not initialised by Windows (MS-RDPEDYC <8>).
    private var dataExample: [UInt8] { [0x34, 0x03] + queues[0..<1598] }
    private let lastDataExample: [UInt8] = [0x34, 0x03, 0x71]

    private func started(_ id: UInt32 = 3, _ idWidth: Int = 0) throws -> (channels: DynamicChannels, wire: ChannelWire, test: RecordingChannel) {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let test = RecordingChannel("testdvc")
        try channels.register(test)
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(id, "testdvc", idWidth))
        _ = wire.take()
        test.events.removeAll()
        return (channels, wire, test)
    }

    private func pattern(_ length: Int) -> [UInt8] { (0..<length).map { UInt8(truncatingIfNeeded: $0 * 13 + ($0 >> 9)) } }

    // 4.1 Annotated Initializing DVCs.
    func testCapabilitiesAsInTheSpecification() {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)

        channels.receive(ChannelHex.bytes(capabilitiesRequest))

        ChannelHex.same(capabilitiesResponse, wire.one())
        XCTAssertEqual(channels.version, 2)
        XCTAssertTrue(wire.log.isEmpty)
    }

    func testTheAnswerNeverGoesBeyondVersion2() {
        for (serverVersion, answer) in [(1, "50 00 01 00"), (2, "50 00 02 00"), (3, "50 00 02 00"), (0xFFFF, "50 00 02 00")] {
            let channels = DynamicChannels()
            let wire = ChannelWire(channels)

            channels.receive(DvcServer.capabilities(UInt16(serverVersion)))

            ChannelHex.same(answer, wire.one())
            XCTAssertEqual(channels.version, min(serverVersion, 2))
        }
    }

    // 4.2 Annotated Opening a DVC.
    func testAChannelSomebodyListensForIsOpened() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let test = RecordingChannel("testdvc")
        try channels.register(test)
        channels.receive(ChannelHex.bytes(capabilitiesRequest))
        _ = wire.take()
        XCTAssertNil(test.send)

        channels.receive(ChannelHex.bytes(createRequest))

        ChannelHex.same(createResponse, wire.one())
        XCTAssertEqual(test.takeEvents(), ["opened"])
        XCTAssertNotNil(test.send)
        XCTAssertTrue(wire.log.isEmpty)
    }

    func testAChannelNobodyListensForIsRefused() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        try channels.register(RecordingChannel("other"))
        channels.receive(ChannelHex.bytes(capabilitiesRequest))
        _ = wire.take()

        // Windows asks for the sound over a dynamic channel first, and falls back to "rdpsnd" when refused.
        channels.receive(DvcServer.create(3, "AUDIO_PLAYBACK_DVC"))

        // A negative HRESULT.
        ChannelHex.same("10 03 01 00 00 c0", wire.one())
        XCTAssertTrue(ChannelBytes.single(wire.log)?.contains("AUDIO_PLAYBACK_DVC") ?? false)

        // The id is free again: the server may use it for the next channel (MS-RDPEDYC 3.2.3.2.1).
        channels.receive(DvcServer.create(3, "other"))
        ChannelHex.same("10 03 00 00 00 00", wire.one())
    }

    // 4.3.1 and 4.3.2, from the server: three PDUs are one message of 3195 bytes.
    func testAFragmentedMessageFromTheServerIsPutTogether() throws {
        let (channels, wire, test) = try started()

        channels.receive(dataFirstExample)
        channels.receive(dataExample)
        XCTAssertTrue(test.messages.isEmpty)
        channels.receive(lastDataExample)

        ChannelHex.same(queues, ChannelBytes.single(test.messages))
        wire.nothing()
        XCTAssertTrue(wire.log.isEmpty)
    }

    // 4.3.1 and 4.3.2, from the client: the same message leaves as the same three PDUs.
    func testALongMessageToTheServerIsFragmented() throws {
        let (_, wire, test) = try started()

        try test.send!(queues)

        let sent = wire.take()
        XCTAssertEqual(sent.count, 3)
        ChannelHex.same(dataFirstExample, sent[0])

        // Byte for byte except for the two bits the specification leaves to chance and asks to be zero.
        XCTAssertEqual(sent[1][0], 0x30)
        ChannelHex.same(dataExample[1...], sent[1][1...])
        XCTAssertEqual(sent[2][0], 0x30)
        ChannelHex.same(lastDataExample[1...], sent[2][1...])
    }

    // 4.3.3 and 4.3.4: compressed data belongs to version 3, which this client never agrees to.
    func testCompressedDataIsDropped() throws {
        let (channels, wire, test) = try started()

        channels.receive(dataFirstExample)
        channels.receive(ChannelHex.bytes(dataFirstCompressed))
        channels.receive(ChannelHex.bytes(dataCompressed))

        XCTAssertTrue(test.messages.isEmpty)
        XCTAssertEqual(wire.log.count, 2)

        // The message that was under way is gone with it; the next one is whole.
        channels.receive(DvcServer.data(3, [1, 2, 3]))
        ChannelHex.same("01 02 03", ChannelBytes.single(test.messages))
    }

    // 4.4 Annotated Closing a DVC, by the server: the client answers with the same PDU.
    func testTheServerClosesAChannel() throws {
        let (channels, wire, test) = try started()
        let send = test.send!

        channels.receive(ChannelHex.bytes(closePdu))

        ChannelHex.same(closePdu, wire.one())
        XCTAssertEqual(test.takeEvents(), ["closed"])
        XCTAssertNil(test.send)

        // A message for a channel that is gone goes nowhere.
        try send([1])
        wire.nothing()
        XCTAssertEqual(wire.log.count, 1)

        // A close for a channel that is not open is not answered (MS-RDPEDYC 3.2.5.2).
        channels.receive(ChannelHex.bytes(closePdu))
        channels.receive(DvcServer.close(99))
        wire.nothing()
        XCTAssertTrue(test.takeEvents().isEmpty)

        // The server may open the channel again.
        channels.receive(ChannelHex.bytes(createRequest))
        ChannelHex.same(createResponse, wire.one())
        XCTAssertEqual(test.takeEvents(), ["opened"])
    }

    // 4.4, by the client: an unsolicited close, which the server does not answer.
    func testTheClientClosesAChannel() throws {
        let (channels, wire, test) = try started()

        XCTAssertTrue(channels.close(test))

        ChannelHex.same(closePdu, wire.one())
        XCTAssertEqual(test.takeEvents(), ["closed"])
        XCTAssertNil(test.send)
        XCTAssertFalse(channels.close(test))
        wire.nothing()

        // Data the server sent before it heard of the close finds no channel.
        channels.receive(DvcServer.data(3, [1]))
        XCTAssertTrue(test.messages.isEmpty)
    }

    func testAHundredKilobytesInBothDirections() throws {
        let (channels, wire, test) = try started()
        let down = pattern(100_000)
        let up = Array(pattern(100_001).reversed())

        // From the server: Data First and 62 Data PDUs.
        let pdus = DvcServer.message(3, down)
        XCTAssertEqual(pdus.count, 63)
        for pdu in pdus {
            channels.receive(pdu)
        }

        ChannelHex.same(down, ChannelBytes.single(test.messages))

        // To the server: no PDU longer than 1600 bytes, all but the last one filled to the brim, and the
        // pieces in order.
        try test.send!(up)
        let sent = wire.take()
        XCTAssertEqual(sent.count, 63)
        XCTAssertTrue(sent.prefix(62).allSatisfy { $0.count == 1600 })
        XCTAssertEqual(sent[0][0], 0x28)
        XCTAssertEqual(B.read32(sent[0], 2), 100_001)
        ChannelHex.same(up, ChannelBytes.single(DvcServer.messages(sent, 3)))

        // Closed in the end.
        channels.receive(DvcServer.close(3))
        ChannelHex.same(closePdu, wire.one())
        XCTAssertEqual(test.takeEvents(), ["message 100000", "closed"])
        XCTAssertTrue(wire.log.isEmpty)
    }

    func testMessagesOfAnyLengthLeaveInPdusOfAtMost1600Bytes() throws {
        for length in [0, 1, 1590, 1591, 1594, 1596, 1597, 1598, 1599, 3194, 3195, 65535, 65536] {
            let (_, wire, test) = try started()
            let message = pattern(length)

            try test.send!(message)

            let sent = wire.take()
            ChannelHex.same(message, ChannelBytes.single(DvcServer.messages(sent, 3)))

            // Up to 1590 bytes a message is a single Data PDU; a longer one begins with Data First
            // (MS-RDPEDYC 3.1.5.1.1), even where it would still fit into one PDU.
            XCTAssertEqual(sent[0][0], length <= 1590 ? 0x30 : length <= 0xFFFF ? 0x24 : 0x28, "length \(length)")
            XCTAssertTrue(sent.dropFirst().allSatisfy { $0[0] == 0x30 })
        }
    }

    func testAChannelIdTakesAsManyBytesAsItNeeds() throws {
        let cases: [(UInt32, Int, String)] = [
            (0x03, 0, "30 03"), (0xFF, 0, "30 ff"), (0x100, 1, "31 00 01"), (0xFFFF, 1, "31 ff ff"), (0x10000, 2, "32 00 00 01 00"),
            (0xFFFF_FFFF, 2, "32 ff ff ff ff"),
        ]
        for (id, requestWidth, header) in cases {
            let (channels, wire, test) = try started(id, requestWidth)

            try test.send!([0xAA, 0xBB])
            ChannelHex.same(header + " aa bb", wire.one())

            // A long message: every PDU carries the id in the same width and is filled to 1600 bytes.
            try test.send!(pattern(5000))
            let sent = wire.take()
            XCTAssertTrue(sent.dropLast().allSatisfy { $0.count == 1600 })
            ChannelHex.same(pattern(5000), ChannelBytes.single(DvcServer.messages(sent, id)))

            channels.receive(DvcServer.close(id, requestWidth))
            ChannelHex.same("4" + header.dropFirst(), wire.one())
        }
    }

    // The server may write a channel id and a length wider than they need to be.
    func testEveryWidthOfChannelIdAndLengthIsUnderstood() throws {
        for idWidth in 0...2 {
            for lengthWidth in 0...2 {
                let channels = DynamicChannels()
                let wire = ChannelWire(channels)
                let test = RecordingChannel("testdvc")
                try channels.register(test)
                channels.receive(DvcServer.capabilities(2))
                _ = wire.take()

                // The answer to the create request carries the id in the width the request had.
                channels.receive(DvcServer.create(7, "testdvc", idWidth))
                ChannelHex.same([UInt8(0x10 | idWidth)] + DvcServer.variable(7, idWidth) + [0, 0, 0, 0], wire.one())

                // A message in two pieces, one in a single piece, and one whose Data First holds all of it.
                channels.receive(DvcServer.dataFirst(7, 200, pattern(150), idWidth, lengthWidth))
                channels.receive(DvcServer.data(7, pattern(200)[150...], idWidth))
                channels.receive(DvcServer.data(7, [9, 8, 7], idWidth))
                channels.receive(DvcServer.dataFirst(7, 5, [1, 2, 3, 4, 5] as [UInt8], idWidth, lengthWidth))

                XCTAssertEqual(test.messages.count, 3)
                ChannelHex.same(pattern(200), test.messages[0])
                ChannelHex.same("09 08 07", test.messages[1])
                ChannelHex.same("01 02 03 04 05", test.messages[2])

                channels.receive(DvcServer.close(7, idWidth))
                ChannelHex.same("40 07", wire.one())
                XCTAssertTrue(wire.log.isEmpty)
            }
        }
    }

    func testTheFourthWidthIsNone() throws {
        let (channels, wire, test) = try started()

        // cbId = 3 in a create request, in data and in a close; Len = 3 in a Data First.
        channels.receive([0x13, 0x03, 0x00, 0x00, 0x00, UInt8(ascii: "x"), 0x00])
        channels.receive([0x33, 0x03, 0x00, 0x00, 0x00, 0x01])
        channels.receive([0x43, 0x03, 0x00, 0x00, 0x00])
        channels.receive([0x2C, 0x03, 0x05, 0x00, 0x00, 0x00, 0x01])

        wire.nothing()
        XCTAssertTrue(test.takeEvents().isEmpty)
        XCTAssertEqual(wire.log.count, 4)
    }

    func testTruncatedAndUnknownMessagesAreDropped() throws {
        let (channels, wire, test) = try started(0x12345, 2)

        // Each kind of message, and how many bytes it takes before its fixed fields are all there.
        let examples: [([UInt8], Int)] = [
            (ChannelHex.bytes(capabilitiesRequest), 4),
            (DvcServer.create(0x23456, "testdvc", 2), 5),
            (DvcServer.dataFirst(0x12345, 100000, [1, 2, 3] as [UInt8], 2, 2), 9),
            (DvcServer.data(0x12345, [1, 2, 3], 2), 5),
            (DvcServer.close(0x12345, 2), 5),
        ]

        var dropped = 0
        for (pdu, minimum) in examples {
            for length in 0..<minimum {
                channels.receive(Array(pdu[0..<length]))
                dropped += 1
            }
        }

        wire.nothing()
        XCTAssertTrue(test.takeEvents().isEmpty)
        XCTAssertEqual(wire.log.count, dropped)

        // A create request cut inside its name can be answered, and is: with a refusal.
        let create = DvcServer.create(0x23456, "testdvc", 2)
        for length in 5..<create.count {
            channels.receive(Array(create[0..<length]))
            ChannelHex.same("12 56 34 02 00 01 00 00 c0", wire.one())
        }

        // Commands nobody defined, and the two of the soft sync this client has no use for.
        wire.clearLog()
        for command: UInt8 in [0x00, 0x80, 0x90, 0xA0, 0xF0] {
            channels.receive([command, 0x03, 0x00, 0x00, 0x00, 0x00])
        }

        wire.nothing()
        XCTAssertEqual(wire.log.count, 5)

        // The channel is as it was.
        channels.receive(DvcServer.data(0x12345, [4, 2], 2))
        ChannelHex.same("04 02", ChannelBytes.single(test.messages))
    }

    func testDataThatDoesNotFitItsMessageIsDropped() throws {
        let (channels, wire, test) = try started()

        // More in the first piece than the message is long.
        channels.receive(DvcServer.dataFirst(3, 2, [1, 2, 3] as [UInt8]))

        // More in a later piece than is left of the message.
        channels.receive(DvcServer.dataFirst(3, 4, [1, 2] as [UInt8]))
        channels.receive(DvcServer.data(3, [3, 4, 5]))

        // A new message before the one under way was finished.
        channels.receive(DvcServer.dataFirst(3, 4, [1, 2] as [UInt8]))
        channels.receive(DvcServer.dataFirst(3, 3, [7, 8] as [UInt8]))
        channels.receive(DvcServer.data(3, [9]))

        // Data for channels that are not open.
        channels.receive(DvcServer.data(4, [1]))
        channels.receive(DvcServer.dataFirst(4, 100, [1] as [UInt8]))

        ChannelHex.same("07 08 09", ChannelBytes.single(test.messages))
        XCTAssertEqual(wire.log.count, 5)
        wire.nothing()
    }

    // C#: nothing of the message too long is allocated (GC.GetAllocatedBytesForCurrentThread); here nothing is set aside.
    func testAMessageLongerThan16MBPassesByWhole() throws {
        let (channels, wire, test) = try started()

        // Announced with a byte too many, and then really sent: its pieces must not be taken for messages of
        // their own.
        let total = DynamicChannels.maxMessageLength + 1
        let first = DvcServer.dataFirst(3, UInt32(total), [UInt8](repeating: 0, count: 1594), 0, 2)
        let full = DvcServer.data(3, [UInt8](repeating: 0, count: 1598))
        let rest = (total - 1594) % 1598
        let last = DvcServer.data(3, [UInt8](repeating: 0, count: rest))
        channels.receive(first)
        for _ in 0..<((total - 1594) / 1598) {
            channels.receive(full)
            XCTAssertEqual(channels.reservedCapacity, 0)
        }

        channels.receive(last)

        // Nothing of it was kept, not even for a moment.
        XCTAssertTrue(test.messages.isEmpty)
        XCTAssertEqual(wire.log.count, 1)

        // What comes after it is a message again.
        channels.receive(DvcServer.data(3, [1, 2, 3]))
        ChannelHex.same("01 02 03", ChannelBytes.single(test.messages))

        // The longest message that is taken.
        var longest = [UInt8](repeating: 0, count: DynamicChannels.maxMessageLength)
        longest[longest.count - 1] = 0x55
        channels.receive(DvcServer.dataFirst(3, UInt32(longest.count), longest[0..<1594], 0, 2))
        var sent = 1594
        while sent < longest.count {
            channels.receive(DvcServer.data(3, longest[sent..<min(sent + 1598, longest.count)]))
            sent += 1598
        }

        XCTAssertEqual(test.messages.count, 2)
        XCTAssertEqual(test.messages[1].count, longest.count)
        XCTAssertEqual(test.messages[1].last, 0x55)
    }

    func testAnAnnouncedLengthReservesNothingUntilTheBytesArrive() throws {
        let (channels, _, test) = try started()

        // A server that announces 16 MB a thousand times and sends a byte each time.
        for _ in 0..<1000 {
            channels.receive(DvcServer.dataFirst(3, UInt32(DynamicChannels.maxMessageLength), [1] as [UInt8], 0, 2))

            // 64 KB at the most (80 with the allocator's rounding, as C# allows), and nothing like 16 MB.
            XCTAssertLessThanOrEqual(channels.reservedCapacity, 80 * 1024)  // the buffer's real capacity; C#: 80 KB a buffer
        }

        XCTAssertTrue(test.messages.isEmpty)
    }

    func testACreateRequestThatCannotBeServedIsRefused() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let test = RecordingChannel("testdvc")
        try channels.register(test)
        channels.receive(DvcServer.capabilities(2))
        _ = wire.take()

        // A name without its terminator, no name at all, a name longer than any listener's.
        channels.receive([0x10, 0x05, UInt8(ascii: "t"), UInt8(ascii: "e")])
        ChannelHex.same("10 05 01 00 00 c0", wire.one())
        channels.receive([0x10, 0x05, 0x00])
        ChannelHex.same("10 05 01 00 00 c0", wire.one())
        channels.receive(DvcServer.create(5, String(repeating: "n", count: 257)))
        ChannelHex.same("10 05 01 00 00 c0", wire.one())

        // The name is compared as it is written.
        channels.receive(DvcServer.create(5, "TESTDVC"))
        ChannelHex.same("10 05 01 00 00 c0", wire.one())

        // A listener serves one channel at a time.
        channels.receive(DvcServer.create(5, "testdvc"))
        ChannelHex.same("10 05 00 00 00 00", wire.one())
        channels.receive(DvcServer.create(6, "testdvc"))
        ChannelHex.same("10 06 01 00 00 c0", wire.one())

        XCTAssertEqual(test.takeEvents(), ["opened"])
        XCTAssertEqual(wire.log.count, 5)
    }

    func testAnIdTheServerUsesAgainClosesWhatHadIt() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let first = RecordingChannel("first")
        let second = RecordingChannel("second")
        try channels.register(first)
        try channels.register(second)
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(3, "first"))
        channels.receive(DvcServer.dataFirst(3, 10, [1, 2] as [UInt8]))
        _ = wire.take()

        // The server would not hand out an id twice: it has forgotten the first channel.
        channels.receive(DvcServer.create(3, "second"))
        ChannelHex.same("10 03 00 00 00 00", wire.one())
        XCTAssertEqual(first.takeEvents(), ["opened", "closed"])
        XCTAssertEqual(second.takeEvents(), ["opened"])
        XCTAssertNil(first.send)

        // Nothing of the half message of the first channel reaches the second.
        channels.receive(DvcServer.data(3, [5, 6]))
        ChannelHex.same("05 06", ChannelBytes.single(second.messages))

        // The same listener under the same id: closed and opened again.
        channels.receive(DvcServer.create(3, "second"))
        ChannelHex.same("10 03 00 00 00 00", wire.one())
        XCTAssertEqual(second.takeEvents(), ["message 2", "closed", "opened"])
        try second.send!([1])
        ChannelHex.same("30 03 01", wire.one())
    }

    // FreeRDP's client answers with its capabilities when a server opens a channel without having asked.
    func testAServerThatOpensChannelsWithoutAskingForCapabilitiesGetsThemAnyway() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        try channels.register(RecordingChannel("testdvc"))

        channels.receive(ChannelHex.bytes(createRequest))

        let sent = wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same(capabilitiesResponse, sent[0])
        ChannelHex.same(createResponse, sent[1])

        // Asked later after all, the client answers as usual.
        channels.receive(DvcServer.capabilities(1))
        ChannelHex.same("50 00 01 00", wire.one())
    }

    func testTheSessionEndingClosesEveryChannel() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let first = RecordingChannel("first")
        let second = RecordingChannel("second")
        let third = RecordingChannel("third")
        try channels.register(first)
        try channels.register(second)
        try channels.register(third)
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(1, "first"))
        channels.receive(DvcServer.create(2, "second"))
        _ = wire.take()

        channels.closed()

        XCTAssertEqual(first.takeEvents(), ["opened", "closed"])
        XCTAssertEqual(second.takeEvents(), ["opened", "closed"])
        XCTAssertTrue(third.takeEvents().isEmpty)
        XCTAssertNil(first.send)
        XCTAssertEqual(channels.version, 0)
        wire.nothing()

        // The same object serves the next session.
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(1, "third"))
        XCTAssertEqual(wire.take().count, 2)
        XCTAssertEqual(third.takeEvents(), ["opened"])
    }

    private final class Faulty: DynamicChannel {
        override var name: String { "faulty" }

        override func receive(_ message: [UInt8]) throws { throw ChannelTestError("cannot read") }

        override func opened() throws { throw ChannelTestError("cannot open") }

        override func closed() throws { throw ChannelTestError("cannot close") }
    }

    func testAListenerThatThrowsIsReportedAndTakesNothingWithIt() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let test = RecordingChannel("testdvc")
        try channels.register(Faulty())
        try channels.register(test)
        channels.receive(DvcServer.capabilities(2))

        channels.receive(DvcServer.create(1, "faulty"))
        channels.receive(DvcServer.data(1, [1]))
        channels.receive(DvcServer.close(1))
        channels.receive(DvcServer.create(2, "testdvc"))
        channels.receive(DvcServer.data(2, [1]))

        XCTAssertEqual(wire.log.map { line in String(line[line.range(of: ": ", options: .backwards)!.upperBound...]) }, [
            "cannot open", "cannot read", "cannot close",
        ])
        XCTAssertEqual(test.takeEvents(), ["opened", "message 1"])
        XCTAssertEqual(wire.take().count, 4)
    }

    func testAListenerLogsThroughTheChannelItIsRegisteredWith() throws {
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let display = DisplayControlChannel()
        var own: [String] = []
        let other = OwnLogChannel { own.append($0) }
        try channels.register(display)
        try channels.register(other)

        display.receive([1, 2, 3])
        other.receive([1, 2, 3])

        // A listener without a log gets the one of the static channel; one that has its own keeps it.
        XCTAssertTrue(ChannelBytes.single(wire.log)?.hasPrefix(DisplayControlChannel.channelName + ": ") ?? false)
        XCTAssertEqual(ChannelBytes.single(own), "own: got 3")
    }

    private final class OwnLogChannel: DynamicChannel {
        init(_ log: @escaping (String) -> Void) {
            super.init()
            self.log = log
        }

        override var name: String { "own" }

        override func receive(_ message: [UInt8]) { report("got \(message.count)") }
    }

    func testListenersNeedANameOfTheirOwn() throws {
        let channels = DynamicChannels()
        try channels.register(RecordingChannel("testdvc"))

        XCTAssertThrowsError(try channels.register(RecordingChannel("testdvc")))
        XCTAssertThrowsError(try channels.register(RecordingChannel("")))
        XCTAssertThrowsError(try channels.register(RecordingChannel("a\0b")))
        XCTAssertThrowsError(try channels.register(RecordingChannel("Grüße €")))
        XCTAssertThrowsError(try channels.register(RecordingChannel(String(repeating: "n", count: 257))))
        // C#: Register(null) and Close(null) throw ArgumentNullException - there is no null channel in Swift.
        try channels.register(RecordingChannel(String(repeating: "n", count: 256)))
    }

    func testTheOptionsAskForNoCompression() {
        let channels = DynamicChannels()

        XCTAssertEqual(channels.name, "drdynvc")
        XCTAssertEqual(channels.options, 0xC000_0000)
    }

    // The listener's send is called from several threads at once while the session's thread takes fragmented
    // data for the same channel. The fragments of one message must stay together, and nothing may hang.
    func testSendsFromManyThreadsDoNotMixTheirFragments() throws {
        let workers = 6
        let rounds = 150
        let channels = DynamicChannels()
        let sent = ChannelWire()
        let test = RecordingChannel("testdvc")
        channels.send = { sent.add($0) }
        try channels.register(test)
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(3, "testdvc"))
        _ = sent.take()

        let session = pattern(5000)
        DispatchQueue.concurrentPerform(iterations: workers + 1) { worker in
            if worker == workers {
                // The session's thread.
                for _ in 0..<rounds {
                    for pdu in DvcServer.message(3, session) {
                        channels.receive(pdu)
                    }
                }
                return
            }

            for _ in 0..<rounds {
                // Every message says who sent it, in every byte.
                try? test.send?([UInt8](repeating: UInt8(worker + 1), count: 2000 + worker * 700))
            }
        }

        let messages = DvcServer.messages(sent.take(), 3)
        XCTAssertEqual(messages.count, workers * rounds)
        for message in messages {
            XCTAssertEqual(message.count, 2000 + (Int(message[0]) - 1) * 700)
            XCTAssertTrue(message.allSatisfy { $0 == message[0] })
        }
        XCTAssertEqual(test.messages.count, rounds)
        XCTAssertTrue(test.messages.allSatisfy { $0 == session })
    }
}

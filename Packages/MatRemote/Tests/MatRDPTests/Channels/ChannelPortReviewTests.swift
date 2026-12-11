import XCTest
@testable import MatRDP

// Not from Matgate: what the review of the Swift port added - the places where Swift differs from C# (references counted instead of a
// garbage collector, conversions that trap instead of wrapping), and the part of a C# test that a Swift String cannot say as it is.
final class ChannelPortReviewTests: XCTestCase {
    // As in C#, an open channel's send keeps its manager (DynamicChannelTests drop the manager and send through the listener). Without a
    // garbage collector that is a cycle through the list of listeners: each way a channel stops being open must break it, or a session
    // would leak its manager and every listener with it.
    func testEveryWayAChannelEndsLetsGoOfTheManager() throws {
        let endings: [(String, (DynamicChannels, RecordingChannel) -> Void)] = [
            ("the session ends", { channels, _ in channels.closed() }),
            ("the client closes it", { channels, test in XCTAssertTrue(channels.close(test)) }),
            ("the server closes it", { channels, _ in channels.receive(DvcServer.close(3)) }),
            ("the server gives its id to another", { channels, _ in channels.receive(DvcServer.create(3, "nobody")) }),
        ]
        for (ending, end) in endings {
            let test = RecordingChannel("testdvc")
            weak var released: DynamicChannels?
            do {
                let channels = DynamicChannels()
                channels.send = { _ in }
                channels.log = { _ in }
                try channels.register(test)
                channels.receive(DvcServer.capabilities(2))
                channels.receive(DvcServer.create(3, "testdvc"))
                XCTAssertNotNil(test.send, ending)
                released = channels
                end(channels, test)
            }

            XCTAssertNil(test.send, ending)
            XCTAssertNil(released, "\(ending): the manager is still kept")
        }
    }

    // A count of any width from the wire is compared, not converted: Int64(UInt64.max) would trap.
    func testTheReaderRefusesCountsBeyondWhatAnIntHolds() {
        var reader = ChannelByteReader([1, 2, 3, 4])
        XCTAssertNil(reader.bytes(UInt64.max))
        XCTAssertFalse(reader.skip(UInt64.max))
        XCTAssertNil(reader.bytes(-1))
        XCTAssertFalse(reader.skip(Int64.min))
        XCTAssertEqual(reader.bytes(UInt64(2)), [1, 2])
        XCTAssertTrue(reader.skip(UInt8(2)))
        XCTAssertEqual(reader.remaining, 0)
    }

    // The writer copies a collection in one piece, slices included, and fills the message exactly.
    func testTheWriterCopiesSlicesWhole() {
        let data: [UInt8] = [9, 8, 7, 6, 5]
        let written = ChannelByteWriter(6).u8(1).bytes(data[1..<4]).bytes([UInt8]()).u16(0x0302).toArray()
        XCTAssertEqual(written, [1, 8, 7, 6, 2, 3])
    }

    // ClipboardHelperTests.Text_that_is_not_quite_text_still_decodes encodes "a\uD800b" and expects U+FFFD for the lone half. A Swift
    // String cannot hold that half - it is U+FFFD already - so what goes out is checked with the character itself.
    func testWhatGoesOutIsTextToo() {
        ChannelHex.same("61 00 fd ff 62 00 00 00", ClipboardText.encode("a\u{FFFD}b"))
        XCTAssertEqual(String(decoding: [0x61, 0xD800, 0x62] as [UInt16], as: UTF16.self), "a\u{FFFD}b")
    }
}

import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/ClipboardConversationTests.cs: whole clipboard conversations through the public API, against a server
// that says what the test scripts.
//
// C# events take several handlers (+=); a Swift event is one closure, so where a test adds a handler to the ClipClient's recording one, the
// new closure calls the recording one first.
final class ClipboardConversationTests: XCTestCase {
    private let text: UInt32 = 13
    private let dib: UInt32 = 8
    private let allFlags: UInt32 = 0x3E
    private let fourGigabytes: Int64 = 4 * 1024 * 1024 * 1024

    // A FILEDESCRIPTORW written out by hand: 592 bytes, the fields where MS-RDPECLIP 2.2.5.2.3.1 puts them.
    private func descriptor(_ name: String, _ size: UInt64, _ attributes: UInt32, _ flags: UInt32 = 0x4044) -> [UInt8] {
        var entry = [UInt8](repeating: 0, count: 592)
        entry.replaceSubrange(0..<4, with: B.le32(flags))
        entry.replaceSubrange(36..<40, with: B.le32(attributes))
        entry.replaceSubrange(64..<68, with: B.le32(UInt32(size >> 32)))
        entry.replaceSubrange(68..<72, with: B.le32(UInt32(truncatingIfNeeded: size)))
        let encoded = B.unicode(name)
        entry.replaceSubrange(72..<72 + encoded.count, with: encoded)
        return entry
    }

    private func first32(_ message: [UInt8]) -> UInt32 { B.read32(ClipServer.parse(message).body, 0) }

    func testTextCopiedOnTheServerAndPastedHere() {
        let client = ClipClient.started()

        client.channel.receive(ClipServer.longFormatList((text, nil), (16, nil), (1, nil), (7, nil)))
        var (type, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual([Int(type), Int(flags), body.count], [Int(ClipServer.formatListResponseType), Int(ClipServer.ok), 0])
        XCTAssertEqual(client.takeEvents(), ["formats 13,16,1,7"])

        client.channel.requestData(text)
        (type, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual([type, flags], [ClipServer.dataRequestType, 0])
        XCTAssertEqual(B.read32(body, 0), text)

        client.channel.receive(ClipServer.dataResponse(B.unicode("Grüße aus Köln\r\nzweite Zeile €\0")))
        XCTAssertEqual(ClipboardText.decode((ChannelBytes.single(client.data) ?? nil) ?? []), "Grüße aus Köln\nzweite Zeile €")
        client.wire.nothing()
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testTextCopiedHereAndPastedOnTheServer() throws {
        let client = ClipClient.started()

        try client.channel.announceFormats([ClipFormat(text)])
        var (type, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual([type, flags], [ClipServer.formatListType, 0])
        ChannelHex.same("0d 00 00 00 00 00", body)

        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.dataRequest(text))
        XCTAssertEqual(client.takeEvents(), ["acknowledged True", "requested 13"])

        client.channel.sendData(ClipboardText.encode("eine Zeile\nnoch eine"))
        (type, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual([type, flags], [ClipServer.dataResponseType, ClipServer.ok])
        XCTAssertEqual(B.unicodeString(body), "eine Zeile\r\nnoch eine\0")
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testAPictureInBothDirections() throws {
        // 2 x 2 pixels, 24 bits, bottom-up, rows padded to four bytes.
        let picture = ChannelHex.bytes("""
            28 00 00 00 02 00 00 00 02 00 00 00 01 00 18 00
            00 00 00 00 10 00 00 00 13 0b 00 00 13 0b 00 00
            00 00 00 00 00 00 00 00
            ff 00 00 00 ff 00 00 00
            00 00 ff ff ff ff 00 00
            """)
        let client = ClipClient.started()

        // From the server: the data becomes a .bmp file whose header points behind the 40 bytes of the DIB's.
        client.channel.receive(ClipServer.longFormatList((dib, nil), (17, nil), (2, nil)))
        client.channel.requestData(dib)
        client.channel.receive(ClipServer.dataResponse(picture))
        let bmp = DeviceIndependentBitmap.toBmp((ChannelBytes.single(client.data) ?? nil) ?? [])
        XCTAssertNotNil(bmp)
        ChannelHex.same("42 4d 46 00 00 00 00 00 00 00 36 00 00 00", bmp?[0..<14])
        ChannelHex.same(picture, bmp?[14...])
        _ = client.wire.take()

        // To the server: the .bmp file a browser made loses its file header again.
        try client.channel.announceFormats([ClipFormat(dib)])
        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.dataRequest(dib))
        _ = client.wire.take()
        client.channel.sendData(DeviceIndependentBitmap.fromBmp(bmp ?? []))
        let (_, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual(flags, ClipServer.ok)
        ChannelHex.same(picture, body)
    }

    func testFilesCopiedOnTheServerAreReadHere() throws {
        let client = ClipClient.started()
        let size = fourGigabytes + 5000
        let list = B.le32(3) + descriptor("big.iso", UInt64(size), 0x20) + descriptor("Folder", 0, 0x10) + descriptor("Folder\\note.txt", 12, 0x80)

        // The server offers files: the list is the data of the format named FileGroupDescriptorW, whatever id
        // the server gave it.
        client.channel.receive(ClipServer.longFormatList((0xC0BC, "FileGroupDescriptorW"), (0xC0BD, "FileContents"), (0xC0AA, "Preferred DropEffect")))
        let format = FileGroupDescriptor.findFormat(ChannelBytes.single(client.remote) ?? [])
        XCTAssertEqual(format, 0xC0BC)
        client.channel.requestData(format ?? 0)
        XCTAssertEqual(first32(client.wire.take()[1]), 0xC0BC)
        client.channel.receive(ClipServer.dataResponse(list))

        let files = FileGroupDescriptor.decode((ChannelBytes.single(client.data) ?? nil) ?? []) ?? []
        XCTAssertEqual(files.map(\.name), ["big.iso", "Folder", "Folder\\note.txt"])
        XCTAssertEqual(files.map(\.size), [size, 0, 12])
        XCTAssertEqual(files.map(\.isDirectory), [false, true, false])
        XCTAssertEqual(FileGroupDescriptor.pathParts(files[2].name), ["Folder", "note.txt"])

        // The list is locked so the files stay readable when the server's clipboard moves on.
        XCTAssertTrue(client.channel.lock(77))
        ChannelHex.same("0a 00 00 00 04 00 00 00 4d 00 00 00", client.wire.one())

        // The size of the first file.
        try client.channel.requestFileSize(1, index: 0, clipDataId: 77)
        ChannelHex.same("""
            08 00 00 00 1c 00 00 00 01 00 00 00 00 00 00 00
            01 00 00 00 00 00 00 00 00 00 00 00 08 00 00 00
            4d 00 00 00
            """, client.wire.one())
        client.channel.receive(ClipServer.fileResponse(1, B.le64(UInt64(size))))
        XCTAssertEqual(ClipboardChannel.fileSize(client.files[0].data), size)

        // Its start.
        try client.channel.requestFileRange(2, index: 0, offset: 0, count: 65536, clipDataId: 77)
        var body = ClipServer.parse(client.wire.one()).body
        XCTAssertEqual((0..<7).map { B.read32(body, $0 * 4) }, [2, 0, 2, 0, 0, 65536, 77])
        client.channel.receive(ClipServer.fileResponse(2, [UInt8](repeating: 0, count: 65536)))
        XCTAssertEqual(client.files[1].data?.count, 65536)

        // Beyond four gigabytes the position needs both of its halves.
        let offset = fourGigabytes + 4096
        try client.channel.requestFileRange(3, index: 0, offset: offset, count: 65536, clipDataId: 77)
        body = ClipServer.parse(client.wire.one()).body
        XCTAssertEqual((0..<7).map { B.read32(body, $0 * 4) }, [3, 0, 2, 4096, 1, 65536, 77])

        // The file ends 904 bytes after that position: the answer is as short as that.
        let tail = (0..<Int(size - offset)).map { UInt8(truncatingIfNeeded: $0) }
        client.channel.receive(ClipServer.fileResponse(3, tail))
        ChannelHex.same(tail, client.files[2].data)
        XCTAssertEqual(tail.count, 904)

        // A file inside the copied folder.
        try client.channel.requestFileRange(4, index: 2, offset: 0, count: 12, clipDataId: 77)
        _ = client.wire.take()
        client.channel.receive(ClipServer.fileResponse(4, Array("Hello, note!".utf8)))
        XCTAssertEqual(client.files[3].data.map { String(decoding: $0, as: UTF8.self) }, "Hello, note!")

        XCTAssertTrue(client.channel.unlock(77))
        ChannelHex.same("0b 00 00 00 04 00 00 00 4d 00 00 00", client.wire.one())
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testFilesCopiedHereAreReadByTheServer() throws {
        let client = ClipClient.started()
        let size = fourGigabytes + 10
        let written = ISO8601DateFormatter().date(from: "2026-11-16T09:30:00Z")!
        let files = [
            ClipFile(name: "Bericht.pdf", size: 1234, lastWriteTime: written),
            ClipFile(name: "Fotos", size: 0, isDirectory: true),
            ClipFile(name: "Fotos/Hafen.jpg", size: size),
        ]

        try client.channel.announceFormats([ClipFormat(FileGroupDescriptor.defaultFormatId, FileGroupDescriptor.formatName)])
        ChannelHex.same(ClipServer.longFormatList((0xC0D0, "FileGroupDescriptorW")), client.wire.one())
        client.channel.receive(ClipServer.formatListResponse(true))

        // The server pastes: first the list ...
        client.channel.receive(ClipServer.dataRequest(0xC0D0))
        XCTAssertEqual(client.takeEvents(), ["acknowledged True", "requested 49360"])
        client.channel.sendData(try FileGroupDescriptor.encode(files))
        let list = ClipServer.parse(client.wire.one()).body
        XCTAssertEqual(list.count, 4 + 3 * 592)
        XCTAssertEqual(B.read32(list, 0), 3)

        // ... which says, entry by entry: attributes, size and progress - and the time where there is one.
        XCTAssertEqual((0..<3).map { B.read32(list, 4 + $0 * 592) }, [0x4064, 0x4044, 0x4044])
        XCTAssertEqual((0..<3).map { B.read32(list, 4 + $0 * 592 + 36) }, [0x80, 0x10, 0x80])
        XCTAssertEqual(Int64(bitPattern: B.read64(list, 4 + 56)), FileGroupDescriptor.fileTime(from: written))
        XCTAssertEqual([B.read32(list, 4 + 64), B.read32(list, 4 + 68)], [0, 1234])
        XCTAssertEqual([B.read32(list, 4 + 2 * 592 + 64), B.read32(list, 4 + 2 * 592 + 68)], [1, 10])
        XCTAssertEqual(B.unicodeString(list[(4 + 2 * 592 + 72)..<(4 + 2 * 592 + 72 + 30)]), "Fotos\\Hafen.jpg")
        XCTAssertTrue(list[(4 + 2 * 592 + 72 + 30)..<(4 + 2 * 592 + 72 + 520)].allSatisfy { $0 == 0 })

        // ... then the lock, a size and two ranges, one of them behind the fourth gigabyte.
        client.channel.receive(ClipServer.lock(5))
        client.channel.receive(ClipServer.fileSizeRequest(11, 2, 5))
        client.channel.receive(ClipServer.fileRangeRequest(12, 0, 0, 1234, 5))
        client.channel.receive(ClipServer.fileRangeRequest(13, 2, UInt64(fourGigabytes) + 4, 65536, 5))
        XCTAssertEqual(client.takeEvents(), [
            "locked 5",
            "file 11 size of 2",
            "file 12 range of 0 at 0 for 1234",
            "file 13 range of 2 at 4294967300 for 65536",
        ])
        XCTAssertEqual(
            client.fileRequests[2], FileContentsRequest(streamId: 13, index: 2, isSizeRequest: false, offset: fourGigabytes + 4, count: 65536, clipDataId: 5))
        client.wire.nothing()

        // The answers may come in any order: the stream id says which request each belongs to.
        client.channel.sendFileContents(13, [1, 2, 3, 4, 5, 6])
        ChannelHex.same("09 00 01 00 0a 00 00 00 0d 00 00 00 01 02 03 04 05 06", client.wire.one())
        try client.channel.sendFileSize(11, size)
        ChannelHex.same("09 00 01 00 0c 00 00 00 0b 00 00 00 0a 00 00 00 01 00 00 00", client.wire.one())
        client.channel.sendFileContents(12, [UInt8](repeating: 0, count: 1234))
        XCTAssertEqual(client.wire.one().count, 8 + 4 + 1234)

        client.channel.receive(ClipServer.unlock(5))
        XCTAssertEqual(client.takeEvents(), ["unlocked 5"])
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testRefusalsInBothDirections() throws {
        let client = ClipClient.started()

        // The server refuses to deliver.
        client.channel.receive(ClipServer.longFormatList((text, nil), (0xC0BC, "FileGroupDescriptorW")))
        client.channel.requestData(text)
        client.channel.receive(ClipServer.dataResponse(nil))
        try client.channel.requestFileRange(9, index: 0, offset: 0, count: 100)
        client.channel.receive(ClipServer.fileResponse(9, nil))
        XCTAssertEqual(client.takeEvents(), ["formats 13,49340=FileGroupDescriptorW", "data refused", "contents 9 refused"])
        _ = client.wire.take()

        // This side refuses to deliver: a refusal carries no data.
        try client.channel.announceFormats([ClipFormat(text), ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        client.channel.receive(ClipServer.formatListResponse(true))
        _ = client.wire.take()
        client.channel.receive(ClipServer.dataRequest(text))
        client.channel.sendData(nil)
        ChannelHex.same("05 00 02 00 00 00 00 00", client.wire.one())
        client.channel.receive(ClipServer.fileRangeRequest(3, 0, 0, 100))
        client.channel.sendFileContents(3, nil)
        ChannelHex.same("09 00 02 00 04 00 00 00 03 00 00 00", client.wire.one())
        client.channel.receive(ClipServer.fileSizeRequest(4, 0))
        client.channel.sendFileContents(4, nil)
        ChannelHex.same("09 00 02 00 04 00 00 00 04 00 00 00", client.wire.one())
    }

    // MS-RDPECLIP 3.1.5.2.4: after a format list the server refused, its requests are answered with a failure.
    func testARefusedFormatListRefusesWhatTheServerAsksAfterwards() throws {
        let client = ClipClient.started()
        try client.channel.announceFormats([ClipFormat(text)])
        _ = client.wire.take()

        client.channel.receive(ClipServer.formatListResponse(false))
        client.channel.receive(ClipServer.dataRequest(text))
        client.channel.receive(ClipServer.fileSizeRequest(1, 0))
        let sent = client.wire.take()
        ChannelHex.same("05 00 02 00 00 00 00 00", sent.first)
        ChannelHex.same("09 00 02 00 04 00 00 00 01 00 00 00", sent.last)
        XCTAssertEqual(client.takeEvents(), ["acknowledged False"])

        // A list the server takes puts things right again.
        try client.channel.announceFormats([ClipFormat(text)])
        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.dataRequest(text))
        XCTAssertEqual(client.takeEvents(), ["acknowledged True", "requested 13"])
    }

    func testOnlyOneDataRequestIsOnTheWireAndTheAnswersComeInOrder() {
        let client = ClipClient.started()
        client.channel.receive(ClipServer.longFormatList((text, nil), (dib, nil), (1, nil)))
        _ = client.wire.take()

        client.channel.requestData(text)
        client.channel.requestData(dib)
        client.channel.requestData(1)
        XCTAssertEqual(first32(client.wire.one()), text)

        client.channel.receive(ClipServer.dataResponse([1]))
        XCTAssertEqual(first32(client.wire.one()), dib)

        client.channel.receive(ClipServer.dataResponse([1, 2]))
        XCTAssertEqual(first32(client.wire.one()), 1)

        client.channel.receive(ClipServer.dataResponse([1, 2, 3]))
        client.wire.nothing()
        XCTAssertEqual(client.takeEvents(), ["formats 13,8,1", "data 1", "data 2", "data 3"])

        // An answer nobody waits for is not taken for one.
        client.channel.receive(ClipServer.dataResponse([9, 9]))
        XCTAssertTrue(client.takeEvents().isEmpty)
        XCTAssertEqual(client.wire.log.count, 1)
    }

    func testRequestsForWhatTheServerNoLongerOffersAreAnsweredWithoutAsking() {
        let client = ClipClient.started()
        client.channel.receive(ClipServer.longFormatList((text, nil), (dib, nil)))
        _ = client.wire.take()
        client.events.removeAll()

        client.channel.requestData(text)
        client.channel.requestData(dib)
        client.channel.requestData(4711)
        _ = client.wire.take()

        // The server copies something else while the first request is under way; the application asks for
        // the new text at once.
        client.channel.receive(ClipServer.longFormatList((text, nil)))
        client.channel.requestData(text)
        _ = client.wire.take()

        // The first request still gets its answer. The two that waited meant the old announcement (and a
        // format that was never offered): they are refused, in their turn, and the last one goes out.
        client.channel.receive(ClipServer.dataResponse([7]))
        XCTAssertEqual(first32(client.wire.one()), text)
        client.channel.receive(ClipServer.dataResponse([8, 8]))
        XCTAssertEqual(client.takeEvents(), ["formats 13", "data 1", "data refused", "data refused", "data 2"])

        // With nothing under way a request for a format that is not on offer is refused on the spot.
        client.channel.requestData(dib)
        client.wire.nothing()
        XCTAssertEqual(client.takeEvents(), ["data refused"])
    }

    func testMoreWaitingRequestsThanAllowedAreRefused() {
        let client = ClipClient.started()
        client.channel.receive(ClipServer.longFormatList((text, nil)))
        _ = client.wire.take()
        client.events.removeAll()

        for _ in 0..<(ClipboardChannel.maxWaitingRequests + 6) {
            client.channel.requestData(text)
        }

        // One on the wire, 256 waiting, five refused.
        XCTAssertEqual(client.wire.take().count, 1)
        XCTAssertEqual(client.takeEvents(), Array(repeating: "data refused", count: 5))
        XCTAssertEqual(client.wire.log.count, 5)
    }

    // Without a Clipboard Capabilities PDU from the server the defaults apply (MS-RDPECLIP 2.2.2.1.1.1): short
    // format names, no files, no locks - and the client does not send capabilities either (3.2.5.1.2).
    func testAServerWithoutCapabilitiesGetsShortFormatNames() throws {
        let client = ClipClient()
        client.channel.receive(ClipServer.monitorReady())

        // The first format list, empty and on its own.
        ChannelHex.same("02 00 00 00 00 00 00 00", client.wire.one())
        XCTAssertFalse(client.channel.canTransferFiles)
        XCTAssertFalse(client.channel.canLock)
        XCTAssertFalse(client.channel.lock(1))

        // Names in UTF-16 fill at most 15 characters and a terminator.
        try client.channel.announceFormats([ClipFormat(text), ClipFormat(0xC0D0, "FileGroupDescriptorW"), ClipFormat(0xC001, "Kurz")])
        let (_, flags, body) = ClipServer.parse(client.wire.one())
        XCTAssertEqual(flags, 0)
        XCTAssertEqual(body.count, 3 * 36)
        XCTAssertTrue(body[4..<36].allSatisfy { $0 == 0 })
        XCTAssertEqual(B.read32(body, 36), 0xC0D0)
        XCTAssertEqual(B.unicodeString(body[40..<72]), "FileGroupDescri\0")
        XCTAssertEqual(B.unicodeString(body[76..<86]), "Kurz\0")

        // What the server lists in UTF-16 ...
        client.channel.receive(ClipServer.shortFormatList(false, (text, nil), (0xC00B, "Rich Text Format"), (0xC00C, "Ein Name")))
        XCTAssertEqual(client.remote[0], [ClipFormat(text), ClipFormat(0xC00B, "Rich Text Format"), ClipFormat(0xC00C, "Ein Name")])

        // ... or in ASCII, when the header says so.
        client.channel.receive(ClipServer.shortFormatList(true, (1, nil), (0xC00D, "A name of thirty-two characters!"), (0xC00E, "HTML Format")))
        XCTAssertEqual(client.remote[1], [ClipFormat(1), ClipFormat(0xC00D, "A name of thirty-two characters!"), ClipFormat(0xC00E, "HTML Format")])

        // A list that is not a row of 36-byte entries is refused.
        _ = client.wire.take()
        client.channel.receive(ClipServer.message(ClipServer.formatListType, 0, [UInt8](repeating: 0, count: 37)))
        ChannelHex.same("03 00 02 00 00 00 00 00", client.wire.one())

        // Files need the stream capability on both sides.
        try client.channel.requestFileSize(1, index: 0)
        client.wire.nothing()
        XCTAssertEqual(client.events.last, "contents 1 refused")
    }

    func testAServerWithFewCapabilitiesIsOfferedNoMoreThanItHas() {
        var client = ClipClient()
        client.channel.receive(ClipServer.capabilities(ClipboardChannel.longFormatNames | 0x8000))
        client.channel.receive(ClipServer.monitorReady())

        let capabilities = ClipServer.parse(client.wire.take()[0]).body
        XCTAssertEqual(B.read32(capabilities, 12), ClipboardChannel.longFormatNames)
        XCTAssertFalse(client.channel.canTransferFiles)

        // Capabilities without a general set: the defaults again.
        client = ClipClient()
        client.channel.receive(ClipServer.message(ClipServer.capabilitiesType, 0, B.le16(1), B.le16(0), B.le16(9), B.le16(8), [0, 0, 0, 0]))
        client.channel.receive(ClipServer.monitorReady())
        XCTAssertEqual(B.read32(ClipServer.parse(client.wire.take()[0]).body, 12), 0)
    }

    func testAServerThatBecomesReadyAgainStartsOver() throws {
        let client = ClipClient.started()
        try client.channel.announceFormats([ClipFormat(text)])
        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.longFormatList((text, nil), (0xC0BC, "FileGroupDescriptorW")))
        client.channel.requestData(text)
        client.channel.requestData(0xC0BC)
        try client.channel.requestFileRange(5, index: 0, offset: 0, count: 10)
        XCTAssertTrue(client.channel.lock(3))
        client.channel.receive(ClipServer.dataRequest(text))
        _ = client.wire.take()
        client.events.removeAll()

        // The clipboard process of the server was restarted: capabilities and monitor ready come again.
        client.channel.receive(ClipServer.capabilities(allFlags))
        client.channel.receive(ClipServer.monitorReady())

        // What was asked of the old one is over, and the application hears of it before it hears "ready".
        XCTAssertEqual(client.takeEvents(), ["data refused", "data refused", "contents 5 refused", "ready"])

        // The remote side had copied last, so this side's old formats are not announced again.
        let sent = client.wire.take()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(ClipServer.parse(sent[0]).type, ClipServer.capabilitiesType)
        ChannelHex.same("02 00 00 00 00 00 00 00", sent.last)

        // An answer to the old server's question would be an answer to nothing.
        client.channel.sendData([1, 2])
        client.wire.nothing()
        XCTAssertFalse(client.channel.unlock(3))

        // What this side copied last, on the other hand, is announced to a server that starts over.
        try client.channel.announceFormats([ClipFormat(dib)])
        _ = client.wire.take()
        client.channel.receive(ClipServer.monitorReady())
        ChannelHex.same("02 00 00 00 06 00 00 00 08 00 00 00 00 00", client.wire.take().last)
    }

    func testTheSessionEndingAnswersWhatWasUnderWay() throws {
        let client = ClipClient.started()
        client.channel.receive(ClipServer.longFormatList((text, nil)))
        client.channel.requestData(text)
        client.channel.requestData(text)
        try client.channel.requestFileSize(8, index: 0)
        _ = client.wire.take()
        client.events.removeAll()

        client.channel.closed()

        XCTAssertEqual(client.takeEvents(), ["data refused", "data refused", "contents 8 refused"])
        XCTAssertFalse(client.channel.isReady)
        client.wire.nothing()

        // Nothing goes out any more, and every request is answered at once.
        client.channel.requestData(text)
        try client.channel.requestFileRange(9, index: 0, offset: 0, count: 1)
        client.channel.sendData([1])
        try client.channel.announceFormats([ClipFormat(text)])
        client.wire.nothing()
        XCTAssertEqual(client.takeEvents(), ["data refused", "contents 9 refused"])

        // The same object serves the next session; what was announced meanwhile goes out with it.
        client.channel.receive(ClipServer.capabilities(allFlags))
        client.channel.receive(ClipServer.monitorReady())
        let sent = client.wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same("02 00 00 00 06 00 00 00 0d 00 00 00 00 00", sent.last)
    }

    func testFormatListsThatDoNotHoldTogetherAreAnsweredWithAFailure() {
        let client = ClipClient.started()
        let broken: [[UInt8]] = [
            [13, 0, 0],                                   // not even an id
            [13, 0, 0, 0],                                // an id without a name
            [13, 0, 0, 0, 65, 0],                         // a name without its terminator
            [13, 0, 0, 0, 65, 0, 0],                      // half a terminator
            [13, 0, 0, 0, 0, 0, 14],                      // a stray byte after the last entry
            [UInt8](repeating: 0, count: ClipboardChannel.maxFormatListLength + 2),
        ]

        for body in broken {
            client.channel.receive(ClipServer.message(ClipServer.formatListType, 0, body))
            ChannelHex.same("03 00 02 00 00 00 00 00", client.wire.one())
        }

        XCTAssertTrue(client.takeEvents().isEmpty)
        XCTAssertEqual(client.wire.log.count, broken.count)

        // The longest list that is still taken: a megabyte of formats without names.
        client.channel.receive(ClipServer.message(ClipServer.formatListType, 0, [UInt8](repeating: 0, count: ClipboardChannel.maxFormatListLength - 4)))
        ChannelHex.same("03 00 01 00 00 00 00 00", client.wire.one())
        XCTAssertEqual(ChannelBytes.single(client.remote)?.count, (ClipboardChannel.maxFormatListLength - 4) / 6)
    }

    func testRequestsOfTheServerThatMakeNoSenseAreRefusedBeforeTheApplicationSeesThem() throws {
        let client = ClipClient.started()
        try client.channel.announceFormats([ClipFormat(text), ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        client.channel.receive(ClipServer.formatListResponse(true))
        _ = client.wire.take()
        client.events.removeAll()

        // A format that was never announced, and a request too short to name one.
        client.channel.receive(ClipServer.dataRequest(dib))
        client.channel.receive(ClipServer.message(ClipServer.dataRequestType, 0, [13, 0]))
        for message in client.wire.take() {
            ChannelHex.same("05 00 02 00 00 00 00 00", message)
        }

        // File requests: a negative index, neither size nor range, both at once, a position no file has,
        // more than is served at a time, and a request that ends after its stream id.
        let refused = "09 00 02 00 04 00 00 00 07 00 00 00"
        client.channel.receive(ClipServer.fileSizeRequest(7, -1))
        ChannelHex.same(refused, client.wire.one())
        client.channel.receive(ClipServer.message(ClipServer.fileRequestType, 0, B.le32(7), [0, 0, 0, 0], B.le32(0), [UInt8](repeating: 0, count: 12)))
        ChannelHex.same(refused, client.wire.one())
        client.channel.receive(ClipServer.message(ClipServer.fileRequestType, 0, B.le32(7), [0, 0, 0, 0], B.le32(3), [UInt8](repeating: 0, count: 12)))
        ChannelHex.same(refused, client.wire.one())
        client.channel.receive(ClipServer.fileRangeRequest(7, 0, 0x8000_0000_0000_0000, 10))
        ChannelHex.same(refused, client.wire.one())
        client.channel.receive(ClipServer.fileRangeRequest(7, 0, 0, UInt32(ClipboardChannel.maxRangeServed + 1)))
        ChannelHex.same(refused, client.wire.one())
        client.channel.receive(ClipServer.message(ClipServer.fileRequestType, 0, B.le32(7), [UInt8](repeating: 0, count: 10)))
        ChannelHex.same(refused, client.wire.one())

        // Without a stream id there is nobody to answer.
        client.channel.receive(ClipServer.message(ClipServer.fileRequestType, 0, [7, 0]))
        client.wire.nothing()

        XCTAssertTrue(client.takeEvents().isEmpty)
        XCTAssertEqual(client.wire.log.count, 9)

        // The largest range that is passed on.
        client.channel.receive(ClipServer.fileRangeRequest(7, 0, UInt64(Int64.max), UInt32(ClipboardChannel.maxRangeServed)))
        XCTAssertEqual(
            ChannelBytes.single(client.fileRequests),
            FileContentsRequest(streamId: 7, index: 0, isSizeRequest: false, offset: Int64.max, count: ClipboardChannel.maxRangeServed, clipDataId: nil))
    }

    func testAFloodOfRequestsStopsAtTheApplication() throws {
        let client = ClipClient.started()
        try client.channel.announceFormats([ClipFormat(text), ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        client.channel.receive(ClipServer.formatListResponse(true))
        _ = client.wire.take()
        client.events.removeAll()

        for i in 0..<1000 {
            client.channel.receive(ClipServer.dataRequest(text))
            client.channel.receive(ClipServer.fileSizeRequest(UInt32(i % 10), 0))
        }

        // 16 data requests and 64 file requests wait for the application; the rest got its refusal at once.
        XCTAssertEqual(client.takeEvents().count, 16 + ClipboardChannel.maxFileRequests)
        XCTAssertEqual(client.wire.take().count, 2000 - 16 - ClipboardChannel.maxFileRequests)

        // Answering makes room again.
        client.channel.sendData(nil)
        try client.channel.sendFileSize(3, 1)
        _ = client.wire.take()
        client.channel.receive(ClipServer.dataRequest(text))
        client.channel.receive(ClipServer.fileSizeRequest(3, 0))
        XCTAssertEqual(client.takeEvents(), ["requested 13", "file 3 size of 0"])
        client.wire.nothing()
    }

    func testAnswersTheApplicationGetsWrongDoNotReachTheServerAsTheyAre() throws {
        let client = ClipClient.started()
        try client.channel.announceFormats([ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        client.channel.receive(ClipServer.formatListResponse(true))
        _ = client.wire.take()

        // Nothing was asked.
        client.channel.sendData([1])
        client.channel.sendFileContents(1, [1])
        try client.channel.sendFileSize(1, 5)
        client.wire.nothing()

        // Contents for a size request and a size for a range request would be misread: refused instead.
        client.channel.receive(ClipServer.fileSizeRequest(1, 0))
        client.channel.sendFileContents(1, [1, 2, 3])
        ChannelHex.same("09 00 02 00 04 00 00 00 01 00 00 00", client.wire.one())
        client.channel.receive(ClipServer.fileRangeRequest(2, 0, 0, 4))
        try client.channel.sendFileSize(2, 99)
        ChannelHex.same("09 00 02 00 04 00 00 00 02 00 00 00", client.wire.one())

        // More than the server asked for is cut to what it asked for.
        client.channel.receive(ClipServer.fileRangeRequest(3, 0, 0, 4))
        client.channel.sendFileContents(3, [1, 2, 3, 4, 5, 6])
        ChannelHex.same("09 00 01 00 08 00 00 00 03 00 00 00 01 02 03 04", client.wire.one())

        XCTAssertThrowsError(try client.channel.sendFileSize(4, -1))
        XCTAssertEqual(client.wire.log.count, 6)
    }

    func testFileRequestsThisSideCannotMakeAreAnsweredAtOnce() throws {
        // A server without huge-file support and without locks.
        let client = ClipClient.started(ClipboardChannel.longFormatNames | ClipboardChannel.streamFileClip | ClipboardChannel.noFilePaths)

        try client.channel.requestFileRange(1, index: -1, offset: 0, count: 10)
        try client.channel.requestFileRange(2, index: 0, offset: -1, count: 10)
        try client.channel.requestFileRange(3, index: 0, offset: 0, count: 0)
        try client.channel.requestFileRange(4, index: 0, offset: 0, count: ClipboardChannel.maxRangeRequest + 1)
        try client.channel.requestFileRange(5, index: 0, offset: 0x8000_0000, count: 10)
        try client.channel.requestFileRange(6, index: 0, offset: 0, count: 10, clipDataId: 99)
        client.wire.nothing()
        XCTAssertEqual(client.takeEvents(), (1...6).map { "contents \($0) refused" })

        // Below two gigabytes such a server is asked.
        try client.channel.requestFileRange(7, index: 0, offset: 0x7FFF_FFFF, count: ClipboardChannel.maxRangeRequest)
        XCTAssertEqual(client.wire.one().count, 32)

        // A stream id that is taken would make two answers indistinguishable.
        XCTAssertThrowsError(try client.channel.requestFileSize(7, index: 0))

        // No more than 64 at a time.
        for stream in UInt32(100)..<UInt32(100 + ClipboardChannel.maxFileRequests) {
            try client.channel.requestFileSize(stream, index: 0)
        }

        XCTAssertEqual(client.wire.take().count, ClipboardChannel.maxFileRequests - 1)
        XCTAssertEqual(client.takeEvents(), ["contents 163 refused"])
    }

    func testAnswersToFileRequestsAreCheckedAgainstWhatWasAsked() throws {
        let client = ClipClient.started()

        // More bytes than asked for, a size that is not one, an answer for a stream nobody opened.
        try client.channel.requestFileRange(1, index: 0, offset: 0, count: 4)
        client.channel.receive(ClipServer.fileResponse(1, [0, 0, 0, 0, 0]))
        try client.channel.requestFileSize(2, index: 0)
        client.channel.receive(ClipServer.fileResponse(2, [0, 0, 0, 0, 0, 0, 0]))
        client.channel.receive(ClipServer.fileResponse(3, [0, 0, 0, 0]))
        client.channel.receive(ClipServer.message(ClipServer.fileResponseType, ClipServer.ok, [1, 0]))
        XCTAssertEqual(client.takeEvents(), ["contents 1 refused", "contents 2 refused"])
        XCTAssertEqual(client.wire.log.count, 4)

        // Fewer bytes are what the end of a file looks like; an empty answer is one too.
        try client.channel.requestFileRange(4, index: 0, offset: 0, count: 4)
        client.channel.receive(ClipServer.fileResponse(4, [1, 2]))
        try client.channel.requestFileRange(5, index: 0, offset: 0, count: 4)
        client.channel.receive(ClipServer.fileResponse(5, []))
        XCTAssertEqual(client.takeEvents(), ["contents 4 2", "contents 5 0"])

        // The stream id is free again once its answer is there.
        try client.channel.requestFileSize(4, index: 0)
        client.channel.receive(ClipServer.fileResponse(4, B.le64(123)))
        XCTAssertEqual(ClipboardChannel.fileSize(client.files.last?.data), 123)
        XCTAssertNil(ClipboardChannel.fileSize([1, 2, 3]))
        XCTAssertNil(ClipboardChannel.fileSize(B.le64(UInt64.max)))
    }

    func testLocksAreKeptTrackOf() {
        let client = ClipClient.started()

        XCTAssertTrue(client.channel.lock(1))
        XCTAssertFalse(client.channel.lock(1))
        XCTAssertFalse(client.channel.unlock(2))
        XCTAssertTrue(client.channel.unlock(1))
        XCTAssertFalse(client.channel.unlock(1))
        XCTAssertEqual(client.wire.take().count, 2)

        // The server's: a second lock of the same id and an unlock of an unknown one change nothing.
        client.channel.receive(ClipServer.lock(4))
        client.channel.receive(ClipServer.lock(4))
        client.channel.receive(ClipServer.unlock(5))
        client.channel.receive(ClipServer.unlock(4))
        client.channel.receive(ClipServer.unlock(4))
        XCTAssertEqual(client.takeEvents(), ["locked 4", "unlocked 4"])

        // No more than 256 ids at a time, on either side.
        for id in UInt32(0)..<UInt32(ClipboardChannel.maxLocks + 10) {
            client.channel.receive(ClipServer.lock(1000 + id))
            XCTAssertEqual(client.channel.lock(id), id < UInt32(ClipboardChannel.maxLocks))
        }

        XCTAssertEqual(client.takeEvents().count, ClipboardChannel.maxLocks)
        XCTAssertEqual(client.wire.take().count, ClipboardChannel.maxLocks)
    }

    // MS-RDPECLIP <1>: Windows Server 2003 to 2012 R2 append four bytes that the header does not count.
    func testFourBytesAfterTheMessageAreIgnored() {
        let client = ClipClient.started()

        client.channel.receive(ClipServer.longFormatList((text, nil)) + [0xDE, 0xAD, 0xBE, 0xEF])
        client.channel.requestData(text)
        client.channel.receive(ClipServer.dataResponse(B.unicode("x\0")) + [0, 0, 0, 0])

        XCTAssertEqual(client.takeEvents(), ["formats 13", "data 4"])
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testMessagesOutOfPlaceAreIgnored() {
        let client = ClipClient()

        // Before the server is ready nothing is expected from it but its capabilities.
        client.channel.receive(ClipServer.longFormatList((text, nil)))
        client.channel.receive(ClipServer.dataRequest(text))
        client.channel.receive(ClipServer.fileSizeRequest(1, 0))
        client.channel.receive(ClipServer.lock(1))
        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.dataResponse([1]))
        client.channel.receive(ClipServer.fileResponse(1, [1]))
        client.channel.receive(ClipServer.message(99, 0, [1, 2, 3]))

        client.wire.nothing()
        XCTAssertTrue(client.takeEvents().isEmpty)
        XCTAssertEqual(client.wire.log.count, 8)
    }

    // C#: a null list and a null format throw ArgumentNullException/ArgumentException - there are none in Swift.
    func testFormatsThatCannotBeSentAreTheCallersMistake() {
        let client = ClipClient.started()

        XCTAssertThrowsError(try client.channel.announceFormats([ClipFormat(1, "a\0b")]))
        XCTAssertThrowsError(try client.channel.announceFormats([ClipFormat(1, String(repeating: "x", count: 600_000))]))
        client.wire.nothing()
    }

    func testHandlersMayCallBackIntoTheChannel() {
        let client = ClipClient.started()
        let channel = client.channel
        let remoteFormats = channel.onRemoteFormats
        let dataRequested = channel.onDataRequested
        let fileContentsRequested = channel.onFileContentsRequested
        let dataReceived = channel.onDataReceived
        channel.onRemoteFormats = { formats in
            try remoteFormats?(formats)
            channel.requestData(formats[0].id)
        }
        channel.onDataRequested = { format in
            try dataRequested?(format)
            channel.sendData([UInt8(truncatingIfNeeded: format)])
        }
        channel.onFileContentsRequested = { request in
            try fileContentsRequested?(request)
            try channel.sendFileSize(request.streamId, 42)
        }
        channel.onDataReceived = { data in
            try dataReceived?(data)
            try channel.announceFormats([ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        }

        channel.receive(ClipServer.longFormatList((dib, nil)))
        channel.receive(ClipServer.dataResponse([1, 2, 3]))
        channel.receive(ClipServer.formatListResponse(true))
        channel.receive(ClipServer.dataRequest(text))
        channel.receive(ClipServer.fileSizeRequest(6, 0))

        // The answer to the format list goes out before the request the handler made from inside the event.
        XCTAssertEqual(
            client.wire.take().map { ClipServer.parse($0).type },
            [
                ClipServer.formatListResponseType, ClipServer.dataRequestType, ClipServer.formatListType,
                ClipServer.dataResponseType, ClipServer.fileResponseType,
            ])
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    func testAHandlerThatThrowsIsReportedAndChangesNothing() {
        let client = ClipClient.started()
        let remoteFormats = client.channel.onRemoteFormats
        let dataReceived = client.channel.onDataReceived
        client.channel.onRemoteFormats = { formats in
            try remoteFormats?(formats)
            throw ChannelTestError("the handler broke")
        }
        client.channel.onDataReceived = { data in
            try dataReceived?(data)
            throw ChannelTestError("the handler broke again")
        }

        client.channel.receive(ClipServer.longFormatList((text, nil)))
        client.channel.requestData(text)
        client.channel.receive(ClipServer.dataResponse([1]))
        client.channel.requestData(text)

        XCTAssertEqual(client.wire.take().count, 3)
        XCTAssertEqual(client.wire.log.count, 2)
        XCTAssertTrue(client.wire.log.allSatisfy { $0.contains("the handler broke") })
    }

    func testAChannelWithoutAWayToSendReportsWhatItDrops() {
        let channel = ClipboardChannel()
        var log: [String] = []
        channel.log = { log.append($0) }

        channel.receive(ClipServer.capabilities(allFlags))
        channel.receive(ClipServer.monitorReady())

        XCTAssertEqual(log.count, 2)
        XCTAssertTrue(channel.isReady)
    }

    func testASendThatFailsIsReportedAndTheChannelGoesOn() throws {
        let channel = ClipboardChannel()
        var log: [String] = []
        var sent = 0
        channel.log = { log.append($0) }
        channel.send = { _ in
            sent += 1
            throw ChannelTestError("the connection is gone")
        }

        channel.receive(ClipServer.capabilities(allFlags))
        channel.receive(ClipServer.monitorReady())
        try channel.announceFormats([ClipFormat(text)])

        XCTAssertEqual(sent, 3)
        XCTAssertEqual(log.count, 3)
    }

    func testTheOptionsAskForTheChunkHeadersAndForNoCompression() {
        let channel = ClipboardChannel()

        XCTAssertEqual(channel.name, "cliprdr")
        XCTAssertEqual(channel.options, 0xC020_0000)
        XCTAssertNotEqual(channel.options & StaticChannelOptions.showProtocol, 0)
        XCTAssertEqual(channel.options & (StaticChannelOptions.compress | StaticChannelOptions.compressRdp), 0)
    }

    // Many threads ask, announce and answer while the session's thread takes the server's messages. Nothing
    // may hang or throw, every request must get exactly one answer with its data, and a data request must
    // never be on the wire together with another.
    func testCallsFromManyThreadsKeepTheConversationStraight() throws {
        let workers = 8
        let rounds = 400
        let channel = ClipboardChannel()
        let toServer = ChannelWire()
        let notes = ChannelWire()
        let counters = NSLock()
        var dataAnswers = 0
        var fileAnswers = 0
        var refusals = 0
        var together = 0
        var pasted = 0

        // As many requests under way as the channel takes without refusing one.
        let dataRoom = DispatchSemaphore(value: ClipboardChannel.maxWaitingRequests)
        let fileRoom = DispatchSemaphore(value: ClipboardChannel.maxFileRequests)
        channel.log = { notes.addLog($0) }
        channel.send = { toServer.add($0) }
        channel.onDataReceived = { data in
            counters.lock()
            refusals += data == nil ? 1 : 0
            dataAnswers += 1
            counters.unlock()
            dataRoom.signal()
        }
        channel.onFileContentsReceived = { _, data in
            counters.lock()
            refusals += data == nil ? 1 : 0
            fileAnswers += 1
            counters.unlock()
            fileRoom.signal()
        }
        channel.onDataRequested = { _ in channel.sendData([1]) }
        channel.receive(ClipServer.capabilities(allFlags))
        channel.receive(ClipServer.monitorReady())
        channel.receive(ClipServer.longFormatList((text, nil)))

        // What the start put on the wire is not part of the count.
        _ = toServer.take()

        let stop = StopFlag()
        let serverDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            // The session's thread: plays the server for whatever the client sent.
            var pending: [[UInt8]] = []
            while true {
                if pending.isEmpty {
                    pending = toServer.take()
                }
                if pending.isEmpty {
                    if stop.isSet && toServer.sent.isEmpty { break }
                    Thread.sleep(forTimeInterval: 0.0002)
                    continue
                }

                let message = pending.removeFirst()
                let (type, flags, body) = ClipServer.parse(message)
                switch type {
                case ClipServer.dataRequestType:
                    // The next one may only leave the client after this one was answered.
                    together += (pending + toServer.sent).filter { ClipServer.parse($0).type == ClipServer.dataRequestType }.count
                    channel.receive(ClipServer.dataResponse([1, 2, 3]))
                case ClipServer.fileRequestType:
                    channel.receive(ClipServer.fileResponse(B.read32(body, 0), [1]))
                case ClipServer.formatListType:
                    channel.receive(ClipServer.formatListResponse(true))
                    channel.receive(ClipServer.dataRequest(13))
                case ClipServer.dataResponseType:
                    pasted += flags == ClipServer.ok ? 1 : 0
                default:
                    break
                }
            }
            serverDone.signal()
        }

        let textFormat = text
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            for round in 0..<rounds {
                dataRoom.wait()
                channel.requestData(textFormat)
                fileRoom.wait()
                try? channel.requestFileRange(UInt32(worker * rounds + round), index: 0, offset: 0, count: 1)
                if round % 16 == 0 {
                    try? channel.announceFormats([ClipFormat(textFormat)])
                }
            }
        }

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            counters.lock()
            let done = dataAnswers == workers * rounds && fileAnswers == workers * rounds
            counters.unlock()
            if done { break }
            Thread.sleep(forTimeInterval: 0.001)
        }
        stop.set()
        XCTAssertEqual(serverDone.wait(timeout: .now() + 60), .success)

        XCTAssertEqual(dataAnswers, workers * rounds)
        XCTAssertEqual(fileAnswers, workers * rounds)
        XCTAssertEqual(refusals, 0)
        XCTAssertEqual(together, 0)
        XCTAssertEqual(pasted, workers * rounds / 16)
        XCTAssertTrue(notes.log.isEmpty, notes.log.joined(separator: "\n"))
    }
}

/// Tells the server thread of the test with many threads that the workers are done.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

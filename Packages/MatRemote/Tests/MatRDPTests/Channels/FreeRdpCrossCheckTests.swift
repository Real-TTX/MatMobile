import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/FreeRdpCrossCheckTests.cs. Where the specifications' examples are thin, the bytes of a real implementation
// stand in: FreeRDP 3.15.0 and WinPR 3.15.0 as Debian trixie ships them (freerdp3-dev).
//
// For the channels, FreeRDP's own client plugins ("cliprdr", "disp") were hosted by a small C program that
// plays the channel underneath them: it printed every message the plugin wrote, and fed it messages built by
// hand to see what the plugin read from them. The messages below are those outputs, byte for byte. A test
// that produces the same bytes shows that this client says what FreeRDP's client says; a test that feeds them
// in as the server's shows that it reads what FreeRDP's client writes. For the clipboard helpers the functions
// of the libraries were called directly (cliprdr_serialize_file_list_ex, ClipboardSetData/ClipboardGetData).
final class FreeRdpCrossCheckTests: XCTestCase {
    private let allFlags: UInt32 = 0x3E

    // ---- clipboard: a server with every capability ---------------------------------------------------------------

    // ClientCapabilities with generalFlags 0x3e.
    private let capabilities = "07 00 00 00 10 00 00 00 01 00 00 00 01 00 0c 00 02 00 00 00 3e 00 00 00"

    // ClientFormatList: 13, 0xC0D0 "FileGroupDescriptorW", 0xC001 "Rich Text Format".
    private let longFormatList = """
        02 00 00 00 5a 00 00 00 0d 00 00 00 00 00 d0 c0
        00 00 46 00 69 00 6c 00 65 00 47 00 72 00 6f 00
        75 00 70 00 44 00 65 00 73 00 63 00 72 00 69 00
        70 00 74 00 6f 00 72 00 57 00 00 00 01 c0 00 00
        52 00 69 00 63 00 68 00 20 00 54 00 65 00 78 00
        74 00 20 00 46 00 6f 00 72 00 6d 00 61 00 74 00
        00 00
        """

    private let listAccepted = "03 00 01 00 00 00 00 00"
    private let listRefused = "03 00 02 00 00 00 00 00"
    private let lock77 = "0a 00 00 00 04 00 00 00 4d 00 00 00"
    private let unlock77 = "0b 00 00 00 04 00 00 00 4d 00 00 00"

    // ClientFileContentsRequest: the size of file 0 on stream 1 with clipDataId 77, and without one.
    private let sizeRequestLocked = """
        08 00 00 00 1c 00 00 00 01 00 00 00 00 00 00 00
        01 00 00 00 00 00 00 00 00 00 00 00 08 00 00 00
        4d 00 00 00
        """

    private let sizeRequest = """
        08 00 00 00 18 00 00 00 01 00 00 00 00 00 00 00
        01 00 00 00 00 00 00 00 00 00 00 00 08 00 00 00
        """

    // 65536 bytes of file 0 at 0x100001000 on stream 3 with clipDataId 77; 4096 bytes of file 5 from its start
    // on stream 2 without one.
    private let rangeRequestLocked = """
        08 00 00 00 1c 00 00 00 03 00 00 00 00 00 00 00
        02 00 00 00 00 10 00 00 01 00 00 00 00 00 01 00
        4d 00 00 00
        """

    private let rangeRequest = """
        08 00 00 00 18 00 00 00 02 00 00 00 05 00 00 00
        02 00 00 00 00 00 00 00 00 00 00 00 00 10 00 00
        """

    private let textRequest = "04 00 00 00 04 00 00 00 0d 00 00 00"
    private let fileListRequest = "04 00 00 00 04 00 00 00 bc c0 00 00"

    // ClientFormatDataResponse with "a\r\nb" and with a failure.
    private let textResponse = "05 00 01 00 0a 00 00 00 61 00 0d 00 0a 00 62 00 00 00"
    private let dataRefused = "05 00 02 00 00 00 00 00"

    // ClientFileContentsResponse: six bytes on stream 13, a size (4 GB + 10) on stream 11, a failure on stream 3.
    private let contentsResponse = "09 00 01 00 0a 00 00 00 0d 00 00 00 01 02 03 04 05 06"
    private let sizeResponse = "09 00 01 00 0c 00 00 00 0b 00 00 00 0a 00 00 00 01 00 00 00"
    private let contentsRefused = "09 00 02 00 04 00 00 00 03 00 00 00"

    // ---- clipboard: a server that sends no capabilities ------------------------------------------------------------

    // ClientFormatList in short names: 13, 0xC0D0 "FileGroupDescriptorW" (cut to 15 characters), 0xC001 "Kurz".
    private let shortFormatList = """
        02 00 00 00 6c 00 00 00 0d 00 00 00 00 00 00 00
        00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        00 00 00 00 00 00 00 00 00 00 00 00 d0 c0 00 00
        46 00 69 00 6c 00 65 00 47 00 72 00 6f 00 75 00
        70 00 44 00 65 00 73 00 63 00 72 00 69 00 00 00
        01 c0 00 00 4b 00 75 00 72 00 7a 00 00 00 00 00
        00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
        00 00 00 00
        """

    func testClipboardMessagesAreTheOnesFreeRDPSends() throws {
        let client = ClipClient()
        client.channel.receive(ClipServer.capabilities(allFlags))
        client.channel.receive(ClipServer.monitorReady())

        // Capabilities (and the first, empty format list).
        ChannelHex.same(capabilities, client.wire.take().first)

        try client.channel.announceFormats([ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW"), ClipFormat(0xC001, "Rich Text Format")])
        ChannelHex.same(longFormatList, client.wire.one())

        // The answers to a format list of the server.
        client.channel.receive(ClipServer.longFormatList((13, nil), (0xC0BC, "FileGroupDescriptorW"), (0xC0BD, "FileContents")))
        ChannelHex.same(listAccepted, client.wire.one())
        client.channel.receive(ClipServer.message(ClipServer.formatListType, 0, [1, 2, 3]))
        ChannelHex.same(listRefused, client.wire.one())

        XCTAssertTrue(client.channel.lock(77))
        ChannelHex.same(lock77, client.wire.one())
        try client.channel.requestFileSize(1, index: 0, clipDataId: 77)
        ChannelHex.same(sizeRequestLocked, client.wire.one())
        client.channel.receive(ClipServer.fileResponse(1, B.le64(1)))
        try client.channel.requestFileSize(1, index: 0)
        ChannelHex.same(sizeRequest, client.wire.one())
        try client.channel.requestFileRange(3, index: 0, offset: 0x1_0000_1000, count: 65536, clipDataId: 77)
        ChannelHex.same(rangeRequestLocked, client.wire.one())
        try client.channel.requestFileRange(2, index: 5, offset: 0, count: 4096)
        ChannelHex.same(rangeRequest, client.wire.one())
        XCTAssertTrue(client.channel.unlock(77))
        ChannelHex.same(unlock77, client.wire.one())

        client.channel.requestData(13)
        ChannelHex.same(textRequest, client.wire.one())
        client.channel.receive(ClipServer.dataResponse([]))
        client.channel.requestData(0xC0BC)
        ChannelHex.same(fileListRequest, client.wire.one())

        client.channel.receive(ClipServer.formatListResponse(true))
        client.channel.receive(ClipServer.dataRequest(13))
        client.channel.sendData(ClipboardText.encode("a\nb"))
        ChannelHex.same(textResponse, client.wire.one())
        client.channel.receive(ClipServer.dataRequest(13))
        client.channel.sendData(nil)
        ChannelHex.same(dataRefused, client.wire.one())

        client.channel.receive(ClipServer.fileRangeRequest(13, 0, 0, 6))
        client.channel.sendFileContents(13, [1, 2, 3, 4, 5, 6])
        ChannelHex.same(contentsResponse, client.wire.one())
        client.channel.receive(ClipServer.fileSizeRequest(11, 0))
        try client.channel.sendFileSize(11, 0x1_0000_000A)
        ChannelHex.same(sizeResponse, client.wire.one())
        client.channel.receive(ClipServer.fileRangeRequest(3, 0, 0, 6))
        client.channel.sendFileContents(3, nil)
        ChannelHex.same(contentsRefused, client.wire.one())
        XCTAssertEqual(client.wire.log.count, 1)
    }

    // The same messages the other way round: FreeRDP's plugin reads them as noted, and so does this client.
    func testClipboardMessagesFreeRDPSendsAreReadTheWayFreeRDPReadsThem() throws {
        let client = ClipClient.started()

        // "server formats flags=0000 count=3: 13=[] 49360=[FileGroupDescriptorW] 49153=[Rich Text Format]"
        client.channel.receive(ChannelHex.bytes(longFormatList))
        XCTAssertEqual(client.remote[0], [ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW"), ClipFormat(0xC001, "Rich Text Format")])

        // "server lock 77", "server unlock 77"
        client.channel.receive(ChannelHex.bytes(lock77))
        client.channel.receive(ChannelHex.bytes(unlock77))

        // "server file request stream=1 index=0 flags=1 low=0 high=0 count=8 clip=77" and so on.
        try client.channel.announceFormats([ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW")])
        client.channel.receive(ChannelHex.bytes(listAccepted))
        client.channel.receive(ChannelHex.bytes(sizeRequestLocked))
        client.channel.receive(ChannelHex.bytes(sizeRequest))
        client.channel.receive(ChannelHex.bytes(rangeRequestLocked))
        client.channel.receive(ChannelHex.bytes(rangeRequest))
        XCTAssertEqual(client.fileRequests, [
            FileContentsRequest(streamId: 1, index: 0, isSizeRequest: true, offset: 0, count: 8, clipDataId: 77),
            FileContentsRequest(streamId: 1, index: 0, isSizeRequest: true, offset: 0, count: 8, clipDataId: nil),
            FileContentsRequest(streamId: 3, index: 0, isSizeRequest: false, offset: 0x1_0000_1000, count: 65536, clipDataId: 77),
            FileContentsRequest(streamId: 2, index: 5, isSizeRequest: false, offset: 0, count: 4096, clipDataId: nil),
        ])

        // "server data request format=13"
        client.channel.receive(ChannelHex.bytes(textRequest))

        // "server data response flags=0001 length=10 data 61 00 0d 00 0a 00 62 00 00 00" and "flags=0002 length=0"
        client.channel.receive(ClipServer.longFormatList((13, nil)))
        client.channel.requestData(13)
        client.channel.receive(ChannelHex.bytes(textResponse))
        client.channel.requestData(13)
        client.channel.receive(ChannelHex.bytes(dataRefused))
        XCTAssertEqual(ClipboardText.decode(client.data[0] ?? []), "a\nb")
        XCTAssertNil(client.data[1])

        // "server file response stream=13 ... length=6", "stream=11 flags=0001 length=8 data 0a 00 00 00 01 00 00 00"
        // and "stream=3 flags=0002 length=0".
        try client.channel.requestFileRange(13, index: 0, offset: 0, count: 6)
        client.channel.receive(ChannelHex.bytes(contentsResponse))
        try client.channel.requestFileSize(11, index: 0)
        client.channel.receive(ChannelHex.bytes(sizeResponse))
        try client.channel.requestFileRange(3, index: 0, offset: 0, count: 6)
        client.channel.receive(ChannelHex.bytes(contentsRefused))
        ChannelHex.same("01 02 03 04 05 06", client.files[0].data)
        XCTAssertEqual(ClipboardChannel.fileSize(client.files[1].data), 0x1_0000_000A)
        XCTAssertNil(client.files[2].data)

        // "server list response flags=0002"
        client.channel.receive(ChannelHex.bytes(listRefused))

        XCTAssertEqual(client.takeEvents(), [
            "formats 13,49360=FileGroupDescriptorW,49153=Rich Text Format", "locked 77", "unlocked 77", "acknowledged True",
            "file 1 size of 0", "file 1 size of 0", "file 3 range of 0 at 4294971392 for 65536", "file 2 range of 5 at 0 for 4096",
            "requested 13", "formats 13", "data 10", "data refused", "contents 13 6", "contents 11 8", "contents 3 refused",
        ])
        XCTAssertEqual(client.wire.log.count, 1)
    }

    func testShortFormatNamesAreTheOnesFreeRDPSendsAndReads() throws {
        let client = ClipClient()
        client.channel.receive(ClipServer.monitorReady())
        _ = client.wire.take()

        try client.channel.announceFormats([ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW"), ClipFormat(0xC001, "Kurz")])
        ChannelHex.same(shortFormatList, client.wire.one())

        // FreeRDP reads its own list as "13=[] 49360=[FileGroupDescri] 49153=[Kurz]".
        client.channel.receive(ChannelHex.bytes(shortFormatList))
        XCTAssertEqual(client.remote[0], [ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescri"), ClipFormat(0xC001, "Kurz")])

        // A list in UTF-16 with a name that fills its field ("13=[] 49163=[Rich Text Format] 49164=[Ein Name]").
        client.channel.receive(ClipServer.shortFormatList(false, (13, nil), (0xC00B, "Rich Text Format"), (0xC00C, "Ein Name")))
        XCTAssertEqual(client.remote[1], [ClipFormat(13), ClipFormat(0xC00B, "Rich Text Format"), ClipFormat(0xC00C, "Ein Name")])

        // A list in ASCII ("1=[] 49165=[A name of thirty-two characters] 49166=[HTML Format]"). Where FreeRDP
        // keeps 31 characters of a name that fills all 32 bytes, this client keeps the 32nd as well.
        client.channel.receive(ClipServer.shortFormatList(true, (1, nil), (0xC00D, "A name of thirty-two characters!"), (0xC00E, "HTML Format")))
        XCTAssertEqual(client.remote[2], [ClipFormat(1), ClipFormat(0xC00D, "A name of thirty-two characters!"), ClipFormat(0xC00E, "HTML Format")])
    }

    // FreeRDP announces "cliprdr" with the options 0xc0a00000; this client leaves out the compression
    // (0x00800000), which its core does not do.
    func testTheClipboardOptionsAreFreeRDPsWithoutCompression() {
        XCTAssertEqual(ClipboardChannel().options, 0xC0A0_0000 & ~StaticChannelOptions.compressRdp)
    }

    // ---- display control -----------------------------------------------------------------------------------------

    // What FreeRDP's "disp" plugin writes for one primary monitor at 0,0 with no physical size, no rotation and
    // scale factors of 100: SendMonitorLayout with the width and height before the arrow. It rounds an odd
    // width down and keeps both sides between 200 and 8192, as this client does.
    func testTheMonitorLayoutIsTheOneFreeRDPSends() {
        let cases = [
            (1920, 1080, "80 07 00 00 38 04 00 00"),
            (1024, 768, "00 04 00 00 00 03 00 00"),
            (8192, 8192, "00 20 00 00 00 20 00 00"),
            (200, 200, "c8 00 00 00 c8 00 00 00"),
            (1921, 1080, "80 07 00 00 38 04 00 00"),
            (100, 100, "c8 00 00 00 c8 00 00 00"),
            (10000, 10000, "00 20 00 00 00 20 00 00"),
        ]
        for (width, height, size) in cases {
            let display = DisplayControlChannel()
            var sent: [UInt8]?
            display.send = { sent = $0 }

            // FreeRDP reads this as "caps 16 8192 8192".
            display.receive(ChannelHex.bytes("05 00 00 00 14 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00"))
            XCTAssertEqual([display.maxMonitors, display.maxAreaFactorA, display.maxAreaFactorB], [16, 8192, 8192])

            XCTAssertTrue(display.setSize(width: width, height: height))

            ChannelHex.same(
                "02 00 00 00 38 00 00 00 28 00 00 00 01 00 00 00 01 00 00 00 00 00 00 00 00 00 00 00 "
                    + size
                    + " 00 00 00 00 00 00 00 00 00 00 00 00 64 00 00 00 64 00 00 00",
                sent)
        }
    }

    func testCapabilitiesAreReadTheWayFreeRDPReadsThem() {
        let display = DisplayControlChannel()

        // "caps 1 4096 2048"
        display.receive(ChannelHex.bytes("05 00 00 00 14 00 00 00 01 00 00 00 00 10 00 00 00 08 00 00"))
        XCTAssertEqual([display.maxMonitors, display.maxAreaFactorA, display.maxAreaFactorB], [1, 4096, 2048])

        // With two bytes more than the length counts: "caps 16 8192 8192".
        display.receive(ChannelHex.bytes("05 00 00 00 14 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00 aa bb"))
        XCTAssertEqual([display.maxMonitors, display.maxAreaFactorA, display.maxAreaFactorB], [16, 8192, 8192])

        // FreeRDP 3.15 reads capabilities of 14 bytes as "caps 16 8192 0" - the third number from beyond the
        // message - and a header alone as "caps 0 0 0". This client does not take either for capabilities.
        let strict = DisplayControlChannel()
        strict.receive(ChannelHex.bytes("05 00 00 00 14 00 00 00 10 00 00 00 00 20"))
        strict.receive(ChannelHex.bytes("05 00 00 00 14 00 00 00"))
        XCTAssertFalse(strict.isReady)
    }

    // ---- the file list -------------------------------------------------------------------------------------------

    // cliprdr_serialize_file_list_ex for three FILEDESCRIPTORW: "Bericht.pdf" (1234 bytes, written 2026-11-16
    // 09:30:00 UTC, FILE_ATTRIBUTE_NORMAL), the folder "Fotos" and "Fotos\Hafen.jpg" (4 GB + 10 bytes), with
    // the flags FreeRDP gives the files it offers.
    func testAFileListIsTheOneFreeRDPSerialises() throws {
        let expected = ChannelHex.bytes(ChannelSpecDumps.freerdp_filelist)

        let data = try FileGroupDescriptor.encode([
            ClipFile(name: "Bericht.pdf", size: 1234, lastWriteTime: ISO8601DateFormatter().date(from: "2026-11-16T09:30:00Z")!),
            ClipFile(name: "Fotos", size: 0, isDirectory: true),
            ClipFile(name: "Fotos/Hafen.jpg", size: 0x1_0000_000A),
        ])

        ChannelHex.same(expected, data)
    }

    // cliprdr_parse_file_list on the same bytes:
    //   file 0 flags 00004064 attributes 00000080 size 00000000000004d2 time 01dd75ad0d111c00 name Bericht.pdf
    //   file 1 flags 00004044 attributes 00000010 size 0000000000000000 time 0000000000000000 name Fotos
    //   file 2 flags 00004044 attributes 00000080 size 000000010000000a time 0000000000000000 name Fotos\Hafen.jpg
    func testAFileListIsReadTheWayFreeRDPParsesIt() {
        let files = FileGroupDescriptor.decode(ChannelHex.bytes(ChannelSpecDumps.freerdp_filelist))

        XCTAssertEqual(files, [
            ClipFile(name: "Bericht.pdf", size: 0x4D2, lastWriteFileTime: 0x01DD_75AD_0D11_1C00, attributes: 0x80),
            ClipFile(name: "Fotos", size: 0, isDirectory: true, attributes: 0x10),
            ClipFile(name: "Fotos\\Hafen.jpg", size: 0x1_0000_000A, attributes: 0x80),
        ])
    }

    // ---- text ----------------------------------------------------------------------------------------------------

    // WinPR's clipboard turning CF_UNICODETEXT into "text/plain" (UTF-8): the bytes set, the bytes got.
    func testTextFromTheClipboardIsWhatWinPRMakesOfIt() {
        let cases = [
            ("61 00 0d 00 0a 00 62 00 00 00", "61 0a 62"),
            ("61 00 0d 00 0a 00 62 00", "61 0a 62"),
            ("61 00 00 00 62 00 00 00", "61"),
            ("47 00 72 00 fc 00 df 00 65 00 20 00 ac 20 20 00 3d d8 00 de 00 00", "47 72 c3 bc c3 9f 65 20 e2 82 ac 20 f0 9f 98 80"),
            ("00 00", ""),
            ("61 00 0d 00 0a 00 0d 00 0a 00 00 00", "61 0a 0a"),
        ]
        for (clipboard, utf8) in cases {
            ChannelHex.same(utf8, Array(ClipboardText.decode(ChannelHex.bytes(clipboard)).utf8))
        }
    }

    // And "text/plain" into CF_UNICODETEXT.
    func testTextForTheClipboardIsWhatWinPRMakesOfIt() {
        let cases = [
            ("61 0a 62", "61 00 0d 00 0a 00 62 00 00 00"),
            ("61 0a 62 00", "61 00 0d 00 0a 00 62 00 00 00"),
            ("61 0d 0a 62 0a", "61 00 0d 00 0a 00 62 00 0d 00 0a 00 00 00"),
            ("47 72 c3 bc c3 9f 65 20 e2 82 ac 20 f0 9f 98 80", "47 00 72 00 fc 00 df 00 65 00 20 00 ac 20 20 00 3d d8 00 de 00 00"),
        ]
        for (utf8, clipboard) in cases {
            ChannelHex.same(clipboard, ClipboardText.encode(String(decoding: ChannelHex.bytes(utf8), as: UTF8.self)))
        }
    }

    // Where the two differ, on purpose: WinPR takes a carriage return on its own for the end of a line, in both
    // directions; this client changes CR LF and LF and nothing else.
    func testALoneCarriageReturnStaysOne() {
        // WinPR: "61 0a 62 0a 63".
        ChannelHex.same("61 0d 62 0a 63", Array(ClipboardText.decode(ChannelHex.bytes("61 00 0d 00 62 00 0a 00 63 00 00 00")).utf8))

        // WinPR: "61 00 0d 00 0a 00 62 00 00 00".
        ChannelHex.same("61 00 0d 00 62 00 00 00", ClipboardText.encode("a\rb"))
    }

    // ---- pictures ------------------------------------------------------------------------------------------------

    // WinPR's clipboard turning CF_DIB into "image/bmp": the file header it puts in front of a bitmap with a
    // 40-byte header, true colour and no compression - and nothing else changes.
    func testATrueColourBitmapGetsTheFileHeaderWinPRGivesIt() {
        let cases: [(UInt16, Int, String)] = [
            (24, 48, "42 4d 66 00 00 00 00 00 00 00 36 00 00 00"),
            (32, 64, "42 4d 76 00 00 00 00 00 00 00 36 00 00 00"),
            (24, 0, "42 4d 36 00 00 00 00 00 00 00 36 00 00 00"),
        ]
        for (bits, rest, header) in cases {
            let dib = ClipboardHelperTests.dib(40, bits, 0, 0, rest)

            let bmp = DeviceIndependentBitmap.toBmp(dib)

            XCTAssertNotNil(bmp)
            ChannelHex.same(header, bmp?[0..<14])
            ChannelHex.same(dib, bmp?[14...])

            // And back, WinPR hands out the file without its header.
            ChannelHex.same(dib, DeviceIndependentBitmap.fromBmp(bmp ?? []))
        }
    }

    // Where the two differ, on purpose: WinPR 3.15 writes 54 as the place of the pixels whatever lies between
    // the header and them, and refuses bitmaps with colour masks. A palette or masks move the pixels back, and
    // the file header has to say so for a decoder to find them.
    func testAPaletteOrMasksMoveThePixels() {
        let cases: [(UInt32, UInt16, UInt32, UInt32, Int, Int)] = [
            (40, 8, 0, 0, 1040, 54 + 1024),      // WinPR: 54
            (40, 8, 0, 16, 80, 54 + 64),         // WinPR: 54
            (124, 8, 0, 0, 1040, 138 + 1024),    // WinPR: 54
            (40, 32, 3, 0, 76, 54 + 12),         // WinPR: no file
            (124, 32, 3, 0, 64, 138),            // WinPR: no file
        ]
        for (header, bits, compression, used, rest, pixels) in cases {
            let bmp = DeviceIndependentBitmap.toBmp(ClipboardHelperTests.dib(header, bits, compression, used, rest))

            XCTAssertNotNil(bmp)
            XCTAssertEqual(bmp.map { B.read32($0, 10) }, UInt32(pixels))
        }
    }
}

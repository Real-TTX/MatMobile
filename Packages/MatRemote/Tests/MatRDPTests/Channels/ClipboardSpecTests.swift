import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/ClipboardSpecTests.cs: the annotated examples of MS-RDPECLIP section 4 - what a server sends is decoded
// and compared field by field, what a client sends is produced and compared byte by byte.
final class ClipboardSpecTests: XCTestCase {
    // 4.1.1 Server Clipboard Capabilities PDU: version 2, long format names, stream file clipboard, no file paths.
    private let serverCapabilities = "07 00 00 00 10 00 00 00 01 00 00 00 01 00 0c 00 02 00 00 00 0e 00 00 00"

    // 4.1.2 Server Monitor Ready PDU.
    private let monitorReady = "01 00 00 00 00 00 00 00"

    // 4.1.3 Client Clipboard Capabilities PDU.
    private let clientCapabilities = "07 00 00 00 10 00 00 00 01 00 00 00 01 00 0c 00 02 00 00 00 0e 00 00 00"

    // 4.1.5 Format List PDU: "Native" (0xc004), then 3, 8 and 17 without names.
    private let initialFormatList = """
        02 00 00 00 24 00 00 00 04 c0 00 00 4e 00 61 00
        74 00 69 00 76 00 65 00 00 00 03 00 00 00 00 00
        08 00 00 00 00 00 11 00 00 00 00 00
        """

    // 4.1.6, 4.2.2 and 4.5.2 Format List Response PDU.
    private let formatListResponse = "03 00 01 00 00 00 00 00"

    // 4.2.1 Format List PDU of the copy sequence.
    private let copyFormatList = """
        02 00 00 00 e0 00 00 00 8a c0 00 00 52 00 69 00
        63 00 68 00 20 00 54 00 65 00 78 00 74 00 20 00
        46 00 6f 00 72 00 6d 00 61 00 74 00 00 00 45 c1
        00 00 52 00 69 00 63 00 68 00 20 00 54 00 65 00
        78 00 74 00 20 00 46 00 6f 00 72 00 6d 00 61 00
        74 00 20 00 57 00 69 00 74 00 68 00 6f 00 75 00
        74 00 20 00 4f 00 62 00 6a 00 65 00 63 00 74 00
        73 00 00 00 43 c1 00 00 52 00 54 00 46 00 20 00
        41 00 73 00 20 00 54 00 65 00 78 00 74 00 00 00
        01 00 00 00 00 00 0d 00 00 00 00 00 04 c0 00 00
        4e 00 61 00 74 00 69 00 76 00 65 00 00 00 0e c0
        00 00 4f 00 62 00 6a 00 65 00 63 00 74 00 20 00
        44 00 65 00 73 00 63 00 72 00 69 00 70 00 74 00
        6f 00 72 00 00 00 03 00 00 00 00 00 10 00 00 00
        00 00 07 00 00 00 00 00
        """

    private let copyFormats = [
        ClipFormat(0xC08A, "Rich Text Format"),
        ClipFormat(0xC145, "Rich Text Format Without Objects"),
        ClipFormat(0xC143, "RTF As Text"),
        ClipFormat(1),
        ClipFormat(13),
        ClipFormat(0xC004, "Native"),
        ClipFormat(0xC00E, "Object Descriptor"),
        ClipFormat(3),
        ClipFormat(16),
        ClipFormat(7),
    ]

    // 4.3.1 Lock Clipboard Data PDU and 4.3.2 Unlock Clipboard Data PDU, both for clipDataId 8.
    private let lockData = "0a 00 00 00 04 00 00 00 08 00 00 00"
    private let unlockData = "0b 00 00 00 04 00 00 00 08 00 00 00"

    // 4.4.1 Format Data Request PDU for CF_UNICODETEXT.
    private let textRequest = "04 00 00 00 04 00 00 00 0d 00 00 00"

    // 4.4.2 Format Data Response PDU: "hello world".
    private let textResponse = """
        05 00 01 00 18 00 00 00 68 00 65 00 6c 00 6c 00
        6f 00 20 00 77 00 6f 00 72 00 6c 00 64 00 00 00
        """

    // 4.4.3.1 Requesting the Size of a File: stream 2, file 1.
    private let sizeRequest = """
        08 00 00 00 18 00 00 00 02 00 00 00 01 00 00 00
        01 00 00 00 00 00 00 00 00 00 00 00 08 00 00 00
        """

    // 4.4.3.2 Requesting the Contents of a File: stream 2, file 1, 65536 bytes from the start.
    private let rangeRequest = """
        08 00 00 00 18 00 00 00 02 00 00 00 01 00 00 00
        02 00 00 00 00 00 00 00 00 00 00 00 00 00 01 00
        """

    // 4.4.4.1 Sending the Size of a File: stream 2, 44 bytes.
    private let sizeResponse = """
        09 00 01 00 0c 00 00 00 02 00 00 00 2c 00 00 00
        00 00 00 00
        """

    // 4.4.4.2 Sending the Contents of a File: stream 2.
    private let rangeResponse = """
        09 00 01 00 30 00 00 00 02 00 00 00 54 68 65 20
        71 75 69 63 6b 20 62 72 6f 77 6e 20 66 6f 78 20
        6a 75 6d 70 73 20 6f 76 65 72 20 74 68 65 20 6c
        61 7a 79 20 64 6f 67 2e
        """

    private let fox = "The quick brown fox jumps over the lazy dog."

    // 4.5.1 Format List PDU that offers a file list under the id 0xc079.
    private let fileFormatList = """
        02 00 00 00 2e 00 00 00 79 c0 00 00 46 00 69 00
        6c 00 65 00 47 00 72 00 6f 00 75 00 70 00 44 00
        65 00 73 00 63 00 72 00 69 00 70 00 74 00 6f 00
        72 00 57 00 00 00
        """

    // 4.5.3 Format Data Request PDU for the file list.
    private let fileListRequest = "04 00 00 00 04 00 00 00 79 c0 00 00"

    // The time of the files of 4.5.4.
    private let written: Int64 = 129_010_042_240_261_384

    // What both sides of the examples announced: 0x0e, as in 4.1.1 and 4.1.3.
    private func startedLikeTheExamples() -> ClipClient {
        let client = ClipClient()
        client.channel.receive(ChannelHex.bytes(serverCapabilities))
        client.channel.receive(ChannelHex.bytes(monitorReady))
        client.channel.receive(ChannelHex.bytes(formatListResponse))
        _ = client.wire.take()
        client.events.removeAll()
        return client
    }

    // 4.1 Annotated Initialization Sequence: 4.1.1 and 4.1.2 from the server, 4.1.3 and 4.1.5 from the client,
    // 4.1.6 from the server. (4.1.4, the temporary directory, is optional and not sent.)
    func testInitializationSequenceWithTheFormatsAnnouncedWhenTheServerIsReady() {
        let client = ClipClient()
        let recordReady = client.channel.onReady
        client.channel.onReady = {
            try recordReady?()
            try client.channel.announceFormats([ClipFormat(0xC004, "Native"), ClipFormat(3), ClipFormat(8), ClipFormat(17)])
        }

        client.channel.receive(ChannelHex.bytes(serverCapabilities))
        client.wire.nothing()
        XCTAssertFalse(client.channel.isReady)

        client.channel.receive(ChannelHex.bytes(monitorReady))
        let sent = client.wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same(clientCapabilities, sent.first)
        ChannelHex.same(initialFormatList, sent.last)
        XCTAssertTrue(client.channel.isReady)
        XCTAssertTrue(client.channel.canTransferFiles)
        XCTAssertFalse(client.channel.canLock)
        XCTAssertFalse(client.channel.supportsHugeFiles)

        client.channel.receive(ChannelHex.bytes(formatListResponse))
        client.wire.nothing()
        XCTAssertEqual(client.takeEvents(), ["ready", "acknowledged True"])
        XCTAssertTrue(client.wire.log.isEmpty)
    }

    // The same sequence when the application announced its formats before the session was up.
    func testInitializationSequenceWithTheFormatsAnnouncedBeforehand() throws {
        let client = ClipClient()
        try client.channel.announceFormats([ClipFormat(0xC004, "Native"), ClipFormat(3), ClipFormat(8), ClipFormat(17)])
        client.wire.nothing()

        client.channel.receive(ChannelHex.bytes(serverCapabilities))
        client.channel.receive(ChannelHex.bytes(monitorReady))

        let sent = client.wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same(clientCapabilities, sent.first)
        ChannelHex.same(initialFormatList, sent.last)
    }

    // 4.1.4 Client Temporary Directory PDU: a client's message. This client never sends one, and one that
    // comes from a server is not acted on.
    func testATemporaryDirectoryIsNeitherSentNorTaken() {
        let client = startedLikeTheExamples()

        client.channel.receive(ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_1_4))

        client.wire.nothing()
        XCTAssertTrue(client.takeEvents().isEmpty)
        XCTAssertEqual(client.wire.log.count, 1)
    }

    // 4.2.1 Format List PDU and 4.2.2 Format List Response PDU, the server copying.
    func testCopySequenceFromTheServer() {
        let client = startedLikeTheExamples()

        client.channel.receive(ChannelHex.bytes(copyFormatList))

        ChannelHex.same(formatListResponse, client.wire.one())
        XCTAssertEqual(ChannelBytes.single(client.remote), copyFormats)
    }

    // 4.2.1 and 4.2.2 the other way round, the client copying.
    func testCopySequenceFromTheClient() throws {
        let client = startedLikeTheExamples()

        try client.channel.announceFormats(copyFormats)
        ChannelHex.same(copyFormatList, client.wire.one())

        client.channel.receive(ChannelHex.bytes(formatListResponse))
        XCTAssertEqual(client.takeEvents(), ["acknowledged True"])
    }

    // 4.3.1 Lock Clipboard Data PDU and 4.3.2 Unlock Clipboard Data PDU, from the server.
    func testLockAndUnlockFromTheServer() {
        let client = ClipClient.started()

        client.channel.receive(ChannelHex.bytes(lockData))
        client.channel.receive(ChannelHex.bytes(unlockData))

        XCTAssertEqual(client.takeEvents(), ["locked 8", "unlocked 8"])
        client.wire.nothing()
    }

    // 4.3.1 and 4.3.2 from the client.
    func testLockAndUnlockFromTheClient() {
        let client = ClipClient.started()

        XCTAssertTrue(client.channel.lock(8))
        ChannelHex.same(lockData, client.wire.one())

        XCTAssertTrue(client.channel.unlock(8))
        ChannelHex.same(unlockData, client.wire.one())
    }

    // 4.4.1 Format Data Request PDU and 4.4.2 Format Data Response PDU, the client pasting.
    func testPasteSequenceOnTheClient() {
        let client = startedLikeTheExamples()
        client.channel.receive(ChannelHex.bytes(copyFormatList))
        _ = client.wire.take()

        client.channel.requestData(13)
        ChannelHex.same(textRequest, client.wire.one())

        client.channel.receive(ChannelHex.bytes(textResponse))
        XCTAssertEqual(ChannelBytes.single(client.data).map { ClipboardText.decode($0 ?? []) }, "hello world")
    }

    // 4.4.1 and 4.4.2, the server pasting.
    func testPasteSequenceOnTheServer() throws {
        let client = startedLikeTheExamples()
        try client.channel.announceFormats([ClipFormat(13)])
        client.channel.receive(ChannelHex.bytes(formatListResponse))
        _ = client.wire.take()
        client.events.removeAll()

        client.channel.receive(ChannelHex.bytes(textRequest))
        XCTAssertEqual(client.takeEvents(), ["requested 13"])
        client.wire.nothing()

        client.channel.sendData(ClipboardText.encode("hello world"))
        ChannelHex.same(textResponse, client.wire.one())
    }

    // 4.4.3.1 and 4.4.4.1: the client asks for the size of a file.
    func testFileSizeAskedByTheClient() throws {
        let client = startedLikeTheExamples()

        try client.channel.requestFileSize(2, index: 1)
        ChannelHex.same(sizeRequest, client.wire.one())

        client.channel.receive(ChannelHex.bytes(sizeResponse))
        let file = ChannelBytes.single(client.files)
        XCTAssertEqual(file?.streamId, 2)
        XCTAssertEqual(ClipboardChannel.fileSize(file?.data), 44)
    }

    // 4.4.3.2 and 4.4.4.2: the client asks for the contents of a file.
    func testFileContentsAskedByTheClient() throws {
        let client = startedLikeTheExamples()

        try client.channel.requestFileRange(2, index: 1, offset: 0, count: 65536)
        ChannelHex.same(rangeRequest, client.wire.one())

        client.channel.receive(ChannelHex.bytes(rangeResponse))
        let file = ChannelBytes.single(client.files)
        XCTAssertEqual(file?.streamId, 2)
        XCTAssertEqual(file?.data.map { String(decoding: $0, as: UTF8.self) }, fox)
    }

    // 4.4.3.1 and 4.4.4.1: the server asks for the size of a file.
    func testFileSizeAskedByTheServer() throws {
        let client = startedLikeTheExamples()

        client.channel.receive(ChannelHex.bytes(sizeRequest))
        XCTAssertEqual(
            ChannelBytes.single(client.fileRequests), FileContentsRequest(streamId: 2, index: 1, isSizeRequest: true, offset: 0, count: 8, clipDataId: nil))

        try client.channel.sendFileSize(2, 44)
        ChannelHex.same(sizeResponse, client.wire.one())
    }

    // 4.4.3.2 and 4.4.4.2: the server asks for the contents of a file.
    func testFileContentsAskedByTheServer() {
        let client = startedLikeTheExamples()

        client.channel.receive(ChannelHex.bytes(rangeRequest))
        XCTAssertEqual(
            ChannelBytes.single(client.fileRequests),
            FileContentsRequest(streamId: 2, index: 1, isSizeRequest: false, offset: 0, count: 65536, clipDataId: nil))

        client.channel.sendFileContents(2, Array(fox.utf8))
        ChannelHex.same(rangeResponse, client.wire.one())
    }

    // 4.4.5 Metafile Data Contained in a Format Data Response PDU. The channel does not look into the data of
    // a format: the Packed Metafile Payload arrives as the server sent it.
    func testMetafileDataArrivesUntouched() {
        let example = ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_4_5)
        let client = startedLikeTheExamples()
        client.channel.receive(ChannelHex.bytes(copyFormatList))

        client.channel.requestData(ClipboardFormats.metafilePicture)
        client.channel.receive(example)

        guard let received = ChannelBytes.single(client.data), let data = received else { return XCTFail("no data") }
        XCTAssertEqual(data.count, 2586)
        ChannelHex.same(example[8...], data)
        XCTAssertEqual(B.read32(data, 0), 8)
        XCTAssertEqual(B.read32(data, 4), 556)
        XCTAssertEqual(B.read32(data, 8), 423)
    }

    // 4.4.6 Palette Data Contained in a Format Data Response PDU: 216 palette entries of four bytes.
    func testPaletteDataArrivesUntouched() {
        let example = ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_4_6)
        let client = startedLikeTheExamples()
        client.channel.receive(ClipServer.longFormatList((ClipboardFormats.palette, nil)))

        client.channel.requestData(ClipboardFormats.palette)
        client.channel.receive(example)

        guard let received = ChannelBytes.single(client.data), let data = received else { return XCTFail("no data") }
        XCTAssertEqual(data.count, 216 * 4)
        ChannelHex.same(example[8...], data)
        ChannelHex.same("33 00 00 00", data[4..<8])
        ChannelHex.same("ff ff ff 00", data[(215 * 4)..<(216 * 4)])
    }

    // 4.5 Retrieving a File List: 4.5.1 and 4.5.4 from the server, 4.5.2 and 4.5.3 from the client.
    func testFileListRetrievedByTheClient() {
        let client = startedLikeTheExamples()

        client.channel.receive(ChannelHex.bytes(fileFormatList))
        ChannelHex.same(formatListResponse, client.wire.one())
        let formats = ChannelBytes.single(client.remote) ?? []
        XCTAssertEqual(formats, [ClipFormat(0xC079, "FileGroupDescriptorW")])
        XCTAssertEqual(FileGroupDescriptor.findFormat(formats), 0xC079)

        client.channel.requestData(0xC079)
        ChannelHex.same(fileListRequest, client.wire.one())

        client.channel.receive(ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_5_4))
        let files = FileGroupDescriptor.decode((ChannelBytes.single(client.data) ?? nil) ?? [])

        // The annotation of the example reads the time as 25 October 2009, 21:17 - on a clock in Redmond,
        // seven hours behind UTC.
        let seconds = FileGroupDescriptor.date(fromFileTime: written / 10_000_000 * 10_000_000)
        XCTAssertEqual(seconds, ISO8601DateFormatter().date(from: "2009-10-26T04:17:04Z"))
        XCTAssertEqual(files?.count, 2)
        XCTAssertEqual(
            files,
            [
                ClipFile(name: "File1.txt", size: 44, lastWriteFileTime: written, attributes: FileGroupDescriptor.attributeArchive),
                ClipFile(name: "File2.txt", size: 10, lastWriteFileTime: written, attributes: FileGroupDescriptor.attributeArchive),
            ])
    }

    // 4.5.1 to 4.5.4 the other way round: the client offers the two files and the server fetches the list.
    func testFileListRetrievedByTheServer() throws {
        let example = ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_5_4)
        let client = startedLikeTheExamples()

        try client.channel.announceFormats([ClipFormat(0xC079, FileGroupDescriptor.formatName)])
        ChannelHex.same(fileFormatList, client.wire.one())
        client.channel.receive(ChannelHex.bytes(formatListResponse))

        client.channel.receive(ChannelHex.bytes(fileListRequest))
        client.channel.sendData(try FileGroupDescriptor.encode([
            ClipFile(name: "File1.txt", size: 44, lastWriteFileTime: written, attributes: FileGroupDescriptor.attributeArchive),
            ClipFile(name: "File2.txt", size: 10, lastWriteFileTime: written, attributes: FileGroupDescriptor.attributeArchive),
        ]))

        ChannelHex.same(example, client.wire.one())
    }

    // Every example a server can send, cut off after each of its bytes: nothing is thrown, nothing is answered
    // that was not asked, and the complete message still works afterwards.
    func testTruncatedExamplesAreDropped() {
        let examples = [
            serverCapabilities, monitorReady, initialFormatList, formatListResponse, copyFormatList, lockData, unlockData,
            textRequest, textResponse, sizeRequest, rangeRequest, sizeResponse, rangeResponse, fileFormatList, fileListRequest,
            ChannelSpecDumps.rdpeclip_4_4_5, ChannelSpecDumps.rdpeclip_4_4_6, ChannelSpecDumps.rdpeclip_4_5_4,
        ]

        for message in examples.map(ChannelHex.bytes) {
            let client = startedLikeTheExamples()
            for length in 0..<message.count {
                client.channel.receive(Array(message[0..<length]))

                // A header that promises more than there is: the message is dropped whole.
                XCTAssertTrue(client.takeEvents().isEmpty)
                client.wire.nothing()
            }

            XCTAssertEqual(client.wire.log.count, message.count)
            client.channel.receive(message)
        }
    }
}

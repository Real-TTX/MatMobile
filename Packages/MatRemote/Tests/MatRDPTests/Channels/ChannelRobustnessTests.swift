import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/RobustnessTests.cs: random input into every receive - nothing may escape, nothing may pile up, and the
// channel must still work afterwards. The buffers are built from pieces of real messages, so they get past the first checks and into the parts
// of the code that a server's mistakes or malice would reach.
//
// C# also bounds the bytes allocated over all rounds (GC.GetAllocatedBytesForCurrentThread); Swift has no such counter, so that bound is
// left out. The random numbers are this file's own (ChannelRandom), not .NET's.
final class ChannelRobustnessTests: XCTestCase {
    private let rounds = 30000

    // A random buffer: noise, or a real message with bytes changed, cut off or run on.
    private func mangled(_ random: inout ChannelRandom, _ seeds: [[UInt8]]) -> [UInt8] {
        let kind = random.next(4)
        if kind == 0 {
            return random.bytes(random.next(0, 64))
        }

        var message = seeds[random.next(seeds.count)]
        var flips = random.next(1, 4)
        while flips > 0 && !message.isEmpty {
            message[random.next(message.count)] = UInt8(random.next(256))
            flips -= 1
        }

        switch kind {
        case 1:
            return message
        case 2:
            return Array(message[0..<random.next(0, message.count + 1)])
        default:
            return message + random.bytes(random.next(1, 40))
        }
    }

    func testClipboard() throws {
        var random = ChannelRandom(1)
        let seeds: [[UInt8]] = [
            ClipServer.capabilities(0x3E),
            ClipServer.monitorReady(),
            ClipServer.longFormatList((13, nil), (0xC0BC, "FileGroupDescriptorW")),
            ClipServer.shortFormatList(true, (1, "x")),
            ClipServer.formatListResponse(true),
            ClipServer.dataRequest(13),
            ClipServer.dataResponse([1, 2, 3, 4]),
            ClipServer.fileSizeRequest(1, 0, 5),
            ClipServer.fileRangeRequest(2, 0, 0x1_0000_0000, 100),
            ClipServer.fileResponse(1, B.le64(9)),
            ClipServer.lock(4),
            ClipServer.unlock(4),
            ChannelHex.bytes(ChannelSpecDumps.rdpeclip_4_5_4),
        ]
        let client = ClipClient.started()
        let channel = client.channel
        try channel.announceFormats([ClipFormat(13), ClipFormat(0xC0D0, "FileGroupDescriptorW")])

        // The application answers what it is asked and asks things of its own, as a real one would.
        let dataRequested = channel.onDataRequested
        channel.onDataRequested = { format in
            try dataRequested?(format)
            channel.sendData([1])
        }
        let fileContentsRequested = channel.onFileContentsRequested
        channel.onFileContentsRequested = { request in
            try fileContentsRequested?(request)
            if request.isSizeRequest {
                try channel.sendFileSize(request.streamId, 10)
            } else {
                channel.sendFileContents(request.streamId, [UInt8](repeating: 0, count: min(request.count, 16)))
            }
        }
        let remoteFormats = channel.onRemoteFormats
        channel.onRemoteFormats = { formats in
            try remoteFormats?(formats)
            channel.requestData(formats.first?.id ?? 13)
        }

        for round in 0..<rounds {
            channel.receive(mangled(&random, seeds))
            if round % 100 == 0 {
                _ = client.wire.take()
                client.wire.clearLog()
                client.events.removeAll()
                client.data.removeAll()
                client.files.removeAll()
                client.fileRequests.removeAll()
                client.remote.removeAll()
            }
        }

        // Still a working clipboard.
        channel.receive(ClipServer.capabilities(0x3E))
        channel.receive(ClipServer.monitorReady())
        channel.receive(ClipServer.longFormatList((13, nil)))
        _ = client.wire.take()
        client.data.removeAll()
        channel.requestData(13)
        channel.receive(ClipServer.dataResponse([7, 0, 0, 0]))
        ChannelHex.same("07 00 00 00", (ChannelBytes.single(client.data) ?? nil) ?? nil)
    }

    func testDynamicChannelsAndDisplayControl() throws {
        var random = ChannelRandom(2)
        var seeds: [[UInt8]] = [
            DvcServer.capabilities(2),
            DvcServer.capabilities(3),
            DvcServer.create(3, "testdvc"),
            DvcServer.create(0x1234, DisplayControlChannel.channelName, 1),
            DvcServer.dataFirst(3, 3000, [UInt8](repeating: 0, count: 100)),
            DvcServer.dataFirst(0x1234, 0xFFFF_FFFF, [UInt8](repeating: 0, count: 100), 1, 2),
            DvcServer.data(3, [UInt8](repeating: 0, count: 200)),
            DvcServer.data(0x1234, ChannelHex.bytes("05 00 00 00 14 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00"), 1),
            DvcServer.close(3),
            DvcServer.close(0x1234, 1),
            [0x64, 0x03, 0x7b, 0x0c, 0xe0, 0x26, 0x38, 0xc4, 0x3f, 0xf4, 0x74, 0x01],
            [0x80, 0x00, 0x08, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00],
        ]
        let channels = DynamicChannels()
        let wire = ChannelWire(channels)
        let test = RecordingChannel("testdvc")
        let display = DisplayControlChannel()
        try channels.register(test)
        try channels.register(display)

        // The display asks for sizes whenever it can.
        var sizes = ChannelRandom(20)
        display.onReady = { display.setSize(width: sizes.next(-10, 10000), height: sizes.next(-10, 10000)) }

        for round in 0..<rounds {
            channels.receive(mangled(&random, seeds))
            if round % 100 == 0 {
                _ = wire.take()
                wire.clearLog()
                test.messages.removeAll()
                test.events.removeAll()
            }
        }

        // Still a working manager.
        channels.closed()
        channels.receive(DvcServer.capabilities(2))
        channels.receive(DvcServer.create(9, "testdvc"))
        channels.receive(DvcServer.data(9, [1, 2]))
        ChannelHex.same("01 02", test.messages.last)

        // The display channel on its own, fed directly.
        let alone = DisplayControlChannel()
        alone.send = { _ in }
        alone.log = { _ in }
        seeds = [ChannelHex.bytes("05 00 00 00 14 00 00 00 10 00 00 00 00 20 00 00 00 20 00 00")]
        for _ in 0..<rounds {
            alone.receive(mangled(&random, seeds))
            if alone.isReady {
                XCTAssertTrue(alone.setSize(width: random.next(), height: random.next()))
            }
        }
    }

    func testSound() {
        var random = ChannelRandom(3)
        func pcm(_ rate: UInt32, _ channels: UInt16) -> [UInt8] {
            [1, 0] + B.le16(channels) + B.le32(rate) + B.le32(rate * UInt32(channels) * 2) + B.le16(channels * 2) + [16, 0, 0, 0]
        }
        let seeds: [[UInt8]] = [
            [0x07, 0, 0x38, 0] + [UInt8](repeating: 0, count: 14) + [2, 0, 0, 8, 0, 0] + pcm(48000, 2) + pcm(44100, 1),
            [0x06, 0, 0x08, 0, 0x34, 0x12, 0x08, 0x00, 1, 2, 3, 4],
            [0x02, 0, 0x18, 0, 1, 0, 1, 0, 5, 0, 0, 0, 1, 2, 3, 4],
            [0, 0, 0, 0] + [UInt8](repeating: 0, count: 12),
            [0x0D, 0, 0x1C, 0, 1, 0, 0, 0, 6, 0, 0, 0, 1, 2, 3, 4] + [UInt8](repeating: 0, count: 16),
            [0x01, 0, 0, 0],
            [0x03, 0, 4, 0, 1, 2, 3, 4],
        ]
        let channel = SoundChannel()
        let wire = ChannelWire(channel)
        var played = 0
        channel.onSamples = { pcm, rate, channels in
            XCTAssertEqual(pcm.count % (channels * 2), 0)
            XCTAssertTrue((8000...192_000).contains(rate))
            played += 1
        }

        for round in 0..<rounds {
            channel.receive(mangled(&random, seeds))
            if round % 100 == 0 {
                _ = wire.take()
                wire.clearLog()
            }
        }

        XCTAssertGreaterThan(played, 0)

        // Still a working player.
        channel.closed()
        channel.receive(seeds[0])
        _ = wire.take()
        channel.receive(seeds[4])
        ChannelHex.same("05 00 04 00 01 00 06 00", wire.one())
    }

    func testChunks() {
        var random = ChannelRandom(4)
        var chunks: [[UInt8]] = []
        ChannelChunks.split([UInt8](repeating: 0, count: 5000), chunkSize: 1600, showProtocol: false) { chunks.append($0) }
        ChannelChunks.split([1, 2, 3], chunkSize: 1600, showProtocol: true) { chunks.append($0) }
        let reassembler = ChannelReassembler()
        reassembler.log = { _ in }

        for _ in 0..<rounds {
            if let message = reassembler.add(mangled(&random, chunks)) {
                XCTAssertTrue((0...(5000 + 64)).contains(message.count))
            }
            XCTAssertLessThanOrEqual(reassembler.reservedCapacity, 80 * 1024)  // the buffer's real capacity; C#: 80 KB a buffer
        }
    }
}

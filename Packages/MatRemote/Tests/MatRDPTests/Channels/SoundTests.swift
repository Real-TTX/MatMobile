import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/SoundTests.cs: the audio output channel - the annotated examples of MS-RDPEA section 4, a whole sequence,
// and what a server can get wrong.
final class SoundTests: XCTestCase {
    // 4.1.1 Server Audio Formats and Version PDU: version 5, five formats - PCM 22050 Hz stereo 16 bit, A-law,
    // mu-law, ADPCM and DVI ADPCM.
    private let serverFormatsExample = """
        07 2b 90 00 08 fb 8b 00 e0 f1 09 00 70 27 1f 77
        00 00 05 00 ff 05 00 00 01 00 02 00 22 56 00 00
        88 58 01 00 04 00 10 00 00 00 06 00 02 00 22 56
        00 00 44 ac 00 00 02 00 08 00 00 00 07 00 02 00
        22 56 00 00 44 ac 00 00 02 00 08 00 00 00 02 00
        02 00 22 56 00 00 27 57 00 00 00 04 04 00 20 00
        f4 03 07 00 00 01 00 00 00 02 00 ff 00 00 00 00
        c0 00 40 00 f0 00 00 00 cc 01 30 ff 88 01 18 ff
        11 00 02 00 22 56 00 00 b9 56 00 00 00 04 04 00
        02 00 f9 03
        """

    // 4.1.2 Client Audio Formats and Version PDU, as far as it is this client's to say: the example's client
    // takes all five formats and can set the volume; this one takes the PCM and leaves the volume to the
    // server. The format itself goes back as it came.
    private let pcmFormatOfTheExample = "01 00 02 00 22 56 00 00 88 58 01 00 04 00 10 00 00 00"

    // 4.1.3 Training PDU: time stamp 0x89da, 1024 bytes in all. The example prints its beginning and its end.
    private let trainingStart = """
        06 23 fc 03 da 89 00 04 52 90 49 f1 f1 bb e9 eb
        b3 a6 db 3c 87 0c 3e 99 24 5e 0d 1c 06 b7 47 de
        b3 12 4d c8 43 bb 8b a6 1f 03 5a 7d 09 38 25 1f
        5d d4 cb fc 96 f5 45 3b 13 0d 89 0a 1c db ae 32
        """

    private let trainingEnd = """
        20 9a 50 ee 40 78 36 fd 12 49 32 f6 9e 7d 49 dc
        ad 4f 14 f2 44 40 66 d0 6b c4 30 b7 32 3b a1 22
        f6 22 91 9d e1 8b 1f da b0 ca 99 02 b9 72 9d 49
        """

    // 4.1.4 Training Confirm PDU (its pad byte is 0x55 in the example and arbitrary by definition).
    private let trainingConfirm = "06 55 04 00 da 89 00 04"

    // 4.2.1 WaveInfo PDU: time stamp 0xadd7, format 15, block 8, the first four bytes of 585 bytes of sound.
    private let waveInfoExample = "02 7e 51 02 d7 ad 0f 00 08 00 00 00 20 48 17 d6"

    // 4.2.2 Wave PDU: four bytes of padding and the other 581 bytes. Again the example prints both ends.
    private let waveStart = """
        00 00 00 00 84 02 80 24 49 92 24 89 02 80 24 49
        92 24 89 02 80 24 49 92 24 89 02 80 24 49 92 24
        09 82 74 61 4d 28 00 48 92 24 49 92 28 00 48 92
        """

    private let waveEnd = """
        0f 7b de 20 b2 2a 72 74 37 d9 bc dd 5f 4d 0b 58
        a5 05 a9 12 3c 19 40 59 6a 48 aa 4e 11 4c 51 63
        55 cd 57 1f f8 91 ba 48 aa
        """

    // 4.2.3 Wave Confirm PDU: time stamp 0x5ab7, block 8 (pad bytes 0x39 and 0x77, arbitrary).
    private let waveConfirm = "05 39 04 00 b7 5a 08 77"

    // 4.2.4 Wave2 PDU: time stamp 0xa116, format 3, block 2, audio time stamp 0x0dacb8c2, 248 bytes of sound.
    private let wave2Start = """
        0d 00 04 01 16 a1 03 00 02 00 00 00 c2 b8 ac 0d
        27 0c 45 83 04 84 82 20 b0 48 6c 18 0d 84 84 c3
        41 10 50 2a 11 19 84 42 a1 11 81 44 40 21 08 08
        4b fe c7 24 3c 1c 9f 07 45 9a 07 0e 13 28 a5 ba
        60 c4 03 c5 f8 57 1d d6 5a 2b f3 4f 83 9e 5f 04
        """

    private let wave2End = """
        b1 51 00 09 8b 26 04 c1 71 41 71 34 eb bc 01 25
        45 c6 e0 14 2c 0c 20 b1 6b 67 d8 10 5c 48 a8 2e
        b0 dc 44 ba 53 00 55 c0
        """

    // A message of which the specification prints the two ends: what lies between is filled in.
    private func elided(_ length: Int, _ start: String, _ end: String) -> [UInt8] {
        var message = (0..<length).map { UInt8(truncatingIfNeeded: $0 * 5) }
        let head = ChannelHex.bytes(start)
        message.replaceSubrange(0..<head.count, with: head)
        let tail = ChannelHex.bytes(end)
        message.replaceSubrange((length - tail.count)..<length, with: tail)
        return message
    }

    private func format(_ tag: UInt16, _ channels: UInt16, _ rate: UInt32, _ bits: UInt16, _ extra: [UInt8] = []) -> [UInt8] {
        let align = UInt16(Int(channels) * Int(bits) / 8)
        return B.le16(tag) + B.le16(channels) + B.le32(rate) + B.le32(rate &* UInt32(align)) + B.le16(align) + B.le16(bits)
            + B.le16(UInt16(extra.count)) + extra
    }

    private func pcm(_ rate: UInt32, _ channels: UInt16) -> [UInt8] { format(1, channels, rate, 16) }

    // A Server Audio Formats and Version PDU. Flags, volume, pitch and port are whatever the server had in
    // memory (MS-RDPEA 2.2.2.1): here they are set to values that would mislead a reader who used them.
    private func serverFormats(_ version: UInt16, _ formats: [[UInt8]]) -> [UInt8] {
        let list = formats.flatMap { $0 }
        return [0x07, 0xEE] + B.le16(UInt16(20 + list.count)) + B.le32(0xDEAD_BEEF) + B.le32(0x1234_5678) + B.le32(0x9ABC_DEF0)
            + B.le16(0x1234) + B.le16(UInt16(formats.count)) + [0xFF] + B.le16(version) + [0x77] + list
    }

    private func wave2(_ timeStamp: UInt16, _ format: UInt16, _ block: UInt8, _ sound: [UInt8]) -> [UInt8] {
        [0x0D, 0x00] + B.le16(UInt16(12 + sound.count)) + B.le16(timeStamp) + B.le16(format) + [block, 0xAA, 0xBB, 0xCC] + B.le32(0x1122_3344)
            + sound
    }

    // The two messages a server before version 8 sends for one block.
    private func waves(_ timeStamp: UInt16, _ format: UInt16, _ block: UInt8, _ sound: [UInt8]) -> (info: [UInt8], wave: [UInt8]) {
        (
            [0x02, 0x00] + B.le16(UInt16(sound.count + 8)) + B.le16(timeStamp) + B.le16(format) + [block, 0xAA, 0xBB, 0xCC] + sound[0..<4],
            [0, 0, 0, 0] + sound[4...]
        )
    }

    private func sound(_ length: Int) -> [UInt8] { (0..<length).map { UInt8(truncatingIfNeeded: $0 * 3 + 1) } }

    private final class Player {
        let channel = SoundChannel()
        let wire: ChannelWire
        var played: [(pcm: [UInt8], rate: Int, channels: Int)] = []
        var now: Int64 = 1_000_000

        // How long the handler of onSamples takes, by the channel's clock.
        var playing: Int64 = 0
        var stops = 0

        init() {
            wire = ChannelWire(channel)
            channel.clock = { [unowned self] in now }
            channel.onSamples = { [unowned self] pcm, rate, channels in
                played.append((pcm, rate, channels))
                now += playing
            }
            channel.onStopped = { [unowned self] in stops += 1 }
        }
    }

    // 4.1.1 and 4.1.2: the server's formats, and the client's answer.
    func testFormatsAsInTheSpecification() {
        let player = Player()

        player.channel.receive(ChannelHex.bytes(serverFormatsExample))

        // Version 5 has no quality mode: the answer is one message. It takes the one PCM format of the five,
        // says "alive" and nothing about volume or pitch, has no UDP port and is version 8.
        ChannelHex.same("07 00 26 00 01 00 00 00 ff ff ff ff 00 00 00 00 00 00 01 00 00 08 00 00 " + pcmFormatOfTheExample, player.wire.one())
        XCTAssertTrue(player.wire.log.isEmpty)
    }

    // 4.1.3 and 4.1.4.
    func testTrainingAsInTheSpecification() {
        let player = Player()
        player.channel.receive(ChannelHex.bytes(serverFormatsExample))
        _ = player.wire.take()

        player.channel.receive(elided(1024, trainingStart, trainingEnd))

        let confirm = player.wire.one()
        var example = ChannelHex.bytes(trainingConfirm)
        example[1] = 0
        ChannelHex.same(example, confirm)
    }

    // 4.2.1, 4.2.2 and 4.2.3: a block in two messages and its confirmation.
    func testAWaveInTwoMessagesAsInTheSpecification() {
        let player = Player()

        // The example's sound is in format 15 of the client's list: sixteen formats, the last one mono.
        player.channel.receive(serverFormats(6, (0..<15).map { pcm(UInt32(8000 + $0 * 1000), 2) } + [pcm(11025, 1)]))
        _ = player.wire.take()

        player.channel.receive(ChannelHex.bytes(waveInfoExample))
        player.wire.nothing()
        XCTAssertTrue(player.played.isEmpty)

        // The confirmation carries the time stamp of the WaveInfo plus the milliseconds the client took. The
        // example's client took 44256 of them: 0xadd7 + 44256 = 0x15ab7, of which sixteen bits remain.
        player.playing = 44256
        let wave = elided(585, waveStart, waveEnd)
        player.channel.receive(wave)

        let played = ChannelBytes.single(player.played)
        XCTAssertEqual(played?.rate, 11025)
        XCTAssertEqual(played?.channels, 1)

        // The four bytes of the WaveInfo, then what followed the padding - less the odd byte at the end,
        // which is half a sample.
        ChannelHex.same([0x20, 0x48, 0x17, 0xd6] + wave[4..<584], played?.pcm)

        var example = ChannelHex.bytes(waveConfirm)
        example[1] = 0
        example[7] = 0
        ChannelHex.same(example, player.wire.one())
    }

    // 4.2.4: a block in one message.
    func testAWaveInOneMessageAsInTheSpecification() {
        let player = Player()
        player.channel.receive(serverFormats(8, [pcm(48000, 2), pcm(44100, 2), pcm(22050, 2), pcm(44100, 1)]))
        _ = player.wire.take()

        let wave = elided(264, wave2Start, wave2End)
        player.channel.receive(wave)

        let played = ChannelBytes.single(player.played)
        XCTAssertEqual(played?.rate, 44100)
        XCTAssertEqual(played?.channels, 1)
        XCTAssertEqual(played?.pcm.count, 248)
        ChannelHex.same(wave[16...], played?.pcm)

        // Confirmed at once: the time stamp goes back as it came, with the block number.
        ChannelHex.same("05 00 04 00 16 a1 02 00", player.wire.one())
    }

    func testAWholeSequenceWithBothKindsOfWave() {
        let player = Player()

        // A server of version 8 with formats this client cannot play around the ones it can.
        player.channel.receive(serverFormats(8, [
            format(0xA106, 2, 44100, 16, [1, 2, 3]),     // AAC
            pcm(44100, 2),
            pcm(22050, 2),
            format(6, 2, 22050, 8),                      // A-law
            format(1, 2, 44100, 8),                      // PCM, but 8 bit
            pcm(48000, 2),
            pcm(44100, 1),
        ]))

        // 48000 Hz stereo first, 44100 Hz stereo second, then the rest as the server listed it; and the
        // quality mode, which is asked of a client when both sides are at version 6 or later.
        let sent = player.wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same(
            [
                0x07, 0x00, 0x5C, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
                0x00, 0x00, 0x04, 0x00, 0x00, 0x08, 0x00, 0x00,
            ] + pcm(48000, 2) + pcm(44100, 2) + pcm(22050, 2) + pcm(44100, 1),
            sent[0])
        ChannelHex.same("0c 00 04 00 02 00 00 00", sent[1])

        // The server tries the connection.
        player.channel.receive([0x06, 0x00, 0x04, 0x00, 0x34, 0x12, 0x00, 0x00])
        ChannelHex.same("06 00 04 00 34 12 00 00", player.wire.one())

        // A block in one message, in the first format. Playing it takes seven milliseconds.
        player.playing = 7
        let first = sound(4800)
        player.channel.receive(wave2(0x1000, 0, 1, first))
        ChannelHex.same("05 00 04 00 07 10 01 00", player.wire.one())

        // A block in two messages, in the second format; the time counts from the arrival of the second.
        let second = sound(4410)
        var (info, wave) = waves(0xFFFE, 1, 2, second)
        player.channel.receive(info)
        player.now += 500
        player.wire.nothing()
        player.channel.receive(wave)
        ChannelHex.same("05 00 04 00 05 00 02 00", player.wire.one())

        // Switched off: confirmed all the same, played not at all.
        player.channel.isEnabled = false
        player.channel.receive(wave2(0x2000, 0, 3, first))
        (info, wave) = waves(0x2001, 1, 4, second)
        player.channel.receive(info)
        player.channel.receive(wave)
        XCTAssertEqual(player.wire.take().map { ChannelHex.text($0) }, ["05 00 04 00 00 20 03 00", "05 00 04 00 01 20 04 00"])
        player.channel.isEnabled = true

        // The server stops, changes the volume, and goes on: the format list still stands.
        player.channel.receive([0x01, 0x00, 0x00, 0x00])
        player.channel.receive([0x03, 0x00, 0x04, 0x00, 0xFF, 0x7F, 0xFF, 0x7F])
        player.channel.receive([0x04, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00])
        player.wire.nothing()
        XCTAssertEqual(player.stops, 1)
        player.channel.receive(wave2(0x3000, 3, 5, sound(882)))
        ChannelHex.same("05 00 04 00 07 30 05 00", player.wire.one())

        XCTAssertEqual(player.played.count, 3)
        XCTAssertEqual([player.played[0].rate, player.played[0].channels], [48000, 2])
        ChannelHex.same(first, player.played[0].pcm)

        // 4410 bytes are 1102 frames of two channels and half a frame; the half is not played.
        XCTAssertEqual([player.played[1].rate, player.played[1].channels], [44100, 2])
        ChannelHex.same(second[0..<4408], player.played[1].pcm)
        XCTAssertEqual([player.played[2].rate, player.played[2].channels], [44100, 1])
        XCTAssertTrue(player.wire.log.isEmpty)
    }

    func testFormatsArePickedAndOrdered() {
        let player = Player()

        // Only what a player can do something with: 16-bit PCM, one to eight channels, a sane rate, a block
        // of two bytes per channel and next to no extra data. 48000 Hz stereo and 44100 Hz stereo are listed
        // once, in that order, wherever the server had them.
        player.channel.receive(serverFormats(8, [
            pcm(22050, 1),
            pcm(44100, 2),
            pcm(44100, 2),
            format(1, 0, 44100, 16),
            format(1, 9, 44100, 16),
            pcm(7999, 2),
            pcm(192_001, 2),
            Array(pcm(32000, 2)[0..<12]) + [5, 0, 16, 0, 0, 0],
            format(1, 2, 16000, 16, [UInt8](repeating: 0, count: 65)),
            format(1, 2, 16000, 16, [UInt8](repeating: 0, count: 64)),
            format(0xFFFE, 2, 48000, 16, [UInt8](repeating: 0, count: 22)),
            pcm(48000, 2),
            pcm(8000, 8),
            pcm(192_000, 1),
        ]))

        let answer = player.wire.take()[0]
        XCTAssertEqual(B.read16(answer, 18), 6)
        ChannelHex.same(
            pcm(48000, 2) + pcm(44100, 2) + pcm(22050, 1) + format(1, 2, 16000, 16, [UInt8](repeating: 0, count: 64)) + pcm(8000, 8)
                + pcm(192_000, 1),
            answer[24...])

        // A wave says which format it is in by its place in that list.
        player.channel.receive(wave2(0, 4, 0, sound(64)))
        XCTAssertEqual([player.played[0].rate, player.played[0].channels], [8000, 8])
    }

    func testAServerWithoutPcmGetsAnEmptyListAndPlaysNothing() {
        let player = Player()

        player.channel.receive(serverFormats(8, [format(6, 2, 22050, 8), format(0xA106, 2, 44100, 16)]))

        ChannelHex.same("07 00 14 00 01 00 00 00 ff ff ff ff 00 00 00 00 00 00 00 00 00 08 00 00", player.wire.take()[0])
        XCTAssertEqual(player.wire.log.count, 1)

        // A server that sends sound anyway has it confirmed and not played.
        player.channel.receive(wave2(0x10, 0, 9, sound(64)))
        ChannelHex.same("05 00 04 00 10 00 09 00", player.wire.one())
        XCTAssertTrue(player.played.isEmpty)
    }

    func testTheListStopsAt32Formats() {
        let player = Player()

        player.channel.receive(serverFormats(8, (0..<100).map { pcm(UInt32(8000 + $0), 1) }))

        let answer = player.wire.take()[0]
        XCTAssertEqual(Int(B.read16(answer, 18)), SoundChannel.maxFormats)
        XCTAssertEqual(answer.count, 24 + SoundChannel.maxFormats * 18)
        XCTAssertEqual(Int(B.read16(answer, 2)), answer.count - 4)
    }

    func testTheQualityModeGoesToServersFromVersion6On() {
        for (version, expected) in [(5, false), (6, true), (8, true)] {
            let player = Player()

            player.channel.receive(serverFormats(UInt16(version), [pcm(44100, 2)]))

            XCTAssertEqual(player.wire.take().count, expected ? 2 : 1)
        }
    }

    func testTheTimeStampOfAConfirmationWrapsAround() {
        let player = Player()
        player.channel.receive(serverFormats(8, [pcm(44100, 2)]))
        _ = player.wire.take()

        player.playing = 3
        player.channel.receive(wave2(0xFFFF, 0, 0xFF, sound(8)))
        ChannelHex.same("05 00 04 00 02 00 ff 00", player.wire.one())

        // A handler that takes longer than the time stamp can count: the low sixteen bits.
        player.playing = 70000
        player.channel.receive(wave2(0x0001, 0, 0, sound(8)))
        ChannelHex.same("05 00 04 00 71 11 00 00", player.wire.one())

        // A clock that jumps back does not make the client quicker than the server.
        player.playing = -5000
        player.channel.receive(wave2(0x0100, 0, 1, sound(8)))
        ChannelHex.same("05 00 04 00 00 01 01 00", player.wire.one())
    }

    func testWavesThatDoNotHoldTogetherAreConfirmedAndNotPlayed() {
        let player = Player()
        player.channel.receive(serverFormats(6, [pcm(44100, 2)]))
        _ = player.wire.take()
        let sound = self.sound(400)

        // A format that was never agreed on, in both kinds of wave.
        player.channel.receive(wave2(1, 1, 1, sound))
        var (info, wave) = waves(2, 7, 2, sound)
        player.channel.receive(info)
        player.channel.receive(wave)

        // The second message shorter than the first one announced.
        (info, wave) = waves(3, 0, 3, sound)
        player.channel.receive(info)
        player.channel.receive(Array(wave[0..<399]))

        // A wave without sound, and one with half a frame only.
        player.channel.receive(wave2(4, 0, 4, []))
        player.channel.receive(wave2(5, 0, 5, [1, 2, 3]))

        XCTAssertEqual(
            player.wire.take().map { ChannelHex.text($0) },
            ["05 00 04 00 01 00 01 00", "05 00 04 00 02 00 02 00", "05 00 04 00 03 00 03 00", "05 00 04 00 04 00 04 00", "05 00 04 00 05 00 05 00"])
        XCTAssertTrue(player.played.isEmpty)
        XCTAssertEqual(player.wire.log.count, 3)

        // The sequence is intact: the next block of either kind plays.
        (info, wave) = waves(6, 0, 6, sound)
        player.channel.receive(info)
        player.channel.receive(wave + [0xEE, 0xEE])
        player.channel.receive(wave2(7, 0, 7, sound))
        XCTAssertEqual(player.played.count, 2)
        ChannelHex.same(sound, player.played[0].pcm)
        ChannelHex.same(sound, player.played[1].pcm)
    }

    func testMessagesThatDoNotHoldTogetherAreDropped() {
        let player = Player()
        player.channel.receive(serverFormats(8, [pcm(44100, 2)]))
        _ = player.wire.take()
        let zeros = { (count: Int) in [UInt8](repeating: 0, count: count) }
        let broken: [[UInt8]] = [
            [],
            [0x07, 0x00, 0x14],                                                  // shorter than the header
            [0x0D, 0x00, 0x20, 0x00, 1, 2, 3, 4],                                // a size beyond the message
            [0x0D, 0x00, 0x0B, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],           // a wave too short for its fields
            [0x02, 0x00, 0x10, 0x00, 0, 0, 0, 0, 0, 0, 0],                       // a wave info too short for its fields
            [0x02, 0x00, 0x0B, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4],        // a wave info for less than four bytes of sound
            [0x06, 0x00, 0x03, 0x00, 1, 2, 3],                                   // a training without its size
            [0x07, 0x00, 0x13, 0x00] + zeros(19),                                // formats without their fixed part
            [0x07, 0x00, 0x14, 0x00] + zeros(14) + [2, 0, 0, 8, 0, 0],           // two formats announced, none there
            [0x07, 0x00, 0x26, 0x00] + zeros(14) + [2, 0, 0, 8, 0, 0] + pcm(44100, 2),   // two announced, one there
            [0x07, 0x00, 0x26, 0x00] + zeros(14) + [1, 0, 0, 8, 0, 0] + pcm(44100, 2)[0..<16] + [9, 0],   // extra data that is not there
            [0x08, 0x00, 0x00, 0x00],                                            // sound over UDP: a key ...
            [0x09, 0x00, 0x00, 0x00],
            [0x0A, 0x00, 0x00, 0x00],
            [0x0B, 0x00, 0x00, 0x00],
            [0x0C, 0x00, 0x04, 0x00, 0, 0, 0, 0],                                // the client's own quality mode
            [0x05, 0x00, 0x04, 0x00, 0, 0, 0, 0],                                // the client's own confirmation
            [0x00, 0x00, 0x00, 0x00],
            [0xFF, 0x00, 0x00, 0x00],
        ]

        for message in broken {
            player.channel.receive(message)
        }

        player.wire.nothing()
        XCTAssertTrue(player.played.isEmpty)
        XCTAssertEqual(player.wire.log.count, broken.count)

        // The formats agreed on before are still the formats.
        player.channel.receive(wave2(1, 0, 1, sound(8)))
        XCTAssertEqual(player.played.count, 1)
    }

    func testTheExamplesCutShortAreDropped() {
        let examples = [
            ChannelHex.bytes(serverFormatsExample),
            elided(1024, trainingStart, trainingEnd),
            elided(264, wave2Start, wave2End),
        ]

        for example in examples {
            let player = Player()
            player.channel.receive(serverFormats(8, [pcm(48000, 2), pcm(44100, 2), pcm(22050, 2), pcm(44100, 1)]))
            _ = player.wire.take()
            for length in 0..<example.count {
                player.channel.receive(Array(example[0..<length]))
            }

            // The size in the header covers the whole message, so nothing short of it is one.
            player.wire.nothing()
            XCTAssertTrue(player.played.isEmpty)
            XCTAssertEqual(player.wire.log.count, example.count)
        }

        // The two messages of a wave, each cut short: whatever arrives after a WaveInfo is taken for its
        // Wave, so every cut is confirmed - and never played, and never thrown on.
        let cut = Player()
        cut.channel.receive(serverFormats(6, (0..<16).map { pcm(UInt32(8000 + $0), 1) }))
        _ = cut.wire.take()
        let info = ChannelHex.bytes(waveInfoExample)
        let wave = elided(585, waveStart, waveEnd)
        for length in 0..<info.count {
            cut.channel.receive(Array(info[0..<length]))
        }

        cut.wire.nothing()
        for length in 0..<wave.count {
            cut.channel.receive(info)
            cut.channel.receive(Array(wave[0..<length]))
        }

        XCTAssertEqual(cut.wire.take().count, wave.count)
        XCTAssertTrue(cut.played.isEmpty)
    }

    func testASessionThatEndsForgetsTheFormats() {
        let player = Player()
        player.channel.receive(serverFormats(6, [pcm(44100, 2)]))
        let (info, wave) = waves(1, 0, 1, sound(8))
        player.channel.receive(info)
        _ = player.wire.take()

        player.channel.closed()

        // What would have been the second half of a wave is a message like any other again.
        player.channel.receive(wave)
        player.channel.receive(wave2(2, 0, 2, sound(8)))
        XCTAssertTrue(player.played.isEmpty)
        ChannelHex.same("05 00 04 00 02 00 02 00", player.wire.one())

        player.channel.receive(serverFormats(8, [pcm(48000, 2)]))
        _ = player.wire.take()
        player.channel.receive(wave2(3, 0, 3, sound(8)))
        XCTAssertEqual([player.played[0].rate, player.played[0].channels], [48000, 2])
    }

    func testAHandlerOrASendThatThrowsIsReported() {
        let player = Player()

        // C#: a second handler added to the event; here the one closure calls the player's and then throws.
        let recording = player.channel.onSamples
        player.channel.onSamples = { pcm, rate, channels in
            try recording?(pcm, rate, channels)
            throw ChannelTestError("no speaker")
        }
        player.channel.receive(serverFormats(8, [pcm(48000, 2)]))
        _ = player.wire.take()

        // The block is confirmed all the same.
        player.channel.receive(wave2(3, 0, 3, sound(8)))
        XCTAssertEqual(player.wire.take().count, 1)
        XCTAssertTrue(ChannelBytes.single(player.wire.log)?.contains("no speaker") ?? false)

        player.channel.send = { _ in throw ChannelTestError("gone") }
        player.channel.receive(wave2(4, 0, 4, sound(8)))
        XCTAssertEqual(player.wire.log.count, 3)

        player.channel.send = nil
        player.channel.receive(wave2(5, 0, 5, sound(8)))
        XCTAssertEqual(player.wire.log.count, 5)
    }

    func testTheOptionsAskForNoCompression() {
        let channel = SoundChannel()

        XCTAssertEqual(channel.name, "rdpsnd")
        XCTAssertEqual(channel.options, 0xC000_0000)
        XCTAssertTrue(channel.isEnabled)
    }
}

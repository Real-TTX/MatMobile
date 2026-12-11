import Foundation

// Matgate Mat.Remote/Rdp/Channels/SoundChannel.cs.
//
// What the remote desktop plays (MS-RDPEA), over the "rdpsnd" static channel. The server lists the formats it
// can send; the client answers with the ones it takes - here plain 16-bit PCM and nothing else, so no decoder
// is needed - and the server then sends the sound in blocks, each of which the client confirms. The server
// measures the way to the client by those confirmations.
//
// Everything happens on the thread that calls receive; isEnabled may be set from any thread.
public final class SoundChannel: StaticChannel {
    // The version this client announces. From 8 on a server sends a block in one message (Wave2) instead of
    // two (WaveInfo and Wave); both are understood.
    public static let clientVersion: UInt16 = 8

    // The client's list is at most this long. No server has that many PCM formats, and a block names its
    // format by its place in this list.
    public static let maxFormats = 32

    private static let typeClose: UInt8 = 0x01
    private static let typeWaveInfo: UInt8 = 0x02
    private static let typeSetVolume: UInt8 = 0x03
    private static let typeSetPitch: UInt8 = 0x04
    private static let typeWaveConfirm: UInt8 = 0x05
    private static let typeTraining: UInt8 = 0x06
    private static let typeFormats: UInt8 = 0x07
    private static let typeCryptKey: UInt8 = 0x08
    private static let typeWaveEncrypt: UInt8 = 0x09
    private static let typeUdpWave: UInt8 = 0x0A
    private static let typeUdpWaveLast: UInt8 = 0x0B
    private static let typeQualityMode: UInt8 = 0x0C
    private static let typeWave2: UInt8 = 0x0D

    private static let headerLength = 4
    private static let formatLength = 18
    private static let pcm: UInt16 = 0x0001

    // PCM has no extra format data; a few bytes of it are tolerated, a list that would no longer fit into
    // the 16-bit size of the answer is not.
    private static let maxFormatExtra = 64

    // TSSNDCAPS_ALIVE: the client takes sound. Volume and pitch are not announced, so the server applies its
    // volume to the samples itself and has no reason to send either.
    private static let alive: UInt32 = 0x0000_0001

    // HIGH_QUALITY: the best format on the list, whatever the bandwidth. The list only has PCM anyway.
    private static let highQuality: UInt16 = 0x0002

    private var formats: [Format] = []
    private let enabledGate = ChannelLock()
    private var enabled = true
    private var serverVersion: UInt16 = 0

    // A WaveInfo PDU is under way: the next message is its Wave PDU, which has no header of its own.
    private var waveExpected = false
    private var waveTimeStamp: UInt16 = 0
    private var waveFormat: UInt16 = 0
    private var waveBlock: UInt8 = 0
    private var waveLength = 0
    private var waveStart: UInt32 = 0

    private struct Format: Equatable {
        let rate: Int
        let channels: Int
    }

    public override init() {}

    public override var name: String { "rdpsnd" }

    // Interleaved 16-bit little-endian PCM as it came from the server, with its rate and channel count. The
    // block is confirmed to the server when the handler returns.
    public var onSamples: (([UInt8], Int, Int) throws -> Void)?

    // The server stopped sending (SNDC_CLOSE): what was played is complete, the next samples start anew.
    public var onStopped: (() throws -> Void)?

    // When false, wave data is confirmed but not raised.
    public var isEnabled: Bool {
        get { enabledGate { enabled } }
        set { enabledGate { enabled = newValue } }
    }

    // Milliseconds from a clock that only goes forward; the tests bring their own.
    var clock: () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }

    public override func receive(_ message: [UInt8]) {
        let arrived = clock()
        if waveExpected {
            wave(message, arrived)
            return
        }

        // The pad byte between type and size is arbitrary.
        if message.count < Self.headerLength {
            report("dropped a message shorter than its header")
            return
        }

        let type = message[0]
        let size = Int(UInt16(message[2]) | UInt16(message[3]) << 8)
        if type == Self.typeWaveInfo {
            // Its size counts the sound of the Wave PDU that follows, not what is in this message.
            waveInfo(Array(message[Self.headerLength...]), UInt16(size))
            return
        }

        if size > message.count - Self.headerLength {
            report("dropped message \(type): it says \(size) bytes and has \(message.count - Self.headerLength)")
            return
        }

        let body = Array(message[Self.headerLength..<Self.headerLength + size])
        switch type {
        case Self.typeFormats:
            serverFormats(body)
        case Self.typeTraining:
            training(body)
        case Self.typeWave2:
            wave2(body, arrived)
        case Self.typeClose:
            ChannelGuard.raise(onStopped, log: log, what: "rdpsnd: the handler of Stopped")
        case Self.typeSetVolume, Self.typeSetPitch:
            // Neither was announced as something this client does.
            break
        case Self.typeCryptKey, Self.typeWaveEncrypt, Self.typeUdpWave, Self.typeUdpWaveLast:
            report("ignored message \(type), which belongs to sound over UDP")
        default:
            report("ignored message \(type), which this client does not know")
        }
    }

    public override func closed() {
        formats.removeAll()
        serverVersion = 0
        waveExpected = false
    }

    private func serverFormats(_ body: [UInt8]) {
        // Flags, volume, pitch and the UDP port mean nothing in the server's message; then the number of
        // formats, the block number the server starts counting from, its version and a pad byte.
        var reader = ChannelByteReader(body)
        guard reader.skip(14), let count = reader.u16(), reader.skip(1), let version = reader.u16(), reader.skip(1) else {
            report("dropped formats too short for their fixed part")
            return
        }

        var first: [(format: Format, wire: [UInt8])] = []
        var others: [(format: Format, wire: [UInt8])] = []
        for _ in 0..<Int(count) {
            let start = reader.rest
            guard let tag = reader.u16(), let channels = reader.u16(), let rate = reader.u32(), reader.skip(4),
                  let align = reader.u16(), let bits = reader.u16(), let extra = reader.u16(), reader.skip(extra)
            else {
                report("dropped formats: the list is shorter than it says")
                return
            }

            // Anything that is not plain 16-bit PCM in a shape a player can do something with is left out.
            if tag != Self.pcm || bits != 16 || channels < 1 || channels > 8 || rate < 8000 || rate > 192_000 || Int(align) != Int(channels) * 2
                || Int(extra) > Self.maxFormatExtra {
                continue
            }

            // The server has to find each format in its own list again, so it goes back byte for byte.
            let entry = (format: Format(rate: Int(rate), channels: Int(channels)), wire: Array(start[0..<(Self.formatLength + Int(extra))]))
            if channels == 2 && (rate == 48000 || rate == 44100) {
                // 48000 Hz stereo before 44100 Hz stereo, each once.
                if !first.contains(where: { $0.format == entry.format }) {
                    first.insert(entry, at: rate == 48000 ? 0 : first.count)
                }
            } else if others.count < Self.maxFormats {
                others.append(entry)
            }
        }

        // A new list starts everything over: block numbers and format numbers count from here.
        let offered = Array((first + others).prefix(Self.maxFormats))
        formats = offered.map(\.format)
        serverVersion = version
        waveExpected = false

        let length = 20 + offered.reduce(0) { $0 + $1.wire.count }
        let answer = Self.message(Self.typeFormats, length)
            .u32(Self.alive)
            .u32(0xFFFF_FFFF)
            .u32(0)
            .u16(0)
            .u16(UInt16(offered.count))
            .u8(0)
            .u16(Self.clientVersion)
            .u8(0)
        for entry in offered {
            answer.bytes(entry.wire)
        }

        transmit(answer.toArray())
        if version >= 6 {
            // Asked of a client whenever both sides are at version 6 or later (MS-RDPEA 3.2.5.1.1.3).
            transmit(Self.message(Self.typeQualityMode, 4).u16(Self.highQuality).u16(0).toArray())
        }

        if offered.isEmpty {
            report("the server offers no 16-bit PCM: there will be no sound")
        }
    }

    // The server measures the connection: time stamp and size go back as they came.
    private func training(_ body: [UInt8]) {
        if body.count < 4 {
            report("dropped a training message that is too short")
            return
        }

        transmit(Self.message(Self.typeTraining, 4).bytes(body[0..<4]).toArray())
    }

    // The first of two messages for one block: time stamp, format, block number and the first four bytes of
    // the sound. The rest follows in a message of its own.
    private func waveInfo(_ body: [UInt8], _ size: UInt16) {
        // The size is that of the sound plus the eight bytes before it in this message.
        if body.count < 12 || size < 12 {
            report("dropped a wave info that is too short")
            return
        }

        waveTimeStamp = UInt16(body[0]) | UInt16(body[1]) << 8
        waveFormat = UInt16(body[2]) | UInt16(body[3]) << 8
        waveBlock = body[4]
        waveStart = UInt32(body[8]) | UInt32(body[9]) << 8 | UInt32(body[10]) << 16 | UInt32(body[11]) << 24
        waveLength = Int(size) - 8
        waveExpected = true
    }

    // The second message: four bytes of padding where the first four bytes of the sound belong, then the rest.
    private func wave(_ message: [UInt8], _ arrived: Int64) {
        waveExpected = false
        var sound: [UInt8]?
        if message.count < waveLength {
            report("dropped a wave of \(message.count) bytes that was announced with \(waveLength)")
        } else if isEnabled && playable(waveFormat, waveLength) {
            var block = Array(message[0..<waveLength])
            for i in 0..<4 { block[i] = UInt8((waveStart >> (8 * UInt32(i))) & 0xFF) }
            sound = block
        }

        play(sound, waveFormat, waveTimeStamp, waveBlock, arrived)
    }

    // A block in one message: time stamp, format, block number, the time the server took the sound, the sound.
    private func wave2(_ body: [UInt8], _ arrived: Int64) {
        if body.count < 12 {
            report("dropped a wave that is too short")
            return
        }

        let timeStamp = UInt16(body[0]) | UInt16(body[1]) << 8
        let format = UInt16(body[2]) | UInt16(body[3]) << 8
        let block = body[4]
        let data = Array(body[12...])
        play(isEnabled && playable(format, data.count) ? data : nil, format, timeStamp, block, arrived)
    }

    private func playable(_ format: UInt16, _ length: Int) -> Bool {
        if Int(format) >= formats.count {
            report("dropped a wave in format \(format), which was never agreed on")
            return false
        }

        return length > 0
    }

    // Hands the sound on and confirms the block. A block is confirmed whatever became of it - played, switched
    // off or dropped - because the server counts on it (MS-RDPEA 1.3.2.2).
    private func play(_ sound: [UInt8]?, _ format: UInt16, _ timeStamp: UInt16, _ block: UInt8, _ arrived: Int64) {
        if let sound {
            // Only whole sample frames: a player cannot do anything with half of one.
            let known = formats[Int(format)]
            let whole = sound.count - sound.count % (known.channels * 2)
            if whole > 0 {
                let pcm = whole == sound.count ? sound : Array(sound[0..<whole])
                ChannelGuard.raise(onSamples, pcm, known.rate, known.channels, log: log, what: "rdpsnd: the handler of Samples")
            }
        }

        // The server's time stamp plus the milliseconds between the block's arrival and this confirmation
        // (MS-RDPEA 3.2.5.2.1.6), in 16 bits that wrap around.
        let held = max(0, clock() - arrived)
        transmit(Self.message(Self.typeWaveConfirm, 4).u16(UInt16(truncatingIfNeeded: Int64(timeStamp) + held)).u8(block).u8(0).toArray())
    }

    private func transmit(_ message: [UInt8]) {
        guard let send else {
            report("a message is dropped, the channel has no way to send yet")
            return
        }

        do {
            try send(message)
        } catch {
            // The connection is going down; the core notices that by itself.
            report("sending failed: " + ChannelGuard.describe(error))
        }
    }

    private static func message(_ type: UInt8, _ length: Int) -> ChannelByteWriter {
        ChannelByteWriter(headerLength + length).u8(type).u8(0).u16(UInt16(truncatingIfNeeded: length))
    }
}

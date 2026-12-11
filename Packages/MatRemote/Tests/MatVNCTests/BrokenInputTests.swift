@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/BrokenInputTests.cs: what a server sends cannot be trusted. Whatever arrives – a rectangle that breaks off, one
// with bytes changed, plain noise – a decoder either draws something or ends with a VncError. Never out of its memory (in Swift that would be a
// crash of the whole test run, not a failed assertion), never without an end.
final class BrokenInputTests: XCTestCase {
    private static let width = 90
    private static let height = 80

    typealias Decode = (VncReader, VncFramebuffer, Int, Int, Int, Int) throws -> Void

    // One rectangle for every decoder and every path through it: its bytes, and how it is decoded.
    struct Sample {
        var name: String
        var bytes: [UInt8]
        var x, y, width, height: Int
        var decode: Decode
    }

    func testEverySampleItselfIsDecoded() throws {
        for sample in Self.samples() {
            let reader = VncReader(bytes: sample.bytes)
            try sample.decode(reader, try VncFramebuffer(width: Self.width, height: Self.height), sample.x, sample.y, sample.width, sample.height)

            // And takes all of its bytes: the truncation test below relies on that.
            XCTAssertNil(try reader.tryReadByte(), sample.name)
        }
    }

    func testARectangleThatBreaksOffAnywhereEndsInAVncError() throws {
        for sample in Self.samples() {
            for length in 0..<sample.bytes.count {
                let reader = VncReader(bytes: Array(sample.bytes[0..<length]))
                let framebuffer = try VncFramebuffer(width: Self.width, height: Self.height)
                do {
                    try sample.decode(reader, framebuffer, sample.x, sample.y, sample.width, sample.height)
                    XCTFail("\(sample.name): decoded although only \(length) of \(sample.bytes.count) bytes were there.")
                } catch is VncError {
                } catch {
                    XCTFail("\(sample.name): \(error) instead of a VncError")
                }
            }
        }
    }

    func testARectangleWithBytesChangedIsDrawnOrEndsInAVncError() throws {
        for (number, sample) in Self.samples().enumerated() {
            var random = SeededRandom(number ^ 12345)
            let framebuffer = try VncFramebuffer(width: Self.width, height: Self.height)
            for _ in 0..<3000 {
                var bytes = sample.bytes
                for _ in 0..<random.next(1, 4) {
                    bytes[random.next(bytes.count)] = UInt8(random.next(256))
                }
                decodeOrRefuse(sample, bytes, framebuffer)
            }
        }
    }

    func testNoiseIsDrawnOrEndsInAVncError() throws {
        for (number, sample) in Self.samples().enumerated() {
            var random = SeededRandom(number ^ 54321)
            let framebuffer = try VncFramebuffer(width: Self.width, height: Self.height)
            for _ in 0..<3000 {
                // The first bytes of the sample (its control bytes, lengths, the head of its zlib stream) lead a decoder some way in before the
                // noise begins.
                let kept = random.next(min(sample.bytes.count, 24))
                var bytes = random.bytes(kept + random.next(3000))
                for index in 0..<kept { bytes[index] = sample.bytes[index] }
                decodeOrRefuse(sample, bytes, framebuffer)
            }
        }
    }

    // Nothing may reach outside the framebuffer, wherever in it a rectangle lies – also in its last row and column – and whatever is in the
    // rectangle.
    func testNoiseInRectanglesOfEveryShape() throws {
        var random = SeededRandom(2024)
        let samples = Self.samples()
        for _ in 0..<6000 {
            var sample = samples[random.next(samples.count)]
            let framebuffer = try VncFramebuffer(width: random.next(1, 200), height: random.next(1, 200))
            let width = random.next(0, framebuffer.width + 1)
            let height = random.next(0, framebuffer.height + 1)
            sample.x = random.next(0, framebuffer.width - width + 1)
            sample.y = random.next(0, framebuffer.height - height + 1)
            sample.width = width
            sample.height = height
            var bytes = random.bytes(random.next(4000))
            if random.next(2) == 0 {
                // Mostly zeros and small numbers get further into a decoder than noise does.
                for index in bytes.indices where bytes[index] % 5 != 0 { bytes[index] &= 3 }
            }
            decodeOrRefuse(sample, bytes, framebuffer)
        }
    }

    private func decodeOrRefuse(_ sample: Sample, _ bytes: [UInt8], _ framebuffer: VncFramebuffer) {
        do {
            try sample.decode(VncReader(bytes: bytes), framebuffer, sample.x, sample.y, sample.width, sample.height)
        } catch is VncError {
        } catch {
            XCTFail("\(sample.name): \(error) instead of a VncError – input \(hex(Array(bytes.prefix(200))))")
        }
    }

    static func samples() -> [Sample] {
        // The decoders with zlib streams get a new one for every call: each input starts a stream of its own.
        let zrle: Decode = { reader, target, x, y, width, height in try ZrleDecoder().decode(reader, target, x, y, width, height) }
        let tight: Decode = { reader, target, x, y, width, height in try TightDecoder().decode(reader, target, x, y, width, height) }
        let cursor: Decode = { reader, _, _, _, width, height in
            // The client refuses larger ones before it gets here.
            let cursorWidth = min(width, CursorDecoder.maxSize), cursorHeight = min(height, CursorDecoder.maxSize)
            var rgba = [UInt8](repeating: 0, count: cursorWidth * cursorHeight * 4)
            _ = try CursorDecoder.decode(reader, cursorWidth, cursorHeight, &rgba)
        }

        var samples: [Sample] = []
        let noise = Picture.noise(40, 30, seed: 70)

        let raw = Packet()
        SimpleDecoderTests.pixels(raw, noise)
        samples.append(Sample(name: "raw", bytes: raw.bytes, x: 7, y: 9, width: 40, height: 30, decode: RawDecoder.decode))

        samples.append(Sample(name: "copyrect", bytes: Packet().u16(3).u16(4).bytes, x: 7, y: 9, width: 40, height: 30, decode: CopyRectDecoder.decode))

        let rre = Packet().u32(3).pixel(0x808080)
            .pixel(0xFF0000).u16(0).u16(0).u16(4).u16(2)
            .pixel(0x0000FF).u16(2).u16(1).u16(5).u16(5)
            .pixel(0xFFFFFF).u16(39).u16(29).u16(1).u16(1)
        samples.append(Sample(name: "rre", bytes: rre.bytes, x: 7, y: 9, width: 40, height: 30, decode: RreDecoder.decode))

        // 40 x 30: three tiles in a row, two rows.
        let hextile = Packet().u8(1)
        SimpleDecoderTests.pixels(hextile, Picture.noise(16, 16, seed: 71))
        hextile.u8(2 | 4 | 8).pixel(0x808080).pixel(0xFF0000).u8(2).u8(0x00).u8(0xF0).u8(0x3F).u8(0x20)
        hextile.u8(8).u8(1).u8(0x11).u8(0x11)
        hextile.u8(8 | 16).u8(2).pixel(0x0000FF).u8(0x00).u8(0xE3).pixel(0xFFFFFF).u8(0xF1).u8(0x01)
        hextile.u8(2).pixel(0xFF8000)
        hextile.u8(1)
        SimpleDecoderTests.pixels(hextile, Picture.noise(8, 14, seed: 72))
        samples.append(Sample(name: "hextile", bytes: hextile.bytes, x: 7, y: 9, width: 40, height: 30, decode: HextileDecoder.decode))

        // 70 x 66: four tiles (64 and 6 wide, 64 and 2 high), plus one sample for each kind of tile alone.
        let tiles = Packet().u8(0)
        ZrleTests.cpixels(tiles, Picture.noise(64, 64, seed: 73))
        tiles.u8(128).cpixel(0x00FF00).u8(255).u8(128) // 6 x 64 = 384 pixels in one run
        tiles.u8(2).cpixel(0x808080).cpixel(0xFFFFFF).u8(0xFF).zeros(7).u8(0x0F).zeros(7)
        tiles.u8(128 + 3).cpixel(0xFF0000).cpixel(0x00FF00).cpixel(0x0000FF).u8(0).u8(128 + 1).u8(4).u8(128 + 2).u8(4).u8(2)
        samples.append(Sample(name: "zrle tiles", bytes: ZrleTests.rectangle(Packer(), tiles).bytes, x: 7, y: 9, width: 70, height: 66, decode: zrle))

        samples.append(Sample(name: "zrle solid", bytes: ZrleTests.rectangle(Packer(), Packet().u8(1).cpixel(0x123456)).bytes,
                              x: 7, y: 9, width: 40, height: 30, decode: zrle))

        let sixteen = Packet().u8(16)
        for colour in 0..<16 { sixteen.cpixel(colour * 0x101010) }
        for row in 0..<30 {
            for pair in 0..<20 { sixteen.u8((row + pair) & 0xFF) }
        }
        samples.append(Sample(name: "zrle sixteen colours", bytes: ZrleTests.rectangle(Packer(), sixteen).bytes, x: 7, y: 9, width: 40, height: 30, decode: zrle))

        samples.append(Sample(name: "tight fill", bytes: Packet().u8(0x80).tpixel(0x123456).bytes, x: 7, y: 9, width: 40, height: 30, decode: tight))

        let copy = Packet().u8(0x00)
        TightTests.compressed(copy, Packer(), TightTests.tpixels(noise))
        samples.append(Sample(name: "tight copy", bytes: copy.bytes, x: 7, y: 9, width: 40, height: 30, decode: tight))

        samples.append(Sample(name: "tight small", bytes: Packet().u8(0x00).bytes(TightTests.tpixels(Picture.noise(3, 1, seed: 74))).bytes,
                              x: 7, y: 9, width: 3, height: 1, decode: tight))

        let two = Packet().u8(0x50).u8(1).u8(1).tpixel(0x808080).tpixel(0xFF0000)
        var bitsRandom = SeededRandom(75)
        TightTests.compressed(two, Packer(), bitsRandom.bytes(5 * 30))
        samples.append(Sample(name: "tight two colours", bytes: two.bytes, x: 7, y: 9, width: 40, height: 30, decode: tight))

        let five = Packet().u8(0x60).u8(1).u8(4).tpixel(1).tpixel(2).tpixel(3).tpixel(4).tpixel(5)
        TightTests.compressed(five, Packer(), (0..<(40 * 30)).map { UInt8($0 % 5) })
        samples.append(Sample(name: "tight five colours", bytes: five.bytes, x: 7, y: 9, width: 40, height: 30, decode: tight))

        let gradient = Packet().u8(0x40).u8(2)
        TightTests.compressed(gradient, Packer(), TightTests.gradient(Picture.smooth(40, 30)))
        samples.append(Sample(name: "tight gradient", bytes: gradient.bytes, x: 7, y: 9, width: 40, height: 30, decode: tight))

        let plain = TightTests.tpixels(noise)
        samples.append(Sample(name: "tight without zlib", bytes: Packet().u8(0xA0).compactLength(plain.count).bytes(plain).bytes,
                              x: 7, y: 9, width: 40, height: 30, decode: tight))

        // 13 x 7: thirteen pixels a row, and two bytes of mask for each.
        let shape = Packet()
        SimpleDecoderTests.pixels(shape, Picture.noise(13, 7, seed: 76))
        for row in 0..<7 { shape.u8(0xF0 + row).u8(0x18) }
        samples.append(Sample(name: "cursor", bytes: shape.bytes, x: 0, y: 0, width: 13, height: 7, decode: cursor))

        return samples
    }
}

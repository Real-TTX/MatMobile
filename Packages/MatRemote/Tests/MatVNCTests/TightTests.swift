@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/TightTests.cs: Tight without JPEG. A rectangle starts with a control byte: the low four bits reset zlib streams,
// the high four say what follows. The bytes are written out by hand here; only the zlib comes from the library – as streams that go on from
// rectangle to rectangle, like a server's.
final class TightTests: XCTestCase {
    private let red = 0xFF0000, green = 0x00FF00, blue = 0x0000FF, white = 0xFFFFFF, grey = 0x808080

    private let fill = 0x80
    private let jpeg = 0x90
    private let explicitFilter = 0x40
    private let copyFilter = 0
    private let paletteFilter = 1
    private let gradientFilter = 2

    func testAFillIsOneColour() throws {
        let framebuffer = try VncFramebuffer(width: 30, height: 20)
        try TightDecoder().decode(Packet().u8(fill).tpixel(0x123456).reader(), framebuffer, 5, 6, 20, 10)

        let expected = Picture(30, 20)
        expected.fill(5, 6, 20, 10, 0x123456)
        expected.assertShown(by: framebuffer)
    }

    func testPixelsAsTheyAreAreCompressed() throws {
        let picture = Picture.noise(21, 9, seed: 20)
        let rectangle = Packet().u8(0x00)
        Self.compressed(rectangle, Packer(), Self.tpixels(picture))
        picture.assertShown(by: try decode(21, 9, rectangle))
    }

    func testFewerThanTwelveBytesAreNotCompressed() throws {
        for (width, height) in [(3, 1), (1, 3), (1, 1)] {
            let picture = Picture.noise(width, height, seed: 21)
            let rectangle = Packet().u8(0x00).bytes(Self.tpixels(picture)).u8(0x77)

            let framebuffer = try VncFramebuffer(width: width, height: height)
            let reader = rectangle.reader()
            try TightDecoder().decode(reader, framebuffer, 0, 0, width, height)
            XCTAssertEqual(try reader.readByte(), 0x77)
            picture.assertShown(by: framebuffer)
        }
    }

    func testTwelveBytesAreCompressed() throws {
        // 4 x 1 pixels are exactly twelve bytes: the first size that comes with a length and zlib.
        let picture = Picture.noise(4, 1, seed: 22)
        let rectangle = Packet().u8(0x00)
        Self.compressed(rectangle, Packer(), Self.tpixels(picture))
        picture.assertShown(by: try decode(4, 1, rectangle))
    }

    func testTheCopyFilterCanBeNamed() throws {
        let picture = Picture.noise(7, 5, seed: 23)
        let rectangle = Packet().u8(explicitFilter).u8(copyFilter)
        Self.compressed(rectangle, Packer(), Self.tpixels(picture))
        picture.assertShown(by: try decode(7, 5, rectangle))
    }

    func testAPaletteOfTwoTakesABitAPixel() throws {
        // 10 pixels a row: two bytes, the last six bits unused. Six rows are twelve bytes: compressed.
        let bits = Packet()
            .u8(0b1011_0001).u8(0b1000_0000)
            .u8(0b0000_0000).u8(0b0100_0000)
            .u8(0b1111_1111).u8(0b1100_0000)
            .zeros(6)
        let rectangle = Packet().u8(explicitFilter | 0x10).u8(paletteFilter).u8(1).tpixel(grey).tpixel(red)
        Self.compressed(rectangle, Packer(), bits.bytes)

        let expected = Picture(10, 6, grey)
        for x in [0, 2, 3, 7, 8] { expected[x, 0] = red }
        expected[9, 1] = red
        expected.fill(0, 2, 10, 1, red)
        expected.assertShown(by: try decode(10, 6, rectangle))
    }

    func testASmallPaletteOfTwoIsNotCompressed() throws {
        // 16 x 2 pixels: four bytes.
        let rectangle = Packet().u8(explicitFilter).u8(paletteFilter).u8(1).tpixel(blue).tpixel(white)
            .u8(0xF0).u8(0x0F).u8(0x00).u8(0x01)

        let expected = Picture(16, 2, blue)
        expected.fill(0, 0, 4, 1, white)
        expected.fill(12, 0, 4, 1, white)
        expected[15, 1] = white
        expected.assertShown(by: try decode(16, 2, rectangle))
    }

    func testALargerPaletteTakesAByteAPixel() throws {
        let colours = [red, green, blue, white, grey]
        let picture = Picture(9, 4)
        var indexes = [UInt8](repeating: 0, count: 9 * 4)
        for index in 0..<indexes.count {
            indexes[index] = UInt8((index * 7 + index / 5) % colours.count)
            picture[index % 9, index / 9] = colours[Int(indexes[index])]
        }

        let rectangle = Packet().u8(explicitFilter | 0x20).u8(paletteFilter).u8(colours.count - 1)
        for colour in colours { rectangle.tpixel(colour) }
        Self.compressed(rectangle, Packer(), indexes)
        picture.assertShown(by: try decode(9, 4, rectangle))
    }

    func testAPaletteOf256() throws {
        let picture = Picture(64, 8)
        var indexes = [UInt8](repeating: 0, count: 64 * 8)
        let rectangle = Packet().u8(explicitFilter).u8(paletteFilter).u8(255)
        for colour in 0..<256 { rectangle.tpixel((colour * 0x010203) & 0xFFFFFF) }
        for index in 0..<indexes.count {
            indexes[index] = UInt8(255 - index % 256)
            picture[index % 64, index / 64] = (Int(indexes[index]) * 0x010203) & 0xFFFFFF
        }

        Self.compressed(rectangle, Packer(), indexes)
        picture.assertShown(by: try decode(64, 8, rectangle))
    }

    func testTheGradientFilterSendsTheDifferenceToAPrediction() throws {
        // A single column: only the pixel above predicts; a single row: only the pixel to the left.
        for (width, height) in [(40, 25), (1, 30), (30, 1)] {
            let picture = Picture.smooth(width, height)
            let rectangle = Packet().u8(explicitFilter).u8(gradientFilter)
            Self.compressed(rectangle, Packer(), Self.gradient(picture))
            picture.assertShown(by: try decode(width, height, rectangle))
        }
    }

    func testTheGradientFilterWithPixelsThatJump() throws {
        // Noise makes the prediction leave the range of a byte in both directions, where it is cut off.
        let picture = Picture.noise(33, 17, seed: 24)
        let rectangle = Packet().u8(explicitFilter).u8(gradientFilter)
        Self.compressed(rectangle, Packer(), Self.gradient(picture))
        picture.assertShown(by: try decode(33, 17, rectangle))
    }

    func testASmallGradientIsNotCompressed() throws {
        let picture = Picture.noise(3, 1, seed: 25)
        let rectangle = Packet().u8(explicitFilter).u8(gradientFilter).bytes(Self.gradient(picture))
        picture.assertShown(by: try decode(3, 1, rectangle))
    }

    func testFourStreamsEachGoOnByThemselves() throws {
        let pictures = (0..<4).map { Picture.noise(20, 10, seed: 30 + $0) }
        let packers = (0..<4).map { _ in Packer() }
        let stream = Packet()

        // Three rounds through the four streams: a stream's second piece only unpacks with its first.
        for _ in 0..<3 {
            for id in 0..<4 {
                stream.u8(id << 4)
                Self.compressed(stream, packers[id], Self.tpixels(pictures[id]))
            }
        }

        stream.u8(0x77)
        let framebuffer = try VncFramebuffer(width: 80, height: 30)
        let decoder = TightDecoder()
        let reader = stream.reader()
        for round in 0..<3 {
            for id in 0..<4 {
                try decoder.decode(reader, framebuffer, id * 20, round * 10, 20, 10)
            }
        }

        XCTAssertEqual(try reader.readByte(), 0x77)
        let expected = Picture(80, 30)
        for round in 0..<3 {
            for id in 0..<4 { expected.draw(pictures[id], id * 20, round * 10) }
        }
        expected.assertShown(by: framebuffer)
    }

    func testAResetBitStartsAStreamAnew() throws {
        let first = Picture.noise(20, 10, seed: 40)
        let second = Picture.noise(20, 10, seed: 41)
        let old = Packer(), fresh = Packer()
        let stream = Packet()

        // Stream 2, twice; then the server starts it anew (bit 2 of the control byte) and goes on with it.
        stream.u8(0x20)
        Self.compressed(stream, old, Self.tpixels(first))
        stream.u8(0x20)
        Self.compressed(stream, old, Self.tpixels(second))
        stream.u8(0x20 | 0x04)
        Self.compressed(stream, fresh, Self.tpixels(second))
        stream.u8(0x20)
        Self.compressed(stream, fresh, Self.tpixels(first))

        // A reset can also come with a rectangle that does not use the stream at all.
        let third = Packer()
        stream.u8(fill | 0x04).tpixel(red)
        stream.u8(0x20)
        Self.compressed(stream, third, Self.tpixels(second))

        let framebuffer = try VncFramebuffer(width: 20, height: 60)
        let decoder = TightDecoder()
        let reader = stream.reader()
        for row in 0..<6 {
            try decoder.decode(reader, framebuffer, 0, row * 10, 20, 10)
        }

        let expected = Picture(20, 60)
        expected.draw(first, 0, 0)
        expected.draw(second, 0, 10)
        expected.draw(second, 0, 20)
        expected.draw(first, 0, 30)
        expected.fill(0, 40, 20, 10, red)
        expected.draw(second, 0, 50)
        expected.assertShown(by: framebuffer)
    }

    func testWithoutTheResetBitANewStreamCannotBeRead() throws {
        // The counterpart of the test above: the server starts its stream anew and does not say so.
        let picture = Picture.noise(20, 10, seed: 42)
        let stream = Packet().u8(0x20)
        Self.compressed(stream, Packer(), Self.tpixels(picture))
        stream.u8(0x20)
        Self.compressed(stream, Packer(), Self.tpixels(picture))

        let framebuffer = try VncFramebuffer(width: 20, height: 20)
        let decoder = TightDecoder()
        let reader = stream.reader()
        try decoder.decode(reader, framebuffer, 0, 0, 20, 10)
        XCTAssertThrowsError(try decoder.decode(reader, framebuffer, 0, 10, 20, 10)) { XCTAssertTrue($0 is VncError) }
    }

    func testTheLengthTakesOneToThreeBytes() throws {
        // 60 bytes of noise: a length in one byte; 1800 bytes: two; 21000 bytes: three.
        for (width, height, lengthBytes) in [(5, 4, 1), (30, 20, 2), (100, 70, 3)] {
            let picture = Picture.noise(width, height, seed: 43)
            let packed = Packer(level: Packer.noCompression).pack(Self.tpixels(picture))
            XCTAssertEqual(Packet().compactLength(packed.count).length, lengthBytes)

            let rectangle = Packet().u8(0x00).compactLength(packed.count).bytes(packed)
            picture.assertShown(by: try decode(width, height, rectangle))
        }
    }

    func testTheLengthAsTheSpecificationWritesIt() {
        // 10000 is 0x90 0x4E in the specification's own example.
        XCTAssertEqual(Packet().compactLength(10000).bytes, [0x90, 0x4E])
    }

    func testAServerToldNotToCompressSendsTheDataAsItIs() throws {
        // Control 0xA0: as 0x00, but without zlib – the length is that of the data itself.
        let picture = Picture.noise(21, 9, seed: 44)
        let data = Self.tpixels(picture)
        picture.assertShown(by: try decode(21, 9, Packet().u8(0xA0).compactLength(data.count).bytes(data)))

        // Control 0xE0: the same with a filter.
        picture.assertShown(by: try decode(21, 9, Packet().u8(0xE0).u8(gradientFilter).compactLength(data.count).bytes(Self.gradient(picture))))

        // And a rectangle of less than twelve bytes has no length at all.
        let small = Picture.noise(2, 1, seed: 45)
        small.assertShown(by: try decode(2, 1, Packet().u8(0xA0).bytes(Self.tpixels(small))))
    }

    func testAWideRectangleIsReadRowByRow() throws {
        // 3000 pixels a row are 9000 bytes: several rows do not fit into what the decoder unpacks at once.
        let picture = Picture.noise(3000, 12, seed: 46)
        let rectangle = Packet().u8(0x00)
        Self.compressed(rectangle, Packer(), Self.tpixels(picture))
        picture.assertShown(by: try decode(3000, 12, rectangle))
    }

    func testJpegIsRefusedBecauseItWasNotAskedFor() {
        XCTAssertThrowsError(try decode(8, 8, Packet().u8(jpeg).compactLength(4).zeros(4))) {
            XCTAssertTrue(($0 as? VncError)?.message.contains("JPEG") == true)
        }
    }

    func testAControlByteThatMeansNothingIsRefused() {
        for control in [0xB0, 0xC0, 0xD0, 0xF0] {
            XCTAssertThrowsError(try decode(8, 8, Packet().u8(control).zeros(300))) { XCTAssertTrue($0 is VncError) }
        }
    }

    func testAFilterThatDoesNotExistIsRefused() {
        XCTAssertThrowsError(try decode(8, 8, Packet().u8(explicitFilter).u8(3).zeros(300))) { XCTAssertTrue($0 is VncError) }
    }

    func testAnIndexBeyondThePaletteIsRefused() {
        let rectangle = Packet().u8(explicitFilter).u8(paletteFilter).u8(2).tpixel(red).tpixel(green).tpixel(blue)
        var indexes = [UInt8](repeating: 0, count: 16)
        indexes[9] = 3
        Self.compressed(rectangle, Packer(), indexes)
        XCTAssertThrowsError(try decode(4, 4, rectangle)) { XCTAssertTrue($0 is VncError) }
    }

    func testLessDataThanTheRectangleNeedsIsRefused() {
        let picture = Picture.noise(10, 6, seed: 47)
        let rectangle = Packet().u8(0x00)
        Self.compressed(rectangle, Packer(), Self.tpixels(picture))

        // The stream is complete; the picture in it is two rows short.
        XCTAssertThrowsError(try decode(10, 8, rectangle)) { XCTAssertTrue($0 is VncError) }
    }

    func testALengthThatIsNotThatOfTheDataIsRefusedWhereNothingIsCompressed() {
        let data = Self.tpixels(Picture.noise(21, 9, seed: 48))
        XCTAssertThrowsError(try decode(21, 9, Packet().u8(0xA0).compactLength(data.count - 1).bytes(data))) { XCTAssertTrue($0 is VncError) }
    }

    private func decode(_ width: Int, _ height: Int, _ rectangle: Packet) throws -> VncFramebuffer {
        let framebuffer = try VncFramebuffer(width: width, height: height)
        try TightDecoder().decode(rectangle.reader(), framebuffer, 0, 0, width, height)
        return framebuffer
    }

    static func compressed(_ packet: Packet, _ packer: Packer, _ data: [UInt8]) {
        let packed = packer.pack(data)
        packet.compactLength(packed.count).bytes(packed)
    }

    static func tpixels(_ picture: Picture) -> [UInt8] {
        let packet = Packet()
        for y in 0..<picture.height {
            for x in 0..<picture.width { packet.tpixel(picture[x, y]) }
        }
        return packet.bytes
    }

    // The gradient filter as a server applies it: for red, green and blue of every pixel, the difference between what it is and what its
    // neighbours predict – left plus above minus above-left, cut off at 0 and 255, with nothing (zero) outside the rectangle.
    static func gradient(_ picture: Picture) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: picture.width * picture.height * 3)
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                for colour in 0..<3 {
                    let shift = 16 - colour * 8
                    let left = x > 0 ? (picture[x - 1, y] >> shift) & 0xFF : 0
                    let above = y > 0 ? (picture[x, y - 1] >> shift) & 0xFF : 0
                    let aboveLeft = x > 0 && y > 0 ? (picture[x - 1, y - 1] >> shift) & 0xFF : 0
                    let predicted = min(max(left + above - aboveLeft, 0), 255)
                    data[(y * picture.width + x) * 3 + colour] = UInt8(truncatingIfNeeded: ((picture[x, y] >> shift) & 0xFF) - predicted)
                }
            }
        }
        return data
    }
}

@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/SimpleDecoderTests.cs: Raw, CopyRect, RRE and Hextile – the encodings without compression. Every rectangle is
// written out byte by byte here, as the specification describes it, and the framebuffer afterwards compared with the picture it should show.
final class SimpleDecoderTests: XCTestCase {
    static let red = 0xFF0000, green = 0x00FF00, blue = 0x0000FF, white = 0xFFFFFF, grey = 0x808080, orange = 0xFF8000
    private let red = SimpleDecoderTests.red, green = SimpleDecoderTests.green, blue = SimpleDecoderTests.blue
    private let white = SimpleDecoderTests.white, grey = SimpleDecoderTests.grey, orange = SimpleDecoderTests.orange

    func testRawPutsThePixelsWhereTheyBelongAndMakesThemOpaque() throws {
        let framebuffer = try VncFramebuffer(width: 5, height: 4)
        let packet = Packet().pixel(red).pixel(green, filler: 0).pixel(blue, filler: 0xFF).pixel(white).pixel(grey).pixel(orange)
        try RawDecoder.decode(packet.reader(), framebuffer, 1, 1, 3, 2)

        let expected = Picture(5, 4)
        expected[1, 1] = red
        expected[2, 1] = green
        expected[3, 1] = blue
        expected[1, 2] = white
        expected[2, 2] = grey
        expected[3, 2] = orange
        expected.assertShown(by: framebuffer)
    }

    func testRawTakesRowsThatSpanTheDesktopInOnePiece() throws {
        let picture = Picture.noise(37, 9, seed: 1)
        let framebuffer = try VncFramebuffer(width: 37, height: 11)
        let packet = Packet()
        Self.pixels(packet, picture)
        try RawDecoder.decode(packet.reader(), framebuffer, 0, 2, 37, 9)

        let expected = Picture(37, 11)
        expected.draw(picture, 0, 2)
        expected.assertShown(by: framebuffer)
    }

    func testRawReadsAPictureLargerThanTheReadersBuffer() throws {
        // 300 x 200 pixels are 240000 bytes – several times what the reader holds at once.
        let picture = Picture.noise(300, 200, seed: 2)
        let packet = Packet()
        Self.pixels(packet, picture)

        let whole = try VncFramebuffer(width: 300, height: 200)
        try RawDecoder.decode(packet.reader(), whole, 0, 0, 300, 200)
        picture.assertShown(by: whole)

        let part = try VncFramebuffer(width: 310, height: 205)
        try RawDecoder.decode(packet.reader(), part, 10, 5, 300, 200)
        let expected = Picture(310, 205)
        expected.draw(picture, 10, 5)
        expected.assertShown(by: part)
    }

    func testCopyRectMovesAPartOfThePicture() throws {
        let cases = [
            (2, 1, 5, 4), // down and to the right: source and destination overlap
            (5, 4, 2, 1), // up and to the left
            (2, 3, 4, 3), // within the same rows
            (4, 3, 2, 3),
            (0, 0, 10, 6), // no overlap at all
        ]
        for (sourceX, sourceY, x, y) in cases {
            let width = 8, height = 6
            let before = Picture.noise(20, 14, seed: 3)
            let framebuffer = try show(before)

            try CopyRectDecoder.decode(Packet().u16(sourceX).u16(sourceY).reader(), framebuffer, x, y, width, height)

            let expected = Picture(20, 14)
            expected.draw(before, 0, 0)
            for row in 0..<height {
                for column in 0..<width {
                    expected[x + column, y + row] = before[sourceX + column, sourceY + row]
                }
            }
            expected.assertShown(by: framebuffer)
        }
    }

    func testCopyRectFromOutsideTheDesktopIsRefused() throws {
        for (sourceX, sourceY) in [(13, 0), (0, 9), (65535, 65535)] {
            let framebuffer = try VncFramebuffer(width: 20, height: 14)
            XCTAssertThrowsError(try CopyRectDecoder.decode(Packet().u16(sourceX).u16(sourceY).reader(), framebuffer, 0, 0, 8, 6)) {
                XCTAssertTrue($0 is VncError)
            }
        }
    }

    func testRreDrawsRectanglesOnABackground() throws {
        let framebuffer = try VncFramebuffer(width: 12, height: 10)
        let packet = Packet()
            .u32(3).pixel(grey)
            .pixel(red).u16(0).u16(0).u16(4).u16(2)
            .pixel(blue).u16(2).u16(1).u16(5).u16(5) // over a part of the red one
            .pixel(white).u16(9).u16(7).u16(1).u16(1) // the last pixel of the rectangle
        try RreDecoder.decode(packet.reader(), framebuffer, 1, 1, 10, 8)

        let expected = Picture(12, 10)
        expected.fill(1, 1, 10, 8, grey)
        expected.fill(1, 1, 4, 2, red)
        expected.fill(3, 2, 5, 5, blue)
        expected[10, 8] = white
        expected.assertShown(by: framebuffer)
    }

    func testRreWithMoreRectanglesThanFitIntoOneRead() throws {
        // 3000 one-pixel rectangles: the decoder takes them in batches.
        let picture = Picture.noise(60, 50, seed: 4)
        let packet = Packet().u32(3000).pixel(0)
        for index in 0..<3000 {
            packet.pixel(picture[index % 60, index / 60]).u16(index % 60).u16(index / 60).u16(1).u16(1)
        }

        let framebuffer = try VncFramebuffer(width: 60, height: 50)
        try RreDecoder.decode(packet.reader(), framebuffer, 0, 0, 60, 50)
        picture.assertShown(by: framebuffer)
    }

    func testRreWithARectangleOutsideItsOwnIsRefused() throws {
        for (x, y, width, height) in [(7, 0, 4, 1), (0, 7, 1, 2), (0, 0, 65535, 1)] {
            let framebuffer = try VncFramebuffer(width: 12, height: 10)
            let packet = Packet().u32(1).pixel(grey).pixel(red).u16(x).u16(y).u16(width).u16(height)
            XCTAssertThrowsError(try RreDecoder.decode(packet.reader(), framebuffer, 1, 1, 10, 8)) { XCTAssertTrue($0 is VncError) }
        }
    }

    // 40 x 20 pixels are three tiles in a row (16, 16 and 8 wide) and two rows of them (16 and 4 high).
    func testHextileWithEachKindOfTile() throws {
        let rawTile = Picture.noise(16, 16, seed: 5)
        let smallRaw = Picture.noise(8, 4, seed: 6)
        let packet = Packet()

        // Tile 1: raw.
        packet.u8(1)
        Self.pixels(packet, rawTile)

        // Tile 2: a background, a foreground and two rectangles in the foreground colour.
        packet.u8(2 | 4 | 8).pixel(grey).pixel(red).u8(2)
            .u8(0x00).u8(0xF0) // at 0, 0: 16 wide, 1 high
            .u8(0x3F).u8(0x20) // at 3, 15: 3 wide, 1 high

        // Tile 3 (8 wide): nothing named – background and foreground are still those of tile 2.
        packet.u8(8).u8(1).u8(0x11).u8(0x11) // at 1, 1: 2 wide, 2 high

        // Tile 4 (4 high): still that background, rectangles with a colour each.
        packet.u8(8 | 16).u8(2)
            .pixel(blue).u8(0x00).u8(0xE3) // at 0, 0: 15 wide, 4 high
            .pixel(white).u8(0xF1).u8(0x01) // at 15, 1: 1 wide, 2 high

        // Tile 5: only a new background.
        packet.u8(2).pixel(orange)

        // Tile 6 (8 x 4): raw again.
        packet.u8(1)
        Self.pixels(packet, smallRaw)

        let framebuffer = try VncFramebuffer(width: 44, height: 23)
        try HextileDecoder.decode(packet.reader(), framebuffer, 2, 3, 40, 20)

        let expected = Picture(44, 23)
        expected.draw(rawTile, 2, 3)
        expected.fill(18, 3, 16, 16, grey)
        expected.fill(18, 3, 16, 1, red)
        expected.fill(21, 18, 3, 1, red)
        expected.fill(34, 3, 8, 16, grey)
        expected.fill(35, 4, 2, 2, red)
        expected.fill(2, 19, 16, 4, grey)
        expected.fill(2, 19, 15, 4, blue)
        expected.fill(17, 20, 1, 2, white)
        expected.fill(18, 19, 16, 4, orange)
        expected.draw(smallRaw, 34, 19)
        expected.assertShown(by: framebuffer)
    }

    func testHextileWithARectangleOutsideItsTileIsRefused() throws {
        // At 15, 0 and 2 wide: one pixel too far to the right; at 0, 15 and 2 high: one pixel too far down.
        for (position, size) in [(0xF0, 0x10), (0x0F, 0x01)] {
            let framebuffer = try VncFramebuffer(width: 16, height: 16)
            let packet = Packet().u8(2 | 4 | 8).pixel(grey).pixel(red).u8(1).u8(position).u8(size)
            XCTAssertThrowsError(try HextileDecoder.decode(packet.reader(), framebuffer, 0, 0, 16, 16)) { XCTAssertTrue($0 is VncError) }
        }
    }

    func testHextileInATileSmallerThanSixteenKeepsToTheTile() throws {
        // The tile is 5 x 3: a rectangle that would be fine in a full tile is outside of this one.
        let framebuffer = try VncFramebuffer(width: 5, height: 3)
        let packet = Packet().u8(2 | 4 | 8).pixel(grey).pixel(red).u8(1).u8(0x40).u8(0x10)
        XCTAssertThrowsError(try HextileDecoder.decode(packet.reader(), framebuffer, 0, 0, 5, 3)) { XCTAssertTrue($0 is VncError) }
    }

    func testRectanglesWithoutPixelsTakeNothingButTheirHeaders() throws {
        let framebuffer = try VncFramebuffer(width: 10, height: 10)
        let raw = Packet().u8(0x77).reader()
        try RawDecoder.decode(raw, framebuffer, 5, 5, 0, 3)
        try HextileDecoder.decode(raw, framebuffer, 5, 5, 3, 0)
        XCTAssertEqual(try raw.readByte(), 0x77)

        let rre = Packet().u32(0).pixel(red).u8(0x77).reader()
        try RreDecoder.decode(rre, framebuffer, 10, 10, 0, 0)
        XCTAssertEqual(try rre.readByte(), 0x77)
        Picture(10, 10).assertShown(by: framebuffer)
    }

    static func pixels(_ packet: Packet, _ picture: Picture) {
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                packet.pixel(picture[x, y])
            }
        }
    }

    // A framebuffer that shows the picture – put there the plain way, not through a decoder.
    private func show(_ picture: Picture) throws -> VncFramebuffer {
        let framebuffer = try VncFramebuffer(width: picture.width, height: picture.height)
        let bytes = picture.bgrx()
        UnsafeMutableRawBufferPointer(framebuffer.pixels).copyBytes(from: bytes)
        return framebuffer
    }
}

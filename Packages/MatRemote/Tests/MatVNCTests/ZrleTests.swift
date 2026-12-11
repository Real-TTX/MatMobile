@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/ZrleTests.cs: ZRLE – tiles of 64 x 64 inside one zlib stream. The tiles are written out by hand here; only the
// zlib around them comes from the library – as one stream that goes on from rectangle to rectangle, like a server's.
final class ZrleTests: XCTestCase {
    private let red = 0xFF0000, green = 0x00FF00, blue = 0x0000FF, white = 0xFFFFFF, grey = 0x808080

    func testARawTile() throws {
        let picture = Picture.noise(10, 6, seed: 10)
        let tile = Packet().u8(0)
        Self.cpixels(tile, picture)
        picture.assertShown(by: try decode(10, 6, tile))
    }

    func testATileOfOneColour() throws {
        Picture(64, 64, blue).assertShown(by: try decode(64, 64, Packet().u8(1).cpixel(blue)))
    }

    func testAPaletteOfTwoTakesABitAPixel() throws {
        // 10 pixels a row: two bytes, the last six bits unused.
        let tile = Packet().u8(2).cpixel(grey).cpixel(red)
            .u8(0b1011_0001).u8(0b1000_0000)
            .u8(0b0000_0000).u8(0b0100_0000)
            .u8(0b1111_1111).u8(0b1100_0000)

        let expected = Picture(10, 3, grey)
        for x in [0, 2, 3, 7, 8] { expected[x, 0] = red }
        expected[9, 1] = red
        expected.fill(0, 2, 10, 1, red)
        expected.assertShown(by: try decode(10, 3, tile))
    }

    func testAPaletteOfThreeOrFourTakesTwoBitsAPixel() throws {
        // 5 pixels a row: 0 1 2 3 1, then 3 3 0 0 2.
        let four = Packet().u8(4).cpixel(grey).cpixel(red).cpixel(green).cpixel(blue)
            .u8(0b00_01_10_11).u8(0b01_000000)
            .u8(0b11_11_00_00).u8(0b10_000000)
        var expected = Picture(5, 2)
        row(expected, 0, grey, red, green, blue, red)
        row(expected, 1, blue, blue, grey, grey, green)
        expected.assertShown(by: try decode(5, 2, four))

        let three = Packet().u8(3).cpixel(grey).cpixel(red).cpixel(green).u8(0b00_01_10_00).u8(0b01_000000)
        expected = Picture(5, 1)
        row(expected, 0, grey, red, green, grey, red)
        expected.assertShown(by: try decode(5, 1, three))
    }

    func testAPaletteOfUpToSixteenTakesFourBitsAPixel() throws {
        let colours = (0..<16).map { $0 * 0x101010 + 5 }
        let tile = Packet().u8(16)
        for colour in colours { tile.cpixel(colour) }

        // 3 pixels a row: 10 5 15, then 0 1 2.
        tile.u8(0xA5).u8(0xF0).u8(0x01).u8(0x20)
        var expected = Picture(3, 2)
        row(expected, 0, colours[10], colours[5], colours[15])
        row(expected, 1, colours[0], colours[1], colours[2])
        expected.assertShown(by: try decode(3, 2, tile))

        // Five colours are the fewest that need four bits.
        let five = Packet().u8(5).cpixel(colours[0]).cpixel(colours[1]).cpixel(colours[2]).cpixel(colours[3]).cpixel(colours[4]).u8(0x43).u8(0x20)
        expected = Picture(3, 1)
        row(expected, 0, colours[4], colours[3], colours[2])
        expected.assertShown(by: try decode(3, 1, five))
    }

    func testRunsOfAColourGoOnIntoTheNextRow() throws {
        // 20 x 30 = 600 pixels: 300 red (255 + 44 + 1), 1 green, 256 blue (255 + 0 + 1), 43 white.
        let tile = Packet().u8(128)
            .cpixel(red).u8(255).u8(44)
            .cpixel(green).u8(0)
            .cpixel(blue).u8(255).u8(0)
            .cpixel(white).u8(42)

        let expected = Picture(20, 30)
        run(expected, 0, 300, red)
        run(expected, 300, 1, green)
        run(expected, 301, 256, blue)
        run(expected, 557, 43, white)
        expected.assertShown(by: try decode(20, 30, tile))
    }

    func testRunsOfAPaletteColour() throws {
        // 20 x 30 = 600 pixels: one of colour 0, five of colour 1, 260 of colour 2, one of colour 2, 333 of colour 0.
        let tile = Packet().u8(128 + 3).cpixel(red).cpixel(green).cpixel(blue)
            .u8(0)
            .u8(128 + 1).u8(4)
            .u8(128 + 2).u8(255).u8(4)
            .u8(2)
            .u8(128 + 0).u8(255).u8(77)

        let expected = Picture(20, 30)
        run(expected, 0, 1, red)
        run(expected, 1, 5, green)
        run(expected, 6, 261, blue)
        run(expected, 267, 333, red)
        expected.assertShown(by: try decode(20, 30, tile))
    }

    func testTheLargestPaletteWithRunsHas127Colours() throws {
        let tile = Packet().u8(255)
        for index in 0..<127 { tile.cpixel(index * 2) }
        tile.u8(126).u8(128 + 126).u8(1).u8(0)
        let expected = Picture(4, 1)
        row(expected, 0, 252, 252, 252, 0)
        expected.assertShown(by: try decode(4, 1, tile))
    }

    // 130 x 70 pixels: three tiles in a row (64, 64, 2 wide), two rows of them (64 and 6 high).
    func testTilesGoFromLeftToRightAndFromTopToBottom() throws {
        let first = Picture.noise(64, 64, seed: 11)
        let last = Picture.noise(2, 6, seed: 12)
        let tiles = Packet().u8(0)
        Self.cpixels(tiles, first)
        tiles.u8(1).cpixel(red)
        tiles.u8(128).cpixel(green).u8(127) // 2 x 64 = 128 pixels in one run
        tiles.u8(2).cpixel(grey).cpixel(white)
        for _ in 0..<6 {
            tiles.u8(0xFF).zeros(7) // 64 pixels a row: the first eight white
        }
        tiles.u8(1).cpixel(blue)
        tiles.u8(0)
        Self.cpixels(tiles, last)

        let expected = Picture(134, 75)
        expected.draw(first, 3, 4)
        expected.fill(67, 4, 64, 64, red)
        expected.fill(131, 4, 2, 64, green)
        expected.fill(3, 68, 64, 6, grey)
        expected.fill(3, 68, 8, 6, white)
        expected.fill(67, 68, 64, 6, blue)
        expected.draw(last, 131, 68)

        let framebuffer = try VncFramebuffer(width: 134, height: 75)
        try ZrleDecoder().decode(Self.rectangle(Packer(), tiles).reader(), framebuffer, 3, 4, 130, 70)
        expected.assertShown(by: framebuffer)
    }

    func testTheZlibStreamGoesOnFromRectangleToRectangle() throws {
        let picture = Picture.noise(40, 30, seed: 13)
        let tile = Packet().u8(0)
        Self.cpixels(tile, picture)

        let framebuffer = try VncFramebuffer(width: 90, height: 30)
        let decoder = ZrleDecoder()
        let packer = Packer()
        let stream = Packet()
            .bytes(Self.rectangle(packer, tile))
            .bytes(Self.rectangle(packer, Packet().u8(1).cpixel(red)))
            .bytes(Self.rectangle(packer, tile)) // the same bytes again: packed as "what was there before"
            .u8(0x77)
        let reader = stream.reader()
        try decoder.decode(reader, framebuffer, 0, 0, 40, 30)
        try decoder.decode(reader, framebuffer, 40, 0, 10, 30)
        try decoder.decode(reader, framebuffer, 50, 0, 40, 30)

        // Each rectangle took exactly its own bytes.
        XCTAssertEqual(try reader.readByte(), 0x77)
        let expected = Picture(90, 30)
        expected.draw(picture, 0, 0)
        expected.fill(40, 0, 10, 30, red)
        expected.draw(picture, 50, 0)
        expected.assertShown(by: framebuffer)
    }

    func testARectangleWithoutPixelsStillTakesItsPieceOfTheStream() throws {
        let framebuffer = try VncFramebuffer(width: 8, height: 8)
        let decoder = ZrleDecoder()
        let packer = Packer()
        let stream = Packet()
            .bytes(Self.rectangle(packer, Packet().u8(1).cpixel(red)))
            .bytes(Self.rectangle(packer, Packet())) // a flush and nothing else
            .bytes(Self.rectangle(packer, Packet().u8(1).cpixel(blue)))
            .u8(0x77)
        let reader = stream.reader()
        try decoder.decode(reader, framebuffer, 0, 0, 4, 4)
        try decoder.decode(reader, framebuffer, 4, 4, 0, 0)
        try decoder.decode(reader, framebuffer, 4, 4, 4, 4)
        XCTAssertEqual(try reader.readByte(), 0x77)

        let expected = Picture(8, 8)
        expected.fill(0, 0, 4, 4, red)
        expected.fill(4, 4, 4, 4, blue)
        expected.assertShown(by: framebuffer)
    }

    func testAKindOfTileThatDoesNotExistIsRefused() {
        for kind in [17, 127, 129] {
            XCTAssertThrowsError(try decode(4, 4, Packet().u8(kind).zeros(400))) { XCTAssertTrue($0 is VncError) }
        }
    }

    func testAnIndexBeyondThePaletteIsRefused() {
        // Three colours take two bits, which can also say "3".
        let packed = Packet().u8(3).cpixel(grey).cpixel(red).cpixel(green).u8(0b00_01_10_11)
        XCTAssertThrowsError(try decode(4, 1, packed)) { XCTAssertTrue($0 is VncError) }

        let runs = Packet().u8(128 + 3).cpixel(grey).cpixel(red).cpixel(green).u8(0).u8(3).u8(0).u8(0)
        XCTAssertThrowsError(try decode(4, 1, runs)) { XCTAssertTrue($0 is VncError) }

        let longRun = Packet().u8(128 + 3).cpixel(grey).cpixel(red).cpixel(green).u8(128 + 5).u8(3)
        XCTAssertThrowsError(try decode(4, 1, longRun)) { XCTAssertTrue($0 is VncError) }
    }

    func testARunLongerThanItsTileIsRefused() {
        XCTAssertThrowsError(try decode(4, 4, Packet().u8(128).cpixel(red).u8(16))) { XCTAssertTrue($0 is VncError) }
        XCTAssertThrowsError(try decode(4, 4, Packet().u8(128).cpixel(red).u8(14).cpixel(blue).u8(1))) { XCTAssertTrue($0 is VncError) }

        // A length that never ends: 255 for ever.
        let endless = Packet().u8(128).cpixel(red).bytes([UInt8](repeating: 255, count: 100_000))
        XCTAssertThrowsError(try decode(64, 64, endless)) { XCTAssertTrue($0 is VncError) }
    }

    func testLessDataThanTheTilesNeedIsRefused() {
        let picture = Picture.noise(10, 6, seed: 14)
        let tile = Packet().u8(0)
        Self.cpixels(tile, picture)

        // The stream is complete; the picture in it is two rows short.
        XCTAssertThrowsError(try decode(10, 8, tile)) { XCTAssertTrue($0 is VncError) }
    }

    private func decode(_ width: Int, _ height: Int, _ tiles: Packet) throws -> VncFramebuffer {
        let framebuffer = try VncFramebuffer(width: width, height: height)
        try ZrleDecoder().decode(Self.rectangle(Packer(), tiles).reader(), framebuffer, 0, 0, width, height)
        return framebuffer
    }

    /// What follows the rectangle's header: the length of the compressed piece, and the piece.
    static func rectangle(_ packer: Packer, _ tiles: Packet) -> Packet {
        let packed = packer.pack(tiles.bytes)
        return Packet().u32(UInt32(packed.count)).bytes(packed)
    }

    static func cpixels(_ packet: Packet, _ picture: Picture) {
        for y in 0..<picture.height {
            for x in 0..<picture.width { packet.cpixel(picture[x, y]) }
        }
    }

    private func row(_ picture: Picture, _ y: Int, _ colours: Int...) {
        for (x, colour) in colours.enumerated() { picture[x, y] = colour }
    }

    // Pixels counted along the rows, as a run goes.
    private func run(_ picture: Picture, _ start: Int, _ length: Int, _ colour: Int) {
        for index in start..<(start + length) { picture[index % picture.width, index / picture.width] = colour }
    }
}

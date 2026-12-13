import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/BitmapSpecificationTests.cs.
//
// Cases worked out by hand from the specifications: the rules a differential test only meets by chance, the examples the
// documents give, and what a decoder has to refuse (FreeRDP's vectors are all well-formed).
final class BitmapSpecificationTests: XCTestCase {
    // Framebuffer pixels as the decoder writes them, read as 0xXXRRGGBB. A pixel that was never written is 0.
    private let black: UInt32 = 0xFF00_0000
    private let white: UInt32 = 0xFFFF_FFFF
    private let red: UInt32 = 0xFFFF_0000
    private let green: UInt32 = 0xFF00_FF00
    private let blue: UInt32 = 0xFF00_00FF
    private let magenta: UInt32 = 0xFFFF_00FF
    private let cyan: UInt32 = 0xFF00_FFFF
    private let unwritten: UInt32 = 0

    // ---- Interleaved RLE (MS-RDPBCGR 2.2.9.1.1.3.1.2.4 and 3.1.9) -------------------------------------------------------

    // "When encountering back-to-back background runs, the decompressor MUST write a one-pixel foreground run to the
    // destination buffer before processing the second background run [...] This one-pixel foreground run is counted in the
    // length of the run."
    func testTwoBackgroundRunsInARowHaveAForegroundPixelBetweenThem() {
        // 8 x 2. First scan line: 3 background, 2 background, 3 red. Second: 4 background, 4 background.
        let (ok, pixels) = rle(24, 8, 2, [0x03, 0x02, 0x63, 0x00, 0x00, 0xFF, 0x04, 0x04])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [
            // The second scan line: the picture above, with above XOR white where the two runs meet.
            black, black, black, white, white, red, red, red,

            // The first scan line has nothing above it: background is black, the pixel between is white.
            black, black, black, white, black, red, red, red,
        ])
    }

    // "(if the first run is on the first scanline, and the second run is on the second scanline, then a one-pixel
    // foreground run MUST NOT be written to the destination buffer)"
    func testABackgroundRunThatBeginsTheSecondLineHasNoForegroundPixel() {
        let (ok, pixels) = rle(24, 4, 2, [0x04, 0x04])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [black, black, black, black, black, black, black, black])
    }

    // The specification's decoder decides once per order whether it is on the first scan line. A run that begins there and
    // ends on the second line is first-line all the way: no look at the line above.
    func testAnOrderThatBeginsOnTheFirstLineKeepsItsRulesOnTheSecond() {
        // 4 x 2: two red, then a foreground run of six that takes the rest of the first line and the second.
        var (ok, pixels) = rle(24, 4, 2, [0x62, 0x00, 0x00, 0xFF, 0x26])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, white, white, white, red, red, white, white])

        // The same with a background run: black all the way, not a copy of the line above.
        (ok, pixels) = rle(24, 4, 2, [0x62, 0x00, 0x00, 0xFF, 0x06])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [black, black, black, black, red, red, black, black])

        // And with a foreground/background image of six pixels, mask 0b101101.
        (ok, pixels) = rle(24, 4, 2, [0x62, 0x00, 0x00, 0xFF, 0x40, 0x05, 0x2D])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, white, black, white, red, red, white, black])
    }

    func testAForegroundRunIsTheLineAboveXorTheForegroundColour() {
        // 2 x 2 at 16 bits: the pixels 0x1234 and 0xFFFF, then a run of two with the colour set to 0x00FF.
        var (ok, pixels) = rle(16, 2, 2, [0x82, 0x34, 0x12, 0xFF, 0xFF, 0xC2, 0xFF, 0x00])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [rgb565(0x1234 ^ 0x00FF), rgb565(0xFFFF ^ 0x00FF), rgb565(0x1234), rgb565(0xFFFF)])

        // The colour stays set for the orders that follow: a third line with a plain foreground run.
        (ok, pixels) = rle(16, 2, 3, [0x82, 0x34, 0x12, 0xFF, 0xFF, 0xC2, 0xFF, 0x00, 0x22])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [rgb565(0x1234), rgb565(0xFFFF), rgb565(0x1234 ^ 0x00FF), rgb565(0xFFFF ^ 0x00FF), rgb565(0x1234), rgb565(0xFFFF)])
    }

    // "The run length encodes the number of pixel-pairs in the run (not pixels)."
    func testADitheredRunCountsPairsAndCrossesTheEndOfALine() {
        let (ok, pixels) = rle(24, 3, 2, [0xE3, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [blue, red, blue, red, blue, red])
    }

    // "The individual bitmasks MUST each be processed from the low-order bit to the high-order bit."
    func testAForegroundBackgroundImageTakesItsBitsLowestFirst() {
        // 8 x 2. First line: mask 0xB1 with white. Second line: the colour set to green, mask 0x0F.
        let (ok, pixels) = rle(24, 8, 2, [0x41, 0xB1, 0xD1, 0x00, 0xFF, 0x00, 0x0F])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [
            magenta, green, green, green, white, white, black, white,
            white, black, black, black, white, white, black, white,
        ])
    }

    func testTheSpecialOrdersAreImagesOfEightPixelsAndSinglePixels() {
        // 0xF9 is the mask 0x03, 0xFA the mask 0x05.
        var (ok, pixels) = rle(24, 8, 2, [0xF9, 0xFA])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [
            black, white, white, black, black, black, black, black,
            white, white, black, black, black, black, black, black,
        ])

        (ok, pixels) = rle(24, 2, 1, [0xFD, 0xFE])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, black])

        // Eight pixels do not fit into what is left of this bitmap.
        XCTAssertFalse(rle(24, 7, 1, [0xF9]).ok)
        XCTAssertFalse(rle(24, 4, 2, [0xF9, 0xFD]).ok)
    }

    // A run length of zero in the header means the length is in the next byte, counted on from the largest length the
    // header can hold - except for the images, where the header counts in eights and the byte in ones.
    func testRunLengths() {
        let cases: [([UInt8], Int)] = [
            ([0x60, 0x00, 0x00, 0x00, 0xFF], 32),
            ([0x60, 0xFF, 0x00, 0x00, 0xFF], 287),
            ([0x7F, 0x00, 0x00, 0xFF], 31),
            ([0xC0, 0x00, 0x00, 0x00, 0xFF], 16),
            ([0xC0, 0xFF, 0x00, 0x00, 0xFF], 271),
            ([0xCF, 0x00, 0x00, 0xFF], 15),
            ([0xF3, 0x34, 0x12, 0x00, 0x00, 0xFF], 0x1234),
            ([0xF6, 0x00, 0x01, 0x00, 0x00, 0xFF], 256),
        ]
        for (data, count) in cases {
            // One scan line of exactly that many pixels is filled, one pixel more or less is not.
            let (ok, line) = rle(24, count, 1, data)
            XCTAssertTrue(ok, hex(data))
            XCTAssertTrue(line.allSatisfy { $0 == red }, hex(data))
            XCTAssertFalse(rle(24, count - 1, 1, data).ok, hex(data))
            XCTAssertFalse(rle(24, count + 1, 1, data).ok, hex(data))
        }
    }

    func testRunLengthsOfImages() {
        let cases: [([UInt8], Int)] = [
            ([0x41, 0xFF], 8),
            ([0x40, 0x00, 0xFF], 1),
            ([0x40, 0x08, 0xFF, 0xFF], 9),
            ([0xD1, 0xFF, 0xFF, 0xFF, 0xFF], 8),
            ([0xD0, 0x0A, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], 11),
            ([0xF2, 0x0C, 0x00, 0xFF, 0xFF], 12),
            ([0xF7, 0x03, 0x00, 0xFF, 0xFF, 0xFF, 0xFF], 3),
        ]
        for (data, count) in cases {
            let (ok, line) = rle(24, count, 1, data)
            XCTAssertTrue(ok, hex(data))
            XCTAssertTrue(line.allSatisfy { $0 == white }, hex(data))
            XCTAssertFalse(rle(24, count - 1, 1, data).ok, hex(data))
            XCTAssertFalse(rle(24, count + 1, 1, data).ok, hex(data))
        }
    }

    // The longest image a regular header can describe: 31 times eight pixels.
    func testTheLongestRegularImage() {
        var data = [UInt8](repeating: 0xFF, count: 32)
        data[0] = 0x5F
        let (ok, line) = rle(24, 248, 1, data)
        XCTAssertTrue(ok)
        XCTAssertTrue(line.allSatisfy { $0 == white })
        XCTAssertFalse(rle(24, 247, 1, data).ok)
        XCTAssertFalse(rle(24, 249, 1, data).ok)
        XCTAssertFalse(rle(24, 248, 1, Array(data[..<31])).ok)
    }

    func testBytesThatAreNoOrderAreRefused() {
        for header: UInt8 in [0xA0, 0xA5, 0xBF, 0xF5, 0xFB, 0xFC, 0xFF] {
            XCTAssertFalse(rle(24, 4, 1, [header, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]).ok, hex([header]))
            XCTAssertFalse(rle(8, 4, 1, [header, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00], palette: [UInt32](repeating: 0, count: 256)).ok, hex([header]))

            // Also behind a bitmap that is already complete.
            XCTAssertFalse(rle(24, 4, 1, [0x04, header]).ok, hex([header]))
        }
    }

    // Data that ends before the bitmap is complete is refused; the lines it did contain are in the framebuffer.
    func testDataThatEndsEarlyIsRefusedButItsLinesAreDrawn() {
        var (ok, pixels) = rle(24, 4, 2, [0x64, 0x00, 0x00, 0xFF])
        XCTAssertFalse(ok)
        XCTAssertEqual(pixels, [unwritten, unwritten, unwritten, unwritten, red, red, red, red])

        // Half a line is no line.
        (ok, pixels) = rle(24, 4, 2, [0x62, 0x00, 0x00, 0xFF])
        XCTAssertFalse(ok)
        XCTAssertTrue(pixels.allSatisfy { $0 == unwritten })

        XCTAssertFalse(rle(24, 4, 2, []).ok)
    }

    func testARunBeyondTheEndOfTheBitmapIsRefused() {
        // four pixels fit, five do not; the run that does not fit is not drawn at all
        let (ok, pixels) = rle(24, 4, 1, [0x65, 0x00, 0x00, 0xFF])
        XCTAssertFalse(ok)
        XCTAssertTrue(pixels.allSatisfy { $0 == unwritten })

        // complete, and then one pixel more
        XCTAssertFalse(rle(24, 4, 1, [0x64, 0x00, 0x00, 0xFF, 0xFD]).ok)
        XCTAssertFalse(rle(24, 4, 1, [0x64, 0x00, 0x00, 0xFF, 0x01]).ok)
        XCTAssertFalse(rle(24, 3, 1, [0xE2, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00]).ok)
    }

    func testOrdersThatAreCutOffAreRefused() {
        XCTAssertFalse(rle(24, 40, 1, [0x60]).ok)                          // the length byte of a MEGA run
        XCTAssertFalse(rle(24, 40, 1, [0xF3, 0x28]).ok)                    // half a 16-bit length
        XCTAssertFalse(rle(24, 4, 1, [0x64, 0x00, 0x00]).ok)               // a colour of two bytes
        XCTAssertFalse(rle(24, 4, 1, [0xC4, 0x00]).ok)                     // the new foreground colour
        XCTAssertFalse(rle(24, 4, 1, [0xE2, 0x00, 0x00, 0xFF, 0xFF]).ok)   // the second colour of a dithered run
        XCTAssertFalse(rle(24, 16, 1, [0x42, 0xFF]).ok)                    // the second mask byte
        XCTAssertFalse(rle(24, 4, 1, [0x84, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]).ok)  // the last byte of four pixels
        XCTAssertFalse(rle(16, 4, 1, [0x84, 0, 0, 0, 0, 0, 0, 0]).ok)
    }

    // An order without pixels does nothing - unless it is a background run right after a background run: the foreground
    // pixel between them is counted in a length that has no room for it.
    func testOrdersWithoutPixels() {
        let (ok, pixels) = rle(24, 2, 1, [0xF3, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xF1, 0x00, 0x00, 0xF4, 0x00, 0x00, 0xF8, 0x00, 0x00, 1, 2, 3, 4, 5, 6, 0xF2,
                                          0x00, 0x00, 0xF0, 0x00, 0x00, 0x62, 0x00, 0x00, 0xFF])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [red, red])

        XCTAssertFalse(rle(24, 8, 1, [0x04, 0xF0, 0x00, 0x00, 0x64, 0x00, 0x00, 0xFF]).ok)

        // Behind a complete bitmap they are harmless as well.
        XCTAssertTrue(rle(24, 2, 1, [0x62, 0x00, 0x00, 0xFF, 0xF3, 0x00, 0x00, 0x00, 0xFF, 0x00]).ok)
    }

    // At 8 bits the pixels are palette indices: black is index 0 and white - also the first foreground colour - index 255,
    // whatever colours the palette has there.
    func testEightBitsGoThroughThePalette() {
        var palette = [UInt32](repeating: 0, count: 256)
        palette[0] = 0xFF10_2030
        palette[255] = 0xFF40_5060
        palette[7] = 0xFF70_8090
        palette[7 ^ 255] = 0xFFA0_B0C0

        // 4 x 2. First line: black, white, a foreground pixel, index 7. Second line: a foreground run of four.
        var (ok, pixels) = rle(8, 4, 2, [0xFE, 0xFD, 0x21, 0x61, 0x07, 0x24], palette: palette)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [
            0xFF40_5060, 0xFF10_2030, 0xFF10_2030, 0xFFA0_B0C0,
            0xFF10_2030, 0xFF40_5060, 0xFF40_5060, 0xFF70_8090,
        ])

        // The X byte of a palette entry does not get into the framebuffer.
        palette[0] = 0x0010_2030
        (ok, pixels) = rle(8, 1, 1, [0xFE], palette: palette)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [0xFF10_2030])

        XCTAssertFalse(rle(8, 1, 1, [0xFE], palette: Array(palette[0..<255])).ok)
        XCTAssertFalse(rle(8, 1, 1, [0xFE]).ok)
    }

    // White at 15 bits is 0x7FFF; the sixteenth bit of a pixel is not part of its colour.
    func testFifteenBits() {
        var (ok, pixels) = rle(15, 4, 1, [0xFD, 0x21, 0x62, 0x00, 0xFC])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, white, red, red])

        (ok, pixels) = rle(15, 2, 2, [0x82, 0x1F, 0x80, 0xE0, 0x83, 0x22])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [0xFFFF_FF00, 0xFFFF_00FF, blue, green])
    }

    func testDepthsWithoutInterleavedRleAreRefused() {
        for bitsPerPixel in [1, 4, 12, 32, 0, -24] {
            var framebuffer = [UInt8](repeating: 0, count: 64)

            // 32 bits is a depth of its own codec: the same bytes are no planar stream either.
            let ok = framebuffer.withUnsafeMutableBytes {
                BitmapDecoder.decode([UInt8]([0xFD]), bitsPerPixel: bitsPerPixel, compressed: true, hasCompressionHeader: false, width: 1, height: 1,
                                     framebuffer: $0, framebufferWidth: 4, framebufferHeight: 4, destLeft: 0, destTop: 0, destRight: 0, destBottom: 0,
                                     palette: [UInt32](repeating: 0, count: 256))
            }
            XCTAssertFalse(ok, "\(bitsPerPixel)")
        }
    }

    // ---- The compressed data header (MS-RDPBCGR 2.2.9.1.1.3.1.2.3) -----------------------------------------------------

    func testTheHeaderSaysHowLongTheCompressedDataIs() {
        let stream: [UInt8] = [0x64, 0x00, 0x00, 0xFF]
        var framebuffer = [UInt8](repeating: 0, count: 16)
        func decode(_ data: [UInt8], _ compressed: Bool, _ header: Bool) -> Bool {
            framebuffer.withUnsafeMutableBytes {
                BitmapDecoder.decode(data, bitsPerPixel: 24, compressed: compressed, hasCompressionHeader: header, width: 4, height: 1, framebuffer: $0,
                                     framebufferWidth: 4, framebufferHeight: 1, destLeft: 0, destTop: 0, destRight: 3, destBottom: 0)
            }
        }

        // cbCompFirstRowSize, cbCompMainBodySize, cbScanWidth, cbUncompressedSize
        var header: [UInt8] = [0, 0, 4, 0, 12, 0, 12, 0]
        XCTAssertTrue(decode(header + stream, true, true))
        XCTAssertEqual(pixelValues(framebuffer), [red, red, red, red])

        // More bytes than the header counts are not looked at ...
        XCTAssertTrue(decode(header + stream + [0xFF, 0xFF], true, true))

        // ... and fewer are an error, as is a header that is not all there.
        header[2] = 5
        XCTAssertFalse(decode(header + stream, true, true))
        header[2] = 3
        XCTAssertFalse(decode(header + stream, true, true))
        XCTAssertFalse(decode(Array(header[0..<7]), true, true))
        XCTAssertFalse(decode([], true, true))

        // Without the flag the same bytes are orders (and not valid ones).
        header[2] = 4
        XCTAssertFalse(decode(header + stream, true, false))

        // An uncompressed bitmap has no such header, whatever the flag says.
        XCTAssertTrue(decode([0, 0, 0xFF, 0, 0, 0, 0xFF, 0, 0, 0, 0xFF, 0], false, true))
        XCTAssertEqual(pixelValues(framebuffer), [red, black, blue, green])
    }

    // ---- Uncompressed bitmaps (MS-RDPBCGR 2.2.9.1.1.3.1.2.2) -----------------------------------------------------------

    // "Each row contains a multiple of four bytes (including up to three bytes of padding, as necessary)."
    func testRowsArePaddedToFourBytes() {
        // 3 x 2 at 24 bits, bottom-up: a row has 9 bytes and 3 of padding.
        let padded: [UInt8] = [
            0, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0, 0, 0xEE, 0xEE, 0xEE,
            0xFF, 0xFF, 0xFF, 0, 0, 0, 0xFF, 0, 0xFF, 0xEE, 0xEE, 0xEE,
        ]
        var (ok, pixels) = raw(24, 3, 2, padded)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, black, magenta, red, green, blue])

        // The padding of the last row may be missing.
        (ok, pixels) = raw(24, 3, 2, Array(padded[..<21]))
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, black, magenta, red, green, blue])

        // Rows that follow each other without padding: how FreeRDP and rdesktop read a bitmap whose width is not a multiple
        // of four. The length of the data tells the two apart.
        let packed: [UInt8] = [0, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0, 0, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0xFF, 0, 0xFF]
        (ok, pixels) = raw(24, 3, 2, packed)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [white, black, magenta, red, green, blue])

        XCTAssertFalse(raw(24, 3, 2, Array(packed[..<17])).ok)
        XCTAssertFalse(raw(24, 3, 2, []).ok)
    }

    func testTheFourthByteOf32BitsIsNotCopied() {
        let (ok, pixels) = raw(32, 2, 1, [0x11, 0x22, 0x33, 0x00, 0x44, 0x55, 0x66, 0x80])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [0xFF33_2211, 0xFF66_5544])
    }

    // Every value a 16-bit pixel can have, as 5-6-5 and as 5-5-5: five and six bits fill eight by repeating their high
    // bits, so that the brightest value is 255 and the steps are even.
    func testEveryPixelValueIsExpandedByBitReplication() {
        for bitsPerPixel in [16, 15] {
            var data = [UInt8](repeating: 0, count: 256 * 256 * 2)
            for value in 0..<0x10000 {
                // bottom-up: the value's high byte is the row from the bottom, its low byte the column
                data[value * 2] = UInt8(value & 0xFF)
                data[value * 2 + 1] = UInt8(value >> 8)
            }

            let (ok, pixels) = raw(bitsPerPixel, 256, 256, data)
            XCTAssertTrue(ok)
            for value in 0..<0x10000 {
                let pixel = pixels[(255 - (value >> 8)) * 256 + (value & 0xFF)]
                let expected = bitsPerPixel == 16 ? rgb565(value) : rgb555(value)
                if pixel != expected {
                    return XCTFail("0x\(String(value, radix: 16)) at \(bitsPerPixel) bits is \(String(pixel, radix: 16)), expected \(String(expected, radix: 16))")
                }
            }

            // The ends of the range: nothing is lost at either.
            XCTAssertEqual(bitsPerPixel == 16 ? rgb565(0) : rgb555(0), black)
            XCTAssertEqual(bitsPerPixel == 16 ? rgb565(0xFFFF) : rgb555(0x7FFF), white)
        }
    }

    func testEightBitsWithoutAFullPaletteAreRefused() {
        XCTAssertFalse(raw(8, 4, 1, [1, 2, 3, 4]).ok)
        func decode(_ palette: [UInt32]) -> Bool {
            var framebuffer = [UInt8](repeating: 0, count: 16)
            return framebuffer.withUnsafeMutableBytes {
                BitmapDecoder.decode([UInt8]([1, 2, 3, 4]), bitsPerPixel: 8, compressed: false, hasCompressionHeader: false, width: 4, height: 1,
                                     framebuffer: $0, framebufferWidth: 4, framebufferHeight: 1, destLeft: 0, destTop: 0, destRight: 3, destBottom: 0,
                                     palette: palette)
            }
        }

        XCTAssertFalse(decode([UInt32](repeating: 0, count: 255)))
        XCTAssertTrue(decode([UInt32](repeating: 0, count: 256)))
    }

    // ---- RDP 6.0 planar (MS-RDPEGDI 2.2.2.5.1 and 3.1.9) ---------------------------------------------------------------

    // The example of MS-RDPEGDI 3.1.9.2.3: nineteen bytes that are a plane of 6 x 3.
    private let examplePlane: [UInt8] = [
        0x13, 0xFF, 0x20, 0xFE, 0xFD, 0x60, 0x01, 0x7D,
        0xF5, 0xC2, 0x9A, 0x38, 0x60, 0x01, 0x67, 0x8B,
        0xA3, 0x78, 0xAF,
    ]

    private let examplePlaneDecoded: [UInt8] = [
        255, 255, 255, 255, 254, 253,
        254, 192, 132, 96, 75, 25,
        253, 140, 62, 14, 135, 193,
    ]

    func testTheRunLengthExampleOfTheSpecification() {
        // The plane as red, a plane of zeros as green and blue: 0x06 is a run of six without a raw value, and what a run
        // without a raw value repeats is zero - on the first line the value 0, afterwards no change.
        let zeros: [UInt8] = [0x06, 0x06, 0x06]
        var (ok, pixels) = planar(6, 3, [0x30] + examplePlane + zeros + zeros)
        XCTAssertTrue(ok)

        // Bottom-up: the first scan line of the plane is the last row of the picture.
        for row in 0..<3 {
            for x in 0..<6 {
                XCTAssertEqual(pixels[row * 6 + x], black | UInt32(examplePlaneDecoded[(2 - row) * 6 + x]) << 16)
            }
        }

        // The same plane as green and as blue, and behind an alpha plane that is skipped.
        (ok, pixels) = planar(6, 3, [0x10] + zeros + zeros + examplePlane + examplePlane)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels[1 * 6 + 1], black | 192 << 8 | 192)
        XCTAssertEqual(pixels[0 * 6 + 3], black | 14 << 8 | 14)
    }

    // MS-RDPEGDI 3.1.9.2.2: a hundred times the letter A is "0x1F, 0x41, 0xF2, 0x52" - one raw value with a run of 15, a run
    // of 47 and a run of 37.
    func testTheLongRunExampleOfTheSpecification() {
        let letters: [UInt8] = [0x1F, 0x41, 0xF2, 0x52]
        let (ok, pixels) = planar(100, 1, [0x30] + letters + letters + letters)
        XCTAssertTrue(ok)
        XCTAssertTrue(pixels.allSatisfy { $0 == 0xFF41_4141 })

        XCTAssertFalse(planar(99, 1, [0x30] + letters + letters + letters).ok)
        XCTAssertFalse(planar(101, 1, [0x30] + letters + letters + letters).ok)
    }

    // The first example of MS-RDPEGDI 3.1.9.2: the lines 10..60, then twice 5..55. The second line is one delta of -5 and a
    // run of it, the third a run that repeats "no change".
    func testDeltasAreRelativeToTheLineBefore() {
        let plane: [UInt8] = [0x60, 10, 20, 30, 40, 50, 60, 0x15, 0x09, 0x06]
        let (ok, pixels) = planar(6, 3, [0x30] + plane + plane + plane)
        XCTAssertTrue(ok)
        let first: [UInt32] = [0xFF0A_0A0A, 0xFF14_1414, 0xFF1E_1E1E, 0xFF28_2828, 0xFF32_3232, 0xFF3C_3C3C]
        let others: [UInt32] = [0xFF05_0505, 0xFF0F_0F0F, 0xFF19_1919, 0xFF23_2323, 0xFF2D_2D2D, 0xFF37_3737]
        XCTAssertEqual(pixels, others + others + first)
    }

    func testASegmentMustFitItsScanLineAndMustNotBeEmpty() {
        // 4 x 1: four raw values; five; three and a run of three (six in all); a control byte of zero.
        XCTAssertTrue(planar(4, 1, [0x30, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4]).ok)
        XCTAssertFalse(planar(4, 1, [0x30, 0x50, 1, 2, 3, 4, 5, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4]).ok)
        XCTAssertFalse(planar(4, 1, [0x30, 0x33, 1, 2, 3, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4]).ok)
        XCTAssertFalse(planar(4, 1, [0x30, 0x00, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4]).ok)
        XCTAssertFalse(planar(4, 1, [0x30, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4, 0x20, 1, 2, 0x00, 0x20, 3, 4]).ok)

        // The last plane ends early.
        XCTAssertFalse(planar(4, 1, [0x30, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3]).ok)
        XCTAssertFalse(planar(4, 1, [0x30, 0x40, 1, 2, 3, 4, 0x40, 1, 2, 3, 4]).ok)
        XCTAssertFalse(planar(4, 1, [0x30]).ok)
        XCTAssertFalse(planar(4, 1, []).ok)
    }

    func testRawPlanesMayBeFollowedByAPaddingByte() {
        // 2 x 2, no alpha: red, green, blue, each bottom-up.
        let planes: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        let picture: [UInt32] = [0xFF03_070B, 0xFF04_080C, 0xFF01_0509, 0xFF02_060A]
        var (ok, pixels) = planar(2, 2, [0x20] + planes)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, picture)

        (ok, pixels) = planar(2, 2, [0x20] + planes + [0x00])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, picture)

        // With an alpha plane in front, which the framebuffer has no use for.
        (ok, pixels) = planar(2, 2, [0x00, 0x80, 0x00, 0x40, 0xFF] + planes + [0x00])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, picture)

        XCTAssertFalse(planar(2, 2, [0x20] + Array(planes[..<11])).ok)
        XCTAssertFalse(planar(2, 2, [0x00] + planes + [0x00]).ok)
    }

    // The two reserved bits of the format header "MUST be ignored"; chroma subsampling without a colour loss level cannot be
    // (there is no chroma in red, green and blue).
    func testTheFormatHeader() {
        let planes: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        let (ok, pixels) = planar(2, 2, [0xE0] + planes)
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [0xFF03_070B, 0xFF04_080C, 0xFF01_0509, 0xFF02_060A])

        XCTAssertFalse(planar(2, 2, [0x28] + planes).ok)
        XCTAssertFalse(planar(2, 2, [0x38] + planes).ok)
    }

    // MS-RDPEGDI 3.1.9.1.2: R = Y + Co/2 - Cg/2, G = Y + Cg/2, B = Y - Co/2 - Cg/2, with Co and Cg nine bits wide and
    // shifted down by the colour loss level to fit a byte. The same section says that servers get Co wrong for bitmaps
    // without alpha, and that clients have to swap red and blue for those.
    func testTheColourTransform() {
        let cases: [(Int, UInt8, UInt8, UInt8, UInt32, UInt32, UInt32)] = [
            (1, 100, 0x10, 0xF0, 132, 84, 100),     // Co/2 = 16, Cg/2 = -16
            (2, 100, 0x08, 0x78, 132, 84, 100),     // the same after losing two bits
            (3, 100, 0x04, 0x3C, 132, 84, 100),
            (7, 100, 0x01, 0x03, 228, 36, 100),     // 0x01 << 6 = 64, 0x03 << 6 = -64
            (1, 128, 0x00, 0x00, 128, 128, 128),    // no chroma: grey
            (1, 250, 0x7F, 0x30, 255, 255, 75),     // 329 and 298 are clamped
            (1, 10, 0x80, 0x7F, 0, 137, 11),        // -245 is clamped
        ]
        for (colorLossLevel, luma, orange, greenValue, redOut, greenOut, blueOut) in cases {
            let level = UInt8(colorLossLevel)

            // With an alpha plane: the transform as the specification writes it.
            var (ok, pixels) = planar(1, 1, [level, 0xFF, luma, orange, greenValue, 0x00])
            XCTAssertTrue(ok)
            XCTAssertEqual(pixels, [black | redOut << 16 | greenOut << 8 | blueOut], "level \(colorLossLevel), luma \(luma)")

            // Without: red and blue change places.
            (ok, pixels) = planar(1, 1, [0x20 | level, luma, orange, greenValue, 0x00])
            XCTAssertTrue(ok)
            XCTAssertEqual(pixels, [black | blueOut << 16 | greenOut << 8 | redOut], "level \(colorLossLevel), luma \(luma)")

            // The same values run-length encoded.
            (ok, pixels) = planar(1, 1, [0x30 | level, 0x10, luma, 0x10, orange, 0x10, greenValue])
            XCTAssertTrue(ok)
            XCTAssertEqual(pixels, [black | blueOut << 16 | greenOut << 8 | redOut], "level \(colorLossLevel), luma \(luma)")
        }
    }

    // "Super-sampling of a compressed chroma plane simply results in the expansion of a subsampled pixel into a 2-by-2 grid
    // of pixels"; with an odd width or height the last one stands for a single column or row.
    func testSubsampledChromaCoversTwoByTwoPixels() {
        // 3 x 3, colour loss level 1, with alpha: luma 100 everywhere; four chroma values of which each gives another
        // colour. Co/2: 0, 20, -20, 0. Cg/2: 0, 0, 0, 30.
        let luma: [UInt8] = [100, 100, 100, 100, 100, 100, 100, 100, 100]
        let alpha: [UInt8] = [255, 255, 255, 255, 255, 255, 255, 255, 255]
        let orange: [UInt8] = [0, 20, 0xEC, 0]
        let greenPlane: [UInt8] = [0, 0, 0, 30]
        let a = black | 100 << 16 | 100 << 8 | 100
        let b = black | 120 << 16 | 100 << 8 | 80
        let c = black | 80 << 16 | 100 << 8 | 120
        let d = black | 70 << 16 | 130 << 8 | 70
        var (ok, pixels) = planar(3, 3, [0x09] + alpha + luma + orange + greenPlane + [0x00])
        XCTAssertTrue(ok)

        // The planes are bottom-up: the first chroma line covers the two bottom rows, the second the top row.
        XCTAssertEqual(pixels, [
            c, c, d,
            a, a, b,
            a, a, b,
        ])

        // Run-length encoded, the chroma planes have their own, smaller scan lines.
        // The deltas of the second chroma line: -20 is written as 39, +30 as 60.
        (ok, pixels) = planar(3, 3, [
            0x19,
            0x30, 255, 255, 255, 0x03, 0x03,
            0x30, 100, 100, 100, 0x03, 0x03,
            0x20, 0, 20, 0x20, 39, 39,
            0x20, 0, 0, 0x20, 0, 60,
        ])
        XCTAssertTrue(ok)
        XCTAssertEqual(pixels, [
            c, c, d,
            a, a, b,
            a, a, b,
        ])
    }

    // ---- What the decoder is called with -------------------------------------------------------------------------------

    func testImpossibleArgumentsAreRefused() {
        let data: [UInt8] = [0x64, 0x00, 0x00, 0xFF]
        var memory = [UInt8](repeating: 0, count: 4 * 4 * 4)
        func decode(_ width: Int, _ height: Int, bytes: Int = 64, _ framebufferWidth: Int, _ framebufferHeight: Int,
                    _ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> Bool {
            memory.withUnsafeMutableBytes {
                BitmapDecoder.decode(data, bitsPerPixel: 24, compressed: true, hasCompressionHeader: false, width: width, height: height,
                                     framebuffer: UnsafeMutableRawBufferPointer(rebasing: $0[0..<bytes]), framebufferWidth: framebufferWidth,
                                     framebufferHeight: framebufferHeight, destLeft: left, destTop: top, destRight: right, destBottom: bottom)
            }
        }

        let intMax = Int(Int32.max), intMin = Int(Int32.min)
        XCTAssertTrue(decode(4, 1, 4, 4, 0, 0, 3, 0))

        XCTAssertFalse(decode(0, 1, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 0, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(-4, 1, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, -1, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(65536, 1, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 65536, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(intMax, intMax, 4, 4, 0, 0, 3, 0))

        // A framebuffer that is smaller than it is said to be, or of negative size.
        XCTAssertFalse(decode(4, 1, bytes: 63, 4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 1, 5, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 1, -4, 4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 1, 4, -4, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 1, intMax, intMax, 0, 0, 3, 0))

        // A rectangle whose right or bottom edge lies before its left or top edge.
        XCTAssertFalse(decode(4, 1, 4, 4, 2, 0, 0, 0))
        XCTAssertFalse(decode(4, 1, 4, 4, 0, 2, 3, 0))
        XCTAssertFalse(decode(4, 1, 4, 4, intMax, 0, intMin, 0))

        // (Swift's Int is 64 bits: sizes beyond what any wire field holds are refused too, never overflow.)
        XCTAssertFalse(decode(4, 1, Int.max, Int.max, 0, 0, 3, 0))
        XCTAssertFalse(decode(4, 1, 4, 4, Int.min, 0, Int.max, 0))
    }

    // A rectangle outside the framebuffer, or a framebuffer without pixels, is nothing to refuse: the data is checked all
    // the same and nothing is drawn.
    func testARectangleOutsideTheFramebufferOnlyChecksTheData() {
        var framebuffer = [UInt8](repeating: 0, count: 4 * 4 * 4)
        let good: [UInt8] = [0x64, 0x00, 0x00, 0xFF]
        let bad: [UInt8] = [0x65, 0x00, 0x00, 0xFF]
        func decode(_ data: [UInt8], _ buffer: UnsafeMutableRawBufferPointer, _ framebufferWidth: Int, _ framebufferHeight: Int, _ left: Int,
                    _ top: Int) -> Bool {
            BitmapDecoder.decode(data, bitsPerPixel: 24, compressed: true, hasCompressionHeader: false, width: 4, height: 1, framebuffer: buffer,
                                 framebufferWidth: framebufferWidth, framebufferHeight: framebufferHeight,
                                 destLeft: left, destTop: top, destRight: left + 3, destBottom: top)
        }

        let places = [(4, 0), (0, 4), (-4, 0), (0, -1), (1000, 1000), (-1000, -1000), (Int(Int32.max) - 3, 0), (Int(Int32.min), Int(Int32.min))]
        framebuffer.withUnsafeMutableBytes { buffer in
            for (left, top) in places {
                XCTAssertTrue(decode(good, buffer, 4, 4, left, top), "(\(left), \(top))")
                XCTAssertFalse(decode(bad, buffer, 4, 4, left, top), "(\(left), \(top))")
            }
        }

        let none = UnsafeMutableRawBufferPointer(start: nil, count: 0)
        XCTAssertTrue(decode(good, none, 0, 0, 0, 0))
        XCTAssertTrue(decode(good, none, 0, 100, 0, 0))
        XCTAssertFalse(decode(bad, none, 0, 0, 0, 0))
        XCTAssertTrue(framebuffer.allSatisfy { $0 == 0 })
    }

    // (Swift only.) A framebuffer that is not 4-byte aligned cannot be seen as UInt32 pixels: it is refused like one that is
    // too small, never a trap, and nothing is written.
    func testAnUnalignedFramebufferIsRefused() {
        var memory = [UInt8](repeating: 0, count: 4 * 4 * 4 + 1)
        let good: [UInt8] = [0x64, 0x00, 0x00, 0xFF]
        memory.withUnsafeMutableBytes { bytes in
            let unaligned = UnsafeMutableRawBufferPointer(rebasing: bytes[1...])
            XCTAssertFalse(BitmapDecoder.decode(good, bitsPerPixel: 24, compressed: true, hasCompressionHeader: false, width: 4, height: 1,
                                                framebuffer: unaligned, framebufferWidth: 4, framebufferHeight: 4,
                                                destLeft: 0, destTop: 0, destRight: 3, destBottom: 0))
        }

        XCTAssertTrue(memory.allSatisfy { $0 == 0 })
    }

    // ---- helpers -------------------------------------------------------------------------------------------------------

    private func rle(_ bitsPerPixel: Int, _ width: Int, _ height: Int, _ data: [UInt8], palette: [UInt32]? = nil) -> (ok: Bool, pixels: [UInt32]) {
        decode(bitsPerPixel, true, width, height, data, palette)
    }

    private func raw(_ bitsPerPixel: Int, _ width: Int, _ height: Int, _ data: [UInt8]) -> (ok: Bool, pixels: [UInt32]) {
        decode(bitsPerPixel, false, width, height, data, nil)
    }

    private func planar(_ width: Int, _ height: Int, _ data: [UInt8]) -> (ok: Bool, pixels: [UInt32]) {
        decode(32, true, width, height, data, nil)
    }

    private func decode(_ bitsPerPixel: Int, _ compressed: Bool, _ width: Int, _ height: Int, _ data: [UInt8], _ palette: [UInt32]?)
        -> (ok: Bool, pixels: [UInt32]) {
        if width <= 0 {
            return (false, [])
        }

        var framebuffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = framebuffer.withUnsafeMutableBytes {
            BitmapDecoder.decode(data, bitsPerPixel: bitsPerPixel, compressed: compressed, hasCompressionHeader: false, width: width, height: height,
                                 framebuffer: $0, framebufferWidth: width, framebufferHeight: height,
                                 destLeft: 0, destTop: 0, destRight: width - 1, destBottom: height - 1, palette: palette)
        }
        return (ok, pixelValues(framebuffer))
    }

    private func pixelValues(_ framebuffer: [UInt8]) -> [UInt32] {
        // one shift per line: the compiler of Xcode 26 gave up on the single expression
        stride(from: 0, to: framebuffer.count, by: 4).map { (i: Int) -> UInt32 in
            let b0 = UInt32(framebuffer[i])
            let b1 = UInt32(framebuffer[i + 1]) << 8
            let b2 = UInt32(framebuffer[i + 2]) << 16
            let b3 = UInt32(framebuffer[i + 3]) << 24
            return b0 | b1 | b2 | b3
        }
    }

    private func rgb565(_ value: Int) -> UInt32 {
        let red = (value >> 11) & 0x1F
        let green = (value >> 5) & 0x3F
        let blue = value & 0x1F
        return black | UInt32((red << 3) | (red >> 2)) << 16 | UInt32((green << 2) | (green >> 4)) << 8 | UInt32((blue << 3) | (blue >> 2))
    }

    private func rgb555(_ value: Int) -> UInt32 {
        let red = (value >> 10) & 0x1F
        let green = (value >> 5) & 0x1F
        let blue = value & 0x1F
        return black | UInt32((red << 3) | (red >> 2)) << 16 | UInt32((green << 3) | (green >> 2)) << 8 | UInt32((blue << 3) | (blue >> 2))
    }
}

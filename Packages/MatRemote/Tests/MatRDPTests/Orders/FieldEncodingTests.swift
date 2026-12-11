import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Orders.Tests/FieldEncodingTests.cs.
//
// The field encoding of primary orders (MS-RDPEGDI 2.2.2.2.1.1.2) at its edges: delta coordinates, field flag bytes left
// out, bounds kept and reused, the order type and the fields remembered per kind; the compact encodings of secondary
// orders; the framing; orders skipped by their length.
final class FieldEncodingTests: XCTestCase {
    private let black: UInt32 = 0xFF00_0000
    private let white: UInt32 = 0xFFFF_FFFF

    // DstBlt with all five fields: left 100, top 50, 20 x 10, BLACKNESS.
    private let dstBlt: [UInt8] = [0x09, 0x00, 0x1F, 0x64, 0x00, 0x32, 0x00, 0x14, 0x00, 0x0A, 0x00, 0x00]

    func testDeltaCoordinatesAddToThePreviousValues() {
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(200, 100)

        // The same order type again (no TS_TYPE_CHANGE), TS_DELTA_COORDINATES: left - 5, top + 3.
        XCTAssertNotNil(test.draw(framebuffer, 2, TestData.concat(dstBlt, [0x11, 0x03, 0xFB, 0x03])))
        let order = test.decoder.dstBltHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height], [95, 53, 20, 10])
        for y in 0..<framebuffer.height {
            for x in 0..<framebuffer.width {
                let inside = (x >= 100 && x < 120 && y >= 50 && y < 60) || (x >= 95 && x < 115 && y >= 53 && y < 63)
                if framebuffer[x, y] != (inside ? black : GuardedFramebuffer.untouched) {
                    return XCTFail("pixel (\(x), \(y)) is \(hex32(framebuffer[x, y]))")
                }
            }
        }
    }

    func testCoordinatesStaySixteenBitValues() {
        let test = TestDecoder()
        test.draw(GuardedFramebuffer(8, 8), 2, [0x09, 0x00, 0x01, 0xFF, 0x7F, 0x11, 0x01, 0x01])
        XCTAssertEqual(test.decoder.dstBltHistory.left, -32768)
    }

    func testZeroFieldByteFlagsLeaveOutTrailingFieldBytes() {
        let test = TestDecoder()

        // Mem3Blt has three field bytes; TS_ZERO_FIELD_BYTE_BIT1 says two of them are zero and not sent.
        test.draw(GuardedFramebuffer(8, 8), 1, [0x89, 0x0E, 0x20, 0x55])
        XCTAssertEqual(test.decoder.mem3BltHistory.rop, 0x55)
        XCTAssertEqual(test.decoder.lastOrderType, 0x0E)

        // Both bits: no field byte at all, so no field either - and the next order follows directly.
        test.draw(GuardedFramebuffer(8, 8), 2, TestData.concat([0xC9, 0x0E], [0x09, 0x00, 0x01, 0x07, 0x00]))
        XCTAssertEqual(test.decoder.dstBltHistory.left, 7)

        // More zero bytes than the order has field bytes: none is read.
        let framebuffer = GuardedFramebuffer(200, 100)
        XCTAssertNotNil(test.draw(framebuffer, 2, TestData.concat(dstBlt, [0xC1])))
        framebuffer.assertOnly(100, 50, 20, 10, black, "DstBlt repeated without fields")
    }

    func testBoundsAreKeptReusedAndUpdatedByDeltas() {
        let test = TestDecoder()
        var framebuffer = GuardedFramebuffer(64, 64)

        // OpaqueRect over the whole framebuffer, bounded to (10, 10)-(19, 19) inclusive.
        let first: [UInt8] = [0x0D, 0x0A, 0x7F, 0x0F, 0x0A, 0x00, 0x0A, 0x00, 0x13, 0x00, 0x13, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x40, 0x00,
                              0x11, 0x22, 0x33]
        XCTAssertEqual(test.draw(framebuffer, 1, first), DrawnArea(x: 10, y: 10, width: 10, height: 10))
        framebuffer.assertOnly(10, 10, 10, 10, TestData.rgb(0x11, 0x22, 0x33), "bounded OpaqueRect")

        // TS_ZERO_BOUNDS_DELTAS: the same bounds again, only the red changes.
        test.draw(framebuffer, 1, [0x25, 0x10, 0x44])
        framebuffer.assertOnly(10, 10, 10, 10, TestData.rgb(0x44, 0x22, 0x33), "bounds reused")

        // Delta left and top (+5): (15, 15)-(19, 19).
        test.draw(framebuffer, 1, [0x05, 0x10, 0x30, 0x05, 0x05, 0x55])
        XCTAssertEqual(test.decoder.lastBoundsList, [15, 15, 19, 19])
        XCTAssertEqual(framebuffer[15, 15], TestData.rgb(0x55, 0x22, 0x33))
        XCTAssertEqual(framebuffer[14, 14], TestData.rgb(0x44, 0x22, 0x33))

        // Absolute and delta flag for the same side: the absolute one is ignored, one byte is read.
        test.draw(framebuffer, 1, [0x05, 0x00, 0x11, 0xFE])
        XCTAssertEqual(test.decoder.lastBoundsList, [13, 15, 19, 19])

        // Without TS_BOUNDS the kept bounds do not clip.
        framebuffer = GuardedFramebuffer(64, 64)
        test.draw(framebuffer, 1, [0x01, 0x10, 0x66])
        framebuffer.assertOnly(0, 0, 64, 64, TestData.rgb(0x66, 0x22, 0x33), "unbounded OpaqueRect")
        XCTAssertEqual(test.decoder.lastBoundsList, [13, 15, 19, 19])
    }

    func testTheFirstOrderTypeIsPatBlt() {
        // No TS_TYPE_CHANGE in the very first order: it is a PatBlt (solid brush, foreground zero, PATCOPY).
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(32, 32)
        XCTAssertNotNil(test.draw(framebuffer, 1, [0x01, 0x1F, 0x00, 0x05, 0x00, 0x06, 0x00, 0x07, 0x00, 0x08, 0x00, 0xF0]))
        XCTAssertEqual(test.decoder.lastOrderType, 0x01)
        framebuffer.assertOnly(5, 6, 7, 8, black, "first order as PatBlt")
    }

    func testEveryOrderTypeKeepsItsOwnFields() {
        let test = TestDecoder()
        let dstBlt: [UInt8] = [0x09, 0x00, 0x1F, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00, 0xFF]
        let opaqueRect: [UInt8] = [0x09, 0x0A, 0x0F, 0x10, 0x00, 0x10, 0x00, 0x05, 0x00, 0x05, 0x00]
        test.draw(GuardedFramebuffer(32, 32), 2, TestData.concat(dstBlt, opaqueRect))

        // A DstBlt with no fields at all is the last DstBlt again, whatever came in between.
        let framebuffer = GuardedFramebuffer(32, 32)
        XCTAssertNotNil(test.draw(framebuffer, 1, [0x09, 0x00, 0x00]))
        framebuffer.assertOnly(1, 2, 3, 4, white, "DstBlt from its history")
        let order = test.decoder.opaqueRectHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height], [16, 16, 5, 5])
    }

    func testResetForgetsHistoryAndCaches() {
        let test = TestDecoder()
        test.draw(GuardedFramebuffer(8, 8), 2, TestData.concat(dstBlt, TestData.load("cachebitmap2")))
        XCTAssertNotNil(test.decoder.bitmaps.get(1, BitmapCache.waitingListIndex))
        test.decoder.reset(colorDepth: 32)
        XCTAssertNil(test.decoder.bitmaps.get(1, BitmapCache.waitingListIndex))
        let order = test.decoder.dstBltHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height], [0, 0, 0, 0])
        XCTAssertEqual(test.decoder.lastOrderType, 0x01)
        XCTAssertEqual(test.decoder.lastBoundsList, [0, 0, 0, 0])
    }

    func testCompactEncodingsOfSecondaryOrders() {
        XCTAssertEqual(read([0x7F]) { $0.twoByteUnsigned() }, 127)
        XCTAssertEqual(read([0x81, 0x02]) { $0.twoByteUnsigned() }, 0x0102)
        XCTAssertEqual(read([0xFF, 0xFF]) { $0.twoByteUnsigned() }, 0x7FFF)
        XCTAssertEqual(read([0x3F]) { $0.fourByteUnsigned() }, 63)
        XCTAssertEqual(read([0x40, 0xDC]) { $0.fourByteUnsigned() }, 220)
        XCTAssertEqual(read([0x80, 0x01, 0x02]) { $0.fourByteUnsigned() }, 0x0102)
        XCTAssertEqual(read([0xC1, 0x02, 0x03, 0x04]) { $0.fourByteUnsigned() }, 0x0102_0304)
        XCTAssertEqual(read([0x10]) { $0.deltaValue() }, 16)
        XCTAssertEqual(read([0x7F]) { $0.deltaValue() }, -1)
        XCTAssertEqual(read([0x40]) { $0.deltaValue() }, -64)
        XCTAssertEqual(read([0x81, 0x87]) { $0.deltaValue() }, 391)
        XCTAssertEqual(read([0xFF, 0x10]) { $0.deltaValue() }, -240)
        XCTAssertEqual(read([0xC0, 0x00]) { $0.deltaValue() }, -16384)

        // Reading past the end: zeros, and failed.
        [UInt8]([0x81]).withUnsafeBytes { bytes in
            var reader = OrderReader(bytes)
            XCTAssertEqual(reader.twoByteUnsigned(), 0x0100)
            XCTAssertTrue(reader.failed)
            XCTAssertEqual(reader.u32(), 0)
        }
    }

    func testTwoByteSignedEncodingOfGlyphOrigins() {
        // The specification's own examples: -0x1A1B is { 0xDA, 0x1B }, -2 is { 0x42 }. A Cache Glyph (revision 2) order with
        // one 8 x 1 glyph at x = -0x1A1B, y = -2 into cache 3, entry 9.
        let order: [UInt8] = [0x03, 0x03, 0x00, 0x23, 0x01, 0x03, 0x09, 0xDA, 0x1B, 0x42, 0x08, 0x01, 0xFF, 0x00, 0x00, 0x00]
        let test = TestDecoder()
        test.draw(GuardedFramebuffer(8, 8), 1, order)
        guard let glyph = test.decoder.glyphs.get(3, 9) else {
            return XCTFail("no glyph")
        }

        XCTAssertEqual([glyph.x, glyph.y, glyph.width, glyph.height], [-0x1A1B, -2, 8, 1])
    }

    func testFastPathAndSlowPathFraming() {
        let test = TestDecoder()
        var framebuffer = GuardedFramebuffer(200, 100)
        func fastPath(_ bytes: [UInt8]) -> DrawnArea? {
            bytes.withUnsafeBytes { update in
                test.palette.withUnsafeBufferPointer {
                    test.decoder.decodeFastPath(update, framebuffer: framebuffer.pixels, width: 200, height: 100, palette: $0)
                }
            }
        }
        func slowPath(_ bytes: [UInt8]) -> DrawnArea? {
            bytes.withUnsafeBytes { update in
                test.palette.withUnsafeBufferPointer {
                    test.decoder.decodeSlowPath(update, framebuffer: framebuffer.pixels, width: 200, height: 100, palette: $0)
                }
            }
        }

        XCTAssertEqual(fastPath(TestData.concat([0x01, 0x00], dstBlt)), DrawnArea(x: 100, y: 50, width: 20, height: 10))

        test.decoder.reset(colorDepth: 32)
        framebuffer = GuardedFramebuffer(200, 100)
        XCTAssertEqual(slowPath(TestData.concat([0x00, 0x00, 0x01, 0x00, 0x00, 0x00], dstBlt)), DrawnArea(x: 100, y: 50, width: 20, height: 10))
        framebuffer.assertOnly(100, 50, 20, 10, black, "slow-path DstBlt")

        // Too short for its own header.
        XCTAssertNil(fastPath([0x01]))
        XCTAssertNil(slowPath([0x00, 0x00, 0x01]))
    }

    func testSecondaryOrdersOfOtherKindsAreSkippedByTheirLength() {
        // A Cache Brush (never announced): five bytes of body, then the DstBlt is drawn as usual.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(200, 100)
        XCTAssertNotNil(test.draw(framebuffer, 2, TestData.concat([0x03, 0xFE, 0xFF, 0x00, 0x00, 0x07, 1, 2, 3, 4, 5], dstBlt)))
        framebuffer.assertOnly(100, 50, 20, 10, black, "DstBlt after a skipped Cache Brush")
        XCTAssertTrue(test.log.contains { $0.contains("0x07") })
    }

    func testFrameMarkersAreSkippedAndOffscreenSurfacesAreNotDrawnOn() {
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(200, 100)
        let frameStart: [UInt8] = [0x36, 0x00, 0x00, 0x00, 0x00]
        let toOffscreen: [UInt8] = [0x02, 0x01, 0x00]
        let toScreen: [UInt8] = [0x02, 0xFF, 0xFF]
        let otherDstBlt: [UInt8] = [0x09, 0x00, 0x01, 0x00, 0x00]
        XCTAssertNil(test.draw(framebuffer, 4, TestData.concat(frameStart, toOffscreen, dstBlt, toScreen)))
        XCTAssertTrue(framebuffer.isAllUntouched)
        XCTAssertNotNil(test.draw(framebuffer, 1, otherDstBlt))
        framebuffer.assertOnly(0, 50, 20, 10, black, "DstBlt after switching back to the screen")
    }

    func testAnUnknownPrimaryOrderEndsItsUpdate() {
        // A Polyline (0x16) cannot be read, so neither can anything after it; what came before is drawn.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(200, 100)
        let otherDstBlt: [UInt8] = [0x09, 0x00, 0x01, 0x00, 0x00]
        XCTAssertNotNil(test.draw(framebuffer, 3, TestData.concat(dstBlt, [0x09, 0x16, 0x01, 0x00, 0x00], otherDstBlt)))
        framebuffer.assertOnly(100, 50, 20, 10, black, "DstBlt before the Polyline")
        XCTAssertTrue(test.log.contains { $0.contains("type 0x16") })
    }

    func testHatchedBrushes() {
        // HS_VERTICAL: the line in column 4 of every eight in ForeColor (red), the rest in BackColor (blue), anchored at the
        // brush origin (3, 0).
        let patBlt: [UInt8] = [
            0x09, 0x01, 0xFF, 0x07,
            0x00, 0x00, 0x00, 0x00, 0x20, 0x00, 0x08, 0x00, 0xF0,
            0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x03, 0x00, 0x02, 0x01,
        ]
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(32, 8)
        XCTAssertNotNil(test.draw(framebuffer, 1, patBlt))
        for y in 0..<8 {
            for x in 0..<32 {
                XCTAssertEqual(framebuffer[x, y], (x - 3) & 7 == 4 ? TestData.rgb(0xFF, 0, 0) : TestData.rgb(0, 0, 0xFF), "(\(x), \(y))")
            }
        }
    }

    func testPatternBrushes() {
        // The specification's own example: a line sloping down from the left, BrushHatch 0x01 the bottom row, BrushExtra the
        // seven rows above from the bottom up. A set bit is BackColor (white), a clear one ForeColor (black), the brush
        // anchored at (0, 0).
        let patBlt: [UInt8] = [
            0x09, 0x01, 0xFF, 0x0F,
            0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, 0xF0,
            0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
        ]
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(16, 16)
        XCTAssertNotNil(test.draw(framebuffer, 1, patBlt))
        for y in 0..<16 {
            for x in 0..<16 {
                XCTAssertEqual(framebuffer[x, y], x & 7 == y & 7 ? white : black, "(\(x), \(y))")
            }
        }
    }

    func testColoursAtEveryDepth() {
        // OpaqueRect with the colour bytes 0x1F 0xF8 0x80: red, green, blue at 24 and 32 bits; a 5-6-5 or 5-5-5 pixel value at
        // 16 and 15 bits; a palette index at 8 bits (the test palette is grey).
        let opaqueRect: [UInt8] = [0x09, 0x0A, 0x7F, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x1F, 0xF8, 0x80]
        let cases: [(Int, UInt32)] = [
            (32, TestData.rgb(0x1F, 0xF8, 0x80)),
            (24, TestData.rgb(0x1F, 0xF8, 0x80)),
            (16, Bgrx.fromRgb565(0xF81F)),
            (15, Bgrx.fromRgb555(0xF81F)),
            (8, TestData.rgb(0x1F, 0x1F, 0x1F)),
        ]
        for (depth, pixel) in cases {
            let test = TestDecoder(depth)
            let framebuffer = GuardedFramebuffer(2, 2)
            test.draw(framebuffer, 1, opaqueRect)
            XCTAssertEqual(framebuffer[0, 0], pixel, "\(depth) bits")
        }
    }

    private func read(_ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line, _ body: (inout OrderReader) -> Int) -> Int {
        bytes.withUnsafeBytes { data in
            var reader = OrderReader(data)
            let value = body(&reader)
            XCTAssertFalse(reader.failed, file: file, line: line)
            XCTAssertEqual(reader.remaining, 0, file: file, line: line)
            return value
        }
    }
}

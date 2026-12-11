import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Orders.Tests/SpecificationExampleTests.cs.
//
// The annotated examples of MS-RDPEGDI section 4: each one decoded, its fields compared with the annotation, then drawn and
// the pixels compared with what the order says.
final class SpecificationExampleTests: XCTestCase {
    private let black: UInt32 = 0xFF00_0000
    private let white: UInt32 = 0xFFFF_FFFF

    func testDstBltExample() {
        // 4.1.1: fields 3 and 4 present; nLeftRect, nTopRect and bRop keep their initial zero (BLACKNESS).
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(100, 320)
        let drawn = test.draw(framebuffer, 1, TestData.load("dstblt"))
        let order = test.decoder.dstBltHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height, order.rop], [0, 0, 72, 311, 0x00])
        XCTAssertEqual(test.decoder.lastOrderType, 0x00)
        XCTAssertEqual(drawn, DrawnArea(x: 0, y: 0, width: 72, height: 311))
        framebuffer.assertOnly(0, 0, 72, 311, black, "DstBlt")
    }

    func testPatBltExampleWithItsCachedBrushIsReadButNotDrawn() {
        // 4.1.3: a cached brush (BMF_1BPP | TS_CACHED_BRUSH), which this client never announces.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(64, 480)
        XCTAssertNil(test.draw(framebuffer, 1, TestData.load("patblt")))
        let order = test.decoder.patBltHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height, order.rop], [26, 451, 13, 13, 0xF0])
        XCTAssertEqual(order.backColor, 0x00FFFF)
        XCTAssertEqual(order.foreColor, 0x00EF5B)
        XCTAssertEqual([order.brush.originX, order.brush.originY, order.brush.style, order.brush.hatch], [0, 0, 0x81, 0])
        framebuffer.assertOnly(0, 0, 0, 0, 0, "PatBlt with a cached brush")
        XCTAssertTrue(test.log.contains { $0.contains("cached brush") })
    }

    func testPatBltExampleWithASolidBrushFillsTheForegroundColour() {
        // The same order with BrushStyle BS_SOLID: PATCOPY with ForeColor, red 0x5B, green 0xEF, blue 0x00.
        var bytes = TestData.load("patblt")
        bytes[bytes.count - 1] = 0x00
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(64, 480)
        XCTAssertNotNil(test.draw(framebuffer, 1, bytes))
        framebuffer.assertOnly(26, 451, 13, 13, TestData.rgb(0x5B, 0xEF, 0x00), "PatBlt")
    }

    func testOpaqueRectExample() {
        // 4.1.5. The annotation does not match its own dump: it reads red 0x74 where the dump holds 0x73, and it reads a Blue
        // byte although fieldFlags 0x3C mark fields 3 to 6 only. The flags decide: red 0x73, green 0x02, blue keeps its
        // initial zero, and the last byte of the dump belongs to no field of this order.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(1024, 768)
        var bytes = TestData.load("opaquerect")
        XCTAssertNotNil(test.draw(framebuffer, 1, bytes))
        let order = test.decoder.opaqueRectHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height, order.color], [0, 0, 1024, 768, 0x000273])
        framebuffer.assertOnly(0, 0, 1024, 768, TestData.rgb(0x73, 0x02, 0x00), "OpaqueRect")

        // With field 7 marked as well (0x7C), the dump is the order the annotation describes.
        bytes[2] = 0x7C
        XCTAssertNotNil(test.draw(framebuffer, 1, bytes))
        XCTAssertEqual(test.decoder.opaqueRectHistory.color, 0x060273)
        XCTAssertEqual(framebuffer[1023, 767], TestData.rgb(0x73, 0x02, 0x06))
    }

    func testMultiOpaqueRectExample() {
        // 4.1.6: four delta rectangles, the outline of a box; Blue is not present and stays zero.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(700, 400)
        let drawn = test.draw(framebuffer, 1, TestData.load("multiopaquerect"))
        let order = test.decoder.multiOpaqueRectHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height, order.color, order.count], [391, 284, 241, 18, 0x00EF5C, 4])
        XCTAssertEqual(order.deltasLength, 22)
        let rectangles = [(391, 284, 241, 1), (391, 285, 1, 16), (631, 285, 1, 16), (391, 301, 241, 1)]
        let color = TestData.rgb(0x5C, 0xEF, 0x00)
        framebuffer.assertGuardsIntact()
        for y in 0..<framebuffer.height {
            for x in 0..<framebuffer.width {
                let inside = rectangles.contains { x >= $0.0 && x < $0.0 + $0.2 && y >= $0.1 && y < $0.1 + $0.3 }
                if framebuffer[x, y] != (inside ? color : GuardedFramebuffer.untouched) {
                    return XCTFail("pixel (\(x), \(y)) is \(hex32(framebuffer[x, y]))")
                }
            }
        }

        XCTAssertEqual(drawn, DrawnArea(x: 391, y: 284, width: 241, height: 18))
    }

    func testScrBltExampleCopiesOverlappingRegions() {
        // 4.1.7. The dump ends one byte early: nYSrc is 0x008E, whose high byte is not printed.
        let bytes = TestData.concat(TestData.load("scrblt"), [0x00])
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(800, 600)
        framebuffer.fillGradient()
        let before = framebuffer.snapshot()
        XCTAssertNotNil(test.draw(framebuffer, 1, bytes))
        let order = test.decoder.scrBltHistory
        XCTAssertEqual([order.left, order.top, order.width, order.height, order.rop, order.sourceX, order.sourceY], [7, 0, 417, 241, 0xCC, 303, 142])
        framebuffer.assertGuardsIntact()
        for y in 0..<framebuffer.height {
            for x in 0..<framebuffer.width {
                let inside = x >= 7 && x < 7 + 417 && y < 241
                let wanted = inside ? before[(y + 142) * 800 + x - 7 + 303] : before[y * 800 + x]
                if framebuffer[x, y] != wanted {
                    return XCTFail("pixel (\(x), \(y)) is \(hex32(framebuffer[x, y])), expected \(hex32(wanted))")
                }
            }
        }
    }

    func testMemBltExampleFromAnOffscreenBitmapIsReadButNotDrawn() {
        // 4.1.9: TS_ZERO_FIELD_BYTE_BIT0 leaves the second field byte out; cache 0xFF is the offscreen cache.
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(64, 300)
        XCTAssertNil(test.draw(framebuffer, 1, TestData.load("memblt")))
        let order = test.decoder.memBltHistory
        XCTAssertEqual([order.cacheId, order.left, order.top, order.width, order.height], [0x00FF, 2, 262, 0, 21])
        XCTAssertEqual([order.rop, order.sourceX, order.sourceY, order.cacheIndex], [0, 0, 21, 0])
        XCTAssertEqual(test.decoder.lastOrderType, 0x0D)
        framebuffer.assertOnly(0, 0, 0, 0, 0, "MemBlt from offscreen")
        XCTAssertTrue(test.log.contains { $0.contains("offscreen") })
    }

    func testLineToExampleWithDeltaCoordinatesAndDeltaBounds() {
        // 4.1.11 refers to the previous LineTo and bounds: nXStart 0x33A, nYStart 0x15E, nXEnd 0x33D, nYEnd 0x15B, bounds top
        // 0xE7 and bottom 0xF3. A LineTo with absolute values sets them first (R2_COPYPEN).
        let previous: [UInt8] = [
            0x0D, 0x09, 0x5E, 0x00,
            0x0F, 0x00, 0x03, 0xE7, 0x00, 0x60, 0x03, 0xF3, 0x00,
            0x3A, 0x03, 0x5E, 0x01, 0x3D, 0x03, 0x5B, 0x01, 0x0D,
        ]
        let test = TestDecoder()
        var framebuffer = GuardedFramebuffer(900, 300)
        test.draw(framebuffer, 1, previous)
        XCTAssertEqual(test.decoder.lastBoundsList, [0x300, 0xE7, 0x360, 0xF3])
        framebuffer = GuardedFramebuffer(900, 300)
        XCTAssertNotNil(test.draw(framebuffer, 1, TestData.load("lineto")))
        XCTAssertEqual(test.decoder.lastBoundsList, [829, 257, 842, 270])
        let order = test.decoder.lineToHistory
        XCTAssertEqual([order.startX, order.startY, order.endX, order.endY], [829, 271, 843, 257])
        XCTAssertEqual([order.penColor, order.rop2], [0x00EF5B, 0x0D])

        // A diagonal from (829, 271) up to (843, 257), the end point left out, cut by the bounds (bottom 270, right 842): the
        // points (829 + k, 271 - k) for k = 1 to 13.
        framebuffer.assertGuardsIntact()
        for y in 0..<framebuffer.height {
            for x in 0..<framebuffer.width {
                let k = x - 829
                let onLine = k >= 1 && k <= 13 && y == 271 - k
                if framebuffer[x, y] != (onLine ? TestData.rgb(0x5B, 0xEF, 0x00) : GuardedFramebuffer.untouched) {
                    return XCTFail("pixel (\(x), \(y)) is \(hex32(framebuffer[x, y]))")
                }
            }
        }
    }

    func testGlyphIndexExampleOneStoresItsFragment() {
        // 4.1.13.1: BkRight and 39 bytes of glyphs, ending with ADD into fragment 21 (the 36 bytes before it).
        let bytes = TestData.load("glyphindex1")
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(700, 100)
        test.draw(framebuffer, 1, bytes)
        let order = test.decoder.glyphIndexHistory
        XCTAssertEqual(test.decoder.lastOrderType, 0x1B)
        XCTAssertEqual(order.backgroundRight, 618)
        XCTAssertEqual(order.dataLength, 39)
        XCTAssertEqual(test.decoder.glyphs.getFragment(21), Array(bytes[8..<44]))

        // No glyph was ever cached: nothing is drawn, and the log says why.
        framebuffer.assertOnly(0, 0, 0, 0, 0, "GlyphIndex without glyphs")
        XCTAssertTrue(test.log.contains { $0.contains("glyph that was never sent") })
    }

    func testGlyphIndexExampleTwoFillsItsOpaqueRectangle() {
        // 4.1.13.2: an opaque rectangle (521, 366) to (758, 379) in white, then fragment 4 (never stored).
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(800, 400)
        XCTAssertNotNil(test.draw(framebuffer, 1, TestData.load("glyphindex2")))
        let order = test.decoder.glyphIndexHistory
        XCTAssertEqual([order.opaqueRedundant, order.foreColor], [0, 0xFFFFFF])
        XCTAssertEqual([order.backgroundLeft, order.backgroundTop, order.backgroundRight, order.backgroundBottom], [524, 366, 589, 379])
        XCTAssertEqual([order.opaqueLeft, order.opaqueTop, order.opaqueRight, order.opaqueBottom], [521, 366, 758, 379])
        XCTAssertEqual([order.x, order.y, order.dataLength], [524, 377, 3])
        framebuffer.assertOnly(521, 366, 758 - 521 + 1, 379 - 366 + 1, white, "GlyphIndex opaque rectangle")
        XCTAssertTrue(test.log.contains { $0.contains("fragment that was never sent") })
    }

    func testCacheBitmapRevisionOneExample() {
        // 4.2.1: cache 0, entry 0, 16 x 1 at 8 bits, compressed without a header: one background run of 16.
        let test = TestDecoder(8)
        let framebuffer = GuardedFramebuffer(32, 8)
        XCTAssertNil(test.draw(framebuffer, 1, TestData.load("cachebitmap")))
        guard let bitmap = test.decoder.bitmaps.get(0, 0) else {
            return XCTFail("not cached")
        }

        XCTAssertEqual(bitmap.width, 16)
        XCTAssertEqual(bitmap.height, 1)
        XCTAssertTrue(bitmap.indexed)
        XCTAssertTrue(bitmap.pixels.allSatisfy { $0 & 0xFF == 0 })

        // Drawn with a MemBlt through the session palette (index 0 is black here).
        let memBlt: [UInt8] = [0x09, 0x0D, 0xFF, 0x01, 0x00, 0x00, 0x05, 0x00, 0x03, 0x00, 0x10, 0x00, 0x01, 0x00, 0xCC, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertNotNil(test.draw(framebuffer, 1, memBlt))
        framebuffer.assertOnly(5, 3, 16, 1, black, "MemBlt of the 8-bit bitmap")
    }

    func testCacheBitmapRevisionTwoExampleAndAMemBltOfIt() {
        // 4.2.2: cache 1, 16 bits, height = width = 32, no compression header, CBR2_DO_NOT_CACHE (so the waiting list entry,
        // 0x7FFF). The decompressed data of the annotation is the bitmap, rows bottom-up.
        let test = TestDecoder(16)
        let framebuffer = GuardedFramebuffer(64, 80)
        XCTAssertNil(test.draw(framebuffer, 1, TestData.load("cachebitmap2")))
        guard let bitmap = test.decoder.bitmaps.get(1, BitmapCache.waitingListIndex) else {
            return XCTFail("not cached")
        }

        XCTAssertEqual(bitmap.width, 32)
        XCTAssertEqual(bitmap.height, 32)
        XCTAssertFalse(bitmap.indexed)
        XCTAssertEqual(TestData.load("cachebitmap2-1"), Array(TestData.load("cachebitmap2")[11...]))
        let decompressed = TestData.load("cachebitmap2-2")
        func expected(_ x: Int, _ y: Int) -> UInt32 {
            let offset = ((31 - y) * 32 + x) * 2
            return Bgrx.fromRgb565(UInt32(decompressed[offset]) | UInt32(decompressed[offset + 1]) << 8)
        }

        for y in 0..<32 {
            for x in 0..<32 where expected(x, y) != bitmap.pixels[y * 32 + x] {
                return XCTFail("pixel (\(x), \(y)) is \(hex32(bitmap.pixels[y * 32 + x])), expected \(hex32(expected(x, y)))")
            }
        }

        // MemBlt of its lower right quarter (source 16, 16) to (40, 50); nothing else changes.
        let memBlt: [UInt8] = [0x09, 0x0D, 0xFF, 0x01, 0x01, 0x00, 0x28, 0x00, 0x32, 0x00, 0x10, 0x00, 0x10, 0x00, 0xCC, 0x10, 0x00, 0x10, 0x00, 0xFF, 0x7F]
        let drawn = test.draw(framebuffer, 1, memBlt)
        XCTAssertEqual(drawn, DrawnArea(x: 40, y: 50, width: 16, height: 16))
        framebuffer.assertGuardsIntact()
        for y in 0..<framebuffer.height {
            for x in 0..<framebuffer.width {
                let inside = x >= 40 && x < 56 && y >= 50 && y < 66
                let wanted = inside ? expected(x - 40 + 16, y - 50 + 16) : GuardedFramebuffer.untouched
                if framebuffer[x, y] != wanted {
                    return XCTFail("pixel (\(x), \(y)) is \(hex32(framebuffer[x, y])), expected \(hex32(wanted))")
                }
            }
        }
    }

    func testCacheColorTableExample() {
        // 4.2.3: the annotation labels the four bytes R G B P, but they are blue, green, red, pad (TS_COLOR_QUAD): entry 1 of
        // the Windows default palette is dark red, entry 4 dark blue, entry 9 sky blue (0xA6CAF0).
        let test = TestDecoder(8)
        test.draw(GuardedFramebuffer(8, 8), 1, TestData.load("cachecolortable"))
        let table = test.decoder.colorTable(0)
        XCTAssertEqual(table.count, 256)
        guard table.count == 256 else {
            return
        }

        XCTAssertEqual(table[0], TestData.rgb(0, 0, 0))
        XCTAssertEqual(table[1], TestData.rgb(0x80, 0, 0))
        XCTAssertEqual(table[3], TestData.rgb(0x80, 0x80, 0))
        XCTAssertEqual(table[4], TestData.rgb(0, 0, 0x80))
        XCTAssertEqual(table[9], TestData.rgb(0xA6, 0xCA, 0xF0))
        XCTAssertEqual(table[255], TestData.rgb(0xFF, 0xFF, 0xFF))

        // An 8-bit cached bitmap drawn with table 0: index 1 is dark red, not the session's grey.
        let cache: [UInt8] = [0x03, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x01, 0x08, 0x04, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x01]
        let memBlt: [UInt8] = [0x09, 0x0D, 0xFF, 0x01, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x04, 0x00, 0x01, 0x00, 0xCC, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let framebuffer = GuardedFramebuffer(8, 8)
        XCTAssertNotNil(test.draw(framebuffer, 2, TestData.concat(cache, memBlt)))
        framebuffer.assertOnly(2, 2, 4, 1, TestData.rgb(0x80, 0, 0), "MemBlt through colour table 0")
    }

    func testCacheGlyphExamplesAndTheirText() {
        // 4.2.4: three glyphs into cache 7; 4.2.5: one more in the compact encoding.
        let test = TestDecoder()
        test.draw(GuardedFramebuffer(8, 8), 2, TestData.concat(TestData.load("cacheglyph"), TestData.load("cacheglyph2")))
        let glyphs = test.decoder.glyphs
        assertGlyph(glyphs.get(7, 49), 0, -8, 5, 8, [0xC0, 0xC0, 0xC0, 0xC0, 0xC0, 0xC0, 0xC0, 0xF8])
        assertGlyph(glyphs.get(7, 50), 0, -6, 6, 8, [0x7C, 0xCC, 0xCC, 0xCC, 0xCC, 0x7C, 0x0C, 0x78])
        assertGlyph(glyphs.get(7, 51), 0, -8, 7, 8, [0x7C, 0xC6, 0xC6, 0xC6, 0xC6, 0xC6, 0xC6, 0x7C])
        assertGlyph(glyphs.get(7, 52), 0, -9, 3, 3, [0xA0, 0xA0, 0xA0])

        // "LgO" with a GlyphIndex: cache 7, horizontal, deltas 0, 7 and 8 from (10, 20), text colour 0x102030, background
        // rectangle (0, 0) to (99, 29), no opaque rectangle.
        let text: [UInt8] = [
            0x09, 0x1B, 0xD3, 0x03, 0x38,
            0x07, 0x03, 0x30, 0x20, 0x10,
            0x00, 0x00, 0x00, 0x00, 0x63, 0x00, 0x1D, 0x00,
            0x0A, 0x00, 0x14, 0x00,
            0x06, 0x31, 0x00, 0x32, 0x07, 0x33, 0x08,
        ]
        let framebuffer = GuardedFramebuffer(100, 30)
        XCTAssertNotNil(test.draw(framebuffer, 1, text))
        var expected = [UInt32](repeating: GuardedFramebuffer.untouched, count: 100 * 30)
        func paint(_ left: Int, _ top: Int, _ glyph: Glyph?) {
            guard let glyph else {
                return XCTFail("no glyph")
            }

            for y in 0..<glyph.height {
                for x in 0..<glyph.width where glyph.bits[y * glyph.stride + x / 8] & (0x80 >> UInt8(x % 8)) != 0 {
                    expected[(top + y) * 100 + left + x] = TestData.rgb(0x30, 0x20, 0x10)
                }
            }
        }

        paint(10, 12, glyphs.get(7, 49))
        paint(17, 14, glyphs.get(7, 50))
        paint(25, 12, glyphs.get(7, 51))
        framebuffer.assertGuardsIntact()
        XCTAssertEqual(framebuffer.snapshot(), expected)
    }

    private func assertGlyph(_ glyph: Glyph?, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ bits: [UInt8],
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let glyph else {
            return XCTFail("no glyph", file: file, line: line)
        }

        XCTAssertEqual([glyph.x, glyph.y, glyph.width, glyph.height], [x, y, width, height], file: file, line: line)
        XCTAssertEqual(glyph.bits, bits, file: file, line: line)
    }
}

import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Orders.Tests/RobustnessTests.cs.
//
// Everything in an orders update comes from the server. Whatever it sends - cut short, made up, or bent to point outside
// the framebuffer and the caches - nothing may trap, no byte outside the framebuffer may be written, and what is reported
// as drawn lies inside the framebuffer.
final class RobustnessTests: XCTestCase {
    private static let examples = [
        "dstblt", "patblt", "opaquerect", "multiopaquerect", "scrblt", "memblt", "lineto", "glyphindex1", "glyphindex2",
        "cachebitmap", "cachebitmap2", "cachecolortable", "cacheglyph", "cacheglyph2",
    ]

    // All examples in one update, the caches first so that the primary orders find something. Two dumps need their known
    // slips mended to be whole orders: OpaqueRect gets the field flag for its Blue byte, ScrBlt the high byte of nYSrc.
    private static func stream() -> (bytes: [UInt8], count: Int) {
        let order = ["cachebitmap", "cachebitmap2", "cachecolortable", "cacheglyph", "cacheglyph2", "dstblt", "patblt",
                     "opaquerect", "multiopaquerect", "scrblt", "memblt", "lineto", "glyphindex1", "glyphindex2"]
        let bytes = order.flatMap { name -> [UInt8] in
            var bytes = TestData.load(name)
            switch name {
            case "opaquerect": bytes[2] = 0x7C
            case "scrblt": bytes.append(0x00)
            default: break
            }

            return bytes
        }

        return (bytes, order.count)
    }

    func testTheWholeStreamDecodesCompletely() {
        let test = TestDecoder(16)
        let framebuffer = GuardedFramebuffer(800, 600)
        let (bytes, count) = RobustnessTests.stream()
        XCTAssertNotNil(test.draw(framebuffer, count, bytes))
        XCTAssertEqual(test.decoder.totalSummary(),
                       "DstBlt x1, PatBlt x1, ScrBlt x1, LineTo x1, OpaqueRect x1, MemBlt x1, MultiOpaqueRect x1, GlyphIndex x2, "
                           + "CacheColorTable x1, CacheBitmapCompressed x1, CacheGlyph x2, CacheBitmapCompressedRev2 x1")

        // What the examples themselves leave undrawable, and nothing else.
        let expected = ["cached brush", "offscreen", "binary raster operation 0", "glyph that was never sent", "fragment that was never sent"]
        XCTAssertEqual(test.log.map { line in expected.first { line.contains($0) } ?? line }, expected)
    }

    func testEveryExampleCutShortAtEveryLength() {
        for name in RobustnessTests.examples {
            let bytes = TestData.load(name)
            for depth in [8, 16, 32] {
                for length in 0...bytes.count {
                    if !check(TestDecoder(depth), GuardedFramebuffer(64, 48), 1, Array(bytes[0..<length]), "\(name) cut to \(length)") {
                        return
                    }
                }
            }
        }
    }

    func testTheWholeStreamCutShortAtEveryLength() {
        let (bytes, count) = RobustnessTests.stream()
        let test = TestDecoder(16)
        for length in 0...bytes.count {
            // One decoder for all: whatever a broken update leaves in the history must not trip the next one.
            if !check(test, GuardedFramebuffer(800, 600), count, Array(bytes[0..<length]), "stream cut to \(length)") {
                return
            }
        }
    }

    func testRandomBuffers() {
        var random = SeededRandom(seed: 20_261_116)
        let depths = [8, 15, 16, 24, 32]
        var test = TestDecoder(32)
        let framebuffer = GuardedFramebuffer(64, 48)
        for i in 0..<100_000 {
            if i % 2000 == 0 {
                test = TestDecoder(depths[random.next(depths.count)])
            }

            var bytes = random.bytes(random.next(0, 300))

            // Random bytes rarely look like an order; steer the control bytes toward the kinds there are.
            if bytes.count > 1 && random.next(3) != 0 {
                switch random.next(4) {
                case 0: bytes[0] = UInt8(0x09 | random.next(8) << 4)
                case 1: bytes[0] = 0x03
                case 2: bytes[0] = UInt8(random.next(64) << 2 | 0x02)
                default: bytes[0] = UInt8(0x01 | random.next(0x80) << 1)
                }

                bytes[1] = UInt8([0x00, 0x01, 0x02, 0x09, 0x0A, 0x0D, 0x0E, 0x12, 0x1B, random.next(256)][random.next(10)])
            }

            if !check(test, framebuffer, random.next(0, 20), bytes, "random buffer \(i)") {
                return
            }
        }
    }

    func testMutatedStreams() {
        var random = SeededRandom(seed: 4242)
        let (original, count) = RobustnessTests.stream()
        var test = TestDecoder(16)
        var framebuffer = GuardedFramebuffer(800, 600)
        var complete = 0
        for i in 0..<50_000 {
            var bytes = original
            let changes = random.next(1, 8)
            for _ in 0..<changes {
                let at = random.next(bytes.count)
                switch random.next(3) {
                case 0: bytes[at] = UInt8(random.next(256))
                case 1: bytes[at] ^= UInt8(1 << random.next(8))
                default: bytes[at] = random.next(2) == 0 ? 0xFF : 0x00
                }
            }

            if !check(test, framebuffer, count, bytes, "mutated stream \(i)") {
                return
            }

            if test.decoder.takeSummary().contains("GlyphIndex x2") {
                complete += 1
            }

            if i % 5000 == 0 {
                test = TestDecoder([8, 15, 16, 24, 32][random.next(5)])
                framebuffer = GuardedFramebuffer(800, 600)
            }
        }

        // Most mutations leave the stream readable to its end, so the orders deep in it are exercised too.
        XCTAssertGreaterThan(complete, 25000, "only \(complete) mutated streams were read to their end")
    }

    func testHostileValuesAreRefusedOrClipped() {
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(32, 32)

        // Cache Bitmap revision 2, uncompressed: an entry beyond the announced 600, a cache that was never announced, a
        // bitmap far larger than the cache's tiles.
        check(test, framebuffer, 1, cacheBitmap(0, 0x7FFE, 8, 8), "entry beyond the cache")
        check(test, framebuffer, 1, cacheBitmap(5, 1, 8, 8), "cache never announced")
        check(test, framebuffer, 1, cacheBitmap(0, 1, 64, 64), "bitmap larger than its tiles")
        XCTAssertNil(test.decoder.bitmaps.get(0, 1))
        XCTAssertNil(test.decoder.bitmaps.get(5, 1))
        check(test, framebuffer, 1, cacheBitmap(2, 1023, 64, 64), "the last entry of the largest cache")
        XCTAssertNotNil(test.decoder.bitmaps.get(2, 1023))
        XCTAssertNil(test.decoder.bitmaps.get(2, 1024))

        // MemBlt and ScrBlt whose sources lie far outside: nothing is drawn.
        let memBlt: [UInt8] = [0x09, 0x0D, 0xFF, 0x01, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x7F, 0xFF, 0x7F, 0xCC, 0x00, 0x80, 0x00, 0x80, 0xFF, 0x03]
        XCTAssertFalse(check(test, framebuffer, 1, memBlt, "MemBlt from far outside its bitmap", drawn: true))
        let scrBlt: [UInt8] = [0x09, 0x02, 0x7F, 0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0x7F, 0xCC, 0xFF, 0x7F, 0xFF, 0x7F]
        XCTAssertFalse(check(test, framebuffer, 1, scrBlt, "ScrBlt from far outside the screen", drawn: true))

        // Rectangles of the largest and the most negative size, bounds of any kind.
        check(test, framebuffer, 1, [0x09, 0x0A, 0x7F, 0x00, 0x80, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3], "OpaqueRect with negative sizes")
        check(test, framebuffer, 1, [0x0D, 0x0A, 0x7F, 0x0F, 0xFF, 0x7F, 0xFF, 0x7F, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0x7F,
                                     1, 2, 3], "OpaqueRect with inverted bounds")

        // A line across the whole coordinate space.
        let lineTo: [UInt8] = [0x09, 0x09, 0xFF, 0x03, 0x01, 0x00, 0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x0D, 0x00, 0x01, 0xFF,
                               0xFF, 0xFF]
        XCTAssertTrue(check(test, framebuffer, 1, lineTo, "LineTo corner to corner", drawn: true))

        // MultiOpaqueRect claiming 255 rectangles; a list longer than any valid one.
        check(test, framebuffer, 1, [0x09, 0x12, 0xFF, 0x01, 0, 0, 0, 0, 1, 0, 1, 0, 1, 2, 3, 0xFF, 0x02, 0x00, 0x00, 0x00], "MultiOpaqueRect with 255 rectangles")
        XCTAssertTrue(test.log.contains { $0.contains("MultiOpaqueRect") })
        let longList = TestData.concat([0x09, 0x12, 0x80, 0x01, 0x04, 0x00, 0x10], [UInt8](repeating: 0, count: 0x1000))
        check(test, framebuffer, 1, longList, "MultiOpaqueRect with a 4096-byte list")

        // Glyphs: larger than any glyph cell, a cache id beyond the sixteen kept; a colour table of 255 colours.
        check(test, framebuffer, 1, TestData.concat([0x03, 0x05, 0x20, 0x00, 0x00, 0x03, 0x00, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01],
                                                    [UInt8](repeating: 0, count: 8192)), "a glyph of 256 x 256")
        XCTAssertNil(test.decoder.glyphs.get(0, 1))
        check(test, framebuffer, 1, [0x03, 0x02, 0x00, 0x2F, 0x01, 0x03, 0x09, 0x00, 0x00, 0x08, 0x01, 0xFF, 0x00, 0x00, 0x00], "glyph cache 15")
        XCTAssertNotNil(test.decoder.glyphs.get(15, 9))
        check(test, framebuffer, 1, TestData.concat([0x03, 0xF8, 0x03, 0x00, 0x00, 0x01, 0x00, 0xFF, 0x00], [UInt8](repeating: 0, count: 1020)),
              "a colour table of 255 colours")
        XCTAssertTrue(test.decoder.colorTable(0).isEmpty)

        // Secondary orders longer than their update, or of negative length.
        XCTAssertFalse(check(test, framebuffer, 2, [0x03, 0x00, 0x10, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00], "secondary order too long", drawn: true))
        XCTAssertFalse(check(test, framebuffer, 2, [0x03, 0xF0, 0xFF, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00], "secondary order of negative length", drawn: true))
        framebuffer.assertGuardsIntact()
    }

    func testAFramebufferSmallerThanItsSizeIsNotDrawnOn() {
        // Width and height that the buffer cannot hold: the orders are read (the cache fills), nothing is drawn.
        let test = TestDecoder(16)
        let framebuffer = GuardedFramebuffer(16, 16)
        let (bytes, count) = RobustnessTests.stream()
        XCTAssertNil(test.decoder.decode(count: count, orders: bytes, framebuffer: framebuffer.pixels, width: 800, height: 600, palette: test.palette))
        XCTAssertNotNil(test.decoder.bitmaps.get(1, BitmapCache.waitingListIndex))
        XCTAssertTrue(framebuffer.isAllUntouched)
        framebuffer.assertGuardsIntact()
        XCTAssertNil(test.decoder.decode(count: count, orders: bytes, framebuffer: framebuffer.pixels, width: -5, height: 16, palette: test.palette))
    }

    // (Swift only.) A framebuffer that is not 4-byte aligned cannot be seen as UInt32 pixels: the orders are read, nothing is
    // drawn - never a trap.
    func testAnUnalignedFramebufferIsNotDrawnOn() {
        let test = TestDecoder(16)
        var memory = [UInt8](repeating: 0, count: 64 * 48 * 4 + 1)
        let (bytes, count) = RobustnessTests.stream()
        let drawn = memory.withUnsafeMutableBytes { buffer in
            test.decoder.decode(count: count, orders: bytes, framebuffer: UnsafeMutableRawBufferPointer(rebasing: buffer[1...]), width: 64, height: 48,
                                palette: test.palette)
        }

        XCTAssertNil(drawn)
        XCTAssertNotNil(test.decoder.bitmaps.get(1, BitmapCache.waitingListIndex))
        XCTAssertTrue(memory.allSatisfy { $0 == 0 })
    }

    /// Cache Bitmap (revision 2), uncompressed, 32 bits.
    private func cacheBitmap(_ cacheId: Int, _ index: Int, _ width: Int, _ height: Int) -> [UInt8] {
        func unsigned2(_ value: Int) -> [UInt8] { value < 0x80 ? [UInt8(value)] : [UInt8(0x80 | value >> 8), UInt8(value & 0xFF)] }
        let data = [UInt8](repeating: 0, count: width * height * 4)
        var body: [UInt8] = []
        body += unsigned2(width)
        body += unsigned2(height)
        body += [UInt8(0x80 | data.count >> 16), UInt8((data.count >> 8) & 0xFF), UInt8(data.count & 0xFF)]
        body += unsigned2(index)
        body += data
        let length = body.count - 7
        let extraFlags = cacheId | 6 << 3
        return TestData.concat([0x03, UInt8(length & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(extraFlags & 0xFF), UInt8(extraFlags >> 8), 0x04], body)
    }

    /// Decodes and checks; false when the test failed (or, with `drawn`, the result: whether something was drawn).
    @discardableResult
    private func check(_ test: TestDecoder, _ framebuffer: GuardedFramebuffer, _ count: Int, _ bytes: [UInt8], _ what: String, drawn: Bool = false,
                       file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let area = test.draw(framebuffer, count, bytes)
        if let problem = framebuffer.guardsProblem(what) {
            XCTFail(problem, file: file, line: line)
            return false
        }

        if let area, !(area.x >= 0 && area.y >= 0 && area.width > 0 && area.height > 0 && area.x + area.width <= framebuffer.width
                        && area.y + area.height <= framebuffer.height) {
            XCTFail("\(what): drawn area \(area) outside the framebuffer", file: file, line: line)
            return false
        }

        return drawn ? area != nil : true
    }
}

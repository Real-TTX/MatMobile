import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/PointerTests.cs.
final class PointerTests: XCTestCase {
    private func decode(_ bitsPerPixel: Int, _ width: Int, _ height: Int, _ xorMask: [UInt8], _ andMask: [UInt8] = [], _ palette: [UInt32]? = nil) -> [UInt8]? {
        PointerDecoder.decode(xorBitsPerPixel: bitsPerPixel, width: width, height: height, xorMask: xorMask, andMask: andMask, palette: palette)
    }

    // The vectors of TestData/pointers.bin.xz carry what FreeRDP's freerdp_image_copy_from_pointer_data makes of the masks,
    // as RGBA.
    //
    // At 1, 24 and 32 bits the pictures are FreeRDP's byte for byte. At 8 and 16 bits one case is decided differently on
    // purpose: a pixel whose AND bit is set and whose colour is neither black nor white. FreeRDP makes it transparent at 24
    // bits but draws the colour at 8 and 16; here it is transparent at every depth without alpha of its own - the AND bit
    // says "keep the screen", and what a server leaves in the XOR mask under it is not meant to be seen. No vector but the
    // "noise" ones has such pixels.
    func testEveryVectorDecodesToThePictureOfFreeRdp() {
        var counts: [String: Int] = [:]
        var decidedDifferently = 0
        for vector in Vectors.pointers {
            guard let pixels = decode(vector.bitsPerPixel, vector.width, vector.height, vector.data, vector.mask, vector.palette) else {
                return XCTFail(vector.name + ": not decoded")
            }

            XCTAssertEqual(pixels.count, vector.expected.count, vector.name)
            let andStride = (vector.width + 15) / 16 * 2
            var i = 0
            while i < pixels.count {
                defer { i += 4 }
                let x = i / 4 % vector.width
                let y = i / 4 / vector.width
                let actual = pixels[i..<(i + 4)]
                let freerdp = vector.expected[i..<(i + 4)]
                if actual.elementsEqual(freerdp) {
                    continue
                }

                // The one case: AND bit set (bottom-up mask), FreeRDP shows an opaque colour that is neither black nor white,
                // at 8 or 16 bits.
                let andBit = vector.mask[(vector.height - 1 - y) * andStride + (x >> 3)] & (0x80 >> UInt8(x & 7)) != 0
                let rgb = Array(freerdp.prefix(3))
                let colour = freerdp[freerdp.startIndex + 3] == 0xFF && rgb != [0, 0, 0] && rgb != [255, 255, 255]
                if [8, 16].contains(vector.bitsPerPixel) && andBit && colour && vector.name.contains("/noise/") {
                    if !actual.elementsEqual([0, 0, 0, 0]) {
                        return XCTFail("\(vector.name): pixel (\(x), \(y)) is \(hex(actual)), expected transparent")
                    }

                    decidedDifferently += 1
                    continue
                }

                return XCTFail("\(vector.name): pixel (\(x), \(y)) is \(hex(actual)), FreeRDP has \(hex(freerdp))")
            }

            counts[vector.group, default: 0] += 1
        }

        for (group, count) in counts.sorted(by: { $0.key < $1.key }) {
            print(group.padding(toLength: 20, withPad: " ", startingAt: 0), count)
        }

        print("all".padding(toLength: 20, withPad: " ", startingAt: 0), Vectors.pointers.count)
        print("\(decidedDifferently) pixels under the AND mask transparent where FreeRDP draws a colour")
        XCTAssertGreaterThan(Vectors.pointers.count, 100)
        XCTAssertGreaterThan(decidedDifferently, 0)
    }

    func testEveryVectorCutAtEveryLengthIsRefusedOrComplete() {
        let failures = Failures()
        let decodes = Counter()
        let vectors = Vectors.pointers.filter { $0.data.count < 40000 }
        DispatchQueue.concurrentPerform(iterations: vectors.count) { index in
            let vector = vectors[index]
            // Both masks have exactly the length the size asks for: anything shorter is refused - except an AND mask of no
            // length at all, which means there is none.
            let empty: [UInt8] = []
            for length in 0..<vector.data.count
            where PointerDecoder.decode(xorBitsPerPixel: vector.bitsPerPixel, width: vector.width, height: vector.height, xorMask: vector.data[0..<length],
                                        andMask: vector.mask, palette: vector.palette) != nil {
                return failures.add("\(vector.name): an XOR mask cut to \(length) bytes was decoded")
            }

            for length in 1..<max(1, vector.mask.count)
            where PointerDecoder.decode(xorBitsPerPixel: vector.bitsPerPixel, width: vector.width, height: vector.height, xorMask: vector.data,
                                        andMask: vector.mask[0..<length], palette: vector.palette) != nil {
                return failures.add("\(vector.name): an AND mask cut to \(length) bytes was decoded")
            }

            if PointerDecoder.decode(xorBitsPerPixel: vector.bitsPerPixel, width: vector.width, height: vector.height, xorMask: vector.data,
                                     andMask: empty, palette: vector.palette) == nil {
                failures.add("\(vector.name): not decoded without an AND mask")
            }

            decodes.add(vector.data.count + vector.mask.count)
        }

        failures.report()
        print("\(decodes.value) truncated masks")
        XCTAssertGreaterThan(decodes.value, 100_000)
    }

    func testRandomMasksNeverTrap() {
        var random = SeededRandom(seed: 384)
        let depths = [0, 1, 2, 4, 8, 15, 16, 24, 32, 33, -1, 1000]
        let palette = (0..<256).map { _ in UInt32(random.next(Int(Int32.max))) | 0xFF00_0000 }
        var decoded = 0
        for round in 0..<50000 {
            let depth = depths[random.next(depths.count)]
            let width = random.next(10) == 0 ? random.next(-5, 70000) : random.next(0, 40)
            let height = random.next(10) == 0 ? random.next(-5, 70000) : random.next(0, 40)
            // The lengths the size asks for, give or take two bytes.
            let xorCount = random.next(3) == 0 ? random.next(0, 6000) : min(max((width * max(depth, 0) + 15) / 16 * 2 * height + random.next(-2, 3), 0), 100000)
            let andCount = random.next(3) == 0 ? random.next(0, 200) : min(max((width + 15) / 16 * 2 * height + random.next(-2, 3), 0), 100000)
            let xorMask = random.bytes(xorCount)
            let andMask = random.bytes(andCount)
            let colors: [UInt32]?
            switch random.next(4) {
            case 0: colors = nil
            case 1: colors = Array(palette[0..<random.next(0, 256)])
            default: colors = palette
            }

            if let pixels = decode(depth, width, height, xorMask, andMask, colors) {
                if pixels.count != width * height * 4 {
                    return XCTFail("round \(round): \(depth) bits, \(width)x\(height): \(pixels.count) bytes")
                }

                decoded += 1
            }
        }

        print("50000 random pointers, \(decoded) decoded to some picture")
        XCTAssertGreaterThan(decoded, 1000)
    }

    // The examples of MS-RDPBCGR 2.2.9.1.1.4.4: a scan line of the XOR mask of a 3 x 3 pointer at 24 bits has 10 bytes, a
    // scan line of the AND mask of a 7 x 7 pointer has 2.
    func testScanLinesArePaddedToTwoBytes() {
        var xorMask = [UInt8](repeating: 0, count: 30)
        var andMask = [UInt8](repeating: 0, count: 6)
        for line in 0..<3 {
            for x in 0..<3 {
                // blue = column, green = line of the mask (counted from the bottom of the picture), red = 0x80
                xorMask[line * 10 + x * 3] = UInt8(x + 1)
                xorMask[line * 10 + x * 3 + 1] = UInt8(line + 1)
                xorMask[line * 10 + x * 3 + 2] = 0x80
            }

            // the padding byte is not zero: it must not show up anywhere
            xorMask[line * 10 + 9] = 0xEE
            andMask[line * 2 + 1] = 0xFF
        }

        guard let pixels = decode(24, 3, 3, xorMask, andMask) else {
            return XCTFail("not decoded")
        }

        for y in 0..<3 {
            for x in 0..<3 {
                // bottom-up: the first line of the mask is the last row of the picture
                XCTAssertEqual(Array(pixels[((y * 3 + x) * 4)..<((y * 3 + x) * 4 + 4)]), [0x80, UInt8(3 - y), UInt8(x + 1), 0xFF])
            }
        }

        XCTAssertNil(decode(24, 3, 3, Array(xorMask[0..<29]), andMask))
        XCTAssertNil(decode(24, 3, 3, xorMask, Array(andMask[0..<5])))
        XCTAssertNotNil(decode(1, 7, 7, [UInt8](repeating: 0, count: 14), [UInt8](repeating: 0, count: 14)))
        XCTAssertNil(decode(1, 7, 7, [UInt8](repeating: 0, count: 13), [UInt8](repeating: 0, count: 14)))
    }

    // The four combinations of a monochrome pointer: AND 0 / XOR 0 black, AND 0 / XOR 1 white, AND 1 / XOR 0 transparent,
    // AND 1 / XOR 1 inverting. Both masks top-down, the leftmost pixel in the highest bit.
    func testAMonochromePointerIsTopDownAndItsInvertingPixelsBecomeAChecker() {
        // 4 x 2; first line: black, white, transparent, inverting; second line: all inverting
        let xorMask: [UInt8] = [0b0101_0000, 0, 0b1111_0000, 0]
        let andMask: [UInt8] = [0b0011_0000, 0, 0b1111_0000, 0]
        XCTAssertEqual(decode(1, 4, 2, xorMask, andMask), [
            0, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 0, 0, 0, 0, 255,
            0, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255, 255, 255, 255, 255,
        ])
    }

    // The checker starts with white at the top-left corner and is opaque: an inverting pixel has to be visible on any
    // background.
    func testWhiteUnderTheAndMaskInvertsAndBecomesAChecker() {
        for bitsPerPixel in [1, 4, 8, 16, 24, 32] {
            let size = 5
            let xorStride = (size * bitsPerPixel + 15) / 16 * 2
            var xorMask = [UInt8](repeating: 0xFF, count: xorStride * size)
            if bitsPerPixel == 16 {
                // 5-5-5: the sixteenth bit is not part of the colour, white is white without it
                var i = 1
                while i < xorMask.count {
                    xorMask[i] = 0x7F
                    i += 4
                }
            }

            let andMask = [UInt8](repeating: 0xFF, count: 2 * size)
            var palette = [UInt32](repeating: 0, count: 256)
            palette[255] = 0xFFFF_FFFF
            palette[15] = 0xFFFF_FFFF
            guard let pixels = decode(bitsPerPixel, size, size, xorMask, andMask, palette) else {
                XCTFail("\(bitsPerPixel) bits: not decoded")
                continue
            }

            for y in 0..<size {
                for x in 0..<size {
                    let value: UInt8 = (x + y) & 1 == 0 ? 255 : 0
                    XCTAssertEqual(Array(pixels[((y * size + x) * 4)..<((y * size + x) * 4 + 4)]), [value, value, value, 255], "\(bitsPerPixel) bits")
                }
            }
        }
    }

    // Without alpha of its own a shape is transparent wherever the AND bit is set, whatever the XOR mask has there (unless it
    // is white). With 32 bits the XOR mask decides, and only black under the mask is nothing.
    func testAColourUnderTheAndMask() {
        for bitsPerPixel in [4, 8, 16, 24, 32] {
            // one pixel: red (palette entry 9), AND bit set
            let xorMask: [UInt8]
            switch bitsPerPixel {
            case 4: xorMask = [0x90, 0]
            case 8: xorMask = [9, 0]
            case 16: xorMask = [0x00, 0x7C]
            case 24: xorMask = [0, 0, 0xFF, 0]
            default: xorMask = [0, 0, 0xFF, 0xFF]
            }

            var palette = [UInt32](repeating: 0, count: 256)
            palette[9] = 0xFFFF_0000
            let masked = decode(bitsPerPixel, 1, 1, xorMask, [0x80, 0], palette)
            let plain = decode(bitsPerPixel, 1, 1, xorMask, [0x00, 0], palette)
            XCTAssertEqual(plain, [255, 0, 0, 255], "\(bitsPerPixel) bits")
            XCTAssertEqual(masked, bitsPerPixel == 32 ? [255, 0, 0, 255] : [0, 0, 0, 0], "\(bitsPerPixel) bits")
        }
    }

    func testThirtyTwoBitsCarryTheirOwnAlpha() {
        // 2 x 1: half-transparent green, then opaque black under the AND mask (nothing)
        let xorMask: [UInt8] = [0x00, 0xFF, 0x00, 0x80, 0x00, 0x00, 0x00, 0xFF]
        XCTAssertEqual(decode(32, 2, 1, xorMask, [0x40, 0]), [0, 255, 0, 0x80, 0, 0, 0, 0])
        XCTAssertEqual(decode(32, 2, 1, xorMask), [0, 255, 0, 0x80, 0, 0, 0, 255])
    }

    // "For 4 bpp, there are two palette indices per byte" (MS-RDPBCGR 2.2.9.1.1.4.5): the left pixel in the high bits.
    // FreeRDP does not decode this depth, so there is no vector for it.
    func testFourBitsAreTwoPaletteIndicesPerByte() {
        let palette: [UInt32] = (0..<16).map { (i: Int) -> UInt32 in
            let red = UInt32(i * 0x11_0000)
            let blue = UInt32((15 - i) * 0x11)
            return 0xFF00_0000 | red | blue
        }

        // 3 x 2, bottom-up: mask lines "1 2 3" and "4 5 6", each padded to two bytes
        let xorMask: [UInt8] = [0x12, 0x3F, 0x45, 0x6F]
        XCTAssertEqual(decode(4, 3, 2, xorMask, [], palette), [
            0x44, 0, 0xBB, 255, 0x55, 0, 0xAA, 255, 0x66, 0, 0x99, 255,
            0x11, 0, 0xEE, 255, 0x22, 0, 0xDD, 255, 0x33, 0, 0xCC, 255,
        ])

        // A palette that does not have the index: malformed.
        XCTAssertNil(decode(4, 3, 2, xorMask, [], Array(palette[0..<6])))

        // No palette at all: the sixteen colours of a 4-bit Windows bitmap.
        XCTAssertEqual(decode(4, 3, 2, [0x56, 0x70, 0x12, 0x30]),
                       [0x80, 0, 0, 255, 0, 0x80, 0, 255, 0x80, 0x80, 0, 255, 0x80, 0, 0x80, 255, 0, 0x80, 0x80, 255, 0xC0, 0xC0, 0xC0, 255])
    }

    func testEightBitsNeedAPaletteThatHasTheIndex() {
        var palette = [UInt32](repeating: 0, count: 256)
        palette[200] = 0xFF10_2030
        XCTAssertEqual(decode(8, 1, 1, [200, 0], [], palette), [0x10, 0x20, 0x30, 255])
        XCTAssertNil(decode(8, 1, 1, [200, 0]))
        XCTAssertNil(decode(8, 1, 1, [200, 0], [], Array(palette[0..<200])))
        XCTAssertNotNil(decode(8, 1, 1, [199, 0], [], Array(palette[0..<200])))
    }

    // A 16-bit XOR mask is 5-5-5, whatever the session's colour depth: the sixteenth bit is ignored and five bits fill eight
    // by repeating their high bits.
    func testSixteenBitsAreFiveFiveFive() {
        for value in stride(from: 0, to: 0x10000, by: 7) {
            let red = (value >> 10) & 0x1F
            let green = (value >> 5) & 0x1F
            let blue = value & 0x1F
            let expected: [UInt8] = [UInt8((red << 3) | (red >> 2)), UInt8((green << 3) | (green >> 2)), UInt8((blue << 3) | (blue >> 2)), 255]
            if decode(16, 1, 1, [UInt8(value & 0xFF), UInt8(value >> 8)]) != expected {
                return XCTFail("0x\(String(value, radix: 16))")
            }
        }
    }

    func testSizesBeyondALargePointerAreRefused() {
        let xorMask = [UInt8](repeating: 0, count: 385 * 4 * 385)
        let andMask = [UInt8](repeating: 0, count: 50 * 385)
        XCTAssertNotNil(decode(32, 384, 384, xorMask, andMask))
        XCTAssertNil(decode(32, 385, 384, xorMask, andMask))
        XCTAssertNil(decode(32, 384, 385, xorMask, andMask))
        XCTAssertNil(decode(32, -1, 4, xorMask, andMask))
        XCTAssertNil(decode(32, 4, -1, xorMask, andMask))
        XCTAssertNil(decode(32, 65535, 65535, xorMask, andMask))
        XCTAssertNil(decode(32, Int(Int32.max), Int(Int32.max), xorMask, andMask))
    }

    func testAShapeWithoutPixelsIsAnEmptyPicture() {
        for (bitsPerPixel, width, height) in [(24, 0, 0), (32, 0, 16), (1, 16, 0)] {
            XCTAssertEqual(decode(bitsPerPixel, width, height, []), [], "\(bitsPerPixel) bits, \(width)x\(height)")
        }
    }

    func testOtherDepthsAreRefused() {
        for bitsPerPixel in [0, 2, 15, 12, 48, -8] {
            XCTAssertNil(decode(bitsPerPixel, 4, 4, [UInt8](repeating: 0, count: 1000), [UInt8](repeating: 0, count: 100), [UInt32](repeating: 0, count: 256)))
            XCTAssertNil(decode(bitsPerPixel, 0, 0, []))
        }
    }
}

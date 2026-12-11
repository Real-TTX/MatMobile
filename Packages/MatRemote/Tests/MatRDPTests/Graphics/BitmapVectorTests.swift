import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/BitmapVectorTests.cs.
//
// The differential tests: every vector in TestData/bitmaps.bin.xz carries the picture FreeRDP's decoder makes of its
// bytes, and the decoder here must make the same picture, byte for byte.
final class BitmapVectorTests: XCTestCase {
    func testEveryVectorDecodesToThePictureOfFreeRdp() {
        var counts: [String: Int] = [:]
        for vector in Vectors.bitmaps {
            let framebuffer = TestFramebuffer(vector.width, vector.height)
            guard framebuffer.decode(vector, 0, 0, vector.width, vector.height) else {
                return XCTFail(vector.name + ": not decoded")
            }

            if let problem = framebuffer.guardsProblem(vector.name) ?? framebuffer.pictureProblem(vector.expected, vector.width, 0, 0, vector.width,
                                                                                                    vector.height, vector.name) {
                return XCTFail(problem)
            }

            counts[vector.group, default: 0] += 1
        }

        for (group, count) in counts.sorted(by: { $0.key < $1.key }) {
            print(group.padding(toLength: 20, withPad: " ", startingAt: 0), count)
        }

        print("all".padding(toLength: 20, withPad: " ", startingAt: 0), Vectors.bitmaps.count)
        XCTAssertGreaterThan(Vectors.bitmaps.count, 2000)
    }

    // The comparison itself: one byte of one pixel that differs is noticed, in every codec.
    func testTheComparisonNoticesASingleByte() {
        for name in ["rle16/encoder/text/64x64", "rle24/encoder/noise/123x45", "planar/encoder/rle/gradient/17x9", "raw8/padded/lines/5x4"] {
            let matching = Vectors.bitmaps.filter { $0.name == name }
            XCTAssertEqual(matching.count, 1, name)
            guard let vector = matching.first else {
                continue
            }

            let framebuffer = TestFramebuffer(vector.width, vector.height)
            XCTAssertTrue(framebuffer.decode(vector, 0, 0, vector.width, vector.height))
            var position = 0
            while position < vector.expected.count {
                var changed = vector.expected
                changed[position] ^= 0x01
                XCTAssertNotNil(framebuffer.pictureProblem(changed, vector.width, 0, 0, vector.width, vector.height, name), "\(name) byte \(position)")
                position += 97
            }
        }
    }

    // A real update: the rectangle is as wide as the picture, the bitmap as wide as the padding makes it, and it lands
    // somewhere in a larger framebuffer. Nothing but the rectangle may change.
    func testOnlyTheDestinationRectangleIsWritten() {
        for vector in Vectors.bitmaps {
            let framebuffer = TestFramebuffer(vector.width + 9, vector.height + 7)
            guard framebuffer.decode(vector, 5, 3, vector.contentWidth, vector.contentHeight) else {
                return XCTFail(vector.name + ": not decoded")
            }

            if let problem = framebuffer.untouchedOutsideProblem(5, 3, vector.contentWidth, vector.contentHeight, vector.name)
                ?? framebuffer.pictureProblem(vector.expected, vector.width, 5, 3, vector.contentWidth, vector.contentHeight, vector.name) {
                return XCTFail(problem)
            }
        }
    }

    // The same data behind a TS_CD_HEADER, as a server sends it to a client that did not ask to have it left out.
    func testTheCompressionHeaderIsSkipped() {
        for vector in Vectors.bitmaps where vector.compressed {
            if vector.data.count > Int(UInt16.max) {
                continue
            }

            var data = [UInt8](repeating: 0, count: vector.data.count + 8 + 3)
            data[2] = UInt8(vector.data.count & 0xFF)
            data[3] = UInt8(vector.data.count >> 8)
            let scanWidth = vector.width * ((vector.bitsPerPixel + 7) / 8)
            data[4] = UInt8(truncatingIfNeeded: scanWidth)
            data[5] = UInt8(truncatingIfNeeded: scanWidth >> 8)
            data.replaceSubrange(8..<(8 + vector.data.count), with: vector.data)

            // Three bytes follow the compressed data that the header does not count: they are not part of it.
            for i in (8 + vector.data.count)..<data.count {
                data[i] = 0xF5
            }

            let framebuffer = TestFramebuffer(vector.width, vector.height)
            let ok = data.withUnsafeBytes { framebuffer.decode(vector, $0, 0, 0, vector.width, vector.height, header: true) }
            guard ok else {
                return XCTFail(vector.name + ": not decoded")
            }

            if let problem = framebuffer.pictureProblem(vector.expected, vector.width, 0, 0, vector.width, vector.height, vector.name) {
                return XCTFail(problem)
            }
        }
    }

    // FreeRDP expands the six bits of green at 16 bits per pixel as (g << 2) + (g >> 3), which is not bit replication and
    // brightens green by up to 4. The vectors therefore carry two pictures: FreeRDP's decoding expanded by bit replication
    // (the expected one) and FreeRDP's own expansion. This pins the difference down: red and blue are identical, and green
    // differs by exactly the two formulas.
    func testSixteenBitPicturesDifferFromFreeRdpOnlyInTheExpansionOfGreen() {
        var vectors = 0
        for vector in Vectors.bitmaps where vector.bitsPerPixel == 16 {
            guard let reference = vector.reference else {
                return XCTFail(vector.name + ": no reference")
            }

            let framebuffer = TestFramebuffer(vector.width, vector.height)
            XCTAssertTrue(framebuffer.decode(vector, 0, 0, vector.width, vector.height))
            let pixels = framebuffer.bytes
            var i = 0
            while i < pixels.count {
                let green = Int(pixels[i + 1] >> 2)
                if (green << 2 | green >> 4) != Int(pixels[i + 1]) || min(255, (green << 2) + (green >> 3)) != Int(reference[i + 1])
                    || reference[i] != pixels[i] || reference[i + 2] != pixels[i + 2] || pixels[i + 3] != 0xFF {
                    return XCTFail("\(vector.name): pixel \(i / 4) is \(hex(pixels[i..<(i + 4)])), FreeRDP has \(hex(reference[i..<(i + 4)]))")
                }

                i += 4
            }

            vectors += 1
        }

        XCTAssertGreaterThan(vectors, 100)
    }

    // The six streams of the IronRDP project come with the pictures IronRDP expects of them: a third opinion, and it
    // agrees with FreeRDP and with the decoder here.
    func testTheStreamsOfIronRdpDecodeToThePicturesIronRdpExpects() {
        let vectors = Vectors.bitmaps.filter { $0.group == "planar/ironrdp" }
        XCTAssertEqual(vectors.count, 6)
        for vector in vectors {
            guard let reference = vector.reference else {
                return XCTFail(vector.name + ": no reference")
            }

            let framebuffer = TestFramebuffer(vector.width, vector.height)
            XCTAssertTrue(framebuffer.decode(vector, 0, 0, vector.width, vector.height), vector.name)
            framebuffer.assertPicture(reference, vector.width, 0, 0, vector.width, vector.height, vector.name)
        }
    }

    // The destination rectangle hangs over every edge and every corner of the framebuffer, lies outside it altogether, and
    // is smaller than the bitmap: what is visible must be the right part of the picture, and nothing else may be written.
    func testTheRectangleIsClippedAtEveryEdgeOfTheFramebuffer() {
        let failures = Failures()
        let checked = Counter()
        // Every codec and mode, but not every picture of it: the placements multiply the work. (The C# takes a third by
        // the randomised string hash of .NET; here by FNV-1a of the name, the same third every run.)
        let chosen = Vectors.bitmaps.filter { $0.width <= 200 && fnv1a($0.name) % 3 == 0 }
        DispatchQueue.concurrentPerform(iterations: chosen.count) { index in
            let vector = chosen[index]
            let width = vector.width
            let height = vector.height
            let framebufferWidth = width + 2
            let framebufferHeight = height + 2
            let framebuffer = TestFramebuffer(framebufferWidth, framebufferHeight)
            let halfWidth = max(1, width / 2)
            let halfHeight = max(1, height / 2)
            let placements = [
                (-halfWidth, 1), (framebufferWidth - halfWidth, 1), (1, -halfHeight), (1, framebufferHeight - halfHeight),
                (-halfWidth, -halfHeight), (framebufferWidth - halfWidth, -halfHeight),
                (-halfWidth, framebufferHeight - halfHeight), (framebufferWidth - halfWidth, framebufferHeight - halfHeight),
                (-1, -1), (framebufferWidth - 1, framebufferHeight - 1),
                (-width, 0), (0, -height), (framebufferWidth, 0), (0, framebufferHeight), (-30000, -30000), (30000, 30000),
            ]

            for (left, top) in placements {
                // The whole bitmap, and a rectangle that shows only a part of it.
                for (rectangleWidth, rectangleHeight) in [(width, height), (halfWidth, halfHeight)] {
                    let what = "\(vector.name) at (\(left), \(top)), rectangle \(rectangleWidth)x\(rectangleHeight)"
                    framebuffer.clear()
                    guard framebuffer.decode(vector, left, top, rectangleWidth, rectangleHeight) else {
                        return failures.add(what + ": not decoded")
                    }

                    if let problem = framebuffer.untouchedOutsideProblem(left, top, rectangleWidth, rectangleHeight, what)
                        ?? framebuffer.pictureProblem(vector.expected, vector.width, left, top, rectangleWidth, rectangleHeight, what) {
                        return failures.add(problem)
                    }

                    checked.add(1)
                }
            }
        }

        failures.report()
        print("\(checked.value) placements")
        XCTAssertGreaterThan(checked.value, 10000)
    }

    // A rectangle larger than its bitmap gets the pixels there are and nothing more.
    func testARectangleLargerThanTheBitmapShowsTheBitmap() {
        guard let vector = Vectors.bitmaps.first(where: { $0.name == "rle24/encoder/gradient/17x9" }) else {
            return XCTFail("no vector rle24/encoder/gradient/17x9")
        }

        let framebuffer = TestFramebuffer(64, 32)
        XCTAssertTrue(framebuffer.decode(vector, 4, 4, 50, 20))
        framebuffer.assertUntouchedOutside(4, 4, vector.width, vector.height, vector.name)
        framebuffer.assertPicture(vector.expected, vector.width, 4, 4, vector.width, vector.height, vector.name)
    }
}

/// FNV-1a of a string's UTF-8, for choosing vectors the same way every run.
func fnv1a(_ text: String) -> UInt32 {
    var hash: UInt32 = 2_166_136_261
    for byte in text.utf8 {
        hash = (hash ^ UInt32(byte)) &* 16_777_619
    }

    return hash
}

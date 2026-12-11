import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Orders.Tests/RasterOperationTests.cs.
//
// Raster operations: the ternary operation index as a truth table, checked against the Boolean functions the specification
// lists for it (MS-RDPEGDI 2.2.2.2.1.1.1.7); then all 256 of them through every order that takes one, the fast paths
// included, against that truth table pixel by pixel.
final class RasterOperationTests: XCTestCase {
    private static let patternRows = [0x81, 0xCC, 0x33, 0xF0, 0x0F, 0xAA, 0x55, 0x7E]

    // A sample of the specification's table, in its Reverse Polish Notation.
    private static let table: [(Int, String)] = [
        (0x00, "0"), (0x01, "DPSoon"), (0x05, "DPon"), (0x06, "PDSxnon"), (0x0A, "DPna"), (0x0F, "Pn"),
        (0x11, "DSon"), (0x16, "PSDPSanaxx"), (0x1E, "PDSox"), (0x22, "DSna"), (0x33, "Sn"), (0x44, "SDna"),
        (0x55, "Dn"), (0x5A, "DPx"), (0x66, "DSx"), (0x69, "PDSxxn"), (0x6A, "DPSax"), (0x88, "DSa"),
        (0x8E, "SSDxPDxax"), (0x96, "DPSxx"), (0xA0, "DPa"), (0xAA, "D"), (0xB8, "PSDPxax"), (0xBB, "DSno"),
        (0xC0, "PSa"), (0xCA, "DPSDxax"), (0xCC, "S"), (0xE2, "DSPDxax"), (0xE9, "DSPDSanaxxn"), (0xEE, "DSo"),
        (0xF0, "P"), (0xFB, "DPSnoo"), (0xFF, "1"),
    ]

    func testTheIndexIsTheTruthTableOfTheBooleanFunction() {
        for (rop, rpn) in RasterOperationTests.table {
            var table = 0
            for index in 0..<8 {
                let pattern: UInt32 = index & 4 != 0 ? .max : 0
                let source: UInt32 = index & 2 != 0 ? .max : 0
                let destination: UInt32 = index & 1 != 0 ? .max : 0
                if evaluate(rpn, pattern, source, destination) != 0 {
                    table |= 1 << index
                }
            }

            XCTAssertEqual(table, rop, rpn)

            // And Rop.apply computes the same function on whole words.
            var random = SeededRandom(seed: rop)
            for _ in 0..<1000 {
                let p = UInt32(truncatingIfNeeded: random.next())
                let s = UInt32(truncatingIfNeeded: random.next())
                let d = UInt32(truncatingIfNeeded: random.next())
                if evaluate(rpn, p, s, d) != Rop.apply(rop, p, s, d) {
                    return XCTFail("\(rpn): \(hex32(p)) \(hex32(s)) \(hex32(d))")
                }
            }
        }
    }

    func testBinaryRasterOperationsBecomeTernaryOnes() {
        XCTAssertEqual(Rop.fromRop2(1), 0x00)
        XCTAssertEqual(Rop.fromRop2(2), 0x05)
        XCTAssertEqual(Rop.fromRop2(4), 0x0F)
        XCTAssertEqual(Rop.fromRop2(6), 0x55)
        XCTAssertEqual(Rop.fromRop2(7), 0x5A)
        XCTAssertEqual(Rop.fromRop2(9), 0xA0)
        XCTAssertEqual(Rop.fromRop2(11), 0xAA)
        XCTAssertEqual(Rop.fromRop2(13), 0xF0)
        XCTAssertEqual(Rop.fromRop2(15), 0xFA)
        XCTAssertEqual(Rop.fromRop2(16), 0xFF)
    }

    func testEveryOperationInDstBlt() {
        for rop in 0..<256 {
            let (test, framebuffer, before) = prepare()
            test.draw(framebuffer, 1, [0x09, 0x00, 0x1F, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, UInt8(rop)])
            if !assertEverywhere(framebuffer, before, rop, { x, y in Rop.apply(rop, 0, 0, before[y * 16 + x]) }) {
                return
            }
        }
    }

    func testEveryOperationInPatBltWithAPatternBrush() {
        for rop in 0..<256 {
            let (test, framebuffer, before) = prepare()
            let order = TestData.concat([0x09, 0x01, 0xFF, 0x0F, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, UInt8(rop)], brushBytes())
            test.draw(framebuffer, 1, order)
            if !assertEverywhere(framebuffer, before, rop, { x, y in Rop.apply(rop, self.patternAt(x, y), 0, before[y * 16 + x]) }) {
                return
            }
        }

        // A solid brush takes the fast paths of PATCOPY and PATINVERT.
        for rop in [0xF0, 0x5A, 0xA0] {
            let (test, framebuffer, before) = prepare()
            test.draw(framebuffer, 1, [0x09, 0x01, 0x5F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, UInt8(rop), 0x11, 0x22, 0x33])
            if !assertEverywhere(framebuffer, before, rop, { x, y in Rop.apply(rop, TestData.rgb(0x11, 0x22, 0x33), 0, before[y * 16 + x]) }) {
                return
            }
        }
    }

    func testEveryOperationInScrBlt() {
        for rop in 0..<256 {
            // The right half of the top rows onto the left half of the bottom rows: no overlap.
            let (test, framebuffer, before) = prepare()
            test.draw(framebuffer, 1, [0x09, 0x02, 0x7F, 0x00, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, UInt8(rop), 0x08, 0x00, 0x00, 0x00])
            if !assertInside(framebuffer, before, rop, 0, 8, { x, y in Rop.apply(rop, 0, before[(y - 8) * 16 + x + 8], before[y * 16 + x]) }) {
                return
            }
        }

        // Overlapping, every direction, SRCCOPY and an operation that reads the destination too.
        for rop in [0xCC, 0x66] {
            for (dx, dy) in [(3, 2), (-3, 2), (3, -2), (-3, -2), (0, 1), (1, 0)] {
                let (test, framebuffer, before) = prepare()
                let order: [UInt8] = [0x09, 0x02, 0x7F, 4, 0, 4, 0, 8, 0, 8, 0, UInt8(rop), UInt8(4 + dx), 0, UInt8(4 + dy), 0]
                test.draw(framebuffer, 1, order)
                for y in 0..<16 {
                    for x in 0..<16 {
                        let inside = x >= 4 && x < 12 && y >= 4 && y < 12
                        let wanted = inside ? Rop.apply(rop, 0, before[(y + dy) * 16 + x + dx], before[y * 16 + x]) | Bgrx.opaque : before[y * 16 + x]
                        if wanted != framebuffer[x, y] {
                            return XCTFail("ScrBlt 0x\(OrderDecoder.hex2(rop)) by (\(dx), \(dy)): pixel (\(x), \(y))")
                        }
                    }
                }
            }
        }
    }

    func testEveryOperationInMemBltAndMem3Blt() {
        for rop in 0..<256 {
            var (test, framebuffer, before) = prepare()
            test.draw(framebuffer, 1, cachedBitmap())
            let memBlt: [UInt8] = [0x09, 0x0D, 0xFF, 0x01, 0x00, 0x00, 0x04, 0x00, 0x04, 0x00, 0x08, 0x00, 0x08, 0x00, UInt8(rop), 0x00, 0x00, 0x00, 0x00,
                                   0x05, 0x00]
            test.draw(framebuffer, 1, memBlt)
            let first = before
            if !assertInside(framebuffer, before, rop, 4, 4, { x, y in Rop.apply(rop, 0, self.sourceAt(x - 4, y - 4), first[y * 16 + x]) }) {
                return
            }

            (test, framebuffer, before) = prepare()
            test.draw(framebuffer, 1, cachedBitmap())
            let mem3Blt = TestData.concat(
                [0x09, 0x0E, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x04, 0x00, 0x04, 0x00, 0x08, 0x00, 0x08, 0x00, UInt8(rop), 0x00, 0x00, 0x00, 0x00],
                brushBytes(),
                [0x05, 0x00])
            test.draw(framebuffer, 1, mem3Blt)
            let second = before
            if !assertInside(framebuffer, before, rop, 4, 4, { x, y in
                Rop.apply(rop, self.patternAt(x, y), self.sourceAt(x - 4, y - 4), second[y * 16 + x])
            }) {
                return
            }
        }
    }

    func testEveryBinaryOperationInLineTo() {
        for rop2 in 1...16 {
            // A horizontal line from (0, 3) to (16, 3), so the whole row, pen colour 0x123456.
            let (test, framebuffer, before) = prepare()
            let lineTo: [UInt8] = [0x09, 0x09, 0xFF, 0x03, 0x01, 0x00, 0x00, 0x00, 0x03, 0x00, 0x10, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, UInt8(rop2), 0x00,
                                   0x01, 0x12, 0x34, 0x56]
            test.draw(framebuffer, 1, lineTo)
            let rop = Rop.fromRop2(rop2)
            for y in 0..<16 {
                for x in 0..<16 {
                    let wanted = y == 3 && rop != Rop.destination
                        ? Rop.apply(rop, TestData.rgb(0x12, 0x34, 0x56), 0, before[y * 16 + x]) | Bgrx.opaque
                        : before[y * 16 + x]
                    if wanted != framebuffer[x, y] {
                        return XCTFail("LineTo R2 \(rop2): pixel (\(x), \(y))")
                    }
                }
            }
        }
    }

    private func prepare() -> (TestDecoder, GuardedFramebuffer, [UInt32]) {
        let test = TestDecoder()
        let framebuffer = GuardedFramebuffer(16, 16)
        framebuffer.fillGradient()
        return (test, framebuffer, framebuffer.snapshot())
    }

    // BackColor 0x123456, ForeColor 0xABCDEF, origin (0, 0), BS_PATTERN, BrushHatch, BrushExtra.
    private func brushBytes() -> [UInt8] {
        let rows = RasterOperationTests.patternRows.map { UInt8($0) }
        return [0x12, 0x34, 0x56, 0xAB, 0xCD, 0xEF, 0x00, 0x00, 0x03, rows[7], rows[6], rows[5], rows[4], rows[3], rows[2], rows[1], rows[0]]
    }

    private func patternAt(_ x: Int, _ y: Int) -> UInt32 {
        (RasterOperationTests.patternRows[y & 7] >> (7 - (x & 7))) & 1 != 0 ? TestData.rgb(0x12, 0x34, 0x56) : TestData.rgb(0xAB, 0xCD, 0xEF)
    }

    private func sourceAt(_ x: Int, _ y: Int) -> UInt32 { TestData.rgb((x * 37) & 0xFF, (y * 59) & 0xFF, (x * y * 11) & 0xFF) }

    // Cache Bitmap (revision 2), uncompressed, 32 bits, 8 x 8, into cache 0, entry 5; rows bottom-up.
    private func cachedBitmap() -> [UInt8] {
        var order: [UInt8] = [0x03, 0xFE, 0x00, 0x30, 0x00, 0x04, 0x08, 0x08, 0x41, 0x00, 0x05]
        for row in stride(from: 7, through: 0, by: -1) {
            for x in 0..<8 {
                let pixel = sourceAt(x, row)
                order += [UInt8(truncatingIfNeeded: pixel), UInt8(truncatingIfNeeded: pixel >> 8), UInt8(truncatingIfNeeded: pixel >> 16), 0x00]
            }
        }

        return order
    }

    private func assertEverywhere(_ framebuffer: GuardedFramebuffer, _ before: [UInt32], _ rop: Int, _ expected: (Int, Int) -> UInt32) -> Bool {
        assertInside(framebuffer, before, rop, 0, 0, expected, size: 16)
    }

    private func assertInside(_ framebuffer: GuardedFramebuffer, _ before: [UInt32], _ rop: Int, _ left: Int, _ top: Int,
                              _ expected: (Int, Int) -> UInt32, size: Int = 8) -> Bool {
        if let problem = framebuffer.guardsProblem() {
            XCTFail(problem)
            return false
        }

        for y in 0..<16 {
            for x in 0..<16 {
                let inside = x >= left && x < left + size && y >= top && y < top + size
                let wanted = inside ? expected(x, y) | Bgrx.opaque : before[y * 16 + x]
                if wanted != framebuffer[x, y] {
                    XCTFail("raster operation 0x\(OrderDecoder.hex2(rop)): pixel (\(x), \(y)) is \(hex32(framebuffer[x, y])), expected \(hex32(wanted))")
                    return false
                }
            }
        }

        return true
    }

    // Reverse Polish Notation as the specification writes it, on whole words.
    private func evaluate(_ rpn: String, _ pattern: UInt32, _ source: UInt32, _ destination: UInt32) -> UInt32 {
        var stack: [UInt32] = []
        for token in rpn {
            switch token {
            case "P": stack.append(pattern)
            case "S": stack.append(source)
            case "D": stack.append(destination)
            case "0": stack.append(0)
            case "1": stack.append(.max)
            case "n": stack.append(~stack.removeLast())
            default:
                let right = stack.removeLast()
                let left = stack.removeLast()
                switch token {
                case "a": stack.append(left & right)
                case "o": stack.append(left | right)
                default: stack.append(left ^ right)
                }
            }
        }

        XCTAssertEqual(stack.count, 1, rpn)
        return stack.last ?? 0
    }
}

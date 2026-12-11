import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/TestFramebuffer.cs.
//
// A framebuffer for the decoder to draw into, with guard bytes before and after it and every pixel set to a value the
// decoder never writes (it always writes the X byte as 0xFF). So a test can tell exactly which pixels were written, and
// that nothing outside the framebuffer was.
final class TestFramebuffer {
    static let untouched: UInt8 = 0xA5
    private static let guardBytes = 256
    private let memory: UnsafeMutableRawPointer
    private let memoryCount: Int

    let width: Int
    let height: Int

    init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
        memoryCount = width * height * 4 + TestFramebuffer.guardBytes * 2
        memory = UnsafeMutableRawPointer.allocate(byteCount: memoryCount, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: TestFramebuffer.untouched, count: memoryCount)
    }

    deinit { memory.deallocate() }

    var pixels: UnsafeMutableRawBufferPointer {
        UnsafeMutableRawBufferPointer(start: memory + TestFramebuffer.guardBytes, count: width * height * 4)
    }

    func clear() { memory.initializeMemory(as: UInt8.self, repeating: TestFramebuffer.untouched, count: memoryCount) }

    /// Decodes a vector with its top-left corner at (left, top) and the destination rectangle given by its size.
    func decode(_ vector: TestVector, _ data: UnsafeRawBufferPointer, _ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int,
                header: Bool = false) -> Bool {
        (vector.palette ?? []).withUnsafeBufferPointer { palette in
            BitmapDecoder.decode(data, bitsPerPixel: vector.bitsPerPixel, compressed: vector.compressed, hasCompressionHeader: header,
                                 width: vector.width, height: vector.height, framebuffer: pixels, framebufferWidth: width, framebufferHeight: height,
                                 destLeft: left, destTop: top, destRight: left + rectangleWidth - 1, destBottom: top + rectangleHeight - 1, palette: palette)
        }
    }

    func decode(_ vector: TestVector, _ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int, header: Bool = false) -> Bool {
        vector.data.withUnsafeBytes { decode(vector, $0, left, top, rectangleWidth, rectangleHeight, header: header) }
    }

    private func allUntouched(_ start: UnsafeRawPointer, _ count: Int) -> Bool {
        TestFramebuffer.allEqual(start, count, to: TestFramebuffer.untouched)
    }

    private static let comparison: [UInt8: [UInt8]] = [0xA5: [UInt8](repeating: 0xA5, count: 65536), 0x00: [UInt8](repeating: 0, count: 65536)]

    /// Whether `count` bytes from `start` all hold `value` (0xA5 or 0): memcmp against a block of them, a block at a time.
    static func allEqual(_ start: UnsafeRawPointer, _ count: Int, to value: UInt8) -> Bool {
        comparison[value]!.withUnsafeBytes { block in
            var offset = 0
            while offset < count {
                let chunk = min(block.count, count - offset)
                if memcmp(start + offset, block.baseAddress!, chunk) != 0 {
                    return false
                }

                offset += chunk
            }

            return true
        }
    }

    /// nil when the guards are intact, else what is wrong.
    func guardsProblem(_ what: String) -> String? {
        if !allUntouched(memory, TestFramebuffer.guardBytes) {
            return what + ": bytes before the framebuffer were written"
        }

        if !allUntouched(memory + TestFramebuffer.guardBytes + width * height * 4, TestFramebuffer.guardBytes) {
            return what + ": bytes after the framebuffer were written"
        }

        return nil
    }

    /// nil when every pixel outside the rectangle (left, top, width, height) is as `clear` left it, else what is wrong.
    func untouchedOutsideProblem(_ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int, _ what: String) -> String? {
        if let problem = guardsProblem(what) {
            return problem
        }

        let base = memory + TestFramebuffer.guardBytes
        for y in 0..<height {
            let row = base + y * width * 4
            if y < top || y >= top + rectangleHeight {
                if !allUntouched(row, width * 4) {
                    return "\(what): row \(y) outside the rectangle was written"
                }

                continue
            }

            let before = min(max(left, 0), width)
            let after = min(max(left + rectangleWidth, 0), width)
            if !allUntouched(row, before * 4) {
                return "\(what): row \(y) was written left of the rectangle"
            }

            if !allUntouched(row + after * 4, (width - after) * 4) {
                return "\(what): row \(y) was written right of the rectangle"
            }
        }

        return nil
    }

    /// nil when the part of the rectangle that lies inside the framebuffer holds the expected picture, whose top-left corner
    /// is at (left, top); else the first pixel that differs. expected: BGRX, expectedWidth pixels a row.
    func pictureProblem(_ expected: [UInt8], _ expectedWidth: Int, _ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int,
                        _ what: String) -> String? {
        let base = memory + TestFramebuffer.guardBytes
        let x0 = max(left, 0)
        let x1 = min(left + rectangleWidth, width)
        if x1 <= x0 {
            return nil
        }

        return expected.withUnsafeBytes { wanted in
            for y in max(top, 0)..<max(max(top, 0), min(top + rectangleHeight, height)) {
                let actual = base + (y * width + x0) * 4
                let wantedRow = wanted.baseAddress! + ((y - top) * expectedWidth + (x0 - left)) * 4
                if memcmp(actual, wantedRow, (x1 - x0) * 4) == 0 {
                    continue
                }

                for x in x0..<x1 {
                    let a = UnsafeRawBufferPointer(start: base + (y * width + x) * 4, count: 4)
                    let w = UnsafeRawBufferPointer(start: wanted.baseAddress! + ((y - top) * expectedWidth + (x - left)) * 4, count: 4)
                    if !a.elementsEqual(w) {
                        return "\(what): pixel (\(x - left), \(y - top)) of the bitmap is \(hex(a)), FreeRDP has \(hex(w))"
                    }
                }
            }

            return nil
        }
    }

    /// True when no pixel of the rectangle was written.
    func isUntouched(_ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int) -> Bool {
        let base = memory + TestFramebuffer.guardBytes
        for y in max(top, 0)..<max(max(top, 0), min(top + rectangleHeight, height)) {
            let from = min(max(left, 0), width)
            let to = min(max(left + rectangleWidth, 0), width)
            if !allUntouched(base + (y * width + from) * 4, (to - from) * 4) {
                return false
            }
        }

        return true
    }

    /// The pixels as bytes (for a test that compares with a reference).
    var bytes: [UInt8] { Array(UnsafeRawBufferPointer(pixels)) }
}

// The assertions of TestFramebuffer.cs, failing the test that calls them.
extension TestFramebuffer {
    func assertGuardsIntact(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if let problem = guardsProblem(what) {
            XCTFail(problem, file: file, line: line)
        }
    }

    func assertUntouchedOutside(_ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int, _ what: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        if let problem = untouchedOutsideProblem(left, top, rectangleWidth, rectangleHeight, what) {
            XCTFail(problem, file: file, line: line)
        }
    }

    func assertPicture(_ expected: [UInt8], _ expectedWidth: Int, _ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int,
                       _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if let problem = pictureProblem(expected, expectedWidth, left, top, rectangleWidth, rectangleHeight, what) {
            XCTFail(problem, file: file, line: line)
        }
    }
}

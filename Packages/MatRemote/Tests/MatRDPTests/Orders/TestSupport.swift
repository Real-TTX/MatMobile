import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Orders.Tests/TestSupport.cs.

/// A framebuffer with guard bytes before and after it, every byte set to a value the decoder never writes (it always writes
/// the X byte as 0xFF). So a test can tell exactly which pixels were written, and that nothing outside the framebuffer was.
final class GuardedFramebuffer {
    static let untouched: UInt32 = 0xA5A5_A5A5
    private static let guardBytes = 256
    private let memory: UnsafeMutableRawPointer
    private let memoryCount: Int

    let width: Int
    let height: Int

    init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
        memoryCount = width * height * 4 + GuardedFramebuffer.guardBytes * 2
        memory = UnsafeMutableRawPointer.allocate(byteCount: memoryCount, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 0xA5, count: memoryCount)
    }

    deinit { memory.deallocate() }

    var pixels: UnsafeMutableRawBufferPointer {
        UnsafeMutableRawBufferPointer(start: memory + GuardedFramebuffer.guardBytes, count: width * height * 4)
    }

    /// A pixel as 0xXXRRGGBB.
    subscript(x: Int, y: Int) -> UInt32 {
        get { UInt32(littleEndian: (memory + GuardedFramebuffer.guardBytes).loadUnaligned(fromByteOffset: (y * width + x) * 4, as: UInt32.self)) }
        set { (memory + GuardedFramebuffer.guardBytes).storeBytes(of: newValue.littleEndian, toByteOffset: (y * width + x) * 4, as: UInt32.self) }
    }

    func fill(_ pixel: UInt32) {
        for y in 0..<height {
            for x in 0..<width {
                self[x, y] = pixel
            }
        }
    }

    /// Every pixel a different opaque colour, so that a copy from the wrong place shows.
    func fillGradient() {
        for y in 0..<height {
            for x in 0..<width {
                self[x, y] = 0xFF00_0000 | UInt32((x * 7) & 0xFF) << 16 | UInt32((y * 13) & 0xFF) << 8 | UInt32((x + y) & 0xFF)
            }
        }
    }

    func snapshot() -> [UInt32] {
        var copy = [UInt32](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                copy[y * width + x] = self[x, y]
            }
        }

        return copy
    }

    var isAllUntouched: Bool { TestFramebuffer.allEqual(memory + GuardedFramebuffer.guardBytes, width * height * 4, to: 0xA5) }

    /// nil when the guards are intact, else what is wrong.
    func guardsProblem(_ what: String = "") -> String? {
        if !TestFramebuffer.allEqual(memory, GuardedFramebuffer.guardBytes, to: 0xA5) {
            return what + ": bytes before the framebuffer were written"
        }

        if !TestFramebuffer.allEqual(memory + GuardedFramebuffer.guardBytes + width * height * 4, GuardedFramebuffer.guardBytes, to: 0xA5) {
            return what + ": bytes after the framebuffer were written"
        }

        return nil
    }

    func assertGuardsIntact(_ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        if let problem = guardsProblem(what) {
            XCTFail(problem, file: file, line: line)
        }
    }

    /// Every pixel inside the rectangle has `inside`, every other pixel is untouched.
    func assertOnly(_ left: Int, _ top: Int, _ rectangleWidth: Int, _ rectangleHeight: Int, _ inside: UInt32, _ what: String = "",
                    file: StaticString = #filePath, line: UInt = #line) {
        assertGuardsIntact(what, file: file, line: line)
        for y in 0..<height {
            for x in 0..<width {
                let wanted = x >= left && x < left + rectangleWidth && y >= top && y < top + rectangleHeight ? inside : GuardedFramebuffer.untouched
                if self[x, y] != wanted {
                    return XCTFail("\(what): pixel (\(x), \(y)) is \(hex32(self[x, y])), expected \(hex32(wanted))", file: file, line: line)
                }
            }
        }
    }
}

/// A pixel as C# writes it with X8.
func hex32(_ value: UInt32) -> String {
    let text = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 8 - text.count)) + text
}

enum TestData {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("TestData")

    /// A hex dump of the specification, as the files in TestData hold them.
    static func load(_ name: String) -> [UInt8] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(name + ".hex"), encoding: .utf8) else {
            fatalError("TestData/\(name).hex cannot be read")
        }

        return hexBytes(text)
    }

    static func hexBytes(_ text: String) -> [UInt8] {
        let digits = text.unicodeScalars.compactMap { scalar -> UInt8? in
            switch scalar.value {
            case 0x30...0x39: return UInt8(scalar.value - 0x30)
            case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
            case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
            default: return nil
            }
        }

        return stride(from: 0, to: digits.count - 1, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    static func concat(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    /// The session palette for the tests: index i is a grey of i.
    static func greyPalette() -> [UInt32] {
        (0..<256).map { i in 0xFF00_0000 | UInt32(i) << 16 | UInt32(i) << 8 | UInt32(i) }
    }

    /// An opaque pixel as the framebuffer holds it (0xXXRRGGBB, X = 0xFF).
    static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> UInt32 { Bgrx.opaque | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue) }
}

/// A decoder with a log that the tests can read.
final class TestDecoder {
    let decoder: OrderDecoder
    private let lines = LogLines()
    let palette = TestData.greyPalette()

    init(_ colorDepth: Int = 32) {
        let lines = lines
        decoder = OrderDecoder(log: { lines.add($0) })
        decoder.reset(colorDepth: colorDepth)
    }

    var log: [String] { lines.all }

    /// Orders as a fast-path update would carry them, without the count in front. The bounding box of what was drawn.
    @discardableResult
    func draw(_ framebuffer: GuardedFramebuffer, _ count: Int, _ orders: [UInt8]) -> DrawnArea? {
        decoder.decode(count: count, orders: orders, framebuffer: framebuffer.pixels, width: framebuffer.width, height: framebuffer.height,
                       palette: palette)
    }
}

extension OrderDecoder {
    /// The last bounds as a list, for XCTAssertEqual: left, top, right, bottom.
    var lastBoundsList: [Int] { [lastBounds.left, lastBounds.top, lastBounds.right, lastBounds.bottom] }
}

final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }

    func add(_ line: String) { lock.withLock { lines.append(line) } }
}

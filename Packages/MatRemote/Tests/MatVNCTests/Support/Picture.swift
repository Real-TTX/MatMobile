import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/Support/Picture.cs: what a framebuffer should show, written as 0xRRGGBB values, and the comparison with what it
// does show.
final class Picture {
    let width: Int
    let height: Int
    private var pixels: [Int]

    init(_ width: Int, _ height: Int, _ colour: Int = 0) {
        self.width = width
        self.height = height
        pixels = [Int](repeating: colour, count: width * height)
    }

    subscript(x: Int, y: Int) -> Int {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    /// A picture in which no two neighbours are alike, the same for the same seed.
    static func noise(_ width: Int, _ height: Int, seed: Int) -> Picture {
        var random = SeededRandom(seed)
        let picture = Picture(width, height)
        for index in 0..<picture.pixels.count {
            picture.pixels[index] = random.next(0x100_0000)
        }
        return picture
    }

    /// Soft transitions, as a photograph has them – what the gradient filter is for.
    static func smooth(_ width: Int, _ height: Int) -> Picture {
        let picture = Picture(width, height)
        for y in 0..<height {
            for x in 0..<width {
                picture[x, y] = (min(255, x * 7 + y * 3) << 16) | (min(255, 250 - x * 2) << 8) | ((y * 9 + x) & 0xFF)
            }
        }
        return picture
    }

    func fill(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ colour: Int) {
        for row in y..<(y + height) {
            for column in x..<(x + width) {
                self[column, row] = colour
            }
        }
    }

    /// Draws another picture into this one.
    func draw(_ part: Picture, _ x: Int, _ y: Int) {
        for row in 0..<part.height {
            for column in 0..<part.width {
                self[x + column, y + row] = part[column, row]
            }
        }
    }

    /// The bytes a framebuffer of this picture consists of: blue, green, red, 255.
    func bgrx() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: pixels.count * 4)
        for (index, pixel) in pixels.enumerated() {
            bytes[index * 4] = UInt8(pixel & 0xFF)
            bytes[index * 4 + 1] = UInt8((pixel >> 8) & 0xFF)
            bytes[index * 4 + 2] = UInt8((pixel >> 16) & 0xFF)
            bytes[index * 4 + 3] = 255
        }
        return bytes
    }

    func assertShown(by framebuffer: VncFramebuffer, file: StaticString = #filePath, line: UInt = #line) {
        assertShown(by: framebuffer.bytes, framebuffer.width, framebuffer.height, file: file, line: line)
    }

    func assertShown(by framebuffer: Framebuffer, file: StaticString = #filePath, line: UInt = #line) {
        let (size, bytes) = framebuffer.snapshot()
        assertShown(by: bytes, size.width, size.height, file: file, line: line)
    }

    func assertShown(by actual: [UInt8], _ width: Int, _ height: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(self.width, width, "width", file: file, line: line)
        XCTAssertEqual(self.height, height, "height", file: file, line: line)
        let expected = self.bgrx()
        XCTAssertEqual(expected.count, actual.count, "bytes", file: file, line: line)
        guard expected.count == actual.count else { return }
        for index in 0..<expected.count where expected[index] != actual[index] {
            let pixel = index / 4
            XCTFail(String(format: "The pixel at %d, %d is %02X%02X%02X (filler %02X) instead of %06X (filler FF).", pixel % self.width, pixel / self.width,
                           actual[pixel * 4 + 2], actual[pixel * 4 + 1], actual[pixel * 4], actual[pixel * 4 + 3], pixels[pixel]), file: file, line: line)
            return
        }
    }
}

import Foundation

// Matgate Mat.Remote/Vnc/VncFramebuffer.cs.

// A pixel as it lies in the framebuffer – blue, green, red, filler – held in one 32-bit value, so a decoder stores a pixel with one write. The
// value is in the machine's byte order: the bytes in memory are the same everywhere. The filler is always 255, which makes the picture an
// opaque BGRA one as well, whatever the server left in that byte.
enum VncPixel {
    static let opaque = UInt32(littleEndian: 0xFF00_0000)

    @inline(__always)
    static func fromBgr(_ blue: UInt8, _ green: UInt8, _ red: UInt8) -> UInt32 {
        UInt32(littleEndian: 0xFF00_0000 | UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
    }

    /// Four bytes as the server sends a pixel in the format MatGate asked for.
    @inline(__always)
    static func fromWire(_ pixel: UnsafeRawBufferPointer, at offset: Int = 0) -> UInt32 {
        precondition(offset >= 0 && offset + 4 <= pixel.count)
        return pixel.loadUnaligned(fromByteOffset: offset, as: UInt32.self) | opaque
    }

    static func makeOpaque(_ pixels: UnsafeMutableBufferPointer<UInt32>) {
        for index in pixels.indices {
            pixels[index] |= opaque
        }
    }
}

// The desktop's picture the decoders draw into: four bytes a pixel, rows from the top, no gaps between rows. Coordinates are checked by the
// caller against `contains` before anything is drawn – a rectangle from the network never reaches the methods below unchecked.
//
// Swift: the decoders write through pointers, so what C# left to the bounds checks of its spans is a precondition here (a crash rather than
// memory written out of place, should a check ever be missed).
final class VncFramebuffer {
    static let maxSize = 16384

    let width: Int
    let height: Int
    let pixels: UnsafeMutableBufferPointer<UInt32>

    init(width: Int, height: Int) throws {
        if width < 0 || height < 0 || width > Self.maxSize || height > Self.maxSize {
            throw VncError("The VNC server announced a desktop of \(width) x \(height) pixels; the largest MatGate takes is \(Self.maxSize) x \(Self.maxSize).")
        }

        self.width = width
        self.height = height
        let count = width * height
        guard let memory = malloc(max(1, count) * 4) else {
            throw VncError("There is not enough memory for a desktop of \(width) x \(height) pixels.")
        }
        pixels = UnsafeMutableBufferPointer(start: memory.bindMemory(to: UInt32.self, capacity: max(1, count)), count: count)

        // Black, until the server has sent the picture.
        pixels.initialize(repeating: VncPixel.opaque)
    }

    deinit { free(pixels.baseAddress) }

    func contains(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Bool {
        x >= 0 && y >= 0 && width >= 0 && height >= 0 && x + width <= self.width && y + height <= self.height
    }

    /// The pixels as bytes (B, G, R, 255), rows without gaps – for the tests.
    var bytes: [UInt8] {
        Array(UnsafeRawBufferPointer(pixels))
    }

    /// `width` pixels of row `y` from `x` on.
    @inline(__always)
    func row(_ x: Int, _ y: Int, _ width: Int) -> UnsafeMutableBufferPointer<UInt32> {
        if width == 0 { return UnsafeMutableBufferPointer(start: pixels.baseAddress, count: 0) }
        precondition(x >= 0 && y >= 0 && width > 0 && x + width <= self.width && y < height, "VncFramebuffer: outside the picture")
        return UnsafeMutableBufferPointer(rebasing: pixels[(y * self.width + x)..<(y * self.width + x + width)])
    }

    /// The same as raw bytes.
    @inline(__always)
    func rowBytes(_ x: Int, _ y: Int, _ width: Int) -> UnsafeMutableRawBufferPointer {
        UnsafeMutableRawBufferPointer(row(x, y, width))
    }

    func fill(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ pixel: UInt32) {
        for line in 0..<height {
            row(x, y + line, width).update(repeating: pixel)
        }
    }

    /// Moves a part of the picture; the two places may overlap.
    func copy(sourceX: Int, sourceY: Int, width: Int, height: Int, x: Int, y: Int) {
        if height == 0 || width == 0 { return }
        if y <= sourceY {
            for line in 0..<height {
                move(from: row(sourceX, sourceY + line, width), to: row(x, y + line, width))
            }
            return
        }

        // Downwards: from the last row up, or a row would be overwritten before it is read.
        for line in stride(from: height - 1, through: 0, by: -1) {
            move(from: row(sourceX, sourceY + line, width), to: row(x, y + line, width))
        }
    }

    @inline(__always)
    private func move(from source: UnsafeMutableBufferPointer<UInt32>, to target: UnsafeMutableBufferPointer<UInt32>) {
        // memmove: within one row the two may overlap too.
        UnsafeMutableRawPointer(target.baseAddress!).copyMemory(from: source.baseAddress!, byteCount: source.count * 4)
    }

    /// What another picture shows in the corner both have – a desktop that changes its size keeps what was there.
    func copyFrom(_ other: VncFramebuffer) {
        let width = min(self.width, other.width)
        let height = min(self.height, other.height)
        if width == 0 { return }
        for line in 0..<height {
            move(from: other.row(0, line, width), to: row(0, line, width))
        }
    }
}

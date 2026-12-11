import Foundation

public struct PixelSize: Hashable, Sendable, Codable, CustomStringConvertible {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public static let zero = PixelSize(width: 0, height: 0)
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var description: String { "\(width)x\(height)" }
}

public struct PixelRect: Hashable, Sendable, CustomStringConvertible {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public func union(_ other: PixelRect) -> PixelRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let minX = min(x, other.x), minY = min(y, other.y)
        return PixelRect(x: minX, y: minY, width: max(maxX, other.maxX) - minX, height: max(maxY, other.maxY) - minY)
    }
    public func clamped(to size: PixelSize) -> PixelRect {
        let x0 = max(0, min(x, size.width)), y0 = max(0, min(y, size.height))
        let x1 = max(x0, min(maxX, size.width)), y1 = max(y0, min(maxY, size.height))
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
    public var description: String { "\(x),\(y) \(width)x\(height)" }
}

/// The picture of a session: BGRX (4 bytes a pixel, B first, the fourth byte unused), top-down, `stride` bytes a row. The engines write into it
/// under the lock and mark what changed; the renderer takes the changed rectangles and copies them out under the lock. A new size makes new
/// memory (`generation` + 1): never keep the pointer past `withLockedPixels`.
public final class Framebuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pixels: UnsafeMutableRawPointer?
    private var dirty: [PixelRect] = []
    private var _size = PixelSize.zero
    private var _stride = 0
    private var _generation: UInt64 = 0
    private var _frames: UInt64 = 0

    public static let maxDirtyRects = 16

    public init() {}

    deinit { pixels?.deallocate() }

    public var size: PixelSize { lock.withLock { _size } }
    public var stride: Int { lock.withLock { _stride } }
    /// Changes with every new size (new memory).
    public var generation: UInt64 { lock.withLock { _generation } }
    /// How many times something was marked changed – for a probe of a live session ("frames > 0").
    public var frames: UInt64 { lock.withLock { _frames } }

    /// Runs `body` with the pixels, the stride and the size while nobody else may touch them.
    public func withLockedPixels<R>(_ body: (UnsafeMutableRawPointer?, Int, PixelSize) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(pixels, _stride, _size)
    }

    /// New memory for a new size (black), the whole picture marked changed. Call it before writing a picture of that size.
    public func resize(_ size: PixelSize) {
        lock.lock()
        defer { lock.unlock() }
        if size == _size, pixels != nil { return }
        pixels?.deallocate()
        let width = max(1, size.width), height = max(1, size.height)
        let stride = width * 4
        let memory = UnsafeMutableRawPointer.allocate(byteCount: stride * height, alignment: 64)
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: stride * height)
        pixels = memory
        _size = PixelSize(width: width, height: height)
        _stride = stride
        _generation &+= 1
        dirty = [PixelRect(x: 0, y: 0, width: width, height: height)]
        _frames &+= 1
    }

    /// Something changed (already in the pixels).
    public func markDirty(_ rect: PixelRect) {
        lock.lock()
        defer { lock.unlock() }
        markDirtyLocked(rect)
    }

    /// For a caller that holds the lock through `withLockedPixels`: the same as `markDirty`.
    public func markDirtyLocked(_ rect: PixelRect) {
        let r = rect.clamped(to: _size)
        if r.isEmpty { return }
        _frames &+= 1
        if dirty.count >= Self.maxDirtyRects {
            dirty = [dirty.reduce(r) { $0.union($1) }]
        } else {
            dirty.append(r)
        }
    }

    /// The rectangles changed since the last call (at most `maxDirtyRects`, else one around them all).
    public func takeDirty() -> [PixelRect] {
        lock.lock()
        defer { lock.unlock() }
        let taken = dirty
        dirty = []
        return taken
    }

    /// Copies a top-down BGRX rectangle in (rows of `width * 4` bytes, `sourceStride` apart), clipped to the picture, and marks it changed.
    public func blit(_ source: UnsafeRawBufferPointer, sourceStride: Int, to rect: PixelRect) {
        lock.lock()
        defer { lock.unlock() }
        guard let pixels else { return }
        let target = rect.clamped(to: _size)
        if target.isEmpty { return }
        let dx = target.x - rect.x, dy = target.y - rect.y
        for row in 0..<target.height {
            let from = (dy + row) * sourceStride + dx * 4
            guard from + target.width * 4 <= source.count else { break }
            (pixels + (target.y + row) * _stride + target.x * 4).copyMemory(from: source.baseAddress! + from, byteCount: target.width * 4)
        }
        markDirtyLocked(target)
    }

    /// A copy of the whole picture (tests, the frame probe): BGRX rows without gaps.
    public func snapshot() -> (size: PixelSize, bytes: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        guard let pixels else { return (_size, []) }
        var out = [UInt8](repeating: 0, count: _size.width * _size.height * 4)
        out.withUnsafeMutableBytes { target in
            for row in 0..<_size.height {
                target.baseAddress!.advanced(by: row * _size.width * 4).copyMemory(from: pixels + row * _stride, byteCount: _size.width * 4)
            }
        }
        return (_size, out)
    }

    /// Whether the picture shows something (not one colour): the share of pixels that differ from the top-left one, 0…1.
    public func varietyShare(sampleStep: Int = 7) -> Double {
        let (size, bytes) = snapshot()
        if size.isEmpty || bytes.isEmpty { return 0 }
        let first = (bytes[0], bytes[1], bytes[2])
        var differing = 0, total = 0
        var index = 0
        while index + 2 < bytes.count {
            total += 1
            if (bytes[index], bytes[index + 1], bytes[index + 2]) != first { differing += 1 }
            index += 4 * sampleStep
        }
        return total == 0 ? 0 : Double(differing) / Double(total)
    }
}

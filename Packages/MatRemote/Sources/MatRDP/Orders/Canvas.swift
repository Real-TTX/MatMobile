import Foundation

// Matgate Mat.Remote/Rdp/Orders/Canvas.cs.

/// The pattern of a drawing order: one colour, or an 8 x 8 brush anchored at its origin. Colours are framebuffer pixels as
/// stored (Bgrx.store), opaque. The cells are borrowed from the caller for the order being drawn.
struct Pattern {
    private let cells: UnsafePointer<UInt32>?
    private let originX: Int
    private let originY: Int
    let solid: UInt32

    private init(solid: UInt32, cells: UnsafePointer<UInt32>?, originX: Int, originY: Int) {
        self.solid = solid
        self.cells = cells
        self.originX = originX
        self.originY = originY
    }

    /// No pattern at all (the orders without a brush): every pattern bit is zero.
    static let none = Pattern(solid: 0, cells: nil, originX: 0, originY: 0)

    static func ofColor(_ color: UInt32) -> Pattern { Pattern(solid: color, cells: nil, originX: 0, originY: 0) }

    /// cells: 64 pixels, row by row from the top.
    static func ofBrush(_ cells: UnsafePointer<UInt32>, originX: Int, originY: Int) -> Pattern {
        Pattern(solid: 0, cells: cells, originX: originX, originY: originY)
    }

    var isSolid: Bool { cells == nil }

    @inline(__always)
    func at(_ x: Int, _ y: Int) -> UInt32 {
        guard let cells else {
            return solid
        }

        return cells[((y - originY) & 7) * 8 + ((x - originX) & 7)]
    }
}

/// The framebuffer as the drawing orders see it: pixels as UInt32s, a clipping rectangle (the framebuffer, narrowed by an
/// order's bounds), and the bounding box of everything drawn. Every method takes rectangles that `clip` has already cut
/// down, and `clip` is the one place where the server's coordinates meet the framebuffer's size - so no write can land
/// outside it, whatever the server sends.
///
/// The pixels are borrowed: a canvas lives inside the call that has them.
struct Canvas {
    private let pixels: UnsafeMutablePointer<UInt32>?
    let width: Int
    let height: Int
    private var clipLeft = 0
    private var clipTop = 0
    private var clipRight: Int
    private var clipBottom: Int
    private var dirtyLeft = Int.max
    private var dirtyTop = Int.max
    private var dirtyRight = Int.min
    private var dirtyBottom = Int.min

    /// pixels: the framebuffer (BGRX, 4 bytes a pixel, top-down, stride width * 4) of `byteCount` bytes. A framebuffer that
    /// cannot be what width and height claim becomes an empty canvas: the orders are still read (the caches must stay in
    /// step with the server), nothing is drawn.
    init(pixels: UnsafeMutablePointer<UInt32>?, byteCount: Int, width: Int, height: Int) {
        var width = width
        var height = height
        let (area, overflow) = width.multipliedReportingOverflow(by: height)
        if width <= 0 || height <= 0 || overflow || area > byteCount / 4 || pixels == nil {
            width = 0
            height = 0
        }

        self.pixels = width == 0 ? nil : pixels
        self.width = width
        self.height = height
        clipRight = width
        clipBottom = height
    }

    /// The X byte as stored: every pixel written is opaque.
    private static var opaqueBits: UInt32 { Bgrx.store(Bgrx.opaque) }

    mutating func clipToScreen() {
        clipLeft = 0
        clipTop = 0
        clipRight = width
        clipBottom = height
    }

    /// Bounds as on the wire: right and bottom inclusive.
    mutating func clipToBounds(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) {
        clipLeft = Canvas.clamp(left, 0, width)
        clipTop = Canvas.clamp(top, 0, height)
        clipRight = Canvas.clamp(right + 1, clipLeft, width)
        clipBottom = Canvas.clamp(bottom + 1, clipTop, height)
    }

    /// Narrows the clip further to [left, right) x [top, bottom), for the rest of the current order.
    mutating func narrowClip(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) {
        clipLeft = Canvas.clamp(left, clipLeft, clipRight)
        clipTop = Canvas.clamp(top, clipTop, clipBottom)
        clipRight = Canvas.clamp(right, clipLeft, clipRight)
        clipBottom = Canvas.clamp(bottom, clipTop, clipBottom)
    }

    /// The part of the rectangle (x, y, width, height) inside the clip, as [x0, x1) x [y0, y1). Nil when empty.
    func clip(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        let x0 = Canvas.clamp(x, clipLeft, clipRight)
        let y0 = Canvas.clamp(y, clipTop, clipBottom)
        let x1 = Canvas.clamp(x + width, x0, clipRight)
        let y1 = Canvas.clamp(y + height, y0, clipBottom)
        return x1 > x0 && y1 > y0 ? (x0, y0, x1, y1) : nil
    }

    /// The bounding box of everything drawn, nil when nothing was.
    var dirty: DrawnArea? {
        dirtyRight > dirtyLeft && dirtyBottom > dirtyTop
            ? DrawnArea(x: dirtyLeft, y: dirtyTop, width: dirtyRight - dirtyLeft, height: dirtyBottom - dirtyTop)
            : nil
    }

    @inline(__always)
    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int { min(max(value, low), high) }

    private mutating func touch(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        dirtyLeft = min(dirtyLeft, x0)
        dirtyTop = min(dirtyTop, y0)
        dirtyRight = max(dirtyRight, x1)
        dirtyBottom = max(dirtyBottom, y1)
    }

    @inline(__always)
    private func row(_ y: Int, _ x0: Int) -> UnsafeMutablePointer<UInt32> { pixels! + (y * width + x0) }

    /// Pattern and destination only: DstBlt, PatBlt, OpaqueRect, MultiOpaqueRect. [x0, x1) x [y0, y1) from `clip`.
    mutating func fill(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, rop: Int, pattern: Pattern) {
        if rop == Rop.destination {
            return
        }

        for y in y0..<y1 {
            Canvas.operate(row(y, x0), count: x1 - x0, source: nil, rop: rop, pattern: pattern, x: x0, y: y)
        }

        touch(x0, y0, x1, y1)
    }

    /// A source in memory of its own (a cached bitmap): the source pixel for (x0, y0) is source[offset], rows `stride` apart.
    /// The caller has clipped the rectangle to the source as well.
    mutating func blit(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, source: UnsafePointer<UInt32>, offset: Int, stride: Int, rop: Int, pattern: Pattern) {
        if rop == Rop.destination {
            return
        }

        let width = x1 - x0
        for y in y0..<y1 {
            Canvas.operate(row(y, x0), count: width, source: source + (offset + (y - y0) * stride), rop: rop, pattern: pattern, x: x0, y: y)
        }

        touch(x0, y0, x1, y1)
    }

    /// The same with one row of source at a time (`count` pixels), for sources that need converting first (8-bit cached
    /// bitmaps).
    func blitRow(_ x0: Int, _ y: Int, sourceRow: UnsafePointer<UInt32>, count: Int, rop: Int, pattern: Pattern) {
        Canvas.operate(row(y, x0), count: count, source: sourceRow, rop: rop, pattern: pattern, x: x0, y: y)
    }

    mutating func markDrawn(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) { touch(x0, y0, x1, y1) }

    /// ScrBlt: the source is the framebuffer itself, at (sourceX, sourceY) for (x0, y0); it may overlap the destination. The
    /// caller has clipped both rectangles to the framebuffer.
    mutating func screenBlit(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, sourceX: Int, sourceY: Int, rop: Int, pattern: Pattern) {
        if rop == Rop.destination {
            return
        }

        let width = x1 - x0
        let height = y1 - y0
        if rop == Rop.srcCopy {
            // Rows in the order that never reads a row already overwritten; within a row the copy is a memmove.
            if y0 <= sourceY {
                for line in 0..<height {
                    UnsafeMutableRawPointer(row(y0 + line, x0)).copyMemory(from: row(sourceY + line, sourceX), byteCount: width * 4)
                }
            } else {
                for line in stride(from: height - 1, through: 0, by: -1) {
                    UnsafeMutableRawPointer(row(y0 + line, x0)).copyMemory(from: row(sourceY + line, sourceX), byteCount: width * 4)
                }
            }

            touch(x0, y0, x1, y1)
            return
        }

        // Any other operation reads source and destination together: the source goes aside first (the C# rents the room
        // from the array pool).
        let copy = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
        defer { copy.deallocate() }
        for line in 0..<height {
            (copy + line * width).initialize(from: row(sourceY + line, sourceX), count: width)
        }

        for line in 0..<height {
            Canvas.operate(row(y0 + line, x0), count: width, source: copy + line * width, rop: rop, pattern: pattern, x: x0, y: y0 + line)
        }

        touch(x0, y0, x1, y1)
    }

    /// LineTo: a one-pixel line from start to end, the end point itself not drawn (as GDI's LineTo), each pixel combined
    /// with the pen by the operation; every pixel is checked against the clip.
    mutating func line(_ startX: Int, _ startY: Int, _ endX: Int, _ endY: Int, rop: Int, pen: UInt32) {
        if rop == Rop.destination {
            return
        }

        let opaque = Canvas.opaqueBits
        var x = startX
        var y = startY
        let deltaX = abs(endX - startX)
        let deltaY = -abs(endY - startY)
        let stepX = startX < endX ? 1 : -1
        let stepY = startY < endY ? 1 : -1
        var error = deltaX + deltaY
        var left = Int.max
        var top = Int.max
        var right = Int.min
        var bottom = Int.min
        while x != endX || y != endY {
            if x >= clipLeft && x < clipRight && y >= clipTop && y < clipBottom {
                let pixel = pixels! + (y * width + x)
                pixel.pointee = Rop.apply(rop, pen, 0, pixel.pointee) | opaque
                left = min(left, x)
                top = min(top, y)
                right = max(right, x + 1)
                bottom = max(bottom, y + 1)
            }

            let doubled = 2 * error
            if doubled >= deltaY {
                error += deltaY
                x += stepX
            }

            if doubled <= deltaX {
                error += deltaX
                y += stepY
            }
        }

        if right > left {
            touch(left, top, right, bottom)
        }
    }

    /// A glyph with its top-left corner at (left, top): its set bits in `color`, the rest left as it is.
    mutating func glyph(_ left: Int, _ top: Int, _ glyph: Glyph, color: UInt32) {
        guard let area = clip(left, top, glyph.width, glyph.height) else {
            return
        }

        let (x0, y0, x1, y1) = area
        let stride = glyph.stride
        glyph.bits.withUnsafeBufferPointer { bits in
            for y in y0..<y1 {
                let line = row(y, x0)
                let bitRow = (y - top) * stride
                for x in x0..<x1 {
                    let column = x - left
                    if bits[bitRow + (column >> 3)] & (0x80 >> UInt8(column & 7)) != 0 {
                        line[x - x0] = color
                    }
                }
            }
        }

        touch(x0, y0, x1, y1)
    }

    /// One row of any operation, `count` pixels. source: the source pixels for this row, nil for the orders without one. x, y:
    /// where the row starts on the screen, for the brush's alignment.
    private static func operate(_ destination: UnsafeMutablePointer<UInt32>, count: Int, source: UnsafePointer<UInt32>?, rop: Int, pattern: Pattern,
                                x: Int, y: Int) {
        let opaque = opaqueBits
        switch rop {
        case Rop.blackness:
            destination.update(repeating: opaque, count: count)
            return
        case Rop.whiteness:
            destination.update(repeating: UInt32.max, count: count)
            return
        case Rop.srcCopy where source != nil:
            // Sources are opaque already: cached bitmaps are decoded so, the framebuffer is kept so.
            UnsafeMutableRawPointer(destination).copyMemory(from: source!, byteCount: count * 4)
            return
        case Rop.patCopy where pattern.isSolid:
            destination.update(repeating: pattern.solid | opaque, count: count)
            return
        case Rop.dstInvert:
            for i in 0..<count {
                destination[i] = ~destination[i] | opaque
            }

            return
        case Rop.patInvert where pattern.isSolid:
            let solid = pattern.solid
            for i in 0..<count {
                destination[i] = (destination[i] ^ solid) | opaque
            }

            return
        default:
            break
        }

        for i in 0..<count {
            let sourcePixel = source?[i] ?? 0
            destination[i] = Rop.apply(rop, pattern.at(x + i, y), sourcePixel, destination[i]) | opaque
        }
    }
}

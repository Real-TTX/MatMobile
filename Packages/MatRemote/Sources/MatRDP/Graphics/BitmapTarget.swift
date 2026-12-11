import Foundation

// Matgate Mat.Remote/Rdp/Graphics/BitmapTarget.cs.
//
// Where a decoded bitmap lands: the part of it that the destination rectangle and the framebuffer both cover. The
// bitmap's top-left pixel belongs at (destLeft, destTop). The decoders address rows and columns of the bitmap and never
// compute a framebuffer offset themselves, so the clipping lives in this one place.
//
// The C# holds a Span of the framebuffer; here the pixels are a pointer that is valid only while the caller's buffer is
// (BitmapDecoder makes the target inside the call and never keeps it).
struct BitmapTarget {
    private let pixels: UnsafeMutablePointer<UInt32>?
    private let framebufferWidth: Int
    private let left: Int
    private let top: Int

    /// The visible columns of the bitmap: [firstColumn, firstColumn + columnCount).
    let firstColumn: Int
    let columnCount: Int

    /// The visible rows of the bitmap, counted from its top: [firstRow, firstRow + rowCount).
    let firstRow: Int
    let rowCount: Int

    private init(pixels: UnsafeMutablePointer<UInt32>?, framebufferWidth: Int, left: Int, top: Int, firstColumn: Int, columnCount: Int,
                 firstRow: Int, rowCount: Int) {
        self.pixels = pixels
        self.framebufferWidth = framebufferWidth
        self.left = left
        self.top = top
        self.firstColumn = firstColumn
        self.columnCount = columnCount
        self.firstRow = firstRow
        self.rowCount = rowCount
    }

    /// Whether a framebuffer of `byteCount` bytes can be what `framebufferWidth` x `framebufferHeight` claim (BGRX, 4 bytes a
    /// pixel). Counted in pixels: the product of two sizes may not fit, four times it even less.
    static func fits(byteCount: Int, framebufferWidth: Int, framebufferHeight: Int) -> Bool {
        if framebufferWidth < 0 || framebufferHeight < 0 {
            return false
        }

        let (pixels, overflow) = framebufferWidth.multipliedReportingOverflow(by: framebufferHeight)
        return !overflow && pixels <= byteCount / 4
    }

    /// Nil when the rectangle or the framebuffer cannot be what they claim to be. A rectangle that lies entirely outside the
    /// framebuffer is fine: the target is then empty and the decoder only checks the data.
    ///
    /// pixels: the framebuffer as pixels (nil when it has none), `byteCount` bytes of it.
    static func create(pixels: UnsafeMutablePointer<UInt32>?, byteCount: Int, framebufferWidth: Int, framebufferHeight: Int, width: Int, height: Int,
                       destLeft: Int, destTop: Int, destRight: Int, destBottom: Int) -> BitmapTarget? {
        if !fits(byteCount: byteCount, framebufferWidth: framebufferWidth, framebufferHeight: framebufferHeight) {
            return nil
        }

        // The C# takes 32-bit ints and counts in long because they may be anything; a Swift Int is 64 bits, so values beyond
        // 32 bits (which no wire field holds) are refused and the arithmetic below cannot overflow.
        let range = Int(Int32.min)...Int(Int32.max)
        if !range.contains(destLeft) || !range.contains(destTop) || !range.contains(destRight) || !range.contains(destBottom)
            || !range.contains(framebufferWidth) || !range.contains(framebufferHeight) {
            return nil
        }

        // Inclusive bounds as on the wire.
        let rectangleWidth = destRight - destLeft + 1
        let rectangleHeight = destBottom - destTop + 1
        if rectangleWidth <= 0 || rectangleHeight <= 0 {
            return nil
        }

        // Servers pad the bitmap (its width to a multiple of four): what lies beyond the rectangle is not shown. A rectangle
        // larger than its bitmap gets the pixels there are.
        let firstColumn = max(0, -destLeft)
        let endColumn = min(min(width, rectangleWidth), framebufferWidth - destLeft)
        let firstRow = max(0, -destTop)
        let endRow = min(min(height, rectangleHeight), framebufferHeight - destTop)
        if endColumn <= firstColumn || endRow <= firstRow {
            return BitmapTarget(pixels: pixels, framebufferWidth: framebufferWidth, left: 0, top: 0, firstColumn: 0, columnCount: 0, firstRow: 0, rowCount: 0)
        }

        return BitmapTarget(pixels: pixels, framebufferWidth: framebufferWidth, left: destLeft, top: destTop, firstColumn: firstColumn,
                            columnCount: endColumn - firstColumn, firstRow: firstRow, rowCount: endRow - firstRow)
    }

    /// The framebuffer pixels for the visible columns of one bitmap row (counted from the top of the bitmap), `columnCount`
    /// of them; nil when no part of the row is visible. Values go in through Bgrx.store.
    @inline(__always)
    func row(_ bitmapRow: Int) -> UnsafeMutablePointer<UInt32>? {
        if bitmapRow < firstRow || bitmapRow >= firstRow + rowCount {
            return nil
        }

        // Inside the framebuffer by construction: create clipped rows and columns against it.
        return pixels! + ((top + bitmapRow) * framebufferWidth + left + firstColumn)
    }
}

extension UnsafeMutableRawBufferPointer {
    /// The bytes as BGRX pixels for the duration of `body`, with the number of bytes behind them; (nil, 0) when there are
    /// none. The framebuffer must be 4-byte aligned (MatRemoteCore's Framebuffer is 64-byte aligned; an array of bytes or
    /// pixels is too). One that is not counts as a framebuffer without pixels - the bitmap decoder refuses it, the orders are
    /// read but not drawn - rather than as a trap: the C#'s span cast reads unaligned memory, a UInt32 pointer may not.
    @inline(__always)
    func withFramebufferPixels<R>(_ body: (UnsafeMutablePointer<UInt32>?, Int) -> R) -> R {
        guard let base = baseAddress, count >= 4, Int(bitPattern: base) & (MemoryLayout<UInt32>.alignment - 1) == 0 else {
            return body(nil, 0)
        }

        return base.withMemoryRebound(to: UInt32.self, capacity: count / 4) { body($0, count) }
    }
}

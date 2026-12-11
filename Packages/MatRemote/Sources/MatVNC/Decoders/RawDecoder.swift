import Foundation

// Matgate Mat.Remote/Vnc/Decoders/RawDecoder.cs.
// Raw (0): the pixels as they are, row after row – already in the framebuffer's own layout, so they are read from the line straight into it.
enum RawDecoder {
    static func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        if width == 0 || height == 0 { return }

        if x == 0 && width == target.width {
            // Rows that span the desktop lie one behind the other in memory: one read for all of them.
            precondition(y >= 0 && y + height <= target.height)
            let block = UnsafeMutableBufferPointer(rebasing: target.pixels[(y * width)..<((y + height) * width)])
            try reader.readExactly(into: UnsafeMutableRawBufferPointer(block))
            VncPixel.makeOpaque(block)
            return
        }

        for row in 0..<height {
            try reader.readExactly(into: target.rowBytes(x, y + row, width))
            VncPixel.makeOpaque(target.row(x, y + row, width))
        }
    }
}

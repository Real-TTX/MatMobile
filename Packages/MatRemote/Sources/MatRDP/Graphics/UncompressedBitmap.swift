import Foundation

// Matgate Mat.Remote/Rdp/Graphics/UncompressedBitmap.cs.
//
// Bitmap data without BITMAP_COMPRESSION (MS-RDPBCGR 2.2.9.1.1.3.1.2.2): rows from the bottom up, every pixel a whole
// number of bytes.
enum UncompressedBitmap {
    static func decode(_ data: UnsafeRawBufferPointer, bitsPerPixel: Int, width: Int, height: Int, palette: UnsafeBufferPointer<UInt32>,
                       target: BitmapTarget) -> Bool {
        let bytesPerPixel: Int
        switch bitsPerPixel {
        case 8:
            if palette.count < 256 {
                return false
            }

            bytesPerPixel = 1

        case 15, 16:
            bytesPerPixel = 2

        case 24:
            bytesPerPixel = 3

        case 32:
            bytesPerPixel = 4

        default:
            return false
        }

        // The specification pads every row to a multiple of four bytes. Servers pad the width itself to a multiple of four,
        // which makes the two the same; a sender that does neither is read the way FreeRDP and rdesktop read it, with rows
        // that follow each other directly. The length of the data tells which one it is.
        let rowBytes = width * bytesPerPixel
        var stride = (rowBytes + 3) & ~3
        if data.count < (height - 1) * stride + rowBytes {
            stride = rowBytes
            if data.count < height * stride {
                return false
            }
        }

        // Rows that are not visible need no look: nothing in an uncompressed row depends on another row.
        guard target.rowCount > 0, let source = data.baseAddress else {
            return true
        }

        for row in target.firstRow..<(target.firstRow + target.rowCount) {
            let destination = target.row(row)!
            let offset = (height - 1 - row) * stride + target.firstColumn * bytesPerPixel
            Bgrx.fromWire(source + offset, destination, count: target.columnCount, bitsPerPixel: bitsPerPixel, palette: palette)
        }

        return true
    }
}

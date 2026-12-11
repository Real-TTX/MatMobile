import Foundation

// Matgate Mat.Remote/Vnc/Decoders/CursorDecoder.cs.
// The pointer's shape (pseudo-encoding -239): pixels in the framebuffer's format, then a bit for every pixel that says whether it belongs to the
// shape.
enum CursorDecoder {
    /// A pointer is 16 to 64 pixels across, 256 on a very dense screen. Anything above is not a pointer.
    static let maxSize = 256

    /// Fills `rgba` (width * height * 4 bytes: red, green, blue, alpha) and says whether any pixel of the shape can be seen at all.
    static func decode(_ reader: VncReader, _ width: Int, _ height: Int, _ rgba: inout [UInt8]) throws -> Bool {
        precondition(rgba.count == width * height * 4)
        for row in 0..<height {
            let pixels = try reader.take(width * 4)
            let start = row * width * 4
            for column in 0..<width {
                rgba[start + column * 4] = pixels[column * 4 + 2]
                rgba[start + column * 4 + 1] = pixels[column * 4 + 1]
                rgba[start + column * 4 + 2] = pixels[column * 4]
            }
        }

        var visible = false
        let maskSize = (width + 7) / 8
        for row in 0..<height {
            // Every row starts at a byte; the leftmost pixel is the highest bit.
            let mask = try reader.take(maskSize)
            let start = row * width * 4
            for column in 0..<width {
                let shown = mask[column >> 3] & (0x80 >> UInt8(column & 7)) != 0
                rgba[start + column * 4 + 3] = shown ? 255 : 0
                visible = visible || shown
            }
        }

        return visible
    }

    /// Takes a shape off the line that is not going to be shown.
    static func skip(_ reader: VncReader, _ width: Int, _ height: Int) throws {
        try reader.skip(Int64(width) * Int64(height) * 4 + Int64((width + 7) / 8) * Int64(height))
    }
}

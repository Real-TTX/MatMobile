import Foundation

// Matgate Mat.Remote/Vnc/Decoders/RreDecoder.cs.
// RRE (2): a background colour and, on top of it, rectangles of one colour each.
enum RreDecoder {
    // A pixel and four 16-bit numbers.
    private static let subrectangleSize = 12

    static func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        var count = try reader.readUInt32()
        target.fill(x, y, width, height, VncPixel.fromWire(try reader.take(4)))

        // The count is the server's word and can be anything; nothing is set aside for it – the rectangles are drawn as they come, some hundred
        // at a time.
        while count > 0 {
            let batch = Int(min(count, 1024))
            let bytes = try reader.take(batch * subrectangleSize)
            for index in 0..<batch {
                let entry = index * subrectangleSize
                let left = Int(bytes[entry + 4]) << 8 | Int(bytes[entry + 5])
                let top = Int(bytes[entry + 6]) << 8 | Int(bytes[entry + 7])
                let subWidth = Int(bytes[entry + 8]) << 8 | Int(bytes[entry + 9])
                let subHeight = Int(bytes[entry + 10]) << 8 | Int(bytes[entry + 11])
                if left + subWidth > width || top + subHeight > height {
                    throw VncError("The VNC server sent a picture that does not fit its own rectangle (RRE).")
                }

                target.fill(x + left, y + top, subWidth, subHeight, VncPixel.fromWire(bytes, at: entry))
            }

            count -= UInt32(batch)
        }
    }
}

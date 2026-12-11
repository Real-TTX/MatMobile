import Foundation

// Matgate Mat.Remote/Vnc/Decoders/HextileDecoder.cs.
// Hextile (5): tiles of 16 x 16 pixels, each either raw or a background with rectangles on it.
enum HextileDecoder {
    private static let tile = 16
    private static let raw: UInt8 = 1
    private static let backgroundSpecified: UInt8 = 2
    private static let foregroundSpecified: UInt8 = 4
    private static let anySubrects: UInt8 = 8
    private static let subrectsColoured: UInt8 = 16

    static func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        // Both colours stay as they are from tile to tile until a tile names new ones. A server has to name the background before it relies on
        // it; one that does not gets black.
        var background = VncPixel.opaque
        var foreground = VncPixel.opaque
        for top in stride(from: 0, to: height, by: tile) {
            let tileHeight = min(tile, height - top)
            for left in stride(from: 0, to: width, by: tile) {
                let tileWidth = min(tile, width - left)
                let kind = try reader.readByte()
                if kind & raw != 0 {
                    let pixels = try reader.take(tileWidth * tileHeight * 4)
                    for row in 0..<tileHeight {
                        let line = target.row(x + left, y + top + row, tileWidth)
                        UnsafeMutableRawPointer(line.baseAddress!).copyMemory(from: pixels.baseAddress! + row * tileWidth * 4, byteCount: tileWidth * 4)
                        VncPixel.makeOpaque(line)
                    }
                    continue
                }

                if kind & backgroundSpecified != 0 {
                    background = VncPixel.fromWire(try reader.take(4))
                }

                target.fill(x + left, y + top, tileWidth, tileHeight, background)
                if kind & foregroundSpecified != 0 {
                    foreground = VncPixel.fromWire(try reader.take(4))
                }

                if kind & anySubrects == 0 { continue }

                let count = Int(try reader.readByte())
                let coloured = kind & subrectsColoured != 0
                let size = coloured ? 6 : 2
                let subrects = try reader.take(count * size)
                for index in 0..<count {
                    var offset = index * size
                    var colour = foreground
                    if coloured {
                        colour = VncPixel.fromWire(subrects, at: offset)
                        offset += 4
                    }

                    // Position and size in half bytes: x and y, then width - 1 and height - 1.
                    let subLeft = Int(subrects[offset] >> 4)
                    let subTop = Int(subrects[offset] & 15)
                    let subWidth = Int(subrects[offset + 1] >> 4) + 1
                    let subHeight = Int(subrects[offset + 1] & 15) + 1
                    if subLeft + subWidth > tileWidth || subTop + subHeight > tileHeight {
                        throw VncError("The VNC server sent a picture that does not fit its own rectangle (Hextile).")
                    }

                    target.fill(x + left + subLeft, y + top + subTop, subWidth, subHeight, colour)
                }
            }
        }
    }
}

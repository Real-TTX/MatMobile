import Foundation

// Matgate Mat.Remote/Vnc/Decoders/CopyRectDecoder.cs, CursorDecoder.cs, RawDecoder.cs, RreDecoder.cs, HextileDecoder.cs – the encodings without
// compression, one Swift file for the five.

// CopyRect (1): the rectangle is a part of the picture the client already has, moved – a window that is dragged, a text that scrolls.
enum CopyRectDecoder {
    static func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        let sourceX = Int(try reader.readUInt16())
        let sourceY = Int(try reader.readUInt16())
        if !target.contains(sourceX, sourceY, width, height) {
            throw VncError("The VNC server asked to copy a part of the picture that lies outside the desktop.")
        }

        target.copy(sourceX: sourceX, sourceY: sourceY, width: width, height: height, x: x, y: y)
    }
}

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

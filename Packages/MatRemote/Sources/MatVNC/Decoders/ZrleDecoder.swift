import Foundation

// Matgate Mat.Remote/Vnc/Decoders/ZrleDecoder.cs. ZRLE (16): tiles of 64 x 64 pixels – raw, one colour, a palette with packed indexes, or runs
// of a colour – all of it inside one zlib stream that lasts for the whole connection.
final class ZrleDecoder {
    private static let tile = 64

    // With the pixel format MatGate asks for, a pixel in this encoding is three bytes: blue, green, red.
    private static let pixelSize = 3

    private let stream = VncInflater()
    private var palette = [UInt32](repeating: 0, count: 127)
    private var tilePixels = [UInt32](repeating: 0, count: 64 * 64)

    func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        stream.begin(reader, length: Int64(try reader.readUInt32()))
        for top in stride(from: 0, to: height, by: Self.tile) {
            let tileHeight = min(Self.tile, height - top)
            for left in stride(from: 0, to: width, by: Self.tile) {
                try decodeTile(target, x + left, y + top, min(Self.tile, width - left), tileHeight)
            }
        }

        try stream.end()
    }

    /// Gives the memory of the zlib stream back.
    func dispose() { stream.dispose() }

    private func decodeTile(_ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        let kind = Int(try stream.readByte())
        if kind == 0 {
            for row in 0..<height {
                let pixels = try stream.take(width * Self.pixelSize)
                let destination = target.row(x, y + row, width)
                for column in 0..<width {
                    destination[column] = VncPixel.fromBgr(pixels[column * 3], pixels[column * 3 + 1], pixels[column * 3 + 2])
                }
            }
            return
        }

        if kind == 1 {
            target.fill(x, y, width, height, try readPixel())
            return
        }

        if kind <= 16 {
            try readPalette(kind)
            try decodePacked(target, x, y, width, height, kind)
            return
        }

        let pixelsInTile = width * height
        if kind == 128 {
            var position = 0
            while position < pixelsInTile {
                let colour = try readPixel()
                let length = try readRunLength(pixelsInTile - position)
                for index in position..<(position + length) { tilePixels[index] = colour }
                position += length
            }
        } else if kind >= 130 {
            let colours = kind - 128
            try readPalette(colours)
            var position = 0
            while position < pixelsInTile {
                var index = Int(try stream.readByte())
                var length = 1
                if index & 128 != 0 {
                    index &= 127
                    length = try readRunLength(pixelsInTile - position)
                }

                if index >= colours { throw Self.broken() }
                for slot in position..<(position + length) { tilePixels[slot] = palette[index] }
                position += length
            }
        } else {
            // 17 to 127 and 129 mean nothing.
            throw Self.broken()
        }

        // Runs go on from one row into the next, so the tile is put together first and drawn then.
        tilePixels.withUnsafeBufferPointer { source in
            for row in 0..<height {
                let destination = target.row(x, y + row, width)
                UnsafeMutableRawPointer(destination.baseAddress!).copyMemory(from: source.baseAddress! + row * width, byteCount: width * 4)
            }
        }
    }

    private func decodePacked(_ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ colours: Int) throws {
        let bits = colours == 2 ? 1 : colours <= 4 ? 2 : 4
        let mask = (1 << bits) - 1
        for row in 0..<height {
            // Every row starts at a byte; the leftmost pixel is in the highest bits.
            let packed = try stream.take((width * bits + 7) / 8)
            let destination = target.row(x, y + row, width)
            for column in 0..<width {
                let bit = column * bits
                let index = (Int(packed[bit >> 3]) >> (8 - bits - (bit & 7))) & mask
                if index >= colours { throw Self.broken() }
                destination[column] = palette[index]
            }
        }
    }

    private func readPixel() throws -> UInt32 {
        let pixel = try stream.take(Self.pixelSize)
        return VncPixel.fromBgr(pixel[0], pixel[1], pixel[2])
    }

    private func readPalette(_ colours: Int) throws {
        let bytes = try stream.take(colours * Self.pixelSize)
        for index in 0..<colours {
            palette[index] = VncPixel.fromBgr(bytes[index * 3], bytes[index * 3 + 1], bytes[index * 3 + 2])
        }
    }

    // One more than the sum of the bytes that follow; a byte below 255 is the last one.
    private func readRunLength(_ most: Int) throws -> Int {
        var length = 1
        while true {
            let part = Int(try stream.readByte())
            length += part
            if length > most {
                // Checked with every byte, so a row of 255s cannot count up for ever.
                throw Self.broken()
            }

            if part != 255 { return length }
        }
    }

    private static func broken() -> VncError {
        VncError("The VNC server sent a picture that cannot be read (ZRLE).")
    }
}

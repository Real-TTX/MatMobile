import Foundation

// Matgate Mat.Remote/Vnc/Decoders/TightDecoder.cs. Tight (7) without JPEG: a rectangle is one colour, or its pixels – as they are, as indexes
// into a palette, or as the difference to what their neighbours predict – packed with one of four zlib streams that last for the whole
// connection. The server only uses JPEG for a client that names a quality level, which MatGate does not.
final class TightDecoder {
    // Below this many bytes the server does not bother to compress.
    private static let minToCompress = 12

    // A pixel is three bytes here – red, green, blue – with the pixel format MatGate asks for.
    private static let pixelSize = 3

    private static let filterCopy = 0
    private static let filterPalette = 1
    private static let filterGradient = 2

    private var streams: [VncInflater?] = [nil, nil, nil, nil]
    private var palette = [UInt32](repeating: 0, count: 256)
    private var above: [UInt8] = []

    func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        let control = Int(try reader.readByte())
        for stream in 0..<4 where control & (1 << stream) != 0 {
            streams[stream]?.reset()
        }

        let method = control >> 4
        if method == 8 {
            let colour = try reader.take(Self.pixelSize)
            target.fill(x, y, width, height, VncPixel.fromBgr(colour[2], colour[1], colour[0]))
            return
        }

        if method == 9 {
            throw VncError("The VNC server sent a JPEG picture although MatGate did not ask for any.")
        }

        // The highest bit clear: packed with the zlib stream the next two bits name. 10 and 14 are the same without zlib (a server that was told
        // not to compress).
        let compressed: Bool
        let filtered: Bool
        if method & 8 == 0 {
            compressed = true
            filtered = method & 4 != 0
        } else if method == 10 || method == 14 {
            compressed = false
            filtered = method == 14
        } else {
            throw Self.broken()
        }

        let filter = filtered ? Int(try reader.readByte()) : Self.filterCopy
        var colours = 0
        let rowSize: Int
        switch filter {
        case Self.filterCopy, Self.filterGradient:
            rowSize = width * Self.pixelSize
        case Self.filterPalette:
            colours = Int(try reader.readByte()) + 1
            let entries = try reader.take(colours * Self.pixelSize)
            for index in 0..<colours {
                palette[index] = VncPixel.fromBgr(entries[index * 3 + 2], entries[index * 3 + 1], entries[index * 3])
            }

            // Two colours take a bit a pixel, more take a byte.
            rowSize = colours <= 2 ? (width + 7) / 8 : width
        default:
            throw Self.broken()
        }

        let size = Int64(rowSize) * Int64(height)
        var inflater: VncInflater?
        if size >= Int64(Self.minToCompress) {
            let length = try Self.readCompactLength(reader)
            if compressed {
                let stream = streams[method & 3] ?? VncInflater()
                streams[method & 3] = stream
                stream.begin(reader, length: Int64(length))
                inflater = stream
            } else if Int64(length) != size {
                throw Self.broken()
            }
        }

        if filter == Self.filterGradient {
            if above.count < rowSize {
                above = [UInt8](repeating: 0, count: rowSize)
            } else {
                for index in 0..<rowSize { above[index] = 0 }
            }
        }

        for row in 0..<height {
            let data = try inflater?.take(rowSize) ?? reader.take(rowSize)
            let destination = target.row(x, y + row, width)
            switch filter {
            case Self.filterCopy:
                for column in 0..<width {
                    destination[column] = VncPixel.fromBgr(data[column * 3 + 2], data[column * 3 + 1], data[column * 3])
                }
            case Self.filterPalette where colours <= 2:
                for column in 0..<width {
                    // The leftmost pixel is the highest bit.
                    let index = Int((data[column >> 3] >> UInt8(7 - (column & 7))) & 1)
                    if index >= colours { throw Self.broken() }
                    destination[column] = palette[index]
                }
            case Self.filterPalette:
                for column in 0..<width {
                    let index = Int(data[column])
                    if index >= colours { throw Self.broken() }
                    destination[column] = palette[index]
                }
            default:
                Self.gradient(data, &above, destination)
            }
        }

        try inflater?.end()
    }

    /// Gives the memory of the zlib streams back.
    func dispose() {
        for stream in streams { stream?.dispose() }
    }

    // The server sent, for every colour of every pixel, how far it is from what the pixels to the left, above and above-left predict (left +
    // above - above-left, kept within 0 and 255). Outside the rectangle there is nothing: zero. `above` holds the row before as red, green,
    // blue and is replaced by this one.
    private static func gradient(_ differences: UnsafeRawBufferPointer, _ above: inout [UInt8], _ destination: UnsafeMutableBufferPointer<UInt32>) {
        var left: [Int] = [0, 0, 0]
        var aboveLeft: [Int] = [0, 0, 0]
        for column in 0..<destination.count {
            for colour in 0..<3 {
                let offset = column * 3 + colour
                let up = Int(above[offset])
                let predicted = min(max(left[colour] + up - aboveLeft[colour], 0), 255)
                let value = differences[offset] &+ UInt8(predicted)
                aboveLeft[colour] = up
                left[colour] = Int(value)
                above[offset] = value
            }

            destination[column] = VncPixel.fromBgr(above[column * 3 + 2], above[column * 3 + 1], above[column * 3])
        }
    }

    // A length in one to three bytes: seven bits each, the lowest first, the top bit saying that more follow; the third byte counts in full.
    private static func readCompactLength(_ reader: VncReader) throws -> Int {
        var part = Int(try reader.readByte())
        var length = part & 0x7F
        if part & 0x80 != 0 {
            part = Int(try reader.readByte())
            length |= (part & 0x7F) << 7
            if part & 0x80 != 0 {
                length |= Int(try reader.readByte()) << 14
            }
        }
        return length
    }

    private static func broken() -> VncError {
        VncError("The VNC server sent a picture that cannot be read (Tight).")
    }
}

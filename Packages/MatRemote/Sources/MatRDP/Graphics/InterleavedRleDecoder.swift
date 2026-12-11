import Foundation

// Matgate Mat.Remote/Rdp/Graphics/InterleavedRleDecoder.cs.
//
// Interleaved RLE (MS-RDPBCGR 2.2.9.1.1.3.1.2.4, decoder pseudo-code in 3.1.9): the compression of bitmaps with 8, 15,
// 16 and 24 bits per pixel. The data is a series of orders, each a header byte with a code and a run length, sometimes
// followed by a longer run length and by pixels or bit masks. Scan lines come bottom-up.
//
// An order only ever refers to the pixel directly above the one it writes, so two scan lines are all the state the
// decoder keeps; every finished line goes straight into the framebuffer. What a hostile server can claim as the size of
// the bitmap therefore costs two lines of memory, not a picture of it.
enum InterleavedRleDecoder {
    // Regular form: the code is the three high bits of the header, the run length the five low bits.
    private static let regularBackgroundRun = 0x0
    private static let regularForegroundRun = 0x1
    private static let regularFgBgImage = 0x2
    private static let regularColorRun = 0x3
    private static let regularColorImage = 0x4

    // Lite form: four bits of code, four bits of run length.
    private static let liteSetForegroundRun = 0xC
    private static let liteSetFgBgImage = 0xD
    private static let liteDitheredRun = 0xE

    // MEGA_MEGA form: the header is the code, a 16-bit run length follows.
    private static let megaMegaBackgroundRun = 0xF0
    private static let megaMegaForegroundRun = 0xF1
    private static let megaMegaFgBgImage = 0xF2
    private static let megaMegaColorRun = 0xF3
    private static let megaMegaColorImage = 0xF4
    private static let megaMegaSetForegroundRun = 0xF6
    private static let megaMegaSetFgBgImage = 0xF7
    private static let megaMegaDitheredRun = 0xF8

    // Single-byte orders.
    private static let specialFgBg1 = 0xF9
    private static let specialFgBg2 = 0xFA
    private static let whitePixel = 0xFD
    private static let blackPixel = 0xFE

    // The bit masks of the two special orders: eight pixels each.
    private static let specialMask1: UInt8 = 0x03
    private static let specialMask2: UInt8 = 0x05

    static func decode(_ data: UnsafeRawBufferPointer, bitsPerPixel: Int, width: Int, height: Int, palette: UnsafeBufferPointer<UInt32>,
                       target: BitmapTarget) -> Bool {
        let bytesPerPixel: Int
        let white: UInt32
        switch bitsPerPixel {
        case 8:
            if palette.count < 256 {
                return false
            }

            // "White" is the last palette entry, whatever colour the palette has there.
            bytesPerPixel = 1
            white = 0xFF

        case 15:
            bytesPerPixel = 2
            white = 0x7FFF

        case 16:
            bytesPerPixel = 2
            white = 0xFFFF

        case 24:
            bytesPerPixel = 3
            white = 0xFF_FFFF

        default:
            return false
        }

        // Two scan lines (the C# rents them from the array pool).
        let lines = UnsafeMutablePointer<UInt32>.allocate(capacity: width * 2)
        defer { lines.deallocate() }
        lines.initialize(repeating: 0, count: width * 2)
        var canvas = Canvas(current: lines, above: lines + width, width: width, height: height, bitsPerPixel: bitsPerPixel, palette: palette,
                            target: target)
        let bytes = UnsafeBufferPointer(start: data.baseAddress?.assumingMemoryBound(to: UInt8.self), count: data.count)
        return decode(bytes, bytesPerPixel: bytesPerPixel, white: white, canvas: &canvas)
    }

    private static func decode(_ data: UnsafeBufferPointer<UInt8>, bytesPerPixel: Int, white: UInt32, canvas: inout Canvas) -> Bool {
        // At 24 bits the lines hold finished framebuffer pixels (the X byte set), so that a finished line is one copy. A
        // value that is written as a pixel gets the byte; the foreground colour, which is only ever XORed onto pixels,
        // must not have it.
        let opaque: UInt32 = bytesPerPixel == 3 ? Bgrx.opaque : 0
        let black = opaque
        var foreground = white
        var firstLine = true
        var insertForeground = false
        var position = 0
        let length = data.count

        while position < length {
            // The first scan line has nothing above it and follows rules of its own. An order that starts on it keeps
            // those rules for all of its pixels, also where it runs over into the second line: that is what the
            // specification's decoder does, and what an encoder therefore counts on.
            if firstLine && canvas.line > 0 {
                firstLine = false
                insertForeground = false
            }

            let header = Int(data[position])
            position += 1
            var code: Int
            var count: Int
            if header & 0xC0 != 0xC0 {
                code = header >> 5
                count = header & 0x1F
                if count == 0 {
                    // A MEGA run: the length is the next byte, counted on from what the header could have held.
                    if position >= length {
                        return false
                    }

                    count = Int(data[position]) + (code == regularFgBgImage ? 1 : 32)
                    position += 1
                } else if code == regularFgBgImage {
                    count *= 8
                }
            } else if header & 0xF0 != 0xF0 {
                code = header >> 4
                count = header & 0x0F
                if count == 0 {
                    if position >= length {
                        return false
                    }

                    count = Int(data[position]) + (code == liteSetFgBgImage ? 1 : 16)
                    position += 1
                } else if code == liteSetFgBgImage {
                    count *= 8
                }
            } else {
                code = header
                count = 0
                if header <= megaMegaDitheredRun && header != 0xF5 {
                    if length - position < 2 {
                        return false
                    }

                    count = Int(data[position]) | Int(data[position + 1]) << 8
                    position += 2
                }
            }

            if code == regularBackgroundRun || code == megaMegaBackgroundRun {
                if canvas.remaining < count {
                    return false
                }

                if insertForeground {
                    // Two background runs in a row would be one run, so an encoder only writes them when a single
                    // foreground pixel lies between: it is implied, and counted in the length of the second run.
                    if count == 0 {
                        return false
                    }

                    if firstLine {
                        canvas.fill(1, foreground | opaque)
                    } else {
                        canvas.xorAbove(1, foreground)
                    }

                    count -= 1
                }

                if firstLine {
                    canvas.fill(count, black)
                } else {
                    canvas.copyAbove(count)
                }

                insertForeground = true
                continue
            }

            insertForeground = false
            switch code {
            case regularForegroundRun, megaMegaForegroundRun, liteSetForegroundRun, megaMegaSetForegroundRun:
                if code == liteSetForegroundRun || code == megaMegaSetForegroundRun {
                    if length - position < bytesPerPixel {
                        return false
                    }

                    foreground = readPixel(data, position, bytesPerPixel)
                    position += bytesPerPixel
                }

                if canvas.remaining < count {
                    return false
                }

                if firstLine {
                    canvas.fill(count, foreground | opaque)
                } else {
                    canvas.xorAbove(count, foreground)
                }

            case liteDitheredRun, megaMegaDitheredRun:
                // The run length counts pairs of pixels here.
                if length - position < bytesPerPixel * 2 || canvas.remaining < count * 2 {
                    return false
                }

                let first = readPixel(data, position, bytesPerPixel) | opaque
                let second = readPixel(data, position + bytesPerPixel, bytesPerPixel) | opaque
                position += bytesPerPixel * 2
                canvas.alternate(count, first, second)

            case regularColorRun, megaMegaColorRun:
                if length - position < bytesPerPixel || canvas.remaining < count {
                    return false
                }

                canvas.fill(count, readPixel(data, position, bytesPerPixel) | opaque)
                position += bytesPerPixel

            case regularFgBgImage, megaMegaFgBgImage, liteSetFgBgImage, megaMegaSetFgBgImage:
                if code == liteSetFgBgImage || code == megaMegaSetFgBgImage {
                    if length - position < bytesPerPixel {
                        return false
                    }

                    foreground = readPixel(data, position, bytesPerPixel)
                    position += bytesPerPixel
                }

                // One bit per pixel; the last mask byte may be used only in part.
                let maskBytes = (count + 7) / 8
                if length - position < maskBytes || canvas.remaining < count {
                    return false
                }

                canvas.fgBgImage(data.baseAddress! + position, count, foreground, opaque, firstLine)
                position += maskBytes

            case regularColorImage, megaMegaColorImage:
                let bytes = count * bytesPerPixel
                if length - position < bytes || canvas.remaining < count {
                    return false
                }

                if count > 0 {
                    canvas.copy(UnsafeRawPointer(data.baseAddress! + position), count, bytesPerPixel, opaque)
                }

                position += bytes

            case specialFgBg1, specialFgBg2:
                if canvas.remaining < 8 {
                    return false
                }

                var mask = code == specialFgBg1 ? specialMask1 : specialMask2
                canvas.fgBgImage(&mask, 8, foreground, opaque, firstLine)

            case whitePixel:
                if canvas.remaining < 1 {
                    return false
                }

                canvas.fill(1, white | opaque)

            case blackPixel:
                if canvas.remaining < 1 {
                    return false
                }

                canvas.fill(1, black)

            default:
                // 0xA0..0xBF, 0xF5, 0xFB, 0xFC and 0xFF are no orders.
                return false
            }
        }

        // Data that ends early leaves lines of the bitmap undefined: that is not a bitmap.
        return canvas.isComplete
    }

    @inline(__always)
    private static func readPixel(_ data: UnsafeBufferPointer<UInt8>, _ position: Int, _ bytesPerPixel: Int) -> UInt32 {
        switch bytesPerPixel {
        case 1:
            return UInt32(data[position])
        case 2:
            return UInt32(data[position]) | UInt32(data[position + 1]) << 8
        default:
            return UInt32(data[position]) | UInt32(data[position + 1]) << 8 | UInt32(data[position + 2]) << 16
        }
    }

    // The scan line being written and the one above it. Every method writes a number of pixels the caller has checked
    // against `remaining`, moves on line by line, and hands each finished line to the framebuffer.
    private struct Canvas {
        private let target: BitmapTarget
        private let palette: UnsafeBufferPointer<UInt32>
        private let bitsPerPixel: Int
        private let width: Int
        private let height: Int
        private var current: UnsafeMutablePointer<UInt32>
        private var above: UnsafeMutablePointer<UInt32>
        private var x = 0

        /// Finished scan lines, counted from the bottom of the bitmap.
        private(set) var line = 0

        init(current: UnsafeMutablePointer<UInt32>, above: UnsafeMutablePointer<UInt32>, width: Int, height: Int, bitsPerPixel: Int,
             palette: UnsafeBufferPointer<UInt32>, target: BitmapTarget) {
            self.current = current
            self.above = above
            self.width = width
            self.height = height
            self.bitsPerPixel = bitsPerPixel
            self.palette = palette
            self.target = target
        }

        var remaining: Int { (height - line) * width - x }

        var isComplete: Bool { line == height }

        mutating func fill(_ count: Int, _ pixel: UInt32) {
            var count = count
            while count > 0 {
                let chunk = min(count, width - x)
                (current + x).update(repeating: pixel, count: chunk)
                count -= chunk
                advance(chunk)
            }
        }

        mutating func copyAbove(_ count: Int) {
            var count = count
            while count > 0 {
                let chunk = min(count, width - x)
                (current + x).update(from: above + x, count: chunk)
                count -= chunk
                advance(chunk)
            }
        }

        mutating func xorAbove(_ count: Int, _ foreground: UInt32) {
            var count = count
            while count > 0 {
                let chunk = min(count, width - x)
                let run = current + x
                let up = above + x
                for i in 0..<chunk {
                    run[i] = up[i] ^ foreground
                }

                count -= chunk
                advance(chunk)
            }
        }

        mutating func alternate(_ pairs: Int, _ first: UInt32, _ second: UInt32) {
            var count = pairs * 2
            var odd = false
            while count > 0 {
                let chunk = min(count, width - x)
                let run = current + x
                for i in 0..<chunk {
                    run[i] = odd ? second : first
                    odd.toggle()
                }

                count -= chunk
                advance(chunk)
            }
        }

        /// `pixels` pixels as they are in the data, `bytesPerPixel` bytes each.
        mutating func copy(_ source: UnsafeRawPointer, _ pixels: Int, _ bytesPerPixel: Int, _ opaque: UInt32) {
            var source = source
            var pixels = pixels
            while pixels > 0 {
                let chunk = min(pixels, width - x)
                let run = current + x
                switch bytesPerPixel {
                case 1:
                    for i in 0..<chunk {
                        run[i] = UInt32(source.load(fromByteOffset: i, as: UInt8.self))
                    }

                case 2:
                    for i in 0..<chunk {
                        run[i] = UInt32(UInt16(littleEndian: source.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
                    }

                default:
                    Bgrx.packedBgr(source, byteCount: chunk * 3, run, opaque: opaque)
                }

                source += chunk * bytesPerPixel
                pixels -= chunk
                advance(chunk)
            }
        }

        /// One bit per pixel, low bit first: set means the pixel above XOR the foreground colour, clear means the pixel
        /// above. On the first scan line "the pixel above" is black.
        mutating func fgBgImage(_ masks: UnsafePointer<UInt8>, _ count: Int, _ foreground: UInt32, _ opaque: UInt32, _ firstLine: Bool) {
            var count = count
            var index = 0
            while count > 0 {
                var mask = UInt32(masks[index])
                index += 1
                var bits = min(count, 8)
                count -= bits
                while bits > 0 {
                    let chunk = min(bits, width - x)
                    let run = current + x
                    if firstLine {
                        for i in 0..<chunk {
                            run[i] = (mask >> UInt32(i)) & 1 != 0 ? foreground | opaque : opaque
                        }
                    } else {
                        let up = above + x
                        for i in 0..<chunk {
                            run[i] = (mask >> UInt32(i)) & 1 != 0 ? up[i] ^ foreground : up[i]
                        }
                    }

                    mask >>= UInt32(chunk)
                    bits -= chunk
                    advance(chunk)
                }
            }
        }

        @inline(__always)
        private mutating func advance(_ pixels: Int) {
            x += pixels
            if x < width {
                return
            }

            // The data is bottom-up: the first line that gets finished is the last row of the bitmap.
            if let destination = target.row(height - 1 - line) {
                Bgrx.fromValues(current + target.firstColumn, destination, count: target.columnCount, bitsPerPixel: bitsPerPixel, palette: palette)
            }

            let finished = current
            current = above
            above = finished
            x = 0
            line += 1
        }
    }
}

import Foundation

// Matgate Mat.Remote/Rdp/Graphics/PlanarDecoder.cs.
//
// RDP 6.0 bitmap compression (MS-RDPEGDI 2.2.2.5.1 and 3.1.9), the codec of compressed bitmaps with 32 bits per pixel. A
// format header byte, then the colour planes one after the other - alpha (optional), red, green, blue, or alpha, luma,
// orange chroma, green chroma - each either raw or run-length encoded line by line. As in every bitmap update the scan
// lines come bottom-up.
//
// The planes of one scan line are decoded side by side, so the decoder keeps one line per plane and writes every
// finished line straight into the framebuffer.
enum PlanarDecoder {
    // The format header: colour loss level in the three low bits, then one flag per bit; the two high bits are reserved.
    private static let colorLossLevelMask = 0x07
    private static let chromaSubsampling = 0x08
    private static let runLengthEncoded = 0x10
    private static let noAlpha = 0x20

    private struct ColorFormat {
        let colorLossLevel: Int
        let subsampled: Bool
        let hasAlpha: Bool
    }

    static func decode(_ data: UnsafeRawBufferPointer, width: Int, height: Int, target: BitmapTarget) -> Bool {
        guard let base = data.baseAddress, data.count > 0 else {
            return false
        }

        let bytes = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: data.count)
        let header = Int(bytes[0])
        let colors = ColorFormat(colorLossLevel: header & colorLossLevelMask, subsampled: header & chromaSubsampling != 0, hasAlpha: header & noAlpha == 0)
        if colors.subsampled && colors.colorLossLevel == 0 {
            // Only chroma can be subsampled, and without a colour loss level the planes are red, green and blue.
            return false
        }

        // A subsampled chroma plane has one value for two columns and two lines; an odd last one stands alone.
        let chromaWidth = colors.subsampled ? (width + 1) / 2 : width
        let chromaHeight = colors.subsampled ? (height + 1) / 2 : height
        return header & runLengthEncoded != 0
            ? decodeRunLengthPlanes(bytes, width: width, height: height, chromaWidth: chromaWidth, chromaHeight: chromaHeight, colors: colors, target: target)
            : decodeRawPlanes(bytes, width: width, height: height, chromaWidth: chromaWidth, chromaHeight: chromaHeight, colors: colors, target: target)
    }

    private static func decodeRawPlanes(_ data: UnsafeBufferPointer<UInt8>, width: Int, height: Int, chromaWidth: Int, chromaHeight: Int,
                                        colors: ColorFormat, target: BitmapTarget) -> Bool {
        let planeSize = width * height
        let chromaSize = chromaWidth * chromaHeight

        // The alpha plane comes first and is not needed: the framebuffer has no alpha.
        let lumaOrRed = 1 + (colors.hasAlpha ? planeSize : 0)
        let orangeOrGreen = lumaOrRed + planeSize
        let greenOrBlue = orangeOrGreen + chromaSize

        // One byte of padding may follow the planes; it is ignored like anything else after them.
        if greenOrBlue + chromaSize > data.count {
            return false
        }

        let base = data.baseAddress!
        for row in target.firstRow..<(target.firstRow + target.rowCount) {
            let line = height - 1 - row
            let chromaLine = colors.subsampled ? line / 2 : line
            writeRow(base + lumaOrRed + line * width,
                     base + orangeOrGreen + chromaLine * chromaWidth,
                     base + greenOrBlue + chromaLine * chromaWidth,
                     target.row(row)!, count: target.columnCount, firstColumn: target.firstColumn, colors: colors)
        }

        return true
    }

    private static func decodeRunLengthPlanes(_ data: UnsafeBufferPointer<UInt8>, width: Int, height: Int, chromaWidth: Int, chromaHeight: Int,
                                              colors: ColorFormat, target: BitmapTarget) -> Bool {
        // The planes follow each other without a length: where one begins is only known once the one before it has been
        // read to its end.
        var position = 1
        if colors.hasAlpha && !skipPlane(data, &position, width: width, height: height) {
            return false
        }

        var lumaOrRedPosition = position
        if !skipPlane(data, &position, width: width, height: height) {
            return false
        }

        var orangeOrGreenPosition = position
        if !skipPlane(data, &position, width: chromaWidth, height: chromaHeight) {
            return false
        }

        var greenOrBluePosition = position

        // One scan line per plane, and one more for the values of a line as they are written in the data (the C# rents
        // them from the array pool).
        let total = width * 2 + chromaWidth * 2
        let lines = UnsafeMutablePointer<UInt8>.allocate(capacity: total)
        defer { lines.deallocate() }
        lines.initialize(repeating: 0, count: total)
        let lumaOrRed = UnsafeMutableBufferPointer(start: lines, count: width)
        let orangeOrGreen = UnsafeMutableBufferPointer(start: lines + width, count: chromaWidth)
        let greenOrBlue = UnsafeMutableBufferPointer(start: lines + width + chromaWidth, count: chromaWidth)
        let written = lines + width + chromaWidth * 2
        for line in 0..<height {
            if !decodeLine(data, &lumaOrRedPosition, lumaOrRed, written, first: line == 0) {
                return false
            }

            if !colors.subsampled || line & 1 == 0 {
                if !decodeLine(data, &orangeOrGreenPosition, orangeOrGreen, written, first: line == 0)
                    || !decodeLine(data, &greenOrBluePosition, greenOrBlue, written, first: line == 0) {
                    return false
                }
            }

            if let destination = target.row(height - 1 - line) {
                writeRow(UnsafePointer(lumaOrRed.baseAddress!), UnsafePointer(orangeOrGreen.baseAddress!), UnsafePointer(greenOrBlue.baseAddress!),
                         destination, count: target.columnCount, firstColumn: target.firstColumn, colors: colors)
            }
        }

        return true
    }

    /// Decodes one scan line of a run-length encoded plane (MS-RDPEGDI 3.1.9.2). On entry the line holds the scan line
    /// before it: the values of every line but the first are deltas to that one. `written` is room for one scan line.
    private static func decodeLine(_ data: UnsafeBufferPointer<UInt8>, _ position: inout Int, _ line: UnsafeMutableBufferPointer<UInt8>,
                                   _ written: UnsafeMutablePointer<UInt8>, first: Bool) -> Bool {
        // First the segments are laid out as the values they stand for, then the deltas are added to the line before in
        // one go: a segment has fifteen raw values at most, too few to be worth a loop of their own.
        let values = first ? line.baseAddress! : written
        let count = line.count
        var x = 0

        // What a run repeats: the last raw value of this scan line, zero as long as there was none.
        var last: UInt8 = 0
        while x < count {
            var rawCount = 0
            var runLength = 0
            if !readSegment(data, &position, room: count - x, &rawCount, &runLength) {
                return false
            }

            if rawCount > 0 {
                (values + x).update(from: data.baseAddress! + position, count: rawCount)
                position += rawCount
                x += rawCount
                last = values[x - 1]
            }

            (values + x).update(repeating: last, count: runLength)
            x += runLength
        }

        if !first {
            addDeltas(written, line.baseAddress!, count: count)
        }

        return true
    }

    /// Adds a scan line of deltas, as they are written in the data, to the scan line before it.
    @inline(__always)
    private static func addDeltas(_ written: UnsafePointer<UInt8>, _ line: UnsafeMutablePointer<UInt8>, count: Int) {
        // The arithmetic of bytes wraps around as it has to (the C# does it a vector of bytes at a time).
        for i in 0..<count {
            line[i] = line[i] &+ delta(written[i])
        }
    }

    /// A delta as it is written: its sign is the lowest bit, so that small deltas of either sign are small bytes. An even
    /// byte is half of itself, an odd one minus (half of itself plus one) - as a byte to add.
    @inline(__always)
    private static func delta(_ written: UInt8) -> UInt8 {
        (written >> 1) ^ (0 &- (written & 1))
    }

    /// Finds the end of a run-length encoded plane without decoding it.
    private static func skipPlane(_ data: UnsafeBufferPointer<UInt8>, _ position: inout Int, width: Int, height: Int) -> Bool {
        for _ in 0..<height {
            var x = 0
            while x < width {
                var rawCount = 0
                var runLength = 0
                if !readSegment(data, &position, room: width - x, &rawCount, &runLength) {
                    return false
                }

                position += rawCount
                x += rawCount + runLength
            }
        }

        return true
    }

    /// Reads the control byte of a segment (MS-RDPEGDI 2.2.2.5.1.2) and checks that the segment fits into what is left of
    /// the scan line and that its raw values are there. On return position is at the raw values.
    @inline(__always)
    private static func readSegment(_ data: UnsafeBufferPointer<UInt8>, _ position: inout Int, room: Int, _ rawCount: inout Int,
                                    _ runLength: inout Int) -> Bool {
        rawCount = 0
        runLength = 0
        if position >= data.count {
            return false
        }

        let control = Int(data[position])
        position += 1
        runLength = control & 0x0F
        rawCount = control >> 4

        // A run is at least three long, which leaves the lengths 1 and 2 free to mean a long run without raw values: 16
        // or 32 plus what would otherwise be the raw count.
        if runLength == 1 {
            runLength = 16 + rawCount
            rawCount = 0
        } else if runLength == 2 {
            runLength = 32 + rawCount
            rawCount = 0
        }

        // A zero control byte is forbidden; it would also be a segment that never gets anywhere.
        return control != 0 && rawCount + runLength <= room && rawCount <= data.count - position
    }

    /// Combines one scan line of the three colour planes into `count` framebuffer pixels, from `firstColumn` on. The chroma
    /// lines are narrower than the luma line when the chroma is subsampled.
    @inline(__always)
    private static func writeRow(_ lumaOrRed: UnsafePointer<UInt8>, _ orangeOrGreen: UnsafePointer<UInt8>, _ greenOrBlue: UnsafePointer<UInt8>,
                                 _ destination: UnsafeMutablePointer<UInt32>, count: Int, firstColumn: Int, colors: ColorFormat) {
        if colors.colorLossLevel == 0 {
            // (The C# widens a vector of bytes from each plane into four vectors of pixels; the loop is left to the optimiser.)
            let red = lumaOrRed + firstColumn
            let green = orangeOrGreen + firstColumn
            let blue = greenOrBlue + firstColumn
            for i in 0..<count {
                destination[i] = Bgrx.store(Bgrx.opaque | UInt32(red[i]) << 16 | UInt32(green[i]) << 8 | UInt32(blue[i]))
            }

            return
        }

        // AYCoCg (MS-RDPEGDI 3.1.9.1.2): R = Y + Co/2 - Cg/2, G = Y + Cg/2, B = Y - Co/2 - Cg/2, where Co and Cg are 9-bit
        // values that lost their low bits (the colour loss level) to fit a byte and to compress better. Shifting back by
        // one bit less gives Co/2 and Cg/2 directly, as a signed byte.
        let shift = UInt8(colors.colorLossLevel - 1)
        let chromaShift = colors.subsampled ? 1 : 0

        // Windows servers compute Co the wrong way round when the bitmap has no alpha, and the specification tells clients
        // to make up for it by swapping red and blue (note in 3.1.9.1.2). With an alpha plane the transform is the one above.
        let orangeSign = colors.hasAlpha ? 1 : -1
        for i in 0..<count {
            let column = firstColumn + i
            let chromaColumn = column >> chromaShift
            let luma = Int(lumaOrRed[column])
            let orange = Int(Int8(bitPattern: orangeOrGreen[chromaColumn] << shift)) * orangeSign
            let green = Int(Int8(bitPattern: greenOrBlue[chromaColumn] << shift))
            let rest = luma - green
            destination[i] = Bgrx.store(Bgrx.opaque | clamp(rest + orange) << 16 | clamp(luma + green) << 8 | clamp(rest - orange))
        }
    }

    /// The transform leaves the range of a byte for colours the colour loss moved: those take the nearest value.
    @inline(__always)
    private static func clamp(_ value: Int) -> UInt32 { UInt32(min(max(value, 0), 255)) }
}

import Foundation

// Matgate Mat.Remote/Rdp/Channels/DeviceIndependentBitmap.cs.
//
// CF_DIB - a picture on the Windows clipboard: a BITMAPINFOHEADER (or one of its longer successors), the
// colour masks or the palette when the format has them, then the pixels. A .bmp file is the same thing behind
// a file header of 14 bytes that says where the pixels start, and that is what a decoder can read.
public enum DeviceIndependentBitmap {
    public static let formatId = ClipboardFormats.dib

    private static let fileHeaderLength = 14
    private static let infoHeaderLength = 40
    private static let bitFields: UInt32 = 3
    private static let alphaBitFields: UInt32 = 6

    // Clipboard data to a .bmp file, or nil when the data is not a bitmap this understands.
    public static func toBmp<C: Collection>(_ data: C) -> [UInt8]? where C.Element == UInt8 {
        let dib = Array(data)
        guard let pixels = pixelOffset(dib) else {
            return nil
        }

        var bmp = [UInt8](repeating: 0, count: fileHeaderLength)
        bmp[0] = UInt8(ascii: "B")
        bmp[1] = UInt8(ascii: "M")
        // C#: (uint) casts, which wrap where a plain Swift conversion would trap (4 GB and more).
        put32(&bmp, 2, UInt32(truncatingIfNeeded: fileHeaderLength + dib.count))
        put32(&bmp, 10, UInt32(truncatingIfNeeded: fileHeaderLength + pixels))
        bmp.append(contentsOf: dib)
        return bmp
    }

    // A .bmp file to clipboard data, or nil when it is not one. Without the file header nothing says where
    // the pixels start, so they have to follow the palette directly: a gap the file left there is closed.
    public static func fromBmp<C: Collection>(_ data: C) -> [UInt8]? where C.Element == UInt8 {
        let bmp = Array(data)
        if bmp.count < fileHeaderLength || bmp[0] != UInt8(ascii: "B") || bmp[1] != UInt8(ascii: "M") {
            return nil
        }

        let dib = Array(bmp[fileHeaderLength...])
        guard let pixels = pixelOffset(dib) else {
            return nil
        }

        // Compared as Int64: a file of 4 GB or more must not trap a conversion to UInt32.
        let stated = Int64(read32(bmp, 10))
        let headers = Int64(fileHeaderLength + pixels)
        if stated == 0 || stated == headers {
            return dib
        }

        if stated < headers || stated > Int64(bmp.count) {
            return nil
        }

        return Array(dib[0..<pixels]) + Array(bmp[Int(stated)...])
    }

    // Where the pixels start, counted from the start of the header: after the header itself, the three colour
    // masks that follow a 40-byte header with BI_BITFIELDS (the longer headers hold them inside), and the
    // palette.
    private static func pixelOffset(_ dib: [UInt8]) -> Int? {
        if dib.count < infoHeaderLength {
            return nil
        }

        let header = read32(dib, 0)
        let bits = UInt16(dib[14]) | UInt16(dib[15]) << 8
        let compression = read32(dib, 16)
        let used = read32(dib, 32)
        if header < UInt32(infoHeaderLength) || header > UInt32(dib.count) || ![1, 4, 8, 16, 24, 32].contains(bits) {
            return nil
        }

        // A palette is as long as the header says, or - when it says nothing - as the bit depth allows.
        let colours: UInt32 = used != 0 ? used : bits <= 8 ? 1 << UInt32(bits) : 0
        if bits <= 8 && colours > 1 << UInt32(bits) {
            return nil
        }

        let masks: Int64 = header != UInt32(infoHeaderLength) ? 0 : compression == bitFields ? 12 : compression == alphaBitFields ? 16 : 0
        let start = Int64(header) + masks + Int64(colours) * 4
        if start > Int64(dib.count) {
            return nil
        }

        return Int(start)
    }

    private static func read32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }

    private static func put32(_ data: inout [UInt8], _ at: Int, _ value: UInt32) {
        for i in 0..<4 { data[at + i] = UInt8((value >> (8 * UInt32(i))) & 0xFF) }
    }
}

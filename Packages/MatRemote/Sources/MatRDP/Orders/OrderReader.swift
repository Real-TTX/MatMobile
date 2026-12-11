import Foundation

// Matgate Mat.Remote/Rdp/Orders/OrderReader.cs.
//
// Reads the bytes of an orders update. Everything in them was written by the server, so no read trusts a length: reading
// past the end sets `failed` and yields zeros from then on. A parser reads a whole order and looks at `failed` once,
// before anything of the order is drawn or kept - cheaper than an error per field, and nothing can escape.
//
// The bytes are only borrowed: a reader lives inside the call that has them.
struct OrderReader {
    private let data: UnsafeRawBufferPointer
    private var position = 0
    private(set) var failed = false

    init(_ data: UnsafeRawBufferPointer) {
        self.data = data
    }

    var remaining: Int { data.count - position }

    private mutating func take(_ count: Int) -> Bool {
        if failed || count < 0 || count > data.count - position {
            failed = true
            position = data.count
            return false
        }

        return true
    }

    mutating func u8() -> Int {
        if !take(1) {
            return 0
        }

        defer { position += 1 }
        return Int(data[position])
    }

    mutating func i8() -> Int { Int(Int8(truncatingIfNeeded: u8())) }

    mutating func u16() -> Int {
        if !take(2) {
            return 0
        }

        defer { position += 2 }
        return Int(data[position]) | Int(data[position + 1]) << 8
    }

    mutating func i16() -> Int { Int(Int16(truncatingIfNeeded: u16())) }

    mutating func u32() -> UInt32 {
        if !take(4) {
            return 0
        }

        defer { position += 4 }
        return UInt32(data[position]) | UInt32(data[position + 1]) << 8 | UInt32(data[position + 2]) << 16 | UInt32(data[position + 3]) << 24
    }

    /// Three bytes as one little-endian value: a TS_COLOR as it is on the wire.
    mutating func u24() -> Int {
        if !take(3) {
            return 0
        }

        defer { position += 3 }
        return Int(data[position]) | Int(data[position + 1]) << 8 | Int(data[position + 2]) << 16
    }

    /// The next `count` bytes (no copy); empty when they are not there.
    mutating func bytes(_ count: Int) -> UnsafeRawBufferPointer {
        if !take(count) {
            return UnsafeRawBufferPointer(start: nil, count: 0)
        }

        defer { position += count }
        return UnsafeRawBufferPointer(rebasing: data[position..<(position + count)])
    }

    mutating func skip(_ count: Int) {
        if take(count) {
            position += count
        }
    }

    /// TWO_BYTE_UNSIGNED_ENCODING (MS-RDPEGDI 2.2.2.2.1.2.1.2): 7 bits, or 15 when the top bit of the first byte is set; the
    /// first byte holds the high bits.
    mutating func twoByteUnsigned() -> Int {
        let first = u8()
        return first & 0x80 == 0 ? first : (first & 0x7F) << 8 | u8()
    }

    /// FOUR_BYTE_UNSIGNED_ENCODING (2.2.2.2.1.2.1.4): the top two bits of the first byte count the bytes that follow (0 to 3);
    /// together at most 30 bits, big-endian.
    mutating func fourByteUnsigned() -> Int {
        let first = u8()
        var value = first & 0x3F
        var count = first >> 6
        while count > 0 {
            value = value << 8 | u8()
            count -= 1
        }

        return value
    }

    /// The packed signed values of DELTA_RECTS_FIELD (2.2.2.2.1.1.1.5): 7 bits, or 15 when the top bit of the first byte is
    /// set; either way the highest remaining bit is the sign.
    mutating func deltaValue() -> Int {
        let first = u8()
        if first & 0x80 == 0 {
            return first & 0x40 != 0 ? (first & 0x7F) - 0x80 : first
        }

        let value = (first & 0x7F) << 8 | u8()
        return value & 0x4000 != 0 ? value - 0x8000 : value
    }
}

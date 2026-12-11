import Foundation

// What Apple Remote Desktop's key agreement needs of big numbers (C#: System.Numerics.BigInteger): unsigned numbers from and to big-endian
// bytes, and ModPow – nothing more. Limbs of 32 bits, the lowest first; the remainder by Knuth's algorithm D (The Art of Computer Programming,
// vol. 2, 4.3.1). Apple uses 1024 bits; the handshake keeps a server below 4096.
struct VncBigInteger: Equatable, Comparable, CustomStringConvertible {
    /// The lowest limb first, no leading zero limbs (zero = []).
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    init(_ value: UInt64) {
        self.init(limbs: [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)])
    }

    /// Most significant byte first.
    init<C: Collection>(bigEndian bytes: C) where C.Element == UInt8 {
        var limbs = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (index, byte) in bytes.reversed().enumerated() {
            limbs[index / 4] |= UInt32(byte) << UInt32((index % 4) * 8)
        }
        self.init(limbs: limbs)
    }

    var isZero: Bool { limbs.isEmpty }

    var description: String { bigEndianBytes().map { String(format: "%02X", $0) }.joined() }

    /// Most significant byte first, without leading zeros (zero = []).
    func bigEndianBytes() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(limbs.count * 4)
        for limb in limbs.reversed() {
            for shift in stride(from: 24, through: 0, by: -8) {
                bytes.append(UInt8(truncatingIfNeeded: limb >> UInt32(shift)))
            }
        }
        if let first = bytes.firstIndex(where: { $0 != 0 }) { return Array(bytes[first...]) }
        return []
    }

    /// Exactly `size` bytes, most significant first (the number has to fit).
    func bigEndianBytes(size: Int) -> [UInt8] {
        let bytes = bigEndianBytes()
        precondition(bytes.count <= size, "VncBigInteger does not fit")
        return [UInt8](repeating: 0, count: size - bytes.count) + bytes
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    static func < (a: VncBigInteger, b: VncBigInteger) -> Bool { compare(a.limbs, b.limbs) < 0 }

    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        for index in stride(from: a.count - 1, through: 0, by: -1) where a[index] != b[index] {
            return a[index] < b[index] ? -1 : 1
        }
        return 0
    }

    private static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        if a.isEmpty || b.isEmpty { return [] }
        var result = [UInt32](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            let ai = UInt64(a[i])
            if ai == 0 { continue }
            for j in 0..<b.count {
                let t = ai * UInt64(b[j]) + UInt64(result[i + j]) + carry
                result[i + j] = UInt32(truncatingIfNeeded: t)
                carry = t >> 32
            }
            result[i + b.count] = UInt32(truncatingIfNeeded: carry)
        }
        while let last = result.last, last == 0 { result.removeLast() }
        return result
    }

    /// a mod m; m has no leading zero limbs and is not zero.
    private static func remainder(_ a: [UInt32], _ m: [UInt32]) -> [UInt32] {
        if compare(a, m) < 0 { return a }
        if m.count == 1 {
            let divisor = UInt64(m[0])
            var rest: UInt64 = 0
            for limb in a.reversed() { rest = (rest << 32 | UInt64(limb)) % divisor }
            return rest == 0 ? [] : [UInt32(rest)]
        }

        // Normalise: the divisor's top bit set.
        let shift = UInt32(m[m.count - 1].leadingZeroBitCount)
        let n = m.count
        var vn = [UInt32](repeating: 0, count: n)
        var un = [UInt32](repeating: 0, count: a.count + 1)
        if shift == 0 {
            for i in 0..<n { vn[i] = m[i] }
            for i in 0..<a.count { un[i] = a[i] }
        } else {
            for i in stride(from: n - 1, to: 0, by: -1) { vn[i] = (m[i] << shift) | (m[i - 1] >> (32 - shift)) }
            vn[0] = m[0] << shift
            un[a.count] = a[a.count - 1] >> (32 - shift)
            for i in stride(from: a.count - 1, to: 0, by: -1) { un[i] = (a[i] << shift) | (a[i - 1] >> (32 - shift)) }
            un[0] = a[0] << shift
        }

        let base: UInt64 = 1 << 32
        let top = UInt64(vn[n - 1]), second = UInt64(vn[n - 2])
        for j in stride(from: a.count - n, through: 0, by: -1) {
            let numerator = UInt64(un[j + n]) << 32 | UInt64(un[j + n - 1])
            var qhat = numerator / top
            var rhat = numerator % top
            while qhat >= base || qhat * second > (rhat << 32 | UInt64(un[j + n - 2])) {
                qhat -= 1
                rhat += top
                if rhat >= base { break }
            }

            // Multiply and subtract.
            var borrow: Int64 = 0
            for i in 0..<n {
                let product = qhat * UInt64(vn[i])
                let t = Int64(un[i + j]) - borrow - Int64(product & 0xFFFF_FFFF)
                un[i + j] = UInt32(truncatingIfNeeded: t)
                borrow = Int64(product >> 32) - (t >> 32)
            }
            let t = Int64(un[j + n]) - borrow
            un[j + n] = UInt32(truncatingIfNeeded: t)

            if t < 0 {
                // One too many: add the divisor back.
                var carry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(un[i + j]) + UInt64(vn[i]) + carry
                    un[i + j] = UInt32(truncatingIfNeeded: sum)
                    carry = sum >> 32
                }
                un[j + n] = UInt32(truncatingIfNeeded: UInt64(un[j + n]) + carry)
            }
        }

        // The remainder, shifted back.
        var rest = [UInt32](repeating: 0, count: n)
        if shift == 0 {
            for i in 0..<n { rest[i] = un[i] }
        } else {
            for i in 0..<n { rest[i] = (un[i] >> shift) | (un[i + 1] << (32 - shift)) }
        }
        while let last = rest.last, last == 0 { rest.removeLast() }
        return rest
    }

    static func % (a: VncBigInteger, m: VncBigInteger) -> VncBigInteger {
        precondition(!m.isZero, "VncBigInteger: division by zero")
        return VncBigInteger(limbs: remainder(a.limbs, m.limbs))
    }

    static func * (a: VncBigInteger, b: VncBigInteger) -> VncBigInteger {
        VncBigInteger(limbs: multiply(a.limbs, b.limbs))
    }

    /// base ^ exponent mod modulus (modulus > 1), square and multiply from the top bit.
    static func modPow(_ base: VncBigInteger, _ exponent: VncBigInteger, _ modulus: VncBigInteger) -> VncBigInteger {
        precondition(!modulus.isZero, "VncBigInteger: modulus zero")
        let m = modulus.limbs
        let b = remainder(base.limbs, m)
        var result: [UInt32] = remainder([1], m)
        for limb in exponent.limbs.reversed() {
            for bit in stride(from: 31, through: 0, by: -1) {
                result = remainder(multiply(result, result), m)
                if (limb >> UInt32(bit)) & 1 == 1 {
                    result = remainder(multiply(result, b), m)
                }
            }
        }
        return VncBigInteger(limbs: result)
    }
}

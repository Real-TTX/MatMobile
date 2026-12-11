// Matgate Mat.Remote/Rdp/Security/Md4.cs.

/// MD4 as in RFC 1320. NTLM turns the password into its key with it, and .NET offers no MD4: on Linux OpenSSL 3
/// keeps it in the legacy provider, which is not loaded. (On Apple's systems CommonCrypto's CC_MD4 is deprecated, and
/// CryptoKit never had it.) As a hash it has been broken since the nineties - it is here because the protocol says
/// so, not because anything should rely on it.
public enum Md4 {
    public static let hashSize = 16
    private static let blockSize = 64

    public static func hashData(_ data: [UInt8]) -> [UInt8] {
        var hash = [UInt8](repeating: 0, count: hashSize)
        data.withUnsafeBufferPointer { input in
            hash.withUnsafeMutableBufferPointer { compute(input, into: $0) }
        }
        return hash
    }

    /// Writes the hash into the first 16 bytes of `destination`.
    public static func hashData(_ data: [UInt8], into destination: inout ArraySlice<UInt8>) throws {
        if destination.count < hashSize {
            throw SecurityUsageError(.argument, "The destination is too short for an MD4 hash.")
        }

        data.withUnsafeBufferPointer { input in
            destination.withUnsafeMutableBufferPointer { compute(input, into: $0) }
        }
    }

    private static func compute(_ data: UnsafeBufferPointer<UInt8>, into destination: UnsafeMutableBufferPointer<UInt8>) {
        var state: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476]
        var words = [UInt32](repeating: 0, count: 16)

        var offset = 0
        while data.count - offset >= blockSize {
            transform(&state, data, offset, &words)
            offset += blockSize
        }

        // The rest, the 0x80 marker, zeros up to 56 mod 64, and the length in bits: one block, or two when the
        // rest leaves no room for the nine bytes of marker and length.
        var tail = [UInt8](repeating: 0, count: blockSize * 2)
        let remaining = data.count - offset
        for i in 0..<remaining {
            tail[i] = data[offset + i]
        }
        tail[remaining] = 0x80
        let tailLength = remaining + 9 <= blockSize ? blockSize : blockSize * 2
        SecurityPrimitives.putU64(&tail, tailLength - 8, UInt64(data.count) &* 8)
        tail.withUnsafeBufferPointer { block in
            for blockOffset in stride(from: 0, to: tailLength, by: blockSize) {
                transform(&state, block, blockOffset, &words)
            }
        }

        for i in 0..<4 {
            for b in 0..<4 {
                destination[i * 4 + b] = UInt8(truncatingIfNeeded: state[i] >> (8 * UInt32(b)))
            }
        }

        // What was hashed is usually a password.
        SecurityPrimitives.zeroMemory(&tail)
        for i in 0..<16 { words[i] = 0 }
        for i in 0..<4 { state[i] = 0 }
    }

    private static func transform(_ state: inout [UInt32], _ block: UnsafeBufferPointer<UInt8>, _ offset: Int, _ x: inout [UInt32]) {
        for i in 0..<16 {
            let at = offset + i * 4
            x[i] = UInt32(block[at]) | UInt32(block[at + 1]) << 8 | UInt32(block[at + 2]) << 16 | UInt32(block[at + 3]) << 24
        }

        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]

        for i in stride(from: 0, to: 16, by: 4) {
            a = rotateLeft(a &+ f(b, c, d) &+ x[i], 3)
            d = rotateLeft(d &+ f(a, b, c) &+ x[i + 1], 7)
            c = rotateLeft(c &+ f(d, a, b) &+ x[i + 2], 11)
            b = rotateLeft(b &+ f(c, d, a) &+ x[i + 3], 19)
        }

        for i in 0..<4 {
            a = rotateLeft(a &+ g(b, c, d) &+ x[i] &+ 0x5A82_7999, 3)
            d = rotateLeft(d &+ g(a, b, c) &+ x[i + 4] &+ 0x5A82_7999, 5)
            c = rotateLeft(c &+ g(d, a, b) &+ x[i + 8] &+ 0x5A82_7999, 9)
            b = rotateLeft(b &+ g(c, d, a) &+ x[i + 12] &+ 0x5A82_7999, 13)
        }

        // The third round takes the words in the order 0 8 4 12, 2 10 6 14, 1 9 5 13, 3 11 7 15.
        for i in [0, 2, 1, 3] {
            a = rotateLeft(a &+ h(b, c, d) &+ x[i] &+ 0x6ED9_EBA1, 3)
            d = rotateLeft(d &+ h(a, b, c) &+ x[i + 8] &+ 0x6ED9_EBA1, 9)
            c = rotateLeft(c &+ h(d, a, b) &+ x[i + 4] &+ 0x6ED9_EBA1, 11)
            b = rotateLeft(b &+ h(c, d, a) &+ x[i + 12] &+ 0x6ED9_EBA1, 15)
        }

        state[0] = state[0] &+ a
        state[1] = state[1] &+ b
        state[2] = state[2] &+ c
        state[3] = state[3] &+ d
    }

    @inline(__always) private static func rotateLeft(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }

    @inline(__always) private static func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }

    @inline(__always) private static func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }

    @inline(__always) private static func h(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }
}

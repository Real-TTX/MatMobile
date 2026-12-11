import Foundation

// Matgate Mat.Remote/Vnc/VncDes.cs: DES, for the one place the protocol needs it – VNC's password check. Written out here because nothing can
// be relied on to bring it (OpenSSL 3 keeps single DES in its legacy provider; CommonCrypto still has it, but the port stays Matgate's own).
// Single blocks, encryption only; two blocks a connection, so the plain textbook form (FIPS 46-3) is fast enough.
enum VncDes {
    // Bit positions count from 1 at the most significant bit, as the standard writes them.
    private static let initialPermutation: [UInt8] = [
        58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
        62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
        57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
        61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7,
    ]

    private static let finalPermutation: [UInt8] = [
        40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
        38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
        36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
        34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25,
    ]

    private static let expansion: [UInt8] = [
        32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
        16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
    ]

    private static let permutation: [UInt8] = [
        16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
        2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25,
    ]

    private static let keyChoice1: [UInt8] = [
        57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
        63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
    ]

    private static let keyChoice2: [UInt8] = [
        14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
        41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
    ]

    private static let keyShifts: [Int] = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]

    // The eight substitution boxes, four rows of sixteen each.
    private static let boxes: [UInt8] = [
        14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
        0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
        4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
        15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,

        15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
        3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
        0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
        13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,

        10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
        13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
        13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
        1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,

        7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
        13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
        10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
        3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,

        2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
        14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
        4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
        11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,

        12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
        10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
        9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
        4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,

        4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
        13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
        1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
        6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,

        13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
        1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
        7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
        2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    ]

    /// The answer to a server's 16-byte challenge: both halves encrypted with the password as the key.
    static func respond(password: [UInt8], challenge: [UInt8]) -> [UInt8] {
        // VNC takes the first eight bytes of the password, filled up with zeros – and reads the bits of each byte in the opposite order to every
        // other use of DES.
        var key = [UInt8](repeating: 0, count: 8)
        for index in 0..<min(8, password.count) {
            key[index] = mirror(password[index])
        }

        let subkeys = schedule(key)
        var response = [UInt8](repeating: 0, count: 16)
        for offset in stride(from: 0, to: 16, by: 8) {
            let block = readBigEndian(challenge, offset)
            writeBigEndian(&response, offset, encrypt(subkeys, block))
        }
        return response
    }

    /// One block with a key in the usual bit order – what the published test vectors are written for.
    static func encrypt(key: [UInt8], block: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 8)
        writeBigEndian(&output, 0, encrypt(schedule(key), readBigEndian(block, 0)))
        return output
    }

    private static func mirror(_ value: UInt8) -> UInt8 {
        var mirrored: UInt8 = 0
        for bit in 0..<8 {
            mirrored = (mirrored << 1) | ((value >> UInt8(bit)) & 1)
        }
        return mirrored
    }

    private static func readBigEndian(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 { value = value << 8 | UInt64(bytes[offset + index]) }
        return value
    }

    private static func writeBigEndian(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(56 - index * 8)) }
    }

    private static func schedule(_ key: [UInt8]) -> [UInt64] {
        let chosen = permute(readBigEndian(key, 0), 64, keyChoice1)
        var left = UInt32(truncatingIfNeeded: chosen >> 28) & 0x0FFF_FFFF
        var right = UInt32(truncatingIfNeeded: chosen) & 0x0FFF_FFFF
        var subkeys = [UInt64](repeating: 0, count: 16)
        for round in 0..<16 {
            left = rotate(left, keyShifts[round])
            right = rotate(right, keyShifts[round])
            subkeys[round] = permute(UInt64(left) << 28 | UInt64(right), 56, keyChoice2)
        }
        return subkeys
    }

    private static func rotate(_ half: UInt32, _ count: Int) -> UInt32 {
        ((half << UInt32(count)) | (half >> UInt32(28 - count))) & 0x0FFF_FFFF
    }

    private static func encrypt(_ subkeys: [UInt64], _ block: UInt64) -> UInt64 {
        let permuted = permute(block, 64, initialPermutation)
        var left = UInt32(truncatingIfNeeded: permuted >> 32)
        var right = UInt32(truncatingIfNeeded: permuted)
        for subkey in subkeys {
            let next = left ^ round(right, subkey)
            left = right
            right = next
        }

        // The halves change places once more before the last permutation.
        return permute(UInt64(right) << 32 | UInt64(left), 64, finalPermutation)
    }

    private static func round(_ half: UInt32, _ subkey: UInt64) -> UInt32 {
        let expanded = permute(UInt64(half), 32, expansion) ^ subkey
        var substituted: UInt32 = 0
        for box in 0..<8 {
            let six = Int((expanded >> UInt64(42 - box * 6)) & 0x3F)
            // The outer two bits pick the row, the inner four the column.
            let row = ((six & 0x20) >> 4) | (six & 1)
            let column = (six >> 1) & 0xF
            substituted = (substituted << 4) | UInt32(boxes[box * 64 + row * 16 + column])
        }
        return UInt32(truncatingIfNeeded: permute(UInt64(substituted), 32, permutation))
    }

    private static func permute(_ input: UInt64, _ inputBits: Int, _ table: [UInt8]) -> UInt64 {
        var output: UInt64 = 0
        for position in table {
            output = (output << 1) | ((input >> UInt64(inputBits - Int(position))) & 1)
        }
        return output
    }
}

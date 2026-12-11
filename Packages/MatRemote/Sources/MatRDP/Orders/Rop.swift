import Foundation

// Matgate Mat.Remote/Rdp/Orders/Rop.cs.
//
// Raster operations. A ternary raster operation index (ROP3, MS-RDPEGDI 2.2.2.2.1.1.1.7) is the truth table of the
// operation itself: bit (P * 4 + S * 2 + D) of the index is the result for that combination of pattern, source and
// destination bit. So every one of the 256 operations is evaluated exactly, bit by bit on whole pixels, without a table of
// formulas - the common ones get a faster path in Canvas.
enum Rop {
    static let blackness = 0x00
    static let dstInvert = 0x55
    static let patInvert = 0x5A
    static let destination = 0xAA
    static let srcCopy = 0xCC
    static let patCopy = 0xF0
    static let whiteness = 0xFF

    @inline(__always)
    static func apply(_ rop: Int, _ pattern: UInt32, _ source: UInt32, _ destination: UInt32) -> UInt32 {
        var result: UInt32 = 0
        if rop & 0x01 != 0 {
            result |= ~pattern & ~source & ~destination
        }

        if rop & 0x02 != 0 {
            result |= ~pattern & ~source & destination
        }

        if rop & 0x04 != 0 {
            result |= ~pattern & source & ~destination
        }

        if rop & 0x08 != 0 {
            result |= ~pattern & source & destination
        }

        if rop & 0x10 != 0 {
            result |= pattern & ~source & ~destination
        }

        if rop & 0x20 != 0 {
            result |= pattern & ~source & destination
        }

        if rop & 0x40 != 0 {
            result |= pattern & source & ~destination
        }

        if rop & 0x80 != 0 {
            result |= pattern & source & destination
        }

        return result
    }

    /// Whether the result depends on the pattern: the half of the table with P set differs from the half without.
    static func usesPattern(_ rop: Int) -> Bool { (rop >> 4) & 0x0F != rop & 0x0F }

    static func usesSource(_ rop: Int) -> Bool { (rop >> 2) & 0x33 != rop & 0x33 }

    static func usesDestination(_ rop: Int) -> Bool { (rop >> 1) & 0x55 != rop & 0x55 }

    /// A binary raster operation (ROP2, 2.2.2.2.1.1.1.6, values 1 to 16) as the ternary one that does the same with the pen
    /// as the pattern. A ROP2 code minus one is its own truth table over (P * 2 + D).
    static func fromRop2(_ rop2: Int) -> Int {
        let table = rop2 - 1
        var rop3 = 0
        for index in 0..<8 {
            let pattern = (index >> 2) & 1
            let destination = index & 1
            if (table >> (pattern * 2 + destination)) & 1 != 0 {
                rop3 |= 1 << index
            }
        }

        return rop3
    }
}

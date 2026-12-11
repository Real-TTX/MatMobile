import Foundation

// Matgate Mat.Remote/Rdp/Orders/GlyphCache.cs.

/// One cached glyph: a one-bit bitmap, rows top-down, each (width + 7) / 8 bytes, the leftmost pixel in the high bit;
/// (x, y) is where the glyph's origin lies within it, so it is drawn at (x + X, y + Y).
final class Glyph {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let bits: [UInt8]

    init(x: Int, y: Int, width: Int, height: Int, bits: [UInt8]) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.bits = bits
    }

    var stride: Int { (width + 7) / 8 }
}

/// The glyph and fragment caches of MS-RDPEGDI 3.1.1.1.2. This client announces none (Glyph Cache Capability Set, support
/// level none), but xrdp draws the text of its own windows (the login dialog, the connection log) with glyph orders
/// whatever the client says - and with cache ids up to 11, beyond the ten the specification knows. Fixed limits: 16 caches
/// of 256 glyphs of at most 2048 bytes each (the specification's largest cell), 256 fragments of at most 255 bytes - about
/// 8 MB at the very worst.
final class GlyphCache {
    static let caches = 16
    static let entries = 256
    static let maxGlyphBytes = 2048
    static let fragments = 256

    private var glyphs = [[Glyph?]?](repeating: nil, count: GlyphCache.caches)
    private var fragmentBytes = [[UInt8]?](repeating: nil, count: GlyphCache.fragments)

    func clear() {
        for i in glyphs.indices {
            glyphs[i] = nil
        }

        for i in fragmentBytes.indices {
            fragmentBytes[i] = nil
        }
    }

    func get(_ cacheId: Int, _ index: Int) -> Glyph? {
        if cacheId < 0 || cacheId >= GlyphCache.caches || index < 0 || index >= GlyphCache.entries {
            return nil
        }

        return glyphs[cacheId]?[index]
    }

    /// False when the id, index or size is beyond the limits.
    @discardableResult
    func put(_ cacheId: Int, _ index: Int, _ glyph: Glyph) -> Bool {
        if cacheId < 0 || cacheId >= GlyphCache.caches || index < 0 || index >= GlyphCache.entries {
            return false
        }

        if glyphs[cacheId] == nil {
            glyphs[cacheId] = [Glyph?](repeating: nil, count: GlyphCache.entries)
        }

        glyphs[cacheId]![index] = glyph
        return true
    }

    func getFragment(_ index: Int) -> [UInt8]? { fragmentBytes[index & 0xFF] }

    func putFragment(_ index: Int, _ fragment: [UInt8]) { fragmentBytes[index & 0xFF] = fragment }
}

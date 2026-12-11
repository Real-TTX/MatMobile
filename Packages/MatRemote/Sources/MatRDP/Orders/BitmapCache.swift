import Foundation

// Matgate Mat.Remote/Rdp/Orders/BitmapCache.cs.

/// One cached bitmap, top-down. Pixels are framebuffer pixels (Bgrx.store, opaque) - or, for 8-bit bitmaps, palette
/// indices in the low byte: which colour table applies is only known when a MemBlt draws it.
final class CachedBitmap {
    let width: Int
    let height: Int
    let pixels: [UInt32]
    let indexed: Bool

    init(width: Int, height: Int, pixels: [UInt32], indexed: Bool) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.indexed = indexed
    }
}

/// The bitmap caches of MS-RDPEGDI 3.1.1.1.1, in the layout this client announces in its Revision 2 Bitmap Cache Capability
/// Set: three caches for tiles of 16 x 16, 32 x 32 and 64 x 64 pixels. A bitmap larger than its cache's tile, an id or an
/// index beyond what was announced, is refused - so the memory a server can make this client hold is bounded:
/// (600 * 256 + 600 * 1024 + 1024 * 4096) pixels of 4 bytes, about 20 MB, plus one waiting-list entry per cache.
final class BitmapCache {
    /// Entries per cache, as announced. The specification allows up to 600 in the first two.
    static let entries = [600, 600, 1024]

    /// The tile size of each cache in pixels.
    static let tilePixels = [16 * 16, 32 * 32, 64 * 64]

    /// BITMAPCACHE_WAITING_LIST_INDEX: "the last entry" of a cache, where a bitmap goes that is not to be kept
    /// (CBR2_DO_NOT_CACHE). Each cache has it in addition to its announced entries.
    static let waitingListIndex = 0x7FFF

    /// Decoding an 8-bit bitmap through this palette leaves the index itself in the low byte of each pixel.
    private static let identityPalette: [UInt32] = (0..<256).map { UInt32($0) }

    private var caches: [[CachedBitmap?]] = BitmapCache.entries.map { [CachedBitmap?](repeating: nil, count: $0 + 1) }

    func clear() {
        for cache in caches.indices {
            for slot in caches[cache].indices {
                caches[cache][slot] = nil
            }
        }
    }

    private static func slot(_ cacheId: Int, _ index: Int) -> Int {
        if cacheId < 0 || cacheId >= entries.count {
            return -1
        }

        if index == waitingListIndex {
            return entries[cacheId]
        }

        return index >= 0 && index < entries[cacheId] ? index : -1
    }

    func get(_ cacheId: Int, _ index: Int) -> CachedBitmap? {
        let slot = BitmapCache.slot(cacheId, index)
        return slot < 0 ? nil : caches[cacheId][slot]
    }

    /// Decodes a bitmap of a Cache Bitmap order into the cache. data: bitmapComprHdr (when hasCompressionHeader) and
    /// bitmapDataStream, as in the order. Returns nil when it was stored, otherwise why not.
    func store(_ cacheId: Int, _ index: Int, width: Int, height: Int, bitsPerPixel: Int, compressed: Bool, hasCompressionHeader: Bool,
               data: UnsafeRawBufferPointer) -> String? {
        let slot = BitmapCache.slot(cacheId, index)
        if slot < 0 {
            return "a cached bitmap for a cache or an entry this client did not announce"
        }

        if width <= 0 || height <= 0 || width * height > BitmapCache.tilePixels[cacheId] {
            return "a cached bitmap larger than its cache's tiles"
        }

        if ![8, 15, 16, 24, 32].contains(bitsPerPixel) {
            return "a cached bitmap of an unknown colour depth"
        }

        // A fresh array each time: the old one may be the same size, but a failed decode must not leave half of a new
        // picture in an old entry that a MemBlt might still draw. The decoder clips nothing here: the rectangle is the
        // bitmap itself.
        //
        // Opaque black where a broken bitmap leaves gaps: the framebuffer's X byte stays 0xFF whatever is drawn.
        var pixels = [UInt32](repeating: Bgrx.store(Bgrx.opaque), count: width * height)
        let ok = pixels.withUnsafeMutableBytes { framebuffer in
            BitmapCache.identityPalette.withUnsafeBufferPointer { palette in
                BitmapDecoder.decode(data, bitsPerPixel: bitsPerPixel, compressed: compressed, hasCompressionHeader: hasCompressionHeader,
                                     width: width, height: height, framebuffer: framebuffer, framebufferWidth: width, framebufferHeight: height,
                                     destLeft: 0, destTop: 0, destRight: width - 1, destBottom: height - 1, palette: palette)
            }
        }

        // What did decode stays when it failed: rows of a truncated bitmap are better than the bitmap that was there.
        caches[cacheId][slot] = CachedBitmap(width: width, height: height, pixels: pixels, indexed: bitsPerPixel == 8)
        return ok ? nil : "a cached bitmap that could not be decoded"
    }
}

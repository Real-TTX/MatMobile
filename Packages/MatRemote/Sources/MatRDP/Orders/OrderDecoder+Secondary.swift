import Foundation

// Matgate Mat.Remote/Rdp/Orders/OrderDecoder.Secondary.cs.
//
// Secondary drawing orders (MS-RDPEGDI 2.2.2.2.1.2), which fill the caches, and alternate secondary drawing orders
// (2.2.2.2.1.3). A secondary order carries its length, so one that is broken or of an unknown kind costs only itself; an
// alternate secondary order does not, so only the kinds whose size this decoder knows are skipped.
extension OrderDecoder {
    // TS_CACHE_* (orderType of the secondary order header).
    private static let cacheBitmapUncompressed = 0x00
    private static let cacheColorTable = 0x01
    private static let cacheBitmapCompressed = 0x02
    private static let cacheBitmapUncompressedRev2 = 0x04
    private static let cacheBitmapCompressedRev2 = 0x05

    // extraFlags of Cache Bitmap revision 1.
    private static let noBitmapCompressionHeader = 0x0400

    // flags of Cache Bitmap revision 2 (the top nine bits of extraFlags).
    private static let heightSameAsWidth = 0x01
    private static let persistentKeyPresent = 0x02
    private static let noBitmapCompressionHeaderRev2 = 0x08
    private static let doNotCache = 0x10

    // TS_ALTSEC_*.
    private static let switchSurface = 0x00
    private static let createOffscreenBitmap = 0x01
    private static let windowOrder = 0x0B
    private static let frameMarker = 0x0D

    // The screen, as the target of Switch Surface.
    private static let screenSurface = 0xFFFF

    func secondaryOrder(_ reader: inout OrderReader) -> Bool {
        // orderLength is 13 less than the whole order; 6 of those 13 are this header.
        let length = reader.i16() + 7
        let extraFlags = reader.u16()
        let type = reader.u8()
        if reader.failed || length < 0 || length > reader.remaining {
            report("secondary length", "a secondary order longer than its update; the rest of the update is dropped")
            return false
        }

        var body = OrderReader(reader.bytes(length))
        countKind(32 + (type & 0x0F))
        switch type {
        case OrderDecoder.cacheBitmapUncompressed, OrderDecoder.cacheBitmapCompressed:
            cacheBitmap(&body, extraFlags: extraFlags, compressed: type == OrderDecoder.cacheBitmapCompressed)
        case OrderDecoder.cacheBitmapUncompressedRev2, OrderDecoder.cacheBitmapCompressedRev2:
            cacheBitmapRev2(&body, extraFlags: extraFlags, compressed: type == OrderDecoder.cacheBitmapCompressedRev2)
        case OrderDecoder.cacheColorTable:
            readColorTable(&body)
        case OrderDecoder.cacheGlyph:
            cacheGlyphs(&body, extraFlags: extraFlags)
        default:
            // Brushes, revision 3 bitmaps: never announced, so a server has no reason to send them.
            report("secondary \(type)", "a secondary order of type 0x\(OrderDecoder.hex2(type)), which this client never announced; it is skipped")
        }

        return true
    }

    /// Cache Bitmap - Revision 1 (2.2.2.2.1.2.2): cacheId, pad, bitmapWidth, bitmapHeight, bitmapBitsPerPel, bitmapLength,
    /// cacheIndex, then the bitmap (with an 8-byte compression header unless the flags say otherwise).
    private func cacheBitmap(_ body: inout OrderReader, extraFlags: Int, compressed: Bool) {
        let cacheId = body.u8()
        _ = body.u8()
        let width = body.u8()
        let height = body.u8()
        let bitsPerPixel = body.u8()
        let length = body.u16()
        let index = body.u16()
        let data = body.bytes(length)
        if body.failed {
            report("cache bitmap short", "a Cache Bitmap order that ends early; it is skipped")
            return
        }

        let header = compressed && extraFlags & OrderDecoder.noBitmapCompressionHeader == 0
        store(cacheId, index, width, height, wireDepth(bitsPerPixel), compressed, header, data)
    }

    /// Cache Bitmap - Revision 2 (2.2.2.2.1.2.3): cacheId, the colour depth and flags in extraFlags; the persistent key
    /// (ignored - this client keeps nothing across sessions), bitmapWidth, bitmapHeight, bitmapLength and cacheIndex in their
    /// compact encodings, then the bitmap.
    private func cacheBitmapRev2(_ body: inout OrderReader, extraFlags: Int, compressed: Bool) {
        let cacheId = extraFlags & 0x07
        let depthId = (extraFlags >> 3) & 0x0F
        let flags = extraFlags >> 7
        if flags & OrderDecoder.persistentKeyPresent != 0 {
            body.skip(8)
        }

        let width = body.twoByteUnsigned()
        let height = flags & OrderDecoder.heightSameAsWidth != 0 ? width : body.twoByteUnsigned()
        let length = body.fourByteUnsigned()
        var index = body.twoByteUnsigned()
        let data = body.bytes(length)
        if body.failed {
            report("cache bitmap 2 short", "a Cache Bitmap (revision 2) order that ends early; it is skipped")
            return
        }

        if flags & OrderDecoder.doNotCache != 0 {
            index = BitmapCache.waitingListIndex
        }

        let bitsPerPixel: Int
        switch depthId {
        case 3: bitsPerPixel = 8
        case 4: bitsPerPixel = 16
        case 5: bitsPerPixel = 24
        case 6: bitsPerPixel = 32
        default: bitsPerPixel = 0
        }

        let header = compressed && flags & OrderDecoder.noBitmapCompressionHeaderRev2 == 0
        store(cacheId, index, width, height, wireDepth(bitsPerPixel), compressed, header, data)
    }

    /// A bitmap's colour depth as the decoders take it: "16" in a cache order of a 15-bit session means 15.
    private func wireDepth(_ bitsPerPixel: Int) -> Int { bitsPerPixel == 16 && colorDepth == 15 ? 15 : bitsPerPixel }

    private func store(_ cacheId: Int, _ index: Int, _ width: Int, _ height: Int, _ bitsPerPixel: Int, _ compressed: Bool, _ header: Bool,
                       _ data: UnsafeRawBufferPointer) {
        if let problem = cache.store(cacheId, index, width: width, height: height, bitsPerPixel: bitsPerPixel, compressed: compressed,
                                     hasCompressionHeader: header, data: data) {
            report("store " + problem, "\(problem) (cache \(cacheId), entry \(index), \(width)x\(height) at \(bitsPerPixel) bits)")
        }
    }

    /// Cache Color Table (2.2.2.2.1.2.4): cacheIndex, numberColors (always 256), then the colours as blue, green, red and a
    /// pad byte each.
    private func readColorTable(_ body: inout OrderReader) {
        let index = body.u8()
        let count = body.u16()
        let entries = body.bytes(count * 4)
        if body.failed || count != 256 || index >= OrderDecoder.colorTables {
            report("color table", "a Cache Color Table order that is not one of 256 colours in one of six tables; it is skipped")
            return
        }

        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            table[i] = Bgrx.opaque | UInt32(entries[i * 4 + 2]) << 16 | UInt32(entries[i * 4 + 1]) << 8 | UInt32(entries[i * 4])
        }

        colorTableEntries[index] = table
    }

    /// An alternate secondary order: the order type in the top six bits of the control byte, then a body whose size depends
    /// on the type.
    func alternateSecondary(_ reader: inout OrderReader, control: Int) -> Bool {
        let type = control >> 2
        countKind(48 + type)
        switch type {
        case OrderDecoder.frameMarker:
            // TS_FRAME_START or TS_FRAME_END: each order is drawn as it comes, so a frame needs no attention.
            _ = reader.u32()

        case OrderDecoder.switchSurface:
            offscreen = reader.u16() != OrderDecoder.screenSurface
            if offscreen {
                report("switch surface", "drawing switched to an offscreen surface, which this client never announced; drawing is skipped until it switches back")
            }

        case OrderDecoder.createOffscreenBitmap:
            // flags (the id and whether a delete list follows), cx, cy, the delete list.
            let flags = reader.u16()
            reader.skip(4)
            if flags & 0x8000 != 0 {
                reader.skip(reader.u16() * 2)
            }

        case OrderDecoder.windowOrder:
            // MS-RDPERP: orderSize counts the whole order, this control byte included.
            let size = reader.u16()
            if size < 3 {
                report("window order", "a window order of impossible size; the rest of the update is dropped")
                return false
            }

            reader.skip(size - 3)

        default:
            report("altsec \(type)", "an alternate secondary order of type 0x\(OrderDecoder.hex2(type)), which this client cannot skip; the rest of its update is dropped")
            return false
        }

        if reader.failed {
            report("altsec short", "an alternate secondary order that ends early; the rest of the update is dropped")
            return false
        }

        return true
    }
}

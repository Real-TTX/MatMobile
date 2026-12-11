import Foundation

// Matgate Mat.Remote/Rdp/Orders/OrderDecoder.cs (and, as extensions, OrderDecoder.Primary/.Secondary/.Glyphs.cs).

/// What an orders update changed on the screen.
public struct DrawnArea: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Drawing orders (MS-RDPEGDI): reads an orders update - a count, then primary, secondary and alternate secondary orders -
/// and draws it into the session's BGRX framebuffer. Servers that paint only with orders (xrdp without a codec: cache a
/// bitmap, then MemBlt it; ScrBlt, OpaqueRect and friends for the rest) need it.
///
/// What it draws completely - and what the client therefore announces (`negotiatedOrders`, `BitmapCache.entries`) - is
/// DstBlt, PatBlt (solid, hatched and 8 x 8 pattern brushes), ScrBlt, OpaqueRect, MultiOpaqueRect, MemBlt and Mem3Blt, with
/// all 256 raster operations, and the Cache Bitmap (revisions 1 and 2) and Cache Color Table secondary orders. LineTo,
/// GlyphIndex and Cache Glyph are drawn too, although not announced, because xrdp sends them to any client that takes
/// orders (its own login and log windows). Other orders are skipped where their length is known (the remaining secondary
/// orders, frame markers, surface switches); a primary order of another kind has no length, so the rest of its update is
/// dropped, with one line in the log.
///
/// Everything in an update was written by the server: lengths, counts, cache ids and coordinates are checked, every drawing
/// is clipped to the framebuffer (Canvas), the caches have fixed limits, and nothing traps - a malformed order ends the
/// update it is in, and that is all.
///
/// Not thread-safe: the session's read loop is its only user. The caller holds the frame lock while it draws
/// (`Framebuffer.withLockedPixels`, then `markDirtyLocked` with what `decode` returns).
public final class OrderDecoder {
    // controlFlags of every order (2.2.2.2.1.1.2, 2.2.2.2.1.2.1.1, 2.2.2.2.1.3.1.1).
    static let standardFlag = 0x01
    static let secondaryFlag = 0x02
    static let boundsFlag = 0x04
    static let typeChangeFlag = 0x08
    static let deltaCoordinatesFlag = 0x10
    static let zeroBoundsDeltasFlag = 0x20

    static let colorTables = 6

    // How many distinct problems the log hears about; a hostile server cannot fill it.
    private static let maxReported = 64

    private let log: ((String) -> Void)?
    private var reported = Set<String>()
    let cache = BitmapCache()
    var colorTableEntries = [[UInt32]](repeating: [], count: OrderDecoder.colorTables)
    var palette = [UInt32](repeating: 0, count: 256)

    // Counters by kind of order: 0-31 primary, 32-47 secondary, 48-111 alternate secondary.
    private var sinceSummary = [Int](repeating: 0, count: 112)
    private var total = [Int](repeating: 0, count: 112)
    var colorDepth = 32

    // The Primary Drawing Order History (OrderDecoder.Primary.cs).
    var dstBlt = DstBltFields()
    var patBlt = PatBltFields()
    var scrBlt = ScrBltFields()
    var opaqueRect = OpaqueRectFields()
    var multiOpaqueRect = MultiOpaqueRectFields()
    var memBlt = MemBltFields()
    var mem3Blt = MemBltFields()
    var lineTo = LineToFields()
    var orderType = 0
    var boundsLeft = 0
    var boundsTop = 0
    var boundsRight = 0
    var boundsBottom = 0

    // Drawing goes to an offscreen surface (Switch Surface): never announced, so there is none to draw into.
    var offscreen = false

    // Text (OrderDecoder.Glyphs.cs).
    let glyphs = GlyphCache()
    var glyphIndex = GlyphIndexFields()

    public init(log: ((String) -> Void)? = nil) {
        self.log = log
        reset(colorDepth: 32)
    }

    /// The negotiation indices (orderSupport of the Order Capability Set, MS-RDPBCGR 2.2.7.1.3) of the primary orders drawn
    /// completely: DstBlt, PatBlt (and with it OpaqueRect), ScrBlt, MemBlt, Mem3Blt, MultiOpaqueRect.
    public static let negotiatedOrders: [UInt8] = [0x00, 0x01, 0x02, 0x03, 0x04, 0x12]

    /// Forgets everything: the session is (re)activated, and the server starts its caches and its order encoding afresh.
    /// colorDepth: what the server settled on (8, 15, 16, 24 or 32) - it says how colours and bitmaps in orders are encoded.
    public func reset(colorDepth: Int) {
        self.colorDepth = colorDepth
        cache.clear()
        glyphs.clear()
        for i in 0..<OrderDecoder.colorTables {
            colorTableEntries[i] = []
        }

        resetPrimary()
    }

    /// FASTPATH_UPDATETYPE_ORDERS (MS-RDPBCGR 2.2.9.1.2.1.2): the number of orders, then the orders. The bounding box of what
    /// was drawn, nil when nothing was.
    public func decodeFastPath(_ update: UnsafeRawBufferPointer, framebuffer: UnsafeMutableRawBufferPointer, width: Int, height: Int,
                               palette: UnsafeBufferPointer<UInt32>) -> DrawnArea? {
        var reader = OrderReader(update)
        let count = reader.u16()
        if reader.failed {
            return nil
        }

        return decode(count: count, orders: UnsafeRawBufferPointer(rebasing: update[2...]), framebuffer: framebuffer, width: width, height: height,
                      palette: palette)
    }

    /// TS_UPDATE_ORDERS_PDU_DATA (MS-RDPBCGR 2.2.9.1.1.3.1.1) after its updateType: two bytes of padding, the number of orders,
    /// two more bytes of padding, the orders.
    public func decodeSlowPath(_ update: UnsafeRawBufferPointer, framebuffer: UnsafeMutableRawBufferPointer, width: Int, height: Int,
                               palette: UnsafeBufferPointer<UInt32>) -> DrawnArea? {
        var reader = OrderReader(update)
        reader.skip(2)
        let count = reader.u16()
        reader.skip(2)
        if reader.failed {
            return nil
        }

        return decode(count: count, orders: UnsafeRawBufferPointer(rebasing: update[6...]), framebuffer: framebuffer, width: width, height: height,
                      palette: palette)
    }

    /// Draws `count` orders from `orders` into the framebuffer (BGRX, 4 bytes a pixel, stride width * 4, 4-byte aligned).
    /// palette: the session's palette (0xFFRRGGBB, 256 entries), used at 8 bits per pixel. Returns the bounding box of what
    /// was drawn, nil when nothing was.
    public func decode(count: Int, orders: UnsafeRawBufferPointer, framebuffer: UnsafeMutableRawBufferPointer, width: Int, height: Int,
                       palette: UnsafeBufferPointer<UInt32>) -> DrawnArea? {
        if palette.count >= 256 {
            for i in 0..<256 {
                self.palette[i] = palette[i]
            }
        }

        return framebuffer.withFramebufferPixels { pixels, byteCount in
            var canvas = Canvas(pixels: pixels, byteCount: byteCount, width: width, height: height)
            var reader = OrderReader(orders)
            for _ in 0..<max(0, count) {
                if reader.remaining == 0 {
                    report("short", "an orders update with fewer orders than it announces")
                    break
                }

                let control = reader.u8()
                let ok: Bool
                if control & OrderDecoder.standardFlag == 0 {
                    ok = alternateSecondary(&reader, control: control)
                } else if control & OrderDecoder.secondaryFlag != 0 {
                    ok = secondaryOrder(&reader)
                } else {
                    ok = primary(&reader, control: control, canvas: &canvas)
                }

                if !ok {
                    break
                }
            }

            return canvas.dirty
        }
    }

    /// The same with the bytes in anything that holds them ([UInt8], ArraySlice, Data) and the palette as an array.
    public func decode<Bytes: ContiguousBytes>(count: Int, orders: Bytes, framebuffer: UnsafeMutableRawBufferPointer, width: Int, height: Int,
                                               palette: [UInt32]) -> DrawnArea? {
        orders.withUnsafeBytes { bytes in
            palette.withUnsafeBufferPointer { colors in
                decode(count: count, orders: bytes, framebuffer: framebuffer, width: width, height: height, palette: colors)
            }
        }
    }

    // What the tests look at: the Primary Drawing Order History and the caches.
    var lastOrderType: Int { orderType }

    var lastBounds: (left: Int, top: Int, right: Int, bottom: Int) { (boundsLeft, boundsTop, boundsRight, boundsBottom) }

    var dstBltHistory: DstBltFields { dstBlt }

    var patBltHistory: PatBltFields { patBlt }

    var scrBltHistory: ScrBltFields { scrBlt }

    var opaqueRectHistory: OpaqueRectFields { opaqueRect }

    var multiOpaqueRectHistory: MultiOpaqueRectFields { multiOpaqueRect }

    var memBltHistory: MemBltFields { memBlt }

    var mem3BltHistory: MemBltFields { mem3Blt }

    var lineToHistory: LineToFields { lineTo }

    var glyphIndexHistory: GlyphIndexFields { glyphIndex }

    var bitmaps: BitmapCache { cache }

    var glyphCache: GlyphCache { glyphs }

    func colorTable(_ index: Int) -> [UInt32] { colorTableEntries[index] }

    /// The orders decoded since the last call, by kind - for the session's trace.
    public func takeSummary() -> String { summarize(clear: true) }

    /// All orders decoded since the decoder was made, by kind.
    public func totalSummary() -> String { summarize(clear: false) }

    private func summarize(clear: Bool) -> String {
        let counts = clear ? sinceSummary : total
        var text = ""
        for i in counts.indices where counts[i] != 0 {
            if !text.isEmpty {
                text += ", "
            }

            text += "\(OrderDecoder.kindName(i)) x\(counts[i])"
        }

        if clear {
            for i in sinceSummary.indices {
                sinceSummary[i] = 0
            }
        }

        return text.isEmpty ? "none" : text
    }

    private static func kindName(_ kind: Int) -> String {
        switch kind {
        case dstBltType: return "DstBlt"
        case patBltType: return "PatBlt"
        case scrBltType: return "ScrBlt"
        case lineToType: return "LineTo"
        case opaqueRectType: return "OpaqueRect"
        case memBltType: return "MemBlt"
        case mem3BltType: return "Mem3Blt"
        case multiOpaqueRectType: return "MultiOpaqueRect"
        case glyphIndexType: return "GlyphIndex"
        case ..<32: return "primary 0x\(hex2(kind))"
        case 32: return "CacheBitmap"
        case 33: return "CacheColorTable"
        case 34: return "CacheBitmapCompressed"
        case 35: return "CacheGlyph"
        case 36: return "CacheBitmapRev2"
        case 37: return "CacheBitmapCompressedRev2"
        case 39: return "CacheBrush"
        case 40: return "CacheBitmapRev3"
        case ..<48: return "secondary 0x\(hex2(kind - 32))"
        case 48: return "SwitchSurface"
        case 49: return "CreateOffscreenBitmap"
        case 59: return "Window"
        case 61: return "FrameMarker"
        default: return "alternate secondary 0x\(hex2(kind - 48))"
        }
    }

    /// Two hex digits, upper case (C#'s "X2").
    static func hex2(_ value: Int) -> String {
        let text = String(value, radix: 16, uppercase: true)
        return text.count < 2 ? "0" + text : text
    }

    func countKind(_ kind: Int) {
        sinceSummary[kind] += 1
        total[kind] += 1
    }

    /// One log line per kind of problem: a server that keeps doing the same wrong thing does not flood the log.
    func report(_ key: String, _ message: @autoclosure () -> String) {
        if reported.count < OrderDecoder.maxReported && reported.insert(key).inserted {
            log?("drawing orders: " + message())
        }
    }

    /// A TS_COLOR (2.2.2.2.1.1.1.8) as a framebuffer pixel. At 24 and 32 bits it is red, green, blue; at 15 and 16 bits the
    /// first two bytes hold the pixel value as in a bitmap (as Windows and xrdp send it, and as FreeRDP reads it); at 8 bits
    /// the first byte is a palette index.
    func color(_ wire: Int) -> UInt32 {
        let value: UInt32
        switch colorDepth {
        case ...8:
            value = palette[wire & 0xFF]
        case 15:
            value = Bgrx.fromRgb555(UInt32(wire & 0xFFFF))
        case 16:
            value = Bgrx.fromRgb565(UInt32(wire & 0xFFFF))
        default:
            value = UInt32(wire & 0xFF) << 16 | UInt32(wire & 0xFF00) | UInt32((wire >> 16) & 0xFF)
        }

        return Bgrx.store(value | Bgrx.opaque)
    }
}

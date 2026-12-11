import Foundation

// Matgate Mat.Remote/Rdp/Orders/OrderDecoder.Glyphs.cs.
//
// Text: the GlyphIndex primary order (MS-RDPEGDI 2.2.2.2.1.1.2.13) and the Cache Glyph secondary orders (2.2.2.2.1.2.5,
// 2.2.2.2.1.2.6). Never announced - Windows therefore sends text as bitmaps - but xrdp draws its own windows with them
// regardless, so they are read and drawn. (The glyph cache and the GlyphIndex history are stored in OrderDecoder.swift.)
extension OrderDecoder {
    static let glyphIndexType = 0x1B
    static let cacheGlyph = 0x03

    // flAccel.
    private static let verticalText = 0x04
    private static let charIncEqualsWidth = 0x20

    // Fragment operations in the glyph bytes.
    private static let fragmentAdd: UInt8 = 0xFF
    private static let fragmentUse: UInt8 = 0xFE

    final class GlyphIndexFields {
        var cacheId = 0
        var accel = 0
        var charInc = 0
        var opaqueRedundant = 0
        var backColor = 0
        var foreColor = 0
        var backgroundLeft = 0
        var backgroundTop = 0
        var backgroundRight = 0
        var backgroundBottom = 0
        var opaqueLeft = 0
        var opaqueTop = 0
        var opaqueRight = 0
        var opaqueBottom = 0
        let brush = BrushFields()
        var x = 0
        var y = 0
        var data = [UInt8](repeating: 0, count: 255)
        var dataLength = 0
    }

    /// GlyphIndex: cacheId, flAccel, ulCharInc, fOpRedundant, BackColor (the text), ForeColor (the opaque rectangle),
    /// BkLeft/Top/Right/Bottom, OpLeft/Top/Right/Bottom, the brush (always solid, unused), X, Y and the glyph bytes. None of
    /// its fields is a Coord field: they are 16-bit values even with TS_DELTA_COORDINATES.
    func decodeGlyphIndex(_ reader: inout OrderReader, _ fields: UInt32, _ canvas: inout Canvas) -> Bool {
        let order = glyphIndex
        if OrderDecoder.has(fields, 1) {
            order.cacheId = reader.u8()
        }

        if OrderDecoder.has(fields, 2) {
            order.accel = reader.u8()
        }

        if OrderDecoder.has(fields, 3) {
            order.charInc = reader.u8()
        }

        if OrderDecoder.has(fields, 4) {
            order.opaqueRedundant = reader.u8()
        }

        if OrderDecoder.has(fields, 5) {
            order.backColor = reader.u24()
        }

        if OrderDecoder.has(fields, 6) {
            order.foreColor = reader.u24()
        }

        OrderDecoder.readValue(&reader, fields, 7, &order.backgroundLeft)
        OrderDecoder.readValue(&reader, fields, 8, &order.backgroundTop)
        OrderDecoder.readValue(&reader, fields, 9, &order.backgroundRight)
        OrderDecoder.readValue(&reader, fields, 10, &order.backgroundBottom)
        OrderDecoder.readValue(&reader, fields, 11, &order.opaqueLeft)
        OrderDecoder.readValue(&reader, fields, 12, &order.opaqueTop)
        OrderDecoder.readValue(&reader, fields, 13, &order.opaqueRight)
        OrderDecoder.readValue(&reader, fields, 14, &order.opaqueBottom)
        OrderDecoder.readBrush(&reader, fields, 15, order.brush)
        OrderDecoder.readValue(&reader, fields, 20, &order.x)
        OrderDecoder.readValue(&reader, fields, 21, &order.y)
        if OrderDecoder.has(fields, 22) {
            // VARIABLE1_FIELD: one byte of length, then the bytes.
            let length = reader.u8()
            let bytes = reader.bytes(length)
            for i in 0..<bytes.count {
                order.data[i] = bytes[i]
            }

            order.dataLength = length
        }

        if reader.failed {
            return false
        }

        if !offscreen {
            drawText(&canvas, order)
        }

        return true
    }

    private static func readValue(_ reader: inout OrderReader, _ fields: UInt32, _ number: Int, _ value: inout Int) {
        if has(fields, number) {
            value = reader.i16()
        }
    }

    /// The opaque rectangle first (the background rectangle when fOpRedundant says they are the same), then the glyphs over
    /// it in the text colour, clipped to the background rectangle. Rectangles are inclusive.
    private func drawText(_ canvas: inout Canvas, _ order: GlyphIndexFields) {
        let (left, top, right, bottom) = order.opaqueRedundant != 0
            ? (order.backgroundLeft, order.backgroundTop, order.backgroundRight, order.backgroundBottom)
            : (order.opaqueLeft, order.opaqueTop, order.opaqueRight, order.opaqueBottom)
        if right > left && bottom > top, let area = canvas.clip(left, top, right - left + 1, bottom - top + 1) {
            canvas.fill(area.x0, area.y0, area.x1, area.y1, rop: Rop.patCopy, pattern: .ofColor(color(order.foreColor)))
        }

        if order.backgroundRight > order.backgroundLeft && order.backgroundBottom > order.backgroundTop {
            canvas.narrowClip(order.backgroundLeft, order.backgroundTop, order.backgroundRight + 1, order.backgroundBottom + 1)
        }

        let textColor = color(order.backColor)
        var x = order.x
        var y = order.y
        order.data.withUnsafeBufferPointer { data in
            var text = UnsafeBufferPointer(rebasing: data[0..<order.dataLength])
            var i = 0
            while i < text.count {
                switch text[i] {
                case OrderDecoder.fragmentAdd:
                    // The glyph bytes since the start of this run become a fragment: index, size.
                    if i + 2 >= text.count {
                        report("fragment add", "a GlyphIndex order with a broken fragment; the rest of its text is dropped")
                        return
                    }

                    let size = Int(text[i + 2])
                    if size <= i {
                        glyphs.putFragment(Int(text[i + 1]), Array(text[0..<size]))
                    }

                    text = UnsafeBufferPointer(rebasing: text[(i + 3)...])
                    i = 0

                case OrderDecoder.fragmentUse:
                    if i + 1 >= text.count {
                        report("fragment use", "a GlyphIndex order with a broken fragment; the rest of its text is dropped")
                        return
                    }

                    let fragment = glyphs.getFragment(Int(text[i + 1]))
                    var used = 2
                    if OrderDecoder.usesDeltas(order) && i + 2 < text.count {
                        // The distance to this fragment. It applies when the fragment's own first glyph does not say where
                        // it goes (a delta of zero) - as rdesktop found Windows to send it.
                        used = 3
                        if let fragment, fragment.count > 1, fragment[1] == 0 {
                            OrderDecoder.advance(order, Int(text[i + 2]), &x, &y)
                        }
                    }

                    if let fragment {
                        fragment.withUnsafeBufferPointer { glyphBytes in
                            drawGlyphs(&canvas, order, glyphBytes, textColor, &x, &y)
                        }
                    } else {
                        report("missing fragment", "a GlyphIndex order uses a glyph fragment that was never sent")
                    }

                    text = UnsafeBufferPointer(rebasing: text[min(i + used, text.count)...])
                    i = 0

                default:
                    i = drawGlyph(&canvas, order, text, i, textColor, &x, &y)
                }
            }
        }
    }

    private static func usesDeltas(_ order: GlyphIndexFields) -> Bool { order.charInc == 0 && order.accel & charIncEqualsWidth == 0 }

    private static func advance(_ order: GlyphIndexFields, _ distance: Int, _ x: inout Int, _ y: inout Int) {
        if order.accel & verticalText != 0 {
            y += distance
        } else {
            x += distance
        }
    }

    /// The glyphs of a fragment, which hold no fragment operations of their own.
    private func drawGlyphs(_ canvas: inout Canvas, _ order: GlyphIndexFields, _ glyphBytes: UnsafeBufferPointer<UInt8>, _ color: UInt32,
                            _ x: inout Int, _ y: inout Int) {
        var i = 0
        while i < glyphBytes.count && glyphBytes[i] < OrderDecoder.fragmentUse {
            i = drawGlyph(&canvas, order, glyphBytes, i, color, &x, &y)
        }
    }

    /// The glyph whose index is at bytes[i], with its delta when the text has them; returns where the next one is.
    private func drawGlyph(_ canvas: inout Canvas, _ order: GlyphIndexFields, _ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ color: UInt32,
                           _ x: inout Int, _ y: inout Int) -> Int {
        let glyph = glyphs.get(order.cacheId, Int(bytes[start]))
        var i = start + 1
        if OrderDecoder.usesDeltas(order) && i < bytes.count {
            // The distance from the previous glyph; 0x80 announces two more bytes with a larger one.
            var distance = Int(bytes[i])
            i += 1
            if distance & 0x80 != 0 && i + 1 < bytes.count {
                distance = Int(bytes[i]) | Int(bytes[i + 1]) << 8
                i += 2
            }

            OrderDecoder.advance(order, distance, &x, &y)
        }

        guard let glyph else {
            report("missing glyph", "a GlyphIndex order uses a glyph that was never sent (cache \(order.cacheId))")
            return i
        }

        canvas.glyph(x + glyph.x, y + glyph.y, glyph, color: color)
        if order.charInc != 0 {
            OrderDecoder.advance(order, order.charInc, &x, &y)
        } else if order.accel & OrderDecoder.charIncEqualsWidth != 0 {
            OrderDecoder.advance(order, glyph.width, &x, &y)
        }

        return i
    }

    /// Cache Glyph, revision 1 or 2 by the GLYPH_ORDER_REV2 flag in extraFlags.
    func cacheGlyphs(_ body: inout OrderReader, extraFlags: Int) {
        if extraFlags & 0x20 != 0 {
            cacheGlyphsRev2(&body, extraFlags: extraFlags)
            return
        }

        if extraFlags & 0x4000 != 0 {
            // xrdp's anti-aliased glyphs (eight bits a pixel), meant for its own clients only.
            report("alpha glyphs", "a Cache Glyph order with eight-bit glyphs; it is skipped")
            return
        }

        // cacheId, cGlyphs, then per glyph: cacheIndex, x, y, cx, cy (16 bits each), the bitmap.
        let cacheId = body.u8()
        let count = body.u8()
        for _ in 0..<count {
            let index = body.u16()
            let x = body.i16()
            let y = body.i16()
            let width = body.u16()
            let height = body.u16()
            if !storeGlyph(&body, cacheId, index, x, y, width, height) {
                return
            }
        }
    }

    /// Revision 2: cacheId, flags and cGlyphs in extraFlags; per glyph cacheIndex (8 bits), x and y (two-byte signed), cx and
    /// cy (two-byte unsigned), the bitmap.
    private func cacheGlyphsRev2(_ body: inout OrderReader, extraFlags: Int) {
        let cacheId = extraFlags & 0x0F
        let count = extraFlags >> 8
        for _ in 0..<count {
            let index = body.u8()
            let x = OrderDecoder.twoByteSigned(&body)
            let y = OrderDecoder.twoByteSigned(&body)
            let width = body.twoByteUnsigned()
            let height = body.twoByteUnsigned()
            if !storeGlyph(&body, cacheId, index, x, y, width, height) {
                return
            }
        }
    }

    /// TWO_BYTE_SIGNED_ENCODING (2.2.2.2.1.2.1.3): a continuation bit, a sign bit, 6 or 14 bits of magnitude.
    static func twoByteSigned(_ reader: inout OrderReader) -> Int {
        let first = reader.u8()
        var value = first & 0x3F
        if first & 0x80 != 0 {
            value = value << 8 | reader.u8()
        }

        return first & 0x40 != 0 ? -value : value
    }

    /// The bitmap of one glyph: rows of whole bytes, the whole padded to a multiple of four bytes.
    private func storeGlyph(_ body: inout OrderReader, _ cacheId: Int, _ index: Int, _ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Bool {
        let size = (width + 7) / 8 * height
        let bits = body.bytes((size + 3) & ~3)
        if body.failed {
            report("glyph short", "a Cache Glyph order that ends early; the rest of it is skipped")
            return false
        }

        if size > GlyphCache.maxGlyphBytes || !glyphs.put(cacheId, index, Glyph(x: x, y: y, width: width, height: height, bits: Array(bits[0..<size]))) {
            report("glyph limits", "a glyph beyond this client's limits (cache \(cacheId), entry \(index), \(width)x\(height)); it is skipped")
        }

        return true
    }
}

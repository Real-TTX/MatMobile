import Foundation

// Matgate Mat.Remote/Rdp/Orders/OrderDecoder.Primary.cs.
//
// Primary drawing orders (MS-RDPEGDI 2.2.2.2.1.1.2). Their encoding leaves out whatever did not change since the last
// order of the same kind: the order type (TS_TYPE_CHANGE), each field (fieldFlags, whose trailing zero bytes are left out
// too), the bounds (each side absolute, as a delta, or not at all; or all four unchanged), and coordinates may come as
// one-byte deltas. So the decoder keeps the last value of every field of every kind of order, the last order type and the
// last bounds - the Primary Drawing Order History of 3.2.1.1. (Its stored properties are in OrderDecoder.swift: an
// extension cannot hold any.)
extension OrderDecoder {
    // TS_ENC_*_ORDER.
    static let dstBltType = 0x00
    static let patBltType = 0x01
    static let scrBltType = 0x02
    static let lineToType = 0x09
    static let opaqueRectType = 0x0A
    static let memBltType = 0x0D
    static let mem3BltType = 0x0E
    static let multiOpaqueRectType = 0x12

    // A DELTA_RECTS_FIELD holds at most 45 rectangles: 23 bytes of zero bits and at most 2 bytes for each of the four
    // values of each.
    static let maxDeltaRectangles = 45
    static let maxDeltaBytes = 23 + maxDeltaRectangles * 8

    // Brush styles (BrushStyle of PatBlt and Mem3Blt).
    private static let solidBrush = 0x00
    private static let nullBrush = 0x01
    private static let hatchedBrush = 0x02
    private static let patternBrush = 0x03
    private static let cachedBrushFlag = 0x80

    // The six hatch brushes (HS_HORIZONTAL to HS_DIAGCROSS) as GDI draws them: rows from the top, the leftmost pixel in the
    // high bit, a set bit is the hatch line.
    private static let hatches: [UInt8] = [
        0x00, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00, 0x00,
        0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08, 0x08,
        0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01,
        0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80,
        0x08, 0x08, 0x08, 0xFF, 0x08, 0x08, 0x08, 0x08,
        0x81, 0x42, 0x24, 0x18, 0x18, 0x24, 0x42, 0x81,
    ]

    final class BrushFields {
        var originX = 0
        var originY = 0
        var style = 0
        var hatch = 0
        var extra = [UInt8](repeating: 0, count: 7)
    }

    final class DstBltFields {
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var rop = 0
    }

    final class PatBltFields {
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var rop = 0
        var backColor = 0
        var foreColor = 0
        let brush = BrushFields()
    }

    final class ScrBltFields {
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var rop = 0
        var sourceX = 0
        var sourceY = 0
    }

    final class OpaqueRectFields {
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var color = 0
    }

    final class MultiOpaqueRectFields {
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var color = 0
        var count = 0
        var deltas = [UInt8](repeating: 0, count: OrderDecoder.maxDeltaBytes)

        /// -1: the last list sent was longer than any valid one.
        var deltasLength = 0
    }

    /// MemBlt, and Mem3Blt with the brush fields as well.
    final class MemBltFields {
        var cacheId = 0
        var left = 0
        var top = 0
        var width = 0
        var height = 0
        var rop = 0
        var sourceX = 0
        var sourceY = 0
        var cacheIndex = 0
        var backColor = 0
        var foreColor = 0
        let brush = BrushFields()
    }

    final class LineToFields {
        var backMode = 0
        var startX = 0
        var startY = 0
        var endX = 0
        var endY = 0
        var backColor = 0
        var rop2 = 0
        var penStyle = 0
        var penWidth = 0
        var penColor = 0
    }

    /// The initial state both sides agree on: PatBlt as the last order type, zero bounds, every field zero.
    func resetPrimary() {
        orderType = OrderDecoder.patBltType
        boundsLeft = 0
        boundsTop = 0
        boundsRight = 0
        boundsBottom = 0
        offscreen = false
        dstBlt = DstBltFields()
        patBlt = PatBltFields()
        scrBlt = ScrBltFields()
        opaqueRect = OpaqueRectFields()
        multiOpaqueRect = MultiOpaqueRectFields()
        memBlt = MemBltFields()
        mem3Blt = MemBltFields()
        lineTo = LineToFields()
        glyphIndex = GlyphIndexFields()
    }

    /// Field encoding bytes of each kind this decoder reads: ceil((fields + 1) / 8). Zero for the kinds it cannot.
    private static func fieldBytes(_ orderType: Int) -> Int {
        switch orderType {
        case dstBltType: return 1
        case patBltType: return 2
        case scrBltType: return 1
        case lineToType: return 2
        case opaqueRectType: return 1
        case memBltType: return 2
        case mem3BltType: return 3
        case multiOpaqueRectType: return 2
        case glyphIndexType: return 3
        default: return 0
        }
    }

    @inline(__always)
    static func has(_ fields: UInt32, _ number: Int) -> Bool { fields & (1 << UInt32(number - 1)) != 0 }

    /// A Coord field (2.2.2.2.1.1.1.1): a signed 16-bit value, or a signed one-byte delta to the last one. The result stays a
    /// 16-bit value, as on the wire.
    private static func coord(_ reader: inout OrderReader, _ delta: Bool, _ previous: Int) -> Int {
        delta ? Int(Int16(truncatingIfNeeded: previous + reader.i8())) : reader.i16()
    }

    func primary(_ reader: inout OrderReader, control: Int, canvas: inout Canvas) -> Bool {
        if control & OrderDecoder.typeChangeFlag != 0 {
            orderType = reader.u8()
        }

        let fieldBytes = OrderDecoder.fieldBytes(orderType)
        if fieldBytes == 0 {
            if !reader.failed {
                countKind(orderType & 0x1F)
                report("primary \(orderType)", "a primary order this client cannot read (type 0x\(OrderDecoder.hex2(orderType))); the rest of its update is dropped")
            }

            return false
        }

        // The zero flags count field bytes left out at the end because they are zero.
        let present = max(0, fieldBytes - ((control >> 6) & 0x03))
        var fields: UInt32 = 0
        for i in 0..<present {
            fields |= UInt32(reader.u8()) << UInt32(8 * i)
        }

        if control & OrderDecoder.boundsFlag != 0 {
            if control & OrderDecoder.zeroBoundsDeltasFlag == 0 {
                readBounds(&reader)
            }

            canvas.clipToBounds(boundsLeft, boundsTop, boundsRight, boundsBottom)
        } else {
            canvas.clipToScreen()
        }

        let delta = control & OrderDecoder.deltaCoordinatesFlag != 0
        let ok: Bool
        switch orderType {
        case OrderDecoder.dstBltType: ok = decodeDstBlt(&reader, fields, delta, &canvas)
        case OrderDecoder.patBltType: ok = decodePatBlt(&reader, fields, delta, &canvas)
        case OrderDecoder.scrBltType: ok = decodeScrBlt(&reader, fields, delta, &canvas)
        case OrderDecoder.lineToType: ok = decodeLineTo(&reader, fields, delta, &canvas)
        case OrderDecoder.opaqueRectType: ok = decodeOpaqueRect(&reader, fields, delta, &canvas)
        case OrderDecoder.memBltType: ok = decodeMemBlt(&reader, fields, delta, &canvas, memBlt, withBrush: false)
        case OrderDecoder.mem3BltType: ok = decodeMemBlt(&reader, fields, delta, &canvas, mem3Blt, withBrush: true)
        case OrderDecoder.multiOpaqueRectType: ok = decodeMultiOpaqueRect(&reader, fields, delta, &canvas)
        default: ok = decodeGlyphIndex(&reader, fields, &canvas)
        }

        if !ok {
            report("truncated primary", "a primary order that ends early; the rest of its update is dropped")
            return false
        }

        countKind(orderType)
        return true
    }

    /// The bounds: a description byte, then left, top, right, bottom - each absolute (16 bits), a delta (8 bits) or left as
    /// it was. Right and bottom are inclusive.
    private func readBounds(_ reader: inout OrderReader) {
        let description = reader.u8()
        boundsLeft = OrderDecoder.bound(&reader, description, 0x01, 0x10, boundsLeft)
        boundsTop = OrderDecoder.bound(&reader, description, 0x02, 0x20, boundsTop)
        boundsRight = OrderDecoder.bound(&reader, description, 0x04, 0x40, boundsRight)
        boundsBottom = OrderDecoder.bound(&reader, description, 0x08, 0x80, boundsBottom)
    }

    private static func bound(_ reader: inout OrderReader, _ description: Int, _ absolute: Int, _ delta: Int, _ previous: Int) -> Int {
        // With both flags set the absolute one is to be ignored.
        if description & delta != 0 {
            return Int(Int16(truncatingIfNeeded: previous + reader.i8()))
        }

        return description & absolute != 0 ? reader.i16() : previous
    }

    private static func readRectangle(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ first: Int,
                                      _ left: inout Int, _ top: inout Int, _ width: inout Int, _ height: inout Int) {
        if has(fields, first) {
            left = coord(&reader, delta, left)
        }

        if has(fields, first + 1) {
            top = coord(&reader, delta, top)
        }

        if has(fields, first + 2) {
            width = coord(&reader, delta, width)
        }

        if has(fields, first + 3) {
            height = coord(&reader, delta, height)
        }
    }

    /// BrushOrgX, BrushOrgY, BrushStyle, BrushHatch, BrushExtra as five consecutive fields from `first` on.
    static func readBrush(_ reader: inout OrderReader, _ fields: UInt32, _ first: Int, _ brush: BrushFields) {
        if has(fields, first) {
            brush.originX = reader.i8()
        }

        if has(fields, first + 1) {
            brush.originY = reader.i8()
        }

        if has(fields, first + 2) {
            brush.style = reader.u8()
        }

        if has(fields, first + 3) {
            brush.hatch = reader.u8()
        }

        if has(fields, first + 4) {
            let extra = reader.bytes(7)
            for i in 0..<extra.count {
                brush.extra[i] = extra[i]
            }
        }
    }

    /// DstBlt (2.2.2.2.1.1.2.1): nLeftRect, nTopRect, nWidth, nHeight, bRop.
    private func decodeDstBlt(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = dstBlt
        OrderDecoder.readRectangle(&reader, fields, delta, 1, &order.left, &order.top, &order.width, &order.height)
        if OrderDecoder.has(fields, 5) {
            order.rop = reader.u8()
        }

        if reader.failed {
            return false
        }

        if Rop.usesPattern(order.rop) || Rop.usesSource(order.rop) {
            report("rop dstblt", "a DstBlt with raster operation 0x\(OrderDecoder.hex2(order.rop)), which needs more than the destination; pattern and source count as black")
        }

        if !offscreen, let area = canvas.clip(order.left, order.top, order.width, order.height) {
            canvas.fill(area.x0, area.y0, area.x1, area.y1, rop: order.rop, pattern: .none)
        }

        return true
    }

    /// PatBlt (2.2.2.2.1.1.2.3): nLeftRect, nTopRect, nWidth, nHeight, bRop, BackColor, ForeColor, then the brush.
    private func decodePatBlt(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = patBlt
        OrderDecoder.readRectangle(&reader, fields, delta, 1, &order.left, &order.top, &order.width, &order.height)
        if OrderDecoder.has(fields, 5) {
            order.rop = reader.u8()
        }

        if OrderDecoder.has(fields, 6) {
            order.backColor = reader.u24()
        }

        if OrderDecoder.has(fields, 7) {
            order.foreColor = reader.u24()
        }

        OrderDecoder.readBrush(&reader, fields, 8, order.brush)
        if reader.failed {
            return false
        }

        guard !offscreen, let area = canvas.clip(order.left, order.top, order.width, order.height) else {
            return true
        }

        if Rop.usesSource(order.rop) {
            report("rop patblt", "a PatBlt with raster operation 0x\(OrderDecoder.hex2(order.rop)), which needs a source; it counts as black")
        }

        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64) { cells in
            guard let brush = tryBrush(order.brush, backWire: order.backColor, foreWire: order.foreColor, rop: order.rop, cells: cells) else {
                return
            }

            let pattern: Pattern
            if let solid = brush.solid {
                pattern = .ofColor(solid)
            } else if brush.usable {
                pattern = .ofBrush(UnsafePointer(cells.baseAddress!), originX: order.brush.originX, originY: order.brush.originY)
            } else {
                pattern = .none
            }

            canvas.fill(area.x0, area.y0, area.x1, area.y1, rop: order.rop, pattern: pattern)
        }

        return true
    }

    /// The brush of a PatBlt or Mem3Blt as 64 pixels (or one colour). Nil when the order cannot be drawn: a brush this client
    /// never announced (cached brushes) or does not know. usable false: the null brush, which is fine as long as the
    /// operation ignores the pattern.
    func tryBrush(_ brush: BrushFields, backWire: Int, foreWire: Int, rop: Int, cells: UnsafeMutableBufferPointer<UInt32>)
        -> (solid: UInt32?, usable: Bool)? {
        if brush.style & OrderDecoder.cachedBrushFlag != 0 {
            report("cached brush", "a cached brush, which this client never announced; the order is skipped")
            return nil
        }

        switch brush.style {
        case OrderDecoder.solidBrush:
            return (color(foreWire), true)

        case OrderDecoder.nullBrush:
            if Rop.usesPattern(rop) {
                // A hollow brush paints nothing.
                return nil
            }

            return (nil, false)

        case OrderDecoder.hatchedBrush where brush.hatch < 6:
            // The hatch lines in the foreground colour, the gaps in the background colour.
            OrderDecoder.hatches.withUnsafeBufferPointer { hatches in
                OrderDecoder.fillCells(UnsafeBufferPointer(rebasing: hatches[(brush.hatch * 8)..<(brush.hatch * 8 + 8)]), color(foreWire), color(backWire), cells)
            }

            return (nil, true)

        case OrderDecoder.patternBrush:
            // BrushHatch is the bottom row, BrushExtra the seven above it from the bottom up. A set bit takes the
            // background colour, a clear one the foreground colour - GDI's rule for monochrome patterns.
            var rows = [UInt8](repeating: 0, count: 8)
            for row in 0..<7 {
                rows[row] = brush.extra[6 - row]
            }

            rows[7] = UInt8(truncatingIfNeeded: brush.hatch)
            rows.withUnsafeBufferPointer { rows in
                OrderDecoder.fillCells(rows, color(backWire), color(foreWire), cells)
            }

            return (nil, true)

        default:
            report("brush \(brush.style)", "a brush of style 0x\(OrderDecoder.hex2(brush.style)) (hatch \(brush.hatch)), which this client does not know; the order is skipped")
            return nil
        }
    }

    /// Eight rows of eight bits, the leftmost pixel in the high bit: `set` where a bit is one, `clear` elsewhere.
    private static func fillCells(_ rows: UnsafeBufferPointer<UInt8>, _ set: UInt32, _ clear: UInt32, _ cells: UnsafeMutableBufferPointer<UInt32>) {
        for row in 0..<8 {
            for column in 0..<8 {
                cells[row * 8 + column] = (rows[row] >> UInt8(7 - column)) & 1 != 0 ? set : clear
            }
        }
    }

    /// ScrBlt (2.2.2.2.1.1.2.7): nLeftRect, nTopRect, nWidth, nHeight, bRop, nXSrc, nYSrc.
    private func decodeScrBlt(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = scrBlt
        OrderDecoder.readRectangle(&reader, fields, delta, 1, &order.left, &order.top, &order.width, &order.height)
        if OrderDecoder.has(fields, 5) {
            order.rop = reader.u8()
        }

        if OrderDecoder.has(fields, 6) {
            order.sourceX = OrderDecoder.coord(&reader, delta, order.sourceX)
        }

        if OrderDecoder.has(fields, 7) {
            order.sourceY = OrderDecoder.coord(&reader, delta, order.sourceY)
        }

        if reader.failed {
            return false
        }

        if Rop.usesPattern(order.rop) {
            report("rop scrblt", "a ScrBlt with raster operation 0x\(OrderDecoder.hex2(order.rop)), which needs a pattern; it counts as black")
        }

        guard !offscreen, let area = canvas.clip(order.left, order.top, order.width, order.height) else {
            return true
        }

        // Only where the source lies on the screen: the rest of the destination has no defined source.
        let offsetX = order.sourceX - order.left
        let offsetY = order.sourceY - order.top
        let x0 = max(area.x0, -offsetX)
        let y0 = max(area.y0, -offsetY)
        let x1 = min(area.x1, canvas.width - offsetX)
        let y1 = min(area.y1, canvas.height - offsetY)
        if x1 > x0 && y1 > y0 {
            canvas.screenBlit(x0, y0, x1, y1, sourceX: x0 + offsetX, sourceY: y0 + offsetY, rop: order.rop, pattern: .none)
        }

        return true
    }

    /// OpaqueRect (2.2.2.2.1.1.2.5): nLeftRect, nTopRect, nWidth, nHeight, then the colour one byte a field.
    private func decodeOpaqueRect(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = opaqueRect
        OrderDecoder.readRectangle(&reader, fields, delta, 1, &order.left, &order.top, &order.width, &order.height)
        order.color = OrderDecoder.readColorBytes(&reader, fields, 5, order.color)
        if reader.failed {
            return false
        }

        if !offscreen, let area = canvas.clip(order.left, order.top, order.width, order.height) {
            canvas.fill(area.x0, area.y0, area.x1, area.y1, rop: Rop.patCopy, pattern: .ofColor(color(order.color)))
        }

        return true
    }

    /// RedOrPaletteIndex, Green, Blue as three fields of one byte each, from `first` on.
    private static func readColorBytes(_ reader: inout OrderReader, _ fields: UInt32, _ first: Int, _ color: Int) -> Int {
        var color = color
        for i in 0..<3 where has(fields, first + i) {
            color = (color & ~(0xFF << (8 * i))) | reader.u8() << (8 * i)
        }

        return color
    }

    /// MultiOpaqueRect (2.2.2.2.1.1.2.6): nLeftRect, nTopRect, nWidth, nHeight, the colour, nDeltaEntries, CodedDeltaList.
    /// The delta rectangles are what is filled; the first four fields only bound them.
    private func decodeMultiOpaqueRect(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = multiOpaqueRect
        OrderDecoder.readRectangle(&reader, fields, delta, 1, &order.left, &order.top, &order.width, &order.height)
        order.color = OrderDecoder.readColorBytes(&reader, fields, 5, order.color)
        if OrderDecoder.has(fields, 8) {
            order.count = reader.u8()
        }

        if OrderDecoder.has(fields, 9) {
            // VARIABLE2_FIELD: two bytes of length, then the DELTA_RECTS_FIELD.
            let length = reader.u16()
            let list = reader.bytes(length)
            if length <= OrderDecoder.maxDeltaBytes {
                for i in 0..<list.count {
                    order.deltas[i] = list[i]
                }

                order.deltasLength = length
            } else {
                order.deltasLength = -1
            }
        }

        if reader.failed {
            return false
        }

        if order.count > OrderDecoder.maxDeltaRectangles || order.deltasLength < 0 {
            report("multiopaquerect", "a MultiOpaqueRect with more rectangles than the specification allows; it is skipped")
            return true
        }

        return withUnsafeTemporaryAllocation(of: Int.self, capacity: OrderDecoder.maxDeltaRectangles * 4) { rectangles in
            let complete = order.deltas.withUnsafeBytes { deltas in
                OrderDecoder.deltaRectangles(UnsafeRawBufferPointer(rebasing: deltas[0..<order.deltasLength]), order.count, rectangles)
            }

            if !complete {
                report("multiopaquerect list", "a MultiOpaqueRect whose rectangles end early; it is skipped")
                return true
            }

            if offscreen {
                return true
            }

            let pattern = Pattern.ofColor(color(order.color))
            for i in 0..<order.count {
                if let area = canvas.clip(rectangles[i * 4], rectangles[i * 4 + 1], rectangles[i * 4 + 2], rectangles[i * 4 + 3]) {
                    canvas.fill(area.x0, area.y0, area.x1, area.y1, rop: Rop.patCopy, pattern: pattern)
                }
            }

            return true
        }
    }

    /// DELTA_RECTS_FIELD (2.2.2.2.1.1.1.5) into (left, top, width, height) quadruples. Left and top are deltas to the previous
    /// rectangle, width and height are values of their own; a zero bit keeps the previous value. The rectangle before the
    /// first is (0, 0, 0, 0).
    private static func deltaRectangles(_ list: UnsafeRawBufferPointer, _ count: Int, _ rectangles: UnsafeMutableBufferPointer<Int>) -> Bool {
        var reader = OrderReader(list)
        let zeroBits = reader.bytes((count + 1) / 2)
        var left = 0, top = 0, width = 0, height = 0
        var i = 0
        while i < count && !reader.failed {
            let flags = Int(zeroBits[i / 2]) << (4 * (i % 2))
            if flags & 0x80 == 0 {
                left += reader.deltaValue()
            }

            if flags & 0x40 == 0 {
                top += reader.deltaValue()
            }

            if flags & 0x20 == 0 {
                width = reader.deltaValue()
            }

            if flags & 0x10 == 0 {
                height = reader.deltaValue()
            }

            rectangles[i * 4] = left
            rectangles[i * 4 + 1] = top
            rectangles[i * 4 + 2] = width
            rectangles[i * 4 + 3] = height
            i += 1
        }

        return !reader.failed
    }

    /// MemBlt (2.2.2.2.1.1.2.9): cacheId, nLeftRect, nTopRect, nWidth, nHeight, bRop, nXSrc, nYSrc, cacheIndex. Mem3Blt
    /// (2.2.2.2.1.1.2.10) has BackColor, ForeColor and the brush between nYSrc and cacheIndex.
    private func decodeMemBlt(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas, _ order: MemBltFields,
                        withBrush: Bool) -> Bool {
        if OrderDecoder.has(fields, 1) {
            order.cacheId = reader.u16()
        }

        OrderDecoder.readRectangle(&reader, fields, delta, 2, &order.left, &order.top, &order.width, &order.height)
        if OrderDecoder.has(fields, 6) {
            order.rop = reader.u8()
        }

        if OrderDecoder.has(fields, 7) {
            order.sourceX = OrderDecoder.coord(&reader, delta, order.sourceX)
        }

        if OrderDecoder.has(fields, 8) {
            order.sourceY = OrderDecoder.coord(&reader, delta, order.sourceY)
        }

        var indexField = 9
        if withBrush {
            if OrderDecoder.has(fields, 9) {
                order.backColor = reader.u24()
            }

            if OrderDecoder.has(fields, 10) {
                order.foreColor = reader.u24()
            }

            OrderDecoder.readBrush(&reader, fields, 11, order.brush)
            indexField = 16
        }

        if OrderDecoder.has(fields, indexField) {
            order.cacheIndex = reader.u16()
        }

        if reader.failed {
            return false
        }

        if offscreen {
            return true
        }

        if !withBrush {
            if Rop.usesPattern(order.rop) {
                report("rop memblt", "a MemBlt with raster operation 0x\(OrderDecoder.hex2(order.rop)), which needs a pattern; it counts as black")
            }

            drawCached(&canvas, order, pattern: .none)
            return true
        }

        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64) { cells in
            guard let brush = tryBrush(order.brush, backWire: order.backColor, foreWire: order.foreColor, rop: order.rop, cells: cells) else {
                return
            }

            let pattern: Pattern
            if let solid = brush.solid {
                pattern = .ofColor(solid)
            } else if brush.usable {
                pattern = .ofBrush(UnsafePointer(cells.baseAddress!), originX: order.brush.originX, originY: order.brush.originY)
            } else {
                pattern = .none
            }

            drawCached(&canvas, order, pattern: pattern)
        }

        return true
    }

    /// The cached bitmap of a MemBlt or Mem3Blt onto the screen. nXSrc and nYSrc count from the bitmap's top-left corner: the
    /// specification calls nYSrc inverted because Windows keeps bitmaps bottom-up, but measured from the top it is the plain
    /// offset, which is how Windows, xrdp and FreeRDP use it.
    private func drawCached(_ canvas: inout Canvas, _ order: MemBltFields, pattern: Pattern) {
        let cacheId = order.cacheId & 0xFF
        if cacheId == 0xFF {
            report("offscreen memblt", "a MemBlt from an offscreen bitmap, which this client never announced; it is skipped")
            return
        }

        guard let bitmap = cache.get(cacheId, order.cacheIndex) else {
            report("missing bitmap", "a MemBlt of a bitmap that is not in the cache (cache \(cacheId), entry \(order.cacheIndex)); it is skipped")
            return
        }

        guard let area = canvas.clip(order.left, order.top, order.width, order.height) else {
            return
        }

        // Only where the source lies inside the bitmap.
        let offsetX = order.sourceX - order.left
        let offsetY = order.sourceY - order.top
        let x0 = max(area.x0, -offsetX)
        let y0 = max(area.y0, -offsetY)
        let x1 = min(area.x1, bitmap.width - offsetX)
        let y1 = min(area.y1, bitmap.height - offsetY)
        if x1 <= x0 || y1 <= y0 {
            return
        }

        let first = (y0 + offsetY) * bitmap.width + x0 + offsetX
        bitmap.pixels.withUnsafeBufferPointer { pixels in
            let source = pixels.baseAddress!
            if !bitmap.indexed {
                canvas.blit(x0, y0, x1, y1, source: source, offset: first, stride: bitmap.width, rop: order.rop, pattern: pattern)
                return
            }

            // An 8-bit bitmap: through the colour table the MemBlt names, or the session's palette when the server never sent
            // that table.
            let table = order.cacheId >> 8
            let colors = table < OrderDecoder.colorTables && colorTableEntries[table].count == 256 ? colorTableEntries[table] : palette
            let width = x1 - x0
            colors.withUnsafeBufferPointer { colors in
                withUnsafeTemporaryAllocation(of: UInt32.self, capacity: width) { row in
                    for y in y0..<y1 {
                        let line = source + (first + (y - y0) * bitmap.width)
                        for x in 0..<width {
                            row[x] = Bgrx.store(colors[Int(Bgrx.store(line[x]) & 0xFF)] | Bgrx.opaque)
                        }

                        canvas.blitRow(x0, y, sourceRow: row.baseAddress!, count: width, rop: order.rop, pattern: pattern)
                    }
                }
            }

            canvas.markDrawn(x0, y0, x1, y1)
        }
    }

    /// LineTo (2.2.2.2.1.1.2.11): BackMode, nXStart, nYStart, nXEnd, nYEnd, BackColor, bRop2, PenStyle, PenWidth, PenColor.
    /// Always a solid line one pixel wide, which is all the order may describe.
    private func decodeLineTo(_ reader: inout OrderReader, _ fields: UInt32, _ delta: Bool, _ canvas: inout Canvas) -> Bool {
        let order = lineTo
        if OrderDecoder.has(fields, 1) {
            order.backMode = reader.u16()
        }

        OrderDecoder.readRectangle(&reader, fields, delta, 2, &order.startX, &order.startY, &order.endX, &order.endY)
        if OrderDecoder.has(fields, 6) {
            order.backColor = reader.u24()
        }

        if OrderDecoder.has(fields, 7) {
            order.rop2 = reader.u8()
        }

        if OrderDecoder.has(fields, 8) {
            order.penStyle = reader.u8()
        }

        if OrderDecoder.has(fields, 9) {
            order.penWidth = reader.u8()
        }

        if OrderDecoder.has(fields, 10) {
            order.penColor = reader.u24()
        }

        if reader.failed {
            return false
        }

        var rop2 = order.rop2
        if rop2 < 1 || rop2 > 16 {
            report("rop2", "a LineTo with binary raster operation \(rop2), which does not exist; it is drawn as R2_COPYPEN")
            rop2 = 13
        }

        if !offscreen {
            canvas.line(order.startX, order.startY, order.endX, order.endY, rop: Rop.fromRop2(rop2), pen: color(order.penColor))
        }

        return true
    }
}

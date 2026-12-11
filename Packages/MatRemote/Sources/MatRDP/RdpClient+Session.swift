import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpClient.Session.cs.
//
// The session itself: the licence, the capabilities both sides exchange (again whenever the desktop gets another size), and then pictures and
// pointers from the server. The pictures go straight into the Framebuffer, under its lock, and are marked dirty there – the renderer takes them.
extension RdpClient {
    /// The largest picture update, put together from fragments, this client accepts. Announced to the server.
    static let maxFragmented = 8 * 1024 * 1024
    static let pointerCacheSize = 32

    // ---- messages in the classic framing (TPKT, X.224, MCS) --------------------------------------------------------------------------------

    func slowPath(_ pdu: [UInt8]) throws {
        var reader = WireReader.rdp(pdu)
        try reader.skip(5)
        if try reader.u8() != 0xF0 {
            // Anything but data at this point is the server leaving (an X.224 disconnect request).
            throw SessionEnded()
        }

        _ = try reader.u8()
        let choice = try reader.u8() >> 2
        if choice == 8 {
            // MCS Disconnect Provider Ultimatum.
            lock.withLock {
                if _endReason == nil { _endReason = RdpErrorInfo.describe(0) }
            }
            throw SessionEnded()
        }

        if choice != 26 {
            return
        }

        // Send Data Indication: who sent it, on which channel, a byte of flags, the length.
        try reader.skip(2)
        let channel = try reader.u16be()
        _ = try reader.u8()
        let length = try reader.perLength()
        let data = try reader.sub(min(length, reader.remaining))
        if channel == lock.withLock({ _ioChannel }) {
            try ioData(data)
        } else if let joined = channelsById[channel] {
            trace("channel \(joined.channel.name) (\(channel)): \(data.remaining) bytes")
            if let message = joined.reassembler.add(data.data[data.position..<data.end]) {
                // A channel never throws on what the server sends: one that trips over a message reports it and the picture goes on.
                joined.channel.receive(message)
            }
        }
    }

    private func ioData(_ data: WireReader) throws {
        var reader = data
        if !licensed {
            // Until the licence is settled the server's messages carry a security header; its flags say "licence". Anything else means the
            // server skipped that step.
            var peek = reader
            if reader.remaining >= 4, try peek.u16() & 0x0080 != 0 {
                try reader.skip(4)
                try license(reader)
                return
            }

            licensed = true
        }

        // One data unit may hold several messages, each with its own length.
        while reader.remaining >= 6 {
            let total = Int(try reader.u16())
            if total == 0x8000 {
                // A flow-control message, a relic: eight bytes in all.
                try reader.skip(min(6, reader.remaining))
                continue
            }

            let type = Int(try reader.u16()) & 0x0F
            _ = try reader.u16()
            if total < 6 {
                throw ProtocolError("a message of impossible length")
            }

            let body = try reader.sub(min(total - 6, reader.remaining))
            trace("share control type \(type), \(body.remaining) bytes")
            switch type {
            case 1:
                try demandActive(body)
            case 6:
                // Deactivate All: the server is about to offer its capabilities again (a new desktop size).
                lock.withLock { _active = false }
            case 7:
                try dataPdu(body)
            case 10:
                throw RdpError("This server passes the session on to another one (a connection broker), which MatGate's own engine cannot follow yet.")
            default:
                break
            }
        }
    }

    private func license(_ data: WireReader) throws {
        var reader = data
        let type = try reader.u8()
        try reader.skip(3)
        if type == 0xFF {
            // An "error" that is none: code 7 means this client needs no licence.
            let code = try reader.u32()
            if code == 0x0000_0007 {
                licensed = true
                return
            }

            throw RdpError("The RDP server refused the connection for licensing reasons (code \(code)).")
        }

        // A real licence exchange, as terminal servers with client access licences start it.
        throw RdpError("This server asks for a Remote Desktop licence (a terminal server). MatGate's own engine cannot do that yet.")
    }

    // ---- capabilities -----------------------------------------------------------------------------------------------------------------------

    private func demandActive(_ body: WireReader) throws {
        var reader = body
        let shareId = try reader.u32()
        let sourceLength = Int(try reader.u16())
        _ = try reader.u16()
        try reader.skip(sourceLength)
        let count = Int(try reader.u16())
        _ = try reader.u16()
        var width = options.width
        var height = options.height
        var colorDepth = lock.withLock { _colorDepth }
        var fastPathInput: Bool?
        var chunkSize: Int?
        var i = 0
        while i < count && reader.remaining >= 4 {
            let type = try reader.u16()
            let length = Int(try reader.u16())
            if length < 4 {
                throw ProtocolError("a capability of impossible length")
            }

            var set = try reader.sub(min(length - 4, reader.remaining))
            switch type {
            case 0x0002 where set.remaining >= 12:
                colorDepth = Int(try set.u16())
                try set.skip(6)
                width = Int(try set.u16())
                height = Int(try set.u16())
            case 0x000D where set.remaining >= 2:
                // Fast-path input in either of its two forms.
                fastPathInput = try set.u16() & 0x0028 != 0
            case 0x0014 where set.remaining >= 8:
                _ = try set.u32()
                let chunk = try set.u32()
                if chunk >= 1600 && chunk <= 16256 {
                    chunkSize = Int(chunk)
                }
            default:
                break
            }
            i += 1
        }

        if width < 1 || height < 1 || width > 16384 || height > 16384 {
            throw ProtocolError("a desktop of impossible size")
        }

        var resized = false
        let (oldWidth, oldHeight) = lock.withLock { (_width, _height) }
        if width != oldWidth || height != oldHeight || !hadPicture {
            resized = hadPicture
            framebuffer.resize(PixelSize(width: width, height: height))
            hadPicture = true
        }
        lock.withLock {
            _shareId = shareId
            _colorDepth = colorDepth
            _width = width
            _height = height
            if let fastPathInput { _serverFastPathInput = fastPathInput }
            if let chunkSize { _chunkSize = chunkSize }
        }

        // The server starts its bitmap caches and its order encoding afresh with every activation.
        if orders == nil {
            orders = OrderDecoder(log: log)
        }
        orders?.reset(colorDepth: [8, 15, 16, 24, 32].contains(colorDepth) ? colorDepth : 32)

        confirmActive()
        finishActivation()
        if resized {
            currentHandler?.resized(width: width, height: height)
        }
    }

    private func confirmActive() {
        sendControl(0x13, confirmActiveBody(serverDepth: colorDepth))
    }

    /// What this client can take. Deliberately little: bitmaps in full colour (or in the colours asked for), pointers, virtual channels, and the
    /// few drawing orders with their bitmap caches that the order decoder draws completely (servers like xrdp paint with orders only) – no glyphs,
    /// brushes or offscreen caches, no codecs, so the rest comes as plain compressed bitmaps. serverDepth is the colour depth the server settled
    /// on. (Internal for the tests, which read the bytes.)
    func confirmActiveBody(serverDepth: Int) -> [UInt8] {
        let sets = WireWriter(capacity: 512)
        var count = 0
        let (width, height, shareId) = lock.withLock { (_width, _height, _shareId) }

        func begin(_ type: Int, _ length: Int) {
            sets.u16(type).u16(length)
            count += 1
        }

        // General: Windows, protocol version 2; fast-path output, no compression header in front of bitmaps, long credentials, salted
        // checksums.
        begin(0x0001, 24)
        sets.u16(1).u16(3).u16(0x0200).u16(0).u16(0).u16(0x0415).u16(0).u16(0).u16(0).u8(0).u8(0)

        // Bitmap: 32 bits a pixel (or the depth the server settled on, where fewer colours were asked for), this desktop size, resizing allowed,
        // compression on; the alpha plane may be left out.
        begin(0x0002, 28)
        sets.u16(bitmapDepth(serverDepth)).u16(1).u16(1).u16(1).u16(width).u16(height).u16(0).u16(1).u16(1).u8(0).u8(0x08).u16(1).u16(0)

        // Order: the primary orders the decoder draws completely, by their negotiation index (DstBlt, PatBlt with OpaqueRect, ScrBlt, MemBlt,
        // Mem3Blt, MultiOpaqueRect); orders by negotiation, zero bounds deltas, colour indices; no SaveBitmap (desktop save size zero), no extra
        // flags (no frame markers, no revision 3 bitmaps).
        begin(0x0003, 88)
        var support = [UInt8](repeating: 0, count: 32)
        for index in OrderDecoder.negotiatedOrders {
            support[Int(index)] = 1
        }

        sets.zero(16).u32(0).u16(1).u16(20).u16(0).u16(1).u16(0).u16(0x002A).bytes(support).u16(0).u16(0).u32(0).u32(0).u16(0).u16(0).u16(0).u16(0)

        // Bitmap cache, revision 2: the three caches the decoder keeps (16 x 16, 32 x 32 and 64 x 64 tiles), in memory only – no persistent
        // keys, no waiting list.
        begin(0x0013, 40)
        sets.u16(0).u8(0).u8(BitmapCache.entries.count)
        for cache in 0..<5 {
            sets.u32(cache < BitmapCache.entries.count ? UInt32(BitmapCache.entries[cache]) : 0)
        }

        sets.zero(12)

        // Pointer: coloured pointers, cached under these many numbers.
        begin(0x0008, 10)
        sets.u16(1).u16(Self.pointerCacheSize).u16(Self.pointerCacheSize)

        // Input: scancodes, the extra mouse buttons, Unicode characters, fast-path, a horizontal wheel.
        begin(0x000D, 88)
        sets.u16(0x013D).u16(0).u32(options.keyboardLayout).u32(4).u32(0).u32(12).zero(64)

        // Brush, glyph cache, off-screen cache: none.
        begin(0x000F, 8)
        sets.u32(0)
        begin(0x0010, 52)
        sets.zero(48)
        begin(0x0011, 12)
        sets.u32(0).u16(0).u16(0)

        // Virtual channels: uncompressed.
        begin(0x0014, 12)
        sets.u32(0).u32(1600)

        // Sound (beeps), share, font, control, window activation, colour cache: the customary values.
        begin(0x000C, 8)
        sets.u16(1).u16(0)
        begin(0x0009, 8)
        sets.u16(0).u16(0)
        begin(0x000E, 8)
        sets.u16(1).u16(0)
        begin(0x0005, 12)
        sets.u16(0).u16(0).u16(2).u16(2)
        begin(0x0007, 12)
        sets.u16(0).u16(0).u16(0).u16(0)
        begin(0x000A, 8)
        sets.u16(6).u16(0)

        // Large picture updates may come in fragments of up to this size in total.
        begin(0x001A, 8)
        sets.u32(Self.maxFragmented)

        // Pointers of up to 96 x 96 and 384 x 384 pixels.
        begin(0x001B, 6)
        sets.u16(0x0003)

        let source = "MSTSC"
        let body = WireWriter(capacity: sets.count + 32)
        body.u32(shareId).u16(0x03EA).u16(source.utf8.count + 1).u16(sets.count + 4)
        body.bytes(Array(source.utf8)).u8(0)
        body.u16(count).u16(0).bytes(sets.bytes)
        return body.bytes
    }

    /// The colour depth the bitmap capability names. Full colour stays 32, as it always was – also where a server limited by policy settled on
    /// fewer. Where fewer colours were asked for, the depth the server settled on, as the specification wants it (and other clients send it).
    private func bitmapDepth(_ serverDepth: Int) -> Int {
        options.colorDepth >= 32 ? 32 : [8, 15, 16, 24, 32].contains(serverDepth) ? serverDepth : options.colorDepth
    }

    /// The messages that finish the exchange: synchronise, take control, and the font list that makes the server start drawing.
    private func finishActivation() {
        sendData(0x1F, [0x01, 0x00, 0xEA, 0x03])
        sendData(0x14, [0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        sendData(0x14, [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        sendData(0x27, [0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x32, 0x00])
    }

    /// A message of the session with its "share control" header.
    func sendControl(_ type: Int, _ body: [UInt8]) {
        let (userChannel, ioChannel) = lock.withLock { (_userChannel, _ioChannel) }
        let message = WireWriter(capacity: body.count + 6)
        message.u16(body.count + 6).u16(type | 0x10).u16(userChannel).bytes(body)
        if let data = try? mcsData(ioChannel, message.bytes) {
            send(data)
        }
    }

    /// A data message of the session: the share control header, the share data header, the content.
    func sendData(_ type: Int, _ content: [UInt8]) {
        let shareId = lock.withLock { _shareId }
        let body = WireWriter(capacity: content.count + 12)
        body.u32(shareId).u8(0).u8(1).u16(content.count + 4).u8(type).u8(0).u16(0).bytes(content)
        sendControl(0x07, body.bytes)
    }

    private func dataPdu(_ body: WireReader) throws {
        var reader = body
        try reader.skip(8)
        let type = try reader.u8()
        let compression = try reader.u8()
        _ = try reader.u16()
        trace("data type 0x\(String(type, radix: 16)), \(body.remaining) bytes")
        if compression & 0x20 != 0 {
            throw ProtocolError("compressed data, which this client never asked for")
        }

        switch type {
        case 0x02:
            try update(reader.rest())
        case 0x1B:
            try slowPointer(reader.rest())
        case 0x28:
            // The font map: the last of the server's finishing messages. The desktop is live.
            lock.withLock { _active = true }
            openChannels()
        case 0x2F:
            let code = try reader.u32()
            if code != 0 {
                lock.withLock {
                    _endReason = RdpErrorInfo.describe(code)
                    _endCode = code
                }
                log?("the server gives a reason: 0x" + String(format: "%08X", code))
            }
        default:
            break
        }
    }

    private func openChannels() {
        if channelsOpened {
            return
        }

        channelsOpened = true
        for id in channelOrder {
            channelsById[id]?.channel.opened()
        }
    }

    // ---- fast-path: pictures and pointers ---------------------------------------------------------------------------------------------------

    func fastPath(_ pdu: [UInt8], header: Int) throws {
        if pdu[0] & 0x80 != 0 {
            throw ProtocolError("an encrypted message on a connection that TLS secures")
        }

        var reader = WireReader.rdp(pdu, from: header)
        while reader.remaining >= 3 {
            let update = try reader.u8()
            let code = Int(update & 0x0F)
            let fragment = Int((update >> 4) & 0x03)
            if update & 0x80 != 0 {
                throw ProtocolError("compressed data, which this client never asked for")
            }

            let data = try reader.bytes(Int(try reader.u16()))
            trace("fast-path update \(code), fragment \(fragment), \(data.count) bytes")
            switch fragment {
            case 0:
                try fastUpdate(code, data)
            case 2:
                // The first piece of an update too large for one message.
                fragments.removeAll(keepingCapacity: true)
                fragmentsCode = code
                try appendFragment(data)
            case 3:
                try appendFragment(data)
            default:
                try appendFragment(data)
                let whole = fragmentsCode
                fragmentsCode = -1
                if whole >= 0 {
                    try fastUpdate(whole, fragments)
                }

                fragments.removeAll(keepingCapacity: true)
            }
        }
    }

    private func appendFragment(_ data: [UInt8]) throws {
        if fragmentsCode < 0 {
            // A piece without a beginning: dropped.
            return
        }

        if fragments.count + data.count > Self.maxFragmented {
            throw ProtocolError("a picture update larger than this client allowed")
        }

        fragments.append(contentsOf: data)
    }

    func fastUpdate(_ code: Int, _ data: [UInt8]) throws {
        var reader = WireReader.rdp(data)
        switch code {
        case 0:
            drawOrders(data, fastPath: true)
        case 4:
            // Surface commands: never announced, so a server sending them is in error. The picture would be wrong from here on; say so once in
            // the log.
            if !warnedOrders {
                warnedOrders = true
                log?("the server sends drawing commands this client did not ask for (update code \(code))")
            }
        case 1, 2:
            try update(data)
        case 5:
            currentHandler?.cursorHidden()
        case 6:
            currentHandler?.cursorDefault()
        case 8:
            // FASTPATH_UPDATETYPE_PTR_POSITION: where the server put the pointer (xPos, yPos).
            if reader.remaining >= 4 {
                let x = Int(try reader.u16())
                let y = Int(try reader.u16())
                currentHandler?.pointerMoved(x: x, y: y)
            }
        case 9:
            try colorPointer(&reader, bitsPerPixel: 24, large: false)
        case 10:
            cachedPointerUpdate(Int(try reader.u16()))
        case 11:
            let bitsPerPixel = Int(try reader.u16())
            try colorPointer(&reader, bitsPerPixel: bitsPerPixel, large: false)
        case 12:
            let bitsPerPixel = Int(try reader.u16())
            try colorPointer(&reader, bitsPerPixel: bitsPerPixel, large: true)
        default:
            break
        }
    }

    /// A graphics update in the form both framings share: its kind first.
    private func update(_ data: [UInt8]) throws {
        var reader = WireReader.rdp(data)
        switch try reader.u16() {
        case 0:
            drawOrders(reader.rest(), fastPath: false)
        case 1:
            try bitmaps(&reader)
        case 2:
            // A palette for eight-bit colour: red, green, blue per entry.
            _ = try reader.u16()
            let colors = Int(min(try reader.u32(), 256))
            for i in 0..<colors {
                let entry = try reader.bytes(3)
                palette[i] = 0xFF00_0000 | UInt32(entry[0]) << 16 | UInt32(entry[1]) << 8 | UInt32(entry[2])
            }
        default:
            break
        }
    }

    /// Drawing orders in either framing: fast-path starts with the number of orders, the slow-path update has padding around it.
    private func drawOrders(_ data: [UInt8], fastPath: Bool) {
        guard let orders else {
            // Orders before the first activation: there are no caches they could refer to.
            return
        }

        var drawn: DrawnArea?
        framebuffer.withLockedPixels { pixels, stride, size in
            let target = UnsafeMutableRawBufferPointer(start: pixels, count: pixels == nil ? 0 : stride * size.height)
            drawn = palette.withUnsafeBufferPointer { palette in
                data.withUnsafeBytes { update in
                    fastPath
                        ? orders.decodeFastPath(update, framebuffer: target, width: size.width, height: size.height, palette: palette)
                        : orders.decodeSlowPath(update, framebuffer: target, width: size.width, height: size.height, palette: palette)
                }
            }
            if let drawn {
                framebuffer.markDirtyLocked(PixelRect(x: drawn.x, y: drawn.y, width: drawn.width, height: drawn.height))
            }
        }

        if Self.tracing {
            trace("orders: " + orders.takeSummary())
        }

        if let drawn {
            currentHandler?.updated(x: drawn.x, y: drawn.y, width: drawn.width, height: drawn.height)
        }
    }

    private func bitmaps(_ reader: inout WireReader) throws {
        let count = Int(try reader.u16())
        var left = Int.max
        var top = Int.max
        var right = -1
        var bottom = -1
        var undecoded: [String] = []
        var size = PixelSize(width: 0, height: 0)
        // The lock is taken per bitmap (the C# held it for the whole update): an update of many tiles – a Debug build needs tens of
        // milliseconds for a full screen – never keeps the renderer waiting for all of them. The update is marked changed once, at its end.
        for _ in 0..<count {
            let destLeft = Int(try reader.u16())
            let destTop = Int(try reader.u16())
            let destRight = Int(try reader.u16())
            let destBottom = Int(try reader.u16())
            let width = Int(try reader.u16())
            let height = Int(try reader.u16())
            let bitsPerPixel = Int(try reader.u16())
            let flags = try reader.u16()
            let bits = try reader.sub(Int(try reader.u16()))
            let compressed = flags & 0x0001 != 0
            let ok = framebuffer.withLockedPixels { pixels, stride, locked in
                size = locked
                let target = UnsafeMutableRawBufferPointer(start: pixels, count: pixels == nil ? 0 : stride * locked.height)
                return bits.data.withUnsafeBytes { all in
                    palette.withUnsafeBufferPointer { palette in
                        BitmapDecoder.decode(UnsafeRawBufferPointer(rebasing: all[bits.position..<bits.end]), bitsPerPixel: bitsPerPixel,
                                             compressed: compressed, hasCompressionHeader: compressed && flags & 0x0400 == 0,
                                             width: width, height: height, framebuffer: target,
                                             framebufferWidth: locked.width, framebufferHeight: locked.height,
                                             destLeft: destLeft, destTop: destTop, destRight: destRight, destBottom: destBottom, palette: palette)
                    }
                }
            }
            if Self.tracing {
                undecoded.append("trace: bitmap \(width)x\(height) at \(destLeft),\(destTop)-\(destRight),\(destBottom), \(bitsPerPixel) bits, "
                                 + "flags 0x\(String(flags, radix: 16)), \(bits.remaining) bytes, \(ok ? "drawn" : "refused")")
            }
            if !ok {
                undecoded.append("a bitmap of \(width)x\(height) at \(bitsPerPixel) bits could not be decoded")
            }

            left = min(left, destLeft)
            top = min(top, destTop)
            right = max(right, destRight)
            bottom = max(bottom, destBottom)
        }

        left = max(left, 0)
        top = max(top, 0)
        right = min(right, size.width - 1)
        bottom = min(bottom, size.height - 1)
        var changed: PixelRect?
        if right >= left && bottom >= top {
            let rect = PixelRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            framebuffer.markDirty(rect)
            changed = rect
        }

        for line in undecoded {
            log?(line)
        }

        if let changed {
            currentHandler?.updated(x: changed.x, y: changed.y, width: changed.width, height: changed.height)
        }
    }

    // ---- pointers ---------------------------------------------------------------------------------------------------------------------------

    func slowPointer(_ data: [UInt8]) throws {
        var reader = WireReader.rdp(data)
        let type = try reader.u16()
        _ = try reader.u16()
        switch type {
        case 3:
            // TS_PTRMSGTYPE_POSITION: where the server put the pointer (TS_POINTERPOSATTRIBUTE: xPos, yPos).
            if reader.remaining >= 4 {
                let x = Int(try reader.u16())
                let y = Int(try reader.u16())
                currentHandler?.pointerMoved(x: x, y: y)
            }
        case 1:
            if try reader.u32() == 0 {
                currentHandler?.cursorHidden()
            } else {
                currentHandler?.cursorDefault()
            }
        case 6:
            try colorPointer(&reader, bitsPerPixel: 24, large: false)
        case 7:
            cachedPointerUpdate(Int(try reader.u16()))
        case 8:
            let bitsPerPixel = Int(try reader.u16())
            try colorPointer(&reader, bitsPerPixel: bitsPerPixel, large: false)
        default:
            break
        }
    }

    private func colorPointer(_ reader: inout WireReader, bitsPerPixel: Int, large: Bool) throws {
        let index = Int(try reader.u16())
        let hotX = Int(try reader.u16())
        let hotY = Int(try reader.u16())
        let width = Int(try reader.u16())
        let height = Int(try reader.u16())
        let andLength = large ? Int(min(try reader.u32(), UInt32(Int32.max))) : Int(try reader.u16())
        let xorLength = large ? Int(min(try reader.u32(), UInt32(Int32.max))) : Int(try reader.u16())
        let xor = try reader.bytes(xorLength)
        let and = try reader.bytes(andLength)
        if width < 1 || width > 384 || height < 1 || height > 384 {
            return
        }

        guard let rgba = PointerDecoder.decode(xorBitsPerPixel: bitsPerPixel, width: width, height: height, xorMask: xor, andMask: and,
                                               palette: palette) else {
            log?("a pointer of \(width)x\(height) at \(bitsPerPixel) bits could not be decoded")
            return
        }

        let pointer = CachedPointer(hotX: min(hotX, width - 1), hotY: min(hotY, height - 1), width: width, height: height, rgba: rgba)
        if index < pointers.count {
            pointers[index] = pointer
        }

        currentHandler?.cursor(hotX: pointer.hotX, hotY: pointer.hotY, width: width, height: height, rgba: rgba)
    }

    private func cachedPointerUpdate(_ index: Int) {
        if index < pointers.count, let pointer = pointers[index] {
            currentHandler?.cursor(hotX: pointer.hotX, hotY: pointer.hotY, width: pointer.width, height: pointer.height, rgba: pointer.rgba)
        }
    }
}

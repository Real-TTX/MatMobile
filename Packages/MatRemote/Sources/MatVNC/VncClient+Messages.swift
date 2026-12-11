import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncClient.Messages.cs: the read loop – the server's messages, one after the other, in a thread of their own.
extension VncClient {
    static let encodingCursor: Int32 = -239
    static let encodingDesktopSize: Int32 = -223
    static let encodingLastRect: Int32 = -224
    static let encodingCompressionLevel: Int32 = -256
    static let encodingExtendedDesktopSize: Int32 = -308
    static let encodingFence: Int32 = -312
    static let encodingContinuousUpdates: Int32 = -313
    static let encodingExtendedClipboard = Int32(bitPattern: 0xC0A1_E5CE)

    static let fenceBlockBefore: UInt32 = 1
    static let fenceBlockAfter: UInt32 = 2
    static let fenceRequest: UInt32 = 0x8000_0000

    // An update of more rectangles than this is not kept rectangle by rectangle: the rest becomes one box.
    static let maxAreas = 256

    /// The server announced ExtendedDesktopSize, so requestSize can work.
    public var canResize: Bool { lock.withLock { _canResize } }

    /// How many rectangles of an encoding the server has sent – for the tests, and for the log.
    func rectangles(_ encoding: VncEncoding) -> Int { lock.withLock { rectangleCounts[Int(encoding.rawValue)] } }

    /// The server sends updates without being asked for each (for the tests).
    var continuousUpdates: Bool { lock.withLock { _continuous } }

    /// The server speaks the Extended Clipboard, so text is not limited to Latin-1 (for the tests).
    var extendedClipboard: Bool { lock.withLock { clipboardCaps != 0 } }

    /// How long the last update took from its first byte to the picture being there, and how much of that went into reading from the line –
    /// which is waiting for the server more than anything else. The rest is the unpacking. (Nanoseconds.)
    var lastUpdateTime: UInt64 { lock.withLock { lastUpdateNanoseconds } }

    var lastUpdateWait: UInt64 { lock.withLock { lastUpdateWaitNanoseconds } }

    func readLoop() -> Result<Void, Error> {
        var ending: VncError?
        if let reader = lock.withLock({ self.reader }) {
            do {
                // Checked before every message: what is still in the reader's buffer after a close from inside a callback must not reach the
                // decoders.
                while !lock.withLock({ disposed || runCancelled }), let type = try reader.tryReadByte() {
                    try readMessage(reader, type)
                }
            } catch let failure as VncError {
                ending = failure
            } catch {
                // Nothing else is thrown in here; should it be, it is what the server sent.
                ending = VncError("The VNC server sent something that cannot be read.")
            }
        }

        closeLine()
        lock.withLock {
            state = .closed
            readThread = nil
        }
        tight.dispose()
        zrle.dispose()

        // The writer has nothing left to wait for.
        send.stopRunning()

        // Cut on purpose: whatever the reader made of that is no error.
        if lock.withLock({ disposed || runCancelled }) {
            return .success(())
        }

        write(log: "VNC: the connection to \(target) has ended\(ending.map { ": " + $0.message } ?? "") (rectangles: \(summary())).")
        if let failure = lock.withLock({ failure }) {
            return .failure(VncError(failure, kind: .network))
        }
        if let ending { return .failure(ending) }
        return .success(())
    }

    private func summary() -> String {
        let parts = VncEncoding.allCases.compactMap { encoding -> String? in
            let count = rectangles(encoding)
            return count > 0 ? "\(encoding.name) \(count)" : nil
        }
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }

    private func readMessage(_ reader: VncReader, _ type: UInt8) throws {
        switch type {
        case 0:
            let started = DispatchTime.now().uptimeNanoseconds
            let waited = reader.waited
            try readUpdate(reader)
            let took = DispatchTime.now().uptimeNanoseconds &- started
            let wait = reader.waited &- waited
            lock.withLock {
                lastUpdateNanoseconds = took
                lastUpdateWaitNanoseconds = wait
            }
        case 1:
            // SetColourMapEntries: the colours of a palette. MatGate asks for true colour, so there is none; the message is taken off the line and
            // forgotten.
            try reader.skip(3)
            try reader.skip(Int64(try reader.readUInt16()) * 6)
        case 2:
            // Bell.
            break
        case 3:
            try readCutText(reader)
        case 150:
            // EndOfContinuousUpdates. The first one is the server's way of saying that it can send updates without being asked for each; that is
            // switched on then, and stays on.
            let first: Bool = lock.withLock {
                if _continuous { return false }
                _continuous = true
                return true
            }
            if first { sendContinuousUpdates() }
        case 248:
            try readFence(reader)
        default:
            throw VncError("The VNC server sent a message MatGate does not know (type \(type)).")
        }
    }

    // FramebufferUpdate: a number of rectangles, each packed in its own way.
    private func readUpdate(_ reader: VncReader) throws {
        try reader.skip(1)
        let count = Int(try reader.readUInt16())
        for _ in 0..<count {
            let header = try reader.take(12)
            let x = Int(header[0]) << 8 | Int(header[1])
            let y = Int(header[2]) << 8 | Int(header[3])
            let width = Int(header[4]) << 8 | Int(header[5])
            let height = Int(header[6]) << 8 | Int(header[7])
            let encoding = Int32(bitPattern: UInt32(header[8]) << 24 | UInt32(header[9]) << 16 | UInt32(header[10]) << 8 | UInt32(header[11]))
            if encoding == Self.encodingLastRect {
                // A server that does not know the number of rectangles in advance names 65535 and ends with this.
                break
            }

            try readRectangle(reader, x, y, width, height, encoding)
        }

        present()

        // Without continuous updates the server sends the next update only when asked. With them a request is only needed where the picture has
        // to come anew as a whole.
        if !continuousUpdates || refresh {
            requestUpdate(incremental: !refresh)
        }

        refresh = false
    }

    private func readRectangle(_ reader: VncReader, _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ encoding: Int32) throws {
        switch encoding {
        case Self.encodingCursor:
            try readCursor(reader, x, y, width, height)
            return
        case Self.encodingDesktopSize:
            // The plain form of a new size says nothing about the picture: it is asked for as a whole.
            if try resize(width, height) {
                refresh = true
            }
            return
        case Self.encodingExtendedDesktopSize:
            try readLayout(reader, x, y, width, height)
            return
        default:
            break
        }

        guard let kind = VncEncoding(rawValue: encoding) else {
            // Its length is unknown, so nothing behind it can be read either.
            throw VncError("The VNC server sent a picture packed in a way MatGate did not ask for (encoding \(encoding)).")
        }

        guard let target = back else { throw VncError("The VNC server sent a picture before the desktop.") }
        if !target.contains(x, y, width, height) {
            throw VncError("The VNC server sent a picture for a place outside the desktop (\(width) x \(height) at \(x), \(y) on \(target.width) x \(target.height)).")
        }

        // The decoders check what the server sends before they use it.
        switch kind {
        case .raw: try RawDecoder.decode(reader, target, x, y, width, height)
        case .copyRect: try CopyRectDecoder.decode(reader, target, x, y, width, height)
        case .rre: try RreDecoder.decode(reader, target, x, y, width, height)
        case .hextile: try HextileDecoder.decode(reader, target, x, y, width, height)
        case .tight: try tight.decode(reader, target, x, y, width, height)
        case .zrle: try zrle.decode(reader, target, x, y, width, height)
        }

        lock.withLock { rectangleCounts[Int(encoding)] += 1 }
        if width == 0 || height == 0 { return }

        let area = PixelRect(x: x, y: y, width: width, height: height)
        if changed.count < Self.maxAreas {
            changed.append(area)
        } else {
            changed[Self.maxAreas - 1] = changed[Self.maxAreas - 1].union(area)
        }
    }

    // The update is complete: what it changed goes into the picture others read, in one piece.
    private func present() {
        guard !changed.isEmpty, let back else { return }
        var box = PixelRect(x: 0, y: 0, width: 0, height: 0)
        framebuffer.withLockedPixels { pixels, stride, size in
            guard let pixels, size.width == back.width, size.height == back.height else { return }
            let source = UnsafeRawPointer(back.pixels.baseAddress!)
            for area in changed {
                if area.x == 0 && area.width == back.width && stride == back.width * 4 {
                    let start = area.y * back.width * 4
                    (pixels + start).copyMemory(from: source + start, byteCount: area.width * area.height * 4)
                } else {
                    for row in 0..<area.height {
                        (pixels + (area.y + row) * stride + area.x * 4)
                            .copyMemory(from: source + ((area.y + row) * back.width + area.x) * 4, byteCount: area.width * 4)
                    }
                }
                framebuffer.markDirtyLocked(area)
                box = box.union(area)
            }
        }

        changed.removeAll(keepingCapacity: true)
        handler.updated(x: box.x, y: box.y, width: box.width, height: box.height)
    }

    /// The whole of `back` into the framebuffer, in its size (a new desktop, a new size).
    func present(whole back: VncFramebuffer) {
        framebuffer.resize(PixelSize(width: back.width, height: back.height))
        framebuffer.withLockedPixels { pixels, stride, size in
            guard let pixels, size.width == back.width, size.height == back.height, back.width > 0 else { return }
            let source = UnsafeRawPointer(back.pixels.baseAddress!)
            for row in 0..<back.height {
                (pixels + row * stride).copyMemory(from: source + row * back.width * 4, byteCount: back.width * 4)
            }
            framebuffer.markDirtyLocked(PixelRect(x: 0, y: 0, width: back.width, height: back.height))
        }
    }

    // The desktop has another size. What it showed stays where both sizes overlap – the server sends what is new. False when the size is the one
    // there already is.
    @discardableResult
    private func resize(_ width: Int, _ height: Int) throws -> Bool {
        guard let old = back else { return false }
        if width == old.width && height == old.height { return false }

        let back = try VncFramebuffer(width: width, height: height)
        back.copyFrom(old)
        self.back = back
        changed.removeAll(keepingCapacity: true)
        present(whole: back)
        lock.withLock {
            _width = width
            _height = height
        }

        write(log: "VNC: the desktop of \(target) is \(width) x \(height) now.")
        handler.resized(width: width, height: height)
        if continuousUpdates {
            // Continuous updates are for an area; the server goes on with the old one otherwise.
            sendContinuousUpdates()
        }
        return true
    }

    // ExtendedDesktopSize: the desktop's size together with the screens it is made of. Sent when the size changes, as the answer to
    // requestSize, and once at the beginning – which is how MatGate learns that the server can change its size on request at all.
    private func readLayout(_ reader: VncReader, _ reason: Int, _ status: Int, _ width: Int, _ height: Int) throws {
        let count = Int(try reader.readByte())
        try reader.skip(3)
        var id: UInt32 = 0
        var flags: UInt32 = 0
        for index in 0..<count {
            let screen = try reader.take(16)
            if index == 0 {
                id = UInt32(screen[0]) << 24 | UInt32(screen[1]) << 16 | UInt32(screen[2]) << 8 | UInt32(screen[3])
                flags = UInt32(screen[12]) << 24 | UInt32(screen[13]) << 16 | UInt32(screen[14]) << 8 | UInt32(screen[15])
            }
        }

        if reason == 1 && status != 0 {
            // The answer to a requestSize the server did not follow. Size and screens mean nothing in it.
            if status == 1 {
                // "Prohibited": the server is set up not to do this, and asking again will not change it.
                resizeRefused = true
                lock.withLock { _canResize = false }
            }

            let why: String
            switch status {
            case 1: why = "it is not allowed to"
            case 2: why = "it is out of resources"
            case 3: why = "it does not accept the layout"
            default: why = "status \(status)"
            }
            write(log: "VNC: \(target) did not change the size of its desktop (\(why)).")
            return
        }

        let refusedBefore = resizeRefused
        lock.withLock {
            if count > 0 {
                screenId = id
                screenFlags = flags
            }
            _canResize = !refusedBefore
        }
        try resize(width, height)
    }

    private func readCursor(_ reader: VncReader, _ hotX: Int, _ hotY: Int, _ width: Int, _ height: Int) throws {
        if width > CursorDecoder.maxSize || height > CursorDecoder.maxSize {
            // Not a pointer anybody could show; it has to leave the line all the same.
            try CursorDecoder.skip(reader, width, height)
            if !cursorTooLarge {
                cursorTooLarge = true
                write(log: "VNC: \(target) sent a pointer of \(width) x \(height) pixels, which is not shown.")
            }
            return
        }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        if try CursorDecoder.decode(reader, width, height, &rgba) {
            handler.cursor(hotX: min(hotX, width - 1), hotY: min(hotY, height - 1), width: width, height: height, rgba: rgba)
        } else {
            // No pixel of it can be seen: that is how a server hides the pointer.
            handler.cursor(hotX: 0, hotY: 0, width: 0, height: 0, rgba: [])
        }
    }

    // ServerFence: a mark in the stream. The server sends one with "request" set to learn when MatGate has got this far – TigerVNC measures the
    // line that way and slows down to a crawl without an answer. The answer is the same mark back; it is queued behind everything this loop has
    // answered so far, which is all the ordering the flags can ask of a client.
    private func readFence(_ reader: VncReader) throws {
        try reader.skip(3)
        let flags = try reader.readUInt32()
        let length = Int(try reader.readByte())
        if length > 64 {
            throw VncError("The VNC server sent a message that is longer than the protocol allows (fence).")
        }

        let payload = Array(try reader.take(length))
        if flags & Self.fenceRequest == 0 { return }

        var answer: [UInt8] = [248, 0, 0, 0]
        answer.append(contentsOf: VncSecurity.bigEndian32(flags & (Self.fenceBlockBefore | Self.fenceBlockAfter)))
        answer.append(UInt8(length))
        answer.append(contentsOf: payload)
        enqueue(answer)
    }

    // ServerCutText: text was copied on the remote desktop. In the protocol's own form the text follows, in Latin-1. A negative length is the
    // Extended Clipboard instead (see VncClipboard).
    private func readCutText(_ reader: VncReader) throws {
        try reader.skip(3)
        let length = try reader.readInt32()
        if length >= 0 {
            if Int(length) > VncClipboard.maxTextBytes {
                try reader.skip(Int64(length))
                write(log: "VNC: \(target) sent a clipboard text of \(length) bytes, which is too long to be taken.")
                return
            }

            handler.clipboardText(VncClipboard.plainText(try reader.readExactly(Int(length))))
            return
        }

        var size = -Int64(length)
        if size < 4 {
            throw VncError("The VNC server sent a clipboard message that is too short to be one.")
        }

        let flags = try reader.readUInt32()
        size -= 4
        if flags & VncClipboard.caps != 0 {
            // What the server can do; a number follows for every format it names, which MatGate has no use for.
            try reader.skip(size)
            lock.withLock { clipboardCaps = flags }
            enqueue(VncClipboard.capsMessage())
        } else if flags & VncClipboard.provide != 0 {
            // Compressed, so a little more than the text itself may arrive.
            if size > Int64(VncClipboard.maxTextBytes + 65536) {
                try reader.skip(size)
                write(log: "VNC: \(target) sent a clipboard text of \(size) bytes, which is too long to be taken.")
                return
            }

            let packed = try reader.readExactly(Int(size))
            if let text = VncClipboard.providedText(flags: flags, packed: packed) {
                handler.clipboardText(text)
            }
        } else {
            try reader.skip(size)
            if flags & VncClipboard.notify != 0 {
                // Something new is on the server's clipboard; if it is text, MatGate wants it.
                if flags & VncClipboard.text != 0 {
                    enqueue(VncClipboard.actionMessage(VncClipboard.request | VncClipboard.text))
                }
            } else if flags & VncClipboard.request != 0 {
                // Somebody pastes on the remote desktop: now the text MatGate announced is wanted.
                if flags & VncClipboard.text != 0, let text = lock.withLock({ clipboardText }), let message = VncClipboard.provideMessage(text) {
                    enqueue(message)
                }
            } else if flags & VncClipboard.peek != 0 {
                let have = lock.withLock { clipboardText != nil }
                enqueue(VncClipboard.actionMessage(VncClipboard.notify | (have ? VncClipboard.text : 0)))
            }
        }
    }
}

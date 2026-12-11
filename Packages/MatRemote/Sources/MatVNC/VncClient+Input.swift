import Foundation

// Matgate Mat.Remote/Vnc/VncClient.Input.cs: what MatGate sends once it is signed in. All of it goes through the queue: any thread may call
// these, as often as it likes, and the messages leave in the order of the calls.
extension VncClient {
    // The order in which a server should pick an encoding when nothing else is asked for: Tight packs best for the processor time it takes, ZRLE
    // is what servers without Tight have, the rest is for the very old.
    static let defaultEncodings: [VncEncoding] = [.tight, .zrle, .copyRect, .hextile, .rre, .raw]

    // How hard the server should compress, 0 to 9. A low level: the server is usually on the same network, and its processor time is worth more
    // than the line's.
    static let compressionLevel: Int32 = 2

    /// The pointer is at (x, y) with these buttons down: bit 0 left, 1 middle, 2 right, 3 and 4 the wheel up and down, 5 and 6 the wheel left and
    /// right.
    public func pointer(x: Int, y: Int, buttonMask: Int) {
        let (width, height) = lock.withLock { (_width, _height) }
        let sent = send.enqueuePointer(buttons: UInt8(truncatingIfNeeded: buttonMask),
                                       x: UInt16(clamping: min(max(x, 0), max(0, width - 1))),
                                       y: UInt16(clamping: min(max(y, 0), max(0, height - 1))))
        if !sent { notSent() }
    }

    /// A key went down or up; keysym is the key's X11 name (VNC knows no scan codes).
    public func key(_ keysym: UInt32, down: Bool) {
        var message: [UInt8] = [4, down ? 1 : 0, 0, 0]
        message.append(contentsOf: VncSecurity.bigEndian32(keysym))
        enqueue(message)
    }

    /// The viewer copied text: it becomes the clipboard of the remote desktop. Line breaks may be of any kind.
    public func setClipboardText(_ text: String) {
        let caps: UInt32 = lock.withLock {
            clipboardText = text
            return clipboardCaps
        }
        let message: [UInt8]?
        if caps & VncClipboard.text != 0 && caps & VncClipboard.notify != 0 {
            // The server takes the text when somebody pastes it (it asks, see readCutText).
            message = VncClipboard.actionMessage(VncClipboard.notify | VncClipboard.text)
        } else if caps & VncClipboard.text != 0 && caps & VncClipboard.provide != 0 {
            message = VncClipboard.provideMessage(text)
        } else {
            // A server without the extension: Latin-1 is all it takes.
            message = VncClipboard.plainMessage(text)
        }

        guard let message else {
            write(log: "VNC: a clipboard text of \(text.count) characters is too long to be sent to \(target).")
            return
        }
        enqueue(message)
    }

    /// Asks the server to make its desktop this size. Nothing happens unless canResize; whether the server follows shows in `resized`.
    public func requestSize(width: Int, height: Int) {
        let (allowed, id, flags) = lock.withLock { (_canResize, screenId, screenFlags) }
        if !allowed { return }

        // SetDesktopSize with one screen that fills the desktop, under the id and with the flags the server named for its own – TigerVNC refuses a
        // layout whose screen it does not recognise or whose position is not a real one.
        let wantedWidth = UInt16(min(max(width, 1), VncFramebuffer.maxSize))
        let wantedHeight = UInt16(min(max(height, 1), VncFramebuffer.maxSize))
        var message: [UInt8] = [251, 0]
        message.append(contentsOf: [UInt8(wantedWidth >> 8), UInt8(wantedWidth & 0xFF), UInt8(wantedHeight >> 8), UInt8(wantedHeight & 0xFF)])
        message.append(contentsOf: [1, 0])

        // The screen: its id, its place (the top left corner), its size, its flags.
        message.append(contentsOf: VncSecurity.bigEndian32(id))
        message.append(contentsOf: [0, 0, 0, 0])
        message.append(contentsOf: [UInt8(wantedWidth >> 8), UInt8(wantedWidth & 0xFF), UInt8(wantedHeight >> 8), UInt8(wantedHeight & 0xFF)])
        message.append(contentsOf: VncSecurity.bigEndian32(flags))
        enqueue(message)
    }

    /// Asks for the whole picture once more.
    public func requestRefresh() {
        requestUpdate(incremental: false)
    }

    func enqueue(_ message: [UInt8]) {
        if !send.enqueue(message) { notSent() }
    }

    // A message that was not taken is nothing to speak of before the connection stands or after it is gone. A full queue is: the server has
    // stopped reading.
    private func notSent() {
        if send.hasOverflowed && lock.withLock({ failure == nil }) {
            fail("The VNC server at \(target) has stopped taking input.")
        }
    }

    // SetPixelFormat: 32 bits a pixel with blue in the lowest byte – blue, green, red, filler in memory, which is what the framebuffer holds.
    func sendPixelFormat() {
        enqueue([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
    }

    // SetEncodings: how the server may pack pictures, most wanted first, and what else MatGate understands. No quality level is named – a server
    // only uses JPEG for a client that names one.
    func sendEncodings() {
        var encodings: [Int32] = []
        for encoding in options.encodings ?? Self.defaultEncodings where !encodings.contains(encoding.rawValue) {
            encodings.append(encoding.rawValue)
        }

        encodings.append(Self.encodingCompressionLevel + Self.compressionLevel)
        encodings.append(Self.encodingCursor)
        encodings.append(Self.encodingDesktopSize)
        encodings.append(Self.encodingExtendedDesktopSize)
        encodings.append(Self.encodingLastRect)
        encodings.append(Self.encodingContinuousUpdates)
        encodings.append(Self.encodingFence)
        encodings.append(Self.encodingExtendedClipboard)

        var message: [UInt8] = [2, 0, UInt8(encodings.count >> 8), UInt8(encodings.count & 0xFF)]
        for encoding in encodings {
            message.append(contentsOf: VncSecurity.bigEndian32(UInt32(bitPattern: encoding)))
        }
        enqueue(message)
    }

    // FramebufferUpdateRequest for the whole desktop: what has changed since the last update, or everything.
    func requestUpdate(incremental: Bool) {
        let (width, height) = lock.withLock { (_width, _height) }
        enqueue([3, incremental ? 1 : 0, 0, 0, 0, 0, UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF), UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF)])
    }

    // EnableContinuousUpdates for the whole desktop: the server sends what changes without being asked.
    func sendContinuousUpdates() {
        let (width, height) = lock.withLock { (_width, _height) }
        enqueue([150, 1, 0, 0, 0, 0, UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF), UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF)])
    }
}

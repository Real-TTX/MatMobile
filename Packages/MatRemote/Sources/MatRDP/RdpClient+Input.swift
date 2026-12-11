import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpClient.Input.cs.
//
// Mouse and keyboard, to the server. Each call is one small message in the queue; nothing here waits.
extension RdpClient {
    static let eventScancode = 0
    static let eventMouse = 1
    static let eventMouseExtra = 2
    static let eventSync = 3
    static let eventUnicode = 4

    public func mouseMove(x: Int, y: Int) {
        let (px, py): (Int, Int) = lock.withLock {
            _pointerX = min(max(x, 0), max(_width - 1, 0))
            _pointerY = min(max(y, 0), max(_height - 1, 0))
            return (_pointerX, _pointerY)
        }
        input(Self.eventMouse, 0, 0x0800, px, py)
    }

    /// Buttons as browsers number them: 0 left, 1 middle, 2 right, 3 back, 4 forward.
    public func mouseButton(_ button: Int, down: Bool) {
        let pressed = down ? 0x8000 : 0
        let (x, y) = lock.withLock { (_pointerX, _pointerY) }
        if button == 3 || button == 4 {
            input(Self.eventMouseExtra, 0, (button == 3 ? 0x0001 : 0x0002) | pressed, x, y)
            return
        }

        let flag: Int
        switch button {
        case 0: flag = 0x1000
        case 1: flag = 0x4000
        default: flag = 0x2000
        }
        input(Self.eventMouse, 0, flag | pressed, x, y)
    }

    /// A turn of the wheel in the units Windows uses (120 a notch); more than one message can carry is split.
    public func mouseWheel(_ delta: Int, horizontal: Bool) {
        let axis = horizontal ? 0x0400 : 0x0200
        let (x, y) = lock.withLock { (_pointerX, _pointerY) }
        var delta = delta
        var i = 0
        while delta != 0 && i < 20 {
            let step = min(max(delta, -255), 255)
            let flags = step < 0 ? axis | 0x0100 | ((0x100 + step) & 0xFF) : axis | (step & 0xFF)
            input(Self.eventMouse, 0, flags, x, y)
            delta -= step
            i += 1
        }
    }

    /// A key by its scancode (set 1), as the keyboard itself would report it.
    public func key(_ scancode: Int, extended: Bool, down: Bool) {
        input(Self.eventScancode, (down ? 0 : 0x01) | (extended ? 0x02 : 0), scancode & 0xFF, 0, 0)
    }

    /// A character (a UTF-16 unit) that no key of the server's layout has to exist for: pressed and released.
    public func unicode(_ unit: UInt16) {
        input(Self.eventUnicode, 0, Int(unit), 0, 0)
        input(Self.eventUnicode, 0x01, Int(unit), 0, 0)
    }

    /// Tells the server how the lock keys stand, so its idea of Caps Lock and Num Lock matches the viewer's.
    public func syncLocks(scrollLock: Bool, numLock: Bool, capsLock: Bool) {
        input(Self.eventSync, (scrollLock ? 1 : 0) | (numLock ? 2 : 0) | (capsLock ? 4 : 0), 0, 0, 0)
    }

    private func input(_ code: Int, _ flags: Int, _ a: Int, _ x: Int, _ y: Int) {
        let (active, fastPath) = lock.withLock { (_active, _serverFastPathInput) }
        if !active {
            return
        }

        if fastPath {
            // Fast-path: one byte with the number of events, the length, then the event.
            let size: Int
            switch code {
            case Self.eventScancode: size = 2
            case Self.eventSync: size = 1
            case Self.eventUnicode: size = 3
            default: size = 7
            }
            let message = WireWriter(capacity: 2 + size)
            message.u8(1 << 2).u8(2 + size).u8((code << 5) | flags)
            switch code {
            case Self.eventScancode:
                message.u8(a)
            case Self.eventUnicode:
                message.u16(a)
            case Self.eventMouse, Self.eventMouseExtra:
                message.u16(a).u16(x).u16(y)
            default:
                break
            }

            send(message.bytes)
            return
        }

        // The classic form, for a server that does not take fast-path input: a time stamp, the kind, six bytes.
        let input = WireWriter(capacity: 16)
        input.u16(1).u16(0).u32(0)
        switch code {
        case Self.eventScancode:
            input.u16(0x0004).u16((flags & 0x01 != 0 ? 0x8000 : 0) | (flags & 0x02 != 0 ? 0x0100 : 0)).u16(a).u16(0)
        case Self.eventUnicode:
            input.u16(0x0005).u16(flags & 0x01 != 0 ? 0x8000 : 0).u16(a).u16(0)
        case Self.eventSync:
            input.u16(0x0000).u16(0).u32(UInt32(flags))
        default:
            input.u16(code == Self.eventMouse ? 0x8001 : 0x8002).u16(a).u16(x).u16(y)
        }

        sendData(0x1C, input.bytes)
    }
}

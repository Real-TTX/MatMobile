import Foundation

// Matgate Mat.Remote/Rdp/Channels/ChannelSupport.cs: the reader, the writer, the outbox and the guard every channel uses. The types carry a
// "Channel" prefix in Swift (ByteReader → ChannelByteReader and so on): in C# they are internal to the Channels namespace, here they share the
// MatRDP module with the rest of the RDP port.

/// A mistake of the caller, not of the server: a name that cannot be sent, a stream id in use, a negative size (C#: ArgumentException,
/// ArgumentOutOfRangeException).
public struct ChannelArgumentError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

// Reads little-endian fields out of a message of the server. Nothing here trusts a length: every read says
// whether the bytes were there, and counts are taken as Int64 so a 32-bit length from the wire cannot wrap.
struct ChannelByteReader {
    private let data: [UInt8]
    private var position: Int
    private let end: Int

    init(_ data: [UInt8]) {
        self.data = data
        position = 0
        end = data.count
    }

    init(_ data: ArraySlice<UInt8>) {
        self.init(Array(data))
    }

    var remaining: Int { end - position }

    /// What is left, as a copy.
    var rest: [UInt8] { Array(data[position..<end]) }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { position += 1 }
        return data[position]
    }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { position += 2 }
        return UInt16(data[position]) | UInt16(data[position + 1]) << 8
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { position += 4 }
        return UInt32(data[position]) | UInt32(data[position + 1]) << 8 | UInt32(data[position + 2]) << 16 | UInt32(data[position + 3]) << 24
    }

    mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        let low = UInt64(u32()!)
        return low | UInt64(u32()!) << 32
    }

    mutating func bytes<T: BinaryInteger>(_ count: T) -> [UInt8]? {
        // Int(exactly:): a count of any width from the wire is compared, never converted with a trap (Int64(UInt64.max) traps).
        guard let length = Int(exactly: count), length >= 0, length <= remaining else { return nil }
        defer { position += length }
        return Array(data[position..<position + length])
    }

    mutating func skip<T: BinaryInteger>(_ count: T) -> Bool {
        guard let length = Int(exactly: count), length >= 0, length <= remaining else { return false }
        position += length
        return true
    }
}

// Writes a message whose length is known before the first byte.
final class ChannelByteWriter {
    private var buffer: [UInt8]
    private var position = 0

    init(_ length: Int) {
        buffer = [UInt8](repeating: 0, count: length)
    }

    @discardableResult func u8(_ value: UInt8) -> ChannelByteWriter {
        buffer[position] = value
        position += 1
        return self
    }

    @discardableResult func u16(_ value: UInt16) -> ChannelByteWriter {
        buffer[position] = UInt8(value & 0xFF)
        buffer[position + 1] = UInt8(value >> 8)
        position += 2
        return self
    }

    @discardableResult func u32(_ value: UInt32) -> ChannelByteWriter {
        for i in 0..<4 { buffer[position + i] = UInt8((value >> (8 * UInt32(i))) & 0xFF) }
        position += 4
        return self
    }

    @discardableResult func u64(_ value: UInt64) -> ChannelByteWriter {
        u32(UInt32(truncatingIfNeeded: value)).u32(UInt32(truncatingIfNeeded: value >> 32))
    }

    @discardableResult func bytes<C: Collection>(_ value: C) -> ChannelByteWriter where C.Element == UInt8 {
        // One copy, not a loop over the bytes: file contents of up to 64 MB go through here.
        let count = value.count
        buffer.replaceSubrange(position..<position + count, with: value)
        position += count
        return self
    }

    // Left as it is: a new array is all zeros already.
    @discardableResult func zeros(_ count: Int) -> ChannelByteWriter {
        position += count
        return self
    }

    func toArray() -> [UInt8] { buffer }
}

/// A lock that runs a closure while it is held.
final class ChannelLock {
    private let lock = NSLock()

    func callAsFunction<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

// What a channel wants on the wire, in the order its state machine decided on. A channel queues its messages
// while it holds its lock and hands them to the core after it let go: a Send that blocks or calls back in can
// then neither stall the channel nor let two messages that depend on each other overtake one another.
final class ChannelOutbox {
    private let lock = NSLock()
    private var queue: [[UInt8]] = []
    private var head = 0
    private var sending = false

    func add(_ message: [UInt8]) {
        lock.lock()
        queue.append(message)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        queue.removeAll()
        head = 0
        lock.unlock()
    }

    private func dequeue() -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        guard head < queue.count else { return nil }
        let message = queue[head]
        head += 1
        if head == queue.count {
            queue.removeAll(keepingCapacity: true)
            head = 0
        }
        return message
    }

    func flush(_ send: (([UInt8]) throws -> Void)?, log: ((String) -> Void)?, channel: String) {
        while true {
            // Whoever is sending right now takes these along - also when it is this very thread, further up
            // the stack inside Send: the queue keeps the order either way.
            lock.lock()
            if head >= queue.count || sending {
                lock.unlock()
                return
            }
            sending = true
            lock.unlock()

            while let message = dequeue() {
                guard let send else {
                    ChannelGuard.log(log, channel + ": a message is dropped, the channel has no way to send yet")
                    continue
                }
                do {
                    try send(message)
                } catch {
                    // The connection is going down; the core notices that by itself.
                    ChannelGuard.log(log, channel + ": sending failed: " + ChannelGuard.describe(error))
                }
            }

            lock.lock()
            sending = false
            lock.unlock()
        }
    }
}

// Calls into code a channel does not own - the log, the application's event handlers, a dynamic channel's
// handler. Whatever goes wrong there is reported and stays there: it must not end the session's read loop,
// and it must not leave a channel half way through a state change. (A Swift closure can only fail by throwing,
// so the handlers' types are `throws`; the log cannot fail at all.)
enum ChannelGuard {
    static func log(_ log: ((String) -> Void)?, _ message: String) {
        log?(message)
    }

    static func run(_ action: () throws -> Void, log: ((String) -> Void)?, what: String) {
        do {
            try action()
        } catch {
            self.log(log, what + " failed: " + describe(error))
        }
    }

    static func raise(_ handler: (() throws -> Void)?, log: ((String) -> Void)?, what: String) {
        guard let handler else { return }
        run(handler, log: log, what: what)
    }

    static func raise<T>(_ handler: ((T) throws -> Void)?, _ argument: T, log: ((String) -> Void)?, what: String) {
        guard let handler else { return }
        run({ try handler(argument) }, log: log, what: what)
    }

    static func raise<T1, T2>(_ handler: ((T1, T2) throws -> Void)?, _ first: T1, _ second: T2, log: ((String) -> Void)?, what: String) {
        guard let handler else { return }
        run({ try handler(first, second) }, log: log, what: what)
    }

    static func raise<T1, T2, T3>(
        _ handler: ((T1, T2, T3) throws -> Void)?, _ first: T1, _ second: T2, _ third: T3, log: ((String) -> Void)?, what: String
    ) {
        guard let handler else { return }
        run({ try handler(first, second, third) }, log: log, what: what)
    }

    /// The error as a sentence (C#: exception.Message).
    static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let text = localized.errorDescription { return text }
        return String(describing: error)
    }
}

// UTF-16LE helpers shared by the channels (C#: Encoding.Unicode / Encoding.Latin1).
enum ChannelText {
    static func utf16LE<C: Collection>(_ units: C) -> [UInt8] where C.Element == UInt16 {
        var out: [UInt8] = []
        out.reserveCapacity(units.count * 2)
        for unit in units {
            out.append(UInt8(unit & 0xFF))
            out.append(UInt8(unit >> 8))
        }
        return out
    }

    /// UTF-16LE bytes to a string (an odd byte at the end is left out). Half a surrogate pair comes out as U+FFFD.
    static func string<C: Collection>(utf16LE bytes: C) -> String where C.Element == UInt8 {
        let data = Array(bytes)
        var units: [UInt16] = []
        units.reserveCapacity(data.count / 2)
        var index = 0
        while index + 1 < data.count {
            units.append(UInt16(data[index]) | UInt16(data[index + 1]) << 8)
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Latin-1: every byte is the character of the same number.
    static func string<C: Collection>(latin1 bytes: C) -> String where C.Element == UInt8 {
        var text = ""
        text.unicodeScalars.reserveCapacity(bytes.count)
        for byte in bytes { text.unicodeScalars.append(Unicode.Scalar(byte)) }
        return text
    }

    /// Compares as .NET's StringComparison.OrdinalIgnoreCase does for the ASCII names this is used for.
    static func equalsIgnoringCase(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf16), b = Array(right.utf16)
        guard a.count == b.count else { return false }
        for i in 0..<a.count where fold(a[i]) != fold(b[i]) { return false }
        return true
    }

    private static func fold(_ unit: UInt16) -> UInt16 {
        unit >= 0x61 && unit <= 0x7A ? unit - 0x20 : unit
    }
}

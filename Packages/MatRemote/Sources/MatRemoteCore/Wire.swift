import Foundation

// Matgate Mat.Remote/Rdp/RdpWire.cs: reading and writing the protocols' messages. Every read checks what is left, so a length the server made up
// ends in a clean ProtocolError, never in a crash somewhere inside.

/// The other side sent something that does not hold what the protocol says. Never shown as it is: a session turns it into a ScreenError.
public struct ProtocolError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Reads little- and big-endian values from bytes. A value type: copy it to look ahead.
public struct WireReader: Sendable {
    public let data: [UInt8]
    public private(set) var position: Int
    public let end: Int
    /// What is said when a message ends early ("A message from the RDP server ended early.").
    public var endedEarly: String

    public init(_ data: [UInt8], from start: Int = 0, count: Int? = nil, endedEarly: String = "A message ended early.") {
        self.data = data
        position = start
        end = count.map { start + $0 } ?? data.count
        self.endedEarly = endedEarly
        precondition(start >= 0 && end <= data.count && start <= end, "WireReader out of range")
    }

    public init<C: Collection>(bytes: C, endedEarly: String = "A message ended early.") where C.Element == UInt8 {
        self.init(Array(bytes), endedEarly: endedEarly)
    }

    public var remaining: Int { end - position }

    @inline(__always) func need(_ count: Int) throws {
        if count < 0 || count > end - position { throw ProtocolError(endedEarly) }
    }

    public mutating func u8() throws -> UInt8 {
        try need(1)
        defer { position += 1 }
        return data[position]
    }

    public mutating func u16() throws -> UInt16 {
        try need(2)
        defer { position += 2 }
        return UInt16(data[position]) | UInt16(data[position + 1]) << 8
    }

    public mutating func u16be() throws -> UInt16 {
        try need(2)
        defer { position += 2 }
        return UInt16(data[position]) << 8 | UInt16(data[position + 1])
    }

    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }

    public mutating func u32() throws -> UInt32 {
        try need(4)
        defer { position += 4 }
        return UInt32(data[position]) | UInt32(data[position + 1]) << 8 | UInt32(data[position + 2]) << 16 | UInt32(data[position + 3]) << 24
    }

    public mutating func u32be() throws -> UInt32 {
        try need(4)
        defer { position += 4 }
        return UInt32(data[position]) << 24 | UInt32(data[position + 1]) << 16 | UInt32(data[position + 2]) << 8 | UInt32(data[position + 3])
    }

    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }

    public mutating func u64() throws -> UInt64 {
        let low = UInt64(try u32())
        return low | UInt64(try u32()) << 32
    }

    public mutating func bytes(_ count: Int) throws -> [UInt8] {
        try need(count)
        defer { position += count }
        return Array(data[position..<position + count])
    }

    /// A reader over the next `count` bytes (no copy of the bytes); this one moves past them.
    public mutating func sub(_ count: Int) throws -> WireReader {
        try need(count)
        defer { position += count }
        return WireReader(data, from: position, count: count, endedEarly: endedEarly)
    }

    public mutating func skip(_ count: Int) throws {
        try need(count)
        position += count
    }

    public mutating func rest() -> [UInt8] {
        defer { position = end }
        return Array(data[position..<end])
    }

    /// BER length (MCS connect response): one byte, or 0x81/0x82 and then one or two bytes.
    public mutating func berLength() throws -> Int {
        let first = try u8()
        if first & 0x80 == 0 { return Int(first) }
        switch first & 0x7F {
        case 1: return Int(try u8())
        case 2: return Int(try u16be())
        default: throw ProtocolError("A length in the answer is not one MatGate can read.")
        }
    }

    /// PER length (conference data, MCS data units): one byte, or two with the top bit set.
    public mutating func perLength() throws -> Int {
        let first = try u8()
        return first & 0x80 == 0 ? Int(first) : Int(first & 0x7F) << 8 | Int(try u8())
    }
}

/// Builds a message. Methods return self so calls chain like the C# WireWriter.
public final class WireWriter {
    public private(set) var buffer: [UInt8]

    public init(capacity: Int = 256) {
        buffer = []
        buffer.reserveCapacity(capacity)
    }

    public var count: Int { buffer.count }

    @discardableResult public func u8<T: BinaryInteger>(_ value: T) -> WireWriter {
        buffer.append(UInt8(truncatingIfNeeded: value))
        return self
    }

    @discardableResult public func u16<T: BinaryInteger>(_ value: T) -> WireWriter {
        let v = UInt16(truncatingIfNeeded: value)
        buffer.append(UInt8(v & 0xFF)); buffer.append(UInt8(v >> 8))
        return self
    }

    @discardableResult public func u16be<T: BinaryInteger>(_ value: T) -> WireWriter {
        let v = UInt16(truncatingIfNeeded: value)
        buffer.append(UInt8(v >> 8)); buffer.append(UInt8(v & 0xFF))
        return self
    }

    @discardableResult public func u32<T: BinaryInteger>(_ value: T) -> WireWriter {
        let v = UInt32(truncatingIfNeeded: value)
        buffer.append(UInt8(v & 0xFF)); buffer.append(UInt8((v >> 8) & 0xFF))
        buffer.append(UInt8((v >> 16) & 0xFF)); buffer.append(UInt8(v >> 24))
        return self
    }

    @discardableResult public func u32be<T: BinaryInteger>(_ value: T) -> WireWriter {
        let v = UInt32(truncatingIfNeeded: value)
        buffer.append(UInt8(v >> 24)); buffer.append(UInt8((v >> 16) & 0xFF))
        buffer.append(UInt8((v >> 8) & 0xFF)); buffer.append(UInt8(v & 0xFF))
        return self
    }

    @discardableResult public func i32(_ value: Int32) -> WireWriter { u32(UInt32(bitPattern: value)) }

    @discardableResult public func u64(_ value: UInt64) -> WireWriter {
        u32(UInt32(truncatingIfNeeded: value)).u32(UInt32(truncatingIfNeeded: value >> 32))
    }

    @discardableResult public func bytes<C: Sequence>(_ bytes: C) -> WireWriter where C.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        return self
    }

    @discardableResult public func zero(_ count: Int) -> WireWriter {
        buffer.append(contentsOf: repeatElement(0, count: max(0, count)))
        return self
    }

    /// UTF-16LE, as nearly every string in RDP; `terminate` adds the two zero bytes.
    @discardableResult public func utf16(_ text: String, terminate: Bool) -> WireWriter {
        for unit in text.utf16 { u16(unit) }
        return terminate ? zero(2) : self
    }

    /// A fixed field of `size` bytes holding a string and, always, its terminator: longer text is cut.
    @discardableResult public func utf16Field(_ text: String, size: Int) -> WireWriter {
        let units = Array(text.utf16.prefix(max(0, size / 2 - 1)))
        let start = buffer.count
        for unit in units { u16(unit) }
        return zero(size - (buffer.count - start))
    }

    public func setU16(at index: Int, _ value: Int) {
        let v = UInt16(truncatingIfNeeded: value)
        buffer[index] = UInt8(v & 0xFF); buffer[index + 1] = UInt8(v >> 8)
    }

    public func setU16be(at index: Int, _ value: Int) {
        let v = UInt16(truncatingIfNeeded: value)
        buffer[index] = UInt8(v >> 8); buffer[index + 1] = UInt8(v & 0xFF)
    }

    public func setU32(at index: Int, _ value: UInt32) {
        for i in 0..<4 { buffer[index + i] = UInt8((value >> (8 * UInt32(i))) & 0xFF) }
    }

    public var bytes: [UInt8] { buffer }
}

public extension String {
    /// UTF-16LE bytes, without terminator.
    var utf16LE: [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(utf16.count * 2)
        for unit in utf16 { out.append(UInt8(unit & 0xFF)); out.append(UInt8(unit >> 8)) }
        return out
    }

    /// Reads UTF-16LE bytes; stops at the first NUL when `stopAtNul`.
    init(utf16LE bytes: [UInt8], stopAtNul: Bool = true) {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = 0
        while index + 1 < bytes.count {
            let unit = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
            if stopAtNul && unit == 0 { break }
            units.append(unit)
            index += 2
        }
        self = String(decoding: units, as: UTF16.self)
    }
}

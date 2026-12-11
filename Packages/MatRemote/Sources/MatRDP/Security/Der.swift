// What TsRequest.cs takes from .NET's System.Formats.Asn1 (AsnReader with AsnEncodingRules.BER, AsnWriter with DER), written by hand for the
// few types CredSSP uses: SEQUENCE, explicitly tagged fields, INTEGER and OCTET STRING. The reader follows the runtime's BER rules where they
// matter for a hostile server: every length is checked against the data, long-form lengths (also with leading zeros) are accepted, an
// indefinite length only for a constructed encoding and closed by end-of-contents, an OCTET STRING may come in constructed segments, an
// INTEGER must be in its shortest form, and a tag number from 31 on must be in its shortest multi-byte form.

/// The bytes are not the ASN.1 they should be (System.Formats.Asn1's AsnContentException).
struct DerError: Error, Sendable, Equatable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// A tag: its class, its number and whether the encoding is constructed.
struct DerTag: Equatable, Sendable {
    enum TagClass: UInt8, Sendable {
        case universal = 0
        case application = 1
        case contextSpecific = 2
        case `private` = 3
    }

    let tagClass: TagClass
    let number: Int
    let isConstructed: Bool

    init(_ tagClass: TagClass, _ number: Int, constructed: Bool) {
        self.tagClass = tagClass
        self.number = number
        isConstructed = constructed
    }

    static let integer = DerTag(.universal, 2, constructed: false)
    static let octetString = DerTag(.universal, 4, constructed: false)
    static let sequence = DerTag(.universal, 16, constructed: true)

    /// An explicitly tagged field: a constructed context-specific wrapper around the value itself.
    static func context(_ number: Int) -> DerTag {
        DerTag(.contextSpecific, number, constructed: true)
    }

    /// The same tag, ignoring whether it is constructed (as AsnReader compares an expected tag).
    func hasSameClassAndValue(_ other: DerTag) -> Bool {
        tagClass == other.tagClass && number == other.number
    }
}

/// Reads BER (System.Formats.Asn1's AsnReader with AsnEncodingRules.BER) over a part of a byte array.
struct DerReader {
    // Nested indefinite lengths are followed this deep at most; nothing CredSSP sends comes near.
    private static let maxDepth = 64

    private let data: [UInt8]
    private var position: Int
    private let end: Int

    init(_ data: [UInt8]) {
        self.init(data, from: 0, to: data.count)
    }

    private init(_ data: [UInt8], from start: Int, to end: Int) {
        self.data = data
        position = start
        self.end = end
    }

    var hasData: Bool { position < end }

    func throwIfNotEmpty() throws {
        if hasData {
            throw DerError("The encoded value has bytes behind its end.")
        }
    }

    func peekTag() throws -> DerTag {
        try readTag(at: position).tag
    }

    /// A SEQUENCE, or a constructed value with another tag: a reader over its contents.
    mutating func readSequence(_ expected: DerTag = .sequence) throws -> DerReader {
        let element = try readElement(at: position, depth: 0)
        if !element.tag.hasSameClassAndValue(expected) {
            throw DerError("The tag is not the one expected.")
        }

        if !element.tag.isConstructed {
            throw DerError("A sequence must be constructed.")
        }

        position += element.total
        return DerReader(data, from: element.contentStart, to: element.contentStart + element.contentLength)
    }

    mutating func readOctetString(_ expected: DerTag = .octetString) throws -> [UInt8] {
        let element = try readElement(at: position, depth: 0)
        if !element.tag.hasSameClassAndValue(expected) {
            throw DerError("The tag is not the one expected.")
        }

        let value = try octets(element, depth: 0)
        position += element.total
        return value
    }

    /// TryReadInt32: nil when the number does not fit (the reader stays where it was).
    mutating func tryReadInt32() throws -> Int32? {
        guard let value = try readIntegerBytes(maxBytes: 4) else { return nil }
        return Int32(truncatingIfNeeded: value)
    }

    /// TryReadInt64: nil when the number does not fit (the reader stays where it was).
    mutating func tryReadInt64() throws -> Int64? {
        try readIntegerBytes(maxBytes: 8)
    }

    private mutating func readIntegerBytes(maxBytes: Int) throws -> Int64? {
        let element = try readElement(at: position, depth: 0)
        if !element.tag.hasSameClassAndValue(.integer) {
            throw DerError("The tag is not the one expected.")
        }

        if element.tag.isConstructed {
            throw DerError("An INTEGER must be primitive.")
        }

        let start = element.contentStart
        let length = element.contentLength
        if length == 0 {
            throw DerError("An INTEGER has at least one byte.")
        }

        // The shortest form, in BER too: the first nine bits are never all zeros or all ones.
        if length > 1 {
            let first = data[start]
            let second = data[start + 1]
            if (first == 0x00 && second & 0x80 == 0) || (first == 0xFF && second & 0x80 != 0) {
                throw DerError("An INTEGER is not in its shortest form.")
            }
        }

        if length > maxBytes {
            return nil
        }

        var value: Int64 = data[start] & 0x80 != 0 ? -1 : 0
        for i in 0..<length {
            value = (value << 8) | Int64(data[start + i])
        }

        position += element.total
        return value
    }

    // An element: its tag, where its contents start, how long they are, how many bytes the whole encoding takes.
    private struct Element {
        let tag: DerTag
        let contentStart: Int
        let contentLength: Int
        let total: Int
    }

    private func readTag(at offset: Int) throws -> (tag: DerTag, length: Int) {
        guard offset < end else { throw DerError("The encoded value ends early.") }
        let first = data[offset]
        let tagClass = DerTag.TagClass(rawValue: first >> 6)!
        let constructed = first & 0x20 != 0
        var number = Int(first & 0x1F)
        var length = 1
        if number == 0x1F {
            // The multi-byte form: seven bits per byte, the top bit says another follows; no leading zero group.
            number = 0
            while true {
                guard offset + length < end else { throw DerError("The encoded value ends early.") }
                let byte = data[offset + length]
                length += 1
                if number == 0 && byte == 0x80 {
                    throw DerError("A tag number is not in its shortest form.")
                }

                if number > (Int(Int32.max) >> 7) {
                    throw DerError("A tag number is too large.")
                }

                number = number << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 {
                    break
                }
            }

            if number < 0x1F {
                throw DerError("A tag number is not in its shortest form.")
            }
        }

        return (DerTag(tagClass, number, constructed: constructed), length)
    }

    private func readElement(at offset: Int, depth: Int) throws -> Element {
        if depth > Self.maxDepth {
            throw DerError("The encoded value is nested too deeply.")
        }

        let (tag, tagLength) = try readTag(at: offset)
        if tag.tagClass == .universal && tag.number == 0 {
            // End-of-contents belongs only at the end of an indefinite length, where the caller looks for it.
            throw DerError("An end-of-contents marker where a value should be.")
        }

        var position = offset + tagLength
        guard position < end else { throw DerError("The encoded value ends early.") }
        let first = data[position]
        position += 1

        if first < 0x80 {
            return try definite(tag, offset, position, Int(first))
        }

        if first == 0x80 {
            if !tag.isConstructed {
                throw DerError("A primitive value with an indefinite length.")
            }

            // The contents are elements up to the end-of-contents marker: two zero bytes.
            let contentStart = position
            while true {
                if position + 2 <= end && data[position] == 0 && data[position + 1] == 0 {
                    return Element(tag: tag, contentStart: contentStart, contentLength: position - contentStart, total: position + 2 - offset)
                }

                let inner = try readElement(at: position, depth: depth + 1)
                position += inner.total
            }
        }

        if first == 0xFF {
            throw DerError("A length of the reserved form.")
        }

        var lengthBytes = Int(first & 0x7F)
        guard end - position >= lengthBytes else { throw DerError("The encoded value ends early.") }
        // BER allows leading zeros in a long length; what is left has to fit a 32-bit number.
        while lengthBytes > 0 && data[position] == 0 {
            position += 1
            lengthBytes -= 1
        }

        if lengthBytes > 4 {
            throw DerError("A length too large to be true.")
        }

        var length = 0
        for _ in 0..<lengthBytes {
            length = length << 8 | Int(data[position])
            position += 1
        }

        if length > Int(Int32.max) {
            throw DerError("A length too large to be true.")
        }

        return try definite(tag, offset, position, length)
    }

    private func definite(_ tag: DerTag, _ offset: Int, _ contentStart: Int, _ length: Int) throws -> Element {
        if length > end - contentStart {
            throw DerError("The encoded value ends early.")
        }

        return Element(tag: tag, contentStart: contentStart, contentLength: length, total: contentStart + length - offset)
    }

    // The bytes of an OCTET STRING: primitive as they are, constructed (BER) as its segments one after the other.
    private func octets(_ element: Element, depth: Int) throws -> [UInt8] {
        if !element.tag.isConstructed {
            return Array(data[element.contentStart..<(element.contentStart + element.contentLength)])
        }

        if depth > Self.maxDepth {
            throw DerError("The encoded value is nested too deeply.")
        }

        var result: [UInt8] = []
        let segments = DerReader(data, from: element.contentStart, to: element.contentStart + element.contentLength)
        var position = element.contentStart
        while position < segments.end {
            let segment = try segments.readElement(at: position, depth: depth + 1)
            if !segment.tag.hasSameClassAndValue(.octetString) {
                throw DerError("A segment of an OCTET STRING is no OCTET STRING.")
            }

            result.append(contentsOf: try segments.octets(segment, depth: depth + 1))
            position += segment.total
        }

        return result
    }
}

/// Writes DER (System.Formats.Asn1's AsnWriter with AsnEncodingRules.DER): definite lengths in their shortest form, INTEGERs in theirs.
final class DerWriter {
    private var buffer: [UInt8] = []
    private var open: [Int] = []

    /// `capacity`: room for all that will be written, so the buffer never has to move. A move would leave a copy of what it held (a
    /// password) in freed memory that `reset` cannot reach; .NET's AsnWriter wipes its old buffer when it grows.
    init(capacity: Int = 0) {
        buffer.reserveCapacity(capacity)
    }

    /// PushSequence: what is written until `popSequence` is the contents of this constructed value.
    func pushSequence(_ tag: DerTag = .sequence) {
        writeTag(tag)
        open.append(buffer.count)
    }

    func popSequence() {
        let start = open.removeLast()
        let length = buffer.count - start
        buffer.insert(contentsOf: Self.encodeLength(length), at: start)
    }

    /// A constructed value around what `body` writes.
    func sequence(_ tag: DerTag = .sequence, _ body: () -> Void) {
        pushSequence(tag)
        body()
        popSequence()
    }

    func writeInteger(_ value: Int64) {
        var bytes: [UInt8] = (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * (7 - $0))) }
        while bytes.count > 1 && ((bytes[0] == 0x00 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0)) {
            bytes.removeFirst()
        }

        writeTag(.integer)
        buffer.append(contentsOf: Self.encodeLength(bytes.count))
        buffer.append(contentsOf: bytes)
    }

    func writeOctetString(_ value: [UInt8]) {
        writeTag(.octetString)
        buffer.append(contentsOf: Self.encodeLength(value.count))
        buffer.append(contentsOf: value)
    }

    /// A copy of what was written (the buffer stays the writer's own, so `reset` wipes it in place instead of a copy of it).
    func encode() -> [UInt8] {
        precondition(open.isEmpty, "A sequence is still open.")
        return buffer.withUnsafeBufferPointer { Array($0) }
    }

    /// Reset: wipes what was written (it may have held a password) and starts again in the same memory.
    func reset() {
        SecurityPrimitives.zeroMemory(&buffer)
        buffer.removeAll(keepingCapacity: true)
        open.removeAll()
    }

    private func writeTag(_ tag: DerTag) {
        // CredSSP's tags are all below 31: one byte.
        precondition(tag.number < 0x1F, "Only tag numbers below 31 are written.")
        buffer.append(tag.tagClass.rawValue << 6 | (tag.isConstructed ? 0x20 : 0) | UInt8(tag.number))
    }

    private static func encodeLength(_ length: Int) -> [UInt8] {
        if length < 0x80 {
            return [UInt8(length)]
        }

        var bytes: [UInt8] = []
        var rest = length
        while rest > 0 {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }

        return [0x80 | UInt8(bytes.count)] + bytes
    }
}

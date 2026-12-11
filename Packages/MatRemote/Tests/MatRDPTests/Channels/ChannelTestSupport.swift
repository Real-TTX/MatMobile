import Foundation

import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/TestSupport.cs. The helpers carry names of their own (ChannelHex, ChannelWire …) so they do not meet the
// helpers of other test files of MatRDPTests.

/// What a test throws where the C# test throws an exception (InvalidOperationException, IOException).
struct ChannelTestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// Bytes the way the specifications print them.
enum ChannelHex {
    // "07 00 0c 00": whitespace is ignored, a '#' starts a comment that runs to the end of its line.
    static func bytes(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            for token in content.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }) {
                bytes.append(UInt8(token, radix: 16)!)
            }
        }

        return bytes
    }

    // For comparisons: a failing test then shows which bytes differ.
    static func text<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    static func same<A: Collection, Actual: Collection>(
        _ expected: A, _ actual: Actual?, file: StaticString = #filePath, line: UInt = #line
    ) where A.Element == UInt8, Actual.Element == UInt8 {
        XCTAssertEqual(text(expected), actual.map { text($0) } ?? "nil", file: file, line: line)
    }

    static func same<Actual: Collection>(_ expected: String, _ actual: Actual?, file: StaticString = #filePath, line: UInt = #line) where Actual.Element == UInt8 {
        XCTAssertEqual(text(bytes(expected)), actual.map { text($0) } ?? "nil", file: file, line: line)
    }
}

/// A seeded generator for the random rounds (C#: new Random(seed); the numbers differ, the kind of input does not).
struct ChannelRandom {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func nextUInt64() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 ..< upper (C#: Next(upper)).
    mutating func next(_ upper: Int) -> Int { upper <= 0 ? 0 : Int(nextUInt64() % UInt64(upper)) }

    /// lower ..< upper (C#: Next(lower, upper)).
    mutating func next(_ lower: Int, _ upper: Int) -> Int { lower + next(upper - lower) }

    /// 0 ... Int32.max - 1 (C#: Next()).
    mutating func next() -> Int { next(Int(Int32.max)) }

    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8(truncatingIfNeeded: nextUInt64()) } }
}

/// Little-endian bytes and the other small helpers of the tests (C#: ClipServer.U16/U32/U64, Encoding.Unicode, Assert.Single).
enum ChannelBytes {
    static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }

    static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) } }

    static func le64(_ value: UInt64) -> [UInt8] { B.le32(UInt32(truncatingIfNeeded: value)) + B.le32(UInt32(truncatingIfNeeded: value >> 32)) }

    static func read16(_ data: [UInt8], _ at: Int) -> UInt16 { UInt16(data[at]) | UInt16(data[at + 1]) << 8 }

    static func read32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }

    static func read64(_ data: [UInt8], _ at: Int) -> UInt64 { UInt64(B.read32(data, at)) | UInt64(B.read32(data, at + 4)) << 32 }

    /// UTF-16LE bytes of a string (C#: Encoding.Unicode.GetBytes).
    static func unicode(_ text: String) -> [UInt8] { ChannelText.utf16LE(text.utf16) }

    /// UTF-16LE bytes to a string, NULs included (C#: Encoding.Unicode.GetString).
    static func unicodeString<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        let data = Array(bytes)
        var units: [UInt16] = []
        var i = 0
        while i + 1 < data.count {
            units.append(UInt16(data[i]) | UInt16(data[i + 1]) << 8)
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}

// The core as a channel sees it: what the channel sends and what it logs ends up here. Thread-safe, for the tests with many threads.
final class ChannelWire {
    private let lock = NSLock()
    private var sentMessages: [[UInt8]] = []
    private var lines: [String] = []

    init(_ channel: StaticChannel) {
        channel.send = { message in self.add(message) }  // kept by the channel, as the C# closure keeps it
        channel.log = { line in self.addLog(line) }
    }

    init() {}

    func add(_ message: [UInt8]) {
        lock.lock()
        sentMessages.append(message)
        lock.unlock()
    }

    func addLog(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var sent: [[UInt8]] {
        lock.lock()
        defer { lock.unlock() }
        return sentMessages
    }

    var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func clearLog() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
    }

    // Everything sent since the last look.
    func take() -> [[UInt8]] {
        lock.lock()
        defer { lock.unlock() }
        let taken = sentMessages
        sentMessages.removeAll()
        return taken
    }

    // The one message sent since the last look.
    func one(file: StaticString = #filePath, line: UInt = #line) -> [UInt8] {
        let taken = take()
        XCTAssertEqual(
            taken.count, 1, "expected one message, got \(taken.count): \(taken.map { ChannelHex.text($0) }.joined(separator: " | "))",
            file: file, line: line)
        return taken.first ?? []
    }

    func nothing(file: StaticString = #filePath, line: UInt = #line) {
        let taken = take()
        XCTAssertTrue(taken.isEmpty, "expected nothing, got \(taken.map { ChannelHex.text($0) }.joined(separator: " | "))", file: file, line: line)
    }
}

// A clipboard server that says what a test tells it to: it builds the server's messages by hand, so the
// channel is not checked against its own encoder.
enum ClipServer {
    static let monitorReadyType: UInt16 = 1
    static let formatListType: UInt16 = 2
    static let formatListResponseType: UInt16 = 3
    static let dataRequestType: UInt16 = 4
    static let dataResponseType: UInt16 = 5
    static let capabilitiesType: UInt16 = 7
    static let fileRequestType: UInt16 = 8
    static let fileResponseType: UInt16 = 9
    static let lockType: UInt16 = 10
    static let unlockType: UInt16 = 11

    static let ok: UInt16 = 1
    static let fail: UInt16 = 2

    static func message(_ type: UInt16, _ flags: UInt16, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return B.le16(type) + B.le16(flags) + B.le32(UInt32(body.count)) + body
    }

    static func capabilities(_ flags: UInt32) -> [UInt8] {
        message(capabilitiesType, 0, B.le16(1), B.le16(0), B.le16(1), B.le16(12), B.le32(2), B.le32(flags))
    }

    static func monitorReady() -> [UInt8] { message(monitorReadyType, 0) }

    static func longFormatList(_ formats: (UInt32, String?)...) -> [UInt8] {
        message(formatListType, 0, formats.flatMap { B.le32($0.0) + B.unicode($0.1 ?? "") + [0, 0] })
    }

    static func shortFormatList(_ ascii: Bool, _ formats: (UInt32, String?)...) -> [UInt8] {
        message(formatListType, ascii ? 4 : 0, formats.flatMap { format -> [UInt8] in
            var entry = [UInt8](repeating: 0, count: 36)
            entry.replaceSubrange(0..<4, with: B.le32(format.0))
            let name = ascii ? Array((format.1 ?? "").utf8) : B.unicode(format.1 ?? "")
            let count = min(name.count, 32)
            entry.replaceSubrange(4..<4 + count, with: name[0..<count])
            return entry
        })
    }

    static func formatListResponse(_ ok: Bool) -> [UInt8] { message(formatListResponseType, ok ? Self.ok : fail) }

    static func dataRequest(_ formatId: UInt32) -> [UInt8] { message(dataRequestType, 0, B.le32(formatId)) }

    static func dataResponse(_ data: [UInt8]?) -> [UInt8] {
        data.map { message(dataResponseType, ok, $0) } ?? message(dataResponseType, fail)
    }

    static func fileSizeRequest(_ streamId: UInt32, _ index: Int, _ clipDataId: UInt32? = nil) -> [UInt8] {
        message(
            fileRequestType, 0, B.le32(streamId), B.le32(UInt32(truncatingIfNeeded: index)), B.le32(1), B.le32(0), B.le32(0), B.le32(8),
            clipDataId.map(B.le32) ?? [])
    }

    static func fileRangeRequest(_ streamId: UInt32, _ index: Int, _ offset: UInt64, _ count: UInt32, _ clipDataId: UInt32? = nil) -> [UInt8] {
        message(
            fileRequestType, 0, B.le32(streamId), B.le32(UInt32(truncatingIfNeeded: index)), B.le32(2), B.le32(UInt32(truncatingIfNeeded: offset)),
            B.le32(UInt32(truncatingIfNeeded: offset >> 32)), B.le32(count), clipDataId.map(B.le32) ?? [])
    }

    static func fileResponse(_ streamId: UInt32, _ data: [UInt8]?) -> [UInt8] {
        data.map { message(fileResponseType, ok, B.le32(streamId), $0) } ?? message(fileResponseType, fail, B.le32(streamId))
    }

    static func lock(_ clipDataId: UInt32) -> [UInt8] { message(lockType, 0, B.le32(clipDataId)) }

    static func unlock(_ clipDataId: UInt32) -> [UInt8] { message(unlockType, 0, B.le32(clipDataId)) }

    // What the client sent, taken apart: type, flags and the body the header announces.
    static func parse(_ message: [UInt8], file: StaticString = #filePath, line: UInt = #line) -> (type: UInt16, flags: UInt16, body: [UInt8]) {
        XCTAssertGreaterThanOrEqual(message.count, 8, "a clipboard message has a header of eight bytes", file: file, line: line)
        guard message.count >= 8 else { return (0, 0, []) }
        XCTAssertEqual(UInt32(message.count - 8), B.read32(message, 4), file: file, line: line)
        return (B.read16(message, 0), B.read16(message, 2), Array(message[8...]))
    }
}

// A clipboard channel with everything its events say written down, in order.
final class ClipClient {
    let channel = ClipboardChannel()
    let wire: ChannelWire
    var events: [String] = []
    var remote: [[ClipFormat]] = []
    var data: [[UInt8]?] = []
    var files: [(streamId: UInt32, data: [UInt8]?)] = []
    var fileRequests: [FileContentsRequest] = []

    init() {
        wire = ChannelWire(channel)
        channel.onReady = { [unowned self] in events.append("ready") }
        channel.onRemoteFormats = { [unowned self] formats in
            remote.append(formats)
            events.append("formats " + formats.map { $0.name == nil ? "\($0.id)" : "\($0.id)=\($0.name!)" }.joined(separator: ","))
        }
        channel.onFormatsAcknowledged = { [unowned self] accepted in events.append("acknowledged \(accepted ? "True" : "False")") }
        channel.onDataRequested = { [unowned self] format in events.append("requested \(format)") }
        channel.onDataReceived = { [unowned self] received in
            data.append(received)
            events.append(received == nil ? "data refused" : "data \(received!.count)")
        }
        channel.onFileContentsRequested = { [unowned self] request in
            fileRequests.append(request)
            events.append(
                request.isSizeRequest
                    ? "file \(request.streamId) size of \(request.index)"
                    : "file \(request.streamId) range of \(request.index) at \(request.offset) for \(request.count)")
        }
        channel.onFileContentsReceived = { [unowned self] stream, received in
            files.append((stream, received))
            events.append(received == nil ? "contents \(stream) refused" : "contents \(stream) \(received!.count)")
        }
        channel.onLocked = { [unowned self] id in events.append("locked \(id)") }
        channel.onUnlocked = { [unowned self] id in events.append("unlocked \(id)") }
    }

    // The usual start: the server's capabilities, then its monitor ready. Leaves the wire and the events
    // empty, with the first (empty) format list acknowledged.
    static func started(_ serverFlags: UInt32 = 0x3E) -> ClipClient {
        let client = ClipClient()
        client.channel.receive(ClipServer.capabilities(serverFlags))
        client.channel.receive(ClipServer.monitorReady())
        client.channel.receive(ClipServer.formatListResponse(true))
        _ = client.wire.take()
        client.events.removeAll()
        return client
    }

    func takeEvents() -> [String] {
        defer { events.removeAll() }
        return events
    }
}

// A listener that writes down what happens to it.
final class RecordingChannel: DynamicChannel {
    private let listenerName: String
    var messages: [[UInt8]] = []
    var events: [String] = []

    init(_ name: String) {
        listenerName = name
    }

    override var name: String { listenerName }

    override func receive(_ message: [UInt8]) {
        messages.append(message)
        events.append("message \(message.count)")
    }

    override func opened() { events.append("opened") }

    override func closed() { events.append("closed") }

    func takeEvents() -> [String] {
        defer { events.removeAll() }
        return events
    }
}

// The server's manager of dynamic channels, as far as a test needs one: PDUs built by hand, with the widths
// of channel id and length a test asks for (0, 1, 2 for one, two, four bytes).
enum DvcServer {
    static func capabilities(_ version: UInt16) -> [UInt8] {
        version == 1 ? [0x50, 0x00, 0x01, 0x00] : [0x50, 0x00, UInt8(version & 0xFF), UInt8(version >> 8), 0x33, 0x33, 0x11, 0x11, 0x3d, 0x0a, 0xa7, 0x04]
    }

    static func create(_ id: UInt32, _ name: String, _ idWidth: Int = 0) -> [UInt8] {
        [UInt8(0x10 | idWidth)] + variable(id, idWidth) + Array(name.utf8) + [0]
    }

    static func dataFirst<C: Collection>(_ id: UInt32, _ total: UInt32, _ data: C, _ idWidth: Int = 0, _ lengthWidth: Int = 1) -> [UInt8]
    where C.Element == UInt8 {
        [UInt8(0x20 | (lengthWidth << 2) | idWidth)] + variable(id, idWidth) + variable(total, lengthWidth) + Array(data)
    }

    static func data<C: Collection>(_ id: UInt32, _ data: C, _ idWidth: Int = 0) -> [UInt8] where C.Element == UInt8 {
        [UInt8(0x30 | idWidth)] + variable(id, idWidth) + Array(data)
    }

    static func close(_ id: UInt32, _ idWidth: Int = 0) -> [UInt8] { [UInt8(0x40 | idWidth)] + variable(id, idWidth) }

    static func variable(_ value: UInt32, _ width: Int) -> [UInt8] {
        switch width {
        case 0: return [UInt8(truncatingIfNeeded: value)]
        case 1: return [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        default: return B.le32(value)
        }
    }

    // A message the way a server sends it: in one Data PDU when it fits, as Data First and Data PDUs of at
    // most 1600 bytes otherwise.
    static func message(_ id: UInt32, _ message: [UInt8]) -> [[UInt8]] {
        if message.count <= 1590 {
            return [data(id, message)]
        }

        let lengthWidth = message.count <= 0xFFFF ? 1 : 2
        var count = 1600 - 2 - (1 << lengthWidth)
        var pdus = [dataFirst(id, UInt32(message.count), message[0..<count], 0, lengthWidth)]
        var offset = count
        while offset < message.count {
            count = min(1598, message.count - offset)
            pdus.append(data(id, message[offset..<offset + count]))
            offset += count
        }

        return pdus
    }

    // What a client sent for one channel, put together again by the rules of MS-RDPEDYC 3.1.5.2: the messages
    // of that channel in order. Every PDU has to keep within 1600 bytes.
    static func messages(_ pdus: [[UInt8]], _ id: UInt32, file: StaticString = #filePath, line: UInt = #line) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        var buffer: [UInt8]?
        var total = 0
        for pdu in pdus {
            XCTAssertTrue((1...1600).contains(pdu.count), "a PDU of \(pdu.count) bytes", file: file, line: line)
            let command = pdu[0] >> 4
            if command != 2 && command != 3 {
                continue
            }

            let idBytes = 1 << Int(pdu[0] & 3)
            let channel = idBytes == 1 ? UInt32(pdu[1]) : idBytes == 2 ? UInt32(B.read16(pdu, 1)) : B.read32(pdu, 1)
            if channel != id {
                continue
            }

            var at = 1 + idBytes
            if command == 2 {
                XCTAssertNil(buffer, file: file, line: line)
                let lengthBytes = 1 << Int((pdu[0] >> 2) & 3)
                total = lengthBytes == 1 ? Int(pdu[at]) : lengthBytes == 2 ? Int(B.read16(pdu, at)) : Int(B.read32(pdu, at))
                at += lengthBytes
                buffer = []
                buffer!.reserveCapacity(total)
            }

            let data = pdu[at...]
            if buffer == nil {
                messages.append(Array(data))
                continue
            }

            buffer!.append(contentsOf: data)
            if buffer!.count == total {
                messages.append(buffer!)
                buffer = nil
            }
        }

        XCTAssertNil(buffer, file: file, line: line)
        return messages
    }
}

/// The one element of a collection (C#: Assert.Single).
extension ChannelBytes {
    static func single<T>(_ items: [T], file: StaticString = #filePath, line: UInt = #line) -> T? {
    XCTAssertEqual(items.count, 1, "expected one, got \(items.count)", file: file, line: line)
    return items.count == 1 ? items[0] : nil
}
}

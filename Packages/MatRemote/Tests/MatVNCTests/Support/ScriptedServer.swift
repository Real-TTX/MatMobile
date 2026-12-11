import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/Support/ScriptedServer.cs: a VNC server that does what a test tells it to, and runs the test's script for every
// connection. C# listens on the loopback interface; here the client's connector hands out one end of an in-memory pair (`MemoryPipe`) and the
// script gets the other – with the backpressure of a socket (a writer waits while the other side has `capacity` bytes unread), so a server
// that stops reading still stops the client's writer.

/// Waits at most `duration` for `operation`; a test that would hang fails instead. (The operation is left running when the time is up.)
func within<T: Sendable>(_ duration: Duration = ScriptedServer.patience, _ what: String = "the operation",
                         _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let once = OnceFlag()
        Task {
            do {
                let value = try await operation()
                if once.first() { continuation.resume(returning: value) }
            } catch {
                if once.first() { continuation.resume(throwing: error) }
            }
        }
        Task {
            try? await Task.sleep(for: duration)
            if once.first() { continuation.resume(throwing: TimedOut(what: what)) }
        }
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "Waited in vain for \(what)." }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}

// XCTAssert's arguments are autoclosures, which cannot await: these take values that were awaited.
func equal<T: Equatable>(_ value: T, _ expected: T, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(value, expected, message, file: file, line: line)
}

func isTrue(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(value, message, file: file, line: line)
}

func isFalse(_ value: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(value, message, file: file, line: line)
}

/// A value several tasks share.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&_value) } }
}

/// One way of an in-memory connection.
final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var data: [UInt8] = []
    private var head = 0
    private var finished = false
    private var broken = false
    private var readerWaiting: CheckedContinuation<Void, Never>?
    private var writersWaiting: [CheckedContinuation<Void, Never>] = []

    init(capacity: Int) { self.capacity = capacity }

    private var buffered: Int { data.count - head }

    func write(_ bytes: [UInt8]) async throws {
        while true {
            let outcome: Int = lock.withLock {
                // This side closed: an error. The other side closed: as TCP, the bytes go nowhere and the write still succeeds.
                if finished { return -1 }
                if broken { return 2 }
                return buffered < capacity ? 1 : 0
            }
            if outcome < 0 { throw StreamClosed() }
            if outcome == 2 { return }
            if outcome == 1 { break }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock {
                    if broken || finished || buffered < capacity { return true }
                    writersWaiting.append(continuation)
                    return false
                }
                if now { continuation.resume() }
            }
        }

        let reader: CheckedContinuation<Void, Never>? = lock.withLock {
            data.append(contentsOf: bytes)
            defer { readerWaiting = nil }
            return readerWaiting
        }
        reader?.resume()
    }

    func read(max: Int) async throws -> [UInt8] {
        while true {
            var wake: [CheckedContinuation<Void, Never>] = []
            let result: Result<[UInt8], Error>? = lock.withLock {
                if broken { return .failure(StreamClosed()) }
                if buffered > 0 {
                    let count = min(max, buffered)
                    let bytes = Array(data[head..<(head + count)])
                    head += count
                    if head > 65536 && head * 2 > data.count {
                        data.removeFirst(head)
                        head = 0
                    }
                    if buffered < capacity {
                        wake = writersWaiting
                        writersWaiting = []
                    }
                    return .success(bytes)
                }
                if finished { return .failure(StreamClosed()) }
                return nil
            }
            for writer in wake { writer.resume() }
            if let result { return try result.get() }

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now: Bool = lock.withLock {
                    if broken || finished || buffered > 0 { return true }
                    readerWaiting = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        }
    }

    /// The writing side closed: what is there can still be read, then the end.
    func finish() { end { finished = true } }

    /// The reading side closed: reads and writes end at once.
    func breakOff() { end { broken = true } }

    private func end(_ change: () -> Void) {
        let (reader, writers): (CheckedContinuation<Void, Never>?, [CheckedContinuation<Void, Never>]) = lock.withLock {
            change()
            defer {
                readerWaiting = nil
                writersWaiting = []
            }
            return (readerWaiting, writersWaiting)
        }
        reader?.resume()
        for writer in writers { writer.resume() }
    }
}

/// One end of an in-memory connection. The client's end can "start TLS": nothing is encrypted (that is the transport's), but the certificate
/// check of the TLS settings runs with a made-up certificate, as NetworkTransport's would with the server's.
final class PipeEnd: StartTLSStream, @unchecked Sendable {
    let incoming: PipeBuffer
    let outgoing: PipeBuffer
    let tls: TLSSettings?
    let host: String
    let port: Int
    let tlsStarted = Box<Bool?>(nil)

    init(incoming: PipeBuffer, outgoing: PipeBuffer, tls: TLSSettings? = nil, host: String = "", port: Int = 0) {
        self.incoming = incoming
        self.outgoing = outgoing
        self.tls = tls
        self.host = host
        self.port = port
    }

    static func pair(capacity: Int = 1 << 20, tls: TLSSettings?, host: String, port: Int) -> (client: PipeEnd, server: PipeEnd) {
        let up = PipeBuffer(capacity: capacity), down = PipeBuffer(capacity: capacity)
        return (PipeEnd(incoming: down, outgoing: up, tls: tls, host: host, port: port), PipeEnd(incoming: up, outgoing: down))
    }

    func read(max: Int) async throws -> [UInt8] { try await incoming.read(max: max) }

    func write(_ bytes: [UInt8]) async throws { try await outgoing.write(bytes) }

    func close() {
        outgoing.finish()
        incoming.breakOff()
    }

    static let certificate = CertificateInfo(host: "127.0.0.1", port: 0, sha256: String(repeating: "ab", count: 32), subject: "CN=some.other.name",
                                             issuer: "CN=some.other.name", systemTrusted: false, der: [0x30, 0x03, 0x02, 0x01, 0x01])

    func startTLS() async throws -> TLSPeer {
        guard let tls else { throw ScreenError(.other, "This connection was opened without TLS.") }
        var info = Self.certificate
        info.host = host
        info.port = port
        if await !tls.check(info) {
            tlsStarted.value = false
            close()
            throw ScreenError(.certificate, "The certificate was refused.")
        }
        tlsStarted.value = true
        return TLSPeer(certificate: info.der, publicKey: [1, 2, 3], info: info)
    }
}

final class ScriptedServer: @unchecked Sendable {
    static let patience: Duration = .seconds(30)

    let port: Int
    private let script: @Sendable (ServerSide, Int) async throws -> Void
    private let scripts = Box<[Task<Void, Never>]>([])
    private let failures = Box<[String]>([])
    let lastClient = Box<PipeEnd?>(nil)

    init(_ script: @escaping @Sendable (ServerSide) async throws -> Void) {
        port = Int.random(in: 20000..<60000)
        self.script = { side, _ in try await script(side) }
    }

    /// The script gets the number of the connection, counted from zero.
    init(numbered script: @escaping @Sendable (ServerSide, Int) async throws -> Void) {
        port = Int.random(in: 20000..<60000)
        self.script = script
    }

    var connections: Int { scripts.value.count }

    var connector: VncConnector {
        { [self] host, port, _, tls in accept(tls: tls, host: host, port: port) }
    }

    func options(username: String? = nil, password: String? = nil, encodings: [VncEncoding]? = nil, timeout: Duration = .seconds(10),
                 certificateCheck: CertificateCheck? = nil) -> VncOptions {
        VncOptions(host: "127.0.0.1", port: port, username: username, password: password, connectTimeout: timeout, encodings: encodings,
                   certificateCheck: certificateCheck, connector: connector)
    }

    private func accept(tls: TLSSettings?, host: String, port: Int) -> StartTLSStream {
        let (client, server) = PipeEnd.pair(tls: tls, host: host, port: port)
        lastClient.value = client
        let side = ServerSide(server, client: client)
        scripts.update { list in
            let index = list.count
            list.append(Task.detached { [script, failures] in
                do {
                    try await script(side, index)
                } catch {
                    failures.update { $0.append("connection \(index): \(error)") }
                }
                // C#: `using (client)` – the connection ends with the script.
                server.close()
            })
        }
        return client
    }

    /// Waits until the scripts of all connections have run to their end; a script that failed fails the test.
    func finish(file: StaticString = #filePath, line: UInt = #line) async {
        let tasks = scripts.value
        do {
            try await within(Self.patience, "the server's scripts") {
                for task in tasks { await task.value }
            }
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
        for failure in failures.value {
            XCTFail("The server's script failed: \(failure)", file: file, line: line)
        }
    }
}

/// A message of the client as the server reads it off the line.
struct ClientMessage {
    let type: Int
    let bytes: [UInt8]

    func u16(_ offset: Int) -> Int { Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    var hex: String { MatVNCTests.hex(bytes) }
}

struct ScriptFailure: Error, CustomStringConvertible {
    let description: String
}

/// The server's end of one connection.
final class ServerSide: @unchecked Sendable {
    let end: PipeEnd
    let client: PipeEnd

    init(_ end: PipeEnd, client: PipeEnd) {
        self.end = end
        self.client = client
    }

    private func patiently<T: Sendable>(_ what: String, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let end = self.end
        let timedOut = Box(false)
        let timer = Task {
            try await Task.sleep(for: ScriptedServer.patience)
            timedOut.value = true
            end.close()
        }
        defer { timer.cancel() }
        do {
            return try await operation()
        } catch {
            if timedOut.value { throw TimedOut(what: what) }
            throw error
        }
    }

    func send(_ packet: Packet) async throws { try await send(packet.bytes) }

    func send(_ bytes: [UInt8]) async throws {
        let end = self.end
        try await patiently("the client to take what the server sends") { try await end.write(bytes) }
    }

    func read(_ count: Int) async throws -> [UInt8] {
        let end = self.end
        return try await patiently("\(count) bytes from the client") { try await end.readExactly(count) }
    }

    /// True when the client has closed the connection (or does so within the patience of a test).
    func closed() async -> Bool {
        let end = self.end
        do {
            _ = try await patiently("the client to hang up") { try await end.read(max: 1) }
            return false
        } catch {
            return true
        }
    }

    /// Reads whatever the client sends until it hangs up.
    func drain() async {
        let end = self.end
        while (try? await patiently("the client to hang up", { try await end.read(max: 65536) })) != nil {}
    }

    /// Waits until the client has started TLS on this connection; false when it refused the certificate or hung up.
    func tlsStarted() async throws -> Bool {
        let deadline = ContinuousClock.now + ScriptedServer.patience
        while ContinuousClock.now < deadline {
            if let started = client.tlsStarted.value { return started }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TimedOut(what: "the client to start TLS")
    }

    /// The server's version; returns what the client answered.
    func greet(_ version: String = "RFB 003.008\n") async throws -> String {
        try await send(Array(version.utf8))
        return String(decoding: try await read(12), as: UTF8.self)
    }

    /// The list of security types (3.7 and 3.8); returns the one the client chose.
    func offer(_ types: Int...) async throws -> Int {
        let packet = Packet().u8(types.count)
        for type in types { packet.u8(type) }
        try await send(packet)
        return Int(try await read(1)[0])
    }

    /// SecurityResult, with the reason a 3.8 server gives when it is no.
    func result(_ result: UInt32, _ reason: String? = nil) async throws {
        let packet = Packet().u32(result)
        if let reason { packet.u32(UInt32(reason.utf8.count)).text(reason) }
        try await send(packet)
    }

    /// VNC authentication: a challenge, and whether the answer is the one this password gives.
    func challenge(_ password: String) async throws -> Bool {
        var random = SystemRandomNumberGenerator()
        let challenge = (0..<16).map { _ in UInt8.random(in: 0...255, using: &random) }
        try await send(challenge)
        let expected = VncDes.respond(password: Array(password.utf8), challenge: challenge)
        return try await read(16) == expected
    }

    /// ClientInit from the client (it has to ask for a shared session), ServerInit back.
    func initialise(_ width: Int, _ height: Int, _ name: String = "test desktop") async throws {
        let shared = try await read(1)[0]
        guard shared == 1 else { throw ScriptFailure(description: "ClientInit asked for an exclusive session (\(shared)).") }
        let encoded = Array(name.utf8)

        // The server's own pixel format – 16 bits, big-endian – is nothing the client may keep to.
        try await send(Packet().u16(width).u16(height)
            .u8(16).u8(16).u8(1).u8(1).u16(31).u16(63).u16(31).u8(11).u8(5).u8(0).zeros(3)
            .u32(UInt32(encoded.count)).bytes(encoded))
    }

    /// A whole handshake without a password, and the three messages every session begins with. Returns the encodings the client named.
    func accept(_ width: Int, _ height: Int, _ name: String = "test desktop") async throws -> [Int32] {
        let version = try await greet()
        guard version == "RFB 003.008\n" else { throw ScriptFailure(description: "The client answered \(version).") }
        let chosen = try await offer(1)
        guard chosen == 1 else { throw ScriptFailure(description: "The client chose \(chosen).") }
        try await result(0)
        try await initialise(width, height, name)
        return try await readSetup(width, height)
    }

    /// SetPixelFormat, SetEncodings and the first FramebufferUpdateRequest.
    func readSetup(_ width: Int, _ height: Int) async throws -> [Int32] {
        // 32 bits a pixel, depth 24, little-endian, true colour, 255 each, red at 16, green at 8, blue at 0.
        let format = try await readMessage()
        XCTAssertEqual(format.hex, "00000000" + "20180001" + "00FF00FF00FF" + "100800" + "000000")

        let encodings = try await readMessage()
        XCTAssertEqual(encodings.type, 2)
        let count = encodings.u16(2)
        let list = (0..<count).map { Int32(bitPattern: encodings.u32(4 + $0 * 4)) }

        let request = try await readMessage()
        XCTAssertEqual(request.bytes, Packet().u8(3).u8(0).u16(0).u16(0).u16(width).u16(height).bytes)
        return list
    }

    /// The next message of the client, whole.
    func readMessage() async throws -> ClientMessage {
        let type = Int(try await read(1)[0])
        var rest: [UInt8]
        switch type {
        case 0:
            rest = try await read(19)
        case 2:
            let head = try await read(3)
            rest = head + (try await read((Int(head[1]) << 8 | Int(head[2])) * 4))
        case 3, 150:
            rest = try await read(9)
        case 4:
            rest = try await read(7)
        case 5:
            rest = try await read(5)
        case 6:
            let text = try await read(7)
            let length = Int32(bitPattern: UInt32(text[3]) << 24 | UInt32(text[4]) << 16 | UInt32(text[5]) << 8 | UInt32(text[6]))
            rest = text + (try await read(Int(length.magnitude)))
        case 248:
            let fence = try await read(8)
            rest = fence + (try await read(Int(fence[7])))
        case 251:
            let size = try await read(7)
            rest = size + (try await read(Int(size[5]) * 16))
        default:
            throw ScriptFailure(description: "The client sent a message of type \(type), which the test server does not know.")
        }
        return ClientMessage(type: type, bytes: [UInt8(type)] + rest)
    }

    /// A FramebufferUpdate with these rectangles (each with its header, see Packet.rectangle).
    func update(_ rectangles: Int, _ content: Packet) async throws {
        try await send(Packet().u8(0).u8(0).u16(rectangles).bytes(content))
    }
}

/// What the client reports, kept for the test to look at.
final class RecordingHandler: VncHandler, @unchecked Sendable {
    struct Cursor: Equatable {
        var hotX, hotY, width, height: Int
        var rgba: [UInt8]
    }

    struct Asked: Equatable {
        var needUsername: Bool
        var failed: Bool
    }

    private let lock = NSLock()
    private var _updates: [PixelRect] = []
    private var _sizes: [PixelSize] = []
    private var _cursors: [Cursor] = []
    private var _texts: [String] = []
    private var _asked: [Asked] = []
    private var _lastChange = ContinuousClock.now
    private var _covered: (left: Int, top: Int, right: Int, bottom: Int) = (Int.max, Int.max, 0, 0)

    /// What to answer when the client asks for credentials; nil gives up.
    var answer: @Sendable (Bool, Bool) async -> VncCredentials? = { _, _ in nil }

    /// Called with every update, on the read loop.
    var onUpdated: (@Sendable (PixelRect) -> Void)?

    var updates: [PixelRect] { lock.withLock { _updates } }
    var sizes: [PixelSize] { lock.withLock { _sizes } }
    var cursors: [Cursor] { lock.withLock { _cursors } }
    var texts: [String] { lock.withLock { _texts } }
    var asked: [Asked] { lock.withLock { _asked } }
    var lastChange: ContinuousClock.Instant { lock.withLock { _lastChange } }
    /// The box around everything that has changed since the connection began or the desktop last changed its size.
    var covered: (left: Int, top: Int, right: Int, bottom: Int) { lock.withLock { _covered } }

    func updated(x: Int, y: Int, width: Int, height: Int) {
        let rect = PixelRect(x: x, y: y, width: width, height: height)
        lock.withLock {
            _updates.append(rect)
            _lastChange = .now
            _covered = (min(_covered.left, x), min(_covered.top, y), max(_covered.right, x + width), max(_covered.bottom, y + height))
        }
        onUpdated?(rect)
    }

    func resized(width: Int, height: Int) {
        lock.withLock {
            _sizes.append(PixelSize(width: width, height: height))
            _lastChange = .now
            _covered = (Int.max, Int.max, 0, 0)
        }
    }

    func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8]) {
        lock.withLock { _cursors.append(Cursor(hotX: hotX, hotY: hotY, width: width, height: height, rgba: rgba)) }
    }

    func clipboardText(_ text: String) {
        lock.withLock { _texts.append(text) }
    }

    func credentials(needUsername: Bool, failed: Bool) async -> VncCredentials? {
        lock.withLock { _asked.append(Asked(needUsername: needUsername, failed: failed)) }
        return await answer(needUsername, failed)
    }

    /// Waits until what the test expects has come about.
    func until(_ what: String, seconds: Double = 30, file: StaticString = #filePath, line: UInt = #line,
               _ condition: (RecordingHandler) -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition(self) {
            if ContinuousClock.now > deadline {
                XCTFail("Waited \(seconds) seconds in vain for: \(what).", file: file, line: line)
                throw TimedOut(what: what)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

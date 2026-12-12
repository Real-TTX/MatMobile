import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Rdp/RdpClient.cs.
//
// MatGate's own RDP client, written from Microsoft's specification (MS-RDPBCGR): it connects to a remote desktop, keeps its picture in a
// framebuffer, and passes on the pointer and the virtual channels. What it asks the server for is deliberately little – bitmaps, the few drawing
// orders xrdp cannot do without (blits from a bitmap cache, rectangles), no bulk compression.
//
// One read loop (connect, then run) handles everything the server sends; whatever goes to the server – input, channel data, answers – is queued
// and written by one task, so nobody who calls in ever waits for the network. (C#: a Channel<byte[]> and a write loop; here an AsyncStream
// drained by a writer Task.)
public final class RdpClient: @unchecked Sendable {
    let options: RdpOptions
    private weak var handler: RdpHandler?
    let log: ((String) -> Void)?
    public let framebuffer: Framebuffer

    var channels: [StaticChannel] = []
    var channelsById: [UInt16: JoinedChannel] = [:]
    /// Ids in the order the server gave them (the C#'s Dictionary keeps the order things were added in).
    var channelOrder: [UInt16] = []

    /// What waits for the writer (internal: the tests read it).
    let outgoing: AsyncStream<[UInt8]>
    private let outgoingQueue: AsyncStream<[UInt8]>.Continuation
    /// The pieces of one channel message stay together and in order (C#: lock (channel)).
    private let channelSendLock = NSLock()

    /// Guards what input and the viewer read from other threads: the size, the state, the pointer, the ids the messages carry.
    let lock = NSLock()

    var stream: StartTLSStream?
    private var writer: Task<Void, Never>?
    var channelsOpened = false
    private var channelsClosed = false
    /// `run`'s read loop is going: it closes the channels when it ends.
    private var reading = false
    var disposed = false
    var timedOut = false
    var cancelled = false
    private var received: Int64 = 0

    // ---- state the read loop keeps (C#: fields of the partial class) --------------------------------------------------------------------

    // Read by other threads too (input, the viewer): under `lock`.
    var _width = 0
    var _height = 0
    var _colorDepth = 0
    var _endReason: String?
    var _endCode: UInt32 = 0
    var _active = false
    var _shareId: UInt32 = 0
    var _userChannel: UInt16 = 0
    var _ioChannel: UInt16 = RdpClient.defaultIoChannel
    var _chunkSize = 1600
    var _serverFastPathInput = false
    var _pointerX = 0
    var _pointerY = 0

    // The read loop's alone (connect, then run).
    var selectedProtocol: UInt32 = 0
    var localAddress: (address: String, isIPv6: Bool) = ("0.0.0.0", false)
    var palette = [UInt32](repeating: 0, count: 256)
    var pointers = [CachedPointer?](repeating: nil, count: RdpClient.pointerCacheSize)
    var fragments: [UInt8] = []
    var fragmentsCode = -1
    var licensed = false
    var warnedOrders = false
    var hadPicture = false
    /// Drawing orders and the caches they draw from; made at the first activation, emptied at every one.
    var orders: OrderDecoder?

    struct CachedPointer {
        let hotX: Int, hotY: Int, width: Int, height: Int
        let rgba: [UInt8]
    }

    /// MATGATE_RDP_TRACE=1: every message from the server in the log, by kind – for looking at a server that behaves unexpectedly.
    static let tracing = ProcessInfo.processInfo.environment["MATGATE_RDP_TRACE"] == "1"

    func trace(_ message: @autoclosure () -> String) {
        if Self.tracing {
            log?("trace: " + message())
        }
    }

    public init(options: RdpOptions, handler: RdpHandler?, framebuffer: Framebuffer = Framebuffer(), log: ((String) -> Void)? = nil) {
        self.options = options
        self.handler = handler
        self.framebuffer = framebuffer
        self.log = log
        (outgoing, outgoingQueue) = AsyncStream.makeStream(of: [UInt8].self, bufferingPolicy: .unbounded)
    }

    deinit {
        outgoingQueue.finish()
        writer?.cancel()
        stream?.close()
        // A client let go of without `run` or `dispose`: its channels still hear that the session is over (an open dynamic channel and its
        // manager keep each other alive until then).
        if !channelsClosed {
            for channel in channels {
                channel.closed()
            }
        }
    }

    var currentHandler: RdpHandler? { handler }

    public var width: Int { lock.withLock { _width } }

    public var height: Int { lock.withLock { _height } }

    /// The colour depth the server settled on.
    public var colorDepth: Int { lock.withLock { _colorDepth } }

    /// Why the server ended the session, when it said so.
    public var endReason: String? { lock.withLock { _endReason } }

    /// The code of the server's "set error info" (0 = none): ERRINFO_DISCONNECTED_BY_OTHERCONNECTION (5) is a session taken over.
    public var endCode: UInt32 { lock.withLock { _endCode } }

    /// False while connecting and while the server takes the desktop apart to bring it back in another size.
    public var isActive: Bool { lock.withLock { _active } }

    /// Bytes of RDP messages that came from the server.
    public var bytesReceived: Int64 { lock.withLock { received } }

    final class JoinedChannel {
        let channel: StaticChannel
        let reassembler = ChannelReassembler()
        init(_ channel: StaticChannel) { self.channel = channel }
    }

    /// Before connect: the channels this session should have (clipboard, dynamic channels, sound).
    public func addChannel(_ channel: StaticChannel) throws {
        if lock.withLock({ stream != nil }) {
            throw RdpError("Channels are announced while connecting; add them before.")
        }
        channels.append(channel)
    }

    /// Connects and signs in; returns when the remote desktop is active. Throws RdpError (the certificate refused, the network, the logon …).
    public func connect() async throws {
        try await withTaskCancellationHandler {
            do {
                try await openTransport()
                startWriter()
                try await withDeadline(seconds: 60) {
                    try await self.mcsConnect()
                    self.sendClientInfo()

                    // The licence, the capabilities and the finishing messages come from the server in its own order; the same code handles
                    // them later too, when the desktop is resized.
                    while !self.isActive {
                        try await self.readAndProcess()
                    }
                }
            } catch let error as RdpError {
                throw error
            } catch {
                throw explain(error)
            }
        } onCancel: {
            self.lock.withLock { self.cancelled = true }
            self.abort()
        }
    }

    /// How the session ended, when no error tells it.
    public enum RunEnd: Sendable, Equatable {
        /// The server ended it (`endReason` says why when it did) or hung up; or `close`.
        case ended
        /// The connection broke (not a hang-up): what the network said.
        case networkFailure(String)
    }

    /// Handles what the server sends until it ends the session (or `close`). Throws RdpError only for a server that does not speak RDP as
    /// expected. Every channel hears `closed()` at the end.
    public func run() async throws -> RunEnd {
        lock.withLock { reading = true }
        defer {
            lock.withLock { reading = false }
            closeChannels()
        }
        do {
            while true {
                try await readAndProcess()
            }
        } catch is SessionEnded {
            return .ended
        } catch is StreamClosed {
            // The server hung up – after telling why (endReason), or without a word.
            return .ended
        } catch is CancellationError {
            return .ended
        } catch let error as ProtocolError {
            throw RdpError("The RDP server sent something MatGate does not understand: " + error.message, kind: .protocolError)
        } catch let error as RdpError {
            throw error
        } catch let error as ScreenError {
            return lock.withLock({ disposed || cancelled }) ? .ended : .networkFailure(error.message)
        } catch {
            return .networkFailure("\(error)")
        }
    }

    /// Tells the server this side is leaving, so the session there is disconnected at once instead of timing out.
    /// The bytes and the round trip of the connection now (a new one after the TLS 1.2 retry starts at zero); nil without one or for a stream
    /// of the tests.
    public func traffic() async -> Traffic? {
        guard let counting = lock.withLock({ stream }) as? TrafficCounting else { return nil }
        return await counting.traffic()
    }

    public func disconnect() {
        if lock.withLock({ stream != nil }) {
            // MCS Disconnect Provider Ultimatum, reason "user requested".
            send([0x03, 0x00, 0x00, 0x09, 0x02, 0xF0, 0x80, 0x21, 0x80])
        }
        outgoingQueue.finish()
    }

    /// Ends the connection: what is queued (the goodbye) gets a moment to leave, then the stream is closed, the read loop ends and the channels
    /// hear `closed()`.
    public func dispose() async {
        let (writer, first): (Task<Void, Never>?, Bool) = lock.withLock {
            defer { disposed = true }
            return (self.writer, !disposed)
        }
        if !first { return }
        outgoingQueue.finish()
        if let writer {
            // The goodbye gets up to half a second – whichever comes first; a writer stuck on a connection that takes nothing more is not
            // waited for (a task group would wait for both: it waits for every child before it returns).
            await Self.firstOf(writer, orMilliseconds: 500)
        }
        let (stream, reading) = lock.withLock { (self.stream, self.reading) }
        stream?.close()
        writer?.cancel()
        // A read loop still running hears the closed stream and closes the channels when it ends (`run`'s defer): closing them here while
        // it may still hand a message to one of them could let a dynamic channel open again after its manager was told the session ended.
        if !reading {
            closeChannels()
        }
    }

    /// Returns when `task` ended or after `milliseconds`, whichever is first – without waiting for the other.
    static func firstOf(_ task: Task<Void, Never>, orMilliseconds milliseconds: Int) async {
        final class Resumed: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
        }
        let resumed = Resumed()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task {
                await task.value
                if resumed.claim() { continuation.resume() }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(milliseconds))
                if resumed.claim() { continuation.resume() }
            }
        }
    }

    /// Closes the connection at once (a connect still running ends with "cancelled").
    public func abort() {
        lock.withLock { cancelled = true }
        outgoingQueue.finish()
        lock.withLock { stream }?.close()
    }

    struct SessionEnded: Error {}

    func send(_ message: [UInt8]) {
        outgoingQueue.yield(message)
    }

    private func startWriter() {
        guard let stream = lock.withLock({ self.stream }) else { return }
        let messages = outgoing
        let task = Task.detached {
            do {
                for await message in messages {
                    try await stream.write(message)
                }
            } catch {
                // The connection is gone: the read loop notices.
            }
        }
        lock.withLock { writer = task }
    }

    /// Reads one message and handles it.
    func readAndProcess() async throws {
        guard let stream = lock.withLock({ self.stream }) else { throw StreamClosed() }
        var pdu = try await stream.readExactly(2)
        if pdu[0] == 0x03 {
            // TPKT: version 3, a reserved byte, the length in two bytes.
            pdu += try await stream.readExactly(2)
            let length = Int(pdu[2]) << 8 | Int(pdu[3])
            if length < 7 {
                throw ProtocolError("a message shorter than its own header")
            }

            pdu += try await stream.readExactly(length - 4)
            count(length)
            try slowPath(pdu)
            return
        }

        // Fast-path: one byte of flags, then the length in one byte or – top bit set – in two.
        var length = Int(pdu[1])
        var header = 2
        if length & 0x80 != 0 {
            pdu += try await stream.readExactly(1)
            length = (length & 0x7F) << 8 | Int(pdu[2])
            header = 3
        }

        if length < header {
            throw ProtocolError("a message shorter than its own header")
        }

        if length > header {
            pdu += try await stream.readExactly(length - header)
        }
        count(length)
        try fastPath(pdu, header: header)
    }

    private func count(_ length: Int) {
        lock.withLock { received += Int64(length) }
    }

    /// Wraps data for one MCS channel: TPKT, the X.224 data header, and an MCS Send Data Request.
    func mcsData(_ channel: UInt16, _ payload: [UInt8]) throws -> [UInt8] {
        let lengthBytes = payload.count < 0x80 ? 1 : 2
        let total = 4 + 3 + 6 + lengthBytes + payload.count
        if payload.count > 0x7FFF || total > 0xFFFF {
            throw RdpError("Too much for one RDP message.")
        }

        let userChannel = lock.withLock { _userChannel }
        var message = [UInt8](repeating: 0, count: total)
        message[0] = 0x03
        message[2] = UInt8(total >> 8)
        message[3] = UInt8(total & 0xFF)
        message[4] = 0x02
        message[5] = 0xF0
        message[6] = 0x80
        message[7] = 0x64
        let initiator = UInt16(truncatingIfNeeded: Int(userChannel) - 1001)
        message[8] = UInt8(initiator >> 8)
        message[9] = UInt8(initiator & 0xFF)
        message[10] = UInt8(channel >> 8)
        message[11] = UInt8(channel & 0xFF)
        message[12] = 0x70
        if lengthBytes == 1 {
            message[13] = UInt8(payload.count)
        } else {
            let value = UInt16(payload.count) | 0x8000
            message[13] = UInt8(value >> 8)
            message[14] = UInt8(value & 0xFF)
        }

        message.replaceSubrange((13 + lengthBytes)..<total, with: payload)
        return message
    }

    /// One complete message of a virtual channel, cut into the pieces the server takes.
    func sendChannel(_ channelId: UInt16, _ channel: StaticChannel, _ message: [UInt8]) throws {
        // The pieces have to stay together and in order: nothing else of this channel may slip in between.
        let chunkSize = lock.withLock { _chunkSize }
        try channelSendLock.withLock {
            let showProtocol = channel.options & StaticChannelOptions.showProtocol != 0
            try ChannelChunks.split(message, chunkSize: chunkSize, showProtocol: showProtocol) { chunk in
                send(try mcsData(channelId, chunk))
            }
        }
    }

    /// Every channel hears that the session is over – once (the dynamic channels let go of their manager only then).
    func closeChannels() {
        let first: Bool = lock.withLock {
            defer { channelsClosed = true }
            return !channelsClosed
        }
        guard first else { return }
        for channel in channels {
            channel.closed()
        }
    }

    /// Runs `body`; when it takes longer than `seconds`, the connection is closed (the read waiting in it ends) and the error says the server
    /// did not answer in time (C#: CancellationTokenSource.CancelAfter).
    func withDeadline<T>(seconds: Int, _ body: () async throws -> T) async throws -> T {
        let stream = lock.withLock { self.stream }
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: .seconds(seconds))
            guard let self else { return }
            self.lock.withLock { self.timedOut = true }
            stream?.close()
        }
        defer { watchdog.cancel() }
        return try await body()
    }

    /// An error of the connection in words (C#: Explain).
    func explain(_ error: Error) -> RdpError {
        let (timedOut, cancelled, endReason) = lock.withLock { (self.timedOut, self.cancelled, _endReason) }
        if cancelled || error is CancellationError {
            return RdpError("The connection was cancelled.", kind: .cancelled)
        }
        if timedOut {
            return RdpError("The RDP server did not answer in time.", kind: .network)
        }
        switch error {
        case let error as RdpError:
            return error
        case is SessionEnded:
            return RdpError(endReason ?? "The RDP server ended the connection.", kind: .network)
        case is StreamClosed:
            return RdpError(endReason ?? "The RDP server closed the connection.", kind: .network)
        case let error as ProtocolError:
            return RdpError("The RDP server sent something MatGate does not understand: " + error.message, kind: .protocolError)
        case let error as ScreenError where error.kind == .certificate:
            return RdpError(error.message, kind: .certificate)
        case let error as ScreenError where error.kind == .cancelled:
            return RdpError("The connection was cancelled.", kind: .cancelled)
        case let error as ScreenError:
            // (A server that sent more than it should before TLS stays a protocol error; the rest is the network.)
            return RdpError(endReason ?? "The connection to the RDP server failed: " + error.message,
                            kind: error.kind == .protocolError ? .protocolError : .network)
        default:
            return RdpError("The connection to the RDP server failed: \(error)")
        }
    }
}

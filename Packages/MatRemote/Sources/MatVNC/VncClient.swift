import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncClient.cs: a client for VNC servers (the RFB protocol, versions 3.3, 3.7 and 3.8): it signs in, keeps the desktop's
// picture in memory, and passes on pointer, keyboard, clipboard text and the wish for another desktop size.
//
// Three things run side by side. `connect` does the handshake. `run` starts the read loop in a thread of its own, which reads the server's
// messages one after the other and draws them – with plain blocking reads, because unpacking a picture is one long sequence of small reads. And
// whatever is sent after the handshake goes through a queue with one writer, so that pointer, key, setClipboardText and requestSize can be
// called from anywhere, any number of times a second, and never wait for the server.
//
// The picture exists twice. The decoders draw into one copy; when an update of the server is complete, what it changed is copied into the other
// one – `framebuffer` (MatRemoteCore's, BGRX) – under its lock. Whoever reads `framebuffer` under that lock therefore never sees half an update.
public final class VncClient: @unchecked Sendable {
    enum State: Int {
        case created, connecting, connected, running, closed
    }

    let options: VncOptions
    let handler: VncHandler
    let log: (@Sendable (String) -> Void)?

    /// The desktop's picture: BGRX, top-down; the fourth byte is always 255. Replaced memory on a new size (its `generation`).
    public let framebuffer: Framebuffer

    let send = VncSendQueue()
    let lock = NSLock()

    // Guarded by `lock`.
    var state = State.created
    var disposed = false
    var connectCancelled = false
    var runCancelled = false
    var certificateRefused = false
    var line: StartTLSStream?
    var failure: String?
    var _width = 0
    var _height = 0
    var _name = ""
    var readThread: Thread?
    var _canResize = false
    var clipboardCaps: UInt32 = 0
    var clipboardText: String?
    var _continuous = false
    var screenId: UInt32 = 0
    var screenFlags: UInt32 = 0
    var rectangleCounts = [Int](repeating: 0, count: 17)

    var writing: Task<Void, Never>?
    let readingDone = VncCompletion()

    // Set by `connect` under `lock` (bytesReceived reads it from any thread), then the read loop's.
    var reader: VncReader?

    // The read loop's own (touched before `run` only by `connect`).
    var back: VncFramebuffer?
    let tight = TightDecoder()
    let zrle = ZrleDecoder()
    var changed: [PixelRect] = []
    var refresh = false
    var resizeRefused = false
    var cursorTooLarge = false
    var lastUpdateNanoseconds: UInt64 = 0
    var lastUpdateWaitNanoseconds: UInt64 = 0

    public init(options: VncOptions, handler: VncHandler, framebuffer: Framebuffer = Framebuffer(), log: (@Sendable (String) -> Void)? = nil) {
        self.options = options
        self.handler = handler
        self.framebuffer = framebuffer
        self.log = log
    }

    /// Bytes that came from the server.
    public var bytesReceived: Int64 { lock.withLock { reader }?.bytesRead ?? 0 }

    /// The desktop's size. Together with `framebuffer` it only changes while a new size is taken.
    public var width: Int { lock.withLock { _width } }

    public var height: Int { lock.withLock { _height } }

    /// The name the server gives its desktop.
    public var name: String { lock.withLock { _name } }

    var target: String { "\(options.host):\(options.port)" }

    func write(log message: String) { log?(message) }

    // TCP, version handshake, security, ClientInit/ServerInit, pixel format, encodings. Throws VncError; CancellationError when the task is
    // cancelled (or the client disposed meanwhile).
    public func connect() async throws {
        let first: Bool = lock.withLock {
            guard state == .created else { return false }
            state = .connecting
            return true
        }
        guard first else { throw VncMisuse("A VncClient connects once.") }

        do {
            try await withTaskCancellationHandler {
                try await signIn()
            } onCancel: {
                self.lock.withLock { self.connectCancelled = true }
                self.cutLine()
            }
        } catch {
            closeLine()
            lock.withLock { state = .closed }
            throw error
        }

        send.openQueue()
        let stream = lock.withLock { line }
        if let stream {
            writing = Task.detached { [weak self] in await self?.writeLoop(stream) }
        }
        sendPixelFormat()
        sendEncodings()
        requestUpdate(incremental: false)
        lock.withLock {
            if state == .connecting { state = .connected }
        }
    }

    // The read loop. Returns when the server closes the connection, the task is cancelled or the client closed; throws VncError on a protocol
    // error, and when the connection breaks off.
    public func run() async throws {
        let allowed: Bool = lock.withLock {
            guard state == .connected else { return false }
            state = .running
            return true
        }
        guard allowed else { throw VncMisuse("run needs the connection connect makes, and runs once.") }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // A thread of its own: the loop blocks on the line for as long as the session lasts.
                let thread = Thread { [self] in
                    let outcome = readLoop()
                    readingDone.finish()
                    continuation.resume(with: outcome)
                }
                thread.name = "MatVNC read loop"
                thread.stackSize = 1 << 20
                lock.withLock { readThread = thread }
                thread.start()
            }
        } onCancel: {
            self.lock.withLock { self.runCancelled = true }
            self.cutLine()
        }
    }

    /// Ends the session at once, from anywhere – also from inside a callback of the handler. `run` returns without an error.
    /// The bytes and the round trip of the connection now (VeNCrypt's second connection starts at zero); nil without one or for a stream of
    /// the tests.
    public func traffic() async -> Traffic? {
        guard let counting = lock.withLock({ line }) as? TrafficCounting else { return nil }
        return await counting.traffic()
    }

    public func close() {
        let first: Bool = lock.withLock {
            if disposed { return false }
            disposed = true
            return true
        }
        guard first else { return }
        send.stopRunning()
        cutLine()
        if lock.withLock({ state }) != .running {
            closeLine()
        }
    }

    /// `close`, and waits until the read loop and the writer have ended (C#: DisposeAsync). Never from inside a callback of the handler: the
    /// read loop would wait for itself – call `close` there.
    public func dispose() async {
        close()
        if lock.withLock({ state }) == .running && Thread.current != lock.withLock({ readThread }) {
            await readingDone.wait()
        }
        await writing?.value
        closeLine()
        lock.withLock { state = .closed }
    }

    // Ends the connection from wherever: a read that is waiting comes back at once.
    func cutLine() {
        send.closeQueue()
        let stream = lock.withLock { line }
        stream?.close()
    }

    // The same, and forgets the line.
    func closeLine() {
        cutLine()
        lock.withLock { line = nil }
    }

    // The connection has to end for a reason of MatGate's own; `run` reports it.
    func fail(_ reason: String) {
        lock.withLock {
            if failure == nil { failure = reason }
        }
        write(log: reason)
        cutLine()
    }

    private func writeLoop(_ stream: ByteStream) async {
        do {
            try await send.run(stream)
        } catch is CancellationError {
        } catch {
            if !lock.withLock({ disposed }) {
                fail("The connection to the VNC server was lost.")
            }
        }
    }
}

/// Something that happens once, to wait for (the end of the read loop).
final class VncCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func finish() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            done = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in waiting { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if done { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

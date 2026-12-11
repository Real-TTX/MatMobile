import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncReader.cs: what the server sends, as the read loop takes it – a buffer in front of the connection, so that the many
// small fields of the protocol do not cost a read each. Every way the line can end comes out of here as a VncError – a decoder never sees
// anything else.
//
// Swift: the reads are blocking, as in C#: the read loop runs in a thread of its own (unpacking a picture is one long sequence of small reads),
// and the line underneath is an async ByteStream – `VncStreamSource` waits for it.

/// Where a VncReader gets its bytes: blocking reads, 0 at the end of the line.
protocol VncSource: AnyObject {
    func read(into destination: UnsafeMutableRawBufferPointer) throws -> Int
}

/// Bytes in memory (tests, the clipboard).
final class VncMemorySource: VncSource {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func read(into destination: UnsafeMutableRawBufferPointer) throws -> Int {
        let count = min(destination.count, bytes.count - position)
        if count <= 0 { return 0 }
        bytes.withUnsafeBytes { source in
            destination.baseAddress!.copyMemory(from: source.baseAddress! + position, byteCount: count)
        }
        position += count
        return count
    }
}

/// A ByteStream read from a thread that may block: every read waits for the async read of the stream.
final class VncStreamSource: VncSource, @unchecked Sendable {
    private let stream: ByteStream

    init(_ stream: ByteStream) { self.stream = stream }

    private final class Outcome: @unchecked Sendable {
        var result: Result<[UInt8], Error>?
    }

    func read(into destination: UnsafeMutableRawBufferPointer) throws -> Int {
        if destination.isEmpty { return 0 }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        let stream = self.stream
        let max = destination.count
        Task.detached {
            do {
                outcome.result = .success(try await stream.read(max: max))
            } catch {
                outcome.result = .failure(error)
            }
            done.signal()
        }
        done.wait()
        switch outcome.result! {
        case .success(let bytes):
            let count = min(bytes.count, max)
            // A ByteStream never hands out an empty read; should one ever do, it is not unwrapped into a crash.
            if count == 0 { return 0 }
            bytes.withUnsafeBytes { source in
                destination.baseAddress!.copyMemory(from: source.baseAddress!, byteCount: count)
            }
            return count
        case .failure(let error):
            if error is StreamClosed { return 0 }
            // A stream that was closed under the read (the client cut the line) ends here as well.
            throw VncError("The connection to the VNC server was lost.", kind: .network)
        }
    }
}

final class VncReader {
    private let source: VncSource
    private let buffer: UnsafeMutableRawBufferPointer
    private var start = 0
    private var end = 0

    init(_ source: VncSource, bufferSize: Int = 64 * 1024) {
        self.source = source
        buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 16)
    }

    convenience init(bytes: [UInt8]) {
        self.init(VncMemorySource(bytes))
    }

    deinit { buffer.deallocate() }

    /// The time spent in reads of the line so far, in nanoseconds – waiting for the server, mostly. What a message took minus this is what
    /// unpacking it took.
    private(set) var waited: UInt64 = 0

    private let counter = NSLock()
    private var _bytesRead: Int64 = 0

    /// Bytes that came from the server.
    var bytesRead: Int64 { counter.withLock { _bytesRead } }

    /// The first byte of the next message; nil when the server closed the connection where a message would have begun – the one place where
    /// that is no error.
    func tryReadByte() throws -> UInt8? {
        if start == end {
            start = 0
            end = try readSource(buffer)
            if end == 0 { return nil }
        }
        let value = buffer[start]
        start += 1
        return value
    }

    func readByte() throws -> UInt8 {
        if start == end { try fill(1) }
        let value = buffer[start]
        start += 1
        return value
    }

    func readUInt16() throws -> UInt16 {
        let bytes = try take(2)
        return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
    }

    func readUInt32() throws -> UInt32 {
        let bytes = try take(4)
        return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    }

    func readInt32() throws -> Int32 { Int32(bitPattern: try readUInt32()) }

    /// The next bytes without copying them; they stay valid until the next read. For pieces of a known small size only – never for a length
    /// the server named.
    func take(_ count: Int) throws -> UnsafeRawBufferPointer {
        if end - start < count { try fill(count) }
        let bytes = UnsafeRawBufferPointer(rebasing: buffer[start..<(start + count)])
        start += count
        return bytes
    }

    func readExactly(into destination: UnsafeMutableRawBufferPointer) throws {
        var rest = destination
        while !rest.isEmpty {
            let read = try readSome(into: rest)
            rest = UnsafeMutableRawBufferPointer(rebasing: rest[read...])
        }
    }

    func readExactly(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        try bytes.withUnsafeMutableBytes { try readExactly(into: $0) }
        return bytes
    }

    /// Whatever is there, at least one byte.
    func readSome(into destination: UnsafeMutableRawBufferPointer) throws -> Int {
        if destination.isEmpty { return 0 }
        if start == end {
            if destination.count >= buffer.count {
                // A large piece (raw pixels) goes straight to where it belongs.
                let direct = try readSource(destination)
                if direct > 0 { return direct }
                throw truncated()
            }
            try fill(1)
        }

        let count = min(destination.count, end - start)
        destination.baseAddress!.copyMemory(from: buffer.baseAddress! + start, byteCount: count)
        start += count
        return count
    }

    func skip(_ count: Int64) throws {
        var count = count
        while count > 0 {
            if start == end { try fill(1) }
            let step = Int(min(count, Int64(end - start)))
            start += step
            count -= Int64(step)
        }
    }

    private func fill(_ count: Int) throws {
        if count > buffer.count {
            throw VncError("The VNC server sent a piece of data larger than the protocol allows.")
        }

        let kept = end - start
        if start > 0 && kept > 0 {
            buffer.baseAddress!.copyMemory(from: buffer.baseAddress! + start, byteCount: kept)
        }

        start = 0
        end = kept
        while end < count {
            let read = try readSource(UnsafeMutableRawBufferPointer(rebasing: buffer[end...]))
            if read == 0 { throw truncated() }
            end += read
        }
    }

    private func readSource(_ destination: UnsafeMutableRawBufferPointer) throws -> Int {
        let started = DispatchTime.now().uptimeNanoseconds
        defer { waited &+= DispatchTime.now().uptimeNanoseconds &- started }
        let read = try source.read(into: destination)
        counter.withLock { _bytesRead += Int64(read) }
        return read
    }

    private func truncated() -> VncError {
        VncError("The VNC server closed the connection in the middle of a message.", kind: .network)
    }
}

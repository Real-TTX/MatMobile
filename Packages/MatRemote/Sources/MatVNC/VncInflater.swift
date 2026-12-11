import CZlib
import Foundation

// Matgate Mat.Remote/Vnc/VncInflater.cs: one of the zlib streams of a VNC connection. Such a stream is opened once and lives as long as the
// connection: every rectangle brings the next piece of it, and what the piece unpacks to depends on all the pieces before. So the unpacker is
// kept, and is fed exactly the compressed bytes of the rectangle at hand – no byte of the message behind it.
//
// Swift: the system's zlib directly (C#: a ZLibStream over a stream of its own, the "feeder"); the compressed bytes are taken from the line as
// the unpacker asks for them, in blocks of at most `inputSize`, and never more than the rectangle has.
final class VncInflater {
    private static let inputSize = 16 * 1024

    private var stream = z_stream()
    private var open = false
    private var finished = false
    private let buffer: UnsafeMutableRawBufferPointer
    private let input: UnsafeMutableRawBufferPointer
    private var head = 0
    private var tail = 0

    // What the unpacker reads from: the reader of the current rectangle, and its compressed bytes that are still on the line.
    private var source: VncReader?
    private(set) var remaining: Int64 = 0

    /// The buffer has to hold the largest piece a decoder takes at once: a row of 16384 three-byte pixels.
    init(bufferSize: Int = 64 * 1024) {
        buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 16)
        input = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.inputSize, alignment: 16)
    }

    deinit {
        dispose()
        buffer.deallocate()
        input.deallocate()
    }

    /// A rectangle begins: the next `length` bytes from the server belong to this stream.
    func begin(_ reader: VncReader, length: Int64) {
        source = reader
        remaining = max(0, length)
        stream.avail_in = 0
        head = 0
        tail = 0
    }

    // The rectangle is drawn. The unpacker takes its input in blocks of its own size, so the last bytes of the piece – the mark that ends it – can
    // still be on the line although the decoder has all its pixels. They are part of the stream and have to go through the unpacker before the
    // next message is read; and should a server have packed more into the piece than the rectangle needed, that is thrown away here rather than
    // taken for the beginning of the next rectangle.
    func end() throws {
        head = 0
        tail = 0
        while try inflate(buffer) > 0 {}

        if remaining > 0 || stream.avail_in > 0 {
            // Nothing came out although there is input left: the stream has reached its end mark.
            throw VncError("The VNC server ended a compressed stream that has to last for the whole connection.")
        }
    }

    /// The server starts this stream anew (Tight says so in a rectangle's first byte).
    func reset() {
        dispose()
        head = 0
        tail = 0
    }

    /// Gives zlib's memory back; the next read starts a new stream.
    func dispose() {
        if open {
            inflateEnd(&stream)
            open = false
        }
        stream = z_stream()
        finished = false
    }

    func readByte() throws -> UInt8 {
        if head == tail { try fill(1) }
        let value = buffer[head]
        head += 1
        return value
    }

    /// The next unpacked bytes, valid until the next read.
    func take(_ count: Int) throws -> UnsafeRawBufferPointer {
        if tail - head < count { try fill(count) }
        let bytes = UnsafeRawBufferPointer(rebasing: buffer[head..<(head + count)])
        head += count
        return bytes
    }

    /// Exactly `count` unpacked bytes, of any length (the clipboard's text).
    func readExactly(_ count: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: count)
        try output.withUnsafeMutableBytes { target in
            var done = min(count, tail - head)
            if done > 0 {
                target.baseAddress!.copyMemory(from: buffer.baseAddress! + head, byteCount: done)
                head += done
            }
            while done < count {
                let read = try inflate(UnsafeMutableRawBufferPointer(rebasing: target[done...]))
                if read == 0 { throw VncError("The VNC server sent less compressed data than the picture needs.") }
                done += read
            }
        }
        return output
    }

    private func fill(_ count: Int) throws {
        if count > buffer.count {
            throw VncError("The VNC server sent a piece of data larger than the protocol allows.")
        }

        let kept = tail - head
        if head > 0 && kept > 0 {
            buffer.baseAddress!.copyMemory(from: buffer.baseAddress! + head, byteCount: kept)
        }

        head = 0
        tail = kept
        while tail < count {
            let read = try inflate(UnsafeMutableRawBufferPointer(rebasing: buffer[tail...]))
            if read == 0 {
                throw VncError("The VNC server sent less compressed data than the picture needs.")
            }
            tail += read
        }
    }

    /// Unpacks into `destination`: how many bytes came out; 0 when the piece has no more input or the stream has ended.
    private func inflate(_ destination: UnsafeMutableRawBufferPointer) throws -> Int {
        if destination.isEmpty || finished { return 0 }
        if !open {
            let status = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard status == Z_OK else { throw VncError("The VNC server sent compressed data that cannot be unpacked.") }
            open = true
        }

        stream.next_out = destination.baseAddress!.assumingMemoryBound(to: Bytef.self)
        stream.avail_out = UInt32(destination.count)
        defer { stream.next_out = nil }
        while true {
            if stream.avail_in == 0 && remaining > 0, let source {
                let read = try source.readSome(into: UnsafeMutableRawBufferPointer(rebasing: input[0..<Int(min(Int64(input.count), remaining))]))
                remaining -= Int64(read)
                stream.next_in = input.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_in = UInt32(read)
            }

            let inputBefore = stream.avail_in
            let status = CZlib.inflate(&stream, Z_NO_FLUSH)
            let produced = destination.count - Int(stream.avail_out)
            switch status {
            case Z_STREAM_END:
                finished = true
                return produced
            case Z_OK, Z_BUF_ERROR:
                if produced > 0 { return produced }
                if stream.avail_in == 0 && remaining == 0 { return 0 }
                if status == Z_BUF_ERROR && stream.avail_in > 0 && stream.avail_in == inputBefore {
                    // No progress although there is input and room: nothing more will come of it.
                    throw VncError("The VNC server sent compressed data that cannot be unpacked.")
                }
            default:
                throw VncError("The VNC server sent compressed data that cannot be unpacked.")
            }
        }
    }
}

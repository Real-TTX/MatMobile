import CZlib
import Foundation

/// zlib of the system. `Inflater` keeps one stream for a whole connection (VNC's ZRLE and Tight streams, RDP's are not used); `uncompress` reads
/// one RFC 1950 stream (2-byte header, Adler-32) at once – Matgate's tiles. Apple's Compression framework only knows raw deflate, so libz it is.
public final class Inflater {
    private var stream = z_stream()
    private var open = false

    public init() throws {
        let status = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ProtocolError("zlib could not start (\(status)).") }
        open = true
    }

    deinit {
        if open { inflateEnd(&stream) }
    }

    /// Feeds `input` and returns exactly `outputCount` bytes (the stream keeps what is left for the next call). Throws when the data runs short.
    public func inflate(_ input: [UInt8], outputCount: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: outputCount)
        if outputCount == 0 && input.isEmpty { return output }
        var produced = 0
        try input.withUnsafeBufferPointer { source in
            try output.withUnsafeMutableBufferPointer { target in
                stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress)
                stream.avail_in = UInt32(source.count)
                stream.next_out = target.baseAddress
                stream.avail_out = UInt32(target.count)
                while stream.avail_out > 0 {
                    let status = CZlib.inflate(&stream, Z_SYNC_FLUSH)
                    if status == Z_STREAM_END { break }
                    if status == Z_BUF_ERROR && stream.avail_in == 0 { break }
                    guard status == Z_OK else { throw ProtocolError("Compressed data could not be read (zlib \(status)).") }
                }
                produced = target.count - Int(stream.avail_out)
                stream.next_in = nil
                stream.next_out = nil
            }
        }
        guard produced == outputCount else { throw ProtocolError("Compressed data ended early (\(produced) of \(outputCount) bytes).") }
        return output
    }

    /// Feeds `input` and returns everything that comes out of it now (any length).
    public func inflateAvailable(_ input: [UInt8], chunk: Int = 65536) throws -> [UInt8] {
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: chunk)
        try input.withUnsafeBufferPointer { source in
            stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress)
            stream.avail_in = UInt32(source.count)
            repeat {
                let got: Int = try buffer.withUnsafeMutableBufferPointer { target in
                    stream.next_out = target.baseAddress
                    stream.avail_out = UInt32(target.count)
                    let status = CZlib.inflate(&stream, Z_SYNC_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                        throw ProtocolError("Compressed data could not be read (zlib \(status)).")
                    }
                    return target.count - Int(stream.avail_out)
                }
                result.append(contentsOf: buffer[0..<got])
                if got < chunk { break }
            } while true
            stream.next_in = nil
            stream.next_out = nil
        }
        return result
    }

    /// One whole zlib stream (RFC 1950) into exactly `outputCount` bytes.
    public static func uncompress(_ input: [UInt8], outputCount: Int) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: outputCount)
        var length = uLongf(outputCount)
        let status = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                CZlib.uncompress(target.baseAddress, &length, source.baseAddress, uLong(source.count))
            }
        }
        guard status == Z_OK, Int(length) == outputCount else {
            throw ProtocolError("A compressed piece could not be read (zlib \(status), \(length) of \(outputCount) bytes).")
        }
        return output
    }

    /// Compresses (tests, and VNC's extended clipboard).
    public static func compress(_ input: [UInt8], level: Int32 = Z_DEFAULT_COMPRESSION) -> [UInt8] {
        var length = compressBound(uLong(input.count))
        var output = [UInt8](repeating: 0, count: Int(length))
        let status = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                compress2(target.baseAddress, &length, source.baseAddress, uLong(source.count), level)
            }
        }
        precondition(status == Z_OK, "zlib compress failed")
        return Array(output[0..<Int(length)])
    }
}

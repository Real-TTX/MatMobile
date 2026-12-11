import CZlib
import Foundation
import MatRemoteCore
@testable import MatVNC

// Matgate tests/unit/Vnc.Tests/Support/Packet.cs: puts a message together byte by byte, the way the specification writes it down: big-endian
// numbers, and pixels in the three forms the encodings use. Colours are written 0xRRGGBB in the tests.
final class Packet {
    private(set) var bytes: [UInt8] = []

    init() {}

    var length: Int { bytes.count }

    @discardableResult func u8(_ value: Int) -> Packet {
        bytes.append(UInt8(truncatingIfNeeded: value))
        return self
    }

    @discardableResult func u16(_ value: Int) -> Packet {
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
        return self
    }

    @discardableResult func u32(_ value: UInt32) -> Packet {
        bytes.append(contentsOf: [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
        return self
    }

    @discardableResult func s32(_ value: Int32) -> Packet { u32(UInt32(bitPattern: value)) }

    @discardableResult func bytes(_ more: [UInt8]) -> Packet {
        bytes.append(contentsOf: more)
        return self
    }

    @discardableResult func bytes(_ other: Packet) -> Packet { bytes(other.bytes) }

    @discardableResult func zeros(_ count: Int) -> Packet { bytes([UInt8](repeating: 0, count: count)) }

    /// Latin-1.
    @discardableResult func text(_ text: String) -> Packet { bytes(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }

    // A pixel in the format the client sets: blue, green, red and a byte that means nothing. The filler is not zero on purpose – the client must
    // not let it through.
    @discardableResult func pixel(_ rgb: Int, filler: Int = 0x5A) -> Packet { u8(rgb).u8(rgb >> 8).u8(rgb >> 16).u8(filler) }

    /// ZRLE's short pixel: blue, green, red.
    @discardableResult func cpixel(_ rgb: Int) -> Packet { u8(rgb).u8(rgb >> 8).u8(rgb >> 16) }

    /// Tight's short pixel: red, green, blue.
    @discardableResult func tpixel(_ rgb: Int) -> Packet { u8(rgb >> 16).u8(rgb >> 8).u8(rgb) }

    /// The header of a rectangle in a FramebufferUpdate.
    @discardableResult func rectangle(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ encoding: Int32) -> Packet {
        u16(x).u16(y).u16(width).u16(height).s32(encoding)
    }

    /// Tight's length in one to three bytes.
    @discardableResult func compactLength(_ length: Int) -> Packet {
        if length < 128 { return u8(length) }
        if length < 16384 { return u8((length & 0x7F) | 0x80).u8(length >> 7) }
        return u8((length & 0x7F) | 0x80).u8(((length >> 7) & 0x7F) | 0x80).u8(length >> 14)
    }

    func reader() -> VncReader { VncReader(bytes: bytes) }
}

/// The server's end of a zlib stream that lasts for the whole connection: every call packs the next piece and returns exactly the bytes that
/// piece added to the stream.
final class Packer {
    static let fastest: Int32 = 1
    static let noCompression: Int32 = 0

    private var stream = z_stream()

    init(level: Int32 = Packer.fastest) {
        let status = deflateInit_(&stream, level, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        precondition(status == Z_OK)
    }

    deinit { deflateEnd(&stream) }

    func pack(_ data: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 65536)
        var input = data
        input.withUnsafeMutableBufferPointer { source in
            stream.next_in = source.baseAddress
            stream.avail_in = UInt32(source.count)
            // A sync flush: everything written so far can be unpacked, and the stream goes on.
            repeat {
                chunk.withUnsafeMutableBufferPointer { target in
                    stream.next_out = target.baseAddress
                    stream.avail_out = UInt32(target.count)
                    let status = deflate(&stream, Z_SYNC_FLUSH)
                    precondition(status == Z_OK || status == Z_BUF_ERROR)
                }
                output.append(contentsOf: chunk[0..<(chunk.count - Int(stream.avail_out))])
            } while stream.avail_out == 0
            stream.next_in = nil
        }
        return output
    }

    /// A zlib stream that is closed properly, as a file would be – not what a VNC server sends.
    static func finished(_ data: [UInt8]) -> [UInt8] { MatRemoteCore.Inflater.compress(data, level: fastest) }
}

/// Numbers that are the same for the same seed (C#: new Random(seed); the numbers differ, the tests do not depend on them).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 ..< upper.
    mutating func next(_ upper: Int) -> Int { upper <= 0 ? 0 : Int.random(in: 0..<upper, using: &self) }

    mutating func next(_ lower: Int, _ upper: Int) -> Int { Int.random(in: lower..<upper, using: &self) }

    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &self) } }
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

func fromHex(_ text: String) -> [UInt8] {
    var bytes: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        bytes.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return bytes
}

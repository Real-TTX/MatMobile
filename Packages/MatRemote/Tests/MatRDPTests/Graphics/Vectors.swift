import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/Vectors.cs.
//
// One test vector out of TestData: what a server sends and the picture FreeRDP's own decoder makes of it. Matgate's
// harness/vectors.c (in Matgate's repository) writes the files and says how each vector comes about. The files are
// Matgate's TestData/*.bin.br, byte for byte the same vectors, compressed with xz instead of Brotli (Foundation reads xz;
// `xz -9e`).
struct TestVector: CustomStringConvertible {
    static let bitmapKind = 1
    static let pointerKind = 2

    let name: String
    let kind: Int

    /// Bitmaps: the colour depth of the update. Pointers: the depth of the XOR mask.
    let bitsPerPixel: Int
    let compressed: Bool

    /// The size of the bitmap in the data; for a pointer its size.
    let width: Int
    let height: Int

    /// The picture without the padding a server adds to the width: what the destination rectangle of a real update would
    /// cover.
    let contentWidth: Int
    let contentHeight: Int

    /// Bitmaps: the bitmapDataStream. Pointers: the XOR mask.
    let data: [UInt8]

    /// Pointers: the AND mask.
    let mask: [UInt8]

    /// 256 entries 0xFFRRGGBB, where the depth needs a palette.
    let palette: [UInt32]?

    /// Bitmaps: BGRX, top-down, width x height. Pointers: RGBA, top-down.
    let expected: [UInt8]

    /// A second picture of the same vector: FreeRDP's own expansion of 5-6-5 (which is not bit replication), or the picture
    /// the IronRDP project expects of one of its streams.
    let reference: [UInt8]?

    /// "rle24/encoder", "planar/formats" ...: codec and how the bytes were made.
    var group: String {
        let parts = name.split(separator: "/")
        return parts.count > 1 ? "\(parts[0])/\(parts[1])" : String(parts[0])
    }

    var description: String { name }
}

enum Vectors {
    static let bitmaps: [TestVector] = load("bitmaps.bin.xz")
    static let pointers: [TestVector] = load("pointers.bin.xz")

    /// The folder of the test data next to this file (the sources are on the machine that runs the tests).
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("TestData")

    private static func load(_ file: String) -> [TestVector] {
        let url = folder.appendingPathComponent(file)
        guard let compressed = try? Data(contentsOf: url),
              let plain = try? (compressed as NSData).decompressed(using: .lzma) as Data else {
            fatalError("\(url.path) cannot be read")
        }

        let data = [UInt8](plain)
        var position = 0
        func u16() -> Int {
            defer { position += 2 }
            return Int(data[position]) | Int(data[position + 1]) << 8
        }
        func u32() -> Int {
            defer { position += 4 }
            return Int(data[position]) | Int(data[position + 1]) << 8 | Int(data[position + 2]) << 16 | Int(data[position + 3]) << 24
        }
        func bytes(_ count: Int) -> [UInt8] {
            defer { position += count }
            return Array(data[position..<(position + count)])
        }

        guard data.count >= 12, Array(data[0..<4]) == Array("MGFX".utf8) else {
            fatalError("\(file) is not a vector file")
        }

        position = 4
        guard u32() == 1 else {
            fatalError("\(file) is not a vector file")
        }

        let count = u32()
        var vectors: [TestVector] = []
        vectors.reserveCapacity(count)
        for _ in 0..<count {
            let name = String(decoding: bytes(u16()), as: UTF8.self)
            let kind = Int(data[position])
            let bitsPerPixel = Int(data[position + 1])
            let flags = Int(data[position + 2])
            position += 4
            let width = u16()
            let height = u16()
            let contentWidth = u16()
            let contentHeight = u16()
            let stream = bytes(u32())
            let mask = bytes(u32())
            var palette: [UInt32]?
            if flags & 4 != 0 {
                palette = (0..<256).map { _ in UInt32(u32()) }
            }

            let expected = bytes(u32())
            let reference = bytes(u32())
            vectors.append(TestVector(name: name, kind: kind, bitsPerPixel: bitsPerPixel, compressed: flags & 1 != 0, width: width, height: height,
                                      contentWidth: contentWidth, contentHeight: contentHeight, data: stream, mask: mask, palette: palette,
                                      expected: expected, reference: flags & 8 != 0 ? reference : nil))
        }

        if position != data.count {
            fatalError("\(file) has bytes after its last vector")
        }

        return vectors
    }
}

/// A seeded random generator (SplitMix64): the C# tests use System.Random with a seed, whose numbers no other runtime makes;
/// these tests draw from the same ranges with numbers of their own, as repeatable.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: Int) { state = UInt64(bitPattern: Int64(seed)) &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// [0, upper) like System.Random.Next(upper).
    mutating func next(_ upper: Int) -> Int { upper <= 0 ? 0 : Int.random(in: 0..<upper, using: &self) }

    /// [lower, upper) like System.Random.Next(lower, upper).
    mutating func next(_ lower: Int, _ upper: Int) -> Int { upper <= lower ? lower : Int.random(in: lower..<upper, using: &self) }

    /// Random bytes, eight from each number (debug builds are slow at one call a byte).
    mutating func bytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < count {
                var value = next()
                let chunk = min(8, count - offset)
                withUnsafeBytes(of: &value) { buffer.baseAddress!.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: chunk) }
                offset += chunk
            }
        }

        return bytes
    }
}

/// Failures found on several threads at once (the C# tests run some loops with Parallel.ForEach): the first ones are kept
/// and reported by the test on its own thread.
final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    var isEmpty: Bool { lock.withLock { messages.isEmpty } }

    func add(_ message: String) {
        lock.withLock {
            if messages.count < 20 {
                messages.append(message)
            }
        }
    }

    func report(file: StaticString = #filePath, line: UInt = #line) {
        lock.withLock {
            for message in messages {
                XCTFail(message, file: file, line: line)
            }
        }
    }
}

/// A counter for the loops on several threads.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0

    var value: Int { lock.withLock { total } }

    func add(_ amount: Int) { lock.withLock { total += amount } }
}

/// Hex of bytes as C#'s Convert.ToHexString.
func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
    bytes.map { String(format: "%02X", $0) }.joined()
}

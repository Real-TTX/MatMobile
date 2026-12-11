import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/BitmapRobustnessTests.cs.
//
// The data comes from a remote server: whatever is in it, the decoder returns true or false, never traps, never runs on
// forever and never writes a byte outside the destination rectangle.
//
// Not ported: DecodingAllocatesNothing and the allocation half of ABitmapOfImpossibleSizeCostsNoMemory, which count the
// bytes .NET's garbage collector hands out (GC.GetAllocatedBytesForCurrentThread) - Swift has no such counter. The decoders
// allocate their scan lines once per bitmap (the C# rents them from a pool); the time half of the test is here.
final class BitmapRobustnessTests: XCTestCase {
    /// Debug builds (plain `swift test`) are some twenty times slower than release ones, and cutting a vector at every
    /// length costs the square of its length: there, a vector longer than 4 KB is cut at every length of its first and
    /// last 2 KB and at every 7th length between. `swift test -c release -Xswiftc -enable-testing` cuts every vector at
    /// every length, as the C# does.
    #if DEBUG
    private static let everyLength = false
    #else
    private static let everyLength = true
    #endif

    private static func lengths(_ count: Int) -> [Int] {
        if everyLength || count <= 4096 {
            return Array(0..<count)
        }

        return Array(0..<2048) + Array(stride(from: 2048, to: count - 2048, by: 7)) + Array((count - 2048)..<count)
    }

    func testEveryVectorCutAtEveryLengthIsRefusedOrComplete() {
        let failures = Failures()
        let decodes = Counter()
        let accepted = Counter()
        let vectors = Vectors.bitmaps
        DispatchQueue.concurrentPerform(iterations: vectors.count) { index in
            let vector = vectors[index]
            let framebuffer = TestFramebuffer(vector.width + 4, vector.height + 4)
            var complete = 0
            let lengths = BitmapRobustnessTests.lengths(vector.data.count)
            vector.data.withUnsafeBytes { all in
                for length in lengths {
                    let data = UnsafeRawBufferPointer(rebasing: all[0..<length])
                    if framebuffer.decode(vector, data, 2, 2, vector.width, vector.height) {
                        // Nothing that mattered was cut off - the padding byte after raw planes, an order without pixels at
                        // the end. The picture must then be all there, drawn by this call alone.
                        let what = "\(vector.name) cut to \(length) bytes"
                        let fresh = TestFramebuffer(vector.width + 4, vector.height + 4)
                        guard fresh.decode(vector, data, 2, 2, vector.width, vector.height) else {
                            return failures.add(what + ": decoded once, not twice")
                        }

                        if let problem = fresh.pictureProblem(vector.expected, vector.width, 2, 2, vector.width, vector.height, what) {
                            return failures.add(problem)
                        }

                        complete += 1
                    }
                }
            }

            // A stray write in any of the calls is still there now.
            if let problem = framebuffer.untouchedOutsideProblem(2, 2, vector.width, vector.height, vector.name + ", cut short") {
                failures.add(problem)
            }

            decodes.add(lengths.count)
            accepted.add(complete)
        }

        failures.report()
        print("\(decodes.value) truncated streams, \(accepted.value) of them still complete")
        XCTAssertGreaterThan(decodes.value, BitmapRobustnessTests.everyLength ? 1_000_000 : 400_000)
    }

    // Valid streams with a few bytes changed, added or removed get much further into the decoders than noise does: a run
    // that is suddenly too long, a plane that ends in the middle of a line.
    func testDamagedVectorsNeverTrapAndNeverWriteOutside() {
        let failures = Failures()
        let decodes = Counter()
        let accepted = Counter()
        let vectors = Vectors.bitmaps
        DispatchQueue.concurrentPerform(iterations: vectors.count) { index in
            let vector = vectors[index]
            var random = SeededRandom(seed: index * 7919)
            let framebuffer = TestFramebuffer(vector.width + 4, vector.height + 4)
            let rounds = vector.data.count > 20000 ? 40 : 200
            var ok = 0
            for _ in 0..<rounds {
                let data = BitmapRobustnessTests.damage(vector.data, &random)
                if data.withUnsafeBytes({ framebuffer.decode(vector, $0, 2, 2, vector.width, vector.height) }) {
                    ok += 1
                }
            }

            if let problem = framebuffer.untouchedOutsideProblem(2, 2, vector.width, vector.height, vector.name + ", damaged") {
                failures.add(problem)
            }

            decodes.add(rounds)
            accepted.add(ok)
        }

        failures.report()
        print("\(decodes.value) damaged streams, \(accepted.value) of them decoded to some picture")
        XCTAssertGreaterThan(decodes.value, 300_000)
    }

    func testRandomBuffersNeverTrapAndNeverWriteOutside() {
        for (bitsPerPixel, compressed) in [(8, false), (15, false), (16, false), (24, false), (32, false), (8, true), (15, true), (16, true), (24, true),
                                           (32, true), (4, true), (1, false), (0, true)] {
            randomBuffers(bitsPerPixel, compressed)
        }
    }

    private func randomBuffers(_ bitsPerPixel: Int, _ compressed: Bool) {
        var random = SeededRandom(seed: bitsPerPixel * 2 + (compressed ? 1 : 0))
        let palette = (0..<256).map { _ in 0xFF00_0000 | UInt32(random.next(0x100_0000)) }
        let framebuffer = TestFramebuffer(96, 64)
        var accepted = 0
        let rounds = 20000
        for round in 0..<rounds {
            // Mostly small bitmaps, so that random orders have a chance to fill one; now and then anything.
            let width = random.next(8) == 0 ? random.next(1, 70000) : random.next(1, 40)
            let height = random.next(8) == 0 ? random.next(1, 70000) : random.next(1, 24)
            var data = random.bytes(random.next(4) == 0 ? random.next(0, 3000) : random.next(0, 120))
            if compressed && bitsPerPixel == 32 && !data.isEmpty && random.next(2) == 0 {
                // a format header that lets the planes begin
                data[0] &= 0x3F
            }

            let header = compressed && random.next(3) == 0
            if header && data.count >= 8 && random.next(2) == 0 {
                // a header that fits its data
                data[2] = UInt8((data.count - 8) & 0xFF)
                data[3] = UInt8((data.count - 8) >> 8)
            }

            let left = random.next(-50, 120)
            let top = random.next(-50, 90)
            let right = left + random.next(-2, 130)
            let bottom = top + random.next(-2, 100)
            let usePalette = random.next(10) != 0

            let ok = BitmapDecoder.decode(data, bitsPerPixel: bitsPerPixel, compressed: compressed, hasCompressionHeader: header, width: width,
                                          height: height, framebuffer: framebuffer.pixels, framebufferWidth: framebuffer.width,
                                          framebufferHeight: framebuffer.height, destLeft: left, destTop: top, destRight: right, destBottom: bottom,
                                          palette: usePalette ? palette : nil)
            if ok {
                accepted += 1
            }

            // Whatever was drawn lies inside the rectangle and inside the bitmap that begins at its corner.
            let what = "\(bitsPerPixel) bits, round \(round): \(width)x\(height) at (\(left), \(top))-(\(right), \(bottom))"
            if let problem = framebuffer.untouchedOutsideProblem(left, top, min(max(min(right - left + 1, width), 0), 1000),
                                                                 min(max(min(bottom - top + 1, height), 0), 1000), what) {
                return XCTFail(problem)
            }

            framebuffer.clear()
        }

        print("\(bitsPerPixel) bits, \(compressed ? "compressed" : "uncompressed"): \(rounds) random buffers, \(accepted) decoded to some picture")
        if [4, 1, 0].contains(bitsPerPixel) {
            XCTAssertEqual(accepted, 0)
        }
    }

    // The framebuffer the caller describes need not be the one it hands over: a size that does not fit the bytes is
    // refused, and one that fits is never written beyond.
    func testFramebufferSizesThatDoNotFitTheirBytesAreRefused() {
        var random = SeededRandom(seed: 4096)
        let vectors = Vectors.bitmaps.filter { $0.width <= 64 && $0.height <= 64 }
        let memoryCount = 80 * 80 * 4 + 512
        let memory = UnsafeMutableRawPointer.allocate(byteCount: memoryCount, alignment: 64)
        defer { memory.deallocate() }
        let int32Max = Int(Int32.max), int32Min = Int(Int32.min)
        let interesting = [0, 1, 2, 63, 64, 65, 79, 80, 81, 100, 1000, 65535, 65536, 1 << 20, 1 << 30, int32Max, -1, -80, int32Min]
        var refused = 0
        for round in 0..<40000 {
            let vector = vectors[random.next(vectors.count)]
            let width = random.next(3) == 0 ? interesting[random.next(interesting.count)] : random.next(0, 90)
            let height = random.next(3) == 0 ? interesting[random.next(interesting.count)] : random.next(0, 90)
            let bytes = random.next(4) == 0 ? random.next(0, 80 * 80 * 4) : 80 * 80 * 4
            let left = random.next(8) == 0 ? interesting[random.next(interesting.count)] : random.next(-70, 90)
            let top = random.next(8) == 0 ? interesting[random.next(interesting.count)] : random.next(-70, 90)
            memory.initializeMemory(as: UInt8.self, repeating: TestFramebuffer.untouched, count: memoryCount)
            let framebuffer = UnsafeMutableRawBufferPointer(start: memory + 256, count: bytes)

            // The C# adds in 32 bits (unchecked): the same right and bottom edges here.
            let right = Int(Int32(truncatingIfNeeded: left) &+ Int32(vector.width - 1))
            let bottom = Int(Int32(truncatingIfNeeded: top) &+ Int32(vector.height - 1))
            let ok = BitmapDecoder.decode(vector.data, bitsPerPixel: vector.bitsPerPixel, compressed: vector.compressed, hasCompressionHeader: false,
                                          width: vector.width, height: vector.height, framebuffer: framebuffer, framebufferWidth: width,
                                          framebufferHeight: height, destLeft: left, destTop: top, destRight: right, destBottom: bottom,
                                          palette: vector.palette)

            let what = "round \(round): \(vector.name) into \(width)x\(height) (\(bytes) bytes) at (\(left), \(top))"
            let fits = width >= 0 && height >= 0 && width * height <= bytes / 4
            let rectangle = left + vector.width - 1 >= left && left + vector.width - 1 <= int32Max && top + vector.height - 1 <= int32Max
            if rectangle && fits != ok {
                return XCTFail("\(what): \(ok)")
            }

            if !ok {
                refused += 1
            }

            if !TestFramebuffer.allEqual(memory, 256, to: TestFramebuffer.untouched) {
                return XCTFail("\(what): written before the framebuffer")
            }

            if !TestFramebuffer.allEqual(memory + 256 + bytes, memoryCount - 256 - bytes, to: TestFramebuffer.untouched) {
                return XCTFail("\(what): written after the framebuffer")
            }

            if !fits && !TestFramebuffer.allEqual(memory + 256, bytes, to: TestFramebuffer.untouched) {
                return XCTFail("\(what): a refused framebuffer was written")
            }
        }

        print("40000 framebuffers, \(refused) refused")
        XCTAssertGreaterThan(refused, 5000)
    }

    // A bitmap as large as the wire format can say costs two scan lines of memory, not a picture - and the time of the
    // pixels its data can produce.
    func testABitmapOfImpossibleSizeCostsNoMemory() {
        let framebuffer = TestFramebuffer(64, 64)

        // Background runs of the greatest length: 65535 pixels for three bytes.
        var runs = [UInt8](repeating: 0, count: 65535)
        var i = 0
        while i + 2 < runs.count {
            runs[i] = 0xF0
            runs[i + 1] = 0xFF
            runs[i + 2] = 0xFF
            i += 3
        }

        // One planar plane of long runs.
        var planes = [UInt8](repeating: 0xF2, count: 65535)
        planes[0] = 0x30

        let small = [UInt8](repeating: 0, count: 100)

        func decode(_ data: [UInt8], _ bitsPerPixel: Int, _ compressed: Bool, _ width: Int, _ height: Int) -> Bool {
            BitmapDecoder.decode(data, bitsPerPixel: bitsPerPixel, compressed: compressed, hasCompressionHeader: false, width: width, height: height,
                                 framebuffer: framebuffer.pixels, framebufferWidth: 64, framebufferHeight: 64,
                                 destLeft: 0, destTop: 0, destRight: 63, destBottom: 63)
        }

        var start = Date()
        XCTAssertFalse(decode(runs, 24, true, 65535, 65535))
        let rle = Date().timeIntervalSince(start)
        start = Date()
        XCTAssertFalse(decode(planes, 32, true, 65535, 65535))
        let planar = Date().timeIntervalSince(start)
        XCTAssertFalse(decode(small, 32, false, 65535, 65535))
        XCTAssertFalse(decode(small, 32, true, 65535, 65535))
        print("65535 x 65535: RLE \(Int(rle * 1000)) ms for 64 KB of the longest runs, planar \(Int(planar * 1000)) ms")
        framebuffer.assertGuardsIntact("impossible sizes")
    }

    private static func damage(_ data: [UInt8], _ random: inout SeededRandom) -> [UInt8] {
        var copy = data
        let changes = random.next(1, 4)
        var change = 0
        while change < changes && !copy.isEmpty {
            // Changes near the beginning matter most: headers, the first scan line.
            let position = random.next(3) == 0 ? random.next(min(copy.count, 16)) : random.next(copy.count)
            switch random.next(5) {
            case 0:
                copy[position] = UInt8(random.next(256))
            case 1:
                copy[position] ^= UInt8(1 << random.next(8))
            case 2:
                copy.remove(at: position)
            case 3:
                copy.insert(UInt8(random.next(256)), at: position)
            default:
                copy[position] = random.next(2) == 0 ? 0x00 : 0xFF
            }

            change += 1
        }

        return copy
    }
}

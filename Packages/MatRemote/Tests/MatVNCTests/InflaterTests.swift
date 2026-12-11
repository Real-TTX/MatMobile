@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/InflaterTests.cs: the zlib streams that last for a whole connection. What matters is the seam between two
// rectangles: the unpacker takes its input in blocks of its own size, so the last bytes of a rectangle's piece – its end mark – can still be on
// the line when the decoder already has all its pixels. They belong to the stream all the same; lost, the next rectangle cannot be unpacked.
final class InflaterTests: XCTestCase {
    // Pieces of every length around the sizes at which the unpacker fetches its next block (16 KB here; C#'s ZLibStream 8 KB): for some of them
    // the end mark falls behind the block the pixels came out of.
    func testAPieceWhoseEndFallsBehindWhatWasNeededKeepsTheStreamInStep() throws {
        for (from, to) in [(8100, 8300), (16280, 16480), (24480, 24680), (32660, 32860)] {
            var random = SeededRandom(from)
            for size in from..<to {
                // Not compressed at all, so the piece is as long as its data plus a few bytes.
                let packer = Packer(level: Packer.noCompression)
                let inflater = VncInflater()
                let first = random.bytes(size)
                let second = random.bytes(100)
                let firstPiece = packer.pack(first)
                let secondPiece = packer.pack(second)
                let reader = Packet().bytes(firstPiece).u8(0x77).bytes(secondPiece).u8(0x78).reader()

                inflater.begin(reader, length: Int64(firstPiece.count))
                XCTAssertEqual(try take(inflater, size), first)
                try inflater.end()
                XCTAssertEqual(try reader.readByte(), 0x77)

                inflater.begin(reader, length: Int64(secondPiece.count))
                XCTAssertEqual(try take(inflater, 100), second)
                try inflater.end()
                XCTAssertEqual(try reader.readByte(), 0x78)
            }
        }
    }

    func testManyPiecesOfAllSizesInOneStream() throws {
        var random = SeededRandom(99)
        let packer = Packer()
        let inflater = VncInflater()
        let stream = Packet()
        var pieces: [(data: [UInt8], length: Int)] = []
        for index in 0..<300 {
            // Half noise, half zeros: compressible, but not to nothing.
            let count = random.next(1, 30000)
            let data = random.bytes(count / 2) + [UInt8](repeating: 0, count: count - count / 2)
            let piece = packer.pack(data)
            pieces.append((data, piece.count))
            stream.bytes(piece).u8(index)
        }

        let reader = stream.reader()
        for (index, piece) in pieces.enumerated() {
            inflater.begin(reader, length: Int64(piece.length))
            XCTAssertEqual(try take(inflater, piece.data.count), piece.data)
            try inflater.end()
            XCTAssertEqual(try reader.readByte(), UInt8(truncatingIfNeeded: index))
        }
    }

    func testMoreThanTheDecoderTakesIsThrownAwayAndTheStreamGoesOn() throws {
        var random = SeededRandom(7)
        let packer = Packer(level: Packer.noCompression)
        let inflater = VncInflater()
        let first = random.bytes(50000)
        let second = random.bytes(300)
        let firstPiece = packer.pack(first)
        let secondPiece = packer.pack(second)
        let reader = Packet().bytes(firstPiece).u8(0x77).bytes(secondPiece).reader()

        inflater.begin(reader, length: Int64(firstPiece.count))
        XCTAssertEqual(try take(inflater, 10), Array(first[0..<10]))
        try inflater.end()
        XCTAssertEqual(try reader.readByte(), 0x77)

        inflater.begin(reader, length: Int64(secondPiece.count))
        XCTAssertEqual(try take(inflater, 300), second)
        try inflater.end()
    }

    func testAResetStartsWithANewStream() throws {
        let inflater = VncInflater()
        let data: [UInt8] = Array(1...16)
        for _ in 0..<3 {
            let packer = Packer()
            let piece = packer.pack(data)
            inflater.reset()
            inflater.begin(Packet().bytes(piece).reader(), length: Int64(piece.count))
            XCTAssertEqual(try take(inflater, data.count), data)
            try inflater.end()
        }
    }

    func testAStreamTheServerEndsCannotGoOn() throws {
        // A zlib stream that is closed properly, as a file would be – not what a VNC server sends.
        let finished = Packer.finished([UInt8](repeating: 0, count: 100))
        let inflater = VncInflater()
        let reader = Packet().bytes(finished).bytes(finished).reader()
        inflater.begin(reader, length: Int64(finished.count))
        XCTAssertEqual(try take(inflater, 100), [UInt8](repeating: 0, count: 100))
        try inflater.end()

        inflater.begin(reader, length: Int64(finished.count))
        XCTAssertThrowsError(try inflater.take(100)) { XCTAssertTrue($0 is VncError) }
    }

    func testAStreamTheServerEndsWithALotBehindItIsRefusedAtOnce() throws {
        let finished = Packer.finished([UInt8](repeating: 0, count: 100))
        let inflater = VncInflater()
        let piece = Packet().bytes(finished).zeros(20000)
        inflater.begin(piece.reader(), length: Int64(piece.length))
        XCTAssertEqual(try take(inflater, 100), [UInt8](repeating: 0, count: 100))
        XCTAssertThrowsError(try inflater.end()) { XCTAssertTrue($0 is VncError) }
    }

    func testWhatIsNoZlibDataIsRefused() {
        var random = SeededRandom(5)
        for _ in 0..<200 {
            let garbage = random.bytes(random.next(1, 500))
            let inflater = VncInflater()
            inflater.begin(Packet().bytes(garbage).reader(), length: Int64(garbage.count))

            // Noise is not a zlib stream; should it happen to begin like one, it unpacks to less than this.
            XCTAssertThrowsError(try take(inflater, 60000)) { XCTAssertTrue($0 is VncError) }
        }
    }

    func testAPieceThatIsCutOffIsRefused() {
        let packer = Packer()
        let piece = packer.pack([UInt8](repeating: 0, count: 5000))

        // The length says more than the line brings.
        let inflater = VncInflater()
        inflater.begin(Packet().bytes(Array(piece[0..<(piece.count - 3)])).reader(), length: Int64(piece.count))
        XCTAssertThrowsError(try {
            _ = try take(inflater, 5000)
            try inflater.end()
        }()) { XCTAssertTrue($0 is VncError) }
    }

    private func take(_ inflater: VncInflater, _ count: Int) throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            // In pieces of odd sizes, as a decoder takes rows and single bytes.
            let step = min(count - offset, 1 + offset % 4099)
            if step == 1 {
                data[offset] = try inflater.readByte()
            } else {
                let piece = try inflater.take(step)
                for index in 0..<step { data[offset + index] = piece[index] }
            }
            offset += step
        }
        return data
    }
}

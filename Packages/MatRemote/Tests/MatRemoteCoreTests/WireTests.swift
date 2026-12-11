import XCTest
@testable import MatRemoteCore

final class WireTests: XCTestCase {
    func testReadsWhatWasWrittenAndEndsCleanly() throws {
        let writer = WireWriter()
        writer.u8(0x03).u16(0x1234).u16be(0x1234).u32(0xDEADBEEF).u32be(7).utf16("Hi", terminate: true).utf16Field("abc", size: 6)
        var reader = WireReader(writer.bytes)
        XCTAssertEqual(try reader.u8(), 3)
        XCTAssertEqual(try reader.u16(), 0x1234)
        XCTAssertEqual(try reader.u16be(), 0x1234)
        XCTAssertEqual(try reader.u32(), 0xDEADBEEF)
        XCTAssertEqual(try reader.u32be(), 7)
        XCTAssertEqual(String(utf16LE: try reader.bytes(6)), "Hi")
        XCTAssertEqual(try reader.bytes(6), [0x61, 0, 0x62, 0, 0, 0])
        XCTAssertEqual(reader.remaining, 0)
        XCTAssertThrowsError(try reader.u8())
    }

    func testBerAndPerLengths() throws {
        var reader = WireReader([0x05, 0x81, 0xC8, 0x82, 0x01, 0x00, 0x7F, 0x80, 0x90])
        XCTAssertEqual(try reader.berLength(), 5)
        XCTAssertEqual(try reader.berLength(), 200)
        XCTAssertEqual(try reader.berLength(), 256)
        XCTAssertEqual(try reader.perLength(), 0x7F)
        XCTAssertEqual(try reader.perLength(), 0x90)
    }

    func testZlibRoundTripAndAStreamKeptAcrossPieces() throws {
        let data = (0..<10000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        let packed = Inflater.compress(data)
        XCTAssertEqual(try Inflater.uncompress(packed, outputCount: data.count), data)
        let inflater = try Inflater()
        let half = packed.count / 2
        let first = try inflater.inflateAvailable(Array(packed[0..<half]))
        let second = try inflater.inflateAvailable(Array(packed[half...]))
        XCTAssertEqual(first + second, data)
    }

    func testTheFramebufferKeepsWhatChangedAndCapsTheRectangles() {
        let fb = Framebuffer()
        fb.resize(PixelSize(width: 100, height: 50))
        XCTAssertEqual(fb.takeDirty(), [PixelRect(x: 0, y: 0, width: 100, height: 50)])
        let pixel: [UInt8] = [1, 2, 3, 0]
        pixel.withUnsafeBytes { fb.blit($0, sourceStride: 4, to: PixelRect(x: 99, y: 49, width: 1, height: 1)) }
        XCTAssertEqual(fb.takeDirty(), [PixelRect(x: 99, y: 49, width: 1, height: 1)])
        for i in 0..<40 { fb.markDirty(PixelRect(x: i, y: 0, width: 1, height: 1)) }
        let dirty = fb.takeDirty()
        XCTAssertLessThanOrEqual(dirty.count, Framebuffer.maxDirtyRects)
        XCTAssertGreaterThan(fb.varietyShare(sampleStep: 1), 0)
    }
}

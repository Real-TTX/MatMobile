import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/ChannelChunkTests.cs: static channel chunking, MS-RDPBCGR 2.2.6.1 and 3.1.5.2.
final class ChannelChunkTests: XCTestCase {
    private let first: UInt32 = 0x0000_0001
    private let last: UInt32 = 0x0000_0002
    private let showProtocol: UInt32 = 0x0000_0010
    private let compressed: UInt32 = 0x0020_0000

    private func split(_ message: [UInt8], _ chunkSize: Int, _ showProtocol: Bool = false) -> [[UInt8]] {
        var chunks: [[UInt8]] = []
        ChannelChunks.split(message, chunkSize: chunkSize, showProtocol: showProtocol) { chunks.append($0) }
        return chunks
    }

    private func chunk(_ total: UInt32, _ flags: UInt32, _ data: UInt8...) -> [UInt8] {
        B.le32(total) + B.le32(flags) + data
    }

    private func chunk(_ total: UInt32, _ flags: UInt32, bytes data: [UInt8]) -> [UInt8] {
        B.le32(total) + B.le32(flags) + data
    }

    private func pattern(_ length: Int) -> [UInt8] {
        (0..<length).map { UInt8(truncatingIfNeeded: $0 * 31 + ($0 >> 8)) }
    }

    // A message that is not disturbed by what came before it goes through in one piece.
    private func stillWorks(_ reassembler: ChannelReassembler, file: StaticString = #filePath, line: UInt = #line) {
        let message = pattern(3000)
        var result: [UInt8]?
        var complete = 0
        for chunk in split(message, 1600) {
            if let done = reassembler.add(chunk) {
                complete += 1
                result = done
            }
        }

        XCTAssertEqual(complete, 1, file: file, line: line)
        ChannelHex.same(message, result, file: file, line: line)
    }

    func testAMessageSurvivesBeingSplitAndPutTogether() {
        for size in [0, 1, 1599, 1600, 1601, 1_000_000] {
            for chunkSize in [1600, 1000, 16256, 7] {
                let message = pattern(size)
                let chunks = split(message, chunkSize)

                XCTAssertEqual(chunks.count, max(1, (size + chunkSize - 1) / chunkSize))
                for (i, chunk) in chunks.enumerated() {
                    let flags = B.read32(chunk, 4)
                    XCTAssertEqual(B.read32(chunk, 0), UInt32(size))
                    XCTAssertEqual(i == 0, flags & first != 0)
                    XCTAssertEqual(i == chunks.count - 1, flags & last != 0)
                    XCTAssertEqual(flags & ~(first | last), 0)
                    XCTAssertEqual(chunk.count - 8, i == chunks.count - 1 ? size - chunkSize * i : chunkSize)
                }

                let reassembler = ChannelReassembler()
                for (i, chunk) in chunks.enumerated() {
                    let result = reassembler.add(chunk)
                    XCTAssertEqual(result != nil, i == chunks.count - 1)
                    if let result {
                        XCTAssertEqual(result, message, "size \(size), chunks of \(chunkSize)")
                    }
                }

                stillWorks(reassembler)
            }
        }
    }

    // MS-RDPBCGR 3.1.5.2.2.1: 2,062 bytes at a chunk size of 1,000 are three Virtual Channel PDUs.
    func testSpecExampleOf2062BytesInChunksOf1000() {
        let chunks = split(pattern(2062), 1000)

        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.map { $0.count - 8 }, [1000, 1000, 62])
        XCTAssertTrue(chunks.allSatisfy { B.read32($0, 0) == 2062 })
        XCTAssertEqual(chunks.map { B.read32($0, 4) }, [first, 0, last])
    }

    // MS-RDPBCGR 4.4 Annotated Server-to-Client Virtual Channel PDU: the decrypted static virtual channel data.
    func testSpecExampleOfAVirtualChannelPdu() {
        let chunk = ChannelHex.bytes("08 00 00 00 03 00 00 00 03 00 01 00 00 00 00 00")

        let message = ChannelReassembler().add(chunk)
        ChannelHex.same("03 00 01 00 00 00 00 00", message)

        // And the other way round: the same message leaves as the same chunk.
        ChannelHex.same(chunk, ChannelBytes.single(split(message ?? [], 1600)))
    }

    func testShowProtocolIsOnEveryChunkWhenAskedAndOnNoneOtherwise() {
        XCTAssertTrue(split(pattern(5000), 1600, true).allSatisfy { B.read32($0, 4) & showProtocol == showProtocol })
        XCTAssertTrue(split(pattern(5000), 1600).allSatisfy { B.read32($0, 4) & showProtocol == 0 })
        ChannelHex.same("00 00 00 00 13 00 00 00", ChannelBytes.single(split([], 1600, true)))
    }

    func testTheChunkSizeFollowsTheServerWithinWhatTheSpecificationAllows() {
        XCTAssertEqual(ChannelChunks.chunkSize(0), 1600)
        XCTAssertEqual(ChannelChunks.chunkSize(1599), 1600)
        XCTAssertEqual(ChannelChunks.chunkSize(1600), 1600)
        XCTAssertEqual(ChannelChunks.chunkSize(8192), 8192)
        XCTAssertEqual(ChannelChunks.chunkSize(16256), 16256)
        XCTAssertEqual(ChannelChunks.chunkSize(16257), 1600)
        XCTAssertEqual(ChannelChunks.chunkSize(UInt32.max), 1600)
    }

    // C# Split_refuses_a_chunk_size_that_is_none: a chunk size of 0 is a precondition in Swift (it traps), and a null emit cannot be
    // written - not ported.

    private var brokenSequences: [(String, [[UInt8]])] {
        [
            ("shorter than the header", [[1, 0, 0, 0, 3, 0, 0]]),
            ("no bytes at all", [[]]),
            ("a last chunk without a first", [chunk(4, last, 1, 2, 3, 4)]),
            ("a middle chunk without a first", [chunk(8, 0, 1, 2, 3, 4)]),
            ("one chunk with less than it announces", [chunk(5, first | last, 1, 2, 3, 4)]),
            ("one chunk with more than it announces", [chunk(3, first | last, 1, 2, 3, 4)]),
            ("a first chunk with more than it announces", [chunk(3, first, 1, 2, 3, 4), chunk(3, last)]),
            ("more data than announced", [chunk(6, first, 1, 2, 3, 4), chunk(6, last, 5, 6, 7)]),
            ("the end before the announced length", [chunk(8, first, 1, 2, 3, 4), chunk(8, last, 5, 6)]),
            ("another length in the middle", [chunk(8, first, 1, 2, 3, 4), chunk(9, last, 5, 6, 7, 8)]),
            ("a compressed chunk", [chunk(4, first | last | compressed, 1, 2, 3, 4)]),
            ("a compressed chunk in the middle", [chunk(8, first, 1, 2, 3, 4), chunk(8, last | compressed, 5, 6, 7, 8)]),
            ("more than 64 MB", [chunk(64 * 1024 * 1024 + 1, first, 1, 2, 3, 4)]),
            ("four gigabytes", [chunk(UInt32.max, first | last, 1, 2, 3, 4)]),
        ]
    }

    func testAChunkThatDoesNotFitIsDroppedAndTheNextMessageIsWhole() {
        for (what, chunks) in brokenSequences {
            var log: [String] = []
            let reassembler = ChannelReassembler()
            reassembler.log = { log.append($0) }

            for chunk in chunks {
                XCTAssertNil(reassembler.add(chunk), what)
            }

            XCTAssertFalse(log.isEmpty, what)
            stillWorks(reassembler)
        }
    }

    func testAFirstChunkInTheMiddleOfAMessageStartsANewOne() {
        var log: [String] = []
        let reassembler = ChannelReassembler()
        reassembler.log = { log.append($0) }

        XCTAssertNil(reassembler.add(chunk(8, first, 1, 2, 3, 4)))
        XCTAssertNil(reassembler.add(chunk(6, first, 9, 8, 7)))
        let message = reassembler.add(chunk(6, last, 6, 5, 4))

        ChannelHex.same("09 08 07 06 05 04", message)
        XCTAssertEqual(log.count, 1)
    }

    // MS-RDPBCGR 3.1.5.2.2: without FIRST and LAST, and with no sequence under way, the data is complete as it is.
    func testAChunkWithoutFlagsOutsideASequenceIsAMessageWhenItsLengthSaysSo() {
        let reassembler = ChannelReassembler()

        ChannelHex.same("01 02 03 04", reassembler.add(chunk(4, 0, 1, 2, 3, 4)))
        stillWorks(reassembler)
    }

    func testSuspendAndResumeAreNotDataAndLeaveAMessageUnderWayAlone() {
        let reassembler = ChannelReassembler()

        XCTAssertNil(reassembler.add(chunk(8, first, 1, 2, 3, 4)))
        XCTAssertNil(reassembler.add(chunk(0, 0x20)))
        XCTAssertNil(reassembler.add(chunk(0, 0x40)))
        ChannelHex.same("01 02 03 04 05 06 07 08", reassembler.add(chunk(8, last, 5, 6, 7, 8)))
    }

    // C#: the bytes allocated are counted (GC.GetAllocatedBytesForCurrentThread); Swift has no such counter, so what the reassembler set
    // aside is asked instead: the capacity its buffer really has.
    func testAnAnnouncedLengthReservesNothingUntilTheBytesArrive() {
        let reassembler = ChannelReassembler()
        let chunk = self.chunk(UInt32(ChannelReassembler.maxMessageLength), first, 1)

        // A server that announces 64 MB over and over and sends a byte each time.
        for _ in 0..<100 {
            XCTAssertNil(reassembler.add(chunk))
            XCTAssertLessThanOrEqual(reassembler.reservedCapacity, 80 * 1024)  // the buffer's real capacity; C#: 80 KB a buffer
        }

        stillWorks(reassembler)
    }

    func testARefusedLengthReservesNothingAtAll() {
        let reassembler = ChannelReassembler()
        let chunk = self.chunk(UInt32.max, first | last, bytes: [UInt8](repeating: 0, count: 1600))

        for _ in 0..<1000 {
            XCTAssertNil(reassembler.add(chunk))
            XCTAssertEqual(reassembler.reservedCapacity, 0)
        }
    }

    func testAReassemblerCanBeHeldToLessThan64MB() {
        let reassembler = ChannelReassembler(maxMessageLength: 100)

        XCTAssertNotNil(reassembler.add(chunk(100, first | last, bytes: [UInt8](repeating: 0, count: 100))))
        XCTAssertNil(reassembler.add(chunk(101, first | last, bytes: [UInt8](repeating: 0, count: 101))))
        XCTAssertNotNil(reassembler.add(chunk(100, first | last, bytes: [UInt8](repeating: 0, count: 100))))
    }

    func testAFinishedMessageBelongsToTheCaller() {
        let reassembler = ChannelReassembler()
        var firstMessage: [UInt8]?
        for chunk in split(pattern(4000), 1600) {
            if let done = reassembler.add(chunk) { firstMessage = done }
        }

        let copy = firstMessage
        for chunk in split([UInt8](repeating: 0, count: 4000), 1600) {
            _ = reassembler.add(chunk)
        }

        // The second message did not land in the memory of the first (an array is a value in Swift anyway).
        ChannelHex.same(copy ?? [], firstMessage)
        ChannelHex.same(pattern(4000), firstMessage)
    }

    func testResetForgetsAMessageUnderWay() {
        let reassembler = ChannelReassembler()
        XCTAssertNil(reassembler.add(chunk(8, first, 1, 2, 3, 4)))

        reassembler.reset()

        XCTAssertNil(reassembler.add(chunk(8, last, 5, 6, 7, 8)))
        stillWorks(reassembler)
    }
}

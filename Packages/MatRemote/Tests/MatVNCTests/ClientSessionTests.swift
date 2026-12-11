import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

// Matgate tests/unit/Vnc.Tests/ClientSessionTests.cs: the whole client against a scripted server, after the handshake – what the server sends
// and what the client makes of it, and what the client sends.
final class ClientSessionTests: XCTestCase {
    private let red = 0xFF0000, green = 0x00FF00, blue = 0x0000FF, white = 0xFFFFFF

    private let cursor: Int32 = -239
    private let desktopSize: Int32 = -223
    private let lastRect: Int32 = -224
    private let extendedDesktopSize: Int32 = -308

    /// A client that is signed in to a scripted server and reads what it sends. The script begins where the handshake ends; the session ends with
    /// the script unless the script waits for the client to hang up.
    final class Session: @unchecked Sendable {
        let server: ScriptedServer
        let client: VncClient
        let handler: RecordingHandler
        let running: Task<Void, Error>

        private init(server: ScriptedServer, client: VncClient, handler: RecordingHandler, running: Task<Void, Error>) {
            self.server = server
            self.client = client
            self.handler = handler
            self.running = running
        }

        static func start(width: Int = 64, height: Int = 48, _ script: @escaping @Sendable (ServerSide) async throws -> Void) async throws -> Session {
            let server = ScriptedServer { side in
                _ = try await side.accept(width, height)
                try await script(side)
            }
            let handler = RecordingHandler()
            let client = VncClient(options: server.options(), handler: handler)
            try await within { try await client.connect() }
            return Session(server: server, client: client, handler: handler, running: Task { try await client.run() })
        }

        func frame() -> [UInt8] { client.framebuffer.snapshot().bytes }

        /// The error the session ended with (within the patience of a test), or nil.
        func ending() async -> Error? {
            let running = self.running
            return await failure { try await running.value }
        }

        /// The script has run to its end, and the client has seen the server hang up.
        func end(file: StaticString = #filePath, line: UInt = #line) async {
            await server.finish(file: file, line: line)
            let error = await ending()
            XCTAssertNil(error, "\(String(describing: error))", file: file, line: line)
        }

        func dispose() async {
            await client.dispose()
        }
    }

    private let incrementalRequest = Packet().u8(3).u8(1).u16(0).u16(0).u16(64).u16(48).bytes

    func testAnUpdateEndsUpInTheFramebufferAndTheNextOneIsAskedFor() async throws {
        let incremental = incrementalRequest
        let (red, green) = (self.red, self.green)
        let session = try await Session.start { side in
            try await side.update(1, Packet().rectangle(2, 3, 2, 1, 0).pixel(red).pixel(green))
            equal(try await side.readMessage().bytes, incremental)
        }

        await session.end()
        XCTAssertEqual(session.handler.updates, [PixelRect(x: 2, y: 3, width: 2, height: 1)])
        let expected = Picture(64, 48)
        expected[2, 3] = red
        expected[3, 3] = green
        expected.assertShown(by: session.frame(), 64, 48)
        XCTAssertEqual(session.client.rectangles(.raw), 1)
        await session.dispose()
    }

    func testAnUpdateOfSeveralRectanglesIsReportedOnceAndWhole() async throws {
        let seen = Box<[UInt8]>([])
        let release = Box(false)
        let (red, green, blue) = (self.red, self.green, self.blue)
        let session = try await Session.start { side in
            // Three rectangles, and a pause before the last one.
            try await side.send(Packet().u8(0).u8(0).u16(3)
                .rectangle(10, 10, 1, 1, 0).pixel(red)
                .rectangle(40, 5, 2, 1, 0).pixel(green).pixel(green))
            while !release.value { try await Task.sleep(for: .milliseconds(5)) }
            try await side.send(Packet().rectangle(20, 30, 1, 2, 0).pixel(blue).pixel(blue))
            _ = try await side.readMessage()
        }

        let client = session.client
        session.handler.onUpdated = { _ in seen.value = client.framebuffer.snapshot().bytes }

        // While the update is under way, nothing of it shows.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.handler.updates.count, 0)
        Picture(64, 48).assertShown(by: session.frame(), 64, 48)

        release.value = true
        await session.end()

        // One call, for the box around all three; and at the time of the call all three were there.
        XCTAssertEqual(session.handler.updates, [PixelRect(x: 10, y: 5, width: 32, height: 27)])
        let expected = Picture(64, 48)
        expected[10, 10] = red
        expected.fill(40, 5, 2, 1, green)
        expected.fill(20, 30, 1, 2, blue)
        expected.assertShown(by: seen.value, 64, 48)
        await session.dispose()
    }

    func testAnUpdateMayEndWithALastRectangleInsteadOfACount() async throws {
        let (red, blue, lastRect) = (self.red, self.blue, self.lastRect)
        let session = try await Session.start { side in
            try await side.send(Packet().u8(0).u8(0).u16(0xFFFF)
                .rectangle(1, 1, 1, 1, 0).pixel(red)
                .rectangle(0, 0, 0, 0, lastRect))
            _ = try await side.readMessage()
            try await side.update(1, Packet().rectangle(2, 2, 1, 1, 0).pixel(blue))
            _ = try await side.readMessage()
        }

        await session.end()
        XCTAssertEqual(session.handler.updates, [PixelRect(x: 1, y: 1, width: 1, height: 1), PixelRect(x: 2, y: 2, width: 1, height: 1)])
        await session.dispose()
    }

    func testEveryEncodingIsDrawn() async throws {
        let noise = Picture.noise(20, 10, seed: 80)
        let zrlePacker = Packer()
        let tightPacker = Packer()
        let (red, green, blue, white) = (self.red, self.green, self.blue, self.white)

        let raw = Packet().rectangle(0, 0, 20, 10, 0)
        SimpleDecoderTests.pixels(raw, noise)
        let tile = Packet().u8(0)
        ZrleTests.cpixels(tile, noise)
        let tight = Packet().rectangle(40, 20, 20, 10, 7).u8(0x00)
        TightTests.compressed(tight, tightPacker, TightTests.tpixels(noise))
        let all = Packet()
            .rectangle(30, 0, 20, 10, 1).u16(0).u16(0) // the first rectangle, copied
            .rectangle(0, 20, 16, 16, 2).u32(1).pixel(red).pixel(blue).u16(4).u16(4).u16(8).u16(8)
            .rectangle(20, 20, 16, 16, 5).u8(2).pixel(green)
            .rectangle(0, 37, 20, 10, 16).bytes(ZrleTests.rectangle(zrlePacker, tile))
            .bytes(tight)
            .rectangle(60, 40, 4, 8, 7).u8(0x80).tpixel(white)

        let session = try await Session.start { side in
            try await side.update(1, raw)
            _ = try await side.readMessage()
            try await side.update(6, all)
            _ = try await side.readMessage()
        }

        await session.end()
        let expected = Picture(64, 48)
        expected.draw(noise, 0, 0)
        expected.draw(noise, 30, 0)
        expected.fill(0, 20, 16, 16, red)
        expected.fill(4, 24, 8, 8, blue)
        expected.fill(20, 20, 16, 16, green)
        expected.draw(noise, 0, 37)
        expected.draw(noise, 40, 20)
        expected.fill(60, 40, 4, 8, white)
        expected.assertShown(by: session.frame(), 64, 48)
        XCTAssertEqual(session.handler.updates, [PixelRect(x: 0, y: 0, width: 20, height: 10), PixelRect(x: 0, y: 0, width: 64, height: 48)])
        XCTAssertEqual(session.client.rectangles(.raw), 1)
        XCTAssertEqual(session.client.rectangles(.copyRect), 1)
        XCTAssertEqual(session.client.rectangles(.rre), 1)
        XCTAssertEqual(session.client.rectangles(.hextile), 1)
        XCTAssertEqual(session.client.rectangles(.zrle), 1)
        XCTAssertEqual(session.client.rectangles(.tight), 2)
        await session.dispose()
    }

    func testAWholeScreenOfRawPixels() async throws {
        // 1920 x 1080: eight megabytes in one rectangle.
        let pixels = Picture.noise(1920, 1080, seed: 81).bgrx()
        let session = try await Session.start(width: 1920, height: 1080) { side in
            try await side.send(Packet().u8(0).u8(0).u16(1).rectangle(0, 0, 1920, 1080, 0))
            try await side.send(pixels)
            _ = try await side.readMessage()
        }

        await session.end()
        XCTAssertEqual(session.handler.updates, [PixelRect(x: 0, y: 0, width: 1920, height: 1080)])
        XCTAssertTrue(pixels == session.frame())
        await session.dispose()
    }

    func testANewDesktopSizeReplacesTheFramebufferAndKeepsThePicture() async throws {
        let go = Box(false)
        let (red, green, blue, desktopSize) = (self.red, self.green, self.blue, self.desktopSize)
        let session = try await Session.start { side in
            while !go.value { try await Task.sleep(for: .milliseconds(5)) }
            try await side.update(1, Packet().rectangle(0, 0, 2, 1, 0).pixel(red).pixel(green))
            _ = try await side.readMessage()

            // Larger, and then smaller than at the beginning.
            try await side.update(1, Packet().rectangle(0, 0, 80, 60, desktopSize))

            // This plain form says nothing about the picture: the client asks for all of it, in the new size.
            equal(try await side.readMessage().bytes, Packet().u8(3).u8(0).u16(0).u16(0).u16(80).u16(60).bytes)
            try await side.update(2, Packet().rectangle(79, 59, 1, 1, 0).pixel(blue).rectangle(0, 0, 1, 30, desktopSize))
            equal(try await side.readMessage().bytes, Packet().u8(3).u8(0).u16(0).u16(0).u16(1).u16(30).bytes)
        }

        let before = session.client.framebuffer.generation
        go.value = true
        await session.end()
        XCTAssertEqual(session.handler.sizes, [PixelSize(width: 80, height: 60), PixelSize(width: 1, height: 30)])
        XCTAssertEqual(session.client.width, 1)
        XCTAssertEqual(session.client.height, 30)
        XCTAssertNotEqual(before, session.client.framebuffer.generation)

        // One pixel wide: what is left of the first row is its first pixel.
        let expected = Picture(1, 30)
        expected[0, 0] = red
        expected.assertShown(by: session.frame(), 1, 30)
        await session.dispose()
    }

    func testADesktopSizeBeyondAllBoundsEndsTheSession() async throws {
        let desktopSize = self.desktopSize
        let session = try await Session.start { side in try await side.update(1, Packet().rectangle(0, 0, 40000, 100, desktopSize)) }
        let message = (await session.ending() as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("16384"), message)
        await session.dispose()
    }

    func testTheServerCanBeAskedForAnotherSizeOnceItHasToldItsScreens() async throws {
        let go = Box(false), asked = Box(false), told = Box(false)
        let (incremental, extendedDesktopSize) = (incrementalRequest, self.extendedDesktopSize)
        let session = try await Session.start { side in
            // Its layout, unasked: one screen with an id and flags of its own.
            while !go.value { try await Task.sleep(for: .milliseconds(5)) }
            try await side.update(1, Packet().rectangle(0, 0, 64, 48, extendedDesktopSize)
                .u8(1).zeros(3).u32(0x1122_3344).u16(0).u16(0).u16(64).u16(48).u32(0x0000_A005))
            equal(try await side.readMessage().bytes, incremental)
            told.value = true

            // SetDesktopSize: the size, one screen – the server's own, at 0, 0, as large as the desktop.
            let request = try await side.readMessage()
            XCTAssertEqual(request.bytes, Packet().u8(251).u8(0).u16(100).u16(70).u8(1).u8(0)
                .u32(0x1122_3344).u16(0).u16(0).u16(100).u16(70).u32(0x0000_A005).bytes)

            // "Done, as you asked."
            try await side.update(1, Packet().rectangle(1, 0, 100, 70, extendedDesktopSize)
                .u8(1).zeros(3).u32(0x5566_7788).u16(0).u16(0).u16(100).u16(70).u32(0))

            // The picture is not asked for anew (that would be answered with the layout again, for ever).
            equal(try await side.readMessage().bytes, Packet().u8(3).u8(1).u16(0).u16(0).u16(100).u16(70).bytes)
            while !asked.value { try await Task.sleep(for: .milliseconds(5)) }

            // The id the server names now is the one that comes back.
            equal(try await side.readMessage().u32(8), 0x5566_7788)
        }

        XCTAssertFalse(session.client.canResize)
        session.client.requestSize(width: 100, height: 70) // not yet: nothing is sent
        go.value = true
        try await session.handler.until("the layout") { _ in told.value }
        XCTAssertTrue(session.client.canResize)
        XCTAssertEqual(session.handler.sizes, [])

        session.client.requestSize(width: 100, height: 70)
        try await session.handler.until("the new size") { $0.sizes.count == 1 }
        XCTAssertEqual(session.handler.sizes[0], PixelSize(width: 100, height: 70))
        XCTAssertEqual(session.client.width, 100)
        XCTAssertEqual(session.client.framebuffer.size, PixelSize(width: 100, height: 70))

        session.client.requestSize(width: 50000, height: 0)
        asked.value = true
        await session.end()
        await session.dispose()
    }

    func testASizeTheServerDoesNotTakeChangesNothing() async throws {
        // Prohibited: asking again is of no use; this layout was not accepted: another one may be.
        for (status, canStillResize) in [(1, false), (3, true)] {
            let told = Box(false)
            let extendedDesktopSize = self.extendedDesktopSize
            let session = try await Session.start { side in
                try await side.update(1, Packet().rectangle(0, 0, 64, 48, extendedDesktopSize)
                    .u8(1).zeros(3).u32(7).u16(0).u16(0).u16(64).u16(48).u32(0))
                _ = try await side.readMessage()
                equal(try await side.readMessage().type, 251)

                // "No" – with a size and a layout that mean nothing.
                try await side.update(1, Packet().rectangle(1, status, 999, 999, extendedDesktopSize).u8(0).zeros(3))
                _ = try await side.readMessage()
                told.value = true
            }

            let client = session.client
            try await session.handler.until("the layout") { _ in client.canResize }
            session.client.requestSize(width: 100, height: 70)
            try await session.handler.until("the answer") { _ in told.value }
            await session.end()
            XCTAssertEqual(session.handler.sizes, [])
            XCTAssertEqual(session.client.width, 64)
            XCTAssertEqual(session.client.canResize, canStillResize)
            await session.dispose()
        }
    }

    func testThePointersShapeArrivesAsRgba() async throws {
        let (cursor, white) = (self.cursor, self.white)
        let session = try await Session.start { side in
            // 2 x 2 with the hot spot at 1, 0; the pixel at the top right is not part of the shape.
            try await side.update(1, Packet().rectangle(1, 0, 2, 2, cursor)
                .pixel(0x112233).pixel(0x445566).pixel(0x778899).pixel(0xAABBCC)
                .u8(0b1000_0000).u8(0b1100_0000))
            _ = try await side.readMessage()

            // Nothing of the shape can be seen; a shape without size; and one far too large to be a pointer.
            try await side.update(3, Packet()
                .rectangle(0, 0, 9, 1, cursor).zeros(9 * 4).u8(0).u8(0)
                .rectangle(0, 0, 0, 0, cursor)
                .rectangle(0, 0, 300, 2, cursor).zeros(300 * 2 * 4 + 38 * 2))
            _ = try await side.readMessage()

            // A hot spot outside the shape is moved into it.
            try await side.update(1, Packet().rectangle(7, 9, 1, 1, cursor).pixel(white).u8(0x80))
            _ = try await side.readMessage()
        }

        await session.end()
        let cursors = session.handler.cursors
        XCTAssertEqual(cursors.count, 4)
        guard cursors.count == 4 else { return }
        XCTAssertEqual([cursors[0].hotX, cursors[0].hotY, cursors[0].width, cursors[0].height], [1, 0, 2, 2])
        XCTAssertEqual(hex(cursors[0].rgba), "112233FF" + "44556600" + "778899FF" + "AABBCCFF")
        XCTAssertEqual([cursors[1].hotX, cursors[1].hotY, cursors[1].width, cursors[1].height, cursors[1].rgba.count], [0, 0, 0, 0, 0])
        XCTAssertEqual([cursors[2].width, cursors[2].height, cursors[2].rgba.count], [0, 0, 0])
        XCTAssertEqual([cursors[3].hotX, cursors[3].hotY, cursors[3].width, cursors[3].height], [0, 0, 1, 1])
        XCTAssertEqual(hex(cursors[3].rgba), "FFFFFFFF")

        // The pointer is not part of the picture.
        XCTAssertEqual(session.handler.updates, [])
        await session.dispose()
    }

    func testTextGoesToAndFromAServerThatOnlyKnowsLatin1() async throws {
        let copied = Box(false)
        let session = try await Session.start { side in
            try await side.send(Packet().u8(3).zeros(3).u32(16).text("Grüße\r\nvon dort\0"))
            while !copied.value { try await Task.sleep(for: .milliseconds(5)) }
            equal(try await side.readMessage().bytes, Packet().u8(6).zeros(3).u32(11).text("über\nall ?!").bytes)
        }

        try await session.handler.until("the text copied on the server") { $0.texts.count == 1 }
        XCTAssertEqual(session.handler.texts[0], "Grüße\nvon dort")
        session.client.setClipboardText("über\r\nall €!")
        copied.value = true
        await session.end()
        await session.dispose()
    }

    func testTextGoesToAndFromAServerWithTheExtendedClipboard() async throws {
        let caps: UInt32 = 1 << 24, request: UInt32 = 1 << 25, peek: UInt32 = 1 << 26, notify: UInt32 = 1 << 27, provide: UInt32 = 1 << 28
        let ready = Box(false)
        let red = self.red
        let session = try await Session.start { side in
            // What the server can do: text and rich text, every action – a size for each of the two formats.
            try await side.send(Self.extendedCutText(caps | request | peek | notify | provide | 3, Packet().u32(0).u32(0).bytes))

            // The client says what it can do: text, every action, and nothing unasked.
            equal(try await side.readMessage().bytes, Packet().u8(6).zeros(3).s32(-8).u32(0x1F00_0001).u32(0).bytes)
            ready.value = true

            // The viewer copies: "there is text" – and nothing more until somebody wants it.
            equal(try await side.readMessage().bytes, Packet().u8(6).zeros(3).s32(-4).u32(notify | 1).bytes)
            try await side.send(Self.extendedCutText(request | 1, []))
            let provided = try await side.readMessage()
            XCTAssertEqual(provided.u32(8), provide | 1)
            XCTAssertEqual(Self.unpack(Array(provided.bytes[12...])), "über\r\nall €!\0")

            // Asked again, it is still there.
            try await side.send(Self.extendedCutText(request | 1, []))
            equal(Self.unpack(Array(try await side.readMessage().bytes[12...])), "über\r\nall €!\0")

            // "What do you have?"
            try await side.send(Self.extendedCutText(peek, []))
            equal(try await side.readMessage().bytes, Packet().u8(6).zeros(3).s32(-4).u32(notify | 1).bytes)

            // Somebody copies on the server: "there is text" – the client asks for it at once.
            try await side.send(Self.extendedCutText(notify | 1, []))
            equal(try await side.readMessage().bytes, Packet().u8(6).zeros(3).s32(-4).u32(request | 1).bytes)
            let packer = Packer()
            let text = Array("von dort – drüben\r\nzweite Zeile\0".utf8)
            try await side.send(Self.extendedCutText(provide | 1, packer.pack(Packet().u32(UInt32(text.count)).bytes(text).bytes)))

            // Something that is no text is on the server's clipboard: nothing to ask for. A provide without text, and one that cannot be
            // unpacked, are passed over – the session goes on.
            try await side.send(Self.extendedCutText(notify | 2, []))
            try await side.send(Self.extendedCutText(provide | 2, packer.pack(Packet().u32(3).text("rtf").bytes)))
            try await side.send(Self.extendedCutText(provide | 1, [9, 9, 9, 9, 9]))
            try await side.update(1, Packet().rectangle(0, 0, 1, 1, 0).pixel(red))
            equal(try await side.readMessage().type, 3)
        }

        try await session.handler.until("the caps") { _ in ready.value }
        session.client.setClipboardText("über\nall €!")
        await session.end()
        XCTAssertEqual(session.handler.texts, ["von dort – drüben\nzweite Zeile"])
        XCTAssertTrue(session.client.extendedClipboard)
        await session.dispose()
    }

    func testAClipboardTextThatIsTooLongIsPassedOver() async throws {
        let session = try await Session.start { side in
            // 17 megabytes of Latin-1: more than is taken. The session goes on behind it.
            try await side.send(Packet().u8(3).zeros(3).u32(17 * 1024 * 1024))
            let chunk = [UInt8](repeating: 0, count: 1024 * 1024)
            for _ in 0..<17 { try await side.send(chunk) }
            try await side.send(Packet().u8(3).zeros(3).u32(5).text("kurz!"))
        }

        await session.end()
        XCTAssertEqual(session.handler.texts, ["kurz!"])
        await session.dispose()
    }

    func testAFenceIsAnsweredWithTheSameMark() async throws {
        let request: UInt32 = 0x8000_0000
        let session = try await Session.start { side in
            // Without "request" there is nothing to answer.
            try await side.send(Packet().u8(248).zeros(3).u32(1).u8(2).u8(0xAA).u8(0xBB))

            // BlockBefore, SyncNext and a bit nobody knows: what comes back is what the client stands for.
            try await side.send(Packet().u8(248).zeros(3).u32(request | 1 | 4 | 0x100).u8(8).text("12345678"))
            equal(try await side.readMessage().bytes, Packet().u8(248).zeros(3).u32(1).u8(8).text("12345678").bytes)

            // The dummy fence a TigerVNC server sends first: empty.
            try await side.send(Packet().u8(248).zeros(3).u32(request | 1 | 2).u8(0))
            equal(try await side.readMessage().bytes, Packet().u8(248).zeros(3).u32(3).u8(0).bytes)

            // 64 bytes are the most.
            try await side.send(Packet().u8(248).zeros(3).u32(request).u8(64).zeros(64))
            equal(try await side.readMessage().bytes.count, 73)
        }

        await session.end()
        await session.dispose()
    }

    func testAFenceLongerThanAllowedEndsTheSession() async throws {
        let session = try await Session.start { side in try await side.send(Packet().u8(248).zeros(3).u32(0).u8(65).zeros(65)) }
        let error = await session.ending()
        XCTAssertTrue(error is VncError, "\(String(describing: error))")
        await session.dispose()
    }

    func testContinuousUpdatesAreSwitchedOnWhenTheServerHasThem() async throws {
        let (red, extendedDesktopSize) = (self.red, self.extendedDesktopSize)
        let session = try await Session.start { side in
            // EndOfContinuousUpdates right at the beginning: "I can do this."
            try await side.send([150])
            equal(try await side.readMessage().bytes, Packet().u8(150).u8(1).u16(0).u16(0).u16(64).u16(48).bytes)

            // From now on updates are not asked for one by one: after this one, the next thing the client sends is the answer to the fence.
            try await side.update(1, Packet().rectangle(0, 0, 1, 1, 0).pixel(red))
            try await side.send(Packet().u8(248).zeros(3).u32(0x8000_0001).u8(1).u8(7))
            equal(try await side.readMessage().type, 248)

            // A new size: continuous updates are asked for again, for the new area.
            try await side.update(1, Packet().rectangle(0, 0, 100, 70, extendedDesktopSize)
                .u8(1).zeros(3).u32(1).u16(0).u16(0).u16(100).u16(70).u32(0))
            equal(try await side.readMessage().bytes, Packet().u8(150).u8(1).u16(0).u16(0).u16(100).u16(70).bytes)
            try await side.send(Packet().u8(248).zeros(3).u32(0x8000_0001).u8(1).u8(8))
            equal(try await side.readMessage().type, 248)

            // Said twice, it is switched on once.
            try await side.send([150])
            try await side.send(Packet().u8(248).zeros(3).u32(0x8000_0001).u8(1).u8(9))
            equal(try await side.readMessage().type, 248)
        }

        await session.end()
        XCTAssertEqual(session.handler.sizes, [PixelSize(width: 100, height: 70)])
        XCTAssertTrue(session.client.continuousUpdates)
        await session.dispose()
    }

    func testABellAndAColourMapArePassedOver() async throws {
        let red = self.red
        let session = try await Session.start { side in
            try await side.send(Packet().u8(2))
            try await side.send(Packet().u8(1).u8(0).u16(5).u16(3).zeros(18))
            try await side.send(Packet().u8(1).u8(0).u16(0).u16(0))
            try await side.update(1, Packet().rectangle(0, 0, 1, 1, 0).pixel(red))
            _ = try await side.readMessage()
        }

        await session.end()
        XCTAssertEqual(session.handler.updates.count, 1)
        await session.dispose()
    }

    func testTheServerHangingUpBetweenTwoMessagesIsTheEndAndNoError() async throws {
        let session = try await Session.start { _ in }
        await session.end()
        await session.dispose()
    }

    func testWhatCannotBeReadEndsTheSessionWithAVncError() async throws {
        let cases: [[UInt8]] = [
            [99], // a message that does not exist
            [0, 0, 0, 1, 0, 0, 0, 0, 0, 4, 0, 4, 0, 0, 0, 99], // an encoding nobody asked for
            [0, 0, 0, 1, 0, 0, 0, 0, 0, 4, 0, 4, 0xFF, 0xFF, 0xFF, 0xE0], // a JPEG quality level is no encoding
            [0, 0, 0, 1, 0, 61, 0, 0, 0, 4, 0, 4, 0, 0, 0, 0], // a rectangle beyond the right edge
            [0, 0, 0, 1, 0, 0, 0, 45, 0, 4, 0, 4, 0, 0, 0, 2], // beyond the bottom
            [0, 0, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 5],
            [0, 0, 0, 1, 0, 0, 0, 0, 0, 4, 0, 4, 0, 0, 0, 0, 1, 2, 3], // breaks off in the pixels
            [0, 0, 0, 2, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 1, 2, 3, 4], // the second rectangle is missing
            [3, 0, 0, 0, 0, 0, 0, 9, 65], // text that breaks off
            [3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFE], // an extended clipboard message too short to be one
            [248, 0, 0],
            [0],
        ]
        for sent in cases {
            let session = try await Session.start { side in try await side.send(sent) }
            let error = await session.ending()
            XCTAssertTrue(error is VncError, "\(hex(sent)): \(String(describing: error))")
            await session.server.finish()
            await session.dispose()
        }
    }

    // Whatever a server sends after the handshake: the session ends by itself, with a VncError or – when the noise happens to make sense up to its
    // last byte – without one. Nothing else comes out of run.
    func testNoiseAfterTheHandshakeEndsTheSession() async throws {
        var random = SeededRandom(31337)
        for round in 0..<150 {
            var noise = random.bytes(random.next(16, 3000))
            switch round % 3 {
            case 1:
                // The start of an update, so that the noise reaches the decoders: a few rectangles, the first one inside the desktop and in an
                // encoding that exists.
                let start: [UInt8] = [0, 0, 0, 3, 0, 1, 0, 1, 0, 30, 0, 20, 0, 0, 0, [0, 1, 2, 5, 7, 16][round / 3 % 6]]
                for index in start.indices { noise[index] = start[index] }
            case 2:
                // Small numbers get further than noise.
                for index in noise.indices { noise[index] &= 3 }
            default:
                break
            }

            let sent = noise
            let session = try await Session.start { side in try await side.send(sent) }
            let error = await session.ending()
            if let error, !(error is VncError) {
                XCTFail("Round \(round): \(error) instead of a VncError – sent \(hex(Array(noise.prefix(100))))")
            }
            await session.dispose()
        }
    }

    func testCancellingEndsTheSessionWithoutAnError() async throws {
        let server = ScriptedServer { side in
            _ = try await side.accept(64, 48)
            _ = await side.closed()
        }
        let client = VncClient(options: server.options(), handler: RecordingHandler())
        try await within { try await client.connect() }

        let running = Task { try await client.run() }
        try await Task.sleep(for: .milliseconds(200))
        let started = ContinuousClock.now
        running.cancel()
        let error = await failure { try await running.value }
        XCTAssertNil(error, "\(String(describing: error))")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        await server.finish()
        await client.dispose()
    }

    func testDisposingEndsTheSessionWithoutAnError() async throws {
        let session = try await Session.start { side in _ = await side.closed() }
        try await Task.sleep(for: .milliseconds(100))
        let client = session.client
        try await within { await client.dispose() }
        let error = await session.ending()
        XCTAssertNil(error, "\(String(describing: error))")

        // And everything is quiet afterwards.
        client.pointer(x: 1, y: 1, buttonMask: 0)
        client.key(65, down: true)
        client.setClipboardText("x")
        client.requestSize(width: 10, height: 10)
        await client.dispose()
    }

    // C#: DisposeAsync from inside a callback does not wait for itself. Here the callback calls close() – the one that never waits (dispose()
    // would wait for the read loop the callback runs on).
    func testClosingFromInsideACallbackDoesNotWaitForItself() async throws {
        let go = Box(false)
        let red = self.red
        let session = try await Session.start { side in
            while !go.value { try await Task.sleep(for: .milliseconds(5)) }
            try await side.update(1, Packet().rectangle(0, 0, 1, 1, 0).pixel(red))
            _ = await side.closed()
        }

        let client = session.client
        session.handler.onUpdated = { _ in client.close() }
        go.value = true
        let error = await session.ending()
        XCTAssertNil(error, "\(String(describing: error))")
        await session.server.finish()
        await client.dispose()
    }

    func testTheSessionRunsOnceAndOnlyAfterConnecting() async throws {
        let server = ScriptedServer { side in
            _ = try await side.accept(64, 48)
            _ = await side.closed()
        }
        let client = VncClient(options: server.options(), handler: RecordingHandler())
        let early = await failure { try await client.run() }
        XCTAssertTrue(early is VncMisuse, "\(String(describing: early))")

        // Nothing is connected: nothing is sent, and nothing fails.
        client.pointer(x: 1, y: 1, buttonMask: 0)
        client.key(65, down: true)
        client.setClipboardText("x")
        client.requestSize(width: 10, height: 10)
        XCTAssertEqual(client.framebuffer.size, .zero)

        try await within { try await client.connect() }
        let again = await failure { try await client.connect() }
        XCTAssertTrue(again is VncMisuse, "\(String(describing: again))")
        let running = Task { try await client.run() }
        try await Task.sleep(for: .milliseconds(50))
        let twice = await failure { try await client.run() }
        XCTAssertTrue(twice is VncMisuse, "\(String(describing: twice))")
        await client.dispose()
        try await within { try await running.value }
    }

    func testPointerAndKeysAreSentAsTheProtocolWantsThem() async throws {
        let go = Box(false)
        let session = try await Session.start { side in
            while !go.value { try await Task.sleep(for: .milliseconds(5)) }
            equal(try await side.readMessage().hex, "05" + "01" + "000A" + "0014")
            equal(try await side.readMessage().hex, "04" + "01" + "0000" + "0000FFE3")
            equal(try await side.readMessage().hex, "04" + "00" + "0000" + "010020AC")

            // Outside the desktop the pointer stops at its edge; only eight buttons exist.
            equal(try await side.readMessage().hex, "05" + "FF" + "0000" + "002F")
            equal(try await side.readMessage().hex, "05" + "00" + "003F" + "0000")
        }

        session.client.pointer(x: 10, y: 20, buttonMask: 1)
        session.client.key(0xFFE3, down: true)
        session.client.key(0x0100_20AC, down: false)
        session.client.pointer(x: -5, y: 99999, buttonMask: 0x1FF)
        session.client.pointer(x: Int.max, y: Int.min, buttonMask: 0)
        go.value = true
        await session.end()
        await session.dispose()
    }

    func testMessagesFromManyThreadsArriveWholeAndInTheOrderOfEachThread() async throws {
        let threads = 8, perThread = 2000
        let next = Box([Int](repeating: 0, count: 8))
        let session = try await Session.start { side in
            for _ in 0..<(threads * perThread * 2) {
                let message = try await side.readMessage()
                if message.type == 4 {
                    // The key says which thread sent it and which of its messages it is.
                    let keysym = message.u32(4)
                    let thread = Int(keysym >> 24)
                    XCTAssertEqual(next.value[thread], Int(keysym & 0xFF_FFFF))
                    next.update { $0[thread] += 1 }
                } else {
                    // A pointer event, with x and y the same.
                    XCTAssertEqual(message.type, 5)
                    XCTAssertEqual(message.u16(2), message.u16(4))
                }
            }
        }

        let client = session.client
        let workers = (0..<threads).map { thread in
            Thread {
                for index in 0..<perThread {
                    client.key(UInt32(thread) << 24 | UInt32(index), down: true)

                    // Buttons no other thread uses, so that no pointer event takes the place of another one.
                    client.pointer(x: index % 40, y: index % 40, buttonMask: thread | ((index & 0x1F) << 3))
                }
            }
        }
        for worker in workers { worker.start() }

        await session.end()
        XCTAssertEqual(next.value, [Int](repeating: perThread, count: threads))
        await session.dispose()
    }

    func testAServerThatTakesNothingDoesNotHoldTheCallerUpAndIsGivenUpInTheEnd() async throws {
        let release = Box(false)
        let session = try await Session.start { _ in
            // Reads nothing at all.
            while !release.value { try await Task.sleep(for: .milliseconds(20)) }
        }

        // Megabytes of text, again and again: every call comes back at once, whatever the server does.
        let text = String(repeating: "x", count: 8 * 1024 * 1024)
        let started = ContinuousClock.now
        for _ in 0..<12 {
            session.client.setClipboardText(text)
            for move in 0..<1000 {
                session.client.pointer(x: move % 64, y: move % 48, buttonMask: 0)
                session.client.key(65, down: true)
            }
        }

        XCTAssertLessThan(ContinuousClock.now - started, .seconds(20))
        let message = (await session.ending() as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("stopped taking input"), message)
        release.value = true
        await session.dispose()
    }

    func testTheQueuePutsAPointerEventInThePlaceOfTheOneBeforeIt() async throws {
        let queue = VncSendQueue()
        XCTAssertFalse(queue.enqueuePointer(buttons: 0, x: 1, y: 1)) // nothing is connected yet
        queue.openQueue()

        // Three moves, a button, two more moves, a key, a move: the moves in a row become the last of them.
        queue.enqueuePointer(buttons: 0, x: 1, y: 1)
        queue.enqueuePointer(buttons: 0, x: 2, y: 2)
        queue.enqueuePointer(buttons: 0, x: 3, y: 3)
        queue.enqueuePointer(buttons: 1, x: 3, y: 3)
        queue.enqueuePointer(buttons: 1, x: 4, y: 4)
        queue.enqueuePointer(buttons: 1, x: 5, y: 5)
        queue.enqueue([4, 1, 0, 0, 0, 0, 0, 65])
        queue.enqueuePointer(buttons: 1, x: 6, y: 6)

        let written = RecordingStream()
        let writing = Task { try await queue.run(written) }
        while written.bytes.count < 26 { try await Task.sleep(for: .milliseconds(10)) }

        queue.stopRunning()
        let error = await failure { try await writing.value }
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
        XCTAssertEqual(hex(written.bytes), "050000030003" + "050100050005" + "0401000000000041" + "050100060006")
    }

    // A ServerCutText in its extended form: a negative length, the flags, what belongs to the action.
    static func extendedCutText(_ flags: UInt32, _ data: [UInt8]) -> [UInt8] {
        Packet().u8(3).zeros(3).s32(-Int32(4 + data.count)).u32(flags).bytes(data).bytes
    }

    // What a server finds in a "provide": the size, and that many bytes (MatRemoteCore's zlib, not the client's own unpacker).
    static func unpack(_ packed: [UInt8]) -> String? {
        guard let plain = try? MatRemoteCore.Inflater().inflateAvailable(packed), plain.count >= 4 else { return nil }
        let size = Int(plain[0]) << 24 | Int(plain[1]) << 16 | Int(plain[2]) << 8 | Int(plain[3])
        guard plain.count >= 4 + size else { return nil }
        return String(decoding: plain[4..<(4 + size)], as: UTF8.self)
    }
}

/// A stream that keeps what is written to it (C#: a MemoryStream).
final class RecordingStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var _bytes: [UInt8] = []
    var bytes: [UInt8] { lock.withLock { _bytes } }
    func read(max: Int) async throws -> [UInt8] { throw StreamClosed() }
    func write(_ bytes: [UInt8]) async throws { lock.withLock { _bytes.append(contentsOf: bytes) } }
    func close() {}
}

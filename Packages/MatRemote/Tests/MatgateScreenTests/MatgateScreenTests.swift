import Foundation
import XCTest
@testable import MatgateScreen
import MatRemoteCore

/// The session on Matgate against a fake socket – ThixGate's MatgateTests ("the session on Matgate over a WebSocket pair") ported, with the
/// parts of the protocol the iOS backend adds (tiles before screen.ready, an ack per tile, screen.config debounced, taken, cancel).
final class MatgateScreenTests: XCTestCase {
    /// ThixGate's tile: 2 x 1 pixels, packed by .NET's ZLibStream at CompressionLevel.Fastest as Matgate's ScreenTiles.Pack does
    /// (made with `dotnet run` on 11.12.2026).
    static let pixels: [UInt8] = [1, 2, 3, 0, 4, 5, 6, 0]
    static let packed: [UInt8] = [0x78, 0x01, 0x63, 0x64, 0x62, 0x66, 0x60, 0x61, 0x65, 0x63, 0x00, 0x00, 0x00, 0x5b, 0x00, 0x16]

    // MARK: - The URL

    func testTheScreenAddressIsThixGatesWithWssForHttps() {
        let url = MatgateScreenBackend.screenURL(server: URL(string: "https://matgate.test/")!, connection: "0c000000-0000-4000-8000-000000000001",
                                                 quality: .auto, resolution: "auto", fitWidth: 1280, fitHeight: 720)
        XCTAssertEqual(url.absoluteString,
                       "wss://matgate.test/app/api/screen/0c000000-0000-4000-8000-000000000001?quality=auto&resolution=auto&fitWidth=1280&fitHeight=720")
        let plain = MatgateScreenBackend.screenURL(server: URL(string: "http://10.10.238.204:14850/base")!, connection: "abc", quality: .low,
                                                   resolution: "auto", fitWidth: -5, fitHeight: 0)
        XCTAssertEqual(plain.absoluteString, "ws://10.10.238.204:14850/base/app/api/screen/abc?quality=low&resolution=auto&fitWidth=0&fitHeight=0")
    }

    // MARK: - The wire

    func testAMessageGoesThroughTheWireAndBack() throws {
        let data: [String: ScreenJSON] = ["seq": 7, "key": true, "format": "bgrx-zlib", "name": "a \"b\"\n/c", "ratio": 1.5, "list": [1, "x", nil]]
        let message = ScreenWire.encode("screen.tiles", data, payload: [9, 8, 7])
        let decoded = try ScreenWire.decode(message)
        XCTAssertEqual(decoded, ScreenMessage(op: "screen.tiles", data: data, payload: [9, 8, 7]))
        XCTAssertEqual(decoded.data["seq"], .int(7))
        XCTAssertEqual(decoded.data["key"], .bool(true))
    }

    func testTheHeaderIsABigEndianLengthAndJsonInMatgatesOrder() throws {
        let message = ScreenWire.encode("screen.ack", ["seq": 7])
        let header = #"{"kind":"evt","op":"screen.ack","data":{"seq":7}}"#
        XCTAssertEqual(Array(message[0..<4]), [0, 0, 0, UInt8(header.utf8.count)])
        XCTAssertEqual(String(decoding: message[4...], as: UTF8.self), header)
    }

    func testAMessageOfMatgateWithIdAndNoDataIsRead() throws {
        // As screen.ready comes from the server: {"id":0,"kind":"evt","op":…} – and data may be missing.
        let header = Array(#"{"id":0,"kind":"evt","op":"screen.key"}"#.utf8)
        let length = UInt32(header.count)
        let message = [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)] + header + [1, 2]
        XCTAssertEqual(try ScreenWire.decode(message), ScreenMessage(op: "screen.key", data: [:], payload: [1, 2]))
    }

    func testBrokenMessagesAreProtocolErrors() {
        XCTAssertThrowsError(try ScreenWire.decode([0, 0, 0])) { XCTAssertEqual(($0 as? ProtocolError)?.message, "Message too short.") }
        XCTAssertThrowsError(try ScreenWire.decode([0, 0, 0, 9, 0x7B, 0x7D])) { XCTAssertEqual(($0 as? ProtocolError)?.message, "Invalid header length.") }
        XCTAssertThrowsError(try ScreenWire.decode([0, 0, 0, 1, 0x7B])) { XCTAssertEqual(($0 as? ProtocolError)?.message, "Invalid header length.") }
        XCTAssertThrowsError(try ScreenWire.decode([0xFF, 0xFF, 0xFF, 0xFF, 0x7B, 0x7D])) { XCTAssertEqual(($0 as? ProtocolError)?.message, "Invalid header length.") }
        XCTAssertThrowsError(try ScreenWire.decode([0, 0, 0, 2, 0x5B, 0x5D])) { XCTAssertEqual(($0 as? ProtocolError)?.message, "No header.") }
        XCTAssertThrowsError(try ScreenWire.decode([0, 0, 0, 2, 0x7B, 0x7B]))
    }

    func testNumbersAndFlagsAreReadAsMatgateWritesThem() throws {
        let json = try ScreenJSON.parse(Array(#"{"a":1,"b":true,"c":0,"d":2.9,"e":"x","f":9007199254740993}"#.utf8))
        let data = json.fields!
        XCTAssertEqual(data["a"], .int(1))
        XCTAssertEqual(data["b"], .bool(true))
        XCTAssertEqual(data.number("d"), 2)
        XCTAssertEqual(data.number("e"), 0)
        XCTAssertEqual(data["f"]?.integer, 9007199254740993)
        XCTAssertTrue(data.flag("a"))
        XCTAssertTrue(data.flag("b"))
        XCTAssertFalse(data.flag("c"))
        XCTAssertFalse(data.flag("missing"))
    }

    // MARK: - Tiles

    func testAZlibTileOfDotNetIsUnpackedIntoThePicture() throws {
        let framebuffer = Framebuffer()
        let outcome = try TileDecoder.apply(
            ["seq": 7, "format": "bgrx-zlib", "x": 1, "y": 1, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2],
            payload: Self.packed, to: framebuffer)
        XCTAssertEqual(outcome.resized, PixelSize(width: 4, height: 2))
        XCTAssertEqual(outcome.rect, PixelRect(x: 1, y: 1, width: 2, height: 1))
        let (size, bytes) = framebuffer.snapshot()
        XCTAssertEqual(size, PixelSize(width: 4, height: 2))
        XCTAssertEqual(Array(bytes[(4 * 4 + 4)..<(4 * 4 + 12)]), Self.pixels)
        XCTAssertEqual(Array(bytes[0..<16]), [UInt8](repeating: 0, count: 16))
    }

    func testATileOfTwoRowsLandsRowByRow() throws {
        // A 4 x 2 picture whose bytes are i*7+3; the tile is x 1..2 of both rows, packed by .NET (ZLibStream, Fastest, row by row).
        let packed: [UInt8] = [0x78, 0x01, 0x02, 0x4c, 0x5e, 0x4d, 0xd7, 0xc4, 0xda, 0xc9, 0x33, 0xa0, 0x7f, 0xda, 0xdc, 0x25, 0xab, 0x37,
                               0xed, 0x3c, 0x00, 0x00, 0x2b, 0x00, 0x06, 0xf9]
        let picture = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
        let framebuffer = Framebuffer()
        framebuffer.resize(PixelSize(width: 4, height: 2))
        _ = framebuffer.takeDirty()
        let outcome = try TileDecoder.apply(
            ["format": "bgrx-zlib", "x": 1, "y": 0, "width": 2, "height": 2, "screenWidth": 4, "screenHeight": 2], payload: packed, to: framebuffer)
        XCTAssertNil(outcome.resized)
        XCTAssertEqual(framebuffer.takeDirty(), [PixelRect(x: 1, y: 0, width: 2, height: 2)])
        let bytes = framebuffer.snapshot().bytes
        XCTAssertEqual(Array(bytes[4..<12]), Array(picture[4..<12]))
        XCTAssertEqual(Array(bytes[20..<28]), Array(picture[20..<28]))
        XCTAssertEqual(Array(bytes[0..<4]), [0, 0, 0, 0])
    }

    func testTilesThatDoNotFitAreLeftOutAndBrokenOnesThrow() throws {
        let framebuffer = Framebuffer()
        // Another format: nothing.
        XCTAssertEqual(try TileDecoder.apply(["format": "h264", "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2], payload: Self.packed,
                                             to: framebuffer), .init(rect: nil, resized: nil))
        // Outside the screen: the screen is taken, the tile is not.
        let outside = try TileDecoder.apply(["format": "bgrx-zlib", "x": 3, "y": 1, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2],
                                            payload: Self.packed, to: framebuffer)
        XCTAssertEqual(outside, .init(rect: nil, resized: PixelSize(width: 4, height: 2)))
        // Too large a screen (ThixGate's 8192): not taken.
        XCTAssertNil(TileDecoder.allocate(framebuffer, width: 8193, height: 10))
        XCTAssertEqual(framebuffer.size, PixelSize(width: 4, height: 2))
        // A payload of another size: ProtocolError, as Matgate's ScreenTiles.Unpack refuses it.
        XCTAssertThrowsError(try TileDecoder.apply(["format": "bgrx-zlib", "x": 0, "y": 0, "width": 1, "height": 1, "screenWidth": 4, "screenHeight": 2],
                                                   payload: Self.packed, to: framebuffer))
        XCTAssertThrowsError(try TileDecoder.apply(["format": "bgrx-zlib", "x": 0, "y": 0, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2],
                                                   payload: [1, 2, 3], to: framebuffer))
    }

    // MARK: - The session

    /// ThixGate's test of the session on Matgate: the login asked first, screen.ready with watchOnly, a tile acknowledged, screen.ended.
    func testMatgateAsksForThePasswordThenShowsTheScreenWatchOnly() async throws {
        let channel = FakeChannel()
        let host = RecordingHost(answer: Credentials(userName: "anna", password: "geheim"))
        let backend = MatgateScreenBackend(url: URL(string: "wss://matgate.test/app/api/screen/x")!, channel: channel)
        let connecting = Task { try await backend.connect(host: host) }

        // Matgate asks for the password first; the answer goes back to Matgate.
        channel.push("screen.auth", ["need": ["password"], "username": "anna"])
        let auth = await channel.waitForSent(1)[0]
        XCTAssertEqual(auth.op, "screen.auth")
        XCTAssertEqual(auth.data["password"], "geheim")
        XCTAssertEqual(auth.data["username"], "anna")
        XCTAssertEqual(auth.data["domain"], "")
        XCTAssertEqual(host.asked, [CredentialRequest(need: [.password], userName: "anna")])

        channel.push("screen.ready", ["width": 4, "height": 2, "watchOnly": true, "colours": 32])
        try await connecting.value
        XCTAssertTrue(backend.watchOnly)
        XCTAssertEqual(backend.colourDepth, 32)
        XCTAssertTrue(backend.capabilities.contains(.watchOnly))
        _ = try await host.waitFor("capabilities") { $0 == .capabilities(MatgateScreenBackend.capabilities(watchOnly: true)) }
        XCTAssertTrue(host.events.contains(.resized(PixelSize(width: 4, height: 2))))

        // A piece of the screen: 2 x 1 pixels at (1, 1).
        channel.push("screen.tiles", ["seq": 7, "format": "bgrx-zlib", "x": 1, "y": 1, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2],
                     payload: Self.packed)
        let ack = await channel.waitForSent(2)[1]
        XCTAssertEqual(ack, ScreenMessage(op: "screen.ack", data: ["seq": 7]))
        XCTAssertEqual(backend.framebuffer.takeDirty(), [PixelRect(x: 0, y: 0, width: 4, height: 2), PixelRect(x: 1, y: 1, width: 2, height: 1)])
        let bytes = backend.framebuffer.snapshot().bytes
        XCTAssertEqual(Array(bytes[(16 + 4)..<(16 + 12)]), Self.pixels)

        // Watching only: nothing pressed goes to Matgate (it would drop it anyway).
        backend.send(.key(scancode: 30, extended: false, keysym: 0x61, down: true))
        backend.secureAttention()
        backend.setClipboard("x", paste: true)
        backend.requestFullUpdate()
        let afterInput = await channel.waitForSent(3)
        XCTAssertEqual(afterInput[2].op, "screen.key")

        let running = Task { await backend.run() }
        channel.push("screen.ended", ["message": "Abgemeldet."])
        let reason = await running.value
        XCTAssertEqual(reason, .remoteClosed("Abgemeldet."))
        XCTAssertFalse(reason.mayReconnect)
        XCTAssertEqual(channel.messages.count, 3)
    }

    func testTilesBeforeScreenReadyMakeThePictureAndAreAcknowledged() async throws {
        let channel = FakeChannel()
        let host = RecordingHost()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
        let connecting = Task { try await backend.connect(host: host) }
        channel.push("screen.monitor", ["monitor": 0, "width": 4, "height": 2, "videoWidth": 4, "videoHeight": 2])
        channel.push("screen.tiles", ["seq": 1, "key": true, "format": "bgrx-zlib", "x": 1, "y": 1, "width": 2, "height": 1,
                                      "screenWidth": 4, "screenHeight": 2], payload: Self.packed)
        let ack = await channel.waitForSent(1)[0]
        XCTAssertEqual(ack, ScreenMessage(op: "screen.ack", data: ["seq": 1]))
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 4, height: 2))
        XCTAssertEqual(Array(backend.framebuffer.snapshot().bytes[20..<28]), Self.pixels)

        // A tile of another screen size before ready: the picture follows it.
        channel.push("screen.tiles", ["seq": 2, "key": true, "format": "bgrx-zlib", "x": 0, "y": 0, "width": 2, "height": 1,
                                      "screenWidth": 6, "screenHeight": 3], payload: Self.packed)
        _ = await channel.waitForSent(2)
        XCTAssertEqual(backend.framebuffer.size, PixelSize(width: 6, height: 3))
        XCTAssertEqual(Array(backend.framebuffer.snapshot().bytes[0..<8]), Self.pixels)

        channel.push("screen.ready", ["width": 6, "height": 3, "watchOnly": false])
        try await connecting.value
        XCTAssertFalse(backend.watchOnly)
        XCTAssertEqual(host.events.filter { if case .resized = $0 { return true } else { return false } },
                       [.resized(PixelSize(width: 4, height: 2)), .resized(PixelSize(width: 6, height: 3))])
        backend.close()
    }

    func testEveryTileIsAcknowledgedAtOnceEvenOneThatIsNotDrawn() async throws {
        let (backend, channel, _) = try await connectedBackend()
        let tile: [String: ScreenJSON] = ["format": "bgrx-zlib", "x": 1, "y": 1, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2]
        var first = tile
        first["seq"] = 41
        channel.push("screen.tiles", first, payload: Self.packed)
        var other = tile
        other["seq"] = 42
        other["format"] = "h264"
        channel.push("screen.tiles", other, payload: [1])
        var outside = tile
        outside["seq"] = 43
        outside["x"] = 3
        channel.push("screen.tiles", outside, payload: Self.packed)
        var large = tile
        large["seq"] = 9_000_000_000
        channel.push("screen.tiles", large, payload: Self.packed)
        let acks = await channel.waitForSent(4)
        XCTAssertEqual(acks.map(\.op), Array(repeating: "screen.ack", count: 4))
        XCTAssertEqual(acks.map { $0.data["seq"] }, [.int(41), .int(42), .int(43), .int(9_000_000_000)])
        backend.close()
    }

    func testABrokenTileEndsTheSessionAsABrokenConnection() async throws {
        let (backend, channel, _) = try await connectedBackend()
        let running = Task { await backend.run() }
        channel.push("screen.tiles", ["seq": 5, "format": "bgrx-zlib", "x": 0, "y": 0, "width": 2, "height": 1, "screenWidth": 4, "screenHeight": 2],
                     payload: [0x78, 0x01, 0xFF])
        let reason = await running.value
        guard case .network = reason else { return XCTFail("\(reason)") }
        XCTAssertTrue(channel.closed)
    }

    func testAnswersOfTheHostAndACancel() async throws {
        let channel = FakeChannel()
        let host = RecordingHost(answer: nil)
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
        let connecting = Task { try await backend.connect(host: host) }
        channel.push("screen.auth", ["need": ["username", "password", "domain", "other"], "username": "demo", "domain": "LAB", "failed": 1])
        let cancel = await channel.waitForSent(1)[0]
        XCTAssertEqual(cancel, ScreenMessage(op: "screen.auth", data: ["cancel": true]))
        XCTAssertEqual(host.asked, [CredentialRequest(need: [.username, .password, .domain], userName: "demo", domain: "LAB", failed: true)])

        // Matgate gives up: the connect says it was cancelled, with Matgate's words.
        channel.push("screen.error", ["message": "Login cancelled."])
        do {
            try await connecting.value
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error, ScreenError(.cancelled, "Login cancelled."))
        }
        XCTAssertTrue(channel.closed)
    }

    func testAnErrorOrAnEndBeforeReadyFailsTheConnect() async throws {
        for (op, data, expected) in [
            ("screen.error", ["message": "Connection refused"], ScreenError(.other, "Connection refused")),
            ("screen.error", [:], ScreenError(.other, "Matgate could not open the session.")),
            ("screen.ended", ["reason": "taken"], ScreenError(.other, "The session is now shown somewhere else.")),
        ] as [(String, [String: ScreenJSON], ScreenError)] {
            let channel = FakeChannel()
            let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
            channel.push(op, data)
            do {
                try await backend.connect(host: RecordingHost())
                XCTFail("connected after \(op)")
            } catch let error as ScreenError {
                XCTAssertEqual(error, expected)
            }
        }
        // The socket closes before anything came.
        let channel = FakeChannel()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
        channel.deliver(nil)
        do {
            try await backend.connect(host: RecordingHost())
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .other)
        }
        // The upgrade was refused.
        let refused = FakeChannel()
        refused.openError = WebSocketChannel.statusError(401)
        let signedOut = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: refused)
        do {
            try await signedOut.connect(host: RecordingHost())
            XCTFail("connected")
        } catch let error as ScreenError {
            XCTAssertEqual(error.kind, .signedOut)
        }
        let reason = await signedOut.run()
        XCTAssertEqual(reason, .signedOut)
    }

    func testTakenEndsWithoutReconnectingAndASocketThatBreaksMayReconnect() async throws {
        let (backend, channel, _) = try await connectedBackend()
        let running = Task { await backend.run() }
        channel.push("screen.ended", ["reason": "taken"])
        let taken = await running.value
        XCTAssertEqual(taken, .taken)
        XCTAssertFalse(taken.mayReconnect)

        let (second, secondChannel, _) = try await connectedBackend()
        secondChannel.fail(ScreenError(.network, "The connection to Matgate broke."))
        let broken = await second.run()
        guard case .network = broken else { return XCTFail("\(broken)") }
        XCTAssertTrue(broken.mayReconnect)

        let (third, thirdChannel, _) = try await connectedBackend()
        thirdChannel.deliver(nil)
        let closed = await third.run()
        XCTAssertEqual(closed, .remoteClosed(nil))
    }

    func testClosingEndsTheRunAsClosedByTheUserAndClosesTheSocket() async throws {
        let (backend, channel, _) = try await connectedBackend()
        let running = Task { await backend.run() }
        backend.close()
        let reason = await running.value
        XCTAssertEqual(reason, .userClosed)
        XCTAssertTrue(channel.closed)
        // Nothing goes out after the end.
        backend.send(.move(x: 1, y: 1))
        backend.setQuality(.low)
        XCTAssertTrue(channel.messages.isEmpty)
        let again = await backend.run()
        XCTAssertEqual(again, .userClosed)
    }

    // MARK: - To Matgate

    func testInputIsWrittenAsTheBrowserWritesIt() async throws {
        let (backend, channel, _) = try await connectedBackend()
        backend.send(.move(x: 100, y: 200))
        backend.send(.button(.right, down: true))
        backend.send(.wheel(dy: 120, dx: -240))
        backend.send(.key(scancode: 0x1D, extended: true, keysym: 0xFFE4, down: true))
        backend.send(.key(scancode: 0x10, extended: false, keysym: 0x40, down: true, altGr: true))
        backend.send(.key(scancode: 0x10, extended: false, keysym: 0x40, down: false, altGr: true))
        backend.send(.text("Grüße"))
        backend.send(.releaseAll)
        let sent = await channel.waitForSent(8)
        XCTAssertEqual(sent.map(\.op), Array(repeating: "screen.input", count: 8))
        XCTAssertEqual(sent.map(\.data), [
            ["t": "m", "x": 100, "y": 200],
            ["t": "b", "b": 2, "d": true],
            ["t": "w", "dy": 120, "dx": -240],
            ["t": "k", "s": 0x1D, "e": true, "d": true, "ks": 0xFFE4, "ag": false],
            ["t": "k", "s": 0x10, "e": false, "d": true, "ks": 0x40, "ag": true],
            // The browser: ag only with the key going down.
            ["t": "k", "s": 0x10, "e": false, "d": false, "ks": 0x40, "ag": false],
            ["t": "u", "text": "Grüße"],
            ["t": "r"],
        ])
        backend.close()
    }

    func testTheOtherMessagesToMatgate() async throws {
        let (backend, channel, _) = try await connectedBackend()
        backend.setClipboard("Hallo Welt", paste: true)
        backend.secureAttention()
        backend.requestFullUpdate()
        backend.setQuality(.fast)
        let sent = await channel.waitForSent(4)
        XCTAssertEqual(sent[0], ScreenMessage(op: "screen.clip.set", data: ["kind": "text", "paste": true], payload: Array("Hallo Welt".utf8)))
        XCTAssertEqual(sent[1], ScreenMessage(op: "screen.sas", data: [:]))
        XCTAssertEqual(sent[2], ScreenMessage(op: "screen.key", data: [:]))
        XCTAssertEqual(sent[3], ScreenMessage(op: "screen.config", data: ["quality": "fast"]))
        backend.close()
    }

    func testResizingIsSentOnceAfterTheLastChange() async throws {
        let (backend, channel, _) = try await connectedBackend()
        backend.resize(to: PixelSize(width: 800, height: 600))
        try await Task.sleep(nanoseconds: 100_000_000)
        backend.resize(to: PixelSize(width: 900, height: 700))
        try await Task.sleep(nanoseconds: 100_000_000)
        backend.resize(to: PixelSize(width: 1000, height: 750))
        XCTAssertTrue(channel.messages.isEmpty)
        let sent = await channel.waitForSent(1)
        XCTAssertEqual(sent[0], ScreenMessage(op: "screen.config", data: ["resolution": "auto", "fitWidth": 1000, "fitHeight": 750]))
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(channel.messages.count, 1)
        // The same size again: nothing to ask.
        backend.resize(to: PixelSize(width: 1000, height: 750))
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(channel.messages.count, 1)
        backend.close()
    }

    func testASizeWantedBeforeReadyGoesOnceTheSessionIsThere() async throws {
        let channel = FakeChannel()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel, fit: PixelSize(width: 1280, height: 720))
        let connecting = Task { try await backend.connect(host: RecordingHost()) }
        backend.resize(to: PixelSize(width: 1024, height: 768))
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(channel.messages.isEmpty)
        channel.push("screen.ready", ["width": 1280, "height": 720])
        try await connecting.value
        let sent = await channel.waitForSent(1)
        XCTAssertEqual(sent[0], ScreenMessage(op: "screen.config", data: ["resolution": "auto", "fitWidth": 1024, "fitHeight": 768]))
        backend.close()
    }

    /// Review 11.12.: a size held before ready, then the size of the address again – nothing is sent after screen.ready.
    func testASizeHeldBeforeReadyAndTakenBackIsNotSent() async throws {
        let channel = FakeChannel()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel, fit: PixelSize(width: 1280, height: 720))
        let connecting = Task { try await backend.connect(host: RecordingHost()) }
        backend.resize(to: PixelSize(width: 1024, height: 768))
        try await Task.sleep(nanoseconds: 600_000_000)
        backend.resize(to: PixelSize(width: 1280, height: 720))
        try await Task.sleep(nanoseconds: 600_000_000)
        channel.push("screen.ready", ["width": 1280, "height": 720])
        try await connecting.value
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(channel.messages.isEmpty, "\(channel.messages)")
        backend.close()
    }

    // MARK: - From Matgate

    func testCursorPointerStatusStatsAndClipboardBecomeEvents() async throws {
        let (backend, channel, host) = try await connectedBackend()
        let rgba: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 128, 1, 2, 3, 4, 5, 6, 7, 8]
        channel.push("screen.cursor", ["x": 1, "y": 0, "width": 2, "height": 2, "format": "rgba"], payload: rgba + [9])
        channel.push("screen.cursor", ["x": 1, "y": 0, "width": 4, "height": 4, "format": "rgba"], payload: rgba)
        channel.push("screen.cursor", ["format": "default"])
        channel.push("screen.pointer", ["visible": false, "local": true])
        channel.push("screen.pointer", ["visible": true, "local": true])
        channel.push("screen.pointer", ["x": 50, "y": 60, "server": true])
        channel.push("screen.status", ["state": "clipfailed", "message": "Kein Zugriff"])
        channel.push("screen.stats", ["fps": 19.5, "kbps": 1200, "rtt": 12, "hostRtt": 1.5, "encoder": "zlib", "agentMs": 3.5, "fpsLimit": 30])
        channel.push("screen.clip", ["kind": "text"], payload: Array("von drüben".utf8))
        channel.push("screen.clip", ["kind": "image", "format": "bmp"], payload: [1, 2])
        channel.push("screen.unknown", ["x": 1])
        _ = try await host.waitFor("clipboard") { if case .clipboardText = $0 { return true } else { return false } }
        let events = host.events.filter {
            switch $0 {
            case .resized, .capabilities: return false
            default: return true
            }
        }
        XCTAssertEqual(events, [
            .cursor(CursorImage(hotX: 1, hotY: 0, width: 2, height: 2, rgba: rgba)),
            .cursor(nil),
            .cursorHidden(true),
            .cursorHidden(false),
            .pointerMoved(x: 50, y: 60),
            .status("clipfailed", message: "Kein Zugriff"),
            .stats(SessionStats(fps: 19.5, kbps: 1200, rttMs: 12, hostRttMs: 1.5, agentMs: 3.5, encoder: "zlib", fpsLimit: 30)),
            .clipboardText("von drüben"),
        ])
        XCTAssertTrue(channel.messages.isEmpty, "nothing answered: \(channel.messages)")
        backend.close()
    }

    /// Review 11.12.: numbers C# clamps or wraps must never trap in Swift (a broken or hostile Matgate must not crash the app).
    func testHugeNumbersAreClampedAsCSharpDoesAndNeverTrap() async throws {
        let json = try ScreenJSON.parse(Array(#"{"big":1e19,"small":-1e19,"int":3000000000,"neg":-3000000000,"exact":9.223372036854775807e18}"#.utf8))
        let data = json.fields!
        XCTAssertEqual(data.number("big"), Int(Int32.max))
        XCTAssertEqual(data.number("small"), Int(Int32.min))
        XCTAssertEqual(data.number("int"), Int(Int32.max))
        XCTAssertEqual(data.number("neg"), Int(Int32.min))
        XCTAssertEqual(data["big"]?.integer, Int64.max)
        XCTAssertEqual(data["small"]?.integer, Int64.min)
        XCTAssertEqual(data["exact"]?.integer, Int64.max)

        // A tile at an absurd place, a cursor of an absurd size: left out, the session goes on.
        let (backend, channel, host) = try await connectedBackend()
        channel.push("screen.tiles", ["seq": 1e19, "format": "bgrx-zlib", "x": 1e19, "y": 0, "width": 1e19, "height": 1,
                                      "screenWidth": 4, "screenHeight": 2], payload: Self.packed)
        channel.push("screen.cursor", ["x": 0, "y": 0, "width": 3e9, "height": 3e9, "format": "rgba"], payload: [1, 2, 3, 4])
        channel.push("screen.cursor", ["x": 0, "y": 0, "width": -2147483648, "height": -2147483648, "format": "rgba"], payload: [1, 2, 3, 4])
        channel.push("screen.status", ["state": "still-here"])
        _ = try await host.waitFor("status") { if case .status("still-here", _) = $0 { return true } else { return false } }
        XCTAssertEqual(channel.messages, [ScreenMessage(op: "screen.ack", data: ["seq": .int(.max)])])
        XCTAssertFalse(host.events.contains { if case .cursor = $0 { return true } else { return false } })
        backend.close()
    }

    func testAConnectionIdIsOnePathSegment() {
        let url = MatgateScreenBackend.screenURL(server: URL(string: "https://matgate.test")!, connection: "../admin/x?y#z", quality: .auto,
                                                 resolution: "auto", fitWidth: 1, fitHeight: 1)
        XCTAssertTrue(url.absoluteString.hasPrefix("wss://matgate.test/app/api/screen/..%2Fadmin%2Fx%3Fy%23z?quality=auto"), url.absoluteString)
    }

    func testALoginCancelledEndsTheRunAsClosedByTheUser() async throws {
        let channel = FakeChannel()
        let backend = MatgateScreenBackend(url: URL(string: "ws://matgate.test/x")!, channel: channel)
        let connecting = Task { try await backend.connect(host: RecordingHost(answer: nil)) }
        channel.push("screen.auth", ["need": ["password"]])
        _ = await channel.waitForSent(1)
        channel.push("screen.error", ["message": "Login cancelled."])
        do {
            try await connecting.value
            XCTFail("connected")
        } catch {
            XCTAssertEqual(error as? ScreenError, ScreenError(.cancelled, "Login cancelled."))
        }
        let reason = await backend.run()
        XCTAssertEqual(reason, .userClosed)
    }

    // MARK: - The socket

    func testAChannelClosedBeforeItOpensNeverConnects() async {
        // Nothing listens on port 9 of 127.0.0.1; the point is that open() refuses before it even tries.
        let channel = WebSocketChannel(url: URL(string: "ws://127.0.0.1:9/app/api/screen/x")!, token: "mgd_test", timeout: .seconds(2))
        channel.close()
        do {
            try await channel.open()
            XCTFail("opened after close")
        } catch let error as ScreenError {
            XCTAssertEqual(error, ScreenError(.cancelled, "The session was closed."))
        } catch {
            XCTFail("\(error)")
        }
    }

    func testTheProbeReadsTheStatusOfARefusedUpgrade() {
        XCTAssertEqual(UpgradeProbe.parseStatus(Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)), 404)
        XCTAssertEqual(UpgradeProbe.parseStatus(Array("HTTP/1.1 401 Unauthorized\r\n".utf8)), 401)
        XCTAssertNil(UpgradeProbe.parseStatus(Array("SSH-2.0-OpenSSH\r\n".utf8)))
        XCTAssertNil(UpgradeProbe.parseStatus([]))
        let request = String(decoding: UpgradeProbe.request(url: URL(string: "ws://10.10.238.204:14850/app/api/screen/abc?quality=auto&fitWidth=1")!,
                                                            token: "mgd_test"), as: UTF8.self)
        XCTAssertTrue(request.hasPrefix("GET /app/api/screen/abc?quality=auto&fitWidth=1 HTTP/1.1\r\nHost: 10.10.238.204:14850\r\n"), request)
        XCTAssertTrue(request.contains("\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"))
        XCTAssertTrue(request.contains("\r\nAuthorization: Bearer mgd_test\r\n"))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
        XCTAssertEqual(WebSocketChannel.statusError(401).kind, .signedOut)
        XCTAssertEqual(WebSocketChannel.statusError(404).kind, .other)
        XCTAssertEqual(WebSocketChannel.statusError(429).kind, .other)
        XCTAssertEqual(WebSocketChannel.statusError(502).kind, .network)
    }
}

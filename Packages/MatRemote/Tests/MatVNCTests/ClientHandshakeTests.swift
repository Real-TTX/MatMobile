import CryptoKit
import Foundation
import MatRemoteCore
@testable import MatVNC
import XCTest

/// The error an operation ends with (within the patience of a test), or nil.
func failure(_ operation: @escaping @Sendable () async throws -> Void) async -> Error? {
    do {
        try await within { try await operation() }
        return nil
    } catch {
        return error
    }
}

func asked(_ pairs: (Bool, Bool)...) -> [RecordingHandler.Asked] {
    pairs.map { RecordingHandler.Asked(needUsername: $0.0, failed: $0.1) }
}

// Matgate tests/unit/Vnc.Tests/ClientHandshakeTests.cs: the whole client against a scripted server, from the first byte to the three messages
// every session begins with.
final class ClientHandshakeTests: XCTestCase {
    static let defaultEncodings: [Int32] = [
        7, 16, 1, 5, 2, 0, // Tight, ZRLE, CopyRect, Hextile, RRE, Raw
        -254, // compression level 2
        -239, -223, -308, -224, -313, -312, // cursor, desktop size, extended desktop size, last rectangle, continuous updates, fence
        Int32(bitPattern: 0xC0A1_E5CE), // extended clipboard
    ]

    func testConnectsWithoutAPasswordAndSetsTheSessionUp() async throws {
        let encodings = Box<[Int32]>([])
        let server = ScriptedServer { side in
            encodings.value = try await side.accept(640, 480, "Schreibtisch – täglich")
        }

        let handler = RecordingHandler()
        let client = VncClient(options: server.options(), handler: handler)
        try await within { try await client.connect() }
        await server.finish()

        XCTAssertEqual(client.width, 640)
        XCTAssertEqual(client.height, 480)
        XCTAssertEqual(client.name, "Schreibtisch – täglich")
        XCTAssertEqual(encodings.value, Self.defaultEncodings)
        XCTAssertFalse(client.canResize)
        XCTAssertEqual(handler.asked, [])

        // Black, opaque, and of the size the server named.
        Picture(640, 480).assertShown(by: client.framebuffer)
        await client.dispose()
    }

    func testNamesOnlyTheEncodingsItWasToldTo() async throws {
        let encodings = Box<[Int32]>([])
        let server = ScriptedServer { side in encodings.value = try await side.accept(64, 48) }
        let client = VncClient(options: server.options(encodings: [.hextile, .raw, .hextile]), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertEqual(encodings.value, [5, 0] + Self.defaultEncodings[6...])
        await client.dispose()
    }

    func testSpeaksTheVersionTheServerHas() async throws {
        let cases = [
            ("RFB 003.008\n", "RFB 003.008\n"),
            ("RFB 003.889\n", "RFB 003.008\n"), // Apple
            ("RFB 004.001\n", "RFB 003.008\n"), // RealVNC
            ("RFB 005.000\n", "RFB 003.008\n"),
            ("RFB 003.007\n", "RFB 003.007\n"),
            ("RFB 003.003\n", "RFB 003.003\n"),
            ("RFB 003.005\n", "RFB 003.003\n"), // a version that does not exist is the oldest one
            ("RFB 003.006\n", "RFB 003.003\n"),
        ]
        for (greeting, expected) in cases {
            let answer = Box("")
            let server = ScriptedServer { side in
                answer.value = try await side.greet(greeting)
                if expected.hasSuffix("3\n") {
                    // 3.3: the server names the type, and that is that.
                    try await side.send(Packet().u32(1))
                } else {
                    equal(try await side.offer(1), 1)
                    if expected.hasSuffix("8\n") {
                        // Only 3.8 has a result where there was nothing to check.
                        try await side.result(0)
                    }
                }
                try await side.initialise(32, 16)
                _ = try await side.readSetup(32, 16)
            }

            let client = VncClient(options: server.options(), handler: RecordingHandler())
            try await within { try await client.connect() }
            await server.finish()
            XCTAssertEqual(answer.value, expected, greeting)
            XCTAssertEqual(client.width, 32)
            await client.dispose()
        }
    }

    func testSomethingThatIsNoVncServerIsToldApart() async throws {
        for greeting in ["HTTP/1.1 400 ", "RFB 003.008 ", "RFB 0o3.008\n", "RFB 002.002\n", "RFB 003.002\n", "SSH-2.0-Open"] {
            let server = ScriptedServer { side in
                try await side.send(Array(greeting.utf8))
                _ = await side.closed()
            }
            let client = VncClient(options: server.options(), handler: RecordingHandler())
            let error = await failure { try await client.connect() }
            XCTAssertTrue(error is VncError, "\(greeting): \(String(describing: error))")
        }
    }

    func testSignsInWithThePasswordOfTheOptions() async throws {
        let accepted = Box(false)
        let server = ScriptedServer { side in
            _ = try await side.greet()

            // Both are offered: the password is taken, not the open door.
            equal(try await side.offer(1, 2), 2)
            accepted.value = try await side.challenge("geheim12")
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let handler = RecordingHandler()
        let client = VncClient(options: server.options(password: "geheim12-und-mehr"), handler: handler)
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertTrue(accepted.value)
        XCTAssertEqual(handler.asked, [])
        await client.dispose()
    }

    func testSignsInWithAPasswordAtAServerOfTheOldestVersion() async throws {
        let accepted = Box(false)
        let server = ScriptedServer { side in
            _ = try await side.greet("RFB 003.003\n")
            try await side.send(Packet().u32(2))
            accepted.value = try await side.challenge("alt")
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let client = VncClient(options: server.options(password: "alt"), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertTrue(accepted.value)
        await client.dispose()
    }

    func testAsksForAPasswordTheOptionsDoNotCarry() async throws {
        let accepted = Box(false)
        let server = ScriptedServer { side in
            _ = try await side.greet()
            equal(try await side.offer(2), 2)
            accepted.value = try await side.challenge("gefragt")
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let handler = RecordingHandler()
        handler.answer = { _, _ in VncCredentials(username: nil, password: "gefragt") }
        let client = VncClient(options: server.options(), handler: handler)
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertTrue(accepted.value)
        XCTAssertEqual(handler.asked, asked((false, false)))
        XCTAssertEqual(server.connections, 1)
        await client.dispose()
    }

    func testGivesUpWhenNobodyHasAPassword() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(2)
            try await side.send([UInt8](repeating: 0, count: 16))
            isTrue(await side.closed())
        }

        let handler = RecordingHandler()
        let client = VncClient(options: server.options(), handler: handler)
        let error = await failure { try await client.connect() }
        XCTAssertEqual((error as? VncError)?.message, "The VNC server asks for a password, and none was given.")
        XCTAssertEqual(handler.asked, asked((false, false)))
        await server.finish()
    }

    func testARefusedPasswordIsAskedForAgainOnANewConnection() async throws {
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            equal(try await side.offer(2), 2)
            if try await side.challenge("richtig") {
                try await side.result(0)
                try await side.initialise(32, 16)
                _ = try await side.readSetup(32, 16)
                XCTAssertEqual(connection, 1)
            } else {
                // A server says why (3.8) and hangs up.
                try await side.result(1, "Authentication failed")
                XCTAssertEqual(connection, 0)
            }
        })

        let handler = RecordingHandler()
        handler.answer = { _, _ in VncCredentials(username: nil, password: "richtig") }
        let client = VncClient(options: server.options(password: "falsch"), handler: handler)
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertEqual(handler.asked, asked((false, true)))
        XCTAssertEqual(server.connections, 2)
        await client.dispose()
    }

    func testAfterThreeRefusalsThePasswordWasRefused() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(2)
            _ = try await side.challenge("nie")
            try await side.result(1, "Authentication failed")
        }

        let handler = RecordingHandler()
        handler.answer = { _, _ in VncCredentials(username: nil, password: "wieder falsch") }
        let client = VncClient(options: server.options(password: "falsch"), handler: handler)
        let error = await failure { try await client.connect() }
        XCTAssertEqual(error as? VncError, VncError("The password was refused.", kind: .logonFailure))

        // Three attempts: the password of the options, and two more the handler was asked for.
        XCTAssertEqual(handler.asked, asked((false, true), (false, true)))
        XCTAssertEqual(server.connections, 3)
        await server.finish()
    }

    func testThePasswordWasRefusedWhenTheHandlerHasNoOther() async throws {
        for version in ["RFB 003.008\n", "RFB 003.007\n"] { // 3.7 gives no reason
            let server = ScriptedServer { side in
                _ = try await side.greet(version)
                _ = try await side.offer(2)
                _ = try await side.challenge("nie")
                try await side.result(1, version.contains("008") ? "Authentication failed" : nil)
            }

            let handler = RecordingHandler()
            let client = VncClient(options: server.options(password: "falsch"), handler: handler)
            let error = await failure { try await client.connect() }
            XCTAssertEqual((error as? VncError)?.message, "The password was refused.")
            XCTAssertEqual(handler.asked, asked((false, true)))
            XCTAssertEqual(server.connections, 1)
            await server.finish()
        }
    }

    func testAServerThatDidNotWaitForThePasswordIsCalledAgain() async throws {
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            _ = try await side.offer(2)
            if connection == 0 {
                // Hangs up while the person is still typing.
                return
            }

            isTrue(try await side.challenge("getippt"))
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        })

        let handler = RecordingHandler()
        handler.answer = { _, _ in
            try? await Task.sleep(for: .milliseconds(300))
            return VncCredentials(username: nil, password: "getippt")
        }

        let client = VncClient(options: server.options(), handler: handler)
        try await within { try await client.connect() }
        await server.finish()

        // Asked once – the second connection is made with what is known by then.
        XCTAssertEqual(handler.asked, asked((false, false)))
        XCTAssertEqual(server.connections, 2)
        await client.dispose()
    }

    func testAServerThatRefusesEverybodySaysWhy() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            try await side.send(Packet().u8(0).u32(26).text("Too many security failures"))
        }

        let client = VncClient(options: server.options(password: "x"), handler: RecordingHandler())
        let error = await failure { try await client.connect() }
        XCTAssertTrue((error as? VncError)?.message.contains("Too many security failures.") == true, "\(String(describing: error))")
        await server.finish()
    }

    func testARefusalWithoutAPasswordIsNoWrongPassword() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(1)
            try await side.result(1, "The desktop is in use")
        }

        let handler = RecordingHandler()
        let client = VncClient(options: server.options(), handler: handler)
        let error = await failure { try await client.connect() }
        XCTAssertTrue((error as? VncError)?.message.contains("The desktop is in use.") == true, "\(String(describing: error))")
        XCTAssertEqual(handler.asked, [])
        await server.finish()
    }

    func testNothingUsableAmongTheWaysInIsSaidSo() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            try await side.send(Packet().u8(3).u8(5).u8(129).u8(16))
            isTrue(await side.closed())
        }

        let client = VncClient(options: server.options(password: "x"), handler: RecordingHandler())
        let message = (await failure { try await client.connect() } as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("offers no way of signing in that MatGate knows"), message)
        XCTAssertTrue(message.contains("(129)"), message)
        await server.finish()
    }

    func testSignsInWithUserNameAndPasswordThroughVeNCryptPlain() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            equal(try await side.offer(19, 2), 19)
            try await Self.veNCrypt(side, expected: 256, 256, 258, 2)
            let lengths = try await side.read(8)
            equal(String(decoding: try await side.read(Int(ClientMessage(type: 0, bytes: lengths).u32(0))), as: UTF8.self), "jörg")
            equal(String(decoding: try await side.read(Int(ClientMessage(type: 0, bytes: lengths).u32(4))), as: UTF8.self), "pass wört")
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let client = VncClient(options: server.options(username: "jörg", password: "pass wört"), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        await client.dispose()
    }

    func testTakesTheVncPasswordInsideVeNCryptWhereTheEncryptedWaysNeedNoCertificate() async throws {
        // What a TigerVNC server offers when nothing was configured: TLSVnc and VncAuth.
        let server = ScriptedServer { side in
            _ = try await side.greet()
            equal(try await side.offer(19, 2), 19)
            try await Self.veNCrypt(side, expected: 2, 258, 2)
            isTrue(try await side.challenge("kennwort"))
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let client = VncClient(options: server.options(password: "kennwort"), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertEqual(server.connections, 1)
        await client.dispose()
    }

    func testConnectsAgainWithoutVeNCryptWhenItHasNothingToOffer() async throws {
        // A server that keeps the plain ways out of its VeNCrypt list (Vino does).
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            if connection == 0 {
                equal(try await side.offer(19, 2), 19)
                try await side.send(Packet().u8(0).u8(2))
                equal(try await side.read(2), [0, 2])
                try await side.send(Packet().u8(0).u8(2).u32(257).u32(258))
                isTrue(await side.closed())
                return
            }

            equal(try await side.offer(19, 2), 2)
            isTrue(try await side.challenge("kennwort"))
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        })

        let client = VncClient(options: server.options(password: "kennwort"), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        XCTAssertEqual(server.connections, 2)
        await client.dispose()
    }

    func testVeNCryptWithNothingUsableAndNothingBesidesIsSaidSo() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            equal(try await side.offer(19, 5), 19)
            try await side.send(Packet().u8(0).u8(2))
            _ = try await side.read(2)
            try await side.send(Packet().u8(0).u8(3).u32(257).u32(258).u32(263))
            isTrue(await side.closed())
        }

        let client = VncClient(options: server.options(password: "kennwort"), handler: RecordingHandler())
        let message = (await failure { try await client.connect() } as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("within VeNCrypt"), message)
        XCTAssertTrue(message.contains("(258)"), message)
        XCTAssertEqual(server.connections, 1)
        await server.finish()
    }

    // C#: TLS on the same connection after the "go ahead". Here (see VncClient+Handshake): the first, plain connection ends when VeNCrypt with a
    // certificate is the choice, and a second one, opened ready for TLS, goes through the same steps and starts TLS – the certificate goes to
    // the check of the options (the host's trust). The in-memory pair does not encrypt (that is NetworkTransport's), it runs the check.
    func testSignsInOverTlsWithACertificate() async throws {
        for (subtype, username, password) in [(260, nil, nil), (261, nil, "kennwort"), (262, "anna", "kennwort")] as [(Int, String?, String?)] {
            let checked = Box<[CertificateInfo]>([])
            let server = ScriptedServer(numbered: { side, connection in
                _ = try await side.greet()
                equal(try await side.offer(2, 19, 1), 19)
                try await Self.veNCryptList(side, subtype, 258, subtype, 2)
                if connection == 0 {
                    // The plain connection is left before the sub-type.
                    isTrue(await side.closed())
                    return
                }
                equal(ClientMessage(type: 0, bytes: try await side.read(4)).u32(0), UInt32(subtype))

                // "Go ahead", and TLS from here on.
                try await side.send([1])
                isTrue(try await side.tlsStarted())

                if subtype == 261 {
                    isTrue(try await side.challenge(password!))
                } else if subtype == 262 {
                    let lengths = ClientMessage(type: 0, bytes: try await side.read(8))
                    equal(String(decoding: try await side.read(Int(lengths.u32(0))), as: UTF8.self), username)
                    equal(String(decoding: try await side.read(Int(lengths.u32(4))), as: UTF8.self), password)
                }

                try await side.result(0)
                try await side.initialise(48, 32)
                _ = try await side.readSetup(48, 32)

                // The session itself runs on the same connection.
                try await side.update(1, Packet().rectangle(0, 0, 1, 1, 0).pixel(0x123456))
                _ = try await side.readMessage()
            })

            let handler = RecordingHandler()
            let options = server.options(username: username, password: password, certificateCheck: { info in
                checked.update { $0.append(info) }
                return true
            })
            let client = VncClient(options: options, handler: handler)
            try await within { try await client.connect() }
            let running = Task { try await client.run() }
            try await handler.until("the update sent through TLS") { $0.updates.count == 1 }
            await server.finish()
            XCTAssertEqual(handler.asked, [])
            XCTAssertEqual(server.connections, 2)
            XCTAssertEqual(checked.value.count, 1)
            XCTAssertEqual(checked.value.first?.subject, "CN=some.other.name")
            XCTAssertEqual(Array(client.framebuffer.snapshot().bytes[0..<4]), [0x56, 0x34, 0x12, 0xFF])

            await client.dispose()
            try await within { try await running.value }
        }
    }

    func testACertificateTheHostDoesNotTrustIsRefused() async throws {
        let server = ScriptedServer(numbered: { side, connection in
            _ = try await side.greet()
            _ = try await side.offer(19)
            try await Self.veNCryptList(side, 260)
            if connection == 0 {
                isTrue(await side.closed())
                return
            }
            _ = try await side.read(4)
            try await side.send([1])
            isFalse(try await side.tlsStarted())
        })

        let client = VncClient(options: server.options(certificateCheck: { _ in false }), handler: RecordingHandler())
        let error = await failure { try await client.connect() } as? VncError
        XCTAssertEqual(error?.kind, .certificate)
        XCTAssertTrue(error?.message.contains("certificate") == true, "\(String(describing: error))")
        XCTAssertTrue(error?.message.contains("not trusted") == true, "\(String(describing: error))")
        await server.finish()
    }

    // Not in C# (which took any certificate unless told otherwise): without a check of the certificate the X509 types count as not offered –
    // never a password over TLS to a certificate nobody looked at.
    func testWithoutACertificateCheckTheCertificateTypesAreNotOffered() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(19)
            try await Self.veNCryptList(side, 260, 261, 262)
            isTrue(await side.closed())
        }

        let client = VncClient(options: server.options(username: "anna", password: "kennwort"), handler: RecordingHandler())
        let message = (await failure { try await client.connect() } as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("offers no way of signing in that MatGate knows"), message)
        XCTAssertEqual(server.connections, 1)
        await server.finish()
    }

    // Apple Remote Desktop, with the server's side of the key agreement worked out here.
    func testSignsInTheWayAMacWantsIt() async throws {
        for (username, password, wasAsked) in [("anna", "kennwort", false), (nil, nil, true)] as [(String?, String?, Bool)] {
            let keySize = 128
            let server = ScriptedServer { side in
                _ = try await side.greet("RFB 003.889\n")
                equal(try await side.offer(30, 33, 36, 35, 2), 30)

                var random = SeededRandom(1)
                var modulus = random.bytes(keySize)
                modulus[0] |= 0x80
                modulus[keySize - 1] |= 1
                let prime = VncBigInteger(bigEndian: modulus)
                let secret = VncBigInteger(bigEndian: VncSecurity.randomBytes(keySize))
                let publicKey = VncBigInteger.modPow(VncBigInteger(5), secret, prime).bigEndianBytes(size: keySize)
                try await side.send(Packet().u16(5).u16(keySize).bytes(modulus).bytes(publicKey))

                let encrypted = try await side.read(128)
                let clientKey = VncBigInteger(bigEndian: try await side.read(keySize))
                let shared = VncBigInteger.modPow(clientKey, secret, prime).bigEndianBytes(size: keySize)
                let block = try VncSecurity.aesEcb(key: Array(Insecure.MD5.hash(data: shared)), encrypted, encrypt: false)
                XCTAssertEqual(Array(block[0..<5]), Array("anna\0".utf8))
                XCTAssertEqual(Array(block[64..<73]), Array("kennwort\0".utf8))

                try await side.result(0)
                try await side.initialise(32, 16)
                _ = try await side.readSetup(32, 16)
            }

            let handler = RecordingHandler()
            handler.answer = { _, _ in VncCredentials(username: "anna", password: "kennwort") }
            let client = VncClient(options: server.options(username: username, password: password), handler: handler)
            try await within { try await client.connect() }
            await server.finish()

            // Without anything in the options the handler is asked – for a user name as well.
            XCTAssertEqual(handler.asked, wasAsked ? asked((true, false)) : [])
            await client.dispose()
        }
    }

    func testAPasswordAloneIsTheVncPasswordOnAMac() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet("RFB 003.889\n")
            equal(try await side.offer(30, 33, 36, 35, 2), 2)
            isTrue(try await side.challenge("vncpw"))
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let client = VncClient(options: server.options(password: "vncpw"), handler: RecordingHandler())
        try await within { try await client.connect() }
        await server.finish()
        await client.dispose()
    }

    func testAServerThatSaysNothingIsGivenUpAfterTheTimeout() async throws {
        let server = ScriptedServer { side in _ = await side.closed() }
        let client = VncClient(options: server.options(timeout: .milliseconds(300)), handler: RecordingHandler())
        let message = (await failure { try await client.connect() } as? VncError)?.message ?? ""
        XCTAssertTrue(message.contains("did not answer in time"), message)
    }

    func testTheTimeAPersonTakesToTypeIsNotTheServers() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(2)
            isTrue(try await side.challenge("langsam"))
            try await side.result(0)
            try await side.initialise(32, 16)
            _ = try await side.readSetup(32, 16)
        }

        let handler = RecordingHandler()
        handler.answer = { _, _ in
            // Longer than the whole timeout.
            try? await Task.sleep(for: .milliseconds(4500))
            return VncCredentials(username: nil, password: "langsam")
        }

        let client = VncClient(options: server.options(timeout: .seconds(2)), handler: handler)
        try await within { try await client.connect() }
        await server.finish()
        await client.dispose()
    }

    func testAPortNobodyListensOnIsSaidSo() async throws {
        // Through Network.framework itself: nothing listens on port 1 of this machine.
        let client = VncClient(options: VncOptions(host: "127.0.0.1", port: 1, connectTimeout: .seconds(5)), handler: RecordingHandler())
        let error = await failure { try await client.connect() } as? VncError
        XCTAssertTrue(error?.message.contains("cannot be reached") == true, "\(String(describing: error))")
        XCTAssertEqual(error?.kind, .network)
    }

    func testANameNobodyKnowsIsSaidSo() async throws {
        let client = VncClient(options: VncOptions(host: "no-such-host.invalid", connectTimeout: .seconds(5)), handler: RecordingHandler())

        // Whatever the resolver makes of it and however long it takes: it ends as a VncError.
        let error = await failure { try await client.connect() }
        XCTAssertTrue(error is VncError, "\(String(describing: error))")
    }

    func testCancellingEndsTheHandshake() async throws {
        let server = ScriptedServer { side in _ = await side.closed() }
        let client = VncClient(options: server.options(), handler: RecordingHandler())
        let connecting = Task { try await client.connect() }
        try await Task.sleep(for: .milliseconds(200))
        connecting.cancel()
        let error = await failure { try await connecting.value }
        XCTAssertTrue(error is CancellationError, "\(String(describing: error))")
    }

    func testADesktopLargerThanAnyIsRefused() async throws {
        for (width, height) in [(20000, 100), (100, 16385)] {
            let server = ScriptedServer { side in
                _ = try await side.greet()
                _ = try await side.offer(1)
                try await side.result(0)
                try await side.initialise(width, height)
                isTrue(await side.closed())
            }

            let client = VncClient(options: server.options(), handler: RecordingHandler())
            let message = (await failure { try await client.connect() } as? VncError)?.message ?? ""
            XCTAssertTrue(message.contains("16384"), message)
            await server.finish()
        }
    }

    func testANameLongerThanAnyIsRefused() async throws {
        let server = ScriptedServer { side in
            _ = try await side.greet()
            _ = try await side.offer(1)
            try await side.result(0)
            _ = try await side.read(1)
            try await side.send(Packet().u16(32).u16(16).zeros(16).u32(0x7FFF_FFFF))
            isTrue(await side.closed())
        }

        let client = VncClient(options: server.options(), handler: RecordingHandler())
        let error = await failure { try await client.connect() }
        XCTAssertTrue(error is VncError, "\(String(describing: error))")
        await server.finish()
    }

    func testAHandshakeThatBreaksOffAnywhereEndsInAVncError() async throws {
        // A whole handshake with a password, cut off after every possible number of bytes.
        let whole = Packet().text("RFB 003.008\n").u8(1).u8(2).zeros(16).u32(0)
            .u16(32).u16(16).zeros(16).u32(4).text("name").bytes
        for length in 0..<whole.count {
            let sent = Array(whole[0..<length])
            let server = ScriptedServer { side in
                try await side.send(sent)
                side.end.close()
            }

            let client = VncClient(options: server.options(password: "x"), handler: RecordingHandler())
            let error = await failure { try await client.connect() }
            XCTAssertTrue(error is VncError, "\(length): \(String(describing: error))")
        }
    }

    // The server's side of VeNCrypt up to the sub-type: its version, the client's, "fine", the list – and the sub-type the client chose.
    static func veNCrypt(_ side: ServerSide, expected: Int, _ subtypes: Int...) async throws {
        try await veNCryptList(side, subtypes)
        equal(ClientMessage(type: 0, bytes: try await side.read(4)).u32(0), UInt32(expected))
    }

    static func veNCryptList(_ side: ServerSide, _ subtypes: Int...) async throws {
        try await veNCryptList(side, subtypes)
    }

    static func veNCryptList(_ side: ServerSide, _ subtypes: [Int]) async throws {
        try await side.send(Packet().u8(0).u8(2))
        equal(try await side.read(2), [0, 2])
        let list = Packet().u8(0).u8(subtypes.count)
        for subtype in subtypes { list.u32(UInt32(subtype)) }
        try await side.send(list)
    }
}

import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/RdpdrTests.cs: the device redirection channel without devices - the annotated examples of MS-RDPEFS
// section 4, whole handshakes, the bytes FreeRDP 3.15.0's own rdpdr client sends in the same situation, and random input.
// (DriveTests.cs is not ported: iOS offers no drives - see RdpdrChannel's seam RdpdrDriveDevice.)
final class RdpdrTests: XCTestCase {
    // 4.2 Server Device Announce Response: device 1, STATUS_SUCCESS.
    private let deviceReply = "72 44 72 64 01 00 00 00 00 00 00 00"

    // 4.3 Server Announce Request: version 1.12, client id 1.
    private let serverAnnounce = "72 44 6e 49 01 00 0c 00 01 00 00 00"

    // 4.4 Client Announce Reply: version 1.12, client id 1 (the server's, as from version 12 on).
    private let clientAnnounceReply = "72 44 43 43 01 00 0c 00 01 00 00 00"

    // 4.5 Client Name Request: Unicode, code page 0, 30 bytes of "TSDEV-SELFHOST" and its terminator.
    private let clientNameRequest = """
        72 44 4e 43 01 00 00 00 00 00 00 00 1e 00 00 00
        54 00 53 00 44 00 45 00 56 00 2d 00 53 00 45 00
        4c 00 46 00 48 00 4f 00 53 00 54 00 00 00
        """

    // 4.6 Server User Logged On.
    private let userLoggedOn = "72 44 4c 55"

    // 4.7 Server Client ID Confirm: version 1.12, client id 1.
    private let clientIdConfirm = "72 44 43 43 01 00 0c 00 01 00 00 00"

    // 4.8 Server Core Capability Request: general (version 2, protocol 1.12, ioCode1 0xffff, extendedPDU 7,
    // two special devices), printer, port, drive (version 2) and smart card.
    private let serverCapabilities = """
        72 44 50 53 05 00 00 00 01 00 2c 00 02 00 00 00
        02 00 00 00 00 00 00 00 01 00 0c 00 ff ff 00 00
        00 00 00 00 07 00 00 00 00 00 00 00 00 00 00 00
        02 00 00 00 02 00 08 00 01 00 00 00 03 00 08 00
        01 00 00 00 04 00 08 00 02 00 00 00 05 00 08 00
        01 00 00 00
        """

    // 4.12 Server Create Drive Request for device 3 - a device this client never announced.
    private let createRequest = """
        72 44 52 49 03 00 00 00 00 00 00 00 01 00 00 00
        00 00 00 00 00 00 00 00 80 00 00 00 00 00 00 00
        00 00 00 00 00 00 00 00 07 00 00 00 01 00 00 00
        01 00 00 00 00 00 00 00
        """

    // What this client answers 4.8 with: the general set alone - version 2, osType and osVersion 0, protocol
    // 1.12, ioCode1 as the server has it, ioCode2 0, extendedPDU 7, extraFlags1 ENABLE_ASYNCIO, no special
    // devices. FreeRDP 3.15.0 without devices answers the same request with these bytes.
    private let clientCapabilities = """
        72 44 50 43 01 00 00 00 01 00 2c 00 02 00 00 00
        00 00 00 00 00 00 00 00 01 00 0c 00 ff ff 00 00
        00 00 00 00 07 00 00 00 01 00 00 00 00 00 00 00
        00 00 00 00
        """

    // An empty Client Device List Announce Request.
    private let emptyDeviceList = "72 44 41 44 00 00 00 00"

    // FreeRDP's Client Name Request for "Matgate".
    private let matgateName = "72 44 4e 43 01 00 00 00 00 00 00 00 10 00 00 00 4d 00 61 00 74 00 67 00 61 00 74 00 65 00 00 00"

    private func create(_ name: String = "Matgate", announceEmpty: Bool = true) throws -> (channel: RdpdrChannel, wire: ChannelWire) {
        let channel = try RdpdrChannel(computerName: name, announceEmptyDeviceList: announceEmpty)
        return (channel, ChannelWire(channel))
    }

    private func texts(_ messages: [[UInt8]]) -> [String] { messages.map { ChannelHex.text($0) } }

    private func text(_ hex: String) -> String { ChannelHex.text(ChannelHex.bytes(hex)) }

    // 4.3 to 4.8 and 4.6, in the order of 4.1: announce, name, capabilities, client id, user logged on.
    func testTheHandshakeAsInTheSpecification() throws {
        let (channel, wire) = try create("TSDEV-SELFHOST")

        channel.receive(ChannelHex.bytes(serverAnnounce))
        let sent = wire.take()
        XCTAssertEqual(sent.count, 2)
        ChannelHex.same(clientAnnounceReply, sent[0])
        ChannelHex.same(clientNameRequest, sent[1])
        XCTAssertEqual(channel.versionMinor, 12)

        channel.receive(ChannelHex.bytes(serverCapabilities))
        ChannelHex.same(clientCapabilities, wire.one())
        XCTAssertFalse(channel.isReady)

        channel.receive(ChannelHex.bytes(clientIdConfirm))
        wire.nothing()
        XCTAssertTrue(channel.isReady)
        XCTAssertEqual(channel.clientId, 1)

        channel.receive(ChannelHex.bytes(userLoggedOn))
        ChannelHex.same(emptyDeviceList, wire.one())

        // 4.2 and 4.12: answers about and requests for devices that were never announced are ignored
        // (MS-RDPEFS 3.1.5.2).
        channel.receive(ChannelHex.bytes(deviceReply))
        channel.receive(ChannelHex.bytes(createRequest))
        wire.nothing()
        XCTAssertEqual(wire.log.count, 2)

        // A second "logged on" does not announce the list twice.
        channel.receive(ChannelHex.bytes(userLoggedOn))
        wire.nothing()
    }

    // The order Windows uses after a logon: the user logged on may come before the capabilities.
    func testLoggedOnBeforeTheCapabilities() throws {
        let (channel, wire) = try create()
        channel.receive(ChannelHex.bytes(serverAnnounce))
        _ = wire.take()

        channel.receive(ChannelHex.bytes(userLoggedOn))
        ChannelHex.same(emptyDeviceList, wire.one())
        channel.receive(ChannelHex.bytes(serverCapabilities))
        ChannelHex.same(clientCapabilities, wire.one())
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        wire.nothing()
        XCTAssertTrue(channel.isReady)
    }

    func testTheEmptyListCanBeLeftOutAsFreeRDPAndIronRDPDo() throws {
        let (channel, wire) = try create(announceEmpty: false)

        channel.receive(ChannelHex.bytes(serverAnnounce))
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))

        XCTAssertEqual(wire.take().count, 3)
        XCTAssertTrue(channel.isReady)
    }

    func testFromVersion12OnTheServersClientIdIsKept() throws {
        for (minor, answered) in [(0x000D, "0d 00"), (0x000C, "0c 00"), (0x000E, "0d 00"), (0xFFFF, "0d 00")] {
            let (channel, wire) = try create()

            channel.receive([0x72, 0x44, 0x6e, 0x49, 0x01, 0x00, UInt8(minor & 0xFF), UInt8(minor >> 8), 0x78, 0x56, 0x34, 0x12])

            ChannelHex.same("72 44 43 43 01 00 " + answered + " 78 56 34 12", wire.take().first)
        }
    }

    // Before version 12 the client draws its own id (MS-RDPEFS 3.2.5.1.3), and never 0, 0xffffffff or the
    // server's. (FreeRDP 3.15.0 echoes the server's here as well.)
    func testBeforeVersion12TheClientDrawsItsId() throws {
        for (minor, answered) in [(0x000A, "0a 00"), (0x0005, "05 00"), (0x0007, "05 00"), (0x0002, "02 00"), (0x0000, "02 00")] {
            let (channel, wire) = try create()
            var draws: [UInt32] = [0, 0xFFFF_FFFF, 0x1234_5678, 0xCAFE_F00D]
            channel.randomId = { draws.removeFirst() }

            channel.receive([0x72, 0x44, 0x6e, 0x49, 0x01, 0x00, UInt8(minor & 0xFF), UInt8(minor >> 8), 0x78, 0x56, 0x34, 0x12])

            ChannelHex.same("72 44 43 43 01 00 " + answered + " 0d f0 fe ca", wire.take().first)
            XCTAssertTrue(draws.isEmpty)

            // The id the server confirms is the one that counts.
            channel.receive([0x72, 0x44, 0x43, 0x43, 0x01, 0x00, UInt8(minor & 0xFF), 0x00, 0x0d, 0xf0, 0xfe, 0xca])
            XCTAssertEqual(channel.clientId, 0xCAFE_F00D)
        }
    }

    // A server of version 5 never says that the user is logged on: the devices are announced as soon as
    // capabilities and client id are settled (MS-RDPEFS 3.2.5.1.5) - and the same with a server that leaves
    // RDPDR_USER_LOGGEDON_PDU out of its capabilities.
    func testWithoutALogonMessageTheListFollowsTheHandshake() throws {
        let cases = [
            (
                "72 44 6e 49 01 00 05 00 09 00 00 00",
                "72 44 50 53 01 00 00 00 01 00 28 00 01 00 00 00 02 00 00 00 00 00 00 00 01 00 05 00 ff ff 00 00 00 00 00 00 07 00 00 00 00 00 00 00 00 00 00 00"
            ),
            (
                "72 44 6e 49 01 00 0d 00 07 00 00 00",
                "72 44 50 53 01 00 00 00 01 00 2c 00 02 00 00 00 02 00 00 00 00 00 00 00 01 00 0d 00 ff 3f 00 00 00 00 00 00 03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"
            ),
        ]
        for (announce, capabilities) in cases {
            let (channel, wire) = try create()
            channel.randomId = { 0x1111_1111 }
            channel.receive(ChannelHex.bytes(announce))
            let id = Array(wire.take()[0][8..<12])

            channel.receive(ChannelHex.bytes(capabilities))
            XCTAssertEqual(wire.take().count, 1)
            channel.receive([0x72, 0x44, 0x43, 0x43, 0x01, 0x00, 0x05, 0x00] + id)

            ChannelHex.same(emptyDeviceList, wire.one())
            XCTAssertTrue(channel.isReady)
        }
    }

    func testAServerThatAnnouncesItselfAgainStartsOver() throws {
        let (channel, wire) = try create()
        channel.receive(ChannelHex.bytes(serverAnnounce))
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        _ = wire.take()
        XCTAssertTrue(channel.isReady)

        // The session was reconnected (MS-RDPEFS 3.2.5.1.2): the whole handshake again, devices included.
        channel.receive(ChannelHex.bytes("72 44 6e 49 01 00 0d 00 02 00 00 00"))
        XCTAssertFalse(channel.isReady)
        XCTAssertEqual(wire.take().count, 2)
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes("72 44 43 43 01 00 0d 00 02 00 00 00"))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        XCTAssertEqual(
            texts(wire.take()), [text(clientCapabilities.replacingOccurrences(of: "01 00 0c 00 ff ff", with: "01 00 0d 00 ff ff")), emptyDeviceList])
        XCTAssertEqual(channel.clientId, 2)
    }

    func testASessionThatEndsForgetsTheHandshake() throws {
        let (channel, wire) = try create()
        channel.receive(ChannelHex.bytes(serverAnnounce))
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        _ = wire.take()

        channel.closed()

        XCTAssertFalse(channel.isReady)
        XCTAssertEqual(channel.clientId, 0)
        XCTAssertEqual(channel.versionMinor, 0)

        // Without an announcement nothing is answered.
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        wire.nothing()
        XCTAssertEqual(wire.log.count, 3)
    }

    func testCapabilitiesAreAnsweredWhateverTheServerLists() throws {
        // No sets at all; a general set of version 1 (no SpecialTypeDeviceCap); sets of unknown types.
        let requests = [
            "72 44 50 53 00 00 00 00",
            "72 44 50 53 01 00 00 00 01 00 28 00 01 00 00 00 02 00 00 00 00 00 00 00 01 00 0c 00 ff 00 00 00 00 00 00 00 07 00 00 00 00 00 00 00 00 00 00 00",
            "72 44 50 53 02 00 00 00 09 00 0c 00 01 00 00 00 aa bb cc dd 07 00 08 00 01 00 00 00",
        ]
        let ioCodes = ["ff ff 00 00", "ff 00 00 00", "ff ff 00 00"]

        for i in 0..<requests.count {
            let (channel, wire) = try create()
            channel.receive(ChannelHex.bytes(serverAnnounce))
            _ = wire.take()

            channel.receive(ChannelHex.bytes(requests[i]))

            let answer = wire.one()
            XCTAssertEqual(answer.count, 52)
            ChannelHex.same(ioCodes[i], answer[28..<32])
            XCTAssertTrue(wire.log.isEmpty)
        }
    }

    func testEverythingElseIsDroppedOrIgnored() throws {
        let (channel, wire) = try create()
        channel.receive(ChannelHex.bytes(serverAnnounce))
        _ = wire.take()
        let messages: [[UInt8]] = [
            [],
            [0x72, 0x44, 0x6e],
            [0x52, 0x50, 0x43, 0x50, 1, 2, 3, 4],                       // printer component: cache data
            [0x52, 0x50, 0x43, 0x55, 1, 2, 3, 4],                       // printer component: XPS mode
            [0x00, 0x00, 0x6e, 0x49, 1, 0, 12, 0, 1, 0, 0, 0],          // an unknown component
            [0x72, 0x44, 0xff, 0xff],                                   // an unknown packet
            [0x72, 0x44, 0x41, 0x44, 0, 0, 0, 0],                       // the client's own device list
            [0x72, 0x44, 0x4e, 0x43, 1, 0, 0, 0],                       // the client's own name
            [0x72, 0x44, 0x50, 0x43, 0, 0, 0, 0],                       // the client's own capabilities
            [0x72, 0x44, 0x4d, 0x44, 1, 0, 0, 0, 3, 0, 0, 0],           // the client's own device list remove
            [0x72, 0x44, 0x43, 0x49, 3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0],   // an I/O completion: the client's
            [0x72, 0x44, 0x52, 0x49, 0xff, 0xff, 0xff, 0xff],           // an I/O request cut short
        ]

        for message in messages {
            channel.receive(message)
        }

        wire.nothing()
        XCTAssertEqual(wire.log.count, messages.count)

        // The handshake goes on as if nothing had come in between.
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        XCTAssertEqual(texts(wire.take()), [text(clientCapabilities), emptyDeviceList])
    }

    func testTheExamplesCutShortAreDropped() throws {
        let examples = [serverAnnounce, serverCapabilities, clientIdConfirm, userLoggedOn, deviceReply, createRequest]
        for example in examples.map(ChannelHex.bytes) {
            let (channel, wire) = try create()
            channel.receive(ChannelHex.bytes(serverAnnounce))
            _ = wire.take()
            for length in 0..<example.count {
                channel.receive(Array(example[0..<length]))
            }

            // Every cut is one line in the log and nothing on the wire.
            wire.nothing()
            XCTAssertEqual(wire.log.count, example.count)
            XCTAssertFalse(channel.isReady)
        }
    }

    // C#: the bytes allocated over all rounds are bounded too; Swift has no such counter.
    func testRandomInputChangesNothingThatMatters() throws {
        var random = ChannelRandom(5)
        let seeds = [serverAnnounce, serverCapabilities, clientIdConfirm, userLoggedOn, deviceReply, createRequest].map(ChannelHex.bytes)
        let (channel, wire) = try create()
        for _ in 0..<30000 {
            var message: [UInt8]
            if random.next(4) == 0 {
                message = random.bytes(random.next(0, 80))
            } else {
                message = seeds[random.next(seeds.count)]
                message[random.next(message.count)] = UInt8(random.next(256))
                if random.next(2) == 0 {
                    message = Array(message[0..<random.next(message.count + 1)])
                }
            }

            channel.receive(message)

            // Whatever goes out is one of the five messages a client of this kind has.
            for sent in wire.take() {
                XCTAssertEqual(B.read16(sent, 0), 0x4472)
                XCTAssertTrue([0x4343, 0x434E, 0x4350, 0x4441].contains(B.read16(sent, 2)))
            }

            wire.clearLog()
        }

        // And afterwards a handshake from the start works.
        channel.receive(ChannelHex.bytes(serverAnnounce))
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        XCTAssertEqual(wire.take().count, 4)
        XCTAssertTrue(channel.isReady)
    }

    // ---- FreeRDP 3.15.0's rdpdr client, hosted the way the clipboard and display plugins were (see
    // FreeRdpCrossCheckTests), with no device configured and the client name "Matgate" -------------------------

    // Fed 4.3, 4.8, 4.7, 4.6, 4.12 and 4.2, it sent the Client Announce Reply of 4.4, the name request below,
    // the capabilities above - and nothing else: no device list, and no answer to the I/O request for an unknown
    // device (it reports ERROR_DEV_NOT_EXIST and drops the request).
    func testTheHandshakeIsTheOneFreeRDPSends() throws {
        let (channel, wire) = try create(announceEmpty: false)

        channel.receive(ChannelHex.bytes(serverAnnounce))
        channel.receive(ChannelHex.bytes(serverCapabilities))
        channel.receive(ChannelHex.bytes(clientIdConfirm))
        channel.receive(ChannelHex.bytes(userLoggedOn))
        channel.receive(ChannelHex.bytes(createRequest))
        channel.receive(ChannelHex.bytes(deviceReply))

        XCTAssertEqual(texts(wire.take()), [text(clientAnnounceReply), text(matgateName), text(clientCapabilities)])
    }

    // A server of version 13 with ioCode1 0x3fff and no logged-on PDU: FreeRDP answered
    // "72 44 43 43 01 00 0d 00 07 00 00 00", the name, and the capabilities below.
    func testAVersion13ServerGetsWhatFreeRDPSends() throws {
        let (channel, wire) = try create(announceEmpty: false)

        channel.receive(ChannelHex.bytes("72 44 6e 49 01 00 0d 00 07 00 00 00"))
        channel.receive(ChannelHex.bytes(
            "72 44 50 53 01 00 00 00 01 00 2c 00 02 00 00 00 02 00 00 00 00 00 00 00 01 00 0d 00 ff 3f 00 00 00 00 00 00 03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"))

        XCTAssertEqual(texts(wire.take()), [
            "72 44 43 43 01 00 0d 00 07 00 00 00",
            text(matgateName),
            "72 44 50 43 01 00 00 00 01 00 2c 00 02 00 00 00 00 00 00 00 00 00 00 00 01 00 0d 00 ff 3f 00 00 00 00 00 00 07 00 00 00 01 00 00 00 00 00 00 00 00 00 00 00",
        ])
    }

    func testTheOptionsAndTheName() throws {
        let channel = try RdpdrChannel()

        XCTAssertEqual(channel.name, "rdpdr")
        XCTAssertEqual(channel.computerName, "Matgate")

        // FreeRDP announces 0xc0800000; without the compression this client's core does not do.
        XCTAssertEqual(channel.options, 0xC000_0000)

        // C#: a null name throws ArgumentNullException - there is no null string in Swift.
        XCTAssertThrowsError(try RdpdrChannel(computerName: ""))
        XCTAssertThrowsError(try RdpdrChannel(computerName: "a\0b"))
        XCTAssertThrowsError(try RdpdrChannel(computerName: String(repeating: "n", count: 256)))
        XCTAssertEqual(try RdpdrChannel(computerName: "Rechner-Größe").computerName, "Rechner-Größe")
    }

    func testASendThatFailsIsReported() throws {
        let channel = try RdpdrChannel()
        var log: [String] = []
        channel.log = { log.append($0) }

        channel.receive(ChannelHex.bytes(serverAnnounce))
        XCTAssertEqual(log.count, 2)

        channel.send = { _ in throw ChannelTestError("gone") }
        channel.receive(ChannelHex.bytes(serverCapabilities))
        XCTAssertEqual(log.count, 3)
    }
}

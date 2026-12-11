import Foundation

// Matgate Mat.Remote/Rdp/Channels/RdpdrChannel.cs.
//
// The device redirection channel "rdpdr" (MS-RDPEFS), with no devices at all. It only exists because Windows
// does not talk on "rdpsnd" to a client that does not announce "rdpdr" as well (MS-RDPEA <1>): it goes through
// the handshake - version and client id, the computer's name, capabilities, an empty device list - and then
// has nothing to say.
//
// Matgate can also offer folders of its computer as drives (DriveDevice.cs, RdpDrive). iOS offers no drives, so
// that file is not ported; RdpdrDriveDevice is the seam where such a drive would plug in. Without one the
// channel behaves exactly as Matgate's without drives: the general capability set alone, an empty device list.
//
// Everything happens on the thread that calls receive and closed; the properties may be read from any thread.
public final class RdpdrChannel: StaticChannel {
    public static let defaultComputerName = "Matgate"

    // The longest computer name this client sends; Windows shows it next to redirected devices, of which there
    // are none, so there is no point in more.
    public static let maxComputerNameLength = 255

    private static let componentCore: UInt16 = 0x4472
    private static let componentPrinter: UInt16 = 0x5052

    private static let serverAnnounce: UInt16 = 0x496E
    private static let clientIdConfirm: UInt16 = 0x4343
    private static let clientName: UInt16 = 0x434E
    private static let deviceListAnnounce: UInt16 = 0x4441
    private static let deviceReply: UInt16 = 0x6472
    private static let deviceIoRequest: UInt16 = 0x4952
    private static let serverCapability: UInt16 = 0x5350
    private static let clientCapability: UInt16 = 0x4350
    private static let userLoggedOn: UInt16 = 0x554C

    private static let capabilityGeneral: UInt16 = 1
    private static let capabilityDrive: UInt16 = 4
    private static let driveLength: UInt16 = 8
    private static let driveVersion2: UInt32 = 2
    private static let generalVersion2: UInt32 = 2
    private static let generalLength = 44

    // The minor versions a client may name (MS-RDPEFS 2.2.2.3), highest first: this one speaks 13, the
    // version of Windows Server 2016 and later, and goes down to what the server speaks.
    private static let minorVersions: [UInt16] = [0x000D, 0x000C, 0x000A, 0x0005, 0x0002]

    // ioCode1: the bits marked "unused, always set", and the two security requests (MS-RDPEFS 2.2.2.7.1).
    private static let allIoCodes: UInt32 = 0x0000_FFFF

    // extendedPDU: device list remove, display name, user logged on - what FreeRDP and Windows clients say.
    private static let deviceRemovePdus: UInt32 = 0x0000_0001
    private static let clientDisplayNamePdu: UInt32 = 0x0000_0002
    private static let userLoggedOnPdu: UInt32 = 0x0000_0004
    private static let extendedPdus: UInt32 = deviceRemovePdus | clientDisplayNamePdu | userLoggedOnPdu

    private static let enableAsyncIo: UInt32 = 0x0000_0001

    private let gate = ChannelLock()
    private let nameBytes: [UInt8]
    private let announceEmptyList: Bool

    // Where the handshake stands; Server Announce starts it over.
    private var announced = false
    private var minor: UInt16 = 0
    private var ownId: UInt32 = 0
    private var capabilities = false
    private var serverIoCodes: UInt32 = 0
    private var serverSendsLogon = false
    private var confirmed = false
    private var listSent = false

    // computerName is sent in UTF-16 with its terminator. announceEmptyDeviceList: when the server is ready for
    // devices, tell it that there are none (an empty Client Device List Announce Request). FreeRDP 3 and
    // IronRDP send nothing in that case; both are within the specification, which only says the client
    // announces "its devices" then. drives: the seam for folders as drives (none on iOS); each comes with its id.
    public init(computerName: String = RdpdrChannel.defaultComputerName, announceEmptyDeviceList: Bool = true, drives: [RdpdrDriveDevice] = []) throws {
        let units = computerName.utf16.count
        if units == 0 || units > Self.maxComputerNameLength || computerName.utf16.contains(0) {
            throw ChannelArgumentError("A computer name has 1 to \(Self.maxComputerNameLength) characters and no NUL.")
        }

        self.computerName = computerName
        nameBytes = ChannelText.utf16LE(computerName.utf16) + [0, 0]
        announceEmptyList = announceEmptyDeviceList
        self.drives = drives
    }

    // Folders of this computer the server sees as drives, each with its id (C#: DriveDevice; none on iOS).
    private let drives: [RdpdrDriveDevice]

    // The drives' requests, handled one after the other away from the session's read loop.
    private let work = DispatchQueue(label: "MatRDP.rdpdr.drives")

    public var driveCount: Int { drives.count }

    private func enqueue(_ action: @escaping () throws -> Void) {
        work.async { [weak self] in
            do {
                try action()
            } catch {
                self?.report("a drive request failed: " + ChannelGuard.describe(error))
            }
        }
    }

    private func deviceRequest(_ request: [UInt8]) {
        if request.count < 4 {
            report("dropped an I/O request too short to name its device")
            return
        }

        let deviceId = UInt32(request[0]) | UInt32(request[1]) << 8 | UInt32(request[2]) << 16 | UInt32(request[3]) << 24
        guard let device = drives.first(where: { $0.id == deviceId }) else {
            // A request for a device that was never announced is ignored (MS-RDPEFS 3.1.5.2).
            report("ignored an I/O request for an unknown device")
            return
        }

        enqueue { [weak self] in
            if let answer = try device.handle(request) {
                self?.transmit(answer)
            }
        }
    }

    public override var name: String { "rdpdr" }

    public let computerName: String

    // The client id the server confirmed, 0 before it did.
    public var clientId: UInt32 { gate { confirmed ? ownId : 0 } }

    // The minor version both sides speak, 0 before the server announced itself.
    public var versionMinor: Int { gate { announced ? Int(minor) : 0 } }

    // The handshake is complete: capabilities exchanged, client id confirmed, and the (empty) device list
    // said as far as it is due.
    public var isReady: Bool { gate { announced && capabilities && confirmed } }

    // Where a client id comes from when the client has to draw one; the tests bring their own.
    var randomId: () -> UInt32 = { UInt32.random(in: UInt32.min...UInt32.max) }

    public override func receive(_ message: [UInt8]) {
        var reader = ChannelByteReader(message)
        guard let component = reader.u16(), let packet = reader.u16() else {
            report("dropped a message shorter than its header")
            return
        }

        if component == Self.componentPrinter {
            report("ignored printer message \(Self.hex4(packet)): there are no printers")
            return
        }

        if component != Self.componentCore {
            report("dropped a message of the unknown component \(Self.hex4(component))")
            return
        }

        if packet == Self.deviceIoRequest {
            deviceRequest(Array(message[4...]))
            return
        }

        var outgoing: [[UInt8]] = []
        let note: String? = gate {
            switch packet {
            case Self.serverAnnounce: return announce(reader, &outgoing)
            case Self.serverCapability: return serverCapabilities(reader, &outgoing)
            case Self.clientIdConfirm: return confirm(reader, &outgoing)
            case Self.userLoggedOn: return loggedOn(&outgoing)
            case Self.deviceReply: return deviceAnswered(reader)
            default: return "dropped the unknown message \(Self.hex4(packet))"
            }
        }

        if let note {
            report(note)
        }

        for answer in outgoing {
            transmit(answer)
        }
    }

    public override func closed() {
        let drives = drives
        enqueue {
            for drive in drives {
                drive.closeAll()
            }
        }
        gate {
            announced = false
            capabilities = false
            confirmed = false
            listSent = false
        }
    }

    // ---- the server's messages (all under the lock) -----------------------------------------------------------

    private func announce(_ reader: ChannelByteReader, _ outgoing: inout [[UInt8]]) -> String? {
        var reader = reader
        guard let major = reader.u16(), let minor = reader.u16(), let serverId = reader.u32() else {
            return "dropped a server announce that is too short"
        }

        // It may come again in the middle of a session: the server reconnected, and everything starts over
        // (MS-RDPEFS 3.2.5.1.2).
        announced = true
        capabilities = false
        confirmed = false
        listSent = false
        serverIoCodes = Self.allIoCodes
        serverSendsLogon = true
        self.minor = Self.minorVersions.first(where: { $0 <= minor }) ?? Self.minorVersions[Self.minorVersions.count - 1]

        // From version 12 on the client takes the server's id; before that it draws one (MS-RDPEFS 3.2.5.1.3),
        // and not one the server could mistake for something else.
        ownId = serverId
        if minor < 0x000C {
            repeat {
                ownId = randomId()
            } while ownId == 0 || ownId == UInt32.max || ownId == serverId
        }

        outgoing.append(Self.message(Self.clientIdConfirm, 8).u16(1).u16(self.minor).u32(ownId).toArray())
        outgoing.append(Self.message(Self.clientName, 12 + nameBytes.count).u32(1).u32(0).u32(UInt32(nameBytes.count)).bytes(nameBytes).toArray())
        return major == 1 ? nil : "the server announces major version \(major); answered with 1"
    }

    private func serverCapabilities(_ reader: ChannelByteReader, _ outgoing: inout [[UInt8]]) -> String? {
        var reader = reader
        if !announced {
            return "ignored capabilities before the server announced itself"
        }

        guard let count = reader.u16(), reader.skip(2) else {
            return "dropped capabilities too short to count their sets"
        }

        var ioCodes = Self.allIoCodes
        var logon = true
        for _ in 0..<Int(count) {
            guard let type = reader.u16(), let length = reader.u16(), length >= 8, let set = reader.bytes(Int(length) - 4) else {
                return "dropped capabilities with a set that does not fit"
            }

            // The general set: its version, then osType, osVersion, the protocol version, ioCode1, ioCode2 and
            // extendedPDU. Version 1 has no SpecialTypeDeviceCap at the end; neither is needed here.
            if type == Self.capabilityGeneral && set.count >= 4 + 24 {
                ioCodes = Self.read32(set, 16)
                logon = Self.read32(set, 24) & Self.userLoggedOnPdu != 0
            }
        }

        serverIoCodes = ioCodes
        serverSendsLogon = logon

        // The general set, and the drive set (version 2: the drive's name comes along) when there are drives; without
        // them this client supports no device type, so it lists none (MS-RDPEFS 3.2.5.1.8).
        let withDrives = !drives.isEmpty
        let answer = Self.message(Self.clientCapability, 4 + Self.generalLength + (withDrives ? Int(Self.driveLength) : 0))
            .u16(withDrives ? 2 : 1)
            .u16(0)
            .u16(Self.capabilityGeneral)
            .u16(UInt16(Self.generalLength))
            .u32(Self.generalVersion2)
            .u32(0)
            .u32(0)
            .u16(1)
            .u16(minor)
            .u32(Self.allIoCodes & serverIoCodes)
            .u32(0)
            .u32(Self.extendedPdus)
            .u32(Self.enableAsyncIo)
            .u32(0)
            .u32(0)
        if withDrives {
            answer.u16(Self.capabilityDrive).u16(Self.driveLength).u32(Self.driveVersion2)
        }

        outgoing.append(answer.toArray())
        capabilities = true
        announceIfDue(false, &outgoing)
        return nil
    }

    private func confirm(_ reader: ChannelByteReader, _ outgoing: inout [[UInt8]]) -> String? {
        var reader = reader
        if !announced {
            return "ignored a client id confirm before the server announced itself"
        }

        guard reader.u16() != nil, reader.u16() != nil, let id = reader.u32() else {
            return "dropped a client id confirm that is too short"
        }

        // The server has the last word on the id (FreeRDP takes it the same way).
        let note: String? = id == ownId ? nil : "the server confirms client id \(Self.hex8(id)) instead of \(Self.hex8(ownId))"
        ownId = id
        confirmed = true
        announceIfDue(false, &outgoing)
        return note
    }

    private func loggedOn(_ outgoing: inout [[UInt8]]) -> String? {
        if !announced {
            return "ignored a user logged on before the server announced itself"
        }

        announceIfDue(true, &outgoing)
        return nil
    }

    // Devices are announced once the user is logged on - or, with a server that never says so, as soon as
    // capabilities and client id are settled (MS-RDPEFS 3.2.5.1.5 and 3.2.5.1.9).
    private func announceIfDue(_ loggedOn: Bool, _ outgoing: inout [[UInt8]]) {
        if listSent || (!announceEmptyList && drives.isEmpty) {
            return
        }

        let due = loggedOn || (capabilities && confirmed && (!serverSendsLogon || minor < 0x000A))
        if !due {
            return
        }

        listSent = true
        let devices = drives.map { $0.announcement() }
        let list = Self.message(Self.deviceListAnnounce, 4 + devices.reduce(0) { $0 + $1.count }).u32(UInt32(devices.count))
        for device in devices {
            list.bytes(device)
        }

        outgoing.append(list.toArray())
    }

    private func deviceAnswered(_ reader: ChannelByteReader) -> String? {
        var reader = reader
        if drives.isEmpty {
            return "ignored a device announce response: no device was announced"
        }

        guard let device = reader.u32(), let result = reader.u32() else {
            return "dropped a device announce response that is too short"
        }

        return result == 0 ? nil : "the server refused device \(device): \(Self.hex8(result))"
    }

    private func transmit(_ message: [UInt8]) {
        guard let send else {
            report("a message is dropped, the channel has no way to send yet")
            return
        }

        do {
            try send(message)
        } catch {
            // The connection is going down; the core notices that by itself.
            report("sending failed: " + ChannelGuard.describe(error))
        }
    }

    private static func message(_ packet: UInt16, _ length: Int) -> ChannelByteWriter {
        ChannelByteWriter(4 + length).u16(componentCore).u16(packet)
    }

    private static func read32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }

    private static func hex4(_ value: UInt16) -> String { String(format: "%04X", value) }

    private static func hex8(_ value: UInt32) -> String { String(format: "%08X", value) }
}

/// A device of this client on "rdpdr" - in Matgate a folder of its computer as a drive of the remote desktop (DriveDevice.cs: open, read,
/// write, list, rename, delete, the volume; nothing outside the folder reachable). iOS offers no drives, so there is no implementation here:
/// this is where one would plug in. `handle` runs on the channel's worker, never on the session's read loop; nil = no answer (yet).
public protocol RdpdrDriveDevice: AnyObject {
    /// The device id the server's I/O requests name (C#: 1, 2, … in the order of the drives).
    var id: UInt32 { get }

    /// Its DEVICE_ANNOUNCE for the Client Device List Announce Request (MS-RDPEFS 2.2.1.3).
    func announcement() -> [UInt8]

    /// One Device I/O Request (the bytes after the component and packet id) → the Device I/O Response, or nil.
    func handle(_ request: [UInt8]) throws -> [UInt8]?

    /// The session ended: every open file is closed.
    func closeAll()
}

import Foundation

// Matgate Mat.Remote/Rdp/Channels/DynamicChannels.cs.
//
// The "drdynvc" static channel (MS-RDPEDYC): the client's manager of dynamic virtual channels. The server
// opens a channel by naming a listener; a channel whose name nobody registered is refused. Every message of
// this static channel is one PDU of at most 1600 bytes, so a longer message of a dynamic channel travels as
// a Data First PDU and as many Data PDUs as it takes, and is put together again on the other side.
//
// Receive, Opened and Closed belong to the core's thread; Register, Close and a channel's Send may be called
// from any thread. No lock is held while a channel's handler runs or a message is handed to the core.
public final class DynamicChannels: StaticChannel {
    // What one PDU may come to, header included (MS-RDPEDYC 2.2.3).
    public static let maxPduLength = 1600

    // What a message of a dynamic channel may come to once it is put together. A longer one passes by.
    public static let maxMessageLength = 16 * 1024 * 1024

    // A listener's name cannot be longer than this, and a server asking for a longer one is refused.
    public static let maxNameLength = 256

    // The highest version this client answers with. Version 3 would allow the server to send compressed
    // data, and this client has no decompressor for it.
    public static let highestVersion = 2

    // A message up to this length goes out as a single Data PDU, a longer one starts with Data First
    // (MS-RDPEDYC 3.1.5.1.1).
    private static let unfragmentedLength = 1590
    static let firstReservation = 64 * 1024

    private static let commandCreate = 0x01
    private static let commandDataFirst = 0x02
    private static let commandData = 0x03
    private static let commandClose = 0x04
    private static let commandCapabilities = 0x05
    private static let commandDataFirstCompressed = 0x06
    private static let commandDataCompressed = 0x07
    private static let commandSoftSyncRequest = 0x08
    private static let commandSoftSyncResponse = 0x09

    // Any negative HRESULT says "not created" (MS-RDPEDYC 2.2.2.2); this is E_FAIL's NT cousin STATUS_UNSUCCESSFUL.
    private static let creationRefused: UInt32 = 0xC000_0001

    private let gate = ChannelLock()
    private let outbox = ChannelOutbox()
    private var listeners: [String: DynamicChannel] = [:]
    private var openChannels: [UInt32: OpenChannel] = [:]
    private var versionValue = 0

    private final class OpenChannel {
        let id: UInt32

        // Unowned: the listener is kept by the manager's list of listeners, and a channel's send (which keeps
        // this) must not keep the listener in turn.
        unowned let handler: DynamicChannel

        init(id: UInt32, handler: DynamicChannel) {
            self.id = id
            self.handler = handler
        }

        // The message being put together, how long it will be and how much of it is there.
        var buffer: [UInt8]?
        var reserved = 0
        var expected = 0

        // What is left of a message that was announced too long and is let pass.
        var skipping: Int64 = 0
    }

    public override init() {}

    public override var name: String { "drdynvc" }

    // The version agreed on with the server, 0 before it asked.
    public var version: Int { gate { versionValue } }

    /// What the messages under way really hold in memory (their buffers' capacity), all channels together: the tests check that an
    /// announced length reserves nothing (C#: GC.GetAllocatedBytesForCurrentThread).
    var reservedCapacity: Int { gate { openChannels.values.reduce(0) { $0 + ($1.buffer?.capacity ?? 0) } } }

    // Makes a listener known under its name. Meant for before the session starts; a listener registered later
    // is found by the next request of the server. Throws ChannelArgumentError for a name that cannot be asked for
    // or is taken.
    public func register(_ channel: DynamicChannel) throws {
        let name = channel.name
        let units = name.utf16.count
        if units == 0 || units > Self.maxNameLength || name.utf16.contains(where: { $0 == 0 || $0 > 0xFF }) {
            throw ChannelArgumentError("A dynamic channel needs a name of 1 to 256 ANSI characters.")
        }

        try gate {
            if listeners[name] != nil {
                throw ChannelArgumentError("A dynamic channel named \(name) is registered already.")
            }
            listeners[name] = channel
        }

        if channel.log == nil {
            channel.log = { [weak self] message in ChannelGuard.log(self?.log, message) }
        }
    }

    // Closes a channel from this side. The server is told and does not answer (MS-RDPEDYC 3.2.5.2); it may
    // open the channel again later. False when the channel is not open.
    @discardableResult public func close(_ channel: DynamicChannel) -> Bool {
        let found: Bool = gate {
            guard let entry = openChannels.values.first(where: { $0.handler === channel }) else {
                return false
            }

            openChannels[entry.id] = nil
            outbox.add(Self.pdu(Self.commandClose, 0, entry.id, 0).toArray())
            return true
        }
        guard found else { return false }

        flush()
        farewell(channel)
        return true
    }

    public override func receive(_ message: [UInt8]) {
        if message.count < 1 {
            report("dropped an empty message")
            return
        }

        // One byte of header: the width of the channel id, two bits whose meaning depends on the command
        // (and which Windows leaves uninitialised where they have none), and the command.
        let idWidth = Int(message[0] & 0x03)
        let extra = Int((message[0] >> 2) & 0x03)
        let command = Int(message[0] >> 4)
        let reader = ChannelByteReader(message[1...])
        switch command {
        case Self.commandCapabilities:
            capabilities(reader)
        case Self.commandCreate:
            create(idWidth, reader)
        case Self.commandDataFirst:
            data(idWidth, extra, true, reader)
        case Self.commandData:
            data(idWidth, extra, false, reader)
        case Self.commandClose:
            serverClose(idWidth, reader)
        case Self.commandDataFirstCompressed, Self.commandDataCompressed:
            compressed(idWidth, reader)
        case Self.commandSoftSyncRequest, Self.commandSoftSyncResponse:
            // Without an answer everything stays on this channel, which is the only transport there is.
            report("ignored a soft-sync message: there are no UDP transports to move to")
        default:
            report("dropped a message with the unknown command \(command)")
        }
    }

    public override func closed() {
        let handlers: [DynamicChannel] = gate {
            let handlers = openChannels.values.map(\.handler)
            openChannels.removeAll()
            outbox.clear()
            versionValue = 0
            return handlers
        }

        for handler in handlers {
            farewell(handler)
        }
    }

    // ---- the server's messages -----------------------------------------------------------------------------------

    private func capabilities(_ reader: ChannelByteReader) {
        // The priority charges of versions 2 and 3 follow; this client sends too little to weigh it.
        var reader = reader
        guard reader.skip(1), let version = reader.u16(), version != 0 else {
            report("dropped capabilities that do not name a version")
            return
        }

        gate {
            versionValue = min(Int(version), Self.highestVersion)
            queueCapabilities()
        }

        flush()
    }

    private func create(_ idWidth: Int, _ reader: ChannelByteReader) {
        var reader = reader
        guard let id = Self.variable(&reader, idWidth) else {
            report("dropped a create request without a channel id")
            return
        }

        let rest = reader.rest
        let end = rest.firstIndex(of: 0) ?? -1
        let name: String? = end >= 1 && end <= Self.maxNameLength ? ChannelText.string(latin1: rest[..<end]) : nil
        var opened: DynamicChannel?
        var replaced: DynamicChannel?
        var refusal: String?
        gate {
            if versionValue == 0 {
                // Some servers open channels without asking for the capabilities first; FreeRDP answers them
                // unasked then, and so does this.
                versionValue = Self.highestVersion
                queueCapabilities()
            }

            if let forgotten = openChannels.removeValue(forKey: id) {
                // The server would not hand out an id twice: it has let go of the channel that had it.
                replaced = forgotten.handler
            }

            if let name {
                if let listener = listeners[name] {
                    if openChannels.values.contains(where: { $0.handler === listener }) {
                        refusal = "\"\(name)\" is open already"
                    } else {
                        openChannels[id] = OpenChannel(id: id, handler: listener)
                        opened = listener
                    }
                } else {
                    refusal = "nobody listens for \"\(name)\""
                }
            } else {
                refusal = "its name is missing, unterminated or too long"
            }

            // The answer carries the id in the width the request had.
            let response = ChannelByteWriter(1 + (1 << idWidth) + 4).u8(UInt8((Self.commandCreate << 4) | idWidth))
            Self.writeVariable(response, idWidth, id)
            outbox.add(response.u32(opened == nil ? Self.creationRefused : 0).toArray())
        }

        flush()
        if let replaced {
            report("channel \(id) is opened again; \"\(replaced.name)\", which had that id, is closed")
            farewell(replaced)
        }

        if let refusal {
            report("refused channel \(id): \(refusal)")
        }

        if let opened {
            // The answer is on its way: the server may hear from the channel now.
            gate {
                if let channel = openChannels[id], channel.handler === opened {
                    // The manager is kept by the closure while the channel is open (as in C#, whose tests rely on it:
                    // a listener's send works while only the listener is held). That is a reference cycle through
                    // the list of listeners: closing the channel, the server closing it, or the session ending
                    // (closed) breaks it - the core MUST call closed() when a session ends, or the manager leaks.
                    opened.send = { message in
                        self.sendOn(channel, message)
                    }
                }
            }

            ChannelGuard.run({ try opened.opened() }, log: log, what: "drdynvc: opening \"\(opened.name)\"")
        }
    }

    private func data(_ idWidth: Int, _ lengthWidth: Int, _ first: Bool, _ reader: ChannelByteReader) {
        var reader = reader
        var total: UInt32 = 0
        guard let id = Self.variable(&reader, idWidth) else {
            report("dropped data without a channel id or a length")
            return
        }
        if first {
            guard let length = Self.variable(&reader, lengthWidth) else {
                report("dropped data without a channel id or a length")
                return
            }
            total = length
        }

        let data = reader.rest
        var handler: DynamicChannel?
        var assembled: [UInt8]?
        let note: String? = gate { collect(id, first, total, data, &handler, &assembled) }

        if let note {
            report(note)
        }

        if let handler {
            // Either the message came in one piece, or it was put together here.
            deliver(handler, assembled ?? data)
        }
    }

    // Takes one piece of a channel's data. When a message is complete with it, handler says whose it is and
    // assembled holds it - unless the piece was the whole message, which is then delivered as it came.
    private func collect(
        _ id: UInt32, _ first: Bool, _ total: UInt32, _ data: [UInt8], _ handler: inout DynamicChannel?, _ assembled: inout [UInt8]?
    ) -> String? {
        handler = nil
        assembled = nil
        guard let channel = openChannels[id] else {
            return "dropped data for channel \(id), which is not open"
        }

        var note: String?
        if first {
            if channel.buffer != nil {
                note = "channel \(id): a message was never finished"
            }

            channel.buffer = nil
            channel.skipping = 0
            if total > UInt32(Self.maxMessageLength) {
                // Its pieces are not messages of their own: they are counted off and let pass.
                channel.skipping = Int64(total) - min(Int64(total), Int64(data.count))
                return "channel \(id): a message of \(total) bytes is more than the \(Self.maxMessageLength) allowed"
            }

            if data.count > Int(total) {
                return "channel \(id): dropped a first piece longer than the \(total) bytes of its message"
            }

            if data.count == Int(total) {
                handler = channel.handler
                return note
            }

            var fresh = [UInt8]()
            channel.reserved = min(Int(total), max(data.count, Self.firstReservation))
            fresh.reserveCapacity(channel.reserved)
            channel.buffer = fresh
            channel.expected = Int(total)
        } else if channel.skipping > 0 {
            channel.skipping -= min(channel.skipping, Int64(data.count))
            return nil
        } else if channel.buffer == nil {
            // Data without a Data First before it is a message of its own (MS-RDPEDYC 3.1.5.2.2).
            handler = channel.handler
            return nil
        }

        let received = channel.buffer!.count
        if data.count > channel.expected - received {
            channel.buffer = nil
            return "channel \(id): dropped a message that grew past the \(channel.expected) bytes announced"
        }

        if received + data.count > channel.reserved {
            // The announced length is only a claim until the bytes arrive: the buffer grows with them.
            channel.reserved = min(channel.expected, max(channel.reserved * 2, received + data.count))
            channel.buffer!.reserveCapacity(channel.reserved)
        }

        channel.buffer!.append(contentsOf: data)
        if channel.buffer!.count == channel.expected {
            handler = channel.handler
            assembled = channel.buffer
            channel.buffer = nil
        }

        return note
    }

    private func serverClose(_ idWidth: Int, _ reader: ChannelByteReader) {
        var reader = reader
        guard let id = Self.variable(&reader, idWidth) else {
            report("dropped a close without a channel id")
            return
        }

        let handler: DynamicChannel? = gate {
            guard let channel = openChannels.removeValue(forKey: id) else {
                // Not answered either (MS-RDPEDYC 3.2.5.2). Old servers close what they failed to create.
                return nil
            }

            outbox.add(Self.pdu(Self.commandClose, 0, id, 0).toArray())
            return channel.handler
        }
        guard let handler else { return }

        flush()
        farewell(handler)
    }

    private func compressed(_ idWidth: Int, _ reader: ChannelByteReader) {
        var reader = reader
        gate {
            // Whatever was being put together on that channel has a hole now.
            if let id = Self.variable(&reader, idWidth), let channel = openChannels[id] {
                channel.buffer = nil
                channel.skipping = 0
            }
        }

        report("dropped compressed data, which version 2 does not have")
    }

    // ---- what goes out -----------------------------------------------------------------------------------------

    private func sendOn(_ channel: OpenChannel, _ message: [UInt8]) {
        let isOpen: Bool = gate {
            guard let current = openChannels[channel.id], current === channel else { return false }

            // All pieces at once: nothing else of this channel can get in between them.
            queueMessage(channel.id, message)
            return true
        }

        if !isOpen {
            report("dropped a message for \"\(channel.handler.name)\", which is closed")
            return
        }

        flush()
    }

    private func queueMessage(_ id: UInt32, _ message: [UInt8]) {
        let header = 1 + (1 << Self.width(id))
        if message.count <= Self.unfragmentedLength {
            outbox.add(Self.pdu(Self.commandData, 0, id, message.count).bytes(message).toArray())
            return
        }

        let lengthWidth = Self.width(UInt32(message.count))
        var count = min(message.count, Self.maxPduLength - header - (1 << lengthWidth))
        let first = Self.pdu(Self.commandDataFirst, lengthWidth, id, (1 << lengthWidth) + count)
        Self.writeVariable(first, lengthWidth, UInt32(message.count))
        outbox.add(first.bytes(message[0..<count]).toArray())
        var offset = count
        while offset < message.count {
            count = min(message.count - offset, Self.maxPduLength - header)
            outbox.add(Self.pdu(Self.commandData, 0, id, count).bytes(message[offset..<offset + count]).toArray())
            offset += count
        }
    }

    private func queueCapabilities() {
        outbox.add(ChannelByteWriter(4).u8(UInt8(Self.commandCapabilities << 4)).u8(0).u16(UInt16(versionValue)).toArray())
    }

    private func flush() {
        outbox.flush(send, log: log, channel: name)
    }

    private func deliver(_ handler: DynamicChannel, _ message: [UInt8]) {
        do {
            try handler.receive(message)
        } catch {
            report("\"\(handler.name)\" failed on a message: \(ChannelGuard.describe(error))")
        }
    }

    private func farewell(_ handler: DynamicChannel) {
        handler.send = nil
        ChannelGuard.run({ try handler.closed() }, log: log, what: "drdynvc: closing \"\(handler.name)\"")
    }

    // ---- the wire format -----------------------------------------------------------------------------------------

    // A PDU about one channel: the header byte, the channel id in as few bytes as it needs, room for the rest.
    private static func pdu(_ command: Int, _ extra: Int, _ id: UInt32, _ rest: Int) -> ChannelByteWriter {
        let width = width(id)
        let writer = ChannelByteWriter(1 + (1 << width) + rest).u8(UInt8((command << 4) | (extra << 2) | width))
        writeVariable(writer, width, id)
        return writer
    }

    // The two bits that say how wide a channel id or a length is: 0, 1, 2 for one, two, four bytes.
    private static func width(_ value: UInt32) -> Int {
        value <= 0xFF ? 0 : value <= 0xFFFF ? 1 : 2
    }

    private static func writeVariable(_ writer: ChannelByteWriter, _ width: Int, _ value: UInt32) {
        switch width {
        case 0:
            writer.u8(UInt8(truncatingIfNeeded: value))
        case 1:
            writer.u16(UInt16(truncatingIfNeeded: value))
        default:
            writer.u32(value)
        }
    }

    private static func variable(_ reader: inout ChannelByteReader, _ width: Int) -> UInt32? {
        switch width {
        case 0:
            return reader.u8().map(UInt32.init)
        case 1:
            return reader.u16().map(UInt32.init)
        case 2:
            return reader.u32()
        default:
            // The fourth combination of the two bits is not a width.
            return nil
        }
    }
}

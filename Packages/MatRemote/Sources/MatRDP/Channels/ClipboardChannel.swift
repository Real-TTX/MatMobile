import Foundation

// Matgate Mat.Remote/Rdp/Channels/ClipboardChannel.cs.
//
// The clipboard of an RDP session (MS-RDPECLIP), the client's end.
//
// Neither side sends what is on its clipboard. It announces the formats it could deliver (a format list), and
// only when somebody pastes does the other side ask for one of them (a format data request). Files go the same
// way in two steps: the list of files is the data of the registered format "FileGroupDescriptorW", and their
// contents are read in ranges with file contents requests.
//
// Events (the on… closures) say what the server does, methods what the application wants. The methods may be
// called from any thread; no lock is held while an event is raised, a line is logged or a message is handed to
// the core. Events are raised on the thread that calls receive or closed - except the answer to a request that
// could not be sent at all, which is raised (with nil) from inside the call that asked. Set the events before
// the session starts.
public final class ClipboardChannel: StaticChannel {
    // What a format list may come to; a longer one is answered with a failure.
    public static let maxFormatListLength = 1024 * 1024

    // Data requests carry no id, so only one is on the wire at a time. This many more may wait for their turn.
    public static let maxWaitingRequests = 256

    // File contents requests under way at the same time, for each direction.
    public static let maxFileRequests = 64

    // The most this client asks for in one range request: what it has to hold when the answer arrives.
    public static let maxRangeRequest = 16 * 1024 * 1024

    // The longest range a server may ask for in one request; more is refused before the application sees it.
    public static let maxRangeServed = 64 * 1024 * 1024

    // Lock ids kept at the same time, for each direction.
    public static let maxLocks = 256

    // The general capability flags (MS-RDPECLIP 2.2.2.1.1.1).
    public static let longFormatNames: UInt32 = 0x0000_0002
    public static let streamFileClip: UInt32 = 0x0000_0004
    public static let noFilePaths: UInt32 = 0x0000_0008
    public static let canLockData: UInt32 = 0x0000_0010
    public static let hugeFiles: UInt32 = 0x0000_0020

    private static let supported: UInt32 = longFormatNames | streamFileClip | noFilePaths | canLockData | hugeFiles

    private static let typeMonitorReady: UInt16 = 0x0001
    private static let typeFormatList: UInt16 = 0x0002
    private static let typeFormatListResponse: UInt16 = 0x0003
    private static let typeFormatDataRequest: UInt16 = 0x0004
    private static let typeFormatDataResponse: UInt16 = 0x0005
    private static let typeTemporaryDirectory: UInt16 = 0x0006
    private static let typeCapabilities: UInt16 = 0x0007
    private static let typeFileContentsRequest: UInt16 = 0x0008
    private static let typeFileContentsResponse: UInt16 = 0x0009
    private static let typeLock: UInt16 = 0x000A
    private static let typeUnlock: UInt16 = 0x000B

    private static let responseOk: UInt16 = 0x0001
    private static let responseFail: UInt16 = 0x0002
    private static let asciiNames: UInt16 = 0x0004

    private static let fileContentsSize: UInt32 = 0x0000_0001
    private static let fileContentsRange: UInt32 = 0x0000_0002

    private static let headerLength = 8
    private static let shortNameLength = 32
    private static let maxServerDataRequests = 16

    private let gate = ChannelLock()
    private let outbox = ChannelOutbox()
    private var waiting: [WaitingRequest] = []
    private var fileRequests: [UInt32: OwnFileRequest] = [:]
    private var served: [UInt32: [ServedRequest]] = [:]
    private var ownLocks = Set<UInt32>()
    private var serverLocks = Set<UInt32>()

    // What the server said it can do, and what both sides agreed on when it became ready.
    private var serverCapabilities = false
    private var serverFlags: UInt32 = 0
    private var ready = false
    private var flags: UInt32 = 0

    // What the application announced last, and whether that is still what the clipboards agree on: once the
    // remote side copied something, this side's formats are history.
    private var local: [ClipFormat] = []
    private var localCurrent = false
    private var firstListDue = false
    private var listsUnanswered = 0
    private var listRefused = false

    // What the server announced last. A request made for an older announcement is not sent any more.
    private var remote: [ClipFormat] = []
    private var remoteGeneration = 0
    private var requestOutstanding = false
    private var serverDataRequests = 0
    private var servedCount = 0

    private struct WaitingRequest {
        let formatId: UInt32
        let generation: Int
        let refused: Bool
    }

    private struct OwnFileRequest {
        let isSize: Bool
        let count: Int
    }

    private struct ServedRequest {
        let isSize: Bool
        let count: Int
    }

    public override init() {}

    public override var name: String { "cliprdr" }

    // The server's clipboard endpoint reads the chunk headers itself: the core sets CHANNEL_FLAG_SHOW_PROTOCOL
    // on every chunk of this channel.
    public override var options: UInt32 {
        StaticChannelOptions.initialized | StaticChannelOptions.encryptRdp | StaticChannelOptions.showProtocol
    }

    // The server is ready, formats may be announced. Also raised when the server's clipboard starts over in
    // the middle of a session; whatever was under way then has been answered with nil before.
    public var onReady: (() throws -> Void)?

    // Something was copied on the remote desktop.
    public var onRemoteFormats: (([ClipFormat]) throws -> Void)?

    // The server's answer to a format list this side sent - one event per list, in their order. That is every
    // announceFormats made while ready, and the list the channel sends by itself when the server becomes ready
    // and the application did not announce anything from its onReady handler.
    public var onFormatsAcknowledged: ((Bool) throws -> Void)?

    // The server pastes: answer with sendData.
    public var onDataRequested: ((UInt32) throws -> Void)?

    // The answer to requestData, in the order of the requests; nil = refused.
    public var onDataReceived: (([UInt8]?) throws -> Void)?

    // The server reads a file this side offered: answer with sendFileContents or sendFileSize.
    public var onFileContentsRequested: ((FileContentsRequest) throws -> Void)?

    // The answer to requestFileSize (eight bytes, see fileSize) or requestFileRange: stream id, data;
    // nil = refused.
    public var onFileContentsReceived: ((UInt32, [UInt8]?) throws -> Void)?

    // The server wants the file list this side offers right now kept readable under this id, also after the
    // clipboard here has changed - until it unlocks the id. Its file contents requests then name the id.
    public var onLocked: ((UInt32) throws -> Void)?

    public var onUnlocked: ((UInt32) throws -> Void)?

    public var isReady: Bool { gate { ready } }

    // Both sides can read files in ranges: a file list is worth announcing and worth asking for.
    public var canTransferFiles: Bool { agreed(Self.streamFileClip) }

    // Both sides lock and unlock file lists.
    public var canLock: Bool { agreed(Self.canLockData) }

    // Positions beyond 2 GB may be asked of the server.
    public var supportsHugeFiles: Bool { agreed(Self.hugeFiles) }

    // The file size out of the answer to requestFileSize, or nil when the data is not one.
    public static func fileSize(_ data: [UInt8]?) -> Int64? {
        guard let data, data.count == 8 else {
            return nil
        }

        var size: UInt64 = 0
        for i in 0..<8 { size |= UInt64(data[i]) << (8 * UInt64(i)) }
        return size <= UInt64(Int64.max) ? Int64(size) : nil
    }

    // Tells the server what this side's clipboard offers now (an empty list: nothing). Before the server is
    // ready the list is kept and sent when it is. Throws ChannelArgumentError for a list that cannot be sent.
    public func announceFormats(_ formats: [ClipFormat]) throws {
        var length: Int64 = 0
        for format in formats {
            if let name = format.name, name.utf16.contains(0) {
                throw ChannelArgumentError("A clipboard format is missing, or its name contains a NUL.")
            }

            length += 4 + Int64((format.name?.utf16.count ?? 0) + 1) * 2
        }

        if length > Int64(Self.maxFormatListLength) {
            throw ChannelArgumentError("The format list is longer than \(Self.maxFormatListLength) bytes.")
        }

        gate {
            local = formats
            localCurrent = true
            if ready {
                queueFormatList(formats)
            }
        }

        flush()
    }

    // Asks the server for the data of one of the formats it announced. The answer comes as onDataReceived.
    public func requestData(_ formatId: UInt32) {
        var after: [() -> Void] = []
        gate {
            let refused = !ready || !Self.listed(remote, formatId)
            if !requestOutstanding && waiting.isEmpty {
                if refused {
                    later(&after) { self.raiseData(nil) }
                } else {
                    queueDataRequest(formatId)
                }
            } else if waiting.count >= Self.maxWaitingRequests {
                note(&after, "too many data requests are waiting; one is refused")
                later(&after) { self.raiseData(nil) }
            } else {
                // Refused or not, it waits for its turn: the answers come in the order of the requests.
                waiting.append(WaitingRequest(formatId: formatId, generation: remoteGeneration, refused: refused))
            }
        }

        flush()
        Self.run(after)
    }

    // Answers the oldest onDataRequested that has no answer yet; nil refuses it.
    public func sendData(_ data: [UInt8]?) {
        var after: [() -> Void] = []
        gate {
            if serverDataRequests == 0 {
                note(&after, "there is no data request of the server to answer")
            } else {
                serverDataRequests -= 1
                queueDataResponse(data)
            }
        }

        flush()
        Self.run(after)
    }

    // Asks for the size of a file from the server's file list. The answer comes as onFileContentsReceived with
    // this stream id, which must not be in use by another request (ChannelArgumentError).
    public func requestFileSize(_ streamId: UInt32, index: Int, clipDataId: UInt32? = nil) throws {
        try requestFileContents(streamId, index, true, 0, 8, clipDataId)
    }

    // Asks for count bytes of a file from the server's file list, starting at offset. The answer is shorter
    // only where the file ends.
    public func requestFileRange(_ streamId: UInt32, index: Int, offset: Int64, count: Int, clipDataId: UInt32? = nil) throws {
        try requestFileContents(streamId, index, false, offset, count, clipDataId)
    }

    // Answers an onFileContentsRequested for a range; nil refuses the request (of either kind).
    public func sendFileContents(_ streamId: UInt32, _ data: [UInt8]?) {
        answerFileContents(streamId, data, false)
    }

    // Answers an onFileContentsRequested for a size.
    public func sendFileSize(_ streamId: UInt32, _ size: Int64) throws {
        if size < 0 {
            throw ChannelArgumentError("A file size is not negative.")
        }

        var data = [UInt8](repeating: 0, count: 8)
        for i in 0..<8 { data[i] = UInt8((UInt64(size) >> (8 * UInt64(i))) & 0xFF) }
        answerFileContents(streamId, data, true)
    }

    // Asks the server to keep the file list it offers right now readable under this id, also after its
    // clipboard has changed. Pass the id to the file requests that mean that list, and unlock it when done.
    // False when the server does not do locks, or the id is locked already.
    @discardableResult public func lock(_ clipDataId: UInt32) -> Bool {
        let locked: Bool = gate {
            if !ready || flags & Self.canLockData == 0 || ownLocks.count >= Self.maxLocks || !ownLocks.insert(clipDataId).inserted {
                return false
            }

            outbox.add(Self.message(Self.typeLock, 0, 4).u32(clipDataId).toArray())
            return true
        }
        guard locked else { return false }

        flush()
        return true
    }

    // False when the id is not locked.
    @discardableResult public func unlock(_ clipDataId: UInt32) -> Bool {
        let unlocked: Bool = gate {
            if ownLocks.remove(clipDataId) == nil {
                return false
            }

            outbox.add(Self.message(Self.typeUnlock, 0, 4).u32(clipDataId).toArray())
            return true
        }
        guard unlocked else { return false }

        flush()
        return true
    }

    public override func receive(_ message: [UInt8]) {
        var reader = ChannelByteReader(message)
        guard let type = reader.u16(), let messageFlags = reader.u16(), let length = reader.u32() else {
            report("dropped a message shorter than its header")
            return
        }

        // More than the header counts is fine - older Windows versions append four bytes (MS-RDPECLIP <1>) -
        // less is not.
        guard let body = reader.bytes(length) else {
            report("dropped message \(type): it says \(length) bytes and has \(reader.remaining)")
            return
        }

        var after: [() -> Void] = []
        var becameReady = false
        gate {
            switch type {
            case Self.typeCapabilities:
                takeCapabilities(body, &after)
            case Self.typeMonitorReady:
                monitorReady(&after)
                becameReady = true
            case Self.typeFormatList:
                serverFormatList(messageFlags, body, &after)
            case Self.typeFormatListResponse:
                serverFormatListResponse(messageFlags, &after)
            case Self.typeFormatDataRequest:
                serverDataRequest(body, &after)
            case Self.typeFormatDataResponse:
                serverDataResponse(messageFlags, body, &after)
            case Self.typeFileContentsRequest:
                serverFileContentsRequest(body, &after)
            case Self.typeFileContentsResponse:
                serverFileContentsResponse(messageFlags, body, &after)
            case Self.typeLock:
                serverLock(body, true, &after)
            case Self.typeUnlock:
                serverLock(body, false, &after)
            case Self.typeTemporaryDirectory:
                note(&after, "ignored a temporary directory, which only a client sends")
            default:
                note(&after, "ignored message \(type), which this client does not know")
            }
        }

        flush()
        Self.run(after)
        if !becameReady {
            return
        }

        // The specification wants a format list from the client now. The application gets the first word; the
        // channel sends the list itself when the application had nothing to say.
        ChannelGuard.raise(onReady, log: log, what: "cliprdr: the handler of Ready")
        gate {
            if ready && firstListDue {
                queueFormatList(localCurrent ? local : [])
            }
        }

        flush()
    }

    public override func closed() {
        var after: [() -> Void] = []
        gate {
            startOver(&after)
            outbox.clear()
            ready = false
            flags = 0
            serverCapabilities = false
            serverFlags = 0
        }

        Self.run(after)
    }

    private func agreed(_ flag: UInt32) -> Bool {
        gate { ready && flags & flag != 0 }
    }

    // ---- the server's messages (all under the lock) -----------------------------------------------------------

    private func takeCapabilities(_ body: [UInt8], _ after: inout [() -> Void]) {
        var reader = ChannelByteReader(body)
        guard let count = reader.u16(), reader.skip(2) else {
            note(&after, "dropped capabilities too short to count their sets")
            return
        }

        // Without a general capability set the defaults apply: no flag at all.
        var flags: UInt32 = 0
        for _ in 0..<Int(count) {
            guard let kind = reader.u16(), let length = reader.u16(), length >= 4, let set = reader.bytes(Int(length) - 4) else {
                note(&after, "dropped capabilities with a set that does not fit")
                return
            }

            if kind == 1 {
                if set.count < 8 {
                    note(&after, "dropped capabilities with a general set that is too short")
                    return
                }

                // The version before the flags is for information only.
                flags = Self.read32(set, 4)
            }
        }

        // They take effect with the monitor ready that follows; until then the session goes on as agreed.
        serverCapabilities = true
        serverFlags = flags
    }

    private func monitorReady(_ after: inout [() -> Void]) {
        // A server that is ready again - its clipboard process was restarted - knows nothing of what was asked
        // of the one before.
        startOver(&after)
        ready = true
        firstListDue = true
        if !serverCapabilities {
            // No capabilities from the server means the defaults on both sides, and no capabilities from here.
            flags = 0
            return
        }

        // What the server cannot do is not offered to it (MS-RDPECLIP 3.2.5.1.3).
        flags = Self.supported & serverFlags
        outbox.add(Self.message(Self.typeCapabilities, 0, 16).u16(1).u16(0).u16(1).u16(12).u32(2).u32(flags).toArray())
    }

    private func serverFormatList(_ messageFlags: UInt16, _ body: [UInt8], _ after: inout [() -> Void]) {
        if !ready {
            note(&after, "ignored a format list from a server that is not ready")
            return
        }

        let formats: [ClipFormat]? = body.count > Self.maxFormatListLength
            ? nil
            : flags & Self.longFormatNames != 0 ? Self.decodeLongNames(body) : Self.decodeShortNames(body, messageFlags & Self.asciiNames != 0)
        guard let formats else {
            note(&after, "refused a format list of \(body.count) bytes that does not hold together")
            outbox.add(Self.message(Self.typeFormatListResponse, Self.responseFail, 0).toArray())
            return
        }

        remote = formats
        remoteGeneration += 1
        localCurrent = false

        // The answer goes out before the application hears of the list: the server waits for it.
        outbox.add(Self.message(Self.typeFormatListResponse, Self.responseOk, 0).toArray())
        later(&after) {
            ChannelGuard.raise(self.onRemoteFormats, formats, log: self.log, what: "cliprdr: the handler of RemoteFormats")
        }
    }

    private func serverFormatListResponse(_ messageFlags: UInt16, _ after: inout [() -> Void]) {
        if listsUnanswered == 0 {
            note(&after, "ignored an answer to a format list that was never sent")
            return
        }

        let accepted = Self.succeeded(messageFlags)
        listsUnanswered -= 1

        // After a refused list every request of the server has to be refused (MS-RDPECLIP 3.1.5.2.4), until
        // it accepts a later one.
        listRefused = !accepted
        later(&after) {
            ChannelGuard.raise(self.onFormatsAcknowledged, accepted, log: self.log, what: "cliprdr: the handler of FormatsAcknowledged")
        }
    }

    private func serverDataRequest(_ body: [UInt8], _ after: inout [() -> Void]) {
        if !ready {
            note(&after, "ignored a data request from a server that is not ready")
            return
        }

        // Whatever is wrong with a request, it gets its answer: the paste on the other side waits for it.
        if body.count < 4 {
            note(&after, "refused a data request too short for its format")
            queueDataResponse(nil)
            return
        }

        let formatId = Self.read32(body, 0)
        if listRefused || !Self.listed(local, formatId) {
            note(&after, "refused a data request for format \(formatId), which is not on offer")
            queueDataResponse(nil)
            return
        }

        if serverDataRequests >= Self.maxServerDataRequests {
            note(&after, "refused a data request: too many are waiting for the application")
            queueDataResponse(nil)
            return
        }

        serverDataRequests += 1
        later(&after) {
            ChannelGuard.raise(self.onDataRequested, formatId, log: self.log, what: "cliprdr: the handler of DataRequested")
        }
    }

    private func serverDataResponse(_ messageFlags: UInt16, _ body: [UInt8], _ after: inout [() -> Void]) {
        if !requestOutstanding {
            note(&after, "ignored data nobody asked for")
            return
        }

        requestOutstanding = false
        let data = Self.succeeded(messageFlags) ? body : nil
        later(&after) { self.raiseData(data) }
        nextRequest(&after)
    }

    private func serverFileContentsRequest(_ body: [UInt8], _ after: inout [() -> Void]) {
        var reader = ChannelByteReader(body)
        guard ready, let streamId = reader.u32() else {
            note(&after, "ignored a file request that cannot be answered")
            return
        }

        guard let index = reader.u32(), let kind = reader.u32(), let low = reader.u32(), let high = reader.u32(), let count = reader.u32() else {
            note(&after, "refused a file request that is too short")
            queueFileRefusal(streamId)
            return
        }

        // The lock id is there when the length in the header covers it, not when bytes happen to follow.
        let clipDataId = reader.u32()
        let size = kind == Self.fileContentsSize
        let position = UInt64(high) << 32 | UInt64(low)
        var refusal: String?
        if flags & Self.streamFileClip == 0 {
            refusal = "file transfer was not agreed on"
        } else if listRefused {
            refusal = "the server refused the format list"
        } else if !size && kind != Self.fileContentsRange {
            refusal = "it wants neither a size nor a range (\(kind))"
        } else if index > UInt32(Int32.max) {
            refusal = "the file index is negative"
        } else if !size && (position > UInt64(Int64.max) || count > UInt32(Self.maxRangeServed)) {
            refusal = "the range (\(count) bytes at \(position)) is out of bounds"
        } else if servedCount >= Self.maxFileRequests {
            refusal = "too many are waiting for the application"
        }

        if let refusal {
            note(&after, "refused a file request: " + refusal)
            queueFileRefusal(streamId)
            return
        }

        // A size is asked for with a position of zero and a count of eight; whatever else the fields say
        // means nothing.
        let request = FileContentsRequest(
            streamId: streamId, index: Int(index), isSizeRequest: size, offset: size ? 0 : Int64(position), count: size ? 8 : Int(count),
            clipDataId: clipDataId)
        served[streamId, default: []].append(ServedRequest(isSize: request.isSizeRequest, count: request.count))
        servedCount += 1
        later(&after) {
            ChannelGuard.raise(self.onFileContentsRequested, request, log: self.log, what: "cliprdr: the handler of FileContentsRequested")
        }
    }

    private func serverFileContentsResponse(_ messageFlags: UInt16, _ body: [UInt8], _ after: inout [() -> Void]) {
        if body.count < 4 {
            note(&after, "dropped file contents too short for their stream id")
            return
        }

        let streamId = Self.read32(body, 0)
        guard let request = fileRequests.removeValue(forKey: streamId) else {
            note(&after, "ignored file contents nobody asked for (stream \(streamId))")
            return
        }

        let contents = Array(body[4...])
        var data: [UInt8]?
        if Self.succeeded(messageFlags) {
            if request.isSize && contents.count >= 8 {
                data = Array(contents[0..<8])
            } else if !request.isSize && contents.count <= request.count {
                data = contents
            } else {
                note(&after, "refused file contents of \(contents.count) bytes that are not what was asked for (stream \(streamId))")
            }
        }

        later(&after) { self.raiseFile(streamId, data) }
    }

    private func serverLock(_ body: [UInt8], _ locks: Bool, _ after: inout [() -> Void]) {
        if !ready || flags & Self.canLockData == 0 || body.count < 4 {
            note(&after, "ignored a lock message that was not agreed on or is too short")
            return
        }

        let id = Self.read32(body, 0)
        if locks {
            if serverLocks.count >= Self.maxLocks && !serverLocks.contains(id) {
                note(&after, "ignored a lock: the server holds too many")
                return
            }

            if serverLocks.insert(id).inserted {
                later(&after) { ChannelGuard.raise(self.onLocked, id, log: self.log, what: "cliprdr: the handler of Locked") }
            }
        } else if serverLocks.remove(id) != nil {
            // An unlock for an id that is not locked is ignored (MS-RDPECLIP 3.1.5.3.4).
            later(&after) { ChannelGuard.raise(self.onUnlocked, id, log: self.log, what: "cliprdr: the handler of Unlocked") }
        }
    }

    // ---- what goes out (all under the lock) --------------------------------------------------------------------

    private func queueFormatList(_ formats: [ClipFormat]) {
        firstListDue = false
        listsUnanswered += 1
        outbox.add(flags & Self.longFormatNames != 0 ? Self.encodeLongNames(formats) : Self.encodeShortNames(formats))
    }

    private func queueDataRequest(_ formatId: UInt32) {
        requestOutstanding = true
        outbox.add(Self.message(Self.typeFormatDataRequest, 0, 4).u32(formatId).toArray())
    }

    // A refusal carries no data (MS-RDPECLIP 3.1.5.4.3).
    private func queueDataResponse(_ data: [UInt8]?) {
        if let data {
            outbox.add(Self.message(Self.typeFormatDataResponse, Self.responseOk, data.count).bytes(data).toArray())
        } else {
            outbox.add(Self.message(Self.typeFormatDataResponse, Self.responseFail, 0).toArray())
        }
    }

    private func queueFileResponse(_ streamId: UInt32, _ data: ArraySlice<UInt8>) {
        outbox.add(Self.message(Self.typeFileContentsResponse, Self.responseOk, 4 + data.count).u32(streamId).bytes(data).toArray())
    }

    private func queueFileRefusal(_ streamId: UInt32) {
        outbox.add(Self.message(Self.typeFileContentsResponse, Self.responseFail, 4).u32(streamId).toArray())
    }

    // Sends the next request that still means something. One that was made for an announcement the server
    // has replaced since, or for a format it never offered, is answered with nil instead - in its turn.
    private func nextRequest(_ after: inout [() -> Void]) {
        while !requestOutstanding && !waiting.isEmpty {
            let next = waiting.removeFirst()
            if next.refused || next.generation != remoteGeneration {
                later(&after) { self.raiseData(nil) }
                continue
            }

            queueDataRequest(next.formatId)
        }
    }

    // The exchange with the server begins again, or ends. Everything this side asked for and will never hear
    // of again is answered with nil, and what the server asked for is forgotten: an answer would go to
    // somebody who no longer waits for it.
    private func startOver(_ after: inout [() -> Void]) {
        let requests = waiting.count + (requestOutstanding ? 1 : 0)
        for _ in 0..<requests {
            later(&after) { self.raiseData(nil) }
        }

        for streamId in fileRequests.keys.sorted() {
            later(&after) { self.raiseFile(streamId, nil) }
        }

        waiting.removeAll()
        fileRequests.removeAll()
        served.removeAll()
        ownLocks.removeAll()
        serverLocks.removeAll()
        remote = []
        remoteGeneration += 1
        requestOutstanding = false
        serverDataRequests = 0
        servedCount = 0
        listsUnanswered = 0
        listRefused = false
        firstListDue = false
    }

    private func requestFileContents(_ streamId: UInt32, _ index: Int, _ size: Bool, _ offset: Int64, _ count: Int, _ clipDataId: UInt32?) throws {
        var after: [() -> Void] = []
        try gate {
            if fileRequests[streamId] != nil {
                // Refusing through the event would answer the request that owns the id.
                throw ChannelArgumentError("Stream id \(streamId) belongs to a request that has no answer yet.")
            }

            // Without huge-file support a server takes positions below 2 GB only (MS-RDPECLIP 2.2.5.3).
            let sendable = ready
                && flags & Self.streamFileClip != 0
                && index >= 0 && index <= Int(Int32.max)
                && offset >= 0
                && count >= 1 && count <= Self.maxRangeRequest
                && (offset <= Int64(Int32.max) || flags & Self.hugeFiles != 0)
                && (clipDataId.map { ownLocks.contains($0) } ?? true)
                && fileRequests.count < Self.maxFileRequests
            if !sendable {
                later(&after) { self.raiseFile(streamId, nil) }
            } else {
                fileRequests[streamId] = OwnFileRequest(isSize: size, count: count)
                let message = Self.message(Self.typeFileContentsRequest, 0, clipDataId == nil ? 24 : 28)
                    .u32(streamId)
                    .u32(UInt32(index))
                    .u32(size ? Self.fileContentsSize : Self.fileContentsRange)
                    .u32(UInt32(truncatingIfNeeded: offset))
                    .u32(UInt32(truncatingIfNeeded: offset >> 32))
                    .u32(UInt32(count))
                if let clipDataId {
                    message.u32(clipDataId)
                }

                outbox.add(message.toArray())
            }
        }

        flush()
        Self.run(after)
    }

    private func answerFileContents(_ streamId: UInt32, _ data: [UInt8]?, _ size: Bool) {
        var after: [() -> Void] = []
        gate {
            guard var waitingRequests = served[streamId], !waitingRequests.isEmpty else {
                note(&after, "there is no file request of the server to answer (stream \(streamId))")
                return
            }

            let request = waitingRequests.removeFirst()
            servedCount -= 1
            served[streamId] = waitingRequests.isEmpty ? nil : waitingRequests

            if let data {
                if request.isSize != size {
                    // The server would read a size as contents, or contents as a size.
                    note(&after, "refused to answer a file request with the wrong kind of answer (stream \(streamId))")
                    queueFileRefusal(streamId)
                } else if data.count > request.count {
                    note(&after, "cut an answer of \(data.count) bytes down to the \(request.count) the server asked for (stream \(streamId))")
                    queueFileResponse(streamId, data[0..<request.count])
                } else {
                    queueFileResponse(streamId, data[...])
                }
            } else {
                queueFileRefusal(streamId)
            }
        }

        flush()
        Self.run(after)
    }

    private func flush() {
        outbox.flush(send, log: log, channel: name)
    }

    private func raiseData(_ data: [UInt8]?) {
        ChannelGuard.raise(onDataReceived, data, log: log, what: "cliprdr: the handler of DataReceived")
    }

    private func raiseFile(_ streamId: UInt32, _ data: [UInt8]?) {
        ChannelGuard.raise(onFileContentsReceived, streamId, data, log: log, what: "cliprdr: the handler of FileContentsReceived")
    }

    // What has to wait until the lock is released: events and log lines, in the order they came up.
    private func later(_ after: inout [() -> Void], _ action: @escaping () -> Void) {
        after.append(action)
    }

    private func note(_ after: inout [() -> Void], _ message: String) {
        later(&after) { self.report(message) }
    }

    private static func run(_ after: [() -> Void]) {
        for action in after {
            action()
        }
    }

    // A response succeeded when it says so and does not say the opposite as well.
    private static func succeeded(_ flags: UInt16) -> Bool {
        flags & responseOk != 0 && flags & responseFail == 0
    }

    private static func listed(_ formats: [ClipFormat], _ formatId: UInt32) -> Bool {
        formats.contains { $0.id == formatId }
    }

    private static func read32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }

    // ---- the wire formats ----------------------------------------------------------------------------------------

    private static func message(_ type: UInt16, _ flags: UInt16, _ length: Int) -> ChannelByteWriter {
        ChannelByteWriter(headerLength + length).u16(type).u16(flags).u32(UInt32(length))
    }

    // CLIPRDR_LONG_FORMAT_NAME: the id, then the name in UTF-16 with its terminator - which is all there is of
    // a format without a name.
    private static func encodeLongNames(_ formats: [ClipFormat]) -> [UInt8] {
        var length = 0
        for format in formats {
            length += 4 + ((format.name?.utf16.count ?? 0) + 1) * 2
        }

        let message = message(typeFormatList, 0, length)
        for format in formats {
            message.u32(format.id)
            if let name = format.name, !name.isEmpty {
                message.bytes(ChannelText.utf16LE(name.utf16))
            }

            message.u16(0)
        }

        return message.toArray()
    }

    // CLIPRDR_SHORT_FORMAT_NAME: the id and 32 bytes of name, here always UTF-16 - 15 characters and the
    // terminator - as Windows clients send it. A longer name is cut (MS-RDPECLIP 2.2.3.1.1.1).
    private static func encodeShortNames(_ formats: [ClipFormat]) -> [UInt8] {
        let message = message(typeFormatList, 0, formats.count * (4 + shortNameLength))
        for format in formats {
            let name = Array((format.name ?? "").utf16)
            var units = min(name.count, shortNameLength / 2 - 1)
            if units > 0 && UTF16.isLeadSurrogate(name[units - 1]) {
                units -= 1
            }

            var field = ChannelText.utf16LE(name[0..<units])
            field += [UInt8](repeating: 0, count: shortNameLength - field.count)
            message.u32(format.id).bytes(field)
        }

        return message.toArray()
    }

    private static func decodeLongNames(_ data: [UInt8]) -> [ClipFormat]? {
        var formats: [ClipFormat] = []
        var at = 0
        while at < data.count {
            guard data.count - at >= 4 else {
                return nil
            }

            let id = read32(data, at)
            at += 4
            var end = -1
            var i = at
            while i + 1 < data.count {
                if data[i] == 0 && data[i + 1] == 0 {
                    end = i
                    break
                }
                i += 2
            }

            if end < 0 {
                return nil
            }

            formats.append(ClipFormat(id, end == at ? nil : ChannelText.string(utf16LE: data[at..<end])))
            at = end + 2
        }

        return formats
    }

    private static func decodeShortNames(_ data: [UInt8], _ ascii: Bool) -> [ClipFormat]? {
        if data.count % (4 + shortNameLength) != 0 {
            return nil
        }

        var formats: [ClipFormat] = []
        formats.reserveCapacity(data.count / (4 + shortNameLength))
        var at = 0
        while at < data.count {
            let id = read32(data, at)
            let field = Array(data[(at + 4)..<(at + 4 + shortNameLength)])
            let name: String
            if ascii {
                let end = field.firstIndex(of: 0) ?? field.count
                name = ChannelText.string(latin1: field[0..<end])
            } else {
                // A name that fills the field has no terminator.
                var end = field.count
                var i = 0
                while i < field.count {
                    if field[i] == 0 && field[i + 1] == 0 {
                        end = i
                        break
                    }
                    i += 2
                }

                name = ChannelText.string(utf16LE: field[0..<end])
            }

            formats.append(ClipFormat(id, name.isEmpty ? nil : name))
            at += 4 + shortNameLength
        }

        return formats
    }
}

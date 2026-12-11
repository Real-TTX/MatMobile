import Foundation

// Matgate Mat.Remote/Rdp/Channels/ChannelReassembler.cs.
//
// Puts the chunks of one static channel together again (MS-RDPBCGR 3.1.5.2.2.1). One reassembler per channel:
// the chunks of a message arrive in order and nothing of the same channel comes in between.
public final class ChannelReassembler {
    // What one message may come to. The server announces the length with the first chunk; a longer one is
    // refused before a byte of it is kept.
    public static let maxMessageLength = 64 * 1024 * 1024

    // What is set aside when a long message starts. The announced length is only a claim until the bytes
    // arrive: the buffer grows with what was really sent.
    static let firstReservation = 64 * 1024

    private let limit: Int
    private var buffer: [UInt8]?
    private var reserved = 0
    private var expected = 0

    // A channel whose messages are known to be small can be held to less than maxMessageLength.
    public init(maxMessageLength: Int = ChannelReassembler.maxMessageLength) {
        limit = min(max(maxMessageLength, 0), ChannelReassembler.maxMessageLength)
    }

    // Where dropped chunks are reported.
    public var log: ((String) -> Void)?

    /// What the message under way really holds in memory (its buffer's capacity): the tests check that an announced length reserves
    /// nothing (C#: GC.GetAllocatedBytesForCurrentThread).
    var reservedCapacity: Int { buffer?.capacity ?? 0 }

    public func add(_ chunk: [UInt8]) -> [UInt8]? {
        add(chunk[...])
    }

    // Feeds one chunk (header included). Returns the complete message when the LAST chunk has arrived.
    // The message then belongs to the caller: the reassembler does not touch that memory again.
    public func add(_ chunk: ArraySlice<UInt8>) -> [UInt8]? {
        if chunk.count < ChannelChunks.headerLength {
            drop("a chunk too short for its header")
            return nil
        }

        let start = chunk.startIndex
        let total = Self.u32(chunk, start)
        let flags = Self.u32(chunk, start + 4)
        let data = chunk[(start + ChannelChunks.headerLength)...]

        if flags & (ChannelChunks.flagSuspend | ChannelChunks.flagResume) != 0 {
            // A signal about the traffic as a whole (a session being shadowed), not a piece of a message.
            return nil
        }

        if flags & ChannelChunks.flagCompressed != 0 {
            drop("a compressed chunk, which this client never asked for")
            return nil
        }

        if total > UInt32(limit) {
            drop("a message of \(total) bytes, more than the \(limit) allowed")
            return nil
        }

        let first = flags & ChannelChunks.flagFirst != 0
        let last = flags & ChannelChunks.flagLast != 0
        let length = Int(total)

        if first {
            if buffer != nil {
                drop("a message that was never finished")
            }

            if last {
                // The usual case: the whole message in one chunk.
                if data.count != length {
                    drop("a message announced with \(length) bytes that carries \(data.count)")
                    return nil
                }

                return Array(data)
            }

            if data.count > length {
                drop("a first chunk of \(data.count) bytes for a message announced with \(length)")
                return nil
            }

            var fresh = [UInt8]()
            reserved = min(length, max(data.count, Self.firstReservation))
            fresh.reserveCapacity(reserved)
            buffer = fresh
            expected = length
        } else if buffer == nil {
            if !last && data.count == length {
                // No flags and no sequence under way: complete as it is (MS-RDPBCGR 3.1.5.2.2).
                return Array(data)
            }

            drop("a chunk without the first chunk of its message")
            return nil
        } else if length != expected {
            drop("a chunk announcing \(length) bytes inside a message of \(expected)")
            return nil
        }

        let received = buffer!.count
        if data.count > expected - received {
            drop("more data than the \(expected) bytes announced")
            return nil
        }

        if received + data.count > reserved {
            reserved = min(expected, max(reserved * 2, received + data.count))
            buffer!.reserveCapacity(reserved)
        }

        buffer!.append(contentsOf: data)
        if !last {
            return nil
        }

        if buffer!.count != expected {
            drop("a message announced with \(expected) bytes that ended after \(buffer!.count)")
            return nil
        }

        // The buffer never grows past the announced length, so a finished message fills it exactly.
        let message = buffer!
        buffer = nil
        return message
    }

    // Forgets a message under way (the session ended, or the channel starts over).
    public func reset() {
        buffer = nil
        reserved = 0
        expected = 0
    }

    // Whatever was collected goes with it: after a chunk that does not fit, the rest of its message cannot be
    // trusted either. The next chunk flagged FIRST starts clean.
    private func drop(_ what: String) {
        reset()
        ChannelGuard.log(log, "channel chunks: dropped " + what)
    }

    private static func u32(_ data: ArraySlice<UInt8>, _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }
}

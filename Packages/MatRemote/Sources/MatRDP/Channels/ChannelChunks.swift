import Foundation

// Matgate Mat.Remote/Rdp/Channels/ChannelChunks.cs.
//
// Cuts a channel message into the chunks a Virtual Channel PDU carries (MS-RDPBCGR 2.2.6.1 and 3.1.5.2.1).
public enum ChannelChunks {
    // CHANNEL_PDU_HEADER: the total length of the message and the flags, 4 bytes each.
    public static let headerLength = 8

    // CHANNEL_CHUNK_LENGTH: what a chunk may carry unless the server's Virtual Channel Capability Set says more.
    public static let defaultChunkSize = 1600

    // The largest VCChunkSize a server may announce (MS-RDPBCGR 2.2.7.1.10).
    public static let maxChunkSize = 16256

    public static let flagFirst: UInt32 = 0x0000_0001
    public static let flagLast: UInt32 = 0x0000_0002
    public static let flagShowProtocol: UInt32 = 0x0000_0010
    public static let flagSuspend: UInt32 = 0x0000_0020
    public static let flagResume: UInt32 = 0x0000_0040
    public static let flagCompressed: UInt32 = 0x0020_0000

    // The chunk size to send with, from the VCChunkSize of the server's capability set (0 when it had none).
    // A value outside what the specification allows is not believed.
    public static func chunkSize(_ announced: UInt32) -> Int {
        announced >= UInt32(defaultChunkSize) && announced <= UInt32(maxChunkSize) ? Int(announced) : defaultChunkSize
    }

    // Splits a message into chunks, each prefixed with its CHANNEL_PDU_HEADER. An empty message is one chunk
    // without data. (C#: the span handed to emit is only good during the call; here every chunk is an array of
    // its own. A chunk size below 1 is a programming error: a precondition, where C# throws.)
    //
    // showProtocol sets CHANNEL_FLAG_SHOW_PROTOCOL on every chunk and belongs to the channels announced with
    // CHANNEL_OPTION_SHOW_PROTOCOL, and only to them. The specification asks for the flag on all chunked data
    // (3.1.5.2.1), but a Windows server takes it as "this endpoint reads the chunk headers itself" and hands
    // them to an endpoint that never asked for them; FreeRDP and IronRDP go by the channel's option as well.
    public static func split(_ message: [UInt8], chunkSize: Int, showProtocol: Bool, emit: ([UInt8]) throws -> Void) rethrows {
        precondition(chunkSize >= 1, "A chunk size is at least 1.")
        var offset = 0
        repeat {
            let count = min(chunkSize, message.count - offset)
            var flags: UInt32 = showProtocol ? flagShowProtocol : 0
            if offset == 0 {
                flags |= flagFirst
            }

            if offset + count == message.count {
                flags |= flagLast
            }

            var chunk = [UInt8]()
            chunk.reserveCapacity(headerLength + count)
            appendU32(&chunk, UInt32(message.count))
            appendU32(&chunk, flags)
            chunk.append(contentsOf: message[offset..<offset + count])
            try emit(chunk)
            offset += count
        } while offset < message.count
    }

    private static func appendU32(_ buffer: inout [UInt8], _ value: UInt32) {
        buffer.append(UInt8(value & 0xFF))
        buffer.append(UInt8((value >> 8) & 0xFF))
        buffer.append(UInt8((value >> 16) & 0xFF))
        buffer.append(UInt8(value >> 24))
    }
}

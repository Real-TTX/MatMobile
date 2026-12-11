import Foundation

// Matgate Mat.Remote/Rdp/Channels/StaticChannel.cs.
//
// One static virtual channel of an RDP session (MS-RDPBCGR 1.3.3): a named, lossless stream of messages next to
// the picture. The core announces the channel while connecting, cuts what Send hands it into chunks and gives
// Receive what the server sent, put together again.
//
// A channel is a state machine over bytes - it never touches a socket. Everything it receives comes from the
// remote server and is treated as hostile: a message that does not hold together is dropped and reported
// through Log, it never throws out of Receive and never spoils the state for the message after it.
open class StaticChannel {
    public init() {}

    // At most seven ASCII characters; the server finds its end of the channel by this name.
    open var name: String { fatalError("A static channel names itself.") }

    // What the core announces for this channel in its CHANNEL_DEF (MS-RDPBCGR 2.2.1.3.4.1). Compression is
    // never among it: the reassembler refuses compressed chunks.
    open var options: UInt32 { StaticChannelOptions.initialized | StaticChannelOptions.encryptRdp }

    // Set by the core before the session starts. Takes one complete channel message; the core chunks it.
    // The channel never touches a buffer again after handing it over, and calls this without holding a lock.
    // A throw means the connection is going down: the channel reports it and goes on.
    public var send: (([UInt8]) throws -> Void)?

    public var log: ((String) -> Void)?

    // One complete, reassembled message from the server.
    open func receive(_ message: [UInt8]) {}

    // The session is active, the channel may talk.
    open func opened() {}

    // The session is over. A channel forgets what it negotiated, so the same object can serve the next session.
    open func closed() {}

    // The core hands every channel the same log, so a line says which channel it is about.
    public func report(_ message: String) {
        ChannelGuard.log(log, name + ": " + message)
    }
}

// The CHANNEL_DEF option flags (MS-RDPBCGR 2.2.1.3.4.1).
public enum StaticChannelOptions {
    public static let initialized: UInt32 = 0x8000_0000
    public static let encryptRdp: UInt32 = 0x4000_0000
    public static let encryptServerToClient: UInt32 = 0x2000_0000
    public static let encryptClientToServer: UInt32 = 0x1000_0000
    public static let priorityHigh: UInt32 = 0x0800_0000
    public static let priorityMedium: UInt32 = 0x0400_0000
    public static let priorityLow: UInt32 = 0x0200_0000
    public static let compressRdp: UInt32 = 0x0080_0000
    public static let compress: UInt32 = 0x0040_0000

    // The channel's endpoint on the server reads the chunk headers itself: every chunk of such a channel has
    // to carry CHANNEL_FLAG_SHOW_PROTOCOL (pass showProtocol to ChannelChunks.split).
    public static let showProtocol: UInt32 = 0x0020_0000
    public static let remoteControlPersistent: UInt32 = 0x0010_0000
}

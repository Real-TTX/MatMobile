import Foundation

// Matgate Mat.Remote/Rdp/Channels/DynamicChannel.cs.
//
// One dynamic virtual channel (MS-RDPEDYC): a named stream of messages inside the "drdynvc" static channel.
// The client does not open it - it listens under a name, and the server opens the channel when one of its
// components wants to talk to that listener. Register the listener with DynamicChannels before the session
// starts.
//
// Like a static channel, this is a state machine over bytes whose input is the remote server's: Receive drops
// and reports what does not hold together and never throws on it. (In Swift receive, opened and closed may be
// declared `throws` by a listener; DynamicChannels reports what they throw, as the C# catches an exception.)
open class DynamicChannel {
    public init() {}

    // The listener's name, as the server asks for it (ANSI characters, the case counts).
    open var name: String { fatalError("A dynamic channel names itself.") }

    // Set by DynamicChannels when the server opens the channel, nil again when it is closed. Takes one
    // complete message of any length; it is cut into the pieces the protocol allows on its way out.
    public var send: (([UInt8]) throws -> Void)? {
        get { gate { sendValue } }
        set { gate { sendValue = newValue } }
    }

    // Set by DynamicChannels (to its own log) unless it has been set before.
    public var log: ((String) -> Void)? {
        get { gate { logValue } }
        set { gate { logValue = newValue } }
    }

    private let gate = ChannelLock()
    private var sendValue: (([UInt8]) throws -> Void)?
    private var logValue: ((String) -> Void)?

    // One complete message from the server.
    open func receive(_ message: [UInt8]) throws {}

    // The server opened the channel; send works from here on.
    open func opened() throws {}

    // The channel is closed - by the server, by DynamicChannels.close or because the session ended.
    open func closed() throws {}

    public func report(_ message: String) {
        ChannelGuard.log(log, name + ": " + message)
    }
}

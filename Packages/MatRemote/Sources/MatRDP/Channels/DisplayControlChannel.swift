import Foundation

// Matgate Mat.Remote/Rdp/Channels/DisplayControlChannel.cs.
//
// The display control channel (MS-RDPEDISP): how a client tells the server that its window has another size.
// The server opens the channel and says what it can take; from then on the client may send a monitor layout
// whenever the size changes. Nothing comes back on this channel - when the server takes the layout it
// deactivates the session and brings it up again in the new size (MS-RDPBCGR 1.3.1.3), and when it does not,
// nothing happens at all.
public final class DisplayControlChannel: DynamicChannel {
    public static let channelName = "Microsoft::Windows::RDS::DisplayControl"

    // What a monitor may measure (MS-RDPEDISP 2.2.2.2.1). The width must be even on top of that.
    public static let minWidth = 200
    public static let minHeight = 200
    public static let maxMonitorWidth = 8192
    public static let maxMonitorHeight = 8192

    private static let typeMonitorLayout: UInt32 = 0x0000_0002
    private static let typeCapabilities: UInt32 = 0x0000_0005
    private static let headerLength = 8
    private static let monitorLength = 40
    private static let primary: UInt32 = 0x0000_0001

    private let gate = ChannelLock()
    private var ready = false
    private var maxMonitorsValue = 0
    private var factorA = 0
    private var factorB = 0
    private var maxAreaValue: Int64 = 0

    public override init() {}

    public override var name: String { Self.channelName }

    // The server said what it takes: setSize works. Raised again when the server says it anew.
    public var onReady: (() throws -> Void)?

    public var isReady: Bool { gate { ready } }

    // What the server announced (0 before it did): how many monitors it takes, and the two factors whose
    // product with that number is the largest area all monitors together may cover, in pixels.
    public var maxMonitors: Int { gate { maxMonitorsValue } }

    public var maxAreaFactorA: Int { gate { factorA } }

    public var maxAreaFactorB: Int { gate { factorB } }

    public var maxArea: Int64 { gate { maxAreaValue } }

    // The widest and the highest a desktop of one monitor can be on this server (0 before it is ready). Both at
    // once may be more than the area allows; fit says what a size comes to.
    public var maxWidth: Int { gate { ready ? Int(min(Int64(Self.maxMonitorWidth), maxAreaValue / Int64(Self.minHeight))) & ~1 : 0 } }

    public var maxHeight: Int { gate { ready ? Int(min(Int64(Self.maxMonitorHeight), maxAreaValue / Int64(Self.minWidth))) : 0 } }

    // Asks for a desktop of one monitor in this size. The size is brought within what the protocol and the
    // server allow first (see fit). False when the server is not ready for it; true says the request went
    // out, not that the server will follow it.
    @discardableResult public func setSize(width: Int, height: Int) -> Bool {
        let send = send
        let area: Int64? = gate { ready && send != nil ? maxAreaValue : nil }
        guard let area, let send else { return false }

        let size = Self.fit(width, height, area)

        // One primary monitor at 0,0. The physical size stays 0, which a server has to ignore (anything
        // outside 10 to 10000 mm is), no rotation, and scale factors of 100 percent.
        let layout = ChannelByteWriter(Self.headerLength + 8 + Self.monitorLength)
            .u32(Self.typeMonitorLayout)
            .u32(UInt32(Self.headerLength + 8 + Self.monitorLength))
            .u32(UInt32(Self.monitorLength))
            .u32(1)
            .u32(Self.primary)
            .u32(0)
            .u32(0)
            .u32(UInt32(size.width))
            .u32(UInt32(size.height))
            .u32(0)
            .u32(0)
            .u32(0)
            .u32(100)
            .u32(100)
            .toArray()
        do {
            try send(layout)
        } catch {
            report("sending the monitor layout failed: " + ChannelGuard.describe(error))
            return false
        }

        return true
    }

    // The size setSize would ask for: at least 200 by 200, at most 8192 by 8192, an even width, and - keeping
    // the proportions as far as possible - no more area than the server announced.
    public func fit(width: Int, height: Int) -> (width: Int, height: Int) {
        Self.fit(width, height, maxArea)
    }

    public override func receive(_ message: [UInt8]) {
        var reader = ChannelByteReader(message)
        guard let type = reader.u32(), let length = reader.u32() else {
            report("dropped a message shorter than its header")
            return
        }

        if type != Self.typeCapabilities {
            report("ignored message \(type), which this client does not know")
            return
        }

        // The length counts the header in; more bytes than it says are not looked at.
        guard length >= UInt32(Self.headerLength + 12), length <= UInt32(message.count),
              let monitors = reader.u32(), let factorA = reader.u32(), let factorB = reader.u32()
        else {
            report("dropped capabilities that are too short")
            return
        }

        // C#: a UInt128. Monitors times one factor fits into 64 bits; the second factor makes it 128.
        let product = (UInt64(monitors) * UInt64(factorA)).multipliedFullWidth(by: UInt64(factorB))
        if product.high == 0 && product.low < UInt64(Self.minWidth * Self.minHeight) {
            // No monitor fits into that; a server that says so cannot be asked for anything.
            report("ignored capabilities that leave no room for a monitor (\(monitors) x \(factorA) x \(factorB))")
            return
        }

        gate {
            ready = true
            maxMonitorsValue = Int(min(monitors, UInt32(Int32.max)))
            self.factorA = Int(min(factorA, UInt32(Int32.max)))
            self.factorB = Int(min(factorB, UInt32(Int32.max)))
            maxAreaValue = product.high != 0 || product.low > UInt64(Int64.max) ? Int64.max : Int64(product.low)
        }

        ChannelGuard.raise(onReady, log: log, what: Self.channelName + ": the handler of Ready")
    }

    public override func closed() {
        gate {
            ready = false
            maxMonitorsValue = 0
            factorA = 0
            factorB = 0
            maxAreaValue = 0
        }
    }

    private static func fit(_ width: Int, _ height: Int, _ maxArea: Int64) -> (width: Int, height: Int) {
        var width = min(max(width, minWidth), maxMonitorWidth) & ~1
        var height = min(max(height, minHeight), maxMonitorHeight)
        if maxArea <= 0 || Int64(width) * Int64(height) <= maxArea {
            return (width, height)
        }

        // Both sides shrink by the same factor; rounding down keeps the result inside the area.
        let scale = (Double(maxArea) / Double(Int64(width) * Int64(height))).squareRoot()
        width = max(minWidth, Int(Double(width) * scale) & ~1)
        height = max(minHeight, Int(Double(height) * scale))

        // Where one side hit its minimum the other has to give way.
        if Int64(width) * Int64(height) > maxArea {
            if width == minWidth {
                height = Int(max(Int64(minHeight), maxArea / Int64(width)))
            } else {
                width = Int(max(Int64(minWidth), maxArea / Int64(height))) & ~1
            }
        }

        return (width, height)
    }
}

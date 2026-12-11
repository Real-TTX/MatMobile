import Foundation
import MatRemoteCore

/// One message of Matgate's screen protocol: its op ("screen.tiles"), its data and the raw payload after the header.
public struct ScreenMessage: Sendable, Equatable {
    public var op: String
    public var data: [String: ScreenJSON]
    public var payload: [UInt8]
    public init(op: String, data: [String: ScreenJSON] = [:], payload: [UInt8] = []) {
        self.op = op; self.data = data; self.payload = payload
    }
}

/// The wire (Matgate's AgentWire, ThixGate MatgateScreen.Encode/Decode): every message, both ways, is ONE binary WebSocket message of
/// `[UInt32 big-endian length of the header][the header: UTF-8 JSON {"kind":"evt","op":…,"data":{…}}][the payload]`.
public enum ScreenWire {
    /// The largest message accepted: a 4096 x 2304 screen that did not compress at all is 36 MiB (ThixGate allows 48 MiB; the socket 64 MiB).
    public static let maxMessageBytes = 64 * 1024 * 1024

    public static func encode(_ op: String, _ data: [String: ScreenJSON] = [:], payload: [UInt8] = []) -> [UInt8] {
        // {"kind":"evt","op":…,"data":…} in this order, as C#'s JsonObject writes it.
        var header: [UInt8] = []
        ScreenJSON.writeObject([("kind", .string("evt")), ("op", .string(op)), ("data", .object(data))], into: &header)
        var message: [UInt8] = []
        message.reserveCapacity(4 + header.count + payload.count)
        let length = UInt32(header.count)
        message.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        message.append(contentsOf: header)
        message.append(contentsOf: payload)
        return message
    }

    public static func encode(_ message: ScreenMessage) -> [UInt8] {
        encode(message.op, message.data, payload: message.payload)
    }

    /// Throws ProtocolError when the message does not hold a header.
    public static func decode(_ message: [UInt8]) throws -> ScreenMessage {
        if message.count < 4 {
            throw ProtocolError("Message too short.")
        }
        let headerLength = Int(Int32(bitPattern: UInt32(message[0]) << 24 | UInt32(message[1]) << 16 | UInt32(message[2]) << 8 | UInt32(message[3])))
        if headerLength < 2 || headerLength > message.count - 4 {
            throw ProtocolError("Invalid header length.")
        }
        let header: ScreenJSON
        do {
            header = try ScreenJSON.parse(message[4..<(4 + headerLength)])
        } catch {
            throw ProtocolError("The header is no JSON.")
        }
        guard case .object(var fields) = header else { throw ProtocolError("No header.") }
        let data = fields.removeValue(forKey: "data")?.fields ?? [:]
        return ScreenMessage(op: fields["op"]?.text ?? "", data: data, payload: Array(message[(4 + headerLength)...]))
    }
}

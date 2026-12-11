import Foundation

/// A JSON value of Matgate's screen protocol, kept as it came: whole numbers stay `Int64` (a tile's `seq` is a C# long), fractions `Double`.
/// What C#'s `JsonNode` is to ThixGate's MatgateScreen; MatKit's `JSONValue` is the app's, but MatRemote depends on nothing of the app.
public enum ScreenJSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([ScreenJSON])
    case object([String: ScreenJSON])

    public subscript(key: String) -> ScreenJSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    /// A number (ThixGate's `TryGetValue<double>`): nil for anything else, a bool too.
    public var number: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value.isFinite ? value : nil
        default: return nil
        }
    }

    /// A whole number, clamped (ThixGate's `Number`: a fraction is cut off). `Double(Int64.max)` is 2^63, one past the largest Int64: the
    /// bounds are checked with `>=`/`<=`, since `Int64(2^63)` traps where C# saturates.
    public var integer: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value.isFinite:
            let whole = value.rounded(.towardZero)
            if whole >= 9_223_372_036_854_775_808.0 { return .max }
            if whole <= -9_223_372_036_854_775_808.0 { return .min }
            return Int64(whole)
        default: return nil
        }
    }

    public var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// A flag as Matgate's `ScreenJson.Flag` reads one: `true`, or a number other than 0.
    public var flag: Bool {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        default: return false
        }
    }

    public var fields: [String: ScreenJSON]? {
        if case .object(let fields) = self { return fields }
        return nil
    }

    public var items: [ScreenJSON]? {
        if case .array(let items) = self { return items }
        return nil
    }
}

// MARK: - Reading

extension ScreenJSON: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ScreenJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: ScreenJSON].self))
        }
    }

    /// Parses UTF-8 JSON. Throws `DecodingError`; the wire turns it into a ProtocolError.
    public static func parse<C: Collection>(_ bytes: C) throws -> ScreenJSON where C.Element == UInt8 {
        try JSONDecoder().decode(ScreenJSON.self, from: Data(bytes))
    }
}

// MARK: - Writing

extension ScreenJSON {
    /// Compact JSON, keys sorted (the same message is the same bytes), `/` not escaped.
    public func serialized() -> [UInt8] {
        var out: [UInt8] = []
        write(into: &out)
        return out
    }

    func write(into out: inout [UInt8]) {
        switch self {
        case .null:
            out.append(contentsOf: Array("null".utf8))
        case .bool(let value):
            out.append(contentsOf: Array((value ? "true" : "false").utf8))
        case .int(let value):
            out.append(contentsOf: Array(String(value).utf8))
        case .double(let value):
            if !value.isFinite {
                out.append(contentsOf: Array("null".utf8))
            } else if value == value.rounded(), abs(value) < 1e15 {
                out.append(contentsOf: Array(String(Int64(value)).utf8))
            } else {
                out.append(contentsOf: Array(String(value).utf8))
            }
        case .string(let value):
            ScreenJSON.writeString(value, into: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                item.write(into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let fields):
            ScreenJSON.writeObject(fields.sorted { $0.key < $1.key }, into: &out)
        }
    }

    static func writeObject(_ fields: [(key: String, value: ScreenJSON)], into out: inout [UInt8]) {
        out.append(UInt8(ascii: "{"))
        for (index, field) in fields.enumerated() {
            if index > 0 { out.append(UInt8(ascii: ",")) }
            writeString(field.key, into: &out)
            out.append(UInt8(ascii: ":"))
            field.value.write(into: &out)
        }
        out.append(UInt8(ascii: "}"))
    }

    static func writeString(_ value: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case 0x0A: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case 0x0D: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case 0x09: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0..<0x20:
                out.append(contentsOf: Array(String(format: "\\u%04x", byte).utf8))
            default:
                out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}

// MARK: - Literals (messages written in code read like the C# JsonObjects)

extension ScreenJSON: ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral, ExpressibleByNilLiteral {
    public init(dictionaryLiteral elements: (String, ScreenJSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(arrayLiteral elements: ScreenJSON...) { self = .array(elements) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(nilLiteral: ()) { self = .null }
}

public extension Dictionary where Key == String, Value == ScreenJSON {
    /// ThixGate's `Number`: a whole number of the field, 0 when it is none, clamped to C#'s int as `Math.Clamp(number, int.MinValue,
    /// int.MaxValue)` does. Int32 bounds keep sums like `x + width` far from overflowing an Int (and `Int(Double(Int.max))` would trap).
    func number(_ name: String) -> Int {
        guard let value = self[name]?.number else { return 0 }
        return Int(Swift.max(Double(Int32.min), Swift.min(Double(Int32.max), value.rounded(.towardZero))))
    }

    /// ThixGate's `ScreenText`: the field when it is a string.
    func text(_ name: String) -> String? { self[name]?.text }

    func flag(_ name: String) -> Bool { self[name]?.flag ?? false }
}

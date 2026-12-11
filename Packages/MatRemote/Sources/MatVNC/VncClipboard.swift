import CZlib
import Foundation
import MatRemoteCore

// Matgate Mat.Remote/Vnc/VncClipboard.cs: the clipboard's text on its way to and from the server. The protocol's own messages carry Latin-1 and
// nothing else. The Extended Clipboard extension rides on the same two messages (a negative length marks it) and carries UTF-8: each side says
// what it can do ("caps"), announces that it has something ("notify"), asks for it ("request") and gets it zlib-compressed ("provide").
enum VncClipboard {
    static let maxTextBytes = 16 * 1024 * 1024

    // The formats (MatGate only takes text) and the actions, as bits of the flags.
    static let text: UInt32 = 1
    static let formats: UInt32 = 0xFFFF
    static let caps: UInt32 = 1 << 24
    static let request: UInt32 = 1 << 25
    static let peek: UInt32 = 1 << 26
    static let notify: UInt32 = 1 << 27
    static let provide: UInt32 = 1 << 28

    /// What MatGate can do. The size it takes without being asked is zero: the server then announces a new text, MatGate asks for it, and there
    /// is never a doubt about what a message that arrives means.
    static func capsMessage() -> [UInt8] {
        message(flags: caps | text | request | peek | notify | provide, data: [0, 0, 0, 0])
    }

    /// An action that carries nothing but its flags.
    static func actionMessage(_ flags: UInt32) -> [UInt8] {
        message(flags: flags, data: [])
    }

    /// The text itself, as the extension wants it: UTF-8, lines ending with CR LF, a zero at the end, and its length in front – all of that
    /// zlib-compressed. Nil when the text is too long to be sent.
    static func provideMessage(_ text: String) -> [UInt8]? {
        let encoded = Array(withCarriageReturns(text).utf8)
        if encoded.count >= maxTextBytes { return nil }

        var plain = VncSecurity.bigEndian32(UInt32(encoded.count + 1))
        plain.append(contentsOf: encoded)
        plain.append(0)
        return message(flags: provide | self.text, data: Inflater.compress(plain, level: Z_BEST_SPEED))
    }

    /// The protocol's own message: Latin-1, lines ending with a line feed. What Latin-1 cannot say becomes a question mark. Nil when the text is
    /// too long to be sent.
    static func plainMessage(_ text: String) -> [UInt8]? {
        let encoded = latin1(withLineFeeds(text))
        if encoded.count > maxTextBytes { return nil }

        var message: [UInt8] = [6, 0, 0, 0]
        message.reserveCapacity(8 + encoded.count)
        message.append(contentsOf: VncSecurity.bigEndian32(UInt32(encoded.count)))
        message.append(contentsOf: encoded)
        return message
    }

    /// The text out of a "provide" (the part after the flags). Nil when there is none in it that can be used: the message is already off the
    /// line then, so the picture goes on.
    static func providedText(flags: UInt32, packed: [UInt8]) -> String? {
        if flags & text == 0 { return nil }

        // Text is the lowest format, so it comes first. The stream is read only as far as the text goes: a server may or may not have closed it
        // properly behind that.
        let inflater = VncInflater()
        inflater.begin(VncReader(bytes: packed), length: Int64(packed.count))
        do {
            let header = try inflater.readExactly(4)
            let size = UInt32(header[0]) << 24 | UInt32(header[1]) << 16 | UInt32(header[2]) << 8 | UInt32(header[3])
            if size > UInt32(maxTextBytes) { return nil }
            let text = try inflater.readExactly(Int(size))
            return received(String(decoding: text, as: UTF8.self))
        } catch {
            return nil
        }
    }

    static func plainText(_ latin1: [UInt8]) -> String {
        received(String(String.UnicodeScalarView(latin1.map { Unicode.Scalar($0) })))
    }

    /// Latin-1 bytes of a text; every Unicode scalar beyond it becomes a question mark.
    static func latin1(_ text: String) -> [UInt8] {
        let utf8 = Array(text.utf8)
        if !utf8.contains(where: { $0 >= 0x80 }) { return utf8 }
        return text.unicodeScalars.map { $0.value < 0x100 ? UInt8($0.value) : UInt8(ascii: "?") }
    }

    // Some servers send the terminating zero along; and whatever a server ends its lines with, a line ends with a line feed for whoever gets the
    // text.
    private static func received(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last, last == "\0" { scalars.removeLast() }
        return withLineFeeds(String(scalars))
    }

    static func withLineFeeds(_ text: String) -> String {
        if !text.unicodeScalars.contains("\r") { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func withCarriageReturns(_ text: String) -> String {
        if !text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) { return text }
        return withLineFeeds(text).replacingOccurrences(of: "\n", with: "\r\n")
    }

    // A ClientCutText in its extended form: the length is negative and counts the flags and what follows.
    private static func message(flags: UInt32, data: [UInt8]) -> [UInt8] {
        var message: [UInt8] = [6, 0, 0, 0]
        message.reserveCapacity(12 + data.count)
        message.append(contentsOf: VncSecurity.bigEndian32(UInt32(bitPattern: -Int32(4 + data.count))))
        message.append(contentsOf: VncSecurity.bigEndian32(flags))
        message.append(contentsOf: data)
        return message
    }
}

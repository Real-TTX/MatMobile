import Foundation

// Matgate Mat.Remote/Rdp/Channels/ClipboardText.cs.
//
// CF_UNICODETEXT as Windows keeps it on the clipboard: UTF-16LE, lines ending in CR LF, a terminating NUL.
public enum ClipboardText {
    public static let formatId = ClipboardFormats.unicodeText

    // A string to clipboard data. Line feeds become CR LF (those that already have their CR stay), and
    // the text ends at its first NUL - the other side would not read past it anyway.
    public static func encode(_ text: String) -> [UInt8] {
        var units = Array(text.utf16)
        if let end = units.firstIndex(of: 0) {
            units.removeSubrange(end...)
        }

        var windows: [UInt16] = []
        windows.reserveCapacity(units.count + 16)
        for i in 0..<units.count {
            if units[i] == 0x0A && (i == 0 || units[i - 1] != 0x0D) {
                windows.append(0x0D)
            }

            windows.append(units[i])
        }

        // Two bytes more than the text: the terminating NUL.
        return ChannelText.utf16LE(windows) + [0, 0]
    }

    // Clipboard data to a string: up to the first NUL (or the end, when the terminator is missing),
    // CR LF as a plain line feed. Half a surrogate pair comes out as U+FFFD, so the result is always text.
    public static func decode<C: Collection>(_ data: C) -> String where C.Element == UInt8 {
        let bytes = Array(data)
        let length = bytes.count & ~1
        var units: [UInt16] = []
        units.reserveCapacity(length / 2)
        var i = 0
        while i < length {
            let unit = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
            if unit == 0 {
                break
            }
            units.append(unit)
            i += 2
        }

        // CR LF becomes LF (C#: Replace("\r\n", "\n") on the string; on the code units it is the same).
        var lines: [UInt16] = []
        lines.reserveCapacity(units.count)
        for index in 0..<units.count where !(units[index] == 0x0D && index + 1 < units.count && units[index + 1] == 0x0A) {
            lines.append(units[index])
        }

        return String(decoding: lines, as: UTF16.self)
    }
}

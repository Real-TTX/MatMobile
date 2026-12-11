import Foundation

// The keyboard: scan codes, so the machine's own layout applies – Matgate Agent/AgentScreenPage.cs (the browser's SCAN, EXTENDED, KEYSYM,
// KEYSYM_BY_SCAN, scanOf, keysymOf, key) and ThixGate Sessions/KeyMap.cs in Swift. A hardware key of iOS comes as its USB HID usage
// (UIKey.keyCode, the values of UIKeyboardHIDUsage); the standard USB-HID ↔ DOM KeyboardEvent.code map turns it into the browser's key
// name, and from there Matgate's tables give the set-1 scancode with its E0 flag (RDP) and the X11 keysym (VNC).

/// A key as the engines take it: the PC/AT scancode (set 1) with the extended (E0) flag for RDP and the X11 keysym for VNC (0 = none).
public struct KeyCode: Sendable, Hashable, CustomStringConvertible {
    public var scancode: UInt16
    public var extended: Bool
    public var keysym: UInt32
    public init(scancode: UInt16, extended: Bool, keysym: UInt32) {
        self.scancode = scancode; self.extended = extended; self.keysym = keysym
    }
    public var description: String {
        String(format: "%@0x%02X ks 0x%X", extended ? "E0 " : "", scancode, keysym)
    }
    /// The input for this key pressed or let go.
    public func input(down: Bool, altGr: Bool = false) -> RemoteInput {
        .key(scancode: scancode, extended: extended, keysym: keysym, down: down, altGr: altGr)
    }
}

public enum KeyTables {
    // ---- keyboard: scan codes, so the machine's own layout applies ------------------------------------------
    /// The browser's SCAN: DOM code → set-1 scancode without E0.
    public static let scan: [String: UInt16] = [
        "Escape": 0x01, "Digit1": 0x02, "Digit2": 0x03, "Digit3": 0x04, "Digit4": 0x05, "Digit5": 0x06, "Digit6": 0x07, "Digit7": 0x08, "Digit8": 0x09,
        "Digit9": 0x0a, "Digit0": 0x0b,
        "Minus": 0x0c, "Equal": 0x0d, "Backspace": 0x0e, "Tab": 0x0f, "KeyQ": 0x10, "KeyW": 0x11, "KeyE": 0x12, "KeyR": 0x13, "KeyT": 0x14, "KeyY": 0x15,
        "KeyU": 0x16, "KeyI": 0x17,
        "KeyO": 0x18, "KeyP": 0x19, "BracketLeft": 0x1a, "BracketRight": 0x1b, "Enter": 0x1c, "ControlLeft": 0x1d, "KeyA": 0x1e, "KeyS": 0x1f, "KeyD": 0x20,
        "KeyF": 0x21,
        "KeyG": 0x22, "KeyH": 0x23, "KeyJ": 0x24, "KeyK": 0x25, "KeyL": 0x26, "Semicolon": 0x27, "Quote": 0x28, "Backquote": 0x29, "ShiftLeft": 0x2a,
        "Backslash": 0x2b,
        "KeyZ": 0x2c, "KeyX": 0x2d, "KeyC": 0x2e, "KeyV": 0x2f, "KeyB": 0x30, "KeyN": 0x31, "KeyM": 0x32, "Comma": 0x33, "Period": 0x34, "Slash": 0x35,
        "ShiftRight": 0x36,
        "NumpadMultiply": 0x37, "AltLeft": 0x38, "Space": 0x39, "CapsLock": 0x3a, "F1": 0x3b, "F2": 0x3c, "F3": 0x3d, "F4": 0x3e, "F5": 0x3f, "F6": 0x40,
        "F7": 0x41,
        "F8": 0x42, "F9": 0x43, "F10": 0x44, "ScrollLock": 0x46, "Numpad7": 0x47, "Numpad8": 0x48, "Numpad9": 0x49, "NumpadSubtract": 0x4a,
        "Numpad4": 0x4b,
        "Numpad5": 0x4c, "Numpad6": 0x4d, "NumpadAdd": 0x4e, "Numpad1": 0x4f, "Numpad2": 0x50, "Numpad3": 0x51, "Numpad0": 0x52, "NumpadDecimal": 0x53,
        "IntlBackslash": 0x56, "F11": 0x57, "F12": 0x58, "IntlRo": 0x73, "F13": 0x64, "F14": 0x65, "F15": 0x66, "F16": 0x67, "F17": 0x68, "F18": 0x69,
        "F19": 0x6a,
    ]

    /// The browser's EXTENDED: DOM code → set-1 scancode with E0.
    public static let extended: [String: UInt16] = [
        "NumpadEnter": 0x1c, "ControlRight": 0x1d, "NumpadDivide": 0x35, "PrintScreen": 0x37, "AltRight": 0x38, "NumLock": 0x45, "Home": 0x47,
        "ArrowUp": 0x48,
        "PageUp": 0x49, "ArrowLeft": 0x4b, "ArrowRight": 0x4d, "End": 0x4f, "ArrowDown": 0x50, "PageDown": 0x51, "Insert": 0x52, "Delete": 0x53,
        "MetaLeft": 0x5b, "MetaRight": 0x5c, "ContextMenu": 0x5d, "OSLeft": 0x5b, "OSRight": 0x5c,
    ]

    /// The browser's KEYSYM: the X11 keysyms of the keys that type no character (by DOM code; a few also by the key's name).
    public static let keysym: [String: UInt32] = [
        "Backspace": 0xff08, "Tab": 0xff09, "Enter": 0xff0d, "NumpadEnter": 0xff8d, "Escape": 0xff1b, "Delete": 0xffff, "Home": 0xff50,
        "ArrowLeft": 0xff51,
        "ArrowUp": 0xff52, "ArrowRight": 0xff53, "ArrowDown": 0xff54, "PageUp": 0xff55, "PageDown": 0xff56, "End": 0xff57, "Insert": 0xff63,
        "ShiftLeft": 0xffe1, "ShiftRight": 0xffe2, "ControlLeft": 0xffe3, "ControlRight": 0xffe4, "AltLeft": 0xffe9, "AltRight": 0xffea,
        "MetaLeft": 0xffeb, "MetaRight": 0xffec, "OSLeft": 0xffeb, "OSRight": 0xffec, "CapsLock": 0xffe5, "NumLock": 0xff7f, "ScrollLock": 0xff14,
        "Pause": 0xff13, "ContextMenu": 0xff67, "PrintScreen": 0xff61, "Space": 0x20,
        "F1": 0xffbe, "F2": 0xffbf, "F3": 0xffc0, "F4": 0xffc1, "F5": 0xffc2, "F6": 0xffc3, "F7": 0xffc4, "F8": 0xffc5, "F9": 0xffc6, "F10": 0xffc7,
        "F11": 0xffc8, "F12": 0xffc9,
    ]

    /// Keys that come without a keyboard event (the key bar, Ctrl+V after a paste): the browser's KEYSYM_BY_SCAN, keyed as there by the
    /// scancode in decimal with an "e" for E0.
    public static let keysymByScan: [String: UInt32] = [
        "1": 0xff1b, "15": 0xff09, "14": 0xff08, "28": 0xff0d, "29": 0xffe3, "56": 0xffe9, "83e": 0xffff, "75e": 0xff51, "72e": 0xff52, "80e": 0xff54,
        "77e": 0xff53, "91e": 0xffeb, "47": 0x76,
    ]

    /// The keysym AltGr sends (the browser's keysymOf for the key "AltGraph"): ISO_Level3_Shift.
    public static let altGraphKeysym: UInt32 = 0xfe03

    /// The standard USB HID usage (keyboard page 0x07; UIKeyboardHIDUsage) → DOM KeyboardEvent.code (W3C "UI Events KeyboardEvent code
    /// Values", the table Chromium's keycode converter and the browsers use). Only the usages a key of Matgate's tables can have, and the
    /// few more a keyboard of an iPad sends (they map to a code the tables do not know: no scancode).
    public static let domCodeByHIDUsage: [Int: String] = {
        var map: [Int: String] = [:]
        // 0x04–0x1D: the letters.
        for (offset, letter) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { map[0x04 + offset] = "Key\(letter)" }
        // 0x1E–0x27: 1…9, 0.
        for digit in 1...9 { map[0x1D + digit] = "Digit\(digit)" }
        map[0x27] = "Digit0"
        let named: [Int: String] = [
            0x28: "Enter", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab", 0x2C: "Space", 0x2D: "Minus", 0x2E: "Equal", 0x2F: "BracketLeft",
            0x30: "BracketRight", 0x31: "Backslash",
            // Keyboard Non-US # and ~ (the key left of Enter on ISO keyboards): the code is Backslash, set 1 has one scancode for both.
            0x32: "Backslash",
            0x33: "Semicolon", 0x34: "Quote", 0x35: "Backquote", 0x36: "Comma", 0x37: "Period", 0x38: "Slash", 0x39: "CapsLock",
            0x46: "PrintScreen", 0x47: "ScrollLock", 0x48: "Pause", 0x49: "Insert", 0x4A: "Home", 0x4B: "PageUp", 0x4C: "Delete", 0x4D: "End",
            0x4E: "PageDown", 0x4F: "ArrowRight", 0x50: "ArrowLeft", 0x51: "ArrowDown", 0x52: "ArrowUp",
            0x53: "NumLock", 0x54: "NumpadDivide", 0x55: "NumpadMultiply", 0x56: "NumpadSubtract", 0x57: "NumpadAdd", 0x58: "NumpadEnter",
            0x62: "Numpad0", 0x63: "NumpadDecimal", 0x64: "IntlBackslash", 0x65: "ContextMenu", 0x66: "Power", 0x67: "NumpadEqual",
            0x85: "NumpadComma", 0x87: "IntlRo", 0x88: "KanaMode", 0x89: "IntlYen", 0x8A: "Convert", 0x8B: "NonConvert", 0x90: "Lang1", 0x91: "Lang2",
            0xE0: "ControlLeft", 0xE1: "ShiftLeft", 0xE2: "AltLeft", 0xE3: "MetaLeft", 0xE4: "ControlRight", 0xE5: "ShiftRight", 0xE6: "AltRight",
            0xE7: "MetaRight",
        ]
        map.merge(named) { $1 }
        // 0x3A–0x45: F1…F12; 0x68–0x73: F13…F24.
        for number in 1...12 { map[0x39 + number] = "F\(number)" }
        for number in 13...24 { map[0x68 + number - 13] = "F\(number)" }
        // 0x59–0x61: the keypad's 1…9.
        for digit in 1...9 { map[0x58 + digit] = "Numpad\(digit)" }
        return map
    }()

    /// The DOM code of a HID usage (nil: not a key the tables know a name for).
    public static func domCode(hidUsage usage: Int) -> String? { domCodeByHIDUsage[usage] }

    /// The browser's scanOf for a DOM code: SCAN first, then EXTENDED; the keysym from KEYSYM (0 for a key that types a character – that
    /// keysym comes from the character, `keysym(forCharacter:)`). Nil: no scancode, the key is not sent (as in the browser).
    public static func key(domCode code: String) -> KeyCode? {
        let sym = keysym[code] ?? 0
        if let scancode = scan[code] { return KeyCode(scancode: scancode, extended: false, keysym: sym) }
        if let scancode = extended[code] { return KeyCode(scancode: scancode, extended: true, keysym: sym) }
        return nil
    }

    /// A hardware key by its HID usage (UIKey.keyCode) with the table's keysym (0 for a key that types a character).
    public static func key(hidUsage usage: Int) -> KeyCode? {
        domCode(hidUsage: usage).flatMap { key(domCode: $0) }
    }

    /// What a hardware key of iOS sends (the browser's scanOf + keysymOf): the scancode by the key's position, the keysym from the one
    /// character it types (`characters` of UIKey; when that is a control character – Ctrl held – `unmodified`, its
    /// charactersIgnoringModifiers), else the key's own. `commandIsControl`: Cmd does what Ctrl does on Windows (as the browser on a Mac).
    public static func hardwareKey(hidUsage usage: Int, characters: String, unmodified: String = "", commandIsControl: Bool = true) -> KeyCode? {
        guard var code = domCode(hidUsage: usage) else { return nil }
        // On a Mac, Cmd does what Ctrl does on Windows.
        if commandIsControl, code == "MetaLeft" || code == "MetaRight" {
            code = "ControlLeft"
        }
        guard var result = key(domCode: code) else { return nil }
        if let character = printable(characters) ?? printable(unmodified) {
            result.keysym = keysym(forScalar: character)
        }
        return result
    }

    /// The one visible character of a key's text (the browser: `event.key` of length one), nil for none, more than one or a control
    /// character (iOS gives "\r", "\t", "\u{8}", "\u{1b}" for Enter, Tab, Backspace and Esc; their keysyms are the keys' own).
    static func printable(_ text: String) -> Unicode.Scalar? {
        let scalars = text.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        if scalar.properties.generalCategory == .control { return nil }
        return scalar
    }

    /// The keysym of a character: Latin-1 directly, everything else as 0x01000000 + code point (the X11 rule).
    public static func keysym(forScalar scalar: Unicode.Scalar) -> UInt32 {
        let point = scalar.value
        return point < 0x100 ? point : 0x0100_0000 | point
    }

    /// The keysym of a character typed (one Unicode scalar; nil for anything else).
    public static func keysym(forCharacter text: String) -> UInt32? {
        let scalars = text.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        return keysym(forScalar: scalar)
    }

    /// The keysym of a key that comes without a keyboard event (the browser's KEYSYM_BY_SCAN), 0 when none.
    public static func keysym(byScancode scancode: UInt16, extended: Bool) -> UInt32 {
        keysymByScan["\(scancode)\(extended ? "e" : "")"] ?? 0
    }
}

/// The keys held, so that each is let go as what it was pressed as – the browser's `key(scan, down)` and `releaseAll` (Shift may have gone
/// up first: "A" down, "a" up).
public struct HeldKeys: Sendable {
    private var down: [String: KeyCode] = [:]
    public init() {}

    public var isEmpty: Bool { down.isEmpty }

    /// The input for a key pressed or let go; nil for letting go a key that is not held.
    public mutating func key(_ key: KeyCode, down isDown: Bool, altGr: Bool = false) -> RemoteInput? {
        let id = "\(key.scancode)\(key.extended ? "e" : "")"
        var keysym = key.keysym != 0 ? key.keysym : KeyTables.keysym(byScancode: key.scancode, extended: key.extended)
        if isDown {
            down[id] = KeyCode(scancode: key.scancode, extended: key.extended, keysym: keysym)
        } else {
            // Released as what it was pressed as (Shift may have gone up first: "A" down, "a" up).
            guard let held = down[id] else { return nil }
            keysym = held.keysym != 0 ? held.keysym : keysym
            down[id] = nil
        }
        return .key(scancode: key.scancode, extended: key.extended, keysym: keysym, down: isDown, altGr: isDown && altGr)
    }

    /// Forgets every key; the input to send when one was held (`.releaseAll`), nil otherwise.
    public mutating func releaseAll() -> RemoteInput? {
        defer { down = [:] }
        return down.isEmpty ? nil : .releaseAll
    }
}

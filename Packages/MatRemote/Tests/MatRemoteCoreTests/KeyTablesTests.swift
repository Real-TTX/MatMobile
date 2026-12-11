import XCTest
@testable import MatRemoteCore

// The keyboard tables against what they were made from: Matgate's browser (AgentScreenPage.cs: SCAN, EXTENDED, KEYSYM, KEYSYM_BY_SCAN – the
// pairs copied here from the C# file's JavaScript, 11.12.2026), ThixGate's KeyMap.cs, and the standard USB-HID usages iOS reports.
final class KeyTablesTests: XCTestCase {
    // ---- the browser's tables, as they stand in AgentScreenPage.cs ------------------------------------------------------

    static let jsScan: [String: UInt16] = [
        "Escape": 0x01, "Digit1": 0x02, "Digit2": 0x03, "Digit3": 0x04, "Digit4": 0x05, "Digit5": 0x06, "Digit6": 0x07, "Digit7": 0x08,
        "Digit8": 0x09, "Digit9": 0x0a, "Digit0": 0x0b, "Minus": 0x0c, "Equal": 0x0d, "Backspace": 0x0e, "Tab": 0x0f, "KeyQ": 0x10, "KeyW": 0x11,
        "KeyE": 0x12, "KeyR": 0x13, "KeyT": 0x14, "KeyY": 0x15, "KeyU": 0x16, "KeyI": 0x17, "KeyO": 0x18, "KeyP": 0x19, "BracketLeft": 0x1a,
        "BracketRight": 0x1b, "Enter": 0x1c, "ControlLeft": 0x1d, "KeyA": 0x1e, "KeyS": 0x1f, "KeyD": 0x20, "KeyF": 0x21, "KeyG": 0x22,
        "KeyH": 0x23, "KeyJ": 0x24, "KeyK": 0x25, "KeyL": 0x26, "Semicolon": 0x27, "Quote": 0x28, "Backquote": 0x29, "ShiftLeft": 0x2a,
        "Backslash": 0x2b, "KeyZ": 0x2c, "KeyX": 0x2d, "KeyC": 0x2e, "KeyV": 0x2f, "KeyB": 0x30, "KeyN": 0x31, "KeyM": 0x32, "Comma": 0x33,
        "Period": 0x34, "Slash": 0x35, "ShiftRight": 0x36, "NumpadMultiply": 0x37, "AltLeft": 0x38, "Space": 0x39, "CapsLock": 0x3a, "F1": 0x3b,
        "F2": 0x3c, "F3": 0x3d, "F4": 0x3e, "F5": 0x3f, "F6": 0x40, "F7": 0x41, "F8": 0x42, "F9": 0x43, "F10": 0x44, "ScrollLock": 0x46,
        "Numpad7": 0x47, "Numpad8": 0x48, "Numpad9": 0x49, "NumpadSubtract": 0x4a, "Numpad4": 0x4b, "Numpad5": 0x4c, "Numpad6": 0x4d,
        "NumpadAdd": 0x4e, "Numpad1": 0x4f, "Numpad2": 0x50, "Numpad3": 0x51, "Numpad0": 0x52, "NumpadDecimal": 0x53, "IntlBackslash": 0x56,
        "F11": 0x57, "F12": 0x58, "IntlRo": 0x73, "F13": 0x64, "F14": 0x65, "F15": 0x66, "F16": 0x67, "F17": 0x68, "F18": 0x69, "F19": 0x6a,
    ]
    static let jsExtended: [String: UInt16] = [
        "NumpadEnter": 0x1c, "ControlRight": 0x1d, "NumpadDivide": 0x35, "PrintScreen": 0x37, "AltRight": 0x38, "NumLock": 0x45, "Home": 0x47,
        "ArrowUp": 0x48, "PageUp": 0x49, "ArrowLeft": 0x4b, "ArrowRight": 0x4d, "End": 0x4f, "ArrowDown": 0x50, "PageDown": 0x51, "Insert": 0x52,
        "Delete": 0x53, "MetaLeft": 0x5b, "MetaRight": 0x5c, "ContextMenu": 0x5d, "OSLeft": 0x5b, "OSRight": 0x5c,
    ]
    static let jsKeysym: [String: UInt32] = [
        "Backspace": 0xff08, "Tab": 0xff09, "Enter": 0xff0d, "NumpadEnter": 0xff8d, "Escape": 0xff1b, "Delete": 0xffff, "Home": 0xff50,
        "ArrowLeft": 0xff51, "ArrowUp": 0xff52, "ArrowRight": 0xff53, "ArrowDown": 0xff54, "PageUp": 0xff55, "PageDown": 0xff56, "End": 0xff57,
        "Insert": 0xff63, "ShiftLeft": 0xffe1, "ShiftRight": 0xffe2, "ControlLeft": 0xffe3, "ControlRight": 0xffe4, "AltLeft": 0xffe9,
        "AltRight": 0xffea, "MetaLeft": 0xffeb, "MetaRight": 0xffec, "OSLeft": 0xffeb, "OSRight": 0xffec, "CapsLock": 0xffe5, "NumLock": 0xff7f,
        "ScrollLock": 0xff14, "Pause": 0xff13, "ContextMenu": 0xff67, "PrintScreen": 0xff61, "Space": 0x20,
        "F1": 0xffbe, "F2": 0xffbf, "F3": 0xffc0, "F4": 0xffc1, "F5": 0xffc2, "F6": 0xffc3, "F7": 0xffc4, "F8": 0xffc5, "F9": 0xffc6, "F10": 0xffc7,
        "F11": 0xffc8, "F12": 0xffc9,
    ]
    static let jsKeysymByScan: [String: UInt32] = [
        "1": 0xff1b, "15": 0xff09, "14": 0xff08, "28": 0xff0d, "29": 0xffe3, "56": 0xffe9, "83e": 0xffff, "75e": 0xff51, "72e": 0xff52,
        "80e": 0xff54, "77e": 0xff53, "91e": 0xffeb, "47": 0x76,
    ]

    func testTheTablesAreTheBrowsersTables() {
        XCTAssertEqual(KeyTables.scan, Self.jsScan)
        XCTAssertEqual(KeyTables.extended, Self.jsExtended)
        XCTAssertEqual(KeyTables.keysym, Self.jsKeysym)
        XCTAssertEqual(KeyTables.keysymByScan, Self.jsKeysymByScan)
    }

    func testEveryKeyOfTheBrowsersTablesHasAHIDUsage() {
        let reachable = Set(KeyTables.domCodeByHIDUsage.values)
        // OSLeft/OSRight are old names of MetaLeft/MetaRight: no usage names them.
        for code in Set(Self.jsScan.keys).union(Self.jsExtended.keys).subtracting(["OSLeft", "OSRight"]) {
            XCTAssertTrue(reachable.contains(code), code)
        }
    }

    // ---- USB HID usage (UIKey.keyCode) → scancode, E0, keysym ------------------------------------------------------------

    func testHIDUsagesGiveTheScancodeTheE0FlagAndTheKeysymOfTheKey() {
        // (usage, scancode, extended, keysym of the key itself; 0 = the character's)
        let vectors: [(Int, UInt16, Bool, UInt32)] = [
            (0x04, 0x1E, false, 0), (0x1D, 0x2C, false, 0), (0x1E, 0x02, false, 0), (0x27, 0x0B, false, 0),
            (0x28, 0x1C, false, 0xff0d), (0x29, 0x01, false, 0xff1b), (0x2A, 0x0E, false, 0xff08), (0x2B, 0x0F, false, 0xff09),
            (0x2C, 0x39, false, 0x20), (0x2D, 0x0C, false, 0), (0x31, 0x2B, false, 0), (0x32, 0x2B, false, 0), (0x35, 0x29, false, 0),
            (0x39, 0x3A, false, 0xffe5), (0x3A, 0x3B, false, 0xffbe), (0x43, 0x44, false, 0xffc7), (0x44, 0x57, false, 0xffc8),
            (0x45, 0x58, false, 0xffc9), (0x46, 0x37, true, 0xff61), (0x47, 0x46, false, 0xff14), (0x49, 0x52, true, 0xff63),
            (0x4A, 0x47, true, 0xff50), (0x4B, 0x49, true, 0xff55), (0x4C, 0x53, true, 0xffff), (0x4D, 0x4F, true, 0xff57),
            (0x4E, 0x51, true, 0xff56), (0x4F, 0x4D, true, 0xff53), (0x50, 0x4B, true, 0xff51), (0x51, 0x50, true, 0xff54),
            (0x52, 0x48, true, 0xff52), (0x53, 0x45, true, 0xff7f), (0x54, 0x35, true, 0), (0x55, 0x37, false, 0), (0x56, 0x4A, false, 0),
            (0x57, 0x4E, false, 0), (0x58, 0x1C, true, 0xff8d), (0x59, 0x4F, false, 0), (0x61, 0x49, false, 0), (0x62, 0x52, false, 0),
            (0x63, 0x53, false, 0), (0x64, 0x56, false, 0), (0x65, 0x5D, true, 0xff67), (0x68, 0x64, false, 0), (0x6E, 0x6A, false, 0),
            (0x87, 0x73, false, 0), (0xE0, 0x1D, false, 0xffe3), (0xE1, 0x2A, false, 0xffe1), (0xE2, 0x38, false, 0xffe9),
            (0xE3, 0x5B, true, 0xffeb), (0xE4, 0x1D, true, 0xffe4), (0xE5, 0x36, false, 0xffe2), (0xE6, 0x38, true, 0xffea),
            (0xE7, 0x5C, true, 0xffec),
        ]
        for (usage, scancode, extended, keysym) in vectors {
            XCTAssertEqual(KeyTables.key(hidUsage: usage), KeyCode(scancode: scancode, extended: extended, keysym: keysym), String(format: "0x%02X", usage))
        }
    }

    func testKeysTheBrowserDoesNotSendHaveNoScancode() {
        // Pause (no scancode in the tables: the browser sends nothing), Power, the keypad's "=", F20, Lang1, an unknown usage.
        for usage in [0x48, 0x66, 0x67, 0x6F, 0x90, 0x01, 0xFF] {
            XCTAssertNil(KeyTables.key(hidUsage: usage), String(format: "0x%02X", usage))
        }
    }

    func testAHardwareKeyTakesItsKeysymFromTheCharacterItTypes() {
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x04, characters: "a"), KeyCode(scancode: 0x1E, extended: false, keysym: 0x61))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x04, characters: "A"), KeyCode(scancode: 0x1E, extended: false, keysym: 0x41))
        // A German layout: the key of Y types "z"; the scancode stays the key's place, the keysym is the character.
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x1C, characters: "z"), KeyCode(scancode: 0x15, extended: false, keysym: 0x7A))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x34, characters: "ä"), KeyCode(scancode: 0x28, extended: false, keysym: 0xE4))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x08, characters: "€")?.keysym, 0x0100_20AC)
        // Enter, Tab, Backspace and Esc type control characters on iOS: their keysyms are the keys' own.
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x28, characters: "\r")?.keysym, 0xff0d)
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x2B, characters: "\t")?.keysym, 0xff09)
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x2A, characters: "\u{8}")?.keysym, 0xff08)
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x29, characters: "\u{1b}")?.keysym, 0xff1b)
        // Ctrl+C types "\u{3}": the character without the modifiers counts.
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x06, characters: "\u{3}", unmodified: "c")?.keysym, 0x63)
        // The arrows' "characters" are names (UIKeyInputLeftArrow): the key's own keysym.
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x50, characters: "UIKeyInputLeftArrow"), KeyCode(scancode: 0x4B, extended: true, keysym: 0xff51))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x2C, characters: " ")?.keysym, 0x20)
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0x5F, characters: "7"), KeyCode(scancode: 0x47, extended: false, keysym: 0x37))
    }

    func testCommandDoesWhatControlDoesUnlessItIsTheWindowsKey() {
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0xE3, characters: ""), KeyCode(scancode: 0x1D, extended: false, keysym: 0xffe3))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0xE7, characters: ""), KeyCode(scancode: 0x1D, extended: false, keysym: 0xffe3))
        XCTAssertEqual(KeyTables.hardwareKey(hidUsage: 0xE3, characters: "", commandIsControl: false), KeyCode(scancode: 0x5B, extended: true, keysym: 0xffeb))
    }

    func testPrintableCharactersBecomeKeysymsByTheX11Rule() {
        XCTAssertEqual(KeyTables.keysym(forCharacter: "a"), 0x61)
        XCTAssertEqual(KeyTables.keysym(forCharacter: "~"), 0x7E)
        XCTAssertEqual(KeyTables.keysym(forCharacter: "ß"), 0xDF)
        XCTAssertEqual(KeyTables.keysym(forCharacter: "ÿ"), 0xFF)
        XCTAssertEqual(KeyTables.keysym(forCharacter: "Ā"), 0x0100_0100)
        XCTAssertEqual(KeyTables.keysym(forCharacter: "€"), 0x0100_20AC)
        // One keysym per Unicode scalar – also above the BMP (the browser's code point, not a UTF-16 half).
        XCTAssertEqual(KeyTables.keysym(forCharacter: "😀"), 0x0101_F600)
        XCTAssertNil(KeyTables.keysym(forCharacter: "ab"))
        XCTAssertNil(KeyTables.keysym(forCharacter: ""))
    }

    func testKeysWithoutAKeyboardEventFindTheirKeysymByScancode() {
        XCTAssertEqual(KeyTables.keysym(byScancode: 0x01, extended: false), 0xff1b)
        XCTAssertEqual(KeyTables.keysym(byScancode: 0x2F, extended: false), 0x76)
        XCTAssertEqual(KeyTables.keysym(byScancode: 0x53, extended: true), 0xffff)
        XCTAssertEqual(KeyTables.keysym(byScancode: 0x5B, extended: true), 0xffeb)
        XCTAssertEqual(KeyTables.keysym(byScancode: 0x53, extended: false), 0)
    }

    func testAKeyIsLetGoAsWhatItWasPressedAs() {
        var held = HeldKeys()
        let a = KeyCode(scancode: 0x1E, extended: false, keysym: 0x41)
        XCTAssertEqual(held.key(a, down: true), .key(scancode: 0x1E, extended: false, keysym: 0x41, down: true, altGr: false))
        // Shift went up first: the key now types "a", but it goes up as "A".
        XCTAssertEqual(held.key(KeyCode(scancode: 0x1E, extended: false, keysym: 0x61), down: false),
                       .key(scancode: 0x1E, extended: false, keysym: 0x41, down: false, altGr: false))
        XCTAssertNil(held.key(a, down: false))
        // A key bar key without a keysym gets the one of its scancode.
        XCTAssertEqual(held.key(KeyCode(scancode: 0x53, extended: true, keysym: 0), down: true, altGr: true),
                       .key(scancode: 0x53, extended: true, keysym: 0xffff, down: true, altGr: true))
        XCTAssertEqual(held.releaseAll(), .releaseAll)
        XCTAssertNil(held.releaseAll())
    }

    // ---- ThixGate's KeyMap.cs (the desktop app's map by physical key) ---------------------------------------------------

    /// ThixGate's Scancodes, by the DOM name of Avalonia's PhysicalKey.
    static let thixGateScan: [String: (UInt16, Bool)] = [
        "Escape": (0x01, false), "Digit1": (0x02, false), "Digit2": (0x03, false), "Digit3": (0x04, false), "Digit4": (0x05, false),
        "Digit5": (0x06, false), "Digit6": (0x07, false), "Digit7": (0x08, false), "Digit8": (0x09, false), "Digit9": (0x0A, false),
        "Digit0": (0x0B, false), "Minus": (0x0C, false), "Equal": (0x0D, false), "Backspace": (0x0E, false), "Tab": (0x0F, false),
        "KeyQ": (0x10, false), "KeyW": (0x11, false), "KeyE": (0x12, false), "KeyR": (0x13, false), "KeyT": (0x14, false), "KeyY": (0x15, false),
        "KeyU": (0x16, false), "KeyI": (0x17, false), "KeyO": (0x18, false), "KeyP": (0x19, false), "BracketLeft": (0x1A, false),
        "BracketRight": (0x1B, false), "Enter": (0x1C, false), "ControlLeft": (0x1D, false), "KeyA": (0x1E, false), "KeyS": (0x1F, false),
        "KeyD": (0x20, false), "KeyF": (0x21, false), "KeyG": (0x22, false), "KeyH": (0x23, false), "KeyJ": (0x24, false), "KeyK": (0x25, false),
        "KeyL": (0x26, false), "Semicolon": (0x27, false), "Quote": (0x28, false), "Backquote": (0x29, false), "ShiftLeft": (0x2A, false),
        "Backslash": (0x2B, false), "KeyZ": (0x2C, false), "KeyX": (0x2D, false), "KeyC": (0x2E, false), "KeyV": (0x2F, false),
        "KeyB": (0x30, false), "KeyN": (0x31, false), "KeyM": (0x32, false), "Comma": (0x33, false), "Period": (0x34, false),
        "Slash": (0x35, false), "ShiftRight": (0x36, false), "NumpadMultiply": (0x37, false), "AltLeft": (0x38, false), "Space": (0x39, false),
        "CapsLock": (0x3A, false), "F1": (0x3B, false), "F2": (0x3C, false), "F3": (0x3D, false), "F4": (0x3E, false), "F5": (0x3F, false),
        "F6": (0x40, false), "F7": (0x41, false), "F8": (0x42, false), "F9": (0x43, false), "F10": (0x44, false), "NumLock": (0x45, false),
        "ScrollLock": (0x46, false), "Numpad7": (0x47, false), "Numpad8": (0x48, false), "Numpad9": (0x49, false),
        "NumpadSubtract": (0x4A, false), "Numpad4": (0x4B, false), "Numpad5": (0x4C, false), "Numpad6": (0x4D, false),
        "NumpadAdd": (0x4E, false), "Numpad1": (0x4F, false), "Numpad2": (0x50, false), "Numpad3": (0x51, false), "Numpad0": (0x52, false),
        "NumpadDecimal": (0x53, false), "IntlBackslash": (0x56, false), "F11": (0x57, false), "F12": (0x58, false),
        "NumpadEnter": (0x1C, true), "ControlRight": (0x1D, true), "NumpadDivide": (0x35, true), "PrintScreen": (0x37, true),
        "AltRight": (0x38, true), "Home": (0x47, true), "ArrowUp": (0x48, true), "PageUp": (0x49, true), "ArrowLeft": (0x4B, true),
        "ArrowRight": (0x4D, true), "End": (0x4F, true), "ArrowDown": (0x50, true), "PageDown": (0x51, true), "Insert": (0x52, true),
        "Delete": (0x53, true), "MetaLeft": (0x5B, true), "MetaRight": (0x5C, true), "ContextMenu": (0x5D, true),
    ]
    static let thixGateKeysym: [String: UInt32] = [
        "Escape": 0xFF1B, "Backspace": 0xFF08, "Tab": 0xFF09, "Enter": 0xFF0D, "NumpadEnter": 0xFF8D, "ControlLeft": 0xFFE3,
        "ControlRight": 0xFFE4, "ShiftLeft": 0xFFE1, "ShiftRight": 0xFFE2, "AltLeft": 0xFFE9, "AltRight": 0xFE03, "MetaLeft": 0xFFEB,
        "MetaRight": 0xFFEC, "CapsLock": 0xFFE5, "NumLock": 0xFF7F, "ScrollLock": 0xFF14, "ContextMenu": 0xFF67, "PrintScreen": 0xFF61,
        "Home": 0xFF50, "ArrowLeft": 0xFF51, "ArrowUp": 0xFF52, "ArrowRight": 0xFF53, "ArrowDown": 0xFF54, "PageUp": 0xFF55,
        "PageDown": 0xFF56, "End": 0xFF57, "Insert": 0xFF63, "Delete": 0xFFFF, "Space": 0x0020,
        "F1": 0xFFBE, "F2": 0xFFBF, "F3": 0xFFC0, "F4": 0xFFC1, "F5": 0xFFC2, "F6": 0xFFC3, "F7": 0xFFC4, "F8": 0xFFC5, "F9": 0xFFC6,
        "F10": 0xFFC7, "F11": 0xFFC8, "F12": 0xFFC9,
    ]

    func testThixGatesMapAgreesWithTheBrowserExceptWhereItIsKnownToDiffer() {
        for (code, expected) in Self.thixGateScan {
            guard let key = KeyTables.key(domCode: code) else { XCTFail("\(code) has no scancode"); continue }
            if code == "NumLock" {
                // Known: the browser sends NumLock with E0 (as Windows and FreeRDP: VK_NUMLOCK is an extended key), ThixGate without.
                XCTAssertEqual(key.scancode, expected.0)
                XCTAssertTrue(key.extended)
                continue
            }
            XCTAssertEqual(key.scancode, expected.0, code)
            XCTAssertEqual(key.extended, expected.1, code)
        }
        for (code, expected) in Self.thixGateKeysym {
            if code == "AltRight" {
                // Known: ThixGate's right Alt is AltGr (ISO_Level3_Shift); the browser sends that only for the key "AltGraph".
                XCTAssertEqual(expected, KeyTables.altGraphKeysym)
                XCTAssertEqual(KeyTables.keysym[code], 0xffea)
                continue
            }
            XCTAssertEqual(KeyTables.keysym[code], expected, code)
        }
        // What the browser has more: F13–F19 and the Japanese Ro key.
        XCTAssertEqual(Set(KeyTables.scan.keys).union(KeyTables.extended.keys).subtracting(Self.thixGateScan.keys),
                       ["F13", "F14", "F15", "F16", "F17", "F18", "F19", "IntlRo", "OSLeft", "OSRight"])
    }
}

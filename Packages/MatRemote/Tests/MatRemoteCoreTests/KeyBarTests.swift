import XCTest
@testable import MatRemoteCore

// Matgate tests/unit/KeyBar.Tests/KeyBarTests.cs – the parts of the screen page (the terminal and Guacamole parts are not ported) – and the
// keys of MatGate's key bar against the keyboard tables.
final class KeyBarTests: XCTestCase {
    private func button(_ keys: String...) -> KeyBarButton { KeyBarButton(id: "b", keys: keys) }

    // ---- what may be stored --------------------------------------------------------------------------------------------

    func testModifiersComeFirstAndOnceWhateverTheOrder() {
        XCTAssertEqual(KeyBar.normalize(["delete", "ALT", "ctrl", "Alt"]), ["Ctrl", "Alt", "Delete"])
        XCTAssertEqual(KeyBar.normalize(["Shift", "z", "Ctrl"]), ["Ctrl", "Shift", "Z"])
    }

    func testALetterIsStoredAsItIsPrintedOnTheKey() {
        XCTAssertEqual(KeyBar.normalize(["c"]), ["C"])
        XCTAssertEqual(KeyBar.normalize(["ä"]), ["Ä"])
        XCTAssertEqual(KeyBar.normalize(["|"]), ["|"])
    }

    func testWhatIsNoKeyIsRefused() {
        for key in ["ab", "F13", "\t", "\u{7}"] {
            XCTAssertNil(KeyBar.normalize([key]), key)
        }
    }

    func testMoreThanOneKeyOrNoneIsRefused() {
        XCTAssertNil(KeyBar.normalize(["A", "B"]))
        XCTAssertNil(KeyBar.normalize(["Tab", "Esc"]))
        XCTAssertNil(KeyBar.normalize([]))
        XCTAssertNil(KeyBar.normalize(["", ""]))
    }

    func testOnlyModifiersCanWaitForTheNextKey() {
        XCTAssertEqual(KeyBar.clean(KeyBarButton(keys: ["Ctrl"], sticky: true))?.sticky, true)
        XCTAssertEqual(KeyBar.clean(KeyBarButton(keys: ["Ctrl", "Shift"], sticky: true))?.sticky, true)
        XCTAssertEqual(KeyBar.clean(KeyBarButton(keys: ["Ctrl", "C"], sticky: true))?.sticky, false)
    }

    func testAButtonFromAFileIsCleanedUp() throws {
        let clean = try XCTUnwrap(KeyBar.clean(KeyBarButton(id: "Not An Id", label: "  a label that is far too long  ", keys: ["x", "ctrl"], scope: "moon")))
        XCTAssertTrue(KeyBar.isID(clean.id))
        XCTAssertLessThanOrEqual(clean.label.count, KeyBar.maxLabelLength)
        XCTAssertEqual(clean.keys, ["Ctrl", "X"])
        XCTAssertEqual(clean.scope, KeyBar.scopeAll)
        XCTAssertNil(KeyBar.clean(KeyBarButton(keys: ["nonsense"])))
    }

    func testAFileWithFieldsMissingIsReadAsTheServerReadsIt() throws {
        let json = #"[{"keys":["ctrl","c"]},{"id":"x","label":null,"keys":["Esc"],"scope":"screen"},{"id":"y"}]"#
        let buttons = try JSONDecoder().decode([KeyBarButton].self, from: Data(json.utf8))
        XCTAssertEqual(buttons[0], KeyBarButton(keys: ["ctrl", "c"]))
        XCTAssertEqual(buttons[1], KeyBarButton(id: "x", keys: ["Esc"], scope: KeyBar.scopeScreen))
        let clean = KeyBar.clean(buttons)
        XCTAssertEqual(clean.map(\.keys), [["Ctrl", "C"], ["Esc"]], "a button without keys is none")
        // And back again as it was.
        let again = try JSONDecoder().decode([KeyBarButton].self, from: JSONEncoder().encode(clean))
        XCTAssertEqual(again, clean)
    }

    func testAListKeepsItsOrderDropsWhatIsNoButtonAndHasNoIdTwice() {
        let list = KeyBar.clean([
            KeyBarButton(id: "one", keys: ["Esc"]),
            KeyBarButton(id: "bad", keys: ["A", "B"]),
            KeyBarButton(id: "one", keys: ["Tab"]),
        ])
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].keys, ["Esc"])
        XCTAssertEqual(list[1].keys, ["Tab"])
        XCTAssertNotEqual(list[0].id, list[1].id)
        XCTAssertLessThanOrEqual(KeyBar.clean(Array(repeating: KeyBarButton(keys: ["A"]), count: 100)).count, KeyBar.maxButtons)
    }

    func testEveryDefaultButtonIsAButtonAndHasItsOwnId() {
        let defaults = KeyBar.defaults()
        XCTAssertEqual(KeyBar.clean(defaults).count, defaults.count)
        XCTAssertEqual(Set(defaults.map(\.id)).count, defaults.count)
        for button in defaults {
            XCTAssertTrue(KeyBar.isID(button.id))
            XCTAssertEqual(KeyBar.normalize(button.keys), button.keys)
        }
    }

    // ---- what is written on a button -----------------------------------------------------------------------------------

    func testTheLabelComesFromTheKeysInTheUsersLanguage() {
        XCTAssertEqual(KeyBar.label(button("Ctrl", "C"), de: true), "Strg+C")
        XCTAssertEqual(KeyBar.label(button("Ctrl", "C"), de: false), "Ctrl+C")
        XCTAssertEqual(KeyBar.label(button("Ctrl", "Alt", "Delete"), de: true), "Strg+Alt+Entf")
        XCTAssertEqual(KeyBar.label(button("Shift", "Tab"), de: true), "⇧Tab")
        XCTAssertEqual(KeyBar.label(button("Ctrl", "Shift", "Z"), de: true), "Strg+⇧Z")
        XCTAssertEqual(KeyBar.label(button("Ctrl"), de: true), "Strg")
        XCTAssertEqual(KeyBar.label(button("Shift"), de: true), "⇧")
        XCTAssertEqual(KeyBar.label(button("Left"), de: true), "←")
        XCTAssertEqual(KeyBar.label(KeyBarButton(label: "Mein", keys: ["F5"]), de: true), "Mein")
    }

    func testTheDescriptionNamesTheKeysInWords() {
        XCTAssertEqual(KeyBar.describe(button("Ctrl", "Alt", "Delete"), de: true), "Strg + Alt + Entf")
        XCTAssertEqual(KeyBar.describe(button("Shift", "Tab"), de: false), "Shift + Tab")
        XCTAssertEqual(KeyBar.describe(button("Win", "R"), de: false), "Windows + R")
    }

    // ---- the screen page: scan codes, keysyms, text --------------------------------------------------------------------

    func testANamedKeyIsAScanCodeWithItsKeysym() throws {
        let left = try XCTUnwrap(KeyBar.forScreen(button("Left"), de: true))
        XCTAssertEqual(left.key, KeyCode(scancode: 0x4B, extended: true, keysym: 0xFF51))
        XCTAssertEqual(left.mods, [])
        XCTAssertNil(left.text)
        XCTAssertEqual(KeyBar.forScreen(button("F11"), de: true)?.key, KeyCode(scancode: 0x57, extended: false, keysym: 0xFFC8))
        let windows = try XCTUnwrap(KeyBar.forScreen(button("Win"), de: true))
        XCTAssertEqual(windows.mods, [KeyCode(scancode: 0x5B, extended: true, keysym: 0xFFEB)])
        XCTAssertNil(windows.key)
    }

    func testACharacterTravelsAsTextSoThatTheMachinesLayoutDecidesWhereItSits() throws {
        let copy = try XCTUnwrap(KeyBar.forScreen(button("Ctrl", "C"), de: true))
        XCTAssertEqual(copy.mods, [KeyCode(scancode: 0x1D, extended: false, keysym: 0xFFE3)])
        XCTAssertNil(copy.key)
        XCTAssertEqual(copy.text, "c")
        // With Shift among other modifiers the character is the upper-case one, and Shift is held.
        let redo = try XCTUnwrap(KeyBar.forScreen(button("Ctrl", "Shift", "Z"), de: true))
        XCTAssertEqual(redo.text, "Z")
        XCTAssertEqual(redo.mods.count, 2)
        // Shift alone needs no key held: the character says it.
        let upper = try XCTUnwrap(KeyBar.forScreen(button("Shift", "A"), de: true))
        XCTAssertEqual(upper.text, "A")
        XCTAssertEqual(upper.mods, [])
        XCTAssertEqual(KeyBar.forScreen(button("A"), de: true)?.text, "a")
    }

    func testTwoShortcutsHaveABetterWayThanTheirKeys() {
        XCTAssertEqual(KeyBar.forScreen(button("Ctrl", "Alt", "Delete"), de: true)?.action, KeyBar.actionSecureAttention)
        XCTAssertEqual(KeyBar.forScreen(button("Ctrl", "V"), de: true)?.action, KeyBar.actionPaste)
        XCTAssertNil(KeyBar.forScreen(button("Ctrl", "C"), de: true)?.action)
        XCTAssertNil(KeyBar.forScreen(button("Ctrl", "Shift", "V"), de: true)?.action)
    }

    func testAButtonShowsWhereItsScopeSays() {
        XCTAssertNil(KeyBar.forScreen(KeyBarButton(id: "t", keys: ["Enter"], scope: KeyBar.scopeTerminal), de: true))
        XCTAssertNotNil(KeyBar.forScreen(KeyBarButton(id: "s", keys: ["Delete"], scope: KeyBar.scopeScreen), de: true))
        // Of the defaults, Shift+Tab and Enter are the terminal's.
        XCTAssertEqual(KeyBar.forScreen(KeyBar.defaults(), de: true).map(\.id),
                       ["esc", "tab", "ctrl", "alt", "win", "delete", "left", "up", "down", "right", "ctrl-c", "ctrl-v", "ctrl-alt-delete"])
    }

    // ---- MatGate's key bar against the keyboard tables -------------------------------------------------------------------

    func testEveryKeyOfTheBarIsTheKeyOfTheKeyboardTables() throws {
        // The bar's name → the browser's DOM code.
        let codes: [String: String] = [
            "Esc": "Escape", "Tab": "Tab", "Enter": "Enter", "Backspace": "Backspace", "Space": "Space", "Left": "ArrowLeft", "Up": "ArrowUp",
            "Down": "ArrowDown", "Right": "ArrowRight", "Delete": "Delete", "Insert": "Insert", "Home": "Home", "End": "End",
            "PageUp": "PageUp", "PageDown": "PageDown", "PrintScreen": "PrintScreen", "Menu": "ContextMenu",
            "Ctrl": "ControlLeft", "Alt": "AltLeft", "Shift": "ShiftLeft", "Win": "MetaLeft",
        ].merging((1...12).map { ("F\($0)", "F\($0)") }) { $1 }
        for key in KeyBar.named + KeyBar.modifiers {
            let code = try XCTUnwrap(codes[key.name], key.name)
            XCTAssertEqual(KeyTables.key(domCode: code), key.code, key.name)
        }
        // AltGr: the right Alt's place, the keysym the browser sends for "AltGraph".
        XCTAssertEqual(KeyBar.namedKey("altgr")?.code, KeyCode(scancode: 0x38, extended: true, keysym: 0xfe03))
        XCTAssertEqual(KeyTables.key(domCode: "AltRight")?.scancode, 0x38)
        XCTAssertEqual(KeyBar.normalize(["Ctrl", "AltGr"]), ["Ctrl", "AltGr"])
        // The concept's numbers: Win E0 0x5B / 0xFFEB, Del E0 0x53, arrows, F1–F12, Enter, Backspace.
        XCTAssertEqual(KeyBar.modifier("Win")?.code, KeyCode(scancode: 0x5B, extended: true, keysym: 0xFFEB))
        XCTAssertEqual(KeyBar.namedKey("Delete")?.code, KeyCode(scancode: 0x53, extended: true, keysym: 0xFFFF))
        XCTAssertEqual(["Up", "Down", "Left", "Right"].map { KeyBar.namedKey($0)!.scan }, [0x48, 0x50, 0x4B, 0x4D])
        XCTAssertEqual((1...12).map { KeyBar.namedKey("F\($0)")!.scan }, [0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58])
        XCTAssertEqual((1...12).map { KeyBar.namedKey("F\($0)")!.keysym }, (1...12).map { UInt32(0xFFBE + $0 - 1) })
        XCTAssertEqual(KeyBar.namedKey("Enter")?.code, KeyCode(scancode: 0x1C, extended: false, keysym: 0xFF0D))
        XCTAssertEqual(KeyBar.namedKey("Backspace")?.code, KeyCode(scancode: 0x0E, extended: false, keysym: 0xFF08))
        XCTAssertEqual(KeyBar.namedKey("Menu")?.code, KeyCode(scancode: 0x5D, extended: true, keysym: 0xFF67))
        XCTAssertEqual(KeyBar.namedKey("PrintScreen")?.code, KeyCode(scancode: 0x37, extended: true, keysym: 0xFF61))
    }
}

import Foundation

// The key bar – Matgate Models/KeyBar.cs in Swift, the parts a screen session needs: the keys with their scancode, E0 flag and keysym, what
// may be stored, the labels, the default buttons and what a button is on the screen page (ForScreen). The terminal and Guacamole parts
// are left out: MatGate has no terminal. Added for MatGate: AltGr (the right Alt, ISO_Level3_Shift), which Matgate's bar does not name.

/// One button of the key bar: the row of keys a phone's keyboard does not have (Esc, Ctrl, the arrows) and the shortcuts someone wants
/// within reach (Ctrl+C, Ctrl+V).
public struct KeyBarButton: Sendable, Hashable, Codable {
    /// Names the button. Lower-case letters, digits and dashes.
    public var id: String
    /// What is written on the button. Empty means: derived from the keys, in the user's language.
    public var label: String
    /// The modifiers (Ctrl, Alt, Shift, Win) first, then at most one key: a name out of KeyBar.named or a single character. Letters are
    /// stored upper-case, as they are printed on a keyboard.
    public var keys: [String]
    /// For modifiers alone: the button stays down until the next key instead of being tapped.
    public var sticky: Bool
    /// Where the button shows: everywhere, on desktops only or in terminals only.
    public var scope: String

    public init(id: String = "", label: String = "", keys: [String], sticky: Bool = false, scope: String = KeyBar.scopeAll) {
        self.id = id; self.label = label; self.keys = keys; self.sticky = sticky; self.scope = scope
    }

    private enum CodingKeys: String, CodingKey { case id, label, keys, sticky, scope }

    /// As System.Text.Json reads the C# class: a field that is missing (or null) keeps its default – a file edited by hand or written by an
    /// older version must not lose the whole bar; `KeyBar.clean` then decides what is a button.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        keys = try container.decodeIfPresent([String].self, forKey: .keys) ?? []
        sticky = try container.decodeIfPresent(Bool.self, forKey: .sticky) ?? false
        scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? KeyBar.scopeAll
    }
}

/// The key bar's one translation: what a button's keys are on a screen session – scan codes, with the keysym beside them for VNC; a
/// character goes as text, which every engine turns into the right key.
public enum KeyBar {
    public static let scopeAll = "all"
    public static let scopeScreen = "screen"
    public static let scopeTerminal = "terminal"

    public static let maxButtons = 40
    public static let maxLabelLength = 12

    public static let actionSecureAttention = "cad"
    public static let actionPaste = "paste"

    public struct Key: Sendable, Hashable {
        public let name: String
        public let scan: UInt16
        public let extended: Bool
        public let keysym: UInt32
        public let de: String, en: String, longDe: String, longEn: String
        public init(_ name: String, _ scan: UInt16, _ extended: Bool, _ keysym: UInt32, _ de: String, _ en: String, _ longDe: String, _ longEn: String) {
            self.name = name; self.scan = scan; self.extended = extended; self.keysym = keysym
            self.de = de; self.en = en; self.longDe = longDe; self.longEn = longEn
        }
        public var code: KeyCode { KeyCode(scancode: scan, extended: extended, keysym: keysym) }
    }

    /// In the order they are stored and pressed.
    public static let modifiers: [Key] = [
        Key("Ctrl", 0x1D, false, 0xFFE3, "Strg", "Ctrl", "Strg", "Ctrl"),
        Key("Alt", 0x38, false, 0xFFE9, "Alt", "Alt", "Alt", "Alt"),
        Key("Shift", 0x2A, false, 0xFFE1, "⇧", "⇧", "Umschalt", "Shift"),
        Key("Win", 0x5B, true, 0xFFEB, "⊞", "⊞", "Windows", "Windows"),
    ]

    /// MatGate's addition: AltGr as a key of the bar (the right Alt with E0; the keysym the browser sends for "AltGraph").
    public static let altGr = Key("AltGr", 0x38, true, KeyTables.altGraphKeysym, "AltGr", "AltGr", "Alt Gr", "Alt Gr")

    public static let named: [Key] = {
        var keys: [Key] = [
            Key("Esc", 0x01, false, 0xFF1B, "Esc", "Esc", "Esc", "Esc"),
            Key("Tab", 0x0F, false, 0xFF09, "Tab", "Tab", "Tab", "Tab"),
            Key("Enter", 0x1C, false, 0xFF0D, "⏎", "⏎", "Eingabe", "Enter"),
            Key("Backspace", 0x0E, false, 0xFF08, "⌫", "⌫", "Rücktaste", "Backspace"),
            Key("Space", 0x39, false, 0x20, "Leer", "Space", "Leertaste", "Space"),
            Key("Left", 0x4B, true, 0xFF51, "←", "←", "Pfeil links", "Left arrow"),
            Key("Up", 0x48, true, 0xFF52, "↑", "↑", "Pfeil hoch", "Up arrow"),
            Key("Down", 0x50, true, 0xFF54, "↓", "↓", "Pfeil runter", "Down arrow"),
            Key("Right", 0x4D, true, 0xFF53, "→", "→", "Pfeil rechts", "Right arrow"),
            Key("Delete", 0x53, true, 0xFFFF, "Entf", "Del", "Entf", "Delete"),
            Key("Insert", 0x52, true, 0xFF63, "Einfg", "Ins", "Einfg", "Insert"),
            Key("Home", 0x47, true, 0xFF50, "Pos1", "Home", "Pos1", "Home"),
            Key("End", 0x4F, true, 0xFF57, "Ende", "End", "Ende", "End"),
            Key("PageUp", 0x49, true, 0xFF55, "Bild↑", "PgUp", "Bild auf", "Page Up"),
            Key("PageDown", 0x51, true, 0xFF56, "Bild↓", "PgDn", "Bild ab", "Page Down"),
        ]
        let functionScans: [UInt16] = [0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58]
        for number in 1...12 {
            let name = "F\(number)"
            keys.append(Key(name, functionScans[number - 1], false, UInt32(0xFFBD + number), name, name, name, name))
        }
        keys.append(Key("PrintScreen", 0x37, true, 0xFF61, "Druck", "PrtSc", "Druck", "Print Screen"))
        keys.append(Key("Menu", 0x5D, true, 0xFF67, "Menü", "Menu", "Menü-Taste", "Menu key"))
        return keys
    }()

    public static func isScope(_ value: String?) -> Bool { value == scopeAll || value == scopeScreen || value == scopeTerminal }

    public static func isID(_ value: String?) -> Bool {
        guard let value, (1...32).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8)) }

    public static func modifier(_ name: String) -> Key? { modifiers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    /// A named key of the bar (AltGr included), nil for anything else.
    public static func namedKey(_ name: String) -> Key? {
        named.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? (altGr.name.caseInsensitiveCompare(name) == .orderedSame ? altGr : nil)
    }

    /// A single character that a key can stand for: one code point, visible, not a space (that one has a name).
    static func character(_ value: String) -> String? {
        let scalars = value.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        switch scalar.properties.generalCategory {
        case .control, .surrogate, .privateUse, .unassigned, .format, .spaceSeparator, .lineSeparator, .paragraphSeparator:
            return nil
        default:
            break
        }
        if scalar.properties.isWhitespace { return nil }
        // One rune upper-cased (as .NET's Rune.ToUpperInvariant: "ß" stays itself rather than becoming "SS").
        let upper = String(scalar).uppercased(with: Locale(identifier: "en_US_POSIX"))
        return upper.unicodeScalars.count == 1 ? upper : String(scalar)
    }

    public static func isModifier(_ name: String) -> Bool { modifier(name) != nil }
    public static func isNamed(_ name: String) -> Bool { namedKey(name) != nil }
    public static func isCharacter(_ value: String) -> Bool { character(value) != nil }

    /// The keys as they are stored: every modifier once and in the fixed order, then the one key. Nil when the list names something that
    /// is no key, more than one key, or nothing at all.
    public static func normalize(_ keys: [String]?) -> [String]? {
        var found = Set<String>()
        var main: String?
        for value in keys ?? [] {
            if value.isEmpty { continue }
            // A space is a key of its own; anything else is a name with nothing around it.
            let name = value == " " ? "Space" : value.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { return nil }
            if let modifier = modifier(name) {
                found.insert(modifier.name)
                continue
            }
            guard let key = namedKey(name)?.name ?? character(name), main == nil else { return nil }
            main = key
        }
        var result = modifiers.filter { found.contains($0.name) }.map(\.name)
        if let main { result.append(main) }
        return result.isEmpty ? nil : result
    }

    static func split(_ button: KeyBarButton) -> (modifiers: [Key], main: String?) {
        var mods: [Key] = []
        var main: String?
        for name in button.keys {
            if let modifier = modifier(name) { mods.append(modifier) } else { main = name }
        }
        return (mods, main)
    }

    static func `is`(_ button: KeyBarButton, _ keys: String...) -> Bool { button.keys == keys }

    /// A button as it may be stored, or nil when its keys are none.
    public static func clean(_ button: KeyBarButton?) -> KeyBarButton? {
        guard let button, let keys = normalize(button.keys) else { return nil }
        var label = String(String.UnicodeScalarView(button.label.unicodeScalars.filter { $0.properties.generalCategory != .control }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if label.count > maxLabelLength {
            label = String(label.prefix(maxLabelLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return KeyBarButton(
            id: isID(button.id) ? button.id : newID(),
            label: label,
            keys: keys,
            // Only modifiers can wait for a key.
            sticky: button.sticky && keys.allSatisfy { modifier($0) != nil },
            scope: isScope(button.scope) ? button.scope : scopeAll)
    }

    public static func clean(_ buttons: [KeyBarButton]?) -> [KeyBarButton] {
        var result: [KeyBarButton] = []
        var ids = Set<String>()
        for button in buttons ?? [] {
            guard result.count < maxButtons, var clean = clean(button) else { continue }
            if !ids.insert(clean.id).inserted {
                clean.id = newID()
                ids.insert(clean.id)
            }
            result.append(clean)
        }
        return result
    }

    /// What everyone has who never configured anything.
    public static func defaults() -> [KeyBarButton] {
        func button(_ id: String, _ scope: String, _ sticky: Bool, _ keys: String...) -> KeyBarButton {
            KeyBarButton(id: id, keys: keys, sticky: sticky, scope: scope)
        }
        return [
            button("esc", scopeAll, false, "Esc"),
            button("tab", scopeAll, false, "Tab"),
            button("shift-tab", scopeTerminal, false, "Shift", "Tab"),
            button("ctrl", scopeAll, true, "Ctrl"),
            button("alt", scopeAll, true, "Alt"),
            button("win", scopeScreen, false, "Win"),
            button("delete", scopeScreen, false, "Delete"),
            button("left", scopeAll, false, "Left"),
            button("up", scopeAll, false, "Up"),
            button("down", scopeAll, false, "Down"),
            button("right", scopeAll, false, "Right"),
            button("ctrl-c", scopeAll, false, "Ctrl", "C"),
            button("ctrl-v", scopeAll, false, "Ctrl", "V"),
            button("enter", scopeTerminal, false, "Enter"),
            button("ctrl-alt-delete", scopeScreen, false, "Ctrl", "Alt", "Delete"),
        ]
    }

    public static func showsIn(_ button: KeyBarButton, _ scope: String) -> Bool { button.scope == scopeAll || button.scope == scope }

    /// What is written on the button: its own label, or the keys in short ("Strg+C", an arrow).
    public static func label(_ button: KeyBarButton, de: Bool) -> String {
        if !button.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return button.label }
        let (mods, main) = split(button)
        var text = ""
        for (index, modifier) in mods.enumerated() {
            text += de ? modifier.de : modifier.en
            // The arrow of Shift stands right in front of its key, as on the keyboard itself.
            if !(modifier.name == "Shift" && index == mods.count - 1 && main != nil) {
                text += "+"
            }
        }
        if let main {
            if let named = namedKey(main) { text += de ? named.de : named.en } else { text += main }
        } else if text.hasSuffix("+") {
            text.removeLast()
        }
        return text
    }

    /// The keys in words, for a list and as the button's tooltip ("Strg + Alt + Entf").
    public static func describe(_ button: KeyBarButton, de: Bool) -> String {
        let (mods, main) = split(button)
        var parts = mods.map { de ? $0.longDe : $0.longEn }
        if let main {
            if let named = namedKey(main) { parts.append(de ? named.longDe : named.longEn) } else { parts.append(main) }
        }
        return parts.joined(separator: " + ")
    }

    /// What a button does beyond pressing its keys, where a session has a better way than the keys: Ctrl+Alt+Del is Windows' own, and
    /// Ctrl+V should bring what is on this device's clipboard along.
    static func action(of button: KeyBarButton) -> String? {
        `is`(button, "Ctrl", "Alt", "Delete") ? actionSecureAttention : `is`(button, "Ctrl", "V") ? actionPaste : nil
    }

    // ---- the screen page -----------------------------------------------------------------------------------

    /// Mods are pressed in this order and let go in the reverse one; between them either `key` is tapped or `text` is typed. A sticky
    /// button has only mods: they stay down until the next key.
    public struct ScreenButton: Sendable, Hashable {
        public let id: String
        public let label: String
        public let title: String
        public let sticky: Bool
        public let mods: [KeyCode]
        public let key: KeyCode?
        public let text: String?
        public let action: String?
    }

    public static func forScreen(_ button: KeyBarButton, de: Bool) -> ScreenButton? {
        guard showsIn(button, scopeScreen) else { return nil }
        let parts = split(button)
        var mods = parts.modifiers
        let main = parts.main
        var key: KeyCode?
        var text: String?
        if let main {
            if let named = namedKey(main) {
                key = named.code
            } else {
                // A character travels as text: where it sits depends on the keyboard layout of the machine, and only the engine knows
                // that. With Shift it is the upper-case one - and when Shift is all there is, the character says it already and no key
                // needs holding.
                let shifted = mods.contains { $0.name == "Shift" }
                text = shifted ? main : main.lowercased(with: Locale(identifier: "en_US_POSIX"))
                if shifted && mods.count == 1 { mods = [] }
            }
        }
        return ScreenButton(id: button.id, label: label(button, de: de), title: describe(button, de: de), sticky: button.sticky,
                            mods: mods.map(\.code), key: key, text: text, action: action(of: button))
    }

    public static func forScreen(_ buttons: [KeyBarButton], de: Bool) -> [ScreenButton] {
        buttons.compactMap { forScreen($0, de: de) }
    }
}

import Foundation

/// The keyboard layouts an RDP connection can ask for (the Windows layout ids of ThixGate's `RemoteConnection.KeyboardLayout`), and Matgate's names
/// of them ("de-de-qwertz") for a connection of a Matgate.
enum KeyboardLayoutId {
    struct Layout: Identifiable, Hashable {
        let id: UInt32
        let matgateName: String
        /// The English key of its name (German in de.lproj).
        let name: String
    }

    static let all: [Layout] = [
        Layout(id: 0x407, matgateName: "de-de-qwertz", name: "German"),
        Layout(id: 0x807, matgateName: "de-ch-qwertz", name: "German (Switzerland)"),
        Layout(id: 0xC07, matgateName: "de-at-qwertz", name: "German (Austria)"),
        Layout(id: 0x409, matgateName: "en-us-qwerty", name: "English (US)"),
        Layout(id: 0x809, matgateName: "en-gb-qwerty", name: "English (UK)"),
        Layout(id: 0x40C, matgateName: "fr-fr-azerty", name: "French"),
        Layout(id: 0x410, matgateName: "it-it-qwerty", name: "Italian"),
        Layout(id: 0x40A, matgateName: "es-es-qwerty", name: "Spanish"),
        Layout(id: 0x413, matgateName: "nl-nl-qwerty", name: "Dutch"),
        Layout(id: 0x41D, matgateName: "sv-se-qwerty", name: "Swedish"),
    ]

    static func layout(_ id: UInt32) -> Layout? {
        all.first { $0.id == id }
    }

    static func id(matgateName: String) -> UInt32? {
        all.first { $0.matgateName.caseInsensitiveCompare(matgateName) == .orderedSame }?.id
    }

    /// The name in the app's language; an unknown id as hex ("0x0415").
    static func displayName(_ id: UInt32) -> String {
        guard let layout = layout(id) else {
            return String(format: "0x%04X", id)
        }

        return String(localized: String.LocalizationValue(layout.name))
    }
}

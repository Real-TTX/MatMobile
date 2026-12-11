import Foundation

/// The settings of this device (Settings › Touch, Tastatur, Zwischenablage), in the standard defaults – the sessions read them by these keys.
enum Preferences {
    /// "auto" (touchpad on a phone, direct on an iPad: the shorter side under 640 points), "touchpad" or "direct".
    static let pointerMode = "touch.pointerMode"
    /// How a right click is made by touch: "both" (two fingers and holding), "two" (two fingers), "long" (holding).
    static let rightClick = "touch.rightClick"
    /// The ring that grows while a finger is held.
    static let holdRing = "touch.holdRing"
    /// How long a finger is held for a right click, in milliseconds: 400, 550 (the default) or 850 (Matgate's page: holdMs).
    static let holdMs = "touch.holdMs"
    /// The command key of a hardware keyboard: "ctrl" (⌘C = Ctrl+C) or "win".
    static let cmdKey = "keyboard.cmdKey"
    /// Text of the remote computer may reach the other devices of the person (Universal Clipboard); off: this device only.
    static let universalClipboard = "clipboard.universal"
}

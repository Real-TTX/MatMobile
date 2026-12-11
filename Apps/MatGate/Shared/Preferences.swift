import Foundation

/// The settings of this device (Settings › Bildschirm, Touch, Tastatur, Zwischenablage), in the standard defaults – the sessions read them by these keys.
enum Preferences {
    /// The remote picture keeps to the safe area (true, the default): clear of the Dynamic Island, the rounded corners and the home indicator; false:
    /// the whole screen. The resolution "auto" (This screen) follows the area used. The phone's full screen (also an iPad's narrow window); the
    /// iPad's split view leaves it alone (its detail reaches the bottom edge already).
    static let safeArea = "screen.safeArea"
    /// The numbers in the picture (Matgate's page: matgate.screen.perf/perfSize; ThixGate: PerformanceOverlay/PerformanceSize): "off" (the
    /// default), "small" (one line), "medium" (two lines), "large" (two lines and the last minute as a graph).
    static let perfSize = "screen.perf"
    /// Their corner: "top-left" (the default), "top-right", "bottom-left", "bottom-right".
    static let perfCorner = "screen.perfCorner"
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

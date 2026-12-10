import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Colours of MatUi for the apps of the family.
public enum MatTheme {
    /// The accent of MatPhoto as a FILL: orchid #b81f8a with white text or symbols on it (5.8:1) – a selected checkmark, a badge.
    public static let orchid = Color(hex: 0xB81F8A)

    /// The accent for TEXT, symbols and the tint of controls: orchid that stays readable on the background it stands on – a dark orchid
    /// #7d0e5c on light (10:1 on white), a light pink #ff9ad8 on dark (11:1 on black). On the glass of iOS 26 (tab bar, toolbars, sheets) the
    /// photos shine through: #b81f8a alone was hard to read there, in dark mode above all.
    public static let orchidText = Color(light: 0x7D0E5C, dark: 0xFF9AD8)

    /// The accent of the task family (MatDo, ThixDo) as a FILL: MatDo's red #d03d33 with white on it (4.6:1) – the add button, a badge.
    public static let doRed = Color(hex: 0xD03D33)

    /// The red for TEXT, symbols and the tint: #a8261e on light (7.2:1 on white), #ff8f85 on dark (8.3:1 on black) – readable on the glass of iOS 26,
    /// where #d03d33 alone was too weak on dark.
    public static let doRedText = Color(light: 0xA8261E, dark: 0xFF8F85)

    /// The accent of the paper family (MatPaper, ThixPaper) as a FILL: MatPaper green #268538 with white on it (4.7:1) – the scan button, a badge.
    public static let paperGreen = Color(hex: 0x268538)

    /// The green for TEXT, symbols and the tint: #1b6b2d on light (6.6:1 on white), #7fd98f on dark (12:1 on black) – readable on the glass of
    /// iOS 26, where #268538 alone is too dark on black.
    public static let paperGreenText = Color(light: 0x1B6B2D, dark: 0x7FD98F)
}

public extension Color {
    /// A colour from `0xRRGGBB`.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// One colour on light and another on dark appearance (`0xRRGGBB` each); without UIKit the light one.
    init(light: UInt32, dark: UInt32) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
        #else
        self.init(hex: light)
        #endif
    }
}

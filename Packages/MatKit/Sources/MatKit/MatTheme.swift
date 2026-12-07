import SwiftUI

/// Colours of MatUi for the apps of the family.
public enum MatTheme {
    /// The accent of MatPhoto: orchid #b81f8a (white text 5.8:1).
    public static let orchid = Color(hex: 0xB81F8A)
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
}

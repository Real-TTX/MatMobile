import SwiftUI

/// The measures of a wide screen (an iPad, its app in a large window): forms and lists of settings keep the width of a page, grids get more columns
/// instead of larger tiles. A narrow window (an iPhone, Slide Over, a third of the iPad) and an iPhone held across stay as they are on the phone.
public enum MatLayout {
    /// The widest a form or a list of settings gets: a line of text that the eye still follows, as Apple's settings on the iPad.
    public static let readableWidth: CGFloat = 680
    /// The width of the phone the grids were made for (an iPhone Pro Max held upright).
    public static let phoneWidth: CGFloat = 440

    /// The margin left and right of a form `width` wide, nil (the system's) while it is not wider than a page.
    public static func margin(for width: CGFloat, readable: CGFloat = readableWidth) -> CGFloat? {
        guard width > readable + 64 else { return nil }
        return ((width - readable) / 2).rounded(.down)
    }

    /// The columns of a grid `width` wide that keep the tiles of a grid of `phoneColumns` on a phone: 4 on the phone, 8 on an iPad held upright, 11 across.
    public static func columns(_ phoneColumns: Int, width: CGFloat) -> Int {
        guard width > phoneWidth * 1.25 else { return phoneColumns }
        return max(phoneColumns, Int((width / phoneWidth * CGFloat(phoneColumns)).rounded()))
    }
}

#if os(iOS)
/// Whether the window is wide AND tall – an iPad in full screen, in a large window or in two thirds of a split: the sidebar instead of the tabs, forms no
/// wider than a page. An iPhone held across is wide but low (its vertical size class is compact) and keeps the layout of the phone; so do Slide Over and a
/// third of the iPad (compact width).
@propertyWrapper
public struct WideLayout: DynamicProperty {
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    public init() {}

    public var wrappedValue: Bool {
        horizontal == .regular && vertical == .regular
    }
}
#endif

public extension View {
    /// A form or a list no wider than a page on a wide screen (centred, its background still the whole width); on a phone nothing changes.
    func matReadableWidth(_ width: CGFloat = MatLayout.readableWidth) -> some View {
        modifier(ReadableWidth(width: width))
    }
}

struct ReadableWidth: ViewModifier {
    let width: CGFloat
    #if os(iOS)
    @WideLayout private var wide
    #else
    private let wide = true
    #endif
    @State private var available: CGFloat = 0

    private var margin: CGFloat? {
        wide ? MatLayout.margin(for: available, readable: width) : nil
    }

    func body(content: Content) -> some View {
        // the margin is added to the safe area (on iPadOS 26 the page reaches under the floating sidebar: a content margin there would vanish in it),
        // so the rows keep clear of the sidebar while the background of the form still fills the window
        content
            .safeAreaPadding(.horizontal, margin ?? 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
    }
}

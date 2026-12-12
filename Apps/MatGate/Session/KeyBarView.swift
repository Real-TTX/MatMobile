import MatRemoteCore
import UIKit

/// The keys a touch keyboard lacks (docs/MATGATE.md › 7), the `inputAccessoryView` of the session – above the on-screen keyboard, or alone as a
/// floating bar with a hardware keyboard. MatRemoteCore's `KeyBar`: Esc, Tab, Ctrl and Alt (sticky: down with the next key), Win, Entf, the arrows,
/// Strg+C, Strg+V, Strg+Alt+Entf (Ctrl+Alt+Del as the engine's secure attention); a second page with F1–F12, Pos1/Ende/Bild↑/Bild↓, Druck, Menü,
/// AltGr; then "Einfügen" (a `UIPasteControl`: the text of this device onto the remote clipboard and Ctrl+V, without iOS asking), the pointer mode,
/// the zoom back to the whole picture and hiding the keyboard. One scrolling row on a phone (the pages switched), two rows on an iPad.
final class KeyBarView: UIInputView {
    private weak var canvas: SessionInputView?
    private let wide = UIDevice.current.userInterfaceIdiom == .pad
    private var page = 0
    private var keyButtons: [(button: UIButton, key: KeyBar.ScreenButton)] = []
    private let firstRow = UIStackView()
    private let secondRow = UIStackView()
    private let pageButton = UIButton(configuration: .plain())
    private let modeButton = UIButton(configuration: .plain())
    private let rows = UIStackView()

    static let rowHeight: CGFloat = 46

    private static var german: Bool {
        (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("de")
    }

    /// The first page: MatRemoteCore's defaults for the screen.
    static var mainKeys: [KeyBar.ScreenButton] {
        KeyBar.forScreen(KeyBar.defaults(), de: german)
    }

    /// The second page: function keys, the keys of a page and the rare ones.
    static var moreKeys: [KeyBar.ScreenButton] {
        let names = (1...12).map { "F\($0)" } + ["Home", "End", "PageUp", "PageDown", "Insert", "PrintScreen", "Menu", "AltGr"]
        return KeyBar.forScreen(names.map { KeyBarButton(id: $0.lowercased(), keys: [$0]) }, de: german)
    }

    init(canvas: SessionInputView) {
        self.canvas = canvas
        super.init(frame: CGRect(x: 0, y: 0, width: 375, height: (wide ? 2 : 1) * Self.rowHeight + 8), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleHeight
        accessibilityIdentifier = "keyBar"

        // a bar of its own over the remote picture (alone with a hardware keyboard)
        let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        background.frame = bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(background)

        rows.axis = .vertical
        rows.spacing = 2
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            rows.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: (wide ? 2 : 1) * Self.rowHeight + 8)
    }

    private func build() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        keyButtons = []

        var tools = toolButtons()
        let hide = tools.removeLast()
        if wide {
            let trailing = UIStackView(arrangedSubviews: tools + [hide])
            trailing.spacing = 2
            rows.addArrangedSubview(row(keys: Self.mainKeys, stack: firstRow, extra: [], trailing: trailing))
            rows.addArrangedSubview(row(keys: Self.moreKeys, stack: secondRow, extra: [], trailing: nil))
        } else {
            // a phone: the page switch, one scrolling row (the keys, then paste, pointer mode, zoom), hiding the keyboard
            configure(pageButton, symbol: "ellipsis.circle", label: String(localized: "More keys"))
            pageButton.accessibilityIdentifier = "key.page"
            pageButton.addAction(UIAction { [weak self] _ in self?.switchPage() }, for: .primaryActionTriggered)
            pageButton.setContentHuggingPriority(.required, for: .horizontal)
            let keys = page == 0 ? Self.mainKeys : Self.moreKeys
            let line = row(keys: keys, stack: firstRow, extra: tools, trailing: hide)
            let all = UIStackView(arrangedSubviews: [pageButton, line])
            all.spacing = 2
            rows.addArrangedSubview(all)
        }
        refresh()
    }

    /// A key: its label on ONE line, always – a title of a configuration wraps by itself where it may ("Strg+" over "V" when the stack measured
    /// the button narrower than its text), so the line break clips (it never has to: the row scrolls and the key keeps its width), and a pressed
    /// sticky key changes only its colour, not its weight (a wider title re-laid the row).
    static func keyConfiguration(_ label: String, on: Bool = false) -> UIButton.Configuration {
        var configuration = on ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        configuration.title = label
        configuration.titleLineBreakMode = .byClipping
        configuration.buttonSize = .small
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 9, bottom: 5, trailing: 9)
        configuration.baseForegroundColor = on ? .white : .label
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            return attributes
        }
        return configuration
    }

    private func row(keys: [KeyBar.ScreenButton], stack: UIStackView, extra: [UIView], trailing: UIView?) -> UIView {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.axis = .horizontal
        stack.spacing = 5
        stack.alignment = .center
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        for key in keys {
            let button = UIButton(configuration: Self.keyConfiguration(key.label))
            button.titleLabel?.numberOfLines = 1
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
            button.accessibilityLabel = key.title
            button.accessibilityIdentifier = "key." + key.id
            button.addAction(UIAction { [weak self] _ in self?.canvas?.perform(key) }, for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
            keyButtons.append((button, key))
        }
        for view in extra {
            view.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(view)
        }

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight - 4),
        ])
        guard let trailing else { return scroll }
        let line = UIStackView(arrangedSubviews: [scroll, trailing])
        line.spacing = 4
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        return line
    }

    private func toolButtons() -> [UIView] {
        var views: [UIView] = []

        // "Einfügen": iOS's own paste control – a tap is the person's permission, no question
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.baseBackgroundColor = .tertiarySystemFill
        let paste = UIPasteControl(configuration: configuration)
        paste.target = canvas
        paste.accessibilityIdentifier = "key.paste"
        paste.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            paste.widthAnchor.constraint(equalToConstant: 40),
            paste.heightAnchor.constraint(equalToConstant: 36),
        ])
        views.append(paste)

        configure(modeButton, symbol: "hand.point.up.left", label: String(localized: "Pointer mode"))
        modeButton.accessibilityIdentifier = "key.pointerMode"
        modeButton.addAction(UIAction { [weak self] _ in self?.canvas?.togglePointerMode() }, for: .primaryActionTriggered)
        views.append(modeButton)

        let zoom = UIButton(configuration: .plain())
        configure(zoom, symbol: "arrow.down.right.and.arrow.up.left", label: String(localized: "Whole picture"))
        zoom.accessibilityIdentifier = "key.zoomReset"
        zoom.addAction(UIAction { [weak self] _ in self?.canvas?.model.resetZoom() }, for: .primaryActionTriggered)
        views.append(zoom)

        let hide = UIButton(configuration: .plain())
        configure(hide, symbol: "keyboard.chevron.compact.down", label: String(localized: "Hide keyboard"))
        hide.accessibilityIdentifier = "key.hideKeyboard"
        hide.addAction(UIAction { [weak self] _ in self?.canvas?.model.keyboardShown = false }, for: .primaryActionTriggered)
        views.append(hide)
        return views
    }

    private func configure(_ button: UIButton, symbol: String, label: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 7)
        button.configuration = configuration
        button.accessibilityLabel = label
    }

    private func switchPage() {
        page = page == 0 ? 1 : 0
        build()
    }

    /// The sticky keys pressed, the pointer mode.
    func refresh() {
        let sticky = canvas?.sticky ?? []
        for (button, key) in keyButtons where key.sticky {
            let on = !key.mods.isEmpty && key.mods.allSatisfy(sticky.contains)
            button.configuration = Self.keyConfiguration(key.label, on: on)
            button.isSelected = on
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
        let touchpad = canvas?.model.pointerMode == .touchpad
        modeButton.configuration?.image = UIImage(systemName: touchpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        modeButton.accessibilityValue = touchpad ? String(localized: "Touchpad") : String(localized: "Direct touch")
        pageButton.configuration?.image = UIImage(systemName: page == 0 ? "ellipsis.circle" : "ellipsis.circle.fill",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
    }
}

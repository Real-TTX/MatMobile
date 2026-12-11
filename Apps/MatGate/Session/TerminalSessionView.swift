import MatKit
import MatRemoteCore
import MatSSH
import SwiftTerm
import SwiftUI
import UIKit

/// A terminal as the library shows it (docs/MATGATE.md › 16), like `SessionScreen`: the phone's full screen with a toolbar above the terminal (back
/// to the library while it keeps running, switch, keyboard, text size, paste, disconnect), the iPad's detail with the tab strip of the open
/// sessions, or a window of its own. The terminal fills what the keyboard leaves free: its size in characters follows, and the server is told.
struct TerminalScreen: View {
    @Bindable var model: TerminalModel
    let manager: SessionManager
    var onLibrary: (() -> Void)?
    var inWindow = false

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State private var token = UUID()
    @State private var visible = false

    private var phone: Bool { onLibrary != nil }

    var body: some View {
        Group {
            if phone {
                VStack(spacing: 0) {
                    toolbar
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    screen
                }
                .background(SwiftUI.Color(white: 0.06))
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
            } else {
                VStack(spacing: 0) {
                    if !inWindow && !manager.sessions.isEmpty {
                        SessionTabStrip(manager: manager, selected: model.id)
                    }
                    toolbar
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(SwiftUI.Color(uiColor: .secondarySystemBackground))
                    screen
                }
                .background(SwiftUI.Color(white: 0.06), ignoresSafeAreaEdges: [])
            }
        }
        .preferredColorScheme(phone ? .dark : nil)
        .onAppear {
            visible = true
            model.claim(token)
        }
        .onDisappear {
            visible = false
            model.release(token)
        }
        .onChange(of: model.owner) { _, owner in
            if owner == nil && visible { model.claim(token) }
        }
        .sheet(item: Binding(get: { model.credentialPrompt }, set: { if $0 == nil { model.answerCredentials(nil) } })) { prompt in
            CredentialSheet(prompt: prompt, name: model.name) { model.answerCredentials($0) }
        }
        .sheet(item: Binding(get: { model.passphrasePrompt }, set: { if $0 == nil { model.answerPassphrase(nil) } })) { prompt in
            PassphraseSheet(prompt: prompt, name: model.name) { model.answerPassphrase($0) }
        }
        .sheet(item: Binding(get: { model.hostKeyPrompt }, set: { if $0 == nil { model.answerHostKey(.cancel) } })) { prompt in
            HostKeySheet(prompt: prompt) { model.answerHostKey($0) }
        }
        .alert(Text("Many sessions"), isPresented: Binding(get: { manager.capWarning != nil }, set: { if !$0 { manager.capWarning = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: manager.capWarning ?? "")
        }
    }

    // MARK: - the parts

    private var toolbar: some View {
        HStack(spacing: 4) {
            if let onLibrary {
                toolButton("To the library", systemImage: "chevron.backward", id: "toLibrary") {
                    model.keyboardShown = false
                    onLibrary()
                }
            }
            if phone && manager.sessions.count > 1 {
                switchMenu
            }
            statusLine
            Spacer(minLength: 0)
            toolButton(model.keyboardShown ? "Hide keyboard" : "Keyboard",
                       systemImage: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard", id: "keyboard") {
                model.keyboardShown.toggle()
            }
            textSizeMenu
            if multipleWindows && !inWindow && !phone && UIDevice.current.userInterfaceIdiom == .pad {
                toolButton("Open in new window", systemImage: "macwindow.badge.plus", id: "newWindow") {
                    openWindow(id: "session", value: model.id)
                }
            }
            toolButton("Disconnect", systemImage: phone ? "xmark" : "xmark.circle", id: "disconnect", tint: .red) {
                manager.close(model.id)
            }
        }
        .padding(phone ? 6 : 0)
        .background {
            if phone { Capsule().fill(.ultraThinMaterial) }
        }
    }

    private var switchMenu: some View {
        Menu {
            ForEach(manager.sessions) { session in
                Button {
                    manager.presented = session.id
                } label: {
                    if session.id == model.id {
                        Label(session.target.name, systemImage: "checkmark")
                    } else {
                        Text(verbatim: session.target.name)
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.on.rectangle")
                .frame(width: 36, height: 36)
        }
        .accessibilityLabel(Text("Switch session"))
        .accessibilityIdentifier("switchSession")
    }

    private var textSizeMenu: some View {
        Menu {
            Button {
                model.setFontSize(model.fontSize + 1)
            } label: {
                Label("Larger text", systemImage: "textformat.size.larger")
            }
            .disabled(model.fontSize >= TerminalModel.fontSizes.upperBound)
            Button {
                model.setFontSize(model.fontSize - 1)
            } label: {
                Label("Smaller text", systemImage: "textformat.size.smaller")
            }
            .disabled(model.fontSize <= TerminalModel.fontSizes.lowerBound)
            Text("Text size \(Int(model.fontSize)) pt")
        } label: {
            Image(systemName: "textformat.size")
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Text size"))
        .accessibilityIdentifier("textSize")
    }

    private func toolButton(_ title: LocalizedStringKey, systemImage: String, id: String, tint: SwiftUI.Color? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .foregroundStyle(tint ?? SwiftUI.Color.primary)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Self.statusColor(model.phase))
                .frame(width: 8, height: 8)
            Text(model.title.isEmpty || model.phase != .live ? model.status : model.title)
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessionStatus")
    }

    /// The terminal with what lies over it (connecting, the end).
    private var screen: some View {
        ZStack {
            SwiftUI.Color(white: 0.06)
            if model.owner == token {
                TerminalCanvas(model: model)
                    .padding(.horizontal, 4)
            } else if model.owner != nil {
                VStack(spacing: 14) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 44, weight: .light))
                    Text("This session is shown in another window.")
                        .multilineTextAlignment(.center)
                    Button("Show it here") { model.claim(token) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("showHere")
                }
                .foregroundStyle(.white)
                .padding(30)
            }
            overlay
        }
        .clipped()
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .waiting, .connecting, .authenticating, .hostKey:
            card {
                ProgressView()
                    .tint(.white)
                Text(model.status)
            }
        case .suspended:
            card {
                Image(systemName: "pause.circle")
                    .font(.largeTitle)
                Text("The session was paused while MatGate was in the background.")
                    .multilineTextAlignment(.center)
                Button("Reconnect") { model.reconnect() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("reconnect")
            }
        case .ended:
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle")
                    Text(TerminalModel.endText(model.endReason))
                        .font(.footnote)
                        .accessibilityIdentifier("endReason")
                    Spacer(minLength: 0)
                    Button("Reconnect") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("reconnect")
                    Button("Close") { manager.close(model.id) }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
                .foregroundStyle(.white)
                .padding(14)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(12)
            }
        case .live:
            EmptyView()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .foregroundStyle(.white)
            .padding(24)
            .frame(maxWidth: 360)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(24)
    }

    static func statusColor(_ phase: TerminalModel.Phase) -> SwiftUI.Color {
        switch phase {
        case .live: return .green
        case .ended: return .red
        case .suspended: return .gray
        default: return .orange
        }
    }
}

/// The tab strip of the iPad: every open session (desktops and terminals), the one shown marked.
struct SessionTabStrip: View {
    let manager: SessionManager
    let selected: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(manager.sessions) { session in
                    let isSelected = session.id == selected
                    HStack(spacing: 6) {
                        Button {
                            manager.presented = session.id
                        } label: {
                            Label {
                                Text(verbatim: session.target.name)
                                    .lineLimit(1)
                            } icon: {
                                Image(systemName: session.target.protocolKind.symbol)
                            }
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sessionTab")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        Button {
                            manager.close(session.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Disconnect"))
                        .accessibilityIdentifier("closeTab")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(isSelected ? AnyShapeStyle(MatTheme.gate.opacity(0.18)) : AnyShapeStyle(.quaternary), in: Capsule())
                    .overlay {
                        if isSelected {
                            Capsule().strokeBorder(MatTheme.gateText.opacity(0.6), lineWidth: 1)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(SwiftUI.Color(uiColor: .secondarySystemBackground))
        .accessibilityIdentifier("sessionTabs")
    }
}

// MARK: - the terminal in SwiftUI

/// The model's terminal view in a container of this view (the terminal moves between containers as views come and go).
struct TerminalCanvas: UIViewRepresentable {
    let model: TerminalModel

    func makeUIView(context: Context) -> TerminalContainer {
        TerminalContainer(model: model)
    }

    func updateUIView(_ view: TerminalContainer, context: Context) {
        _ = model.keyboardShown
        _ = model.phase
        _ = model.fontSize
        view.refresh()
    }

    static func dismantleUIView(_ view: TerminalContainer, coordinator: ()) {
        view.detach()
    }
}

final class TerminalContainer: UIView {
    let model: TerminalModel
    private var keyBar: TerminalKeyBarView?

    init(model: TerminalModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.06, alpha: 1)
        accessibilityIdentifier = "terminalScreen"
        isAccessibilityElement = false
        let terminal = model.terminalView
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(terminal)
        let bar = TerminalKeyBarView(terminal: terminal, model: model)
        terminal.inputAccessoryView = bar
        keyBar = bar
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 20, bounds.height > 20 else { return }
        model.viewLaidOut()
        // after SwiftTerm laid itself out (the next turn)
        DispatchQueue.main.async { [model] in model.syncSize() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { refresh() }
    }

    func refresh() {
        keyBar?.refresh()
        // the keyboard on or off in the NEXT turn: a first responder changed inside SwiftUI's update (updateUIView) makes SwiftUI update its
        // responder graph re-entrantly – an endless AttributeGraph cycle (seen after "Trennen")
        guard !responderChangeQueued else { return }
        responderChangeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.responderChangeQueued = false
            let terminal = self.model.terminalView
            guard terminal.superview === self, self.window != nil else { return }
            let wantsKeyboard = self.model.keyboardShown && self.model.phase != .ended
            if wantsKeyboard && !terminal.isFirstResponder {
                terminal.becomeFirstResponder()
            } else if !wantsKeyboard && terminal.isFirstResponder {
                terminal.resignFirstResponder()
            }
        }
    }

    private var responderChangeQueued = false

    /// The view goes: the terminal leaves it in the next turn (not inside SwiftUI's update – see `refresh`); a container that went with it took
    /// the terminal out of the window already.
    func detach() {
        DispatchQueue.main.async { [model, weak self] in
            guard let self, model.terminalView.superview === self else { return }
            model.terminalView.removeFromSuperview()
        }
    }
}

// MARK: - the key bar

/// The keys a touch keyboard lacks for a shell, the terminal's `inputAccessoryView`: Esc, Tab, Ctrl and Alt (sticky: with the next key – SwiftTerm's
/// modifiers), the arrows, | ~ / -, Home/End, PgUp/PgDn, F1–F12 on a second page of the phone, "Einfügen" (iOS's paste control: no question) and
/// hiding the keyboard. One scrolling row; an iPad shows every key.
final class TerminalKeyBarView: UIInputView {
    private weak var terminal: MatTerminalView?
    private weak var model: TerminalModel?
    private let wide = UIDevice.current.userInterfaceIdiom == .pad
    private var page = 0
    private let stack = UIStackView()
    private let pageButton = UIButton(configuration: .plain())
    private var ctrlButton: UIButton?
    private var altButton: UIButton?
    private var observers: [NSObjectProtocol] = []

    static let rowHeight: CGFloat = 46

    init(terminal: MatTerminalView, model: TerminalModel) {
        self.terminal = terminal
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 375, height: Self.rowHeight + 8), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleHeight
        accessibilityIdentifier = "keyBar"

        let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        background.frame = bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(background)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 5
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        var trailing: [UIView] = [pasteControl(), hideButton()]
        if !wide {
            configure(pageButton, symbol: "ellipsis.circle", label: String(localized: "More keys"))
            pageButton.accessibilityIdentifier = "key.page"
            pageButton.addAction(UIAction { [weak self] _ in self?.switchPage() }, for: .primaryActionTriggered)
            trailing.insert(pageButton, at: 0)
        }
        let tools = UIStackView(arrangedSubviews: trailing)
        tools.spacing = 2
        tools.setContentHuggingPriority(.required, for: .horizontal)
        tools.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = UIStackView(arrangedSubviews: [scroll, tools])
        line.spacing = 4
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            line.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            line.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Self.rowHeight - 4),
        ])
        build()

        // SwiftTerm lets a sticky modifier go after the next key: the buttons follow
        for name in [Notification.Name.terminalViewControlModifierReset, .terminalViewMetaModifierReset] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: terminal, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.rowHeight + 8)
    }

    private struct Item {
        let id: String
        let label: String
        let title: String
        let key: TerminalKey?
    }

    private static var mainItems: [Item] {
        [
            Item(id: "esc", label: "Esc", title: "Escape", key: .escape),
            Item(id: "tab", label: "Tab", title: "Tab", key: .tab),
            Item(id: "ctrl", label: "Ctrl", title: String(localized: "Control"), key: nil),
            Item(id: "alt", label: "Alt", title: "Alt", key: nil),
            Item(id: "left", label: "←", title: String(localized: "Left"), key: .left),
            Item(id: "down", label: "↓", title: String(localized: "Down"), key: .down),
            Item(id: "up", label: "↑", title: String(localized: "Up"), key: .up),
            Item(id: "right", label: "→", title: String(localized: "Right"), key: .right),
            Item(id: "pipe", label: "|", title: "|", key: .text("|")),
            Item(id: "tilde", label: "~", title: "~", key: .text("~")),
            Item(id: "slash", label: "/", title: "/", key: .text("/")),
            Item(id: "dash", label: "-", title: "-", key: .text("-")),
        ]
    }

    private static var moreItems: [Item] {
        [
            Item(id: "home", label: String(localized: "Home"), title: String(localized: "Home"), key: .home),
            Item(id: "end", label: String(localized: "End"), title: String(localized: "End"), key: .end),
            Item(id: "pageup", label: String(localized: "PgUp"), title: String(localized: "Page up"), key: .pageUp),
            Item(id: "pagedown", label: String(localized: "PgDn"), title: String(localized: "Page down"), key: .pageDown),
            Item(id: "del", label: String(localized: "Del"), title: String(localized: "Delete forward"), key: .delete),
        ] + (1...12).map { Item(id: "f\($0)", label: "F\($0)", title: "F\($0)", key: .function($0)) }
    }

    private func build() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        ctrlButton = nil
        altButton = nil
        let items = wide ? Self.mainItems + Self.moreItems : (page == 0 ? Self.mainItems : Self.moreItems)
        for item in items {
            let button = UIButton(configuration: KeyBarView.keyConfiguration(item.label))
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
            // the row scrolls: a key keeps its width (squeezed, "Esc" broke into two lines)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.titleLabel?.numberOfLines = 1
            button.accessibilityLabel = item.title
            button.accessibilityIdentifier = "key." + item.id
            switch item.id {
            case "ctrl":
                ctrlButton = button
                button.addAction(UIAction { [weak self] _ in self?.toggle(control: true) }, for: .primaryActionTriggered)
            case "alt":
                altButton = button
                button.addAction(UIAction { [weak self] _ in self?.toggle(control: false) }, for: .primaryActionTriggered)
            default:
                if let key = item.key {
                    button.addAction(UIAction { [weak self] _ in self?.press(key) }, for: .primaryActionTriggered)
                }
            }
            stack.addArrangedSubview(button)
        }
        refresh()
    }

    private func press(_ key: TerminalKey) {
        UIDevice.current.playInputClick()
        terminal?.sendKey(key)
        if case .text = key {} else {
            // SwiftTerm drops a sticky modifier only after text it typed itself
            terminal?.controlModifier = false
            terminal?.metaModifier = false
        }
        refresh()
    }

    private func toggle(control: Bool) {
        guard let terminal else { return }
        if control {
            terminal.controlModifier.toggle()
        } else {
            terminal.metaModifier.toggle()
        }
        refresh()
    }

    private func switchPage() {
        page = page == 0 ? 1 : 0
        build()
    }

    func refresh() {
        for (button, on, label) in [(ctrlButton, terminal?.controlModifier ?? false, "Ctrl"), (altButton, terminal?.metaModifier ?? false, "Alt")] {
            guard let button else { continue }
            button.configuration = KeyBarView.keyConfiguration(label, on: on)
            button.isSelected = on
            button.accessibilityTraits = on ? [.button, .selected] : [.button]
        }
        pageButton.configuration?.image = UIImage(systemName: page == 0 ? "ellipsis.circle" : "ellipsis.circle.fill",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
    }

    private func pasteControl() -> UIView {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.baseBackgroundColor = .tertiarySystemFill
        let paste = UIPasteControl(configuration: configuration)
        paste.target = terminal
        paste.accessibilityIdentifier = "key.paste"
        paste.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            paste.widthAnchor.constraint(equalToConstant: 40),
            paste.heightAnchor.constraint(equalToConstant: 36),
        ])
        return paste
    }

    private func hideButton() -> UIView {
        let hide = UIButton(configuration: .plain())
        configure(hide, symbol: "keyboard.chevron.compact.down", label: String(localized: "Hide keyboard"))
        hide.accessibilityIdentifier = "key.hideKeyboard"
        hide.addAction(UIAction { [weak self] _ in self?.model?.keyboardShown = false }, for: .primaryActionTriggered)
        return hide
    }

    private func configure(_ button: UIButton, symbol: String, label: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 7)
        button.configuration = configuration
        button.accessibilityLabel = label
    }
}

// MARK: - the sheets

/// The passphrase of the connection's key ("Im Schlüsselbund speichern" keeps it on this device). Cancel leaves the key out: the password may still do.
struct PassphraseSheet: View {
    let prompt: TerminalModel.PassphrasePrompt
    let name: String
    let answer: ((passphrase: String, remember: Bool)?) -> Void

    @State private var passphrase = ""
    @State private var remember = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(send)
                        .accessibilityIdentifier("passphrase")
                } header: {
                    Text(verbatim: name)
                } footer: {
                    if prompt.failed {
                        Text("The passphrase does not open the key.")
                            .foregroundStyle(.red)
                    } else if !prompt.keyName.isEmpty {
                        Text("The key \(prompt.keyName) is protected by a passphrase.")
                    } else {
                        Text("The key is protected by a passphrase.")
                    }
                }
                Section {
                    Toggle("Save passphrase", isOn: $remember)
                        .accessibilityIdentifier("passphraseRemember")
                } footer: {
                    Text("In the keychain of this device; it never leaves it.")
                }
            }
            .navigationTitle("Unlock key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { answer(nil) }
                        .accessibilityIdentifier("passphraseCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Unlock", action: send)
                        .disabled(passphrase.isEmpty)
                        .accessibilityIdentifier("passphraseSend")
                }
            }
            .matReadableWidth()
        }
        .onAppear { focused = true }
        .tint(MatTheme.gateText)
    }

    private func send() {
        guard !passphrase.isEmpty else { return }
        answer((passphrase, remember))
    }
}

/// An SSH host key this device does not know (trust on first use, as a certificate: "Vertrauen", "Nur diesmal", "Abbrechen"), or – a blocking red
/// warning – another key than the one trusted before at this address. The fingerprint as OpenSSH writes it, to compare with `ssh-keygen -lf` on
/// the server.
struct HostKeySheet: View {
    let prompt: TerminalModel.HostKeyPrompt
    let answer: (SessionModel.CertificateAnswer) -> Void

    private var key: SSHHostKey { prompt.key }

    private var changed: Bool {
        if case .changed = prompt.kind { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Group {
                                if changed {
                                    Text("The host key has changed")
                                } else {
                                    Text("Unknown host key")
                                }
                            }
                            .font(.headline)
                        } icon: {
                            Image(systemName: changed ? "exclamationmark.octagon.fill" : "key.horizontal")
                                .foregroundStyle(changed ? .red : .orange)
                        }
                        if changed {
                            Text("This server shows another host key than the one you trusted. Someone could be listening in between. Only go on if you know why it changed (a reinstalled server, new keys).")
                                .foregroundStyle(.red)
                        } else {
                            Text("You have not connected to this server before. Trust it if the fingerprint is the one of your server (ssh-keygen -lf on the server shows it).")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Host key") {
                    row("Address", KnownHosts.key(host: key.host, port: key.port))
                    row("Type", key.algorithmName)
                    row("Fingerprint", key.fingerprint, monospaced: true)
                    if case .changed(let previous) = prompt.kind {
                        row("Trusted before", KnownHosts.sshDisplay(previous), monospaced: true)
                    }
                }

                Section {
                    Button(role: .cancel) {
                        answer(.cancel)
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .accessibilityIdentifier("certificateCancel")
                    if changed {
                        Button(role: .destructive) {
                            answer(.trust)
                        } label: {
                            Text("Trust the new host key")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateTrustNew")
                    } else {
                        Button {
                            answer(.trust)
                        } label: {
                            Text("Trust")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateTrust")
                        Button {
                            answer(.once)
                        } label: {
                            Text("Only this time")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateOnce")
                    }
                }
            }
            .navigationTitle(changed ? Text("Warning") : Text("Host key"))
            .navigationBarTitleDisplayMode(.inline)
            .matReadableWidth()
        }
        .interactiveDismissDisabled(changed)
        .tint(changed ? .red : MatTheme.gateText)
    }

    private func row(_ title: LocalizedStringKey, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .textSelection(.enabled)
        }
    }
}

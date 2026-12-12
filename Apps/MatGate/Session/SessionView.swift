import MatKit
import MatRemoteCore
import SwiftUI

/// A session as the library shows it (docs/MATGATE.md › 8): the phone's full screen (`onLibrary`: back to the library while it keeps running), the
/// detail of the iPad's split view with a tab strip of the open sessions above it, or a window of its own (`inWindow`, Stage Manager). The model is
/// the manager's: the view only attaches to it.
struct SessionView: View {
    let session: SessionManager.Session
    let manager: SessionManager
    /// The iPhone: back to the library while the session keeps running.
    var onLibrary: (() -> Void)?
    /// A window of its own (no tab strip).
    var inWindow = false

    var body: some View {
        if let terminal = manager.terminal(session.id) {
            TerminalScreen(model: terminal, manager: manager, onLibrary: onLibrary, inWindow: inWindow)
                .id(session.id)
        } else if let model = manager.model(session.id) {
            SessionScreen(model: model, manager: manager, onLibrary: onLibrary, inWindow: inWindow)
                .id(session.id)
        } else {
            ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
        }
    }
}

struct SessionScreen: View {
    @Bindable var model: SessionModel
    let manager: SessionManager
    var onLibrary: (() -> Void)?
    var inWindow = false

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @State private var token = UUID()
    @State private var hideTask: Task<Void, Never>?
    /// The display panel is open: the bar stays.
    @State private var showDisplay = false
    @State private var visible = false
    /// The picture keeps to the safe area (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.safeArea) private var safeArea = true
    /// The numbers in the picture (Settings › Bildschirm, the display menu).
    @AppStorage(Preferences.perfSize) private var perfSize = PerfSize.off.rawValue
    @AppStorage(Preferences.perfCorner) private var perfCorner = PerfCorner.topLeft.rawValue

    /// The phone's full screen.
    private var phone: Bool { onLibrary != nil }

    var body: some View {
        Group {
            if phone {
                phoneBody
            } else {
                padBody
            }
        }
        .onAppear {
            visible = true
            model.claim(token)
            scheduleHide()
        }
        .onDisappear {
            visible = false
            model.release(token)
            hideTask?.cancel()
        }
        .onChange(of: model.owner) { _, owner in
            // the window that showed it closed: the tab still on screen shows the picture again (it would stay black)
            if owner == nil && visible { model.claim(token) }
        }
        .onChange(of: model.phase) { _, _ in scheduleHide() }
        // the meter: a second at a time while this view shows the session live (one view at a time: the one that claimed it)
        .task(id: model.id) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if model.owner == token && model.phase == .live && !model.renderingPaused {
                    await model.measure()
                } else {
                    model.meter.restart()
                }
            }
        }
        .onChange(of: model.controlsShown) { _, shown in
            if shown { scheduleHide() }
        }
        .sheet(item: Binding(get: { model.credentialPrompt }, set: { if $0 == nil { model.answerCredentials(nil) } })) { prompt in
            CredentialSheet(prompt: prompt, name: model.name) { model.answerCredentials($0) }
        }
        .sheet(item: Binding(get: { model.certificatePrompt }, set: { if $0 == nil { model.answerCertificate(.cancel) } })) { prompt in
            CertificateSheet(prompt: prompt) { model.answerCertificate($0) }
        }
        .alert(Text("Many sessions"), isPresented: Binding(get: { manager.capWarning != nil }, set: { if !$0 { manager.capWarning = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: manager.capWarning ?? "")
        }
    }

    // MARK: - the phone

    private var phoneBody: some View {
        ZStack(alignment: .top) {
            // the keyboard never shrinks the picture (the input view knows what it covers); the rest of the safe area as chosen
            screen
                .ignoresSafeArea(.keyboard)
                .ignoresSafeArea(.container, edges: safeArea ? [] : .all)
            // the numbers always inside the safe area, below the toolbar while it shows
            if let overlay = perfOverlay {
                overlay
                    .padding(8)
                    .padding(.top, PerfCorner(rawValue: perfCorner)?.top == true && model.controlsShown ? 92 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: (PerfCorner(rawValue: perfCorner) ?? .topLeft).alignment)
                    .animation(.easeInOut(duration: 0.2), value: model.controlsShown)
            }
            if model.controlsShown {
                VStack(spacing: 6) {
                    phoneToolbar
                    statusLine
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                Button {
                    withAnimation { model.controlsShown = true }
                } label: {
                    Capsule()
                        .fill(.white.opacity(0.55))
                        .frame(width: 44, height: 5)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 20)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Show the toolbar"))
                .accessibilityIdentifier("showToolbar")
            }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: model.controlsShown)
    }

    private var phoneToolbar: some View {
        HStack(spacing: 4) {
            if let onLibrary {
                toolButton("To the library", systemImage: "chevron.backward", id: "toLibrary") {
                    model.keyboardShown = false
                    onLibrary()
                }
            }
            if manager.sessions.count > 1 {
                switchMenu
            }
            Spacer(minLength: 0)
            inputButtons
            displayMenu
            toolButton("Disconnect", systemImage: "xmark", id: "disconnect", tint: .red) {
                manager.close(model.id)
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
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

    // MARK: - the iPad (and a window of its own)

    private var padBody: some View {
        VStack(spacing: 0) {
            if !inWindow && !manager.sessions.isEmpty {
                tabStrip
            }
            HStack(spacing: 6) {
                statusLine
                Spacer(minLength: 0)
                inputButtons
                displayMenu
                if multipleWindows && !inWindow && UIDevice.current.userInterfaceIdiom == .pad {
                    toolButton("Open in new window", systemImage: "macwindow.badge.plus", id: "newWindow") {
                        openWindow(id: "session", value: model.id)
                    }
                }
                toolButton("Disconnect", systemImage: "xmark.circle", id: "disconnect", tint: .red) {
                    manager.close(model.id)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemBackground))
            // the keyboard does not shrink the picture by its height (it resized an "auto" desktop each time it came; 20 points still go –
            // docs/MATGATE.md › 8). The split view's detail reaches the bottom edge already: the safe area setting is the phone's.
            screen
                .ignoresSafeArea(.keyboard)
                .overlay(alignment: (PerfCorner(rawValue: perfCorner) ?? .topLeft).alignment) {
                    perfOverlay?.padding(8)
                }
        }
        // black only behind the picture: painted into the safe areas it lay under the navigation bar and the floating sidebar of iPadOS 26, whose
        // glass then turned the whole window grey in the light appearance
        .background(Color.black, ignoresSafeAreaEdges: [])
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(manager.sessions) { session in
                    let selected = session.id == model.id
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
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sessionTab")
                        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .background(selected ? AnyShapeStyle(MatTheme.gate.opacity(0.18)) : AnyShapeStyle(.quaternary), in: Capsule())
                    .overlay {
                        if selected {
                            Capsule().strokeBorder(MatTheme.gateText.opacity(0.6), lineWidth: 1)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .accessibilityIdentifier("sessionTabs")
    }

    // MARK: - the parts

    /// The picture with what lies over it (connecting, reconnecting, the end).
    private var screen: some View {
        ZStack {
            Color.black
            if model.owner == token {
                SessionCanvasView(model: model)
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
        case .waiting, .connecting, .authenticating, .certificate:
            if model.backend?.framebuffer.size.isEmpty ?? true {
                card {
                    ProgressView()
                        .tint(.white)
                    Text(Self.status(of: model))
                }
            }
        case .reconnecting:
            card {
                ProgressView()
                    .tint(.white)
                Text("Reconnecting…")
                    .font(.headline)
                Text(Self.status(of: model))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .accessibilityIdentifier("reconnecting")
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
            card {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.largeTitle)
                Text(Self.endText(model.endReason))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("endReason")
                HStack {
                    Button("Reconnect") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("reconnect")
                    Button("Close") { manager.close(model.id) }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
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

    /// Keyboard, pointer mode, Ctrl+Alt+Del, paste – none while watching only.
    @ViewBuilder
    private var inputButtons: some View {
        if !model.isWatchOnly {
            toolButton(model.keyboardShown ? "Hide keyboard" : "Keyboard", systemImage: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard",
                       id: "keyboard") {
                model.keyboardShown.toggle()
            }
            toolButton(model.pointerMode == .touchpad ? "Touchpad" : "Direct touch",
                       systemImage: model.pointerMode == .touchpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left", id: "pointerMode") {
                model.pointerMode = model.pointerMode == .touchpad ? .direct : .touchpad
            }
            if model.capabilities.contains(.secureAttention) || model.target.protocolKind == .rdp {
                toolButton("Ctrl+Alt+Del", systemImage: "command", id: "secureAttention") {
                    model.secureAttention()
                }
            }
            PasteButton(payloadType: String.self) { texts in
                let text = texts.joined(separator: "\n")
                Task { @MainActor in model.paste(text) }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.capsule)
            .tint(.gray)
            .accessibilityIdentifier("paste")
        } else {
            Label("Watch only", systemImage: "eye")
                .font(.footnote)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
        }
    }

    /// The display: a small panel (as the dialog of Matgate's page) – quality, resolution and, fitting the window, the scale in steps and on a
    /// slider; the numbers in the picture and their corner; the safe area (the phone); "the whole picture". A panel, not a menu: the bar stays while it is open (hiding the bar closed a menu under the finger).
    private var displayMenu: some View {
        Button {
            showDisplay = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Display"))
        .accessibilityIdentifier("display")
        .popover(isPresented: $showDisplay) {
            DisplayPanel(model: model, phone: phone, safeArea: $safeArea, perfSize: $perfSize, perfCorner: $perfCorner) { showDisplay = false }
                .presentationCompactAdaptation(.popover)
        }
        .onChange(of: showDisplay) { _, open in
            if !open { scheduleHide() }
        }
    }

    private var resolutions: [String] {
        let all = ConnectionForm.resolutions
        return all.contains(model.resolution) ? all : all + [model.resolution]
    }

    private func toolButton(_ title: LocalizedStringKey, systemImage: String, id: String, tint: Color? = nil,
                            action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .foregroundStyle(tint ?? Color.primary)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    /// The numbers in the picture while the session is live and they are switched on.
    private var perfOverlay: PerformanceOverlay? {
        guard let size = PerfSize(rawValue: perfSize), size != .off, model.phase == .live, model.owner == token else { return nil }
        return PerformanceOverlay(model: model, size: size, corner: PerfCorner(rawValue: perfCorner) ?? .topLeft)
    }

    /// One line: what the session does now; live, the numbers as chips (Matgate's status bar, ThixGate's): frames a second, the latency
    /// coloured, the data rate – each only when it is measured.
    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Self.statusColor(model.phase, latency: model.meter.latest?.latency))
                .frame(width: 8, height: 8)
            if model.phase == .live, let sample = model.meter.latest {
                Text("Connected")
                    .font(.footnote)
                    .lineLimit(1)
                chip(Text(verbatim: "\(Int((sample.sent ?? sample.shown).rounded())) fps"))
                if let latency = SessionMeter.latency(sample) {
                    chip(Text(verbatim: latency), tone: SessionMeter.tone(sample.latency))
                }
                if let kbps = sample.kbps {
                    chip(Text(verbatim: SessionMeter.rate(kbps)))
                }
            } else {
                Text(Self.status(of: model))
                    .font(.footnote.monospacedDigit())
                    .lineLimit(1)
            }
            if model.phase == .ended || model.phase == .suspended {
                Button("Reconnect") { model.reconnect() }
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessionStatus")
    }

    private func chip(_ text: Text, tone: SessionMeter.Tone? = nil) -> some View {
        text
            .font(.caption.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .foregroundStyle(Self.toneColour(tone))
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }

    /// The toolbar of the phone hides 5 s after the last touch of it while the session is live.
    private func scheduleHide() {
        hideTask?.cancel()
        guard phone else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, model.phase == .live, model.credentialPrompt == nil, model.certificatePrompt == nil else { return }
            if showDisplay { return }
            withAnimation { model.controlsShown = false }
        }
    }


    // MARK: - words

    static func status(of model: SessionModel) -> String {
        switch model.phase {
        case .waiting, .connecting:
            return String(localized: "Connecting…")
        case .authenticating:
            return String(localized: "Signing in…")
        case .certificate:
            return String(localized: "Checking the certificate…")
        case .live:
            guard let sample = model.meter.latest else { return String(localized: "Connected") }
            let fps = Int((sample.sent ?? sample.shown).rounded())
            if let rtt = sample.latency {
                return String(localized: "Connected · \(fps) fps · \(Int(rtt.rounded())) ms")
            }
            return String(localized: "Connected · \(fps) fps")
        case .reconnecting(let attempt, let seconds):
            return seconds > 0 ? String(localized: "Attempt \(attempt), in \(seconds) s") : String(localized: "Attempt \(attempt)…")
        case .suspended:
            return String(localized: "Paused")
        case .ended:
            return endText(model.endReason)
        }
    }

    static func endText(_ reason: EndReason?) -> String {
        switch reason {
        case .none, .userClosed:
            return String(localized: "Disconnected.")
        case .remoteClosed(let message):
            return message.map { String(localized: "The remote computer ended the session: \($0)") }
                ?? String(localized: "The remote computer ended the session.")
        case .taken:
            return String(localized: "The session was taken over somewhere else.")
        case .authFailed(let message):
            return message.map { String(localized: "The sign-in was refused: \($0)") } ?? String(localized: "The sign-in was refused.")
        case .certificateRejected:
            return String(localized: "The certificate was not trusted.")
        case .network(let message):
            return String(localized: "The connection broke: \(message)")
        case .signedOut:
            return String(localized: "The Matgate signed this device out.")
        case .error(let message):
            return message
        }
    }

    static func statusColor(_ phase: SessionModel.Phase, latency: Double? = nil) -> Color {
        switch phase {
        case .live: return SessionMeter.tone(latency) == .poor ? .red : SessionMeter.tone(latency) == .fair ? .orange : .green
        case .ended: return .red
        case .suspended: return .gray
        default: return .orange
        }
    }

    /// Green, amber, red for text on the bar (the system's, readable light and dark); nil = the normal text.
    static func toneColour(_ tone: SessionMeter.Tone?) -> Color {
        switch tone {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        case nil: return .primary
        }
    }

    static func qualityName(_ quality: Quality) -> Text {
        switch quality {
        case .auto: return Text("Automatic")
        case .medium: return Text("Medium")
        case .low: return Text("Low (slow networks)")
        case .fast: return Text("Fast (16 bits)")
        }
    }

    static func resolutionName(_ resolution: String) -> Text {
        switch resolution {
        case "auto": return Text("Fit to window")
        case "native": return Text("The computer's")
        default: return Text(verbatim: resolution.replacingOccurrences(of: "x", with: " × "))
        }
    }
}

/// The UIKit screen of a session in SwiftUI.
struct SessionCanvasView: UIViewRepresentable {
    let model: SessionModel

    func makeUIView(context: Context) -> SessionInputView {
        SessionInputView(model: model)
    }

    func updateUIView(_ view: SessionInputView, context: Context) {
        // read here, so SwiftUI calls again when they change
        _ = model.pointerMode
        _ = model.quality
        _ = model.keyboardShown
        _ = model.zoomResetToken
        _ = model.phase
        view.refresh()
    }

    static func dismantleUIView(_ view: SessionInputView, coordinator: ()) {
        view.releaseEverything()
    }
}

/// The panel of the display (as Matgate's dialog): quality, resolution, the scale of "fit to window" (steps 50–200 %, a slider 25–300 %, as
/// Matgate's page), the numbers in the picture and their corner, the safe area (the phone), the whole picture.
struct DisplayPanel: View {
    let model: SessionModel
    let phone: Bool
    @Binding var safeArea: Bool
    @Binding var perfSize: String
    @Binding var perfCorner: String
    let done: () -> Void
    @State private var slider: Double = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Quality", systemImage: "speedometer", id: "quality") {
                Picker(selection: Binding(get: { model.quality }, set: { model.setQuality($0) })) {
                    ForEach(Quality.allCases, id: \.self) { quality in
                        SessionScreen.qualityName(quality).tag(quality)
                    }
                } label: { EmptyView() }
            }
            row("Resolution", systemImage: "aspectratio", id: "resolution") {
                Picker(selection: Binding(get: { model.resolution }, set: { model.setResolution($0) })) {
                    ForEach(resolutions, id: \.self) { resolution in
                        SessionScreen.resolutionName(resolution).tag(resolution)
                    }
                } label: { EmptyView() }
            }

            if model.resolution == "auto" {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Scale", systemImage: "plus.magnifyingglass")
                        Spacer()
                        Text(verbatim: "\(Int(slider)) %")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("scaleValue")
                    }
                    HStack(spacing: 6) {
                        ForEach(SessionModel.scales, id: \.self) { step in
                            let chosen = model.scale == step
                            Button {
                                slider = Double(step)
                                model.setScale(step)
                            } label: {
                                Text(verbatim: "\(step)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize()
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .foregroundStyle(chosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                    .background(chosen ? AnyShapeStyle(MatTheme.gate) : AnyShapeStyle(.quaternary), in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: "\(step) %"))
                            .accessibilityAddTraits(model.scale == step ? .isSelected : [])
                            .accessibilityIdentifier("scale-\(step)")
                        }
                    }
                    Slider(value: $slider, in: 25...300, step: 5) { editing in
                        if !editing { model.setScale(Int(slider)) }
                    }
                    .accessibilityIdentifier("scaleSlider")
                    Text("100 % = one pixel of the computer per point of this screen; 50 % = a desktop twice as large, shown smaller.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            row("Numbers in the picture", systemImage: "chart.xyaxis.line", id: "perfSize") {
                Picker(selection: $perfSize) {
                    ForEach(PerfSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size.rawValue)
                    }
                } label: { EmptyView() }
            }
            if perfSize != PerfSize.off.rawValue {
                row("Corner", systemImage: "rectangle.portrait.inset.filled", id: "perfCorner") {
                    Picker(selection: $perfCorner) {
                        ForEach(PerfCorner.allCases, id: \.self) { corner in
                            Text(corner.title).tag(corner.rawValue)
                        }
                    } label: { EmptyView() }
                }
            }
            if phone {
                Toggle(isOn: $safeArea) {
                    Label("Safe area", systemImage: "rectangle.inset.filled")
                }
                .accessibilityIdentifier("safeAreaToggle")
            }
            Button {
                model.resetZoom()
                done()
            } label: {
                Label("Whole picture", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .accessibilityIdentifier("wholePicture")
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { slider = Double(model.scale) }
        .onChange(of: model.scale) { _, scale in slider = Double(scale) }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, systemImage: String, id: String, @ViewBuilder _ content: () -> Content) -> some View {
        LabeledContent {
            content()
                .pickerStyle(.menu)
                .accessibilityIdentifier(id)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private var resolutions: [String] {
        let all = ConnectionForm.resolutions
        return all.contains(model.resolution) ? all : all + [model.resolution]
    }
}

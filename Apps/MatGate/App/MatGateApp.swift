import MatKit
import SwiftUI

@main
struct MatGateApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var model = AppModel.shared
    @State private var editor = LibraryEditor()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(editor)
                .tint(MatTheme.gateText)
                .modifier(DebugAppearance())
                .task { await model.load() }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }

        // a session in a window of its own (iPad: Stage Manager, Split View) – the session stays the manager's, so moving it between a tab and a
        // window keeps it running
        WindowGroup(id: "session", for: String.self) { $id in
            SessionWindow(id: id)
                .environment(model)
                .tint(MatTheme.gateText)
                .modifier(DebugAppearance())
        }
    }
}

/// The welcome on the first start, then the library: tabs on a phone (and in a narrow window), the sidebar on a wide screen.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.environment["MATGATE_NARROW"] == "1" {
                // the screenshots of a narrow window on the iPad (Slide Over, a third of the screen): XCUITest cannot make one
                content.environment(\.horizontalSizeClass, .compact)
            } else {
                content
            }
            #else
            content
            #endif
        }
        .libraryEditing()
        .alert(Text("Matgate"), isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: model.notice ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.started {
            LibraryRoot()
        } else {
            WelcomeView()
        }
    }
}

/// The tabs or the sidebar, by the width of the window.
struct LibraryRoot: View {
    @WideLayout private var wide

    var body: some View {
        if wide {
            LibrarySplitView()
        } else {
            PhoneRootView()
        }
    }
}

/// A session in a window of its own.
struct SessionWindow: View {
    @Environment(AppModel.self) private var model
    let id: String?

    var body: some View {
        if let id, let session = model.sessions.session(id) {
            SessionView(session: session, manager: model.sessions, inWindow: true)
        } else {
            ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
        }
    }
}

/// `MATGATE_APPEARANCE=dark|light` (DEBUG, the screenshots): the appearance whatever the simulator is set to.
struct DebugAppearance: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["MATGATE_APPEARANCE"] {
        case "dark": content.preferredColorScheme(.dark)
        case "light": content.preferredColorScheme(.light)
        default: content
        }
        #else
        content
        #endif
    }
}

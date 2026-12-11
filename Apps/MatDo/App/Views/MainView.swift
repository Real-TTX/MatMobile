import MatKit
import SwiftUI

/// The tabs (Heute, Demnächst, Eingang, Projekte, Suche) of the list shown; the gear opens the settings, "+" the quick add with the defaults of the page,
/// a tap on a task its page. On a wide screen (an iPad) the sidebar of `DoSplitView` instead of the tabs, a task in a column at the right.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @WideLayout private var wide
    @State private var tab = "today"
    /// The page beside the sidebar on a wide screen (kept in step with `tab` when the window changes between narrow and wide).
    @State private var widePage: DoPage = .today
    @State private var quickDefaults: QuickDefaults?
    @State private var openID: String?
    @State private var settings = false
    @State private var signingIn = false
    /// The pages pushed on the tab Projekte (a project or a label a shortcut opened).
    @State private var projectsPath = NavigationPath()

    var body: some View {
        if let store = model.current {
            let today = LocalDate.today()
            // the numbers of MatDo's menu: due today and overdue, the open tasks of the inbox
            let dueCount = store.index.open.filter { $0.dueDate.map { $0 <= today } ?? false }.count
            let inboxCount = store.data.inbox.map { inbox in store.index.open.filter { $0.projectId == inbox.id }.count } ?? 0
            Group {
                if wide {
                    DoSplitView(store: store, page: $widePage, openID: $openID) { settings = true }
                } else {
                    tabs(store, dueCount: dueCount, inboxCount: inboxCount)
                }
            }
            .background {
                DoKeyboardShortcuts {
                    quickDefaults = wide ? widePage.quickDefaults : (tab == "today" ? QuickDefaults(dueDate: LocalDate.today()) : QuickDefaults())
                } show: { target in
                    widePage = target
                    tab = target.tab
                }
            }
            .onChange(of: wide) { _, wide in
                if wide {
                    if widePage.tab != tab { widePage = DoPage(tab: tab) }
                } else {
                    tab = widePage.tab
                    switch widePage {
                    case .project(let id): projectsPath = NavigationPath([ProjectsPage.project(id)])
                    case .label(let id): projectsPath = NavigationPath([ProjectsPage.label(id)])
                    default: break
                    }
                }
            }
            .id(store.connection.id)
            .onChange(of: store.connection.id) { _, _ in projectsPath = NavigationPath() }
            .modifier(TaskActionsHost(store: store))
            .environment(\.openTask, OpenTaskAction { openID = $0 })
            .environment(\.quickAdd, QuickAddAction { quickDefaults = $0 })
            .sheet(item: Binding(get: { quickDefaults.map(DefaultsBox.init) }, set: { quickDefaults = $0?.defaults })) { box in
                QuickAddView(store: store, defaults: box.defaults)
            }
            // a task: a sheet on the phone; on a wide screen the column at the right of DoSplitView
            .sheet(item: Binding(get: { wide ? nil : openID.map(IDBox.init) }, set: { openID = $0?.id })) { box in
                TaskDetailView(store: store, taskID: box.id)
                    .environment(\.openTask, OpenTaskAction { openID = $0 })
                    .environment(\.quickAdd, QuickAddAction { defaults in
                        openID = nil
                        quickDefaults = defaults
                    })
            }
            .sheet(isPresented: $settings) {
                SettingsView()
            }
            .sheet(isPresented: $signingIn) {
                SignInView(target: store.isCloud ? .cloud(listID: store.connection.id) : .matdo, server: store.connection.serverURL) { signingIn = false }
            }
            .alert(String(localized: "Sign in again"), isPresented: Binding(get: { store.state == .signedOut && !signingIn && !settings }, set: { _ in })) {
                Button("Sign in") { signingIn = true }
                Button("Later", role: .cancel) {}
            } message: {
                Text(store.isCloud ? String(localized: "The cloud no longer accepts this iPhone (it was removed from the devices of your account). Please sign in again.")
                                   : String(localized: "MatDo no longer accepts this iPhone (it was disconnected under Connected apps). Please sign in again."))
            }
            .alert(String(localized: "Not saved"), isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
                Button("OK", role: .cancel) { store.message = nil }
            } message: {
                Text(store.message ?? "")
            }
            .onChange(of: model.route) { _, route in
                follow(route)
            }
            .onAppear { follow(model.route) }
            .onChange(of: model.openTask?.task) { _, task in
                if let task {
                    openID = task
                    model.openTask = nil
                }
            }
            .task {
                #if DEBUG
                // the screenshots: no question of the system over the list
                if ProcessInfo.processInfo.environment["MATDO_NO_ASK"] == "1" { return }
                #endif
                _ = await Reminders.requestPermission()
                Reminders.shared.scheduleSoon()
            }
        }
    }

    /// The tabs of the phone (and of a narrow window on the iPad).
    private func tabs(_ store: ListStore, dueCount: Int, inboxCount: Int) -> some View {
            TabView(selection: $tab) {
                page { TodayView(store: store) }
                    .tabItem { Label("Today", systemImage: "star") }
                    .badge(dueCount)
                    .tag("today")
                page { UpcomingView(store: store) }
                    .tabItem { Label("Upcoming", systemImage: "calendar") }
                    .tag("upcoming")
                page { InboxView(store: store) }
                    .tabItem { Label("Inbox", systemImage: "tray") }
                    .badge(inboxCount)
                    .tag("inbox")
                page(path: $projectsPath) {
                    ProjectsView(store: store)
                        .navigationDestination(for: ProjectsPage.self) { page in
                            switch page {
                            case .project(let id): ProjectTasksView(store: store, projectID: id)
                            case .label(let id): LabelTasksView(store: store, labelID: id)
                            }
                        }
                }
                    .tabItem { Label("Projects", systemImage: "folder") }
                    .tag("projects")
                page { SearchView(store: store) }
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag("search")
            }
    }

    /// Where a widget, a control or Siri sent the app: a tab, the quick add, a task (a sheet open is closed first).
    private func follow(_ route: AppModel.Route?) {
        guard let route else { return }
        model.route = nil
        let covered = settings || openID != nil || quickDefaults != nil
        settings = false
        openID = nil
        quickDefaults = nil
        Task {
            if covered {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            switch route {
            case .tab(let name):
                tab = name
                widePage = DoPage(tab: name)
            case .add:
                quickDefaults = wide ? widePage.quickDefaults : (tab == "today" ? QuickDefaults(dueDate: LocalDate.today()) : QuickDefaults())
            case .task(let id):
                openID = id
            case .project(let id):
                tab = "projects"
                projectsPath = NavigationPath([ProjectsPage.project(id)])
                widePage = .project(id)
            case .label(let id):
                tab = "projects"
                projectsPath = NavigationPath([ProjectsPage.label(id)])
                widePage = .label(id)
            }
        }
    }

    /// A tab: its own navigation (the tab Projekte with a path a shortcut can set), with the switch of the lists, the gear and "+".
    @ViewBuilder
    private func page<Content: View>(path: Binding<NavigationPath>? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        if let path {
            NavigationStack(path: path) {
                bar(content())
            }
        } else {
            NavigationStack {
                bar(content())
            }
        }
    }

    private func bar<Content: View>(_ content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ListSwitcher()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        settings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(String(localized: "Settings"))
                    .accessibilityIdentifier("settings")
                }
            }
    }
}

/// A page of the tab Projekte that a link or a shortcut opens.
enum ProjectsPage: Hashable {
    case project(String)
    case label(String)
}

private struct DefaultsBox: Identifiable {
    let id = UUID()
    let defaults: QuickDefaults
}

private struct IDBox: Identifiable {
    let id: String
}

/// The lists of the person (this iPhone, ThixCloud, MatDo servers): only with two or more.
struct ListSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.connections.count > 1, let current = model.current {
            Menu {
                ForEach(model.connections) { connection in
                    Button {
                        model.show(connection.id)
                    } label: {
                        if connection.id == current.connection.id {
                            Label(connection.name, systemImage: "checkmark")
                        } else {
                            Text(connection.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: current.connection.symbol)
                    Text(current.connection.name)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
            }
            .accessibilityIdentifier("listSwitcher")
        }
    }
}

/// The "+" at the bottom right of every list: the quick add with the defaults of the page.
struct AddButton: View {
    @Environment(\.quickAdd) private var quickAdd
    let defaults: QuickDefaults

    var body: some View {
        Button {
            quickAdd(defaults)
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Circle().fill(MatTheme.doRed))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
        }
        .padding(20)
        .accessibilityLabel(String(localized: "Add task"))
        .accessibilityIdentifier("add")
    }
}

/// Where the sync stands, above a list: offline with changes waiting, signed out, a server without the API, an error.
struct SyncBanner: View {
    let store: ListStore

    var body: some View {
        if let text {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("syncBanner")
        }
    }

    private var icon: String {
        switch store.state {
        case .offline: return "wifi.slash"
        case .signedOut: return "person.crop.circle.badge.exclamationmark"
        default: return "exclamationmark.triangle"
        }
    }

    private var text: String? {
        switch store.state {
        case .offline:
            return store.pending > 0 ? String(localized: "Offline – \(store.pending) changes wait on this iPhone.") : String(localized: "Offline – the list as it was last.")
        case .signedOut:
            return String(localized: "Signed out – sign in again in the settings.")
        case .needsUpdate:
            return store.isCloud ? String(localized: "This cloud does not know MatDo yet.") : String(localized: "This MatDo needs an update for the app.")
        case .failed(let message):
            return message
        case .idle, .ok:
            return nil
        }
    }
}

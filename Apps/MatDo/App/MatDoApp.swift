import MatKit
import SwiftUI
import UserNotifications

@main
struct MatDoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
                .tint(MatTheme.doRedText)
                .preferredColorScheme(Self.appearance)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.enteredBackground()
            default: break
            }
        }
    }

    /// Screenshots (DEBUG): `MATDO_APPEARANCE=dark` (or `light`) shows the app so, whatever the simulator is set to.
    private static var appearance: ColorScheme? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["MATDO_APPEARANCE"] {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// The answers to the notifications (Erledigt, Morgen, a tap) come through UIKit.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Reminders.registerCategories()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let connection = info["connection"] as? String, let task = info["task"] as? String else {
            return
        }

        let action = response.actionIdentifier
        await MainActor.run {
            AppModel.shared.handleNotification(connection: connection, task: task, action: action)
        }
    }
}

/// The state of the app: the connections, a store per list, the list shown.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var connections: [Connection] = []
    private(set) var stores: [String: ListStore] = [:]
    private(set) var currentID: String?
    /// A task to open (a tap on a notification).
    var openTask: (connection: String, task: String)?
    /// Where a widget, a control or Siri wants the app (MainView goes there and clears it).
    var route: Route?
    private var active = false

    enum Route: Equatable {
        case tab(String)
        case add
        case task(String)
    }

    init() {
        reload()
        WidgetSync.shared.observe()
        applyWidgetActions()
    }

    /// The links of the widgets: `matdo://today|upcoming|inbox|add`, `matdo://task/<id>`, `matdo://project/<id>`, `matdo://label/<id>`, `?list=<id>`.
    func open(_ url: URL) {
        guard url.scheme == WidgetLink.scheme, let host = url.host() else { return }
        let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value
        let id = url.pathComponents.dropFirst().first
        switch host {
        case "add": route(.add, list: list)
        case "task": if let id { route(.task(id), list: list) }
        case "today", "upcoming", "inbox": route(.tab(host), list: list)
        case "project", "label": route(.tab("projects"), list: list)
        default: break
        }
    }

    func route(_ route: Route, list: String?) {
        if let list, stores[list] != nil, list != currentID {
            show(list)
        }

        self.route = route
    }

    /// The check-offs made in a widget: through the stores (their rules, their sync), then the widgets again.
    func applyWidgetActions() {
        let actions = WidgetFeed.take()
        if !actions.isEmpty {
            WidgetSync.apply(actions, stores: stores)
        }

        WidgetSync.shared.updateSoon()
    }

    var current: ListStore? {
        currentID.flatMap { stores[$0] }
    }

    func reload() {
        connections = Connections.all()
        for connection in connections where stores[connection.id]?.connection != connection {
            stores[connection.id]?.stopLive()
            let store = ListStore(connection: connection, folder: ListStore.folder(for: connection.kind))
            store.onChange = {
                Reminders.shared.scheduleSoon()
                WidgetSync.shared.updateSoon()
            }
            stores[connection.id] = store
        }

        for id in stores.keys where !connections.contains(where: { $0.id == id }) {
            stores[id]?.stopLive()
            stores.removeValue(forKey: id)
        }

        let wanted = Connections.currentID.flatMap { id in connections.first { $0.id == id } } ?? connections.first
        currentID = wanted?.id
        Reminders.shared.scheduleSoon()
        WidgetSync.shared.updateSoon()
    }

    func show(_ id: String) {
        guard stores[id] != nil else { return }
        current?.stopLive()
        currentID = id
        Connections.currentID = id
        WidgetSync.shared.updateSoon()
        if active {
            current?.startLive()
        }
    }

    /// A server allowed this device: a new connection – or the one of that server and account again, with the new token.
    @discardableResult
    func connected(kind: Connection.Kind, server: URL, token: String, accountName: String) -> Connection {
        var connection: Connection
        if let existing = connections.first(where: { $0.kind == kind && $0.serverURL == server && ($0.accountName ?? "") == accountName }) {
            connection = existing
        } else {
            connection = Connection(id: Format.newID(), kind: kind, name: Connections.suggestedName(kind: kind, server: server), server: server.absoluteString,
                                    accountName: accountName)
            if connections.contains(where: { $0.name == connection.name }) && !accountName.isEmpty {
                connection.name = "\(connection.name) (\(accountName))"
            }
        }

        Connections.setToken(token, for: connection.id)
        Connections.put(connection)
        stores[connection.id]?.stopLive()
        stores.removeValue(forKey: connection.id)
        reload()
        show(connection.id)
        Task { await stores[connection.id]?.sync() }
        return connection
    }

    /// A new list on this iPhone (no account): made with its inbox and shown.
    @discardableResult
    func startLocal(name: String) -> Connection {
        let connection = Connection.local(name: name)
        Connections.put(connection)
        reload()
        show(connection.id)
        return connection
    }

    /// A name for a new list on this iPhone: "My iPhone", then "My iPhone 2" …
    var suggestedLocalName: String {
        let base = String(localized: "My iPhone")
        var name = base
        var number = 2
        while connections.contains(where: { $0.name == name }) {
            name = "\(base) \(number)"
            number += 1
        }

        return name
    }

    /// Moves a list on this iPhone into a ThixCloud list: the cloud is read first (its inbox, its projects), every record is taken over and saved, then the
    /// list on this iPhone is deleted and the cloud list shown; the sync pushes it. Throws when the cloud cannot be read (nothing changed then).
    @discardableResult
    func move(_ local: Connection, into cloud: Connection) async throws -> Int {
        guard local.isLocal, cloud.kind == .matcloud, let source = stores[local.id], let target = stores[cloud.id] else {
            throw MoveError.notPossible
        }

        await target.sync()
        guard target.state == .ok, target.data.inbox != nil else {
            throw MoveError.cloudUnreachable
        }

        let count = target.adopt(source.data)
        await target.flush()
        remove(local)
        show(cloud.id)
        await target.sync()
        return count
    }

    enum MoveError: Error {
        case notPossible
        case cloudUnreachable
    }

    func rename(_ connection: Connection, to name: String) {
        var changed = connection
        changed.name = name
        Connections.put(changed)
        reload()
    }

    func remove(_ connection: Connection) {
        stores[connection.id]?.forget()
        Connections.remove(connection.id)
        reload()
        if active {
            current?.startLive()
        }
    }

    func becameActive() {
        active = true
        applyWidgetActions()
        current?.startLive()
        for store in stores.values where store !== current {
            Task { await store.sync() }
        }
    }

    func enteredBackground() {
        active = false
        for store in stores.values {
            store.stopLive()
        }

        Reminders.shared.schedule()
        WidgetSync.shared.update()
    }

    func handleNotification(connection: String, task: String, action: String) {
        guard let store = stores[connection] else { return }
        switch action {
        case Reminders.doneAction:
            store.complete(task)
        case Reminders.tomorrowAction:
            store.setDue(task, LocalDate.today().adding(days: 1))
        default:
            show(connection)
            openTask = (connection, task)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        #if DEBUG
        if let page = ProcessInfo.processInfo.environment["MATDO_WIDGET_GALLERY"].flatMap(Int.init), !model.connections.isEmpty {
            WidgetGallery(page: page)
        } else {
            content
        }
        #else
        content
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if model.connections.isEmpty {
            WelcomeView()
        } else {
            MainView()
        }
    }
}

import Foundation

/// What the widgets show, written by the app into the app group after every change and sync (`WidgetFeed`), read by the widget extension – which never
/// asks the network and never opens a list's own file. A check-off in a widget is a `WidgetAction` (a file of its own in the app group): the widget hides
/// the task at once, the app makes the check-off through the list's store (its rules, its queue or sync) when it runs next – at once while it is open.
struct WidgetSnapshot: Codable, Sendable {
    static let currentVersion = 1

    var version = WidgetSnapshot.currentVersion
    var written = Date()
    /// The list the app shows (the widgets' default).
    var current: String?
    var lists: [WidgetList] = []

    func list(_ id: String?) -> WidgetList? {
        if let id, let list = lists.first(where: { $0.id == id }) {
            return list
        }

        return lists.first { $0.id == current } ?? lists.first
    }
}

/// One list as the widgets need it: its open tasks (the nearest first, at most `WidgetFeed.taskLimit`), projects and labels.
struct WidgetList: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var name: String
    /// `local`, `matcloud`, `matdo`.
    var kind: String
    var inbox: String?
    var projects: [WidgetTag] = []
    var labels: [WidgetTag] = []
    var tasks: [WidgetTask] = []
}

struct WidgetTag: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var color: String?
}

struct WidgetTask: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var content: String
    var due: LocalDate?
    var time: LocalTime?
    var priority: Int
    var project: String?
    var parent: String?
    var labels: [String] = []
    var recurring = false
    var order: Double = 0
}

/// What a widget shows of a list.
enum WidgetView: String, Codable, Sendable, CaseIterable {
    case today, upcoming, inbox, project, label
}

/// The tasks of a view on a day, in the order of the app (date, time – none last –, priority, order).
struct WidgetSelection: Sendable {
    var tasks: [WidgetTask]
    var overdue: Int
    var today: Int

    static func make(_ list: WidgetList?, view: WidgetView, filter: String?, today: LocalDate, hidden: Set<String> = []) -> WidgetSelection {
        guard let list else {
            return WidgetSelection(tasks: [], overdue: 0, today: 0)
        }

        let open = list.tasks.filter { !hidden.contains($0.id) }
        let overdue = open.filter { ($0.due ?? .farFuture) < today }.count
        let dueToday = open.filter { $0.due == today }.count
        var tasks: [WidgetTask]
        switch view {
        case .today:
            tasks = open.filter { ($0.due ?? .farFuture) <= today }
        case .upcoming:
            let end = today.adding(days: 6)
            tasks = open.filter { $0.due.map { $0 >= today && $0 <= end } ?? false }
        case .inbox:
            tasks = open.filter { $0.project == list.inbox && $0.parent == nil }
        case .project:
            tasks = open.filter { $0.project == (filter ?? list.inbox) && $0.parent == nil }
        case .label:
            tasks = filter.map { id in open.filter { $0.labels.contains(id) } } ?? []
        }

        tasks.sort(by: order)
        return WidgetSelection(tasks: tasks, overdue: overdue, today: dueToday)
    }

    static func order(_ a: WidgetTask, _ b: WidgetTask) -> Bool {
        let da = a.due ?? .farFuture
        let db = b.due ?? .farFuture
        if da != db { return da < db }
        let ta = a.time?.minutes ?? 10_000
        let tb = b.time?.minutes ?? 10_000
        if ta != tb { return ta < tb }
        if a.priority != b.priority { return a.priority < b.priority }
        if a.order != b.order { return a.order < b.order }
        return a.id < b.id
    }
}

extension LocalDate {
    static let farFuture = LocalDate(9999, 12, 31)!
}

/// A check-off in a widget, waiting for the app: the task and the date it had (a check-off of a day that the app already moved on is not made twice).
struct WidgetAction: Codable, Sendable, Hashable {
    var id = UUID().uuidString
    var list: String
    var task: String
    var due: LocalDate?
    var at = Date()
}

/// The files of the widgets in the app group: `Widgets/snapshot.json` and `Widgets/Actions/<time>-<id>.json`.
enum WidgetFeed {
    static let appGroup = "group.info.schmoldt.matdo"
    /// The kinds of the widgets (`WidgetCenter` reloads them).
    static let tasksKind = "info.schmoldt.matdo.tasks"
    static let quickAddKind = "info.schmoldt.matdo.quickadd"
    /// Posted (Darwin) by the extension after a check-off: the app, if it runs, makes it at once.
    static let actionNotification = "info.schmoldt.matdo.widget-action"
    /// Open tasks per list in the snapshot (the nearest first).
    static let taskLimit = 400

    /// Where the files are (nil: no app group – a build without it; the tests set a folder).
    nonisolated(unsafe) static var folderOverride: URL?

    static var folder: URL? {
        if let folderOverride { return folderOverride }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Application Support/Widgets", isDirectory: true)
    }

    static var snapshotURL: URL? { folder?.appendingPathComponent("snapshot.json") }
    static var actionsFolder: URL? { folder?.appendingPathComponent("Actions", isDirectory: true) }

    static func read() -> WidgetSnapshot {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data), snapshot.version == WidgetSnapshot.currentVersion else {
            return WidgetSnapshot()
        }

        return snapshot
    }

    static func write(_ snapshot: WidgetSnapshot) {
        guard let url = snapshotURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // the next change writes it again
        }
    }

    /// A check-off of a widget, kept until the app made it.
    static func add(_ action: WidgetAction) {
        guard let folder = actionsFolder else { return }
        let name = String(format: "%.0f-%@.json", action.at.timeIntervalSince1970 * 1000, action.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(action).write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The check-offs waiting, oldest first.
    static func pending() -> [WidgetAction] {
        files().compactMap { url in (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(WidgetAction.self, from: $0) } }
    }

    /// Takes the waiting check-offs (they are deleted: each is made once).
    static func take() -> [WidgetAction] {
        var actions: [WidgetAction] = []
        for url in files() {
            if let data = try? Data(contentsOf: url), let action = try? JSONDecoder().decode(WidgetAction.self, from: data) {
                actions.append(action)
            }

            try? FileManager.default.removeItem(at: url)
        }

        return actions
    }

    private static func files() -> [URL] {
        guard let folder = actionsFolder,
              let names = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return []
        }

        return names.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The tasks the widgets leave out: checked off there, not yet by the app.
    static func hiddenTasks() -> Set<String> {
        Set(pending().map(\.task))
    }

    /// Tells the app (if it runs) that a check-off waits.
    static func notifyApp() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(actionNotification as CFString), nil, nil, true)
    }
}

/// The links of the widgets into the app: `matdo://today`, `matdo://upcoming`, `matdo://add`, `matdo://task/<id>`, `matdo://project/<id>`,
/// with `?list=<connection>`.
enum WidgetLink {
    static let scheme = "matdo"

    static func url(_ host: String, _ id: String? = nil, list: String?) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if let id {
            components.path = "/" + id
        }

        if let list {
            components.queryItems = [URLQueryItem(name: "list", value: list)]
        }

        return components.url ?? URL(string: "\(scheme)://\(host)")!
    }

    static func view(_ view: WidgetView, filter: String?, list: String?) -> URL {
        switch view {
        case .today: return url("today", list: list)
        case .upcoming: return url("upcoming", list: list)
        case .inbox: return url("inbox", list: list)
        case .project: return url("project", filter, list: list)
        case .label: return url("label", filter, list: list)
        }
    }
}

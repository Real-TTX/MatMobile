import AppIntents
import Foundation
import WidgetKit

// The intents of the widgets and controls – in the app AND the widget extension (`MATDO_WIDGETS` is set there). What only the app can do (its
// stores, its screens) is behind `#if !MATDO_WIDGETS`; an intent that opens the app runs in the app.

/// A list of the person (as the widgets know it from the snapshot).
struct ListEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "List")
    static var defaultQuery = ListQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init(_ list: WidgetList) {
        self.init(id: list.id, name: list.name)
    }
}

struct ListQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ListEntity] {
        WidgetFeed.read().lists.filter { identifiers.contains($0.id) }.map(ListEntity.init)
    }

    func suggestedEntities() async throws -> [ListEntity] {
        WidgetFeed.read().lists.map(ListEntity.init)
    }

    func defaultResult() async -> ListEntity? {
        WidgetFeed.read().list(nil).map(ListEntity.init)
    }
}

/// A project or a label of a list (`<list>|p|<id>`, `<list>|l|<id>`).
struct FilterEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Project or label")
    static var defaultQuery = FilterQuery()

    var id: String
    var name: String
    var listName: String

    var list: String { String(id.split(separator: "|", maxSplits: 2).first ?? "") }
    var isLabel: Bool { id.split(separator: "|", maxSplits: 2).dropFirst().first == "l" }
    var target: String { id.split(separator: "|", maxSplits: 2).last.map(String.init) ?? "" }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(isLabel ? "@" : "")\(name)", subtitle: "\(listName)")
    }

    static func all() -> [FilterEntity] {
        WidgetFeed.read().lists.flatMap { list in
            list.projects.map { FilterEntity(id: "\(list.id)|p|\($0.id)", name: $0.name, listName: list.name) }
                + list.labels.map { FilterEntity(id: "\(list.id)|l|\($0.id)", name: $0.name, listName: list.name) }
        }
    }
}

struct FilterQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FilterEntity] {
        FilterEntity.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [FilterEntity] {
        FilterEntity.all()
    }
}

extension WidgetView: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "View")
    static var caseDisplayRepresentations: [WidgetView: DisplayRepresentation] = [
        .today: DisplayRepresentation(title: "Today"),
        .upcoming: DisplayRepresentation(title: "Upcoming"),
        .inbox: DisplayRepresentation(title: "Inbox"),
        .project: DisplayRepresentation(title: "Project"),
        .label: DisplayRepresentation(title: "Label"),
    ]
}

/// The settings of a widget of tasks: which list, which view (a project or a label: which one – its list wins).
struct TaskListConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Tasks"
    static var description = IntentDescription("Today, upcoming, the inbox, a project or a label of one of your lists.")

    @Parameter(title: "List")
    var list: ListEntity?

    @Parameter(title: "Show", default: .today)
    var view: WidgetView

    @Parameter(title: "Project or label")
    var filter: FilterEntity?

    init() {}

    init(list: ListEntity? = nil, view: WidgetView, filter: FilterEntity? = nil) {
        self.list = list
        self.view = view
        self.filter = filter
    }

    /// The list shown: the filter's, the one chosen, else the one the app shows.
    var listID: String? {
        if (view == .project || view == .label), let filter { return filter.list }
        return list?.id
    }

    var filterID: String? {
        guard let filter, filter.isLabel == (view == .label) else { return nil }
        return filter.target
    }
}

/// The check in a widget: the task is checked off by the app (its rules: a repeating task moves on); the widget leaves it out at once.
struct CompleteTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Complete task"
    static var isDiscoverable = false

    @Parameter(title: "List")
    var list: String

    @Parameter(title: "Task")
    var task: String

    @Parameter(title: "Date")
    var due: String?

    init() {}

    init(list: String, task: WidgetTask) {
        self.list = list
        self.task = task.id
        self.due = task.due?.iso
    }

    func perform() async throws -> some IntentResult {
        WidgetFeed.add(WidgetAction(list: list, task: task, due: due.flatMap(LocalDate.init(iso:))))
        #if MATDO_WIDGETS
        WidgetFeed.notifyApp()
        #else
        await MainActor.run { AppModel.shared.applyWidgetActions() }
        #endif
        return .result()
    }
}

/// Opens the quick add (the control, the widget "Add task", Siri).
struct OpenQuickAddIntent: AppIntent {
    static var title: LocalizedStringResource = "Add task"
    static var description = IntentDescription("Opens MatDo's quick add.")
    static var openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult {
        #if !MATDO_WIDGETS
        await MainActor.run { AppModel.shared.route(.add, list: nil) }
        #endif
        return .result()
    }
}

/// Opens Heute of the list shown.
struct OpenTodayIntent: AppIntent {
    static var title: LocalizedStringResource = "Show today"
    static var description = IntentDescription("Opens MatDo on Today.")
    static var openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult {
        #if !MATDO_WIDGETS
        await MainActor.run { AppModel.shared.route(.tab("today"), list: nil) }
        #endif
        return .result()
    }
}

import AppIntents
import CoreSpotlight
import Foundation
import MatKit

// The things of a list for Siri and Shortcuts – a task, a project, a section, a label, a person of a team – read from the lists the app keeps on the
// iPhone (no network, except the members of a team project: MatDo knows them).

// MARK: - task

/// A task of a list: what an automation can use of it (title, date, project, list, priority, labels, link).
struct TaskEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Task")
    static var defaultQuery = TaskQuery()

    /// `<list>|<task>`
    var id: String

    @Property(title: "Title")
    var title: String

    /// The day (and the time, if it has one).
    @Property(title: "Due")
    var due: Date?

    @Property(title: "Project")
    var project: String

    @Property(title: "List")
    var list: String

    @Property(title: "Priority")
    var priority: TaskPriority

    @Property(title: "Labels")
    var labels: [String]

    @Property(title: "Deadline")
    var deadline: Date?

    @Property(title: "Description")
    var details: String?

    @Property(title: "Repetition")
    var repetition: String?

    @Property(title: "Completed")
    var isCompleted: Bool

    /// `matdo://task/<id>?list=<list>` – opens the task in the app.
    @Property(title: "Link")
    var link: URL

    /// "Heute 18:00 · Arbeit"
    var subtitle: String

    var listID: String { EntityID.split(id).first ?? "" }
    var taskID: String { EntityID.split(id).last ?? "" }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)", image: .init(systemName: isCompleted ? "checkmark.circle.fill" : "circle"))
    }

    @MainActor
    init(_ task: DoTask, in store: ListStore) {
        let today = store.today()
        let projectName = store.projectName(task.projectId)
        var parts: [String] = []
        if let date = task.dueDate {
            parts.append([DayText.short(date, today: today), task.dueTime.map { DayText.time($0) }].compactMap { $0 }.joined(separator: " "))
        }

        parts.append(projectName)
        // the plain properties first: the @Property ones are set through self
        id = EntityID.make(store.connection.id, task.id)
        subtitle = parts.joined(separator: " · ")
        title = task.content
        due = task.dueDate.map { $0.date(time: task.dueTime) }
        project = projectName
        list = store.connection.name
        priority = TaskPriority(task.priority)
        labels = task.labels.compactMap { store.data.labels[$0]?.name }
        deadline = task.deadlineDate.map { $0.date() }
        details = task.description
        repetition = task.isRepeating ? (task.recurrenceText ?? RecurrenceText.describe(task.recurrence)) : nil
        isCompleted = task.isCompleted
        link = WidgetLink.url("task", task.id, list: store.connection.id)
    }
}

struct TaskQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [TaskEntity] {
        await Self.tasks(identifiers)
    }

    func entities(matching string: String) async throws -> [TaskEntity] {
        await Self.search(string, list: nil, completed: false, limit: 50)
    }

    func suggestedEntities() async throws -> [TaskEntity] {
        await Self.suggested(limit: 40)
    }

    @MainActor
    static func tasks(_ identifiers: [String]) -> [TaskEntity] {
        let lists = IntentLists.live
        return identifiers.compactMap { identifier in
            let parts = EntityID.split(identifier)
            guard parts.count == 2, let store = lists.store(parts[0]), let task = store.data.tasks[store.currentID(parts[1])] else { return nil }
            return TaskEntity(task, in: store)
        }
    }

    /// The open tasks of every list, the nearest first (overdue and today on top) – what Siri knows by name.
    @MainActor
    static func suggested(limit: Int) -> [TaskEntity] {
        let lists = IntentLists.live
        let tasks = lists.stores.flatMap { store in store.index.open.map { (store, $0) } }
            .sorted { ListIndex.byDue($0.1, $1.1) }
            .prefix(limit)
        return tasks.map { TaskEntity($0.1, in: $0.0) }
    }

    /// The tasks whose title or description has the text (case and accents do not matter), open ones first, the nearest first.
    @MainActor
    static func search(_ text: String, list: String?, completed: Bool, limit: Int) -> [TaskEntity] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let lists = IntentLists.live
        var found: [(ListStore, DoTask)] = []
        for store in lists.stores(list) {
            for task in store.data.tasks.values where completed || !task.isCompleted {
                let haystack = task.content + " " + (task.description ?? "")
                if words.allSatisfy({ haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                    found.append((store, task))
                }
            }
        }

        found.sort { a, b in
            if a.1.isCompleted != b.1.isCompleted { return !a.1.isCompleted }
            return ListIndex.byDue(a.1, b.1)
        }

        return found.prefix(limit).map { TaskEntity($0.1, in: $0.0) }
    }
}

@available(iOS 18.0, *)
extension TaskEntity: IndexedEntity {
    var attributeSet: CSSearchableItemAttributeSet {
        let set = defaultAttributeSet
        set.contentDescription = [subtitle, details].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        set.keywords = labels + [project, list]
        return set
    }
}

// MARK: - priority

/// MatDo's priorities: 1 (highest) … 4 (none).
enum TaskPriority: String, AppEnum, CaseIterable {
    case p1, p2, p3, p4

    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Priority")
    static var caseDisplayRepresentations: [TaskPriority: DisplayRepresentation] = [
        .p1: DisplayRepresentation(title: "Priority 1", image: .init(systemName: "flag.fill")),
        .p2: DisplayRepresentation(title: "Priority 2", image: .init(systemName: "flag.fill")),
        .p3: DisplayRepresentation(title: "Priority 3", image: .init(systemName: "flag.fill")),
        .p4: DisplayRepresentation(title: "Priority 4 (none)", image: .init(systemName: "flag")),
    ]

    init(_ number: Int) {
        switch number {
        case 1: self = .p1
        case 2: self = .p2
        case 3: self = .p3
        default: self = .p4
        }
    }

    var number: Int {
        switch self {
        case .p1: return 1
        case .p2: return 2
        case .p3: return 3
        case .p4: return 4
        }
    }
}

// MARK: - project

/// A project of a list (the inbox first; a project of a team says so).
struct ProjectEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Project")
    static var defaultQuery = ProjectQuery()

    /// `<list>|<project>`
    var id: String
    var name: String
    var listName: String
    var teamName: String?
    var isInbox: Bool

    var listID: String { EntityID.split(id).first ?? "" }
    var projectID: String { EntityID.split(id).last ?? "" }

    var displayRepresentation: DisplayRepresentation {
        let subtitle = teamName.map { String(localized: "Team \($0) · \(listName)") } ?? listName
        return DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)",
                                     image: .init(systemName: isInbox ? "tray" : teamName != nil ? "person.2" : "number"))
    }

    @MainActor
    init(_ project: DoProject, in store: ListStore) {
        id = EntityID.make(store.connection.id, project.id)
        name = store.projectName(project.id)
        listName = store.connection.name
        teamName = project.teamId != nil ? (project.teamName ?? "") : nil
        isInbox = project.isInbox
    }
}

struct ProjectQuery: EntityStringQuery {
    @IntentParameterDependency<AddTaskIntent>(\.$list)
    var addTask

    @IntentParameterDependency<GetTasksIntent>(\.$list)
    var getTasks

    /// The list chosen in the intent that asks (nil: every list).
    private var listID: String? {
        addTask?.list.id ?? getTasks?.list.id
    }

    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        await Self.projects(identifiers)
    }

    func entities(matching string: String) async throws -> [ProjectEntity] {
        await Self.all(list: listID).filter { $0.name.range(of: string, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        await Self.all(list: listID)
    }

    @MainActor
    static func projects(_ identifiers: [String]) -> [ProjectEntity] {
        let lists = IntentLists.live
        return identifiers.compactMap { identifier in
            let parts = EntityID.split(identifier)
            guard parts.count == 2, let store = lists.store(parts[0]), let project = store.data.projects[store.currentID(parts[1])] else { return nil }
            return ProjectEntity(project, in: store)
        }
    }

    /// The projects of a list (or of every list) as the app orders them: the inbox, my projects, the projects of each team.
    @MainActor
    static func all(list: String?) -> [ProjectEntity] {
        IntentLists.live.stores(list).flatMap { store in
            let projects = store.index.projects
            let personal = ProjectTree.ordered(projects.filter { $0.teamId == nil })
            let teams = store.teamsOfProjects.flatMap { team in ProjectTree.ordered(projects.filter { $0.teamId == team.id }) }
            return (personal + teams).map { ProjectEntity($0, in: store) }
        }
    }
}

@available(iOS 18.0, *)
extension ProjectEntity: IndexedEntity {}

// MARK: - section

/// A section of a project (`<list>|<project>|<section>`).
struct SectionEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Section")
    static var defaultQuery = SectionQuery()

    var id: String
    var name: String
    var projectName: String

    var listID: String { EntityID.split(id, 3)[0] }
    var projectID: String { EntityID.split(id, 3).dropFirst().first ?? "" }
    var sectionID: String { EntityID.split(id, 3).last ?? "" }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(projectName)")
    }
}

struct SectionQuery: EntityQuery {
    @IntentParameterDependency<AddTaskIntent>(\.$project)
    var addTaskProject

    @IntentParameterDependency<AddTaskIntent>(\.$list)
    var addTaskList

    func entities(for identifiers: [String]) async throws -> [SectionEntity] {
        let wanted = Set(identifiers)
        return await Self.all(list: nil, project: nil).filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [SectionEntity] {
        let project = addTaskProject?.project
        return await Self.all(list: project?.listID ?? addTaskList?.list.id, project: project?.projectID)
    }

    /// The sections of a project – or of every project of a list (or of every list).
    @MainActor
    static func all(list: String?, project: String?) -> [SectionEntity] {
        let lists = IntentLists.live
        let stores = list == nil && project != nil ? [lists.store(nil)].compactMap { $0 } : lists.stores(list)
        return stores.flatMap { store in
            store.index.projects.filter { project == nil || $0.id == project }.flatMap { p in
                p.sections.map { SectionEntity(id: EntityID.make(store.connection.id, p.id, $0.id), name: $0.name, projectName: store.projectName(p.id)) }
            }
        }
    }
}

// MARK: - label

/// A label of a list (`<list>|<label>`) – or a new one the shortcut makes (`<list>|+<name>`).
struct LabelEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Label")
    static var defaultQuery = LabelQuery()

    var id: String
    var name: String
    var listName: String

    var listID: String { EntityID.split(id).first ?? "" }
    var labelID: String? {
        let last = EntityID.split(id).last ?? ""
        return last.hasPrefix("+") ? nil : last
    }

    var isNew: Bool { labelID == nil }

    var displayRepresentation: DisplayRepresentation {
        if isNew {
            return DisplayRepresentation(title: "\(name)", subtitle: "New label in \(listName)", image: .init(systemName: "plus"))
        }

        return DisplayRepresentation(title: "\(name)", subtitle: "\(listName)", image: .init(systemName: "tag"))
    }

    /// MatDo's names of labels have no spaces (MatDo makes them `-`) and no "@".
    static func cleanName(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix("@") { name.removeFirst() }
        return name.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }
}

struct LabelQuery: EntityStringQuery {
    @IntentParameterDependency<AddTaskIntent>(\.$list)
    var addTask

    /// Asked by "Add a task" (a dependency is there only when its parameter has a value).
    @IntentParameterDependency<AddTaskIntent>(\.$text)
    var addingText

    @IntentParameterDependency<GetTasksIntent>(\.$list)
    var getTasks

    func entities(for identifiers: [String]) async throws -> [LabelEntity] {
        await Self.labels(identifiers)
    }

    /// The labels with that text – adding a task also offers a new label of that name (a list on this iPhone and a MatDo can make one).
    func entities(matching string: String) async throws -> [LabelEntity] {
        let adding = addTask != nil || addingText != nil
        let list = addTask?.list.id ?? getTasks?.list.id
        return await Self.matching(string, list: list, offerNew: adding)
    }

    func suggestedEntities() async throws -> [LabelEntity] {
        await Self.all(list: addTask?.list.id ?? getTasks?.list.id)
    }

    @MainActor
    static func labels(_ identifiers: [String]) -> [LabelEntity] {
        let lists = IntentLists.live
        return identifiers.compactMap { identifier in
            let parts = EntityID.split(identifier)
            guard parts.count == 2, let store = lists.store(parts[0]) else { return nil }
            if parts[1].hasPrefix("+") {
                return LabelEntity(id: identifier, name: String(parts[1].dropFirst()), listName: store.connection.name)
            }

            guard let label = store.data.labels[store.currentID(parts[1])] else { return nil }
            return LabelEntity(id: EntityID.make(store.connection.id, label.id), name: label.name, listName: store.connection.name)
        }
    }

    @MainActor
    static func all(list: String?) -> [LabelEntity] {
        IntentLists.live.stores(list).flatMap { store in
            store.index.labels.map { LabelEntity(id: EntityID.make(store.connection.id, $0.id), name: $0.name, listName: store.connection.name) }
        }
    }

    @MainActor
    static func matching(_ text: String, list: String?, offerNew: Bool) -> [LabelEntity] {
        let found = all(list: list).filter { $0.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let name = LabelEntity.cleanName(text)
        guard offerNew, !name.isEmpty, let store = IntentLists.live.store(list),
              store.data.label(named: name) == nil else {
            return found
        }

        return found + [LabelEntity(id: EntityID.make(store.connection.id, "+" + name), name: name, listName: store.connection.name)]
    }
}

// MARK: - a person of a team

/// A member of the team of a project of a MatDo (the assignee): `<list>|<project>|<user>`. MatDo is asked for them.
struct MemberEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Team member")
    static var defaultQuery = MemberQuery()

    var id: String
    var name: String

    var listID: String { EntityID.split(id, 3)[0] }
    var projectID: String { EntityID.split(id, 3).dropFirst().first ?? "" }
    var userID: String { EntityID.split(id, 3).last ?? "" }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "person"))
    }
}

struct MemberQuery: EntityQuery {
    @IntentParameterDependency<AddTaskIntent>(\.$project)
    var addTask

    func entities(for identifiers: [String]) async throws -> [MemberEntity] {
        var out: [MemberEntity] = []
        for identifier in identifiers {
            let parts = EntityID.split(identifier, 3)
            guard parts.count == 3 else { continue }
            let members = await Self.members(list: parts[0], project: parts[1])
            if let member = members.first(where: { $0.id == identifier }) {
                out.append(member)
            } else if let name = await Self.knownName(list: parts[0], user: parts[2]) {
                // offline: the name a task of the list has for that person
                out.append(MemberEntity(id: identifier, name: name))
            }
        }

        return out
    }

    func suggestedEntities() async throws -> [MemberEntity] {
        guard let project = addTask?.project else { return [] }
        return await Self.members(list: project.listID, project: project.projectID)
    }

    /// The members of the team of a project (MatDo only, online); none for a project of one's own or a list on this iPhone.
    @MainActor
    static func members(list: String, project: String) async -> [MemberEntity] {
        guard let store = IntentLists.live.store(list), store.isMatDo, store.data.projects[project]?.teamId != nil else { return [] }
        return await store.members(of: project).map { MemberEntity(id: EntityID.make(list, project, $0.id), name: $0.name) }
    }

    @MainActor
    static func knownName(list: String, user: String) -> String? {
        IntentLists.live.store(list)?.data.tasks.values.first { $0.assigneeId == user }?.assigneeName
    }
}

// MARK: - what to show

/// What "Get tasks" gives.
enum TaskScope: String, AppEnum, CaseIterable {
    case today, upcoming, inbox, project, label, assignedToMe, all

    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "View")
    static var caseDisplayRepresentations: [TaskScope: DisplayRepresentation] = [
        .today: DisplayRepresentation(title: "Today", subtitle: "Overdue and due today", image: .init(systemName: "star")),
        .upcoming: DisplayRepresentation(title: "Upcoming", subtitle: "The next 7 days", image: .init(systemName: "calendar")),
        .inbox: DisplayRepresentation(title: "Inbox", image: .init(systemName: "tray")),
        .project: DisplayRepresentation(title: "Project", image: .init(systemName: "number")),
        .label: DisplayRepresentation(title: "Label", image: .init(systemName: "tag")),
        .assignedToMe: DisplayRepresentation(title: "Assigned to me", image: .init(systemName: "person.crop.circle.badge.checkmark")),
        .all: DisplayRepresentation(title: "All open tasks", image: .init(systemName: "list.bullet")),
    ]
}

/// Where "Reschedule a task" moves it.
enum RescheduleTarget: String, AppEnum, CaseIterable {
    case today, tomorrow, nextWeek, date, noDate

    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Day")
    static var caseDisplayRepresentations: [RescheduleTarget: DisplayRepresentation] = [
        .today: DisplayRepresentation(title: "Today", image: .init(systemName: "star")),
        .tomorrow: DisplayRepresentation(title: "Tomorrow", image: .init(systemName: "sun.max")),
        .nextWeek: DisplayRepresentation(title: "Next week", image: .init(systemName: "arrow.right.circle")),
        .date: DisplayRepresentation(title: "A date", image: .init(systemName: "calendar")),
        .noDate: DisplayRepresentation(title: "No date", image: .init(systemName: "calendar.badge.minus")),
    ]
}

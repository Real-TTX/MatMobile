import AppIntents
import Foundation
import MatKit

// MARK: - add

/// Siri and Shortcuts: a task from a sentence, read as the quick add reads it (a MatDo list: by MatDo) – what is chosen in the shortcut wins over the
/// text, as the choices of MatDo's dialog win over its defaults. Answers the task made.
struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Add a task"
    static var description = IntentDescription("Adds a task to a list of MatDo, read as the quick add reads it: dates, times, repetitions, #project, @label, p1–p4. What you choose here wins over the text.")

    @Parameter(title: "Task", requestValueDialog: "What should MatDo add?")
    var text: String

    /// The list (nil: the project's, else the one the app shows).
    @Parameter(title: "List")
    var list: ListEntity?

    /// nil: what the text says, else the inbox.
    @Parameter(title: "Project")
    var project: ProjectEntity?

    @Parameter(title: "Section")
    var section: SectionEntity?

    @Parameter(title: "Labels")
    var labels: [LabelEntity]?

    @Parameter(title: "Priority")
    var priority: TaskPriority?

    /// A day, with its time if it has one (midnight: the day only).
    @Parameter(title: "Due", kind: .dateTime)
    var due: Date?

    @Parameter(title: "Repetition", description: "In words, as in the quick add: “every Monday”, “jeden 1.”")
    var repetition: String?

    @Parameter(title: "Deadline", kind: .date)
    var deadline: Date?

    @Parameter(title: "Description")
    var details: String?

    /// A member of the team of a project of a MatDo.
    @Parameter(title: "Assign to")
    var assignee: MemberEntity?

    static var parameterSummary: some ParameterSummary {
        When(\.$list, .hasAnyValue) {
            Summary("Add \(\.$text) to \(\.$project) in list \(\.$list)") {
                \.$section
                \.$labels
                \.$priority
                \.$due
                \.$repetition
                \.$deadline
                \.$details
                \.$assignee
            }
        } otherwise: {
            Summary("Add \(\.$text) to \(\.$project)") {
                \.$list
                \.$section
                \.$labels
                \.$priority
                \.$due
                \.$repetition
                \.$deadline
                \.$details
                \.$assignee
            }
        }
    }

    init() {}

    init(text: String, list: ListEntity? = nil) {
        self.text = text
        self.list = list
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> & ProvidesDialog {
        let task = try await run()
        return .result(value: task, dialog: "Added “\(task.title)” to \(task.project) in \(task.list).")
    }

    /// Makes the task: the quick add with the project, section and labels chosen as its defaults, then what else was chosen over what the text said.
    @MainActor
    func run() async throws -> TaskEntity {
        let lists = IntentLists.live
        guard !lists.stores.isEmpty else { throw ShortcutError.noList }
        guard let store = lists.store(list?.id ?? project?.listID ?? section?.listID) else { throw ShortcutError.listGone }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ShortcutError.empty }

        var projectID: String?
        if let project {
            let id = store.currentID(project.projectID)
            guard project.listID == store.connection.id, store.data.projects[id] != nil else { throw ShortcutError.projectElsewhere(project.listName) }
            projectID = id
        }

        var sectionID: String?
        if let section {
            let owner = store.currentID(section.projectID)
            guard section.listID == store.connection.id, projectID == nil || projectID == owner,
                  store.data.projects[owner]?.sections.contains(where: { $0.id == section.sectionID }) == true else {
                throw ShortcutError.sectionElsewhere
            }

            projectID = owner
            sectionID = section.sectionID
        }

        // what can be refused is checked before the task is made
        let rule = try repetitionRule(in: store)
        if let assignee {
            let named = store.localParse(trimmed).project.flatMap { store.data.project(named: $0)?.id }
            let target = projectID ?? named ?? store.data.inbox?.id
            guard store.isMatDo, assignee.listID == store.connection.id, target.flatMap({ store.data.projects[$0]?.teamId }) != nil else {
                throw ShortcutError.notATeamProject
            }
        }

        let labelIDs = Self.labelIDs(labels ?? [], in: store)
        guard let id = store.quickAdd(trimmed, defaults: QuickDefaults(projectId: projectID, sectionId: sectionID, labelIds: labelIDs)),
              let task = store.data.tasks[id] else {
            throw ShortcutError.empty
        }

        let changes = overrides(task, projectID: projectID, sectionID: sectionID, rule: rule, in: store)
        if !changes.isEmpty {
            store.update(id, changes)
        }

        await IntentLists.settle(store)
        guard let made = store.data.tasks[store.currentID(id)] else { throw ShortcutError.taskGone }
        return TaskEntity(made, in: store)
    }

    /// The labels chosen, as ids of this list: one of another list by its name, a new one made (a list on this iPhone and a MatDo can).
    @MainActor
    static func labelIDs(_ labels: [LabelEntity], in store: ListStore) -> [String] {
        var ids: [String] = []
        for label in labels {
            let id: String
            if label.listID == store.connection.id, let existing = label.labelID.map(store.currentID), store.data.labels[existing] != nil {
                id = existing
            } else if let named = store.data.label(named: LabelEntity.cleanName(label.name)) {
                id = named.id
            } else {
                let name = LabelEntity.cleanName(label.name)
                guard !name.isEmpty else { continue }
                id = store.addLabel(name: name, color: "#808080")
            }

            if !ids.contains(id) {
                ids.append(id)
            }
        }

        return ids
    }

    /// The repetition in words read by the parser of the list (its rule, its first day and time); nil without one.
    @MainActor
    func repetitionRule(in store: ListStore) throws -> ParseResult? {
        let words = repetition?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !words.isEmpty else { return nil }
        let read = store.localParse(words)
        guard read.recurrence != nil else { throw ShortcutError.unreadableRepetition(words) }
        return read
    }

    /// The fields chosen in the shortcut that differ from what the quick add made of the text.
    @MainActor
    func overrides(_ task: DoTask, projectID: String?, sectionID: String?, rule read: ParseResult?, in store: ListStore) -> [String: JSONValue] {
        var changes: [String: JSONValue] = [:]
        if let projectID, task.projectId != projectID {
            changes["projectId"] = .string(projectID)
            changes["sectionId"] = .optional(sectionID)
        } else if let sectionID, task.sectionId != sectionID {
            changes["sectionId"] = .string(sectionID)
        }

        if let priority, task.priority != priority.number {
            changes["priority"] = .int(Int64(priority.number))
        }

        if due != nil || read != nil {
            var value = DueValue(task)
            if let read {
                value.rule = read.recurrence
                if due == nil {
                    value.date = read.dueDate
                    value.time = read.dueTime ?? value.time
                }
            }

            if let due {
                value.date = LocalDate(due)
                if let time = Self.time(of: due) {
                    value.time = time
                }
            }

            let resolved = Schedule.resolve(value, was: DueValue(task), today: store.today())
            changes.merge(Schedule.changes(task, to: resolved)) { _, new in new }
        }

        if let deadline, task.deadlineDate != LocalDate(deadline) {
            changes["deadlineDate"] = .string(LocalDate(deadline).iso)
        }

        if let details = details?.trimmingCharacters(in: .whitespacesAndNewlines), !details.isEmpty, task.description != details {
            changes["description"] = .string(details)
        }

        if let assignee, task.assigneeId != assignee.userID {
            changes["assigneeId"] = .string(assignee.userID)
            changes["assigneeName"] = .string(assignee.name)
        }

        return changes
    }

    /// The time of a moment of Shortcuts; midnight means a day without a time.
    static func time(of date: Date) -> LocalTime? {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute, hour != 0 || minute != 0 else { return nil }
        return LocalTime(hour, minute)
    }
}

// MARK: - get

/// The open tasks of a view – for an automation, or for Siri: "Was steht heute in MatDo an?"
struct GetTasksIntent: AppIntent {
    static var title: LocalizedStringResource = "Get tasks"
    static var description = IntentDescription("The open tasks of a view – today, upcoming, the inbox, a project, a label, assigned to you – of one list or of all of them.")

    @Parameter(title: "View", default: .today)
    var scope: TaskScope

    /// nil: every list (a project or a label: its own).
    @Parameter(title: "List")
    var list: ListEntity?

    @Parameter(title: "Project")
    var project: ProjectEntity?

    @Parameter(title: "Label")
    var label: LabelEntity?

    @Parameter(title: "Priority")
    var priority: TaskPriority?

    @Parameter(title: "Only overdue", default: false)
    var overdueOnly: Bool

    static var parameterSummary: some ParameterSummary {
        Switch(\.$scope) {
            Case(.project) {
                Summary("Get the tasks of \(\.$project)") {
                    \.$scope
                    \.$priority
                    \.$overdueOnly
                }
            }
            Case(.label) {
                Summary("Get the tasks with \(\.$label)") {
                    \.$scope
                    \.$list
                    \.$priority
                    \.$overdueOnly
                }
            }
            DefaultCase {
                Summary("Get the tasks of \(\.$scope)") {
                    \.$list
                    \.$priority
                    \.$overdueOnly
                }
            }
        }
    }

    init() {}

    init(scope: TaskScope) {
        self.scope = scope
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[TaskEntity]> & ProvidesDialog {
        let tasks = try run()
        let empty = scope == .today ? String(localized: "Nothing due today.") : String(localized: "No tasks.")
        return .result(value: tasks, dialog: IntentDialog("\(TaskSpeech.say(tasks, empty: empty))"))
    }

    @MainActor
    func run() throws -> [TaskEntity] {
        let lists = IntentLists.live
        guard !lists.stores.isEmpty else { throw ShortcutError.noList }
        var listID = list?.id
        var filter: String?
        switch scope {
        case .project:
            guard let project else { throw $project.needsValueError("Which project?") }
            listID = project.listID
            filter = project.projectID
        case .label:
            guard let label, let id = label.labelID else { throw $label.needsValueError("Which label?") }
            listID = label.listID
            filter = id
        default:
            break
        }

        if let listID, lists.store(listID) == nil {
            throw ShortcutError.listGone
        }

        return lists.stores(listID)
            .flatMap { store in Self.select(store, scope: scope, filter: filter.map(store.currentID), priority: priority, overdueOnly: overdueOnly).map { (store, $0) } }
            .sorted { ListIndex.byDue($0.1, $1.1) }
            .map { TaskEntity($0.1, in: $0.0) }
    }

    /// The open tasks of a list in a view (as the tabs and the widgets choose them), the nearest first.
    @MainActor
    static func select(_ store: ListStore, scope: TaskScope, filter: String?, priority: TaskPriority?, overdueOnly: Bool) -> [DoTask] {
        let today = store.today()
        var tasks = store.index.open
        switch scope {
        case .today:
            tasks = tasks.filter { ($0.dueDate ?? .farFuture) <= today }
        case .upcoming:
            let end = today.adding(days: 6)
            tasks = tasks.filter { $0.dueDate.map { $0 >= today && $0 <= end } ?? false }
        case .inbox:
            let inbox = store.data.inbox?.id
            tasks = tasks.filter { $0.projectId == inbox }
        case .project:
            tasks = tasks.filter { $0.projectId == filter }
        case .label:
            tasks = filter.map { id in tasks.filter { $0.labels.contains(id) } } ?? []
        case .assignedToMe:
            guard let me = store.me?.id else { return [] }
            tasks = tasks.filter { $0.assigneeId == me }
        case .all:
            break
        }

        if let priority {
            tasks = tasks.filter { $0.priority == priority.number }
        }

        if overdueOnly {
            tasks = tasks.filter { ($0.dueDate ?? .farFuture) < today }
        }

        return tasks.sorted(by: ListIndex.byDue)
    }
}

// MARK: - search

/// The tasks whose title or description has the words.
struct SearchTasksIntent: AppIntent {
    static var title: LocalizedStringResource = "Search tasks"
    static var description = IntentDescription("Finds tasks of MatDo by the words of their title or description.")

    @Parameter(title: "Text", requestValueDialog: "What are you looking for?")
    var text: String

    @Parameter(title: "List")
    var list: ListEntity?

    @Parameter(title: "Include completed", default: false)
    var includeCompleted: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Search the tasks for \(\.$text)") {
            \.$list
            \.$includeCompleted
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[TaskEntity]> & ProvidesDialog {
        let tasks = TaskQuery.search(text, list: list?.id, completed: includeCompleted, limit: 100)
        return .result(value: tasks, dialog: IntentDialog("\(TaskSpeech.say(tasks, empty: String(localized: "No tasks.")))"))
    }
}

// MARK: - complete, reschedule

/// Checks a task off by its rules: a repeating one moves on to its next day.
struct MarkTaskDoneIntent: AppIntent {
    static var title: LocalizedStringResource = "Complete a task"
    static var description = IntentDescription("Checks a task off. A repeating task moves on to its next day.")

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var task: TaskEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Complete \(\.$task)")
    }

    init() {}

    init(task: TaskEntity) {
        self.task = task
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> & ProvidesDialog {
        let (done, next) = try await run()
        if let next {
            return .result(value: done, dialog: "“\(done.title)” is done – next on \(next).")
        }

        return .result(value: done, dialog: "Completed “\(done.title)”.")
    }

    /// The task after the check-off and, for a repeating one, its next day in words.
    @MainActor
    func run() async throws -> (TaskEntity, String?) {
        let (store, id) = try TaskLookup.find(task)
        guard let before = store.data.tasks[id] else { throw ShortcutError.taskGone }
        guard store.canEdit(id) else { throw ShortcutError.readOnly }
        if !before.isCompleted {
            store.complete(id)
            await IntentLists.settle(store)
        }

        guard let after = store.data.tasks[store.currentID(id)] else { throw ShortcutError.taskGone }
        let next = !after.isCompleted && before.isRepeating ? after.dueDate.map { DayText.short($0, today: store.today()) } : nil
        return (TaskEntity(after, in: store), next)
    }
}

/// Moves a task to today, tomorrow, next week, a date – or takes its date away. A repeating task keeps its rule (only this occurrence moves).
struct RescheduleTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Reschedule a task"
    static var description = IntentDescription("Moves a task to today, tomorrow, next week or a date, or removes its date. Its time and repetition stay.")

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var task: TaskEntity

    @Parameter(title: "To", requestValueDialog: "To which day?")
    var target: RescheduleTarget

    @Parameter(title: "Date", kind: .dateTime)
    var date: Date?

    static var parameterSummary: some ParameterSummary {
        When(\.$target, .equalTo, RescheduleTarget.date) {
            Summary("Move \(\.$task) to \(\.$date)") {
                \.$target
            }
        } otherwise: {
            Summary("Move \(\.$task) to \(\.$target)")
        }
    }

    init() {}

    init(task: TaskEntity, target: RescheduleTarget, date: Date? = nil) {
        self.task = task
        self.target = target
        self.date = date
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> & ProvidesDialog {
        let moved = try await run()
        if let due = moved.due {
            let day = DayText.short(LocalDate(due))
            return .result(value: moved, dialog: "“\(moved.title)” is due \(day) now.")
        }

        return .result(value: moved, dialog: "“\(moved.title)” has no date now.")
    }

    @MainActor
    func run() async throws -> TaskEntity {
        let (store, id) = try TaskLookup.find(task)
        guard let current = store.data.tasks[id] else { throw ShortcutError.taskGone }
        guard store.canEdit(id) else { throw ShortcutError.readOnly }
        let today = store.today()
        var value = DueValue(current)
        switch target {
        case .today: value.date = today
        case .tomorrow: value.date = today.adding(days: 1)
        case .nextWeek: value.date = today.adding(days: 8 - today.isoWeekday)
        case .date:
            guard let date else { throw $date.needsValueError("Which day?") }
            value.date = LocalDate(date)
            if let time = AddTaskIntent.time(of: date) {
                value.time = time
            }
        case .noDate:
            value = DueValue()
        }

        store.schedule(id, target == .noDate ? DueValue() : Schedule.resolve(value, was: DueValue(current), today: today))
        await IntentLists.settle(store)
        guard let after = store.data.tasks[store.currentID(id)] else { throw ShortcutError.taskGone }
        return TaskEntity(after, in: store)
    }
}

// MARK: - open

/// Opens a project (or the inbox) in the app.
struct OpenProjectIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open project"
    static var description = IntentDescription("Opens a project of MatDo.")

    @Parameter(title: "Project", requestValueDialog: "Which project?")
    var target: ProjectEntity

    init() {}

    init(project: ProjectEntity) {
        target = project
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let id = IntentLists.live.store(target.listID)?.currentID(target.projectID) ?? target.projectID
        AppModel.shared.route(target.isInbox ? .tab("inbox") : .project(id), list: target.listID)
        return .result()
    }
}

/// Opens a task in the app (Spotlight, a result of "Get tasks").
struct OpenTaskIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open task"
    static var description = IntentDescription("Opens a task of MatDo.")

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var target: TaskEntity

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let id = IntentLists.live.store(target.listID)?.currentID(target.taskID) ?? target.taskID
        AppModel.shared.route(.task(id), list: target.listID)
        return .result()
    }
}

// MARK: - helpers

enum TaskLookup {
    /// The store and the current id of a task entity.
    @MainActor
    static func find(_ task: TaskEntity) throws -> (ListStore, String) {
        guard let store = IntentLists.live.store(task.listID) else { throw ShortcutError.listGone }
        let id = store.currentID(task.taskID)
        guard store.data.tasks[id] != nil else { throw ShortcutError.taskGone }
        return (store, id)
    }
}

/// What Siri says of a list of tasks: "3 Aufgaben: A, B, C" (five at most, then "+ 2 weitere").
enum TaskSpeech {
    static func say(_ tasks: [TaskEntity], empty: String) -> String {
        guard !tasks.isEmpty else { return empty }
        let count = String(localized: "\(tasks.count) tasks")
        var names = tasks.prefix(5).map(\.title).joined(separator: ", ")
        if tasks.count > 5 {
            names += " " + String(localized: "+ \(tasks.count - 5) more")
        }

        return "\(count): \(names)"
    }
}

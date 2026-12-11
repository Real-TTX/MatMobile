import MatKit
import SwiftUI

/// A list of tasks with what every list has: the state of the sync above it, pull to refresh, the "+" with the defaults of the page, and the empty
/// state that offers the first task (MatDesign LIST-11).
struct TaskListPage<Content: View>: View {
    let store: ListStore
    let title: String
    let defaults: QuickDefaults
    let isEmpty: Bool
    var emptyTitle = String(localized: "Nothing to do")
    var emptyText = String(localized: "Add your first task – the quick add reads dates, #projects, @labels and p1–p4.")
    /// The view of the page (the button "Ansicht" beside the settings) and its default; nil = no such button.
    var view: Binding<ViewOptions>?
    var standardView = ViewOptions(sort: .manual)
    /// A project's layout in the same menu (nil on the other pages).
    var layout: Binding<ProjectLayout>?
    @ViewBuilder let content: () -> Content
    @Environment(\.quickAdd) private var quickAdd

    var body: some View {
        List {
            if store.state != .ok && store.state != .idle || store.isSyncing && store.lastSync == nil {
                Section {
                    if store.isSyncing && store.lastSync == nil {
                        HStack {
                            ProgressView()
                            Text("Loading the list …")
                                .foregroundStyle(.secondary)
                        }
                    }

                    SyncBanner(store: store)
                }
            }

            content()
        }
        .listStyle(.insetGrouped)
        .overlay {
            if isEmpty && !(store.isSyncing && store.lastSync == nil) {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "checkmark.circle")
                } description: {
                    Text(emptyText)
                } actions: {
                    Button {
                        quickAdd(defaults)
                    } label: {
                        Text("Add a task")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("addFirst")
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            AddButton(defaults: defaults)
        }
        .refreshable {
            await store.sync()
        }
        .navigationTitle(title)
        .toolbar {
            if let view {
                ToolbarItem(placement: .topBarTrailing) {
                    ViewMenu(options: view, standard: standardView, layout: layout)
                }
            }
        }
    }
}

/// A task and its open sub-tasks as rows (indented; folded ones hidden).
struct TaskTree: View {
    let store: ListStore
    let tasks: [DoTask]
    var showProject = false
    @Binding var folded: Set<String>

    var body: some View {
        ForEach(rows, id: \.task.id) { row in
            TaskRow(store: store, task: row.task, options: RowOptions(showProject: showProject, depth: row.depth, childCount: row.children,
                                                                      folded: folded.contains(row.task.id), onFold: {
                withAnimation {
                    if folded.contains(row.task.id) { folded.remove(row.task.id) } else { folded.insert(row.task.id) }
                }
            }))
        }
    }

    private var rows: [(task: DoTask, depth: Int, children: Int)] {
        var out: [(DoTask, Int, Int)] = []
        func walk(_ list: [DoTask], _ depth: Int) {
            for task in list {
                let children = store.index.children[task.id] ?? []
                out.append((task, depth, children.count))
                if !folded.contains(task.id) && depth < 8 {
                    walk(children, depth + 1)
                }
            }
        }

        walk(tasks, 0)
        return out
    }
}

// MARK: - Heute

struct TodayView: View {
    let store: ListStore
    /// The overdue tasks being rescheduled (the ids when "Reschedule" was tapped).
    @State private var rescheduling: [String]?
    @AppStorage("view.today") private var view = Self.standard
    static let standard = ViewOptions(sort: .due)

    var body: some View {
        let today = LocalDate.today()
        let due = store.index.open.filter { $0.dueDate.map { $0 <= today } ?? false }
        let overdue = view.sorted(due.filter { $0.dueDate! < today })
        let todays = view.sorted(due.filter { $0.dueDate! == today })
        TaskListPage(store: store, title: String(localized: "Today"), defaults: QuickDefaults(dueDate: today), isEmpty: due.isEmpty && !view.showCompleted,
                     emptyTitle: String(localized: "Nothing due today"), emptyText: String(localized: "Enjoy the day – or add what you want to do today."),
                     view: $view, standardView: Self.standard) {
            if !overdue.isEmpty {
                Section {
                    ForEach(overdue) { TaskRow(store: store, task: $0) }
                } header: {
                    HStack {
                        Text("Overdue")
                        Spacer()
                        Button("Reschedule") {
                            rescheduling = overdue.map(\.id)
                        }
                        .font(.footnote)
                        .textCase(nil)
                        .accessibilityIdentifier("rescheduleOverdue")
                    }
                }
            }

            if !todays.isEmpty {
                Section(DayText.heading(today)) {
                    ForEach(todays) { TaskRow(store: store, task: $0) }
                }
            }

            if view.showCompleted {
                CompletedSection(store: store, title: String(localized: "Completed today")) { _, completion in completion.isOn(today) }
            }
        }
        // the sheet of the swipe for every overdue task: each takes the day chosen and keeps its time and repetition
        .sheet(isPresented: Binding(get: { rescheduling != nil }, set: { if !$0 { rescheduling = nil } })) {
            let ids = rescheduling ?? []
            ScheduleSheet(title: String(localized: "Overdue tasks: \(ids.count)"), value: DueValue(date: today), many: true) { value in
                for id in ids {
                    if let task = store.data.tasks[id] {
                        store.schedule(id, Schedule.moved(task, to: value.date))
                    }
                }
            }
        }
    }
}

// MARK: - Demnächst

struct UpcomingView: View {
    let store: ListStore
    static let days = 14
    @AppStorage("view.upcoming") private var view = Self.standard
    static let standard = ViewOptions(sort: .due)

    var body: some View {
        let today = LocalDate.today()
        let end = today.adding(days: Self.days - 1)
        let tasks = view.sorted(store.index.open.filter { $0.dueDate.map { $0 <= end } ?? false })
        let overdue = tasks.filter { $0.dueDate! < today }
        TaskListPage(store: store, title: String(localized: "Upcoming"), defaults: QuickDefaults(dueDate: today.adding(days: 1)),
                     isEmpty: tasks.isEmpty && !view.showCompleted, emptyTitle: String(localized: "Nothing in the next two weeks"),
                     view: $view, standardView: Self.standard) {
            if !overdue.isEmpty {
                Section("Overdue") {
                    ForEach(overdue) { TaskRow(store: store, task: $0) }
                }
            }

            ForEach(0..<Self.days, id: \.self) { offset in
                let day = today.adding(days: offset)
                let list = tasks.filter { $0.dueDate == day }
                if !list.isEmpty {
                    Section {
                        ForEach(list) { TaskRow(store: store, task: $0) }
                        AddInSectionRow(defaults: QuickDefaults(dueDate: day))
                    } header: {
                        Text(offset == 0 ? String(localized: "Today") + " · " + DayText.heading(day)
                             : offset == 1 ? String(localized: "Tomorrow") + " · " + DayText.heading(day) : DayText.heading(day))
                    }
                }
            }

            if view.showCompleted {
                // the check-offs of what was due in these two weeks (or is checked off today)
                CompletedSection(store: store) { _, completion in
                    completion.isOn(today) || completion.dueDate.map { $0 >= today && $0 <= end } ?? false
                }
            }
        }
    }
}

// MARK: - Eingang, a project

struct InboxView: View {
    let store: ListStore

    var body: some View {
        if let inbox = store.data.inbox {
            ProjectTasksView(store: store, projectID: inbox.id)
        } else {
            TaskListPage(store: store, title: String(localized: "Inbox"), defaults: QuickDefaults(), isEmpty: true) {}
        }
    }
}

/// A project: its tasks without a section, then each section; sub-tasks under their task, foldable.
struct ProjectTasksView: View {
    let store: ListStore
    let projectID: String
    @State private var folded: Set<String> = []
    @State private var addingSection = false
    @State private var editing = false
    @State private var sectionName = ""
    @State private var renaming: DoSection?
    @State private var confirmDelete = false
    @State private var reordering = false
    @State private var orderingSections = false
    @State private var showTeam = false
    @AppStorage private var view: ViewOptions
    static let standard = ViewOptions(sort: .manual)
    @Environment(\.dismiss) private var dismiss

    init(store: ListStore, projectID: String) {
        self.store = store
        self.projectID = projectID
        _view = AppStorage(wrappedValue: Self.standard, "view.project.\(store.connection.id).\(projectID)")
    }

    var body: some View {
        let project = store.data.projects[projectID]
        let top = store.index.byProject[projectID] ?? []
        let sections = project?.sections ?? []
        let loose = top.filter { task in task.sectionId == nil || !sections.contains { $0.id == task.sectionId } }
        let title = project.map { $0.isInbox ? String(localized: "Inbox") : $0.name } ?? ""
        Group {
        switch reordering ? .list : project?.layout ?? .list {
        case .board:
            ProjectBoardView(store: store, projectID: projectID, options: view,
                             addSection: { sectionName = ""; addingSection = true },
                             renameSection: { renaming = $0; sectionName = $0.name })
                .layoutPage(store: store, title: title, defaults: QuickDefaults(projectId: projectID), view: $view, standard: Self.standard, layout: layoutBinding)
                // the title in the bar: the board scrolls sideways and in its columns, so a large title would never collapse – it stood above the
                // columns for good (and on the iPad its room stayed empty under the small one: user 11.12.2026 "zu viel Abstand oben drüber")
                .navigationBarTitleDisplayMode(.inline)
        case .calendar:
            ProjectCalendarView(store: store, projectID: projectID)
                .layoutPage(store: store, title: title, defaults: QuickDefaults(projectId: projectID), view: $view, standard: Self.standard, layout: layoutBinding)
        case .list:
        TaskListPage(store: store, title: title,
                     defaults: QuickDefaults(projectId: projectID), isEmpty: top.isEmpty && sections.isEmpty && !view.showCompleted,
                     view: reordering ? nil : $view, standardView: Self.standard, layout: reordering ? nil : layoutBinding) {
            if reordering {
                // the order of each part by dragging (MatDo's drag and drop; sub-tasks move with their task)
                if !loose.isEmpty {
                    Section {
                        ForEach(loose) { ReorderRow(task: $0) }
                            .onMove { move(loose, $0, $1) }
                    }
                }

                ForEach(sections) { section in
                    let list = top.filter { $0.sectionId == section.id }
                    Section(section.name) {
                        ForEach(list) { ReorderRow(task: $0) }
                            .onMove { move(list, $0, $1) }
                    }
                }
            } else {
            if !loose.isEmpty {
                Section {
                    TaskTree(store: store, tasks: view.sorted(loose), folded: $folded)
                }
            }

            ForEach(sections) { section in
                let list = top.filter { $0.sectionId == section.id }
                Section {
                    TaskTree(store: store, tasks: view.sorted(list), folded: $folded)
                    AddInSectionRow(defaults: QuickDefaults(projectId: projectID, sectionId: section.id))
                } header: {
                    HStack {
                        Text(section.name)
                        Text("\(list.count)")
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Menu {
                            Button { renaming = section; sectionName = section.name } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { store.deleteSection(projectID, sectionID: section.id) } label: { Label("Delete section", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 30, height: 24)
                        }
                        .accessibilityLabel(String(localized: "Section menu"))
                    }
                }
            }

            // as the filter "Erledigt" of the web's page of a project (Ansicht › Show completed)
            if view.showCompleted {
                CompletedSection(store: store) { task, _ in task.projectId == projectID }
            }
            }
        }
        }
        }
        .environment(\.editMode, .constant(reordering ? .active : .inactive))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if reordering {
                    Button("Done") { withAnimation { reordering = false } }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("reorderDone")
                } else {
                Menu {
                    Button { sectionName = ""; addingSection = true } label: { Label("Add section", systemImage: "rectangle.stack.badge.plus") }
                    if top.count > 1 && view.sort == .manual && (project?.layout ?? .list) == .list {
                        Button { withAnimation { reordering = true } } label: { Label("Reorder tasks", systemImage: "arrow.up.arrow.down") }
                            .accessibilityIdentifier("reorderTasks")
                    }

                    if sections.count > 1 {
                        Button { orderingSections = true } label: { Label("Reorder sections", systemImage: "list.number") }
                    }

                    if let project, !project.isInbox {
                        Button { editing = true } label: { Label("Edit project", systemImage: "pencil") }
                            .accessibilityIdentifier("editProject")
                        if store.managesTeams {
                            if project.teamId != nil {
                                // who is in it, inviting by address, roles, leaving – as the web's pages of a team
                                Button { showTeam = true } label: { Label("Team and members", systemImage: "person.2") }
                                    .accessibilityIdentifier("projectTeam")
                            } else {
                                Button { editing = true } label: { Label("Share with a team", systemImage: "person.badge.plus") }
                            }
                        }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete project", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("projectMenu")
                }
            }
        }
        .navigationDestination(isPresented: $showTeam) {
            if let id = project?.teamId {
                TeamView(store: store, team: MatDoTeam(id: id, name: project?.teamName ?? ""))
            }
        }
        .sheet(isPresented: $orderingSections) {
            SectionOrderSheet(store: store, projectID: projectID)
        }
        .alert(String(localized: "Add section"), isPresented: $addingSection) {
            TextField("Name", text: $sectionName)
            Button("Add") {
                let name = sectionName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { store.addSection(projectID, name: name) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(String(localized: "Rename section"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $sectionName)
            Button("Save") {
                if let section = renaming, !sectionName.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.renameSection(projectID, sectionID: section.id, name: sectionName)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(String(localized: "Delete the project with its tasks?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) {
                store.deleteProject(projectID)
                dismiss()
            }
        }
        .sheet(isPresented: $editing) {
            if let project {
                ProjectEditor(store: store, project: project)
            }
        }
    }
}

extension ProjectTasksView {
    /// The project's layout as the "Ansicht" menu changes it: the project's field `view` (FORMAT.md) – a `PATCH` of MatDo, a record of a local list –,
    /// so every device shows it; nil for a project of a newer client (shown, not changed).
    fileprivate var layoutBinding: Binding<ProjectLayout>? {
        guard let project = store.data.projects[projectID], !project.isReadOnly else {
            return nil
        }

        let store = store
        let id = projectID
        return Binding {
            store.data.projects[id]?.layout ?? .list
        } set: { layout in
            if layout != store.data.projects[id]?.layout {
                store.updateProject(id, ["view": .string(layout.rawValue)])
            }
        }
    }
}

/// A task while its list is put in order: the title and what it has below it.
private struct ReorderRow: View {
    let task: DoTask

    var body: some View {
        HStack(spacing: 12) {
            CheckCircle(priority: task.priority, done: false)
            Text(task.content)
                .lineLimit(2)
        }
        .accessibilityIdentifier("reorderRow")
    }
}

extension ProjectTasksView {
    /// The new order of one part of the project: MatDo `tasks/reorder`, a list on this iPhone its records.
    fileprivate func move(_ list: [DoTask], _ from: IndexSet, _ to: Int) {
        var ids = list.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        store.reorder(ids)
    }
}

/// The order of the sections of a project, by dragging.
struct SectionOrderSheet: View {
    let store: ListStore
    let projectID: String
    @Environment(\.dismiss) private var dismiss
    @State private var ids: [String] = []

    var body: some View {
        let sections = store.data.projects[projectID]?.sections ?? []
        NavigationStack {
            List {
                ForEach(ids, id: \.self) { id in
                    Label(sections.first { $0.id == id }?.name ?? "", systemImage: "rectangle.split.1x2")
                }
                .onMove { ids.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(String(localized: "Reorder sections"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.reorderSections(projectID, ids)
                        dismiss()
                    }
                }
            }
            .onAppear { ids = sections.map(\.id) }
        }
        .presentationDetents([.medium, .large])
    }
}

/// "Add a task" at the foot of a section.
struct AddInSectionRow: View {
    @Environment(\.quickAdd) private var quickAdd
    let defaults: QuickDefaults

    var body: some View {
        Button {
            quickAdd(defaults)
        } label: {
            Label("Add a task", systemImage: "plus")
                .font(.subheadline)
        }
    }
}

// MARK: - a label, the completed

struct LabelTasksView: View {
    let store: ListStore
    let labelID: String
    @AppStorage private var view: ViewOptions
    static let standard = ViewOptions(sort: .due)

    init(store: ListStore, labelID: String) {
        self.store = store
        self.labelID = labelID
        _view = AppStorage(wrappedValue: Self.standard, "view.label.\(store.connection.id).\(labelID)")
    }

    var body: some View {
        let label = store.index.labelsByID[labelID]
        let tasks = view.sorted(store.index.open.filter { $0.labels.contains(labelID) })
        TaskListPage(store: store, title: label.map { "@" + $0.name } ?? "", defaults: QuickDefaults(labelIds: [labelID]),
                     isEmpty: tasks.isEmpty && !view.showCompleted, view: $view, standardView: Self.standard) {
            Section {
                ForEach(tasks) { TaskRow(store: store, task: $0) }
            }

            if view.showCompleted {
                CompletedSection(store: store) { task, _ in task.labels.contains(labelID) }
            }
        }
    }
}

/// Erledigt: every check-off, newest first, day by day; the newest one of a task can be taken back.
struct CompletedView: View {
    let store: ListStore

    struct Entry: Identifiable {
        let completion: DoCompletion
        let task: DoTask
        var id: String { task.id + "/" + completion.id }
    }

    var body: some View {
        let entries = store.data.tasks.values.flatMap { task in task.completions.map { Entry(completion: $0, task: task) } }
            .sorted { ($0.completion.at ?? .distantPast) > ($1.completion.at ?? .distantPast) }
        let days = Dictionary(grouping: entries.prefix(500)) { LocalDate($0.completion.at ?? Date()) }
        List {
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(DayText.short(day) == DayText.heading(day) ? DayText.heading(day) : DayText.short(day) + " · " + DayText.heading(day)) {
                    ForEach(days[day]!.sorted { ($0.completion.at ?? .distantPast) > ($1.completion.at ?? .distantPast) }) { entry in
                        CompletedRow(store: store, entry: entry)
                    }
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("Nothing completed yet", systemImage: "checkmark.circle", description: Text("What you check off shows here."))
            }
        }
        .navigationTitle(String(localized: "Completed"))
        .refreshable { await store.sync() }
    }
}

struct CompletedRow: View {
    @Environment(\.openTask) private var openTask
    let store: ListStore
    let entry: CompletedView.Entry
    /// The day too (a list not grouped by day: Ansicht › Show completed).
    var showDay = false

    var body: some View {
        let canUndo = entry.task.completions.first?.id == entry.completion.id
            && (entry.task.isCompleted ? entry.completion.nextDue == nil : entry.completion.nextDue != nil && entry.task.dueDate == entry.completion.nextDue)
        HStack(spacing: 12) {
            CheckCircle(priority: entry.task.priority, done: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.task.content)
                HStack(spacing: 6) {
                    if let at = entry.completion.at {
                        Text((showDay ? DayText.short(LocalDate(at)) + " " : "") + at.formatted(date: .omitted, time: .shortened))
                    }

                    if let next = entry.completion.nextDue {
                        Label(DayText.short(next), systemImage: "repeat")
                            .labelStyle(.compactMeta)
                    }

                    if let by = entry.completion.by, store.connection.kind == .matdo {
                        Text(by)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { openTask(entry.task.id) }
        .swipeActions(edge: .leading) {
            if canUndo {
                Button {
                    store.reopen(entry.task.id)
                } label: {
                    Label("Reopen", systemImage: "arrow.uturn.backward")
                }
                .tint(.blue)
            }
        }
    }
}

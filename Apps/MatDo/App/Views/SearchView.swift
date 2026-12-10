import MatKit
import SwiftUI

/// A filter of the open tasks, as MatDo's filter page: text, priority, when it is due, a label, a project.
struct TaskFilter: Identifiable, Hashable {
    enum Due: String, CaseIterable, Identifiable {
        case any, overdue, today, week, none, deadline

        var id: String { rawValue }

        var title: String {
            switch self {
            case .any: return String(localized: "Any date")
            case .overdue: return String(localized: "Overdue")
            case .today: return String(localized: "Today")
            case .week: return String(localized: "Next 7 days")
            case .none: return String(localized: "No date")
            case .deadline: return String(localized: "With a deadline")
            }
        }
    }

    var id: String
    var title: String
    var icon: String
    var text = ""
    var priority: Int?
    var due = Due.any
    var labelID: String?
    var projectID: String?

    static let presets: [TaskFilter] = [
        TaskFilter(id: "p1", title: String(localized: "Priority 1"), icon: "flag.fill", priority: 1),
        TaskFilter(id: "overdue", title: String(localized: "Overdue"), icon: "exclamationmark.circle", due: .overdue),
        TaskFilter(id: "week", title: String(localized: "Next 7 days"), icon: "calendar.badge.clock", due: .week),
        TaskFilter(id: "nodate", title: String(localized: "No date"), icon: "calendar.badge.minus", due: .none),
        TaskFilter(id: "deadline", title: String(localized: "With a deadline"), icon: "flag.checkered", due: .deadline),
    ]

    @MainActor
    func matches(_ task: DoTask, store: ListStore, today: LocalDate) -> Bool {
        if let priority, task.priority != priority { return false }
        if let labelID, !task.labels.contains(labelID) { return false }
        if let projectID, task.projectId != projectID { return false }
        switch due {
        case .any: break
        case .overdue: guard let date = task.dueDate, date < today else { return false }
        case .today: guard let date = task.dueDate, date <= today else { return false }
        case .week: guard let date = task.dueDate, date <= today.adding(days: 6) else { return false }
        case .none: guard task.dueDate == nil else { return false }
        case .deadline: guard task.deadlineDate != nil else { return false }
        }

        let query = text.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            let labels = task.labels.compactMap { store.index.labelsByID[$0]?.name }.joined(separator: " ")
            let haystack = [task.content, task.description ?? "", labels, task.comments.map(\.text).joined(separator: " ")].joined(separator: " ")
            return haystack.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }

        return true
    }
}

/// Suche: a text and the filters of MatDo's filter page; with nothing set, the presets.
struct SearchView: View {
    let store: ListStore
    @State private var filter = TaskFilter(id: "search", title: "", icon: "magnifyingglass")
    @State private var showCompleted = false

    var body: some View {
        let today = LocalDate.today()
        let active = !filter.text.isEmpty || filter.priority != nil || filter.due != .any || filter.labelID != nil || filter.projectID != nil
        let pool = showCompleted ? Array(store.data.tasks.values) : store.index.open
        let results = active ? pool.filter { filter.matches($0, store: store, today: today) }.sorted(by: ListIndex.byDue) : []
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Picker("Priority", selection: $filter.priority) {
                                Text("Any priority").tag(Int?.none)
                                ForEach(1...4, id: \.self) { Text(String(localized: "Priority \($0)")).tag(Int?.some($0)) }
                            }
                        } label: {
                            Chip(text: filter.priority.map { String(localized: "Priority \($0)") } ?? String(localized: "Priority"), on: filter.priority != nil, icon: "flag")
                        }

                        Menu {
                            Picker("Date", selection: $filter.due) {
                                ForEach(TaskFilter.Due.allCases) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Chip(text: filter.due == .any ? String(localized: "Date") : filter.due.title, on: filter.due != .any, icon: "calendar")
                        }

                        Menu {
                            Picker("Label", selection: $filter.labelID) {
                                Text("Any label").tag(String?.none)
                                ForEach(store.index.labels) { Text("@" + $0.name).tag(String?.some($0.id)) }
                            }
                        } label: {
                            Chip(text: filter.labelID.flatMap { store.index.labelsByID[$0].map { "@" + $0.name } } ?? String(localized: "Label"),
                                 on: filter.labelID != nil, icon: "tag")
                        }

                        Menu {
                            Picker("Project", selection: $filter.projectID) {
                                Text("Any project").tag(String?.none)
                                ForEach(store.index.projects) { Text($0.isInbox ? String(localized: "Inbox") : $0.name).tag(String?.some($0.id)) }
                            }
                        } label: {
                            Chip(text: filter.projectID.flatMap { id in store.index.projectsByID[id].map { $0.isInbox ? String(localized: "Inbox") : $0.name } }
                                    ?? String(localized: "Project"), on: filter.projectID != nil, icon: "folder")
                        }

                        Toggle(isOn: $showCompleted) {
                            Text("Completed")
                        }
                        .toggleStyle(.button)
                        .buttonBorderShape(.capsule)
                        .font(.subheadline)
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }

            if active {
                Section {
                    ForEach(results) { TaskRow(store: store, task: $0) }
                } header: {
                    Text("\(results.count) tasks")
                }
            } else {
                Section("Filters") {
                    ForEach(TaskFilter.presets) { preset in
                        NavigationLink {
                            FilterResultView(store: store, filter: preset)
                        } label: {
                            Label(preset.title, systemImage: preset.icon)
                        }
                    }

                    NavigationLink {
                        CompletedView(store: store)
                    } label: {
                        Label("Completed", systemImage: "checkmark.circle")
                    }
                }
            }
        }
        .searchable(text: $filter.text, prompt: Text("Tasks, labels, comments"))
        .navigationTitle(String(localized: "Search"))
        .overlay {
            if active && results.isEmpty {
                ContentUnavailableView.search
            }
        }
    }
}

struct Chip: View {
    let text: String
    let on: Bool
    let icon: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2)
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(on ? AnyShapeStyle(MatTheme.doRed.opacity(0.15)) : AnyShapeStyle(.quaternary)))
        .foregroundStyle(on ? MatTheme.doRedText : .primary)
    }
}

/// The tasks of a preset filter.
struct FilterResultView: View {
    let store: ListStore
    let filter: TaskFilter

    var body: some View {
        let today = LocalDate.today()
        let tasks = store.index.open.filter { filter.matches($0, store: store, today: today) }.sorted(by: ListIndex.byDue)
        TaskListPage(store: store, title: filter.title, defaults: QuickDefaults(), isEmpty: tasks.isEmpty, emptyTitle: String(localized: "No tasks")) {
            Section {
                ForEach(tasks) { TaskRow(store: store, task: $0) }
            }
        }
    }
}

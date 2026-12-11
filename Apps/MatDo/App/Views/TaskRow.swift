import MatKit
import SwiftUI

/// The colours of the priorities, as MatDo (p1 danger, p2 warning, p3 info, p4 the muted text).
enum PriorityColor {
    static func of(_ priority: Int) -> Color {
        switch priority {
        case 1: return Color(light: 0xD1242F, dark: 0xFF6B6B)
        case 2: return Color(light: 0xC26A00, dark: 0xFFB347)
        case 3: return Color(light: 0x1F6FEB, dark: 0x6CB6FF)
        default: return .secondary
        }
    }
}

extension Color {
    /// `#4073ff` (a colour of MatDo's palette).
    init(hexText: String) {
        let digits = hexText.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        self.init(hex: UInt32(digits, radix: 16) ?? 0x808080)
    }
}

/// The round check in the colour of the priority; the tick shows when it is done.
struct CheckCircle: View {
    let priority: Int
    let done: Bool

    var body: some View {
        let color = PriorityColor.of(priority)
        ZStack {
            Circle()
                .fill(done ? color : color.opacity(0.12))
            Circle()
                .strokeBorder(color, lineWidth: 1.5)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle().inset(by: -10))
    }
}

/// What a row shows besides the title.
struct RowOptions {
    var showProject = true
    var depth = 0
    var childCount = 0
    var folded = false
    var onFold: (() -> Void)?
}

/// A task in a list: the check (complete; a repeating task moves on), the title, its date, repetition, deadline, labels, project; swipes and the long
/// press as in MatDo's phone app and Todoist (right = complete, left = schedule / delete – both asked by the page, `TaskActions`; the menu: edit,
/// schedule, priority, project, delete).
struct TaskRow: View {
    @Environment(\.openTask) private var openTask
    @Environment(\.taskActions) private var actions
    /// A wide screen: the row is dragged onto a project, a label or Heute of the sidebar.
    @WideLayout private var wide
    let store: ListStore
    let task: DoTask
    var options = RowOptions()
    @State private var checking = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if options.depth > 0 {
                Color.clear.frame(width: CGFloat(options.depth) * 18, height: 1)
            }

            Button {
                toggle()
            } label: {
                CheckCircle(priority: task.priority, done: task.isCompleted || checking)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .accessibilityLabel(task.isCompleted ? String(localized: "Reopen") : String(localized: "Complete"))
            .accessibilityIdentifier("check")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.content)
                    .strikethrough(task.isCompleted)
                    .foregroundStyle(task.isCompleted ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let description = task.description, !description.isEmpty {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                TaskMeta(store: store, task: task, showProject: options.showProject, childCount: options.childCount)
            }

            if options.childCount > 0, let onFold = options.onFold {
                Button(action: onFold) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(options.folded ? 0 : 90))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(options.folded ? String(localized: "Show sub-tasks") : String(localized: "Hide sub-tasks"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            openTask(task.id)
        }
        .modifier(TaskDragSource(id: task.id, enabled: wide && !task.isCompleted && store.canEdit(task.id)))
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Complete")) { toggle() }
        .accessibilityAction(named: Text("Schedule")) { actions.schedule(task.id) }
        .accessibilityAction(named: Text("Delete")) { actions.delete(task.id) }
        .accessibilityIdentifier("task")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                toggle()
            } label: {
                Label(task.isCompleted ? String(localized: "Reopen") : String(localized: "Complete"), systemImage: task.isCompleted ? "arrow.uturn.backward" : "checkmark")
            }
            .tint(.green)
        }
        // no `role: .destructive`: the list would take the row away at once (it counts on the data to follow) – and the question before the delete,
        // asked by the page, would never come; the row stays until the delete is confirmed
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !task.isCompleted {
                Button {
                    actions.schedule(task.id)
                } label: {
                    Label("Schedule", systemImage: "calendar")
                }
                .tint(.orange)
            }

            Button {
                actions.delete(task.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
        }
        .contextMenu {
            TaskMenu(store: store, task: task)
        }
    }

    private func toggle() {
        if task.isCompleted {
            store.reopen(task.id)
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.15)) { checking = true }
        let id = task.id
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            store.complete(id)
            checking = false
        }
    }
}

/// The line under the title: date and time (red when overdue), repetition, deadline, sub-tasks, comments, labels, assignee, project.
struct TaskMeta: View {
    let store: ListStore
    let task: DoTask
    var showProject = true
    var childCount = 0

    var body: some View {
        let today = LocalDate.today()
        let parts = metaParts(today: today)
        if !parts.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { ForEach(parts.indices, id: \.self) { parts[$0] } }
                VStack(alignment: .leading, spacing: 2) { ForEach(parts.indices, id: \.self) { parts[$0] } }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func metaParts(today: LocalDate) -> [AnyView] {
        var parts: [AnyView] = []
        if let due = task.dueDate {
            let color: Color = task.isCompleted ? .secondary : due < today ? .red : due == today ? .green : .secondary
            var text = DayText.short(due, today: today)
            if let time = task.dueTime {
                text += " " + DayText.time(time)
            }

            parts.append(AnyView(HStack(spacing: 3) {
                Image(systemName: "calendar")
                Text(text)
                if task.isRepeating {
                    Image(systemName: "repeat")
                }
            }.foregroundStyle(color)))
        }

        if let deadline = task.deadlineDate {
            parts.append(AnyView(Label(DayText.short(deadline, today: today), systemImage: "flag")
                .labelStyle(.compactMeta)
                .foregroundStyle(deadline < today && !task.isCompleted ? Color.red : Color.secondary)))
        }

        if childCount > 0 {
            parts.append(AnyView(Label("\(childCount)", systemImage: "list.bullet.indent").labelStyle(.compactMeta)))
        }

        if !task.comments.isEmpty {
            parts.append(AnyView(Label("\(task.comments.count)", systemImage: "text.bubble").labelStyle(.compactMeta)))
        }

        for id in task.labels {
            if let label = store.index.labelsByID[id] {
                parts.append(AnyView(Text("@" + label.name).foregroundStyle(Color(hexText: label.color))))
            }
        }

        if let assignee = task.assigneeName {
            parts.append(AnyView(Label(assignee, systemImage: "person").labelStyle(.compactMeta)))
        }

        if showProject, let project = store.index.projectsByID[task.projectId ?? ""] {
            parts.append(AnyView(HStack(spacing: 4) {
                Circle().fill(Color(hexText: project.color)).frame(width: 7, height: 7)
                Text(project.isInbox ? String(localized: "Inbox") : project.name)
            }))
        }

        return parts
    }
}

struct CompactMetaLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == CompactMetaLabelStyle {
    static var compactMeta: CompactMetaLabelStyle { CompactMetaLabelStyle() }
}

/// The menu of a task (long press): edit, schedule (the schedule sheet), priority, project, delete.
struct TaskMenu: View {
    @Environment(\.openTask) private var openTask
    @Environment(\.taskActions) private var actions
    let store: ListStore
    let task: DoTask

    var body: some View {
        Button {
            openTask(task.id)
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        Button {
            actions.schedule(task.id)
        } label: {
            Label("Schedule", systemImage: "calendar")
        }

        Menu {
            ForEach(1...4, id: \.self) { p in
                Button {
                    store.update(task.id, ["priority": .int(Int64(p))])
                } label: {
                    Label(String(localized: "Priority \(p)"), systemImage: task.priority == p ? "checkmark" : "flag")
                }
            }
        } label: {
            Label("Priority", systemImage: "flag")
        }

        // "Projekt", as the field of MatDo's page of a task: the project and, where it has them, its sections (the one of the task is ticked)
        Menu {
            ForEach(store.index.projects) { project in
                let name = project.isInbox ? String(localized: "Inbox") : project.name
                let here = task.projectId == project.id
                if project.sections.isEmpty {
                    Button {
                        move(to: project.id, section: nil)
                    } label: {
                        Label(name, systemImage: here ? "checkmark" : project.isInbox ? "tray" : project.teamId != nil ? "person.2" : "number")
                    }
                } else {
                    Menu {
                        Button {
                            move(to: project.id, section: nil)
                        } label: {
                            Label("No section", systemImage: here && task.sectionId == nil ? "checkmark" : "tray")
                        }

                        ForEach(project.sections) { section in
                            Button {
                                move(to: project.id, section: section.id)
                            } label: {
                                Label(section.name, systemImage: here && task.sectionId == section.id ? "checkmark" : "rectangle.split.1x2")
                            }
                        }
                    } label: {
                        Label(name, systemImage: here ? "checkmark" : project.isInbox ? "tray" : project.teamId != nil ? "person.2" : "number")
                    }
                }
            }
        } label: {
            Label("Project", systemImage: "folder")
        }
        .accessibilityIdentifier("menuProject")

        Divider()
        Button(role: .destructive) {
            actions.delete(task.id)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

extension TaskMenu {
    /// Into a project (and a section of it): the sub-tasks go along, a parent stays behind.
    fileprivate func move(to project: String, section: String?) {
        guard task.projectId != project || task.sectionId != section else { return }
        store.update(task.id, ["projectId": .string(project), "sectionId": .optional(section), "parentId": .null])
    }
}

/// Opens the page of a task (set by the main view).
struct OpenTaskAction {
    var action: (String) -> Void = { _ in }

    func callAsFunction(_ id: String) {
        action(id)
    }
}

private struct OpenTaskKey: EnvironmentKey {
    static let defaultValue = OpenTaskAction()
}

/// Opens the quick add with the defaults of the page.
struct QuickAddAction {
    var action: (QuickDefaults) -> Void = { _ in }

    func callAsFunction(_ defaults: QuickDefaults) {
        action(defaults)
    }
}

private struct QuickAddKey: EnvironmentKey {
    static let defaultValue = QuickAddAction()
}

extension EnvironmentValues {
    var openTask: OpenTaskAction {
        get { self[OpenTaskKey.self] }
        set { self[OpenTaskKey.self] = newValue }
    }

    var quickAdd: QuickAddAction {
        get { self[QuickAddKey.self] }
        set { self[QuickAddKey.self] = newValue }
    }
}

/// A task dragged out of a list on a wide screen (its id: the sidebar takes it onto a project, a label or Heute). On a phone a row is not dragged –
/// a long press is its menu, the swipes stay as they are.
struct TaskDragSource: ViewModifier {
    let id: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(id)
        } else {
            content
        }
    }
}

/// What a task dropped on the sidebar gets: another project (without its section and parent; its sub-tasks go along), a label more, today as its day
/// (its time and repetition stay, `Schedule.moved`).
enum SidebarDrop {
    @MainActor
    static func take(_ ids: [String], onto page: DoPage, in store: ListStore) -> Bool {
        var done = false
        for id in ids {
            guard let task = store.data.tasks[id], store.canEdit(id), !task.isCompleted else { continue }
            switch page {
            case .project, .inbox:
                guard let target = Self.project(of: page, in: store), task.projectId != target else { continue }
                store.update(id, ["projectId": .string(target), "sectionId": .null, "parentId": .null])
            case .label(let label):
                guard !task.labels.contains(label) else { continue }
                store.update(id, ["labels": .array((task.labels + [label]).map { .string($0) })])
            case .today:
                let today = LocalDate.today()
                guard task.dueDate != today else { continue }
                store.schedule(id, Schedule.moved(task, to: today))
            default:
                continue
            }
            done = true
        }
        if done {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        return done
    }

    @MainActor
    private static func project(of page: DoPage, in store: ListStore) -> String? {
        switch page {
        case .project(let id): return id
        case .inbox: return store.data.inbox?.id
        default: return nil
        }
    }
}

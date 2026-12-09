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
/// press as in MatDo's phone app (right = complete, left = tomorrow / delete; the menu: date, priority, project, delete).
struct TaskRow: View {
    @Environment(\.openTask) private var openTask
    let store: ListStore
    let task: DoTask
    var options = RowOptions()
    @State private var checking = false
    @State private var confirmDelete = false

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
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Complete")) { toggle() }
        .accessibilityIdentifier("task")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                toggle()
            } label: {
                Label(task.isCompleted ? String(localized: "Reopen") : String(localized: "Complete"), systemImage: task.isCompleted ? "arrow.uturn.backward" : "checkmark")
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }

            if !task.isCompleted {
                Button {
                    store.setDue(task.id, LocalDate.today().adding(days: 1))
                } label: {
                    Label("Tomorrow", systemImage: "sun.max")
                }
                .tint(.orange)
            }
        }
        .contextMenu {
            TaskMenu(store: store, task: task, onDelete: { confirmDelete = true })
        }
        .confirmationDialog(String(localized: "Delete “\(task.content)”?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                store.delete(task.id)
            }
        } message: {
            if !store.data.descendants(of: task.id).isEmpty {
                Text("Its sub-tasks go with it.")
            }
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

/// The menu of a task (long press): date, priority, project, edit, delete.
struct TaskMenu: View {
    @Environment(\.openTask) private var openTask
    let store: ListStore
    let task: DoTask
    let onDelete: () -> Void

    var body: some View {
        let today = LocalDate.today()
        Button {
            openTask(task.id)
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        Menu {
            Button { store.setDue(task.id, today) } label: { Label("Today", systemImage: "star") }
            Button { store.setDue(task.id, today.adding(days: 1)) } label: { Label("Tomorrow", systemImage: "sun.max") }
            Button { store.setDue(task.id, QuickAddParser.nextWeekday(today, 6, strictlyAfter: false)) } label: { Label("This weekend", systemImage: "sofa") }
            Button { store.setDue(task.id, QuickAddParser.nextWeekday(today, 1, strictlyAfter: true)) } label: { Label("Next week", systemImage: "arrow.right.circle") }
            Button(role: .destructive) { store.setDue(task.id, nil) } label: { Label("No date", systemImage: "calendar.badge.minus") }
        } label: {
            Label("Date", systemImage: "calendar")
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

        Menu {
            ForEach(store.index.projects) { project in
                Button {
                    store.update(task.id, ["projectId": .string(project.id), "sectionId": .null, "parentId": .null])
                } label: {
                    Text(project.isInbox ? String(localized: "Inbox") : project.name)
                }
            }
        } label: {
            Label("Move to", systemImage: "folder")
        }

        Divider()
        Button(role: .destructive, action: onDelete) {
            Label("Delete", systemImage: "trash")
        }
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

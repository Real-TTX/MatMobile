import MatKit
import SwiftUI

/// "Planen": the date of a task – one sheet for the swipe, the long press and the page of a task, as MatDo's panel of a date (`_DuePop`, `pick.js`)
/// and Todoist's scheduler. The quick days with the day they mean (a tap takes it at once), "No date", the month to pick any day, the time and the
/// repetition (MatDo's presets and a rule of one's own) – those with "Done". A new day keeps the time; a repeating task moves only this occurrence
/// (`Schedule.resolve`). For several tasks at once (`many`: Heute › Überfällig › "Verschieben") only the day – each task keeps its own time and
/// repetition (`Schedule.moved`) – and no day is marked as the current one.
struct ScheduleSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The title of the task (the swipe and the menu; the page of a task shows its own) – or what the tasks are.
    let title: String?
    let original: DueValue
    let many: Bool
    let onDone: (DueValue) -> Void
    @State private var value: DueValue
    private let today = LocalDate.today()

    init(title: String? = nil, value: DueValue, many: Bool = false, onDone: @escaping (DueValue) -> Void) {
        self.title = title
        original = value
        self.many = many
        self.onDone = onDone
        _value = State(initialValue: value)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Schedule.quickDays(today: today), id: \.quick) { item in
                        quickRow(item.quick, item.date)
                    }

                    Button {
                        commit(DueValue())
                    } label: {
                        HStack {
                            Label("No date", systemImage: "calendar.badge.minus")
                                .foregroundStyle(.red)
                            Spacer()
                            if value.date == nil && !many {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("schedule.none")
                } header: {
                    if let title {
                        Text(title)
                            .lineLimit(2)
                            .textCase(nil)
                    }
                }

                Section {
                    DatePicker("Date", selection: Binding(get: { (value.date ?? today).date() }, set: { value.date = LocalDate($0) }),
                               displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .accessibilityIdentifier("scheduleCalendar")
                }

                if !many {
                    timeAndRepetition
                }
            }
            .navigationTitle(String(localized: "Schedule"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("scheduleCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { commit(value) }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("dueDone")
                }
            }
        }
    }

    /// The time and the repetition of one task.
    @ViewBuilder
    private var timeAndRepetition: some View {
        Section {
            Toggle(isOn: Binding(get: { value.time != nil }, set: { on in
                value.time = on ? (value.time ?? LocalTime(9, 0)) : nil
                if on && value.date == nil { value.date = today }
            })) {
                Label("Time", systemImage: "clock")
            }
            .accessibilityIdentifier("scheduleTime")

            if let current = value.time {
                DatePicker("Time", selection: Binding(get: { (value.date ?? today).date(time: current) }, set: { value.time = LocalTime.now($0) }),
                           displayedComponents: .hourAndMinute)
            }
        }

        Section {
            NavigationLink {
                RepeatEditor(due: value.date ?? today, rule: $value.rule)
            } label: {
                LabeledContent {
                    Text(value.rule.map { RecurrenceText.describe($0) } ?? String(localized: "Never"))
                        .lineLimit(2)
                } label: {
                    Label("Repeat", systemImage: "repeat")
                }
            }
            .accessibilityIdentifier("scheduleRepeat")
        } footer: {
            if original.rule != nil && value.rule == original.rule && value.date != original.date {
                Text("Only this occurrence moves; the repetition stays.")
            }
        }
    }

    private func quickRow(_ quick: Schedule.Quick, _ date: LocalDate) -> some View {
        Button {
            commit(DueValue(date: date, time: value.time, rule: value.rule))
        } label: {
            HStack {
                Label(quick.title, systemImage: quick.icon)
                Spacer()
                Text(DayText.format(date, "EEE d MMM"))
                    .foregroundStyle(.secondary)
                if value.date == date && !many {
                    Image(systemName: "checkmark")
                        .foregroundStyle(MatTheme.doRedText)
                }
            }
        }
        .tint(.primary)
        .accessibilityIdentifier("schedule." + quick.rawValue)
    }

    private func commit(_ chosen: DueValue) {
        onDone(Schedule.resolve(chosen, was: original, today: today))
        dismiss()
    }
}

extension Schedule.Quick {
    var title: String {
        switch self {
        case .today: return String(localized: "Today")
        case .tomorrow: return String(localized: "Tomorrow")
        case .laterThisWeek: return String(localized: "Later this week")
        case .weekend: return String(localized: "This weekend")
        case .nextWeek: return String(localized: "Next week")
        }
    }
}

/// What a row asks of the page around it: the schedule sheet and the question before a delete. The page presents them (`TaskActionsHost`), not
/// the row – a row of a list that presents a dialog loses it when the list takes the row away.
struct TaskActions {
    var schedule: (String) -> Void = { _ in }
    var delete: (String) -> Void = { _ in }
}

private struct TaskActionsKey: EnvironmentKey {
    static let defaultValue = TaskActions()
}

extension EnvironmentValues {
    var taskActions: TaskActions {
        get { self[TaskActionsKey.self] }
        set { self[TaskActionsKey.self] = newValue }
    }
}

/// Presents the schedule sheet and the question before a delete for the rows inside (the tabs; the sub-tasks on the page of a task).
struct TaskActionsHost: ViewModifier {
    let store: ListStore
    @State private var scheduling: String?
    @State private var deleting: String?

    func body(content: Content) -> some View {
        let doomed = deleting.flatMap { store.data.tasks[$0] }
        content
            .environment(\.taskActions, TaskActions(schedule: { scheduling = $0 }, delete: { deleting = $0 }))
            .sheet(item: Binding(get: { scheduling.map(TaskIDBox.init) }, set: { scheduling = $0?.id })) { box in
                if let task = store.data.tasks[box.id] {
                    ScheduleSheet(title: task.content, value: DueValue(task)) { value in
                        store.schedule(box.id, value)
                    }
                }
            }
            .confirmationDialog(doomed.map { String(localized: "Delete “\($0.content)”?") } ?? "",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: doomed) { task in
                Button("Delete", role: .destructive) {
                    store.delete(task.id)
                    deleting = nil
                }
                .accessibilityIdentifier("confirmDelete")
            } message: { task in
                if !store.data.descendants(of: task.id).isEmpty {
                    Text("Its sub-tasks go with it.")
                }
            }
    }
}

private struct TaskIDBox: Identifiable {
    let id: String
}

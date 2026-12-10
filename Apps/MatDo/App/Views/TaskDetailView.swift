import MatKit
import SwiftUI

/// The page of a task: title, description, date with time and repetition (presets and a rule of one's own), deadline, priority, labels, project,
/// section and parent, the assignee (team projects of MatDo), sub-tasks, comments and the history of check-offs. Changes are kept in a draft and saved
/// with "Save" – only the fields that changed are sent.
struct TaskDetailView: View {
    let store: ListStore
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openTask) private var openTask
    @Environment(\.quickAdd) private var quickAdd
    @State private var draft: DoTask?
    @State private var original: DoTask?
    @State private var comment = ""
    @State private var editingDue = false
    @State private var confirmDelete = false
    @State private var members: [(id: String, name: String)] = []

    var body: some View {
        NavigationStack {
            Group {
                if let task = draft {
                    form(task)
                } else {
                    ContentUnavailableView("This task is gone", systemImage: "questionmark.circle", description: Text("It was deleted, perhaps on another device."))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(draft == nil || draft?.content.trimmingCharacters(in: .whitespaces).isEmpty == true || !store.canEdit(taskID))
                    .accessibilityIdentifier("saveTask")
                }
            }
            .onAppear {
                if draft == nil, let task = store.data.tasks[taskID] {
                    draft = task
                    original = task
                }
            }
            .task(id: draft?.projectId) {
                if let project = draft?.projectId, store.index.projectsByID[project]?.teamId != nil {
                    members = await store.members(of: project)
                } else {
                    members = []
                }
            }
            .sheet(isPresented: $editingDue) {
                if let task = draft {
                    DueEditor(date: task.dueDate, time: task.dueTime, rule: task.recurrence) { date, time, rule in
                        draft?.dueDate = date
                        draft?.dueTime = date == nil ? nil : time
                        draft?.recurrence = date == nil ? nil : rule
                        if rule != task.recurrence {
                            draft?.recurrenceText = rule.map { RecurrenceText.describe($0) }
                        }
                    }
                }
            }
        }
    }

    private func binding<T>(_ path: WritableKeyPath<DoTask, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: path] ?? fallback }, set: { draft?[keyPath: path] = $0 })
    }

    @ViewBuilder
    private func form(_ task: DoTask) -> some View {
        let live = store.data.tasks[taskID] ?? task
        Form {
            if task.isReadOnly {
                Section {
                    Label("A newer MatDo or ThixDo wrote this task: it is shown, not changed.", systemImage: "lock")
                        .font(.footnote)
                }
            }

            Section {
                HStack(alignment: .top, spacing: 12) {
                    Button {
                        if live.isCompleted { store.reopen(taskID) } else { store.complete(taskID); dismiss() }
                    } label: {
                        CheckCircle(priority: task.priority, done: live.isCompleted)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                    TextField("Title", text: binding(\.content, ""), axis: .vertical)
                        .font(.title3.weight(.semibold))
                        .accessibilityIdentifier("title")
                }

                TextField("Description", text: Binding(get: { draft?.description ?? "" }, set: { draft?.description = $0 }), axis: .vertical)
                    .lineLimit(2...8)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    editingDue = true
                } label: {
                    LabeledContent {
                        Text(dueText(task))
                            .foregroundStyle(task.dueDate.map { $0 < LocalDate.today() } == true ? .red : .secondary)
                    } label: {
                        Label("Date", systemImage: "calendar")
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("due")

                OptionalDateRow(title: String(localized: "Deadline"), icon: "flag.checkered", date: binding(\.deadlineDate, nil))

                Picker(selection: binding(\.priority, 4)) {
                    ForEach(1...4, id: \.self) { p in
                        Text(String(localized: "Priority \(p)")).tag(p)
                    }
                } label: {
                    Label {
                        Text("Priority")
                    } icon: {
                        Image(systemName: "flag.fill").foregroundStyle(PriorityColor.of(task.priority))
                    }
                }

                NavigationLink {
                    LabelPicker(store: store, selected: binding(\.labels, []))
                } label: {
                    LabeledContent {
                        Text(task.labels.compactMap { store.index.labelsByID[$0].map { "@" + $0.name } }.joined(separator: " "))
                            .lineLimit(1)
                    } label: {
                        Label("Labels", systemImage: "tag")
                    }
                }
            }

            Section {
                Picker(selection: Binding(get: { draft?.projectId ?? "" }, set: { value in
                    draft?.projectId = value
                    draft?.sectionId = nil
                    draft?.parentId = nil
                })) {
                    ForEach(store.index.projects) { project in
                        Text(project.isInbox ? String(localized: "Inbox") : project.name).tag(project.id)
                    }
                } label: {
                    Label("Project", systemImage: "folder")
                }

                let sections = store.index.projectsByID[task.projectId ?? ""]?.sections ?? []
                if !sections.isEmpty {
                    Picker(selection: binding(\.sectionId, nil)) {
                        Text("No section").tag(String?.none)
                        ForEach(sections) { Text($0.name).tag(String?.some($0.id)) }
                    } label: {
                        Label("Section", systemImage: "rectangle.split.1x2")
                    }
                }

                if let parent = task.parentId.flatMap({ store.data.tasks[$0] }) {
                    LabeledContent {
                        Text(parent.content).lineLimit(1)
                    } label: {
                        Label("Sub-task of", systemImage: "arrow.turn.left.up")
                    }

                    Button("Make it a task of its own") {
                        draft?.parentId = nil
                    }
                }

                if store.index.projectsByID[task.projectId ?? ""]?.teamId != nil {
                    Picker(selection: Binding(get: { draft?.string("assigneeId") }, set: { value in
                        draft?.fields["assigneeId"] = .optional(value)
                        draft?.fields["assigneeName"] = .optional(members.first { $0.id == value }?.name)
                    })) {
                        Text("Nobody").tag(String?.none)
                        if let id = task.assigneeId, !members.contains(where: { $0.id == id }) {
                            Text(task.assigneeName ?? id).tag(String?.some(id))
                        }

                        ForEach(members, id: \.id) { member in
                            Text(member.name).tag(String?.some(member.id))
                        }
                    } label: {
                        Label("Assigned to", systemImage: "person")
                    }
                }
            }

            Section {
                ForEach(store.index.children[taskID] ?? []) { child in
                    TaskRow(store: store, task: child, options: RowOptions(showProject: false))
                }

                Button {
                    save()
                    quickAdd(QuickDefaults(projectId: task.projectId, sectionId: task.sectionId, parentId: taskID))
                } label: {
                    Label("Add sub-task", systemImage: "plus")
                }
                .disabled(task.isReadOnly)
            } header: {
                Text("Sub-tasks")
            }

            Section {
                ForEach(live.comments) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text)
                        HStack {
                            Text(item.author)
                            if let at = item.createdAt {
                                Text(at.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.deleteComment(taskID, commentID: item.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }

                HStack {
                    TextField("Comment", text: $comment, axis: .vertical)
                        .accessibilityIdentifier("comment")
                    Button {
                        store.addComment(taskID, text: comment.trimmingCharacters(in: .whitespacesAndNewlines))
                        comment = ""
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(String(localized: "Send comment"))
                }
            } header: {
                Text("Comments")
            }

            if !live.completions.isEmpty {
                Section("History") {
                    ForEach(live.completions.prefix(20)) { entry in
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.at.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
                                if let due = entry.dueDate {
                                    Text(entry.nextDue.map { String(localized: "for \(DayText.short(due)) – next \(DayText.short($0))") }
                                         ?? String(localized: "for \(DayText.short(due))"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let by = entry.by {
                                Text(by)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete task", systemImage: "trash")
                }
                .disabled(task.isReadOnly)
            } footer: {
                if let created = task.createdAt {
                    Text("Created \(created.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }
        .disabled(task.isReadOnly)
        .confirmationDialog(String(localized: "Delete “\(task.content)”?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                store.delete(taskID)
                dismiss()
            }
        }
    }

    private func dueText(_ task: DoTask) -> String {
        guard let due = task.dueDate else {
            return String(localized: "No date")
        }

        var text = DayText.short(due)
        if let time = task.dueTime {
            text += " " + DayText.time(time)
        }

        if let rule = task.recurrence {
            text += " · " + RecurrenceText.describe(rule)
        }

        return text
    }

    /// Sends the fields the draft changed.
    private func save() {
        guard let draft, let original, store.canEdit(taskID) else { return }
        var changes: [String: JSONValue] = [:]
        for key in Set(draft.fields.keys).union(original.fields.keys) where !Merge.bookkeeping.contains(key) && !Merge.byID.contains(key) {
            let new = draft.fields[key] ?? .null
            if new != (original.fields[key] ?? .null) {
                changes[key] = new
            }
        }

        if changes["content"] != nil {
            changes["content"] = .string(draft.content.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        store.update(taskID, changes)
        self.original = store.data.tasks[taskID]
        self.draft = store.data.tasks[taskID]
    }
}

/// A date that may be missing (the deadline): a switch and the date.
struct OptionalDateRow: View {
    let title: String
    let icon: String
    @Binding var date: LocalDate?

    var body: some View {
        Toggle(isOn: Binding(get: { date != nil }, set: { date = $0 ? (date ?? LocalDate.today().adding(days: 7)) : nil })) {
            Label(title, systemImage: icon)
        }

        if let current = date {
            DatePicker(title, selection: Binding(get: { current.date() }, set: { date = LocalDate($0) }), displayedComponents: .date)
                .labelsHidden()
        }
    }
}

/// The labels of a task: every label of the list, checked or not; a new one made here.
struct LabelPicker: View {
    let store: ListStore
    @Binding var selected: [String]
    @State private var newName = ""

    var body: some View {
        List {
            ForEach(store.index.labels) { label in
                Button {
                    if selected.contains(label.id) { selected.removeAll { $0 == label.id } } else { selected.append(label.id) }
                } label: {
                    HStack {
                        Image(systemName: "tag.fill").foregroundStyle(Color(hexText: label.color))
                        Text(label.name).foregroundStyle(.primary)
                        Spacer()
                        if selected.contains(label.id) {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }

            Section {
                HStack {
                    TextField("New label", text: $newName)
                    Button("Add") {
                        let name = newName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
                        guard !name.isEmpty else { return }
                        selected.append(store.addLabel(name: name, color: "#808080"))
                        newName = ""
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .navigationTitle(String(localized: "Labels"))
    }
}

/// The date of a task: quick choices, a calendar, the time, and the repetition – MatDo's presets for the date and a rule of one's own.
struct DueEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var date: LocalDate?
    @State var time: LocalTime?
    @State var rule: String?
    let onDone: (LocalDate?, LocalTime?, String?) -> Void

    init(date: LocalDate?, time: LocalTime?, rule: String?, onDone: @escaping (LocalDate?, LocalTime?, String?) -> Void) {
        _date = State(initialValue: date)
        _time = State(initialValue: time)
        _rule = State(initialValue: rule)
        self.onDone = onDone
    }

    var body: some View {
        let today = LocalDate.today()
        NavigationStack {
            Form {
                Section {
                    quick(String(localized: "Today"), "star", today)
                    quick(String(localized: "Tomorrow"), "sun.max", today.adding(days: 1))
                    quick(String(localized: "This weekend"), "sofa", QuickAddParser.nextWeekday(today, 6, strictlyAfter: false))
                    quick(String(localized: "Next week"), "arrow.right.circle", QuickAddParser.nextWeekday(today, 1, strictlyAfter: true))
                    Button(role: .destructive) {
                        date = nil
                        time = nil
                        rule = nil
                    } label: {
                        Label("No date", systemImage: "calendar.badge.minus")
                    }
                }

                Section {
                    DatePicker("Date", selection: Binding(get: { (date ?? today).date() }, set: { date = LocalDate($0) }), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                }

                Section {
                    Toggle(isOn: Binding(get: { time != nil }, set: { time = $0 ? (time ?? LocalTime(9, 0)) : nil; if $0 && date == nil { date = today } })) {
                        Label("Time", systemImage: "clock")
                    }

                    if let current = time {
                        DatePicker("Time", selection: Binding(get: { (date ?? today).date(time: current) }, set: { time = LocalTime.now($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                }

                Section {
                    NavigationLink {
                        RepeatEditor(due: date ?? today, rule: $rule)
                    } label: {
                        LabeledContent {
                            Text(rule.map { RecurrenceText.describe($0) } ?? String(localized: "Never"))
                                .lineLimit(2)
                        } label: {
                            Label("Repeat", systemImage: "repeat")
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Date"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        // a rule bound to weekdays starts on its first day on or after the date
                        var start = date
                        if let rule, let chosen = date {
                            start = Recurrence.firstOnOrAfter(rule, chosen)
                        }

                        onDone(rule != nil && start == nil ? today : start, time, rule)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("dueDone")
                }
            }
        }
    }

    private func quick(_ title: String, _ icon: String, _ value: LocalDate) -> some View {
        Button {
            date = value
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(DayText.format(value, "EEE d MMM"))
                    .foregroundStyle(.secondary)
                if date == value {
                    Image(systemName: "checkmark")
                }
            }
        }
        .tint(.primary)
    }
}

/// The repetition: none, MatDo's presets for the date, or a rule of one's own – every n days/weeks/months/years, weekdays, the day of the month,
/// from the check-off, an end date.
struct RepeatEditor: View {
    let due: LocalDate
    @Binding var rule: String?
    @State private var every = 1
    @State private var unit: Character = "w"
    @State private var days: Set<Int> = []
    @State private var monthPart = ""
    @State private var fromDone = false
    @State private var until: LocalDate?
    @State private var custom = false

    var body: some View {
        Form {
            Section {
                choice(String(localized: "Never"), nil)
                ForEach(Recurrence.presets(due), id: \.self) { preset in
                    choice(preset == "wd" ? String(localized: "Every weekday (Mon–Fri)") : RecurrenceText.describe(preset), preset)
                }
            }

            Section {
                Toggle("Own rule", isOn: $custom)
                if custom {
                    Stepper(value: $every, in: 1...365) {
                        Text(String(localized: "Every \(every)"))
                    }

                    Picker("Unit", selection: $unit) {
                        Text("Days").tag(Character("d"))
                        Text("Weeks").tag(Character("w"))
                        Text("Months").tag(Character("m"))
                        Text("Years").tag(Character("y"))
                    }
                    .pickerStyle(.segmented)

                    if unit == "w" {
                        HStack {
                            ForEach(1...7, id: \.self) { day in
                                Button {
                                    if days.contains(day) { days.remove(day) } else { days.insert(day) }
                                } label: {
                                    Text(RecurrenceText.weekdayShort(day))
                                        .font(.footnote.weight(.medium))
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(Circle().fill(days.contains(day) ? MatTheme.doRed : Color(.tertiarySystemFill)))
                                        .foregroundStyle(days.contains(day) ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if unit == "m" {
                        Picker("Day of the month", selection: $monthPart) {
                            Text("Same day").tag("")
                            ForEach(Recurrence.monthParts(due), id: \.self) { part in
                                Text(RecurrenceText.describe("m:1:" + part)).tag(part)
                            }
                        }
                    }

                    Toggle("Counted from the check-off", isOn: $fromDone)
                    OptionalDateRow(title: String(localized: "Ends"), icon: "calendar.badge.checkmark", date: $until)
                }
            } footer: {
                if custom, let built {
                    Text(RecurrenceText.describe(built))
                }
            }
        }
        .navigationTitle(String(localized: "Repeat"))
        .onAppear(perform: load)
        .onChange(of: built) { _, value in
            if custom, let value {
                rule = value
            }
        }
    }

    private func choice(_ title: String, _ value: String?) -> some View {
        Button {
            custom = false
            rule = value
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if !custom && rule == value {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var built: String? {
        var r = Recurrence.Rule(kind: unit, every: every)
        if unit == "w" {
            r.days = days.sorted()
        }

        if unit == "m" && !monthPart.isEmpty {
            guard let parsed = Recurrence.parse("m:\(every):\(monthPart)") else { return nil }
            r = parsed
        }

        r.fromDone = fromDone
        r.until = until
        return Recurrence.isValid(r.description) ? r.description : nil
    }

    private func load() {
        guard let rule, let r = Recurrence.parse(rule) else { return }
        custom = !Recurrence.presets(due).contains(rule)
        every = r.every
        unit = r.kind == "x" ? "w" : r.kind
        days = r.kind == "x" ? [1, 2, 3, 4, 5] : Set(r.days)
        if r.kind == "m" {
            monthPart = r.lastDay ? "L" : r.nth.map { "\($0 == -1 ? "L" : String($0))x\(r.nthDay ?? 1)" } ?? r.monthDay.map(String.init) ?? ""
        }

        fromDone = r.fromDone
        until = r.until
    }
}

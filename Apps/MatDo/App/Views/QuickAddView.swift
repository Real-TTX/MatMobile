import MatKit
import SwiftUI
import UIKit

/// The colour of a mark of the parser in the text (as MatDo's editor marks them).
enum MarkColor {
    static func of(_ kind: TokenKind) -> UIColor {
        switch kind {
        case .date, .time, .recurrence: return .systemGreen
        case .project, .section: return .systemBlue
        case .label: return .systemPurple
        case .priority: return .systemOrange
        case .deadline: return .systemRed
        case .description: return .systemGray
        }
    }
}

/// The quick add, as MatDo's dialog (`_QuickAdd`, `quickadd.js`) and Todoist's: one line read as a task – the parts the parser found are marked in the
/// text and shown as chips below, the x of a chip leaves those words in the title –, a description, and the buttons for what is easier to pick than to
/// type: the date (the schedule sheet of the swipe), the priority, labels, the deadline and, at the foot, the project with its sections; what was picked by
/// hand wins over the text (`QuickChoices`). Typing `#`, `@` or `/` offers projects, labels and sections. A ThixCloud list reads the text with the parser
/// of the app; a MatDo list asks MatDo (`parse`, a moment after typing; offline or with a part switched off the app's parser stands in) and adds through
/// MatDo. Return adds and stays open for the next one (in the same project).
struct QuickAddView: View {
    let store: ListStore
    let defaults: QuickDefaults
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var choices = QuickChoices()
    @State private var preview = ParsePreview(ParseResult())
    @State private var serverPreview: (text: String, preview: ParsePreview)?
    @State private var added = 0
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case date, labels, deadline
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    MarkedTextView(text: $text, marks: shown.marks, placeholder: String(localized: "e.g. Call mum tomorrow at 5pm #Family @phone p1"),
                                   onSubmit: add)
                        .frame(minHeight: 44, maxHeight: 140)
                        .accessibilityIdentifier("quickText")

                    TextField("Description", text: $choices.description, axis: .vertical)
                        .font(.subheadline)
                        .lineLimit(1...5)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("quickDescription")

                    if !suggestions.isEmpty {
                        suggestionRow
                    }

                    if !chips.isEmpty || !choices.off.isEmpty {
                        chipRow
                    }

                    toolRow

                    if added > 0 {
                        Label(String(localized: "Added – type the next one or close."), systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.never)
            .safeAreaInset(edge: .bottom) {
                footer
            }
            .navigationTitle(String(localized: "New task"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(added > 0 ? String(localized: "Done") : String(localized: "Cancel")) { dismiss() }
                        .accessibilityIdentifier("quickClose")
                }
            }
            .onChange(of: text) { refresh() }
            .onChange(of: choices.disabled) { refresh() }
            .task(id: text) {
                // MatDo reads it as MatDo will (its keywords and parser are the truth there) – unless a part is not to be read: MatDo's parse knows no such thing
                guard store.isMatDo, !text.isEmpty, choices.disabled.isEmpty else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                let current = text
                if let answer = await store.serverParse(current), current == text {
                    serverPreview = (current, answer)
                }
            }
            .sheet(item: $sheet) { which in
                switch which {
                case .date:
                    ScheduleSheet(value: dueInEffect) { value in
                        choices.due = value
                    }
                case .labels:
                    NavigationStack {
                        LabelPicker(store: store, selected: $choices.labelIds)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { sheet = nil }
                                        .fontWeight(.semibold)
                                        .accessibilityIdentifier("labelsDone")
                                }
                            }
                    }
                case .deadline:
                    DeadlineSheet(deadline: choices.deadline ?? shown.deadline) { value in
                        choices.deadline = value
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: what the text says

    /// MatDo's reading while it belongs to this text (and nothing is switched off), else the app's.
    private var shown: ParsePreview {
        if choices.disabled.isEmpty, let serverPreview, serverPreview.text == text {
            return serverPreview.preview
        }

        return preview
    }

    private func refresh() {
        preview = ParsePreview(store.localParse(text, off: choices.disabled))
    }

    private struct ChipItem: Hashable {
        let icon: String
        let text: String
        let kinds: [TokenKind]
        var color: UIColor { MarkColor.of(kinds[0]) }
    }

    /// What the parser read in the text; each chip's x leaves those words in the title.
    private var chips: [ChipItem] {
        let p = shown
        let today = LocalDate.today()
        var out: [ChipItem] = []
        if let due = p.dueDate {
            out.append(ChipItem(icon: "calendar", text: DayText.short(due, today: today) + (p.dueTime.map { " " + DayText.time($0) } ?? ""), kinds: [.date, .time]))
        }

        if let rule = p.recurrence {
            out.append(ChipItem(icon: "repeat", text: RecurrenceText.describe(rule), kinds: [.recurrence]))
        }

        if let name = p.projectName {
            out.append(ChipItem(icon: "number", text: name, kinds: [.project]))
        }

        if let name = p.sectionName {
            out.append(ChipItem(icon: "rectangle.split.1x2", text: name, kinds: [.section]))
        }

        for label in p.labels {
            out.append(ChipItem(icon: "tag", text: label, kinds: [.label]))
        }

        if let priority = p.priority, priority < 4 {
            out.append(ChipItem(icon: "flag.fill", text: "P\(priority)", kinds: [.priority]))
        }

        if let deadline = p.deadline {
            out.append(ChipItem(icon: "flag.checkered", text: DayText.short(deadline, today: today), kinds: [.deadline]))
        }

        if p.description != nil {
            out.append(ChipItem(icon: "text.alignleft", text: String(localized: "Description"), kinds: [.description]))
        }

        return out
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips, id: \.self) { chip in
                    HStack(spacing: 4) {
                        Image(systemName: chip.icon)
                        Text(chip.text)
                            .lineLimit(1)
                        Button {
                            choices.off.formUnion(chip.kinds)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .padding(4)
                        }
                        .accessibilityLabel(String(localized: "Keep “\(chip.text)” as text"))
                    }
                    .font(.subheadline)
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(chip.color).opacity(0.15)))
                    .foregroundStyle(Color(chip.color))
                }

                if !choices.off.isEmpty {
                    Button {
                        choices.off = []
                    } label: {
                        Label("Read everything again", systemImage: "arrow.uturn.backward")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("readAgain")
                }
            }
        }
        .accessibilityIdentifier("chips")
    }

    // MARK: suggestions while typing #, @, /

    private var suggestions: [QuickSuggestions.Item] {
        let projects = store.index.projects.filter { !$0.isInbox && !$0.isArchived }.map(\.name)
        let sections = store.index.projectsByID[projectInEffect ?? ""]?.sections.map(\.name) ?? []
        return QuickSuggestions.items(for: text, projects: projects, labels: store.index.labels.map(\.name), sections: sections)
    }

    private var suggestionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { item in
                    Button {
                        text = QuickSuggestions.apply(item, to: text)
                    } label: {
                        Text(String(item.prefix) + item.name)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Color(MarkColor.of(item.prefix == "@" ? .label : .project)))
                }
            }
        }
        .accessibilityIdentifier("suggestions")
    }

    // MARK: the buttons

    /// The date the task gets: picked by hand, else the text's, else the page's.
    private var dueInEffect: DueValue {
        if let due = choices.due {
            return due
        }

        let p = shown
        return DueValue(date: p.dueDate ?? defaults.dueDate, time: p.dueDate == nil ? nil : p.dueTime, rule: p.recurrence)
    }

    private var dateTitle: String {
        let due = dueInEffect
        guard let date = due.date else {
            return String(localized: "Date")
        }

        var title = DayText.short(date, today: LocalDate.today())
        if let time = due.time {
            title += " " + DayText.time(time)
        }

        return title
    }

    private var priorityInEffect: Int {
        choices.priority ?? shown.priority ?? 4
    }

    private var labelsTitle: String {
        let names = choices.labelIds.compactMap { store.index.labelsByID[$0]?.name }
        return names.isEmpty ? String(localized: "Labels") : names.joined(separator: ", ")
    }

    private var toolRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tool(dateTitle, icon: dueInEffect.rule != nil ? "repeat" : "calendar", active: dueInEffect.date != nil, tint: .green) {
                    sheet = .date
                }
                .accessibilityIdentifier("quickDate")

                Menu {
                    ForEach(1...4, id: \.self) { level in
                        Button {
                            choices.priority = level
                        } label: {
                            Label(String(localized: "Priority \(level)"), systemImage: level == priorityInEffect ? "checkmark" : "flag")
                        }
                    }
                } label: {
                    toolLabel(priorityInEffect < 4 ? "P\(priorityInEffect)" : String(localized: "Priority"), icon: "flag",
                              active: priorityInEffect < 4, tint: PriorityColor.of(priorityInEffect))
                }
                .accessibilityIdentifier("quickPriority")

                tool(labelsTitle, icon: "tag", active: !choices.labelIds.isEmpty, tint: .purple) {
                    sheet = .labels
                }
                .accessibilityIdentifier("quickLabels")

                let deadline = choices.deadline ?? shown.deadline
                tool(deadline.map { DayText.short($0, today: LocalDate.today()) } ?? String(localized: "Deadline"), icon: "flag.checkered",
                     active: deadline != nil, tint: .red) {
                    sheet = .deadline
                }
                .accessibilityIdentifier("quickDeadline")
            }
        }
    }

    private func tool(_ title: String, icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolLabel(title, icon: icon, active: active, tint: tint)
        }
        .buttonStyle(.plain)
    }

    private func toolLabel(_ title: String, icon: String, active: Bool, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(title)
                .lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .foregroundStyle(active ? tint : .primary)
        .background(Capsule().strokeBorder(active ? tint.opacity(0.6) : Color(.separator)))
        .contentShape(Capsule())
    }

    // MARK: the foot: project and section, add

    /// The project the task goes into: picked by hand, else the text's, else the page's, else the inbox.
    private var projectInEffect: String? {
        choices.projectId
            ?? shown.projectName.flatMap { store.data.project(named: $0)?.id }
            ?? defaults.projectId
            ?? store.data.inbox?.id
    }

    private var sectionInEffect: String? {
        if choices.projectId != nil {
            return choices.sectionId
        }

        if let name = shown.sectionName {
            return store.index.projectsByID[projectInEffect ?? ""]?.sections.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id
        }

        return projectInEffect == defaults.projectId ? defaults.sectionId : nil
    }

    private var projectTitle: String {
        guard let project = projectInEffect.flatMap({ store.index.projectsByID[$0] }) else {
            return String(localized: "Inbox")
        }

        let name = project.isInbox ? String(localized: "Inbox") : project.name
        if let section = sectionInEffect.flatMap({ id in project.sections.first { $0.id == id } }) {
            return name + " / " + section.name
        }

        return name
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Menu {
                projectMenu
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: projectInEffect == store.data.inbox?.id ? "tray" : "number")
                    Text(projectTitle)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MatTheme.doRedText)
            }
            .accessibilityIdentifier("quickProject")

            Spacer()

            Button(action: add) {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(canAdd ? MatTheme.doRed : Color(.systemGray3)))
            }
            .disabled(!canAdd)
            .accessibilityLabel(String(localized: "Add"))
            .accessibilityIdentifier("addTask")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// Inbox, my projects (each with its sections), then the projects of each team.
    @ViewBuilder
    private var projectMenu: some View {
        let open = store.index.projects.filter { !$0.isArchived }
        if let inbox = open.first(where: \.isInbox) {
            projectChoice(inbox)
        }

        Section {
            ForEach(open.filter { !$0.isInbox && $0.teamId == nil }) { project in
                projectChoice(project)
            }
        }

        let teams = Dictionary(grouping: open.filter { $0.teamId != nil }) { $0.teamName ?? String(localized: "Team") }
        ForEach(teams.keys.sorted(), id: \.self) { team in
            Section(team) {
                ForEach(teams[team] ?? []) { project in
                    projectChoice(project)
                }
            }
        }
    }

    @ViewBuilder
    private func projectChoice(_ project: DoProject) -> some View {
        let name = project.isInbox ? String(localized: "Inbox") : project.name
        let current = projectInEffect == project.id
        if project.sections.isEmpty {
            Button {
                choices.projectId = project.id
                choices.sectionId = nil
            } label: {
                Label(name, systemImage: current ? "checkmark" : (project.isInbox ? "tray" : "number"))
            }
        } else {
            Menu {
                Button {
                    choices.projectId = project.id
                    choices.sectionId = nil
                } label: {
                    Label("No section", systemImage: current && sectionInEffect == nil ? "checkmark" : "rectangle")
                }

                ForEach(project.sections) { section in
                    Button {
                        choices.projectId = project.id
                        choices.sectionId = section.id
                    } label: {
                        Label(section.name, systemImage: sectionInEffect == section.id ? "checkmark" : "rectangle.split.1x2")
                    }
                }
            } label: {
                Label(name, systemImage: current ? "checkmark" : (project.isInbox ? "tray" : "number"))
            }
        }
    }

    // MARK: add

    private var canAdd: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let id = store.quickAdd(value, defaults: choices.defaults(defaults), off: choices.disabled) else { return }
        if let task = store.data.tasks[id] {
            let changes = choices.changes(task)
            if !changes.isEmpty {
                store.update(id, changes)
            }
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        text = ""
        serverPreview = nil
        choices = choices.forNext
        added += 1
    }
}

/// The deadline of a new task: the month, "No deadline", "Done".
struct DeadlineSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onDone: (LocalDate?) -> Void
    @State private var date: LocalDate

    init(deadline: LocalDate?, onDone: @escaping (LocalDate?) -> Void) {
        self.onDone = onDone
        _date = State(initialValue: deadline ?? LocalDate.today().adding(days: 7))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Deadline", selection: Binding(get: { date.date() }, set: { date = LocalDate($0) }), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    Text("The day it must be done by – the date stays when it is planned.")
                }

                Section {
                    Button(role: .destructive) {
                        onDone(nil)
                        dismiss()
                    } label: {
                        Label("No deadline", systemImage: "flag.slash")
                    }
                }
            }
            .navigationTitle(String(localized: "Deadline"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onDone(date)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("deadlineDone")
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// A text field that shows the marks of the parser behind the text (UITextView: SwiftUI's TextField has no attributed text on iOS 17). Return adds.
struct MarkedTextView: UIViewRepresentable {
    @Binding var text: String
    let marks: [ParsePreview.Mark]
    let placeholder: String
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.returnKeyType = .done
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = true
        view.autocorrectionType = .default
        view.accessibilityIdentifier = "quickText"
        let label = UILabel()
        label.text = placeholder
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .placeholderText
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.tag = 99
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            label.widthAnchor.constraint(equalTo: view.widthAnchor),
        ])
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let styled = Self.styled(text, marks: marks)
        if view.attributedText.string != text || !view.attributedText.isEqual(to: styled) {
            // a text set from outside (a suggestion taken) puts the cursor at its end
            let fromOutside = view.attributedText.string != text
            let selection = view.selectedRange
            view.attributedText = styled
            if fromOutside {
                view.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            } else if selection.location + selection.length <= (text as NSString).length {
                view.selectedRange = selection
            }
        }

        view.viewWithTag(99)?.isHidden = !text.isEmpty
    }

    static func styled(_ text: String, marks: [ParsePreview.Mark]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
        let length = (text as NSString).length
        for mark in marks where mark.start >= 0 && mark.start + mark.length <= length {
            let range = NSRange(location: mark.start, length: mark.length)
            result.addAttribute(.backgroundColor, value: MarkColor.of(mark.kind).withAlphaComponent(0.22), range: range)
            result.addAttribute(.foregroundColor, value: MarkColor.of(mark.kind), range: range)
        }

        return result
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkedTextView

        init(_ parent: MarkedTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            view.viewWithTag(99)?.isHidden = !view.text.isEmpty
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" {
                parent.onSubmit()
                return false
            }

            return true
        }
    }
}

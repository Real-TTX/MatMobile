import MatKit
import SwiftUI

// The layouts of a project besides the list (ThixDo docs/CONCEPT.md › A project as a list, a board or a calendar; MatDo's `_Board`/`_Calendar`):
// chosen in "Ansicht" (`ViewMenu`), kept as the project's field `view`.

extension View {
    /// What every page of a project has around its layout: the title, "Ansicht" with the layout, the "+" with the project, pull to refresh.
    func layoutPage(store: ListStore, title: String, defaults: QuickDefaults, view: Binding<ViewOptions>, standard: ViewOptions,
                    layout: Binding<ProjectLayout>?) -> some View {
        self
            .overlay(alignment: .bottomTrailing) {
                AddButton(defaults: defaults)
            }
            .refreshable {
                await store.sync()
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ViewMenu(options: view, standard: standard, layout: layout)
                }
            }
    }
}

// MARK: - board

/// The board (Kanban, as Todoist's and MatDo's): a column for the tasks without a section ("Ohne Abschnitt"), then one per section, side by side –
/// a column is most of the screen wide and the board snaps from one to the next. A card is a task of its own (check, title, date, priority, labels, its
/// sub-tasks counted). A card dragged (a long press, then move) onto another card goes before it, onto a column to its end: another column = another
/// section (`ListStore.update` with `sectionId`, sub-tasks along; a sub-task becomes a task of its own), then the order of that column
/// (`ListStore.reorder`, with the manual order). The long-press menu and VoiceOver's actions move a card to the column left or right as well.
struct ProjectBoardView: View {
    let store: ListStore
    let projectID: String
    let options: ViewOptions
    let addSection: () -> Void
    let renameSection: (DoSection) -> Void
    @Environment(\.quickAdd) private var quickAdd
    @State private var targeted: String?

    struct Column: Identifiable {
        let section: DoSection?
        let tasks: [DoTask]

        var id: String { section?.id ?? "" }
    }

    var body: some View {
        let project = store.data.projects[projectID]
        let sections = project?.sections ?? []
        let top = store.index.byProject[projectID] ?? []
        let columns = [Column(section: nil, tasks: options.sorted(top.filter { task in task.sectionId == nil || !sections.contains { $0.id == task.sectionId } }))]
            + sections.map { section in Column(section: section, tasks: options.sorted(top.filter { $0.sectionId == section.id })) }
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(columns) { column in
                    columnView(column, columns: columns)
                }

                Button {
                    addSection()
                } label: {
                    Label("Add column", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                }
                .buttonStyle(.plain)
                .foregroundStyle(MatTheme.doRedText)
                .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.6, 240) }
                .accessibilityIdentifier("boardAddColumn")
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollTargetBehavior(.viewAligned)
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("board")
    }

    private func columnView(_ column: Column, columns: [Column]) -> some View {
        let name = column.section?.name ?? String(localized: "Without a section")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(name)
                    .font(.headline)
                Text("\(column.tasks.count)")
                    .foregroundStyle(.tertiary)
                Spacer()
                if let section = column.section {
                    Menu {
                        Button { renameSection(section) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { store.deleteSection(projectID, sectionID: section.id) } label: { Label("Delete section", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 30, height: 24)
                    }
                    .accessibilityLabel(String(localized: "Section menu"))
                }
            }
            .padding(.horizontal, 4)

            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    ForEach(column.tasks) { task in
                        BoardCard(store: store, task: task, moves: moves(task, in: column, columns: columns))
                            .draggable(task.id) {
                                BoardCard(store: store, task: task, moves: [])
                                    .frame(width: 260)
                            }
                            .dropDestination(for: String.self) { ids, _ in
                                drop(ids, into: column, before: task)
                            }
                    }

                    Button {
                        quickAdd(QuickDefaults(projectId: projectID, sectionId: column.section?.id))
                    } label: {
                        Label("Add a task", systemImage: "plus")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MatTheme.doRedText)
                    .accessibilityIdentifier("boardAdd")
                }
                .padding(.bottom, 80)
            }
            .scrollIndicators(.hidden)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(targeted == column.id ? MatTheme.doRed.opacity(0.12) : Color(.secondarySystemGroupedBackground))
        )
        .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.86, 340) }
        .dropDestination(for: String.self) { ids, _ in
            drop(ids, into: column, before: nil)
        } isTargeted: { inside in
            if inside { targeted = column.id } else if targeted == column.id { targeted = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityIdentifier("boardColumn")
    }

    /// The columns left and right of a card's (the menu and VoiceOver).
    private func moves(_ task: DoTask, in column: Column, columns: [Column]) -> [BoardCard.Move] {
        guard let index = columns.firstIndex(where: { $0.id == column.id }) else { return [] }
        var out: [BoardCard.Move] = []
        if index > 0 {
            let left = columns[index - 1]
            out.append(BoardCard.Move(title: String(localized: "To \(left.section?.name ?? String(localized: "Without a section"))"), icon: "arrow.left") {
                _ = drop([task.id], into: left, before: nil)
            })
        }

        if index < columns.count - 1 {
            let right = columns[index + 1]
            out.append(BoardCard.Move(title: String(localized: "To \(right.section?.name ?? String(localized: "Without a section"))"), icon: "arrow.right") {
                _ = drop([task.id], into: right, before: nil)
            })
        }

        return out
    }

    /// A card put down: the section when it changes (with its sub-tasks; a sub-task leaves its parent), then the order of the column.
    @discardableResult
    func drop(_ ids: [String], into column: Column, before: DoTask?) -> Bool {
        guard let id = ids.first, let task = store.data.tasks[id], task.projectId == projectID, id != before?.id else {
            return false
        }

        let section = column.section?.id
        if task.sectionId != section || task.parentId != nil {
            store.update(id, ["sectionId": .optional(section), "parentId": .null])
        }

        if options.sort == .manual {
            var order = column.tasks.map(\.id).filter { $0 != id }
            let at = before.flatMap { b in order.firstIndex(of: b.id) } ?? order.count
            order.insert(id, at: at)
            store.reorder(order)
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }
}

/// A card of the board: the check, the title, the date, the priority, the labels and its sub-tasks; a tap opens the task.
struct BoardCard: View {
    struct Move {
        let title: String
        let icon: String
        let action: () -> Void
    }

    @Environment(\.openTask) private var openTask
    let store: ListStore
    let task: DoTask
    let moves: [Move]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                store.complete(task.id)
            } label: {
                CheckCircle(priority: task.priority, done: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Complete"))

            VStack(alignment: .leading, spacing: 4) {
                Text(task.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if task.priority < 4 {
                    Label {
                        Text(verbatim: "P\(task.priority)")
                    } icon: {
                        Image(systemName: "flag.fill")
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PriorityColor.of(task.priority))
                }

                TaskMeta(store: store, task: task, showProject: false, childCount: store.index.children[task.id]?.count ?? 0)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.systemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            openTask(task.id)
        }
        .contextMenu {
            ForEach(moves, id: \.title) { move in
                Button(action: move.action) { Label(move.title, systemImage: move.icon) }
            }

            TaskMenu(store: store, task: task)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Complete")) { store.complete(task.id) }
        .accessibilityActions {
            ForEach(moves, id: \.title) { move in
                Button(move.title, action: move.action)
            }
        }
        .accessibilityIdentifier("boardCard")
    }
}

// MARK: - calendar

/// The calendar of a project (as MatDo's): a month – compact, with a dot per task; a tap chooses the day, whose tasks and "+" stand below it; a tap
/// on the chosen day again adds a task there – or a week, a row per day with its tasks and "+". The tasks of the project by their due date (time first),
/// the later dates of a repeating task dimmed with the repeat symbol (shown, not moved); the tasks without a date in a strip under it. A task dragged
/// (a long press, then move) onto a day gets that day and keeps its time and repetition (`Schedule.moved`: a repeating task moves only this date),
/// onto the strip it loses its date. Month or week is this iPhone's choice (`calendar.week`).
struct ProjectCalendarView: View {
    let store: ListStore
    let projectID: String
    @Environment(\.quickAdd) private var quickAdd
    @AppStorage("calendar.week") private var week = false
    /// A wide screen: the month with the titles of the tasks in its days, the chosen day beside it.
    @WideLayout private var wide
    @State private var anchor = LocalDate.today()
    @State private var selected = LocalDate.today()
    @State private var targeted: String?

    private var mode: ProjectCalendar.Mode { week ? .week : .month }

    var body: some View {
        let today = LocalDate.today()
        let tasks = projectTasks
        let days = ProjectCalendar.days(mode, anchor: anchor, today: today, tasks: tasks)
        let undated = (store.index.byProject[projectID] ?? []).filter { $0.dueDate == nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(days: days)
                if week {
                    ForEach(days) { day in
                        weekDay(day, today: today)
                    }
                } else if wide {
                    HStack(alignment: .top, spacing: 16) {
                        monthGrid(days)
                        if let day = days.first(where: { $0.date == selected }) {
                            dayList(day)
                                .frame(width: 320)
                        }
                    }
                } else {
                    monthGrid(days)
                    if let day = days.first(where: { $0.date == selected }) {
                        dayList(day)
                    }
                }

                undatedStrip(undated)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 96)
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("calendar")
    }

    /// Every open task of the project, sub-tasks too.
    private var projectTasks: [DoTask] {
        store.data.tasks.values.filter { $0.projectId == projectID && !$0.isCompleted }
    }

    private func header(days: [CalendarDay]) -> some View {
        let (from, to) = ProjectCalendar.range(mode, anchor)
        let title = week && from.month != to.month
            ? "\(DayText.format(from, "d MMM")) – \(DayText.format(to, "d MMM yyyy"))"
            : DayText.format(week ? from : anchor, "MMMM yyyy")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("calendarTitle")
                if week {
                    Text("Week \(ProjectCalendar.weekNumber(from))")
                        .foregroundStyle(.secondary)
                }

                Spacer()
                Button { page(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                    .accessibilityLabel(week ? String(localized: "Previous week") : String(localized: "Previous month"))
                Button("Today") {
                    anchor = LocalDate.today()
                    selected = anchor
                }
                .accessibilityIdentifier("calendarToday")
                Button { page(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                    .accessibilityLabel(week ? String(localized: "Next week") : String(localized: "Next month"))
            }

            Picker("Period", selection: $week) {
                Text("Month").tag(false)
                Text("Week").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("calendarPeriod")
        }
    }

    private func page(_ by: Int) {
        anchor = ProjectCalendar.step(mode, anchor, by: by)
        if !week {
            selected = anchor
        }
    }

    // ---- the month

    private func monthGrid(_ days: [CalendarDay]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(1...7, id: \.self) { iso in
                Text(RecurrenceText.weekdayShort(iso))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 4)
            }

            ForEach(days) { day in
                monthCell(day)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func monthCell(_ day: CalendarDay) -> some View {
        let chosen = day.date == selected
        return Button {
            if chosen {
                quickAdd(QuickDefaults(projectId: projectID, dueDate: day.date))
            } else {
                withAnimation(.snappy) { selected = day.date }
            }
        } label: {
            VStack(spacing: 3) {
                Text("\(day.date.day)")
                    .font(.callout.weight(day.isToday ? .bold : .regular))
                    .foregroundStyle(day.isToday ? Color.white : day.inPeriod ? Color.primary : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(day.isToday ? MatTheme.doRed : .clear))
                if wide {
                    // room for the titles: the first three, then how many more
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(day.items.prefix(3)) { item in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(PriorityColor.of(item.task.priority))
                                    .frame(width: 5, height: 5)
                                Text(item.task.content)
                                    .lineLimit(1)
                            }
                            .opacity(item.occurrence ? 0.5 : 1)
                        }
                        if day.items.count > 3 {
                            Text("+\(day.items.count - 3)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                } else {
                    HStack(spacing: 3) {
                        ForEach(day.items.prefix(3)) { item in
                            Circle()
                                .fill(PriorityColor.of(item.task.priority))
                                .frame(width: 5, height: 5)
                        }
                    }
                    .frame(height: 5)
                }
            }
            .frame(maxWidth: .infinity, minHeight: wide ? 96 : 48, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 10).fill(highlight(day.date.iso, chosen: chosen)))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .dropDestination(for: String.self) { ids, _ in
            drop(ids, on: day.date)
        } isTargeted: { inside in
            target(day.date.iso, inside)
        }
        .accessibilityLabel(DayText.format(day.date, "EEEE d MMMM"))
        .accessibilityValue(day.items.isEmpty ? "" : String(localized: "Tasks: \(day.items.count)"))
        .accessibilityHint(chosen ? String(localized: "Adds a task on this day") : "")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("calendarDay")
    }

    private func dayList(_ day: CalendarDay) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(DayText.heading(day.date))
                    .font(.headline)
                Text("\(day.items.count)")
                    .foregroundStyle(.tertiary)
                Spacer()
                addButton(day.date)
            }

            if day.items.isEmpty {
                Text("Nothing due")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }

            ForEach(day.items) { item in
                CalendarTaskRow(store: store, item: item)
            }
        }
        .accessibilityIdentifier("calendarDayList")
    }

    // ---- the week

    private func weekDay(_ day: CalendarDay, today: LocalDate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(RecurrenceText.weekdayShort(day.date.isoWeekday))
                    .foregroundStyle(.secondary)
                Text("\(day.date.day)")
                    .font(.headline)
                    .foregroundStyle(day.isToday ? Color.white : Color.primary)
                    .frame(minWidth: 28, minHeight: 28)
                    .background(Circle().fill(day.isToday ? MatTheme.doRed : .clear))
                Spacer()
                addButton(day.date)
            }

            ForEach(day.items) { item in
                CalendarTaskRow(store: store, item: item)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(highlight(day.date.iso, chosen: false)))
        .dropDestination(for: String.self) { ids, _ in
            drop(ids, on: day.date)
        } isTargeted: { inside in
            target(day.date.iso, inside)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(DayText.format(day.date, "EEEE d MMMM"))
        .accessibilityIdentifier("calendarWeekDay")
    }

    private func addButton(_ day: LocalDate) -> some View {
        Button {
            quickAdd(QuickDefaults(projectId: projectID, dueDate: day))
        } label: {
            Image(systemName: "plus")
                .frame(width: 36, height: 36)
        }
        .foregroundStyle(MatTheme.doRedText)
        .accessibilityLabel(String(localized: "Add a task on \(DayText.format(day, "EEEE d MMMM"))"))
        .accessibilityIdentifier("calendarAdd")
    }

    // ---- without a date

    private func undatedStrip(_ tasks: [DoTask]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Without a date", systemImage: "calendar.badge.minus")
                    .font(.headline)
                Text("\(tasks.count)")
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    quickAdd(QuickDefaults(projectId: projectID))
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 36, height: 36)
                }
                .foregroundStyle(MatTheme.doRedText)
                .accessibilityLabel(String(localized: "Add a task without a date"))
            }

            if tasks.isEmpty {
                Text("Every task has a date.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }

            ForEach(tasks) { task in
                CalendarTaskRow(store: store, item: CalendarItem(task: task, date: LocalDate.today(), occurrence: false), showsTime: false)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(targeted == "none" ? MatTheme.doRed : Color(.separator), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .background(RoundedRectangle(cornerRadius: 14).fill(targeted == "none" ? MatTheme.doRed.opacity(0.08) : .clear))
        )
        .dropDestination(for: String.self) { ids, _ in
            drop(ids, on: nil)
        } isTargeted: { inside in
            target("none", inside)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarUndated")
    }

    // ---- dropping

    private func highlight(_ key: String, chosen: Bool) -> Color {
        targeted == key ? MatTheme.doRed.opacity(0.15) : chosen ? MatTheme.doRed.opacity(0.1) : week ? Color(.secondarySystemGroupedBackground) : .clear
    }

    private func target(_ key: String, _ inside: Bool) {
        if inside { targeted = key } else if targeted == key { targeted = nil }
    }

    /// A task onto a day: that day, its time and repetition stay (only this date); onto the strip: no date (time and repetition go too).
    private func drop(_ ids: [String], on day: LocalDate?) -> Bool {
        guard let id = ids.first, let task = store.data.tasks[id], task.projectId == projectID, task.dueDate != day else {
            return false
        }

        store.schedule(id, Schedule.moved(task, to: day))
        if let day {
            selected = day
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }
}

/// A task in the calendar: the check, its time, the title; a later date of a repeating task dimmed with the repeat symbol (it opens the task, it is not
/// dragged). A tap opens the task, a long press its menu.
struct CalendarTaskRow: View {
    @Environment(\.openTask) private var openTask
    let store: ListStore
    let item: CalendarItem
    var showsTime = true

    var body: some View {
        let task = item.task
        let row = HStack(spacing: 10) {
            if item.occurrence {
                Image(systemName: "repeat")
                    .foregroundStyle(PriorityColor.of(task.priority))
                    .frame(width: 22, height: 22)
            } else {
                Button {
                    store.complete(task.id)
                } label: {
                    CheckCircle(priority: task.priority, done: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Complete"))
            }

            if showsTime, let time = task.dueTime {
                Text(DayText.time(time))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(task.content)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.systemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: item.occurrence ? [4, 3] : [])))
        .opacity(item.occurrence ? 0.6 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            openTask(task.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.occurrence ? String(localized: "Repeats") : "")
        .accessibilityIdentifier(item.occurrence ? "calendarOccurrence" : "calendarTask")

        if item.occurrence {
            row
        } else {
            row
                .contextMenu {
                    TaskMenu(store: store, task: task)
                }
                .draggable(task.id) {
                    Text(task.content)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.systemBackground)))
                }
        }
    }
}

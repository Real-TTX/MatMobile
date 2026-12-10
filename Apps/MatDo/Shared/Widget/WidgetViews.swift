import AppIntents
import MatKit
import SwiftUI
import WidgetKit

/// What one widget of tasks shows at a moment (built by the extension's provider; the app's widget gallery builds the same for its screenshots).
struct TasksEntry: TimelineEntry {
    let date: Date
    let configuration: TaskListConfiguration
    let list: WidgetList?
    let selection: WidgetSelection
    let today: LocalDate

    init(date: Date, configuration: TaskListConfiguration, snapshot: WidgetSnapshot, hidden: Set<String>) {
        self.date = date
        self.configuration = configuration
        today = LocalDate.today(date)
        list = snapshot.list(configuration.listID)
        selection = WidgetSelection.make(list, view: configuration.view, filter: configuration.filterID, today: today, hidden: hidden)
    }

    var title: String {
        switch configuration.view {
        case .today: return String(localized: "Today")
        case .upcoming: return String(localized: "Upcoming")
        case .inbox: return String(localized: "Inbox")
        case .project:
            guard let id = configuration.filterID, id != list?.inbox else { return String(localized: "Inbox") }
            return list?.projects.first { $0.id == id }?.name ?? String(localized: "Project")
        case .label:
            return configuration.filterID.flatMap { id in list?.labels.first { $0.id == id }.map { "@" + $0.name } } ?? String(localized: "Label")
        }
    }

    /// The number of the widget: on Today what is due (overdue and today), else the tasks of the view.
    var count: Int {
        configuration.view == .today ? selection.overdue + selection.today : selection.tasks.count
    }

    var link: URL {
        WidgetLink.view(configuration.view, filter: configuration.filterID, list: list?.id)
    }
}

/// The widget of tasks in every size: the home screen (small, medium, large; StandBy) and the lock screen (circular, rectangular, inline).
struct TasksWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: TasksEntry
    /// The app's gallery of widgets (screenshots) draws a size outside WidgetKit.
    var forcedFamily: WidgetFamily?

    private var family: WidgetFamily { forcedFamily ?? environmentFamily }

    var body: some View {
        content
            .widgetURL(entry.link)
            .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "checklist")
                        .font(.caption)
                    Text(entry.count, format: .number)
                        .font(.title3.weight(.semibold))
                        .minimumScaleFactor(0.6)
                }
            }
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(entry.title) · \(entry.count)")
                    .font(.headline)
                    .widgetAccentable()
                if entry.selection.tasks.isEmpty {
                    Text(emptyText)
                        .font(.caption)
                } else {
                    ForEach(entry.selection.tasks.prefix(2)) { task in
                        HStack(spacing: 4) {
                            if let time = task.time, task.due == entry.today {
                                Text(time.text).monospacedDigit()
                            }
                            Text(task.content)
                        }
                        .font(.caption)
                        .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryInline:
            if let next = entry.selection.tasks.first {
                Label(next.time.map { "\(entry.count) · \($0.text) \(next.content)" } ?? "\(entry.count) · \(next.content)", systemImage: "checklist")
            } else {
                Label(emptyText, systemImage: "checkmark.circle")
            }
        default:
            board
        }
    }

    private var rows: Int {
        switch family {
        case .systemSmall: return 3
        case .systemMedium: return 3
        case .systemLarge: return 8
        case .systemExtraLarge: return 8
        default: return 3
        }
    }

    private var emptyText: String {
        if entry.list == nil {
            return String(localized: "Open MatDo to start a list.")
        }

        return entry.configuration.view == .today ? String(localized: "Nothing due today.") : String(localized: "No tasks.")
    }

    private var board: some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 6) {
            header
            if entry.selection.tasks.isEmpty {
                Spacer(minLength: 0)
                Label(emptyText, systemImage: entry.list == nil ? "iphone" : "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(entry.selection.tasks.prefix(rows)) { task in
                    WidgetTaskRow(task: task, list: entry.list?.id ?? "", today: entry.today, now: entry.date, compact: family == .systemSmall)
                }

                Spacer(minLength: 0)
                let more = entry.selection.tasks.count - rows
                if more > 0 && family != .systemSmall && family != .systemMedium {
                    Text("+ \(more) more")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(entry.title)
                .font(family == .systemSmall ? .subheadline.weight(.semibold) : .headline)
                .foregroundStyle(MatTheme.doRedText)
                .lineLimit(1)
                .layoutPriority(1)
            if family != .systemSmall, let list = entry.list {
                Text(list.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
            if entry.configuration.view == .today && entry.selection.overdue > 0 {
                Text("\(entry.selection.overdue) overdue")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetColors.priority(1))
                    .lineLimit(1)
            }

            Text(entry.count, format: .number)
                .font(family == .systemSmall ? .title2.weight(.bold) : .title3.weight(.bold))
                .monospacedDigit()
        }
    }
}

/// A task: the check (the colour of its priority, a tap checks it off in the widget), the title, its time or day.
struct WidgetTaskRow: View {
    let task: WidgetTask
    let list: String
    let today: LocalDate
    let now: Date
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Button(intent: CompleteTaskIntent(list: list, task: task)) {
                Image(systemName: task.recurring ? "arrow.triangle.2.circlepath.circle" : "circle")
                    .font(compact ? .body : .title3)
                    .foregroundStyle(WidgetColors.priority(task.priority))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Complete \(task.content)"))

            if compact {
                title
            } else {
                Link(destination: WidgetLink.url("task", task.id, list: list)) {
                    HStack(spacing: 6) {
                        title
                        Spacer(minLength: 4)
                        if let when {
                            Text(when)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(isLate ? WidgetColors.priority(1) : .secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var title: some View {
        Text(task.content)
            .font(compact ? .caption : .subheadline)
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Overdue, or today past its time.
    private var isLate: Bool {
        guard let due = task.due else { return false }
        if due < today { return true }
        if due == today, let time = task.time {
            return LocalTime.now(now).minutes > time.minutes
        }

        return false
    }

    private var when: String? {
        guard let due = task.due else { return nil }
        if due == today {
            return task.time?.text
        }

        let date = due.date(time: task.time)
        if due < today || due > today.adding(days: 6) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }

        let day = date.formatted(.dateTime.weekday(.abbreviated))
        return task.time.map { "\(day) \($0.text)" } ?? day
    }
}

enum WidgetColors {
    /// MatDo's colours of the priorities (as the app's `PriorityColor`).
    static func priority(_ priority: Int) -> Color {
        switch priority {
        case 1: return Color(light: 0xD1242F, dark: 0xFF6B6B)
        case 2: return Color(light: 0xC26A00, dark: 0xFFB347)
        case 3: return Color(light: 0x1F6FEB, dark: 0x6CB6FF)
        default: return .secondary
        }
    }
}

/// The widget "Add task": one tap opens the quick add.
struct QuickAddWidgetView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    var forcedFamily: WidgetFamily?

    private var family: WidgetFamily { forcedFamily ?? environmentFamily }

    var body: some View {
        content
            .widgetURL(WidgetLink.url("add", list: nil))
            .containerBackground(for: .widget) { family == .systemSmall ? MatTheme.doRed : Color.clear }
    }

    @ViewBuilder
    private var content: some View {
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "plus")
                    .font(.title2.weight(.semibold))
            }
            .accessibilityLabel(String(localized: "Add task"))
        } else {
            VStack(alignment: .leading) {
                Image(systemName: "checklist")
                    .font(.title2)
                Spacer()
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 40))
                Text("Add task")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

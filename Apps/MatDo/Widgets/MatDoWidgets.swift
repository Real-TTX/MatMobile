import AppIntents
import SwiftUI
import WidgetKit

/// MatDo's widgets: the tasks of a list (home screen, StandBy, lock screen), "Add task", and the controls of Control Center and the lock screen.
/// They read only the snapshot the app writes into the app group (`WidgetFeed`) – no network, no list files.
@main
struct MatDoWidgets: WidgetBundle {
    var body: some Widget {
        TasksWidget()
        QuickAddWidget()
        AddTaskControl()
        TodayControl()
    }
}

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetFeed.tasksKind, intent: TaskListConfiguration.self, provider: TasksProvider()) { entry in
            TasksWidgetView(entry: entry)
        }
        .configurationDisplayName("Tasks")
        .description("Today, upcoming, the inbox, a project or a label – check a task off right here.")
        // extra large: only on the iPad
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

/// The entries of a widget: now, at every time of a task today still to come (it turns late), and at midnight (another day).
struct TasksProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TasksEntry {
        TasksEntry(date: Date(), configuration: TaskListConfiguration(view: .today), snapshot: Self.sample, hidden: [])
    }

    func snapshot(for configuration: TaskListConfiguration, in context: Context) async -> TasksEntry {
        let snapshot = WidgetFeed.read()
        return TasksEntry(date: Date(), configuration: configuration, snapshot: snapshot.lists.isEmpty && context.isPreview ? Self.sample : snapshot,
                          hidden: WidgetFeed.hiddenTasks())
    }

    func timeline(for configuration: TaskListConfiguration, in context: Context) async -> Timeline<TasksEntry> {
        let now = Date()
        let snapshot = WidgetFeed.read()
        let hidden = WidgetFeed.hiddenTasks()
        let calendar = Calendar.current
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let today = LocalDate.today(now)
        let list = snapshot.list(configuration.listID)
        let times = Set((list?.tasks ?? []).filter { $0.due == today && !hidden.contains($0.id) }.compactMap(\.time))
            .map { today.date(time: $0).addingTimeInterval(60) }
            .filter { $0 > now && $0 < midnight }
            .sorted()
            .prefix(24)
        let dates = [now] + times + [midnight]
        let entries = dates.map { TasksEntry(date: $0, configuration: configuration, snapshot: snapshot, hidden: hidden) }
        return Timeline(entries: entries, policy: .after(midnight))
    }

    /// The gallery of widgets before a list exists.
    static var sample: WidgetSnapshot {
        let today = LocalDate.today()
        let tasks = [
            WidgetTask(id: "1", content: String(localized: "Call the dentist"), due: today, time: LocalTime(9, 30), priority: 1),
            WidgetTask(id: "2", content: String(localized: "Water the plants"), due: today, time: LocalTime(18, 0), priority: 2, recurring: true),
            WidgetTask(id: "3", content: String(localized: "Buy milk"), due: today, priority: 4),
        ]
        return WidgetSnapshot(current: "sample", lists: [WidgetList(id: "sample", name: "MatDo", kind: "local", inbox: "inbox", tasks: tasks)])
    }
}

struct QuickAddWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetFeed.quickAddKind, provider: QuickAddProvider()) { _ in
            QuickAddWidgetView()
        }
        .configurationDisplayName("Add task")
        .description("Opens the quick add.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct QuickAddEntry: TimelineEntry {
    let date: Date
}

struct QuickAddProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickAddEntry { QuickAddEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (QuickAddEntry) -> Void) { completion(QuickAddEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickAddEntry>) -> Void) {
        completion(Timeline(entries: [QuickAddEntry(date: Date())], policy: .never))
    }
}

/// Control Center and the lock screen: "Add task" opens the quick add.
struct AddTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "info.schmoldt.matdo.control.add") {
            ControlWidgetButton(action: OpenQuickAddIntent()) {
                Label("Add task", systemImage: "plus.circle")
            }
        }
        .displayName("Add task")
        .description("Opens MatDo's quick add.")
    }
}

/// Control Center and the lock screen: "Today" opens MatDo on Today.
struct TodayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "info.schmoldt.matdo.control.today") {
            ControlWidgetButton(action: OpenTodayIntent()) {
                Label("Today", systemImage: "star")
            }
        }
        .displayName("Today")
        .description("Opens MatDo on Today.")
    }
}

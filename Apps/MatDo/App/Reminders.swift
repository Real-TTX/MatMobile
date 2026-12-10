import Foundation
import UserNotifications

/// The reminders of the tasks with a time (local notifications, the nearest 60 of every list – iOS keeps 64), with the actions Erledigt and Morgen –
/// at the time or 10/30/60 minutes before (as MatDo's Einstellungen › Benachrichtigungen) –, the daily overview at a time of the person's (the next
/// 7 days, each with what is due then), and the number on the icon: the tasks due today and overdue (only when the person switched it on). The settings
/// are this iPhone's (MatDo keeps those of its web push for itself).
@MainActor
final class Reminders {
    static let shared = Reminders()

    static let category = "task"
    static let doneAction = "done"
    static let tomorrowAction = "tomorrow"
    private static let prefix = "task."
    private static let digestPrefix = "digest."
    private static let limit = 60

    /// Minutes before the time of a task (0 = at the time).
    static let leadChoices = [0, 10, 30, 60]

    private var pending: Task<Void, Never>?

    static var enabled: Bool {
        get { AppGroup.defaults.object(forKey: "reminders.enabled") as? Bool ?? true }
        set { AppGroup.defaults.set(newValue, forKey: "reminders.enabled") }
    }

    static var minutesBefore: Int {
        get { AppGroup.defaults.integer(forKey: "reminders.minutesBefore") }
        set { AppGroup.defaults.set(newValue, forKey: "reminders.minutesBefore") }
    }

    /// The daily overview (MatDo's "Tagesübersicht").
    static var digest: Bool {
        get { AppGroup.defaults.bool(forKey: "reminders.digest") }
        set { AppGroup.defaults.set(newValue, forKey: "reminders.digest") }
    }

    /// Its time, minutes after midnight (8:00 as MatDo).
    static var digestTime: LocalTime {
        get {
            let minutes = (AppGroup.defaults.object(forKey: "reminders.digestTime") as? Int ?? 8 * 60).clamped(0, 24 * 60 - 1)
            return LocalTime(minutes / 60, minutes % 60) ?? LocalTime(8, 0)!
        }
        set { AppGroup.defaults.set(newValue.minutes, forKey: "reminders.digestTime") }
    }

    static var badge: Bool {
        get { AppGroup.defaults.bool(forKey: "reminders.iconNumber") }
        set { AppGroup.defaults.set(newValue, forKey: "reminders.iconNumber") }
    }

    static func registerCategories() {
        let done = UNNotificationAction(identifier: doneAction, title: String(localized: "Mark done"), options: [])
        let tomorrow = UNNotificationAction(identifier: tomorrowAction, title: String(localized: "Tomorrow"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [done, tomorrow], intentIdentifiers: [])])
    }

    /// Asks once whether MatDo may remind (the question of the system).
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }

        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    /// Plans again a moment after the last change (a check-off, a sync).
    func scheduleSoon() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            schedule()
        }
    }

    /// The reminders of every list, planned again.
    func schedule() {
        let center = UNUserNotificationCenter.current()
        let stores = Array(AppModel.shared.stores.values)
        let now = Date()
        let today = LocalDate.today()
        var requests: [UNNotificationRequest] = []
        var dueToday = 0
        for store in stores {
            for task in store.data.tasks.values where !task.isCompleted {
                if let due = task.dueDate, due <= today {
                    dueToday += 1
                }

                guard Self.enabled, let due = task.dueDate, let time = task.dueTime else { continue }
                let moment = due.date(time: time).addingTimeInterval(-Double(Self.minutesBefore) * 60)
                guard moment > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = task.content
                content.body = [store.index.projectsByID[task.projectId ?? ""].map { $0.isInbox ? String(localized: "Inbox") : $0.name }, DayText.time(time)]
                    .compactMap { $0 }.joined(separator: " · ")
                content.sound = .default
                content.categoryIdentifier = Self.category
                content.threadIdentifier = store.connection.id
                content.userInfo = ["connection": store.connection.id, "task": task.id]
                var parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: moment)
                parts.second = 0
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                requests.append(UNNotificationRequest(identifier: "\(Self.prefix)\(store.connection.id).\(task.id).\(due.iso)T\(time.text).\(task.revision)", content: content, trigger: trigger))
            }
        }

        // the daily overview: one for each of the next 7 days with what is due then (overdue included), none for an empty day
        if Self.digest {
            let open = stores.flatMap { store in store.data.tasks.values.filter { !$0.isCompleted && $0.dueDate != nil } }
            for offset in 0..<7 {
                let day = today.adding(days: offset)
                let moment = day.date(time: Self.digestTime)
                guard moment > now else { continue }
                let due = open.filter { $0.dueDate! <= day }.sorted(by: ListIndex.byDue)
                guard !due.isEmpty else { continue }
                let content = UNMutableNotificationContent()
                content.title = String(localized: "Today in MatDo")
                content.body = String(localized: "\(due.count) tasks") + ": " + due.prefix(4).map(\.content).joined(separator: ", ") + (due.count > 4 ? " …" : "")
                content.sound = .default
                content.threadIdentifier = "digest"
                var parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: moment)
                parts.second = 0
                requests.append(UNNotificationRequest(identifier: "\(Self.digestPrefix)\(day.iso).\(due.count).\(due.prefix(4).map(\.id).joined(separator: ","))",
                                                      content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }

        requests.sort { a, b in
            let x = (a.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantFuture
            let y = (b.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantFuture
            return x < y
        }

        let chosen = Array(requests.prefix(Self.limit))
        let badgeCount = Self.badge ? dueToday : 0
        Task {
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) || $0.hasPrefix(Self.digestPrefix) }
            let keep = Set(chosen.map(\.identifier))
            center.removePendingNotificationRequests(withIdentifiers: old.filter { !keep.contains($0) })
            let existing = Set(old)
            for request in chosen where !existing.contains(request.identifier) {
                try? await center.add(request)
            }

            try? await center.setBadgeCount(badgeCount)
        }
    }
}

import Foundation

/// How a project is shown (ThixDo `docs/FORMAT.md` › Project, the field `view`; MatDo `Project.View`): the list, the board (Kanban: a column per
/// section) or the calendar. The project's, not this iPhone's – every device and every member of a MatDo team sees the same; a view of a newer
/// client stays in the record and shows as the list here.
enum ProjectLayout: String, CaseIterable, Identifiable, Sendable {
    case list
    case board
    case calendar

    var id: String { rawValue }

    static func of(_ raw: String?) -> ProjectLayout {
        raw.flatMap(ProjectLayout.init(rawValue:)) ?? .list
    }

    var title: String {
        switch self {
        case .list: return String(localized: "List")
        case .board: return String(localized: "Board")
        case .calendar: return String(localized: "Calendar")
        }
    }

    var icon: String {
        switch self {
        case .list: return "list.bullet"
        case .board: return "rectangle.split.3x1"
        case .calendar: return "calendar"
        }
    }
}

extension DoProject {
    /// The view of the project (`view`); see `ProjectLayout`.
    var layout: ProjectLayout { ProjectLayout.of(string("view")) }
}

/// A task on a day of the calendar: the task on its due date, or a later date of a repeating task (shown, never moved).
struct CalendarItem: Identifiable, Sendable {
    let task: DoTask
    let date: LocalDate
    let occurrence: Bool

    var id: String { "\(task.id)|\(date.iso)" }
}

/// A day of the calendar with its tasks (time first, then priority and order).
struct CalendarDay: Identifiable, Sendable {
    let date: LocalDate
    let inPeriod: Bool
    let isToday: Bool
    let items: [CalendarItem]

    var id: String { date.iso }
}

/// The calendar of a project – a PORT of MatDo's `Services/ProjectCalendar.cs` (ThixDo `ThixDo.Core/Business/ProjectCalendar.cs`; change all three):
/// a month (the weeks that hold it, Monday first) or a week; the later dates of a repeating task rolled forward by its rule until its end, none for a
/// rule that counts from the check-off.
enum ProjectCalendar {
    enum Mode: String, Sendable {
        case month
        case week
    }

    /// At most this many later dates of one task in a period.
    static let maxOccurrences = 62

    static func range(_ mode: Mode, _ anchor: LocalDate) -> (from: LocalDate, to: LocalDate) {
        if mode == .week {
            return (anchor.monday, anchor.monday.adding(days: 6))
        }

        let first = anchor.firstOfMonth
        let last = first.adding(days: first.daysInMonth - 1)
        return (first.monday, last.monday.adding(days: 6))
    }

    /// The day the previous or next page shows: a week away, or the first of the month before or after.
    static func step(_ mode: Mode, _ anchor: LocalDate, by: Int) -> LocalDate {
        mode == .week ? anchor.adding(days: 7 * by) : anchor.firstOfMonth.adding(months: by)
    }

    /// The ISO 8601 number of the week of a day (the week of its Thursday).
    static func weekNumber(_ day: LocalDate) -> Int {
        let thursday = day.adding(days: 4 - day.isoWeekday)
        let firstOfYear = LocalDate(thursday.year, 1, 1)!
        return (thursday.dayNumber - firstOfYear.dayNumber) / 7 + 1
    }

    /// The later dates of a repeating task in [from, to] after its due date.
    static func occurrences(_ rule: String?, due: LocalDate?, from: LocalDate, to: LocalDate) -> [LocalDate] {
        guard let r = Recurrence.parse(rule), let due, !r.fromDone, due <= to else {
            return []
        }

        var result: [LocalDate] = []
        var at = due
        for _ in 0..<2000 where result.count < maxOccurrences {
            let next = Recurrence.next(r, from: at, notBefore: at)
            if next <= at || next > to || r.until.map({ next > $0 }) == true {
                break
            }

            if next >= from {
                result.append(next)
            }

            at = next
        }

        return result
    }

    /// The days of the period with their tasks: each open task with a date on its day, and the later dates of the repeating ones.
    static func days(_ mode: Mode, anchor: LocalDate, today: LocalDate, tasks: [DoTask]) -> [CalendarDay] {
        let (from, to) = range(mode, anchor)
        var byDay: [LocalDate: [CalendarItem]] = [:]
        for task in tasks {
            guard let due = task.dueDate else { continue }
            if due >= from && due <= to {
                byDay[due, default: []].append(CalendarItem(task: task, date: due, occurrence: false))
            }

            for date in occurrences(task.recurrence, due: due, from: from, to: to) {
                byDay[date, default: []].append(CalendarItem(task: task, date: date, occurrence: true))
            }
        }

        var days: [CalendarDay] = []
        var day = from
        while day <= to {
            let items = (byDay[day] ?? []).sorted(by: order)
            days.append(CalendarDay(date: day, inPeriod: mode == .week || day.month == anchor.month, isToday: day == today, items: items))
            day = day.adding(days: 1)
        }

        return days
    }

    private static func order(_ a: CalendarItem, _ b: CalendarItem) -> Bool {
        switch (a.task.dueTime, b.task.dueTime) {
        case let (x?, y?) where x != y: return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: break
        }

        if a.task.priority != b.task.priority {
            return a.task.priority < b.task.priority
        }

        return a.task.sortOrder != b.task.sortOrder ? a.task.sortOrder < b.task.sortOrder : a.task.id < b.task.id
    }
}

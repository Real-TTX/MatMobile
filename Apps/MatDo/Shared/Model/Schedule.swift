import Foundation
import MatKit

/// The date of a task as the schedule sheet edits it: the day, the time of day and the repetition (MatDo's rule).
struct DueValue: Equatable {
    var date: LocalDate?
    var time: LocalTime?
    var rule: String?

    init(date: LocalDate? = nil, time: LocalTime? = nil, rule: String? = nil) {
        self.date = date
        self.time = time
        self.rule = rule
    }

    init(_ task: DoTask) {
        self.init(date: task.dueDate, time: task.dueTime, rule: task.recurrence)
    }
}

/// Scheduling a task, as MatDo's panel of a date (`_DuePop` + `pick.js`) and Todoist: the quick days, what a choice changes.
enum Schedule {
    enum Quick: String, CaseIterable {
        case today, tomorrow, laterThisWeek, weekend, nextWeek

        var icon: String {
            switch self {
            case .today: return "star"
            case .tomorrow: return "sun.max"
            case .laterThisWeek: return "calendar.day.timeline.right"
            case .weekend: return "sofa"
            case .nextWeek: return "arrow.right.circle"
            }
        }
    }

    struct QuickDay: Hashable {
        let quick: Quick
        let date: LocalDate
    }

    /// The quick days with the day each one means today: today, tomorrow, later this week (two days on, Monday to Wednesday), the weekend (Saturday;
    /// on Saturday and Sunday today, as MatDo), next week (the next Monday). Later this week and the weekend are left out when they fall on a day
    /// already offered above them.
    static func quickDays(today: LocalDate) -> [QuickDay] {
        var out = [QuickDay(quick: .today, date: today), QuickDay(quick: .tomorrow, date: today.adding(days: 1))]
        if today.isoWeekday <= 3 {
            out.append(QuickDay(quick: .laterThisWeek, date: today.adding(days: 2)))
        }

        let weekend = today.isoWeekday >= 6 ? today : today.adding(days: 6 - today.isoWeekday)
        if !out.contains(where: { $0.date == weekend }) {
            out.append(QuickDay(quick: .weekend, date: weekend))
        }

        out.append(QuickDay(quick: .nextWeek, date: today.adding(days: 8 - today.isoWeekday)))
        return out
    }

    /// The value after a choice of the sheet. A new day keeps the time and the repetition (a repeating task moves only this occurrence); no day
    /// clears the time and the repetition (MatDo's `SetDueAsync`). A repetition chosen anew starts on its first day on or after the day (today
    /// without one); one left as it was never moves the day.
    static func resolve(_ chosen: DueValue, was original: DueValue, today: LocalDate) -> DueValue {
        guard chosen.date != nil || chosen.rule != nil else {
            return DueValue()
        }

        var value = chosen
        if let rule = chosen.rule, rule != original.rule {
            value.date = Recurrence.firstOnOrAfter(rule, chosen.date ?? today)
        } else if value.date == nil {
            value.date = today
        }

        return value
    }

    /// Several tasks moved at once (Heute › Überfällig › "Verschieben"): each takes the chosen day and keeps its own time and repetition (a repeating
    /// task moves only this occurrence); no day clears the date, the time and the repetition – as the sheet does for one task.
    static func moved(_ task: DoTask, to date: LocalDate?) -> DueValue {
        guard let date else {
            return DueValue()
        }

        return DueValue(date: date, time: task.dueTime, rule: task.recurrence)
    }

    /// The fields of the task that change (`null` clears) – for `ListStore.update`, a `PATCH` of MatDo: `dueDate`, `dueTime`, `recurrence`,
    /// `recurrenceText` (the words of a new rule; MatDo's name of it).
    static func changes(_ task: DoTask, to value: DueValue) -> [String: JSONValue] {
        var next = task
        next.dueDate = value.date
        next.dueTime = value.date == nil ? nil : value.time
        next.recurrence = value.date == nil ? nil : value.rule
        if next.recurrence != task.recurrence {
            next.recurrenceText = next.recurrence.map { RecurrenceText.describe($0) }
        }

        var changes: [String: JSONValue] = [:]
        for key in ["dueDate", "dueTime", "recurrence", "recurrenceText"] {
            let new = next.fields[key] ?? .null
            if new != (task.fields[key] ?? .null) {
                changes[key] = new
            }
        }

        return changes
    }
}

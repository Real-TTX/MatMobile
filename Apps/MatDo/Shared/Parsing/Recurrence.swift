import Foundation

/// The rules of repeating tasks – a port of MatDo's `Services/Recurrence.cs` (change both; the tests carry MatDo's cases). A rule is a short text: a
/// pattern, then options after `;`:
/// - `d:1` every day, `d:3` every 3 days, `wd` every working day (Monday to Friday)
/// - `w:1` every week, `w:2:1` every other week on Monday, `w:1:1,4` every Monday and Thursday (1 = Monday … 7 = Sunday)
/// - `m:1` every month, `m:1:15` on the 15th, `m:1:L` on the last day, `m:1:1x1` on the first Monday, `m:1:Lx5` on the last Friday
/// - `y:1` every year
/// - options: `;c` counted from the day it is checked off, `;u=2026-12-31` until that day
///
/// Checking off a repeating task moves its due date to the next occurrence instead of completing it; after the end date it is completed.
enum Recurrence {
    struct Rule: Equatable, Sendable, CustomStringConvertible {
        /// `d`, `w`, `m`, `y`, or `x` for working days.
        var kind: Character
        var every: Int
        var days: [Int] = []
        var monthDay: Int?
        var lastDay = false
        /// 1 … 4, or -1 for the last one.
        var nth: Int?
        var nthDay: Int?
        var until: LocalDate?
        var fromDone = false

        var description: String {
            var text: String
            switch kind {
            case "x":
                text = "wd"
            case "w" where !days.isEmpty:
                text = "w:\(every):" + days.map(String.init).joined(separator: ",")
            case "m" where lastDay:
                text = "m:\(every):L"
            case "m" where nth != nil:
                text = "m:\(every):\(nth == -1 ? "L" : String(nth!))x\(nthDay ?? 1)"
            case "m" where monthDay != nil:
                text = "m:\(every):\(monthDay!)"
            default:
                text = "\(kind):\(every)"
            }

            if fromDone {
                text += ";c"
            }

            if let until {
                text += ";u=" + until.iso
            }

            return text
        }

        /// A rule bound to weekdays or days of the month (its first day is looked for).
        var isBound: Bool {
            kind == "x" || !days.isEmpty || monthDay != nil || lastDay || nth != nil
        }
    }

    /// The rule of a text, or nil when it is none.
    static func parse(_ text: String?) -> Rule? {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty, text.count <= 60 else {
            return nil
        }

        let options = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var until: LocalDate?
        var fromDone = false
        for option in options.dropFirst() {
            if option == "c" {
                fromDone = true
            } else if option.hasPrefix("u="), let date = LocalDate(iso: String(option.dropFirst(2))), option.count == 12 {
                until = date
            } else {
                return nil
            }
        }

        let parts = options[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts[0] == "wd" {
            return parts.count == 1 ? Rule(kind: "x", every: 1, until: until, fromDone: fromDone) : nil
        }

        guard (2...3).contains(parts.count), parts[0].count == 1, "dwmy".contains(parts[0]), let n = digits(parts[1]), (1...3650).contains(n) else {
            return nil
        }

        let kind = Character(parts[0])
        if parts.count == 2 {
            return Rule(kind: kind, every: n, until: until, fromDone: fromDone)
        }

        let extra = parts[2]
        if kind == "w" {
            var days = Set<Int>()
            for part in extra.split(separator: ",", omittingEmptySubsequences: false) {
                guard let day = digits(String(part)), (1...7).contains(day) else {
                    return nil
                }

                days.insert(day)
            }

            return Rule(kind: kind, every: n, days: days.sorted(), until: until, fromDone: fromDone)
        }

        guard kind == "m" else {
            return nil
        }

        if extra == "L" {
            return Rule(kind: kind, every: n, lastDay: true, until: until, fromDone: fromDone)
        }

        if let x = extra.firstIndex(of: "x"), x > extra.startIndex {
            let head = String(extra[..<x])
            let tail = String(extra[extra.index(after: x)...])
            let nth: Int? = head == "L" ? -1 : digits(head).flatMap { (1...4).contains($0) ? $0 : nil }
            guard let nth, let dow = digits(tail), (1...7).contains(dow) else {
                return nil
            }

            return Rule(kind: kind, every: n, nth: nth, nthDay: dow, until: until, fromDone: fromDone)
        }

        guard let day = digits(extra), (1...31).contains(day) else {
            return nil
        }

        return Rule(kind: kind, every: n, monthDay: day, until: until, fromDone: fromDone)
    }

    /// Digits only (`NumberStyles.None`: no sign, no space).
    private static func digits(_ text: String) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }

        return Int(text)
    }

    static func isValid(_ rule: String?) -> Bool {
        parse(rule) != nil
    }

    /// The first occurrence after `from` that is also after `notBefore` (an overdue task jumps into the future). The end date is not looked at here.
    static func next(_ rule: String, from: LocalDate, notBefore: LocalDate) -> LocalDate? {
        parse(rule).map { next($0, from: from, notBefore: notBefore) }
    }

    static func next(_ r: Rule, from: LocalDate, notBefore: LocalDate) -> LocalDate {
        let limit = max(from, notBefore)
        switch r.kind {
        case "x":
            var d = limit.adding(days: 1)
            while d.isWeekend {
                d = d.adding(days: 1)
            }

            return d
        case "d":
            return step(from, limit) { $0.adding(days: r.every) }
        case "w" where !r.days.isEmpty:
            return nextInWeeks(r, from: from, limit: limit)
        case "w":
            return step(from, limit) { $0.adding(days: 7 * r.every) }
        case "m" where r.monthDay != nil || r.lastDay || r.nth != nil:
            var month = from.firstOfMonth
            for _ in 0..<2400 {
                let candidate = inMonth(r, month)
                if candidate > limit {
                    return candidate
                }

                month = month.adding(months: r.every)
            }

            return limit.adding(days: 1)
        case "m":
            return stepMonths(from, limit, r.every)
        default:
            return stepMonths(from, limit, 12 * r.every)
        }
    }

    /// The date a repeating task moves to when it is checked off on `today`: from its due date, or from today when the rule counts from the check-off;
    /// nil when that is after the end date (done for good) or the rule is none.
    static func nextDue(_ rule: String?, due: LocalDate?, today: LocalDate) -> LocalDate? {
        guard let r = parse(rule) else {
            return nil
        }

        let from = r.fromDone || due == nil ? today : due!
        let next = next(r, from: from, notBefore: today)
        if let until = r.until, next > until {
            return nil
        }

        return next
    }

    /// The first day on or after `start` that fits the rule (a rule bound to weekdays or days of the month), or the start itself.
    static func firstOnOrAfter(_ rule: String, _ start: LocalDate) -> LocalDate {
        guard let r = parse(rule), r.isBound else {
            return start
        }

        if r.kind == "m" {
            let month = start.firstOfMonth
            let first = inMonth(r, month)
            return first >= start ? first : inMonth(r, month.adding(months: 1))
        }

        var d = start
        while r.kind == "x" ? d.isWeekend : !r.days.contains(d.isoWeekday) {
            d = d.adding(days: 1)
        }

        return d
    }

    static func until(_ rule: String?) -> LocalDate? {
        parse(rule)?.until
    }

    // the weekdays of the rule, in the weeks n apart from the week of the first of them on or after the due date
    private static func nextInWeeks(_ r: Rule, from: LocalDate, limit: LocalDate) -> LocalDate {
        var first = from
        while !r.days.contains(first.isoWeekday) {
            first = first.adding(days: 1)
        }

        let anchor = first.monday
        var d = limit.adding(days: 1)
        for _ in 0..<(7 * r.every + 7) {
            let weeks = (d.monday.dayNumber - anchor.dayNumber) / 7
            if weeks >= 0 && weeks % r.every == 0 && r.days.contains(d.isoWeekday) {
                return d
            }

            d = d.adding(days: 1)
        }

        return limit.adding(days: 1)
    }

    // the day of the rule in a month: the n-th day (or the last one when the month is shorter), the last day, the first … fourth or the last weekday
    private static func inMonth(_ r: Rule, _ month: LocalDate) -> LocalDate {
        let days = month.daysInMonth
        if r.lastDay {
            return month.adding(days: days - 1)
        }

        if let nth = r.nth, let dow = r.nthDay {
            if nth == -1 {
                let last = month.adding(days: days - 1)
                return last.adding(days: -((last.isoWeekday - dow + 7) % 7))
            }

            return month.adding(days: (dow - month.isoWeekday + 7) % 7 + 7 * (nth - 1))
        }

        return month.adding(days: min(r.monthDay ?? 1, days) - 1)
    }

    private static func step(_ from: LocalDate, _ limit: LocalDate, _ next: (LocalDate) -> LocalDate) -> LocalDate {
        var d = next(from)
        var i = 0
        while d <= limit && i < 100_000 {
            d = next(d)
            i += 1
        }

        return d
    }

    /// Months keep the day of the first date (the 31st becomes the last day of a shorter month, and comes back in a long one).
    private static func stepMonths(_ from: LocalDate, _ limit: LocalDate, _ months: Int) -> LocalDate {
        for k in 1..<100_000 {
            let d = from.adding(months: months * k)
            if d > limit {
                return d
            }
        }

        return from.adding(months: months)
    }

    /// The days of a month a monthly rule can take from a date (the part after `m:n:`): the same day, the same weekday of the week of the month (1st …
    /// 4th), the last such weekday when the date is in the last week of its month, and the last day.
    static func monthParts(_ due: LocalDate) -> [String] {
        let dow = due.isoWeekday
        var parts = [String(due.day)]
        if due.day <= 28 {
            parts.append("\((due.day - 1) / 7 + 1)x\(dow)")
        }

        if due.day + 7 > due.daysInMonth {
            parts.append("Lx\(dow)")
        }

        parts.append("L")
        return parts
    }

    /// The choices of the date picker for a date: MatDo's presets.
    static func presets(_ due: LocalDate) -> [String] {
        let dow = due.isoWeekday
        return ["d:1", "wd", "w:1:\(dow)", "w:2:\(dow)", "m:1:\(due.day)", "m:1:L", "y:1"]
    }
}

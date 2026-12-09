import Foundation

/// A day without a zone (`yyyy-MM-dd`): the dates of tasks are "floating", the person's day (like MatDo's `DateOnly`). Pure arithmetic on the
/// proleptic Gregorian calendar – the parser and the repetition never ask a `Calendar`, so they read the same as MatDo's C#.
struct LocalDate: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    /// Nil when the day does not exist (31 April).
    init?(_ year: Int, _ month: Int, _ day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1, day <= LocalDate.daysIn(year: year, month: month) else {
            return nil
        }

        self.year = year
        self.month = month
        self.day = day
    }

    private init(unchecked year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// Days since 0001-01-01 (as .NET's `DayNumber`).
    var dayNumber: Int {
        // days from civil (Howard Hinnant), shifted to 0001-01-01 = 0
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 306
    }

    init(dayNumber: Int) {
        let z = dayNumber + 306
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        self.init(unchecked: yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    static func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    static func daysIn(year: Int, month: Int) -> Int {
        switch month {
        case 2: return isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    var daysInMonth: Int { Self.daysIn(year: year, month: month) }

    func adding(days: Int) -> LocalDate {
        LocalDate(dayNumber: dayNumber + days)
    }

    /// As .NET's `AddMonths`: the day is kept, or the last day of a shorter month.
    func adding(months: Int) -> LocalDate {
        let index = year * 12 + (month - 1) + months
        let y = index / 12
        let m = index % 12 + 1
        return LocalDate(unchecked: y, m, min(day, Self.daysIn(year: y, month: m)))
    }

    func adding(years: Int) -> LocalDate {
        adding(months: 12 * years)
    }

    /// 0 = Sunday … 6 = Saturday (.NET's `DayOfWeek`).
    var weekday: Int {
        // 0001-01-01 was a Monday
        (dayNumber + 1) % 7
    }

    /// 1 = Monday … 7 = Sunday (ISO 8601, MatDo's rules).
    var isoWeekday: Int {
        weekday == 0 ? 7 : weekday
    }

    var isWeekend: Bool { weekday == 0 || weekday == 6 }

    /// The first day of its month.
    var firstOfMonth: LocalDate { LocalDate(unchecked: year, month, 1) }

    /// The Monday of its week.
    var monday: LocalDate { adding(days: -(isoWeekday - 1)) }

    /// `2026-12-09`.
    var iso: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    var description: String { iso }

    /// Reads `yyyy-MM-dd` (also the start of a moment `2026-12-09T…`).
    init?(iso text: String) {
        let parts = text.prefix(10).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
            return nil
        }

        self.init(y, m, d)
    }

    static func < (a: LocalDate, b: LocalDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    // MARK: the device's day

    /// Today in the zone of the device.
    static func today(_ now: Date = Date(), calendar: Calendar = .current) -> LocalDate {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return LocalDate(parts.year ?? 2000, parts.month ?? 1, parts.day ?? 1) ?? LocalDate(unchecked: 2000, 1, 1)
    }

    /// The start of the day in the zone of the device (for formatters and pickers).
    func date(calendar: Calendar = .current, time: LocalTime? = nil) -> Date {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.hour = time?.hour ?? 0
        parts.minute = time?.minute ?? 0
        return calendar.date(from: parts) ?? Date()
    }

    init(_ date: Date, calendar: Calendar = .current) {
        self = LocalDate.today(date, calendar: calendar)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(iso)
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let date = LocalDate(iso: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a date: \(text)"))
        }

        self = date
    }
}

/// A time of day without a zone (`HH:mm`).
struct LocalTime: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    let hour: Int
    let minute: Int

    init?(_ hour: Int, _ minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else {
            return nil
        }

        self.hour = hour
        self.minute = minute
    }

    /// Reads `HH:mm` (and `HH:mm:ss`).
    init?(text: String) {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else {
            return nil
        }

        self.init(h, m)
    }

    var minutes: Int { hour * 60 + minute }

    var text: String { String(format: "%02d:%02d", hour, minute) }

    var description: String { text }

    static func < (a: LocalTime, b: LocalTime) -> Bool { a.minutes < b.minutes }

    static func now(_ date: Date = Date(), calendar: Calendar = .current) -> LocalTime {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return LocalTime(parts.hour ?? 0, parts.minute ?? 0) ?? LocalTime(0, 0)!
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let time = LocalTime(text: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a time: \(text)"))
        }

        self = time
    }
}

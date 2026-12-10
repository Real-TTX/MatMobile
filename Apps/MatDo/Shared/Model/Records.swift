import Foundation
import MatKit

/// A record of a list in ThixDo's format (ThixDo `docs/FORMAT.md`): the same JSON is a file of a folder list, an item of ThixCloud and a body of
/// MatDo's app API. It is kept as the JSON it came as – properties a newer client wrote survive this one (`unknown properties are kept`) – and read
/// through typed properties.
protocol Record: Hashable, Sendable {
    var fields: [String: JSONValue] { get set }
    init(fields: [String: JSONValue])
}

extension Record {
    var id: String { fields["id"]?.text ?? "" }

    /// Raised by every save (in a MatDo list the server's ticks).
    var revision: Int64 {
        get { fields["revision"]?.int ?? 0 }
        set { fields["revision"] = .int(newValue) }
    }

    var updatedAt: Date? {
        get { fields["updatedAt"]?.string.flatMap(ISODate.parse) }
        set { fields["updatedAt"] = newValue.map { .string(ISODate.format($0)) } ?? .null }
    }

    var updatedBy: String? {
        get { fields["updatedBy"]?.string }
        set { fields["updatedBy"] = .optional(newValue) }
    }

    /// A record of a newer format is shown but not written.
    var isReadOnly: Bool { (fields["formatVersion"]?.int ?? 1) > Int64(Format.version) }

    var json: JSONValue { .object(fields) }

    init?(json: JSONValue?) {
        guard let object = json?.object, object["id"]?.text != nil else {
            return nil
        }

        self.init(fields: object)
    }

    func string(_ key: String) -> String? {
        fields[key]?.text
    }

    func bool(_ key: String) -> Bool {
        fields[key]?.bool ?? false
    }

    func date(_ key: String) -> LocalDate? {
        fields[key]?.string.flatMap(LocalDate.init(iso:))
    }

    func moment(_ key: String) -> Date? {
        fields[key]?.string.flatMap(ISODate.parse)
    }

    func number(_ key: String) -> Double {
        fields[key]?.double ?? 0
    }

    /// Marks a save: the next revision, the moment and this device.
    mutating func stamp(by device: String, at now: Date = Date()) {
        revision += 1
        updatedAt = now
        updatedBy = device
    }
}

enum Format {
    /// `formatVersion` this app writes and reads.
    static let version = 1

    static func newID() -> String {
        UUID().uuidString.lowercased()
    }

    /// The palette of MatDo's projects and labels (`ProjectService.Colors`).
    static let colors = ["#d03d33", "#eb8909", "#c9a400", "#7ecc49", "#299438", "#158fad", "#14aaf5", "#246fe0", "#884dff", "#af38eb", "#e05194",
                         "#b8255f", "#ff8d85", "#808080", "#ccac93"]
}

// MARK: - project

struct DoSection: Hashable, Sendable, Identifiable {
    var fields: [String: JSONValue]

    var id: String { fields["id"]?.text ?? "" }
    var name: String {
        get { fields["name"]?.string ?? "" }
        set { fields["name"] = .string(newValue) }
    }

    var sortOrder: Double { fields["sortOrder"]?.double ?? 0 }

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    init(id: String, name: String, sortOrder: Int) {
        fields = ["id": .string(id), "name": .string(name), "sortOrder": .int(Int64(sortOrder))]
    }
}

struct DoProject: Record, Identifiable {
    var id: String { fields["id"]?.text ?? "" }

    var fields: [String: JSONValue]

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    var name: String {
        get { string("name") ?? "" }
        set { fields["name"] = .string(newValue) }
    }

    var color: String {
        get { string("color") ?? "#808080" }
        set { fields["color"] = .string(newValue) }
    }

    var parentId: String? { string("parentId") }
    var isInbox: Bool { bool("isInbox") }
    var isFavorite: Bool {
        get { bool("isFavorite") }
        set { fields["isFavorite"] = .bool(newValue) }
    }

    var isArchived: Bool { bool("isArchived") }
    var sortOrder: Double { number("sortOrder") }
    var teamId: String? { string("teamId") }
    var teamName: String? { string("teamName") }

    var sections: [DoSection] {
        get { (fields["sections"]?.array ?? []).compactMap { $0.object.map(DoSection.init(fields:)) }.sorted { $0.sortOrder < $1.sortOrder } }
        set { fields["sections"] = .array(newValue.map { .object($0.fields) }) }
    }

    /// The fixed id of the inbox of a ThixCloud (and folder) list (FORMAT.md): two devices that start a new list at once write the same record.
    static let inboxID = "inbox"

    /// A new project; the inbox of a ThixCloud list has the id `inbox`.
    static func new(name: String, color: String = "#808080", isInbox: Bool = false, sortOrder: Int, by device: String, now: Date = Date()) -> DoProject {
        DoProject(fields: [
            "id": .string(isInbox ? inboxID : Format.newID()), "revision": 1, "updatedAt": .string(ISODate.format(now)), "updatedBy": .string(device),
            "name": .string(name), "color": .string(color), "parentId": .null, "isInbox": .bool(isInbox), "isFavorite": false, "isArchived": false,
            "sortOrder": .int(Int64(sortOrder)), "sections": .array([]), "teamId": .null, "teamName": .null, "formatVersion": .int(Int64(Format.version)),
        ])
    }
}

// MARK: - label

struct DoLabel: Record, Identifiable {
    var id: String { fields["id"]?.text ?? "" }

    var fields: [String: JSONValue]

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    var name: String {
        get { string("name") ?? "" }
        set { fields["name"] = .string(newValue) }
    }

    var color: String {
        get { string("color") ?? "#808080" }
        set { fields["color"] = .string(newValue) }
    }

    var isFavorite: Bool { bool("isFavorite") }
    var sortOrder: Double { number("sortOrder") }

    static func new(name: String, color: String = "#808080", sortOrder: Int, by device: String, now: Date = Date()) -> DoLabel {
        DoLabel(fields: [
            "id": .string(Format.newID()), "revision": 1, "updatedAt": .string(ISODate.format(now)), "updatedBy": .string(device),
            "name": .string(name), "color": .string(color), "isFavorite": false, "sortOrder": .int(Int64(sortOrder)), "formatVersion": .int(Int64(Format.version)),
        ])
    }
}

// MARK: - task

struct DoComment: Hashable, Sendable, Identifiable {
    var fields: [String: JSONValue]

    var id: String { fields["id"]?.text ?? "" }
    var author: String { fields["author"]?.string ?? "" }
    var text: String { fields["text"]?.string ?? "" }
    var createdAt: Date? { fields["createdAt"]?.string.flatMap(ISODate.parse) }
    /// The person who wrote it (MatDo; a list on this iPhone has none: every comment there is one's own).
    var authorId: String? { fields["authorId"]?.text }

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    init(author: String, text: String, at now: Date = Date()) {
        fields = ["id": .string(Format.newID()), "author": .string(author), "text": .string(text), "createdAt": .string(ISODate.format(now))]
    }
}

/// One check-off: when, by whom, for which date, and where a repeating task moved to (`nextDue`; none when it completed the task).
struct DoCompletion: Hashable, Sendable, Identifiable {
    var fields: [String: JSONValue]

    var id: String { fields["id"]?.text ?? "" }
    var at: Date? { fields["at"]?.string.flatMap(ISODate.parse) }
    var by: String? { fields["by"]?.string }
    var dueDate: LocalDate? { fields["dueDate"]?.string.flatMap(LocalDate.init(iso:)) }
    var nextDue: LocalDate? { fields["nextDue"]?.string.flatMap(LocalDate.init(iso:)) }

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    init(at now: Date, by: String, dueDate: LocalDate?, nextDue: LocalDate?) {
        fields = ["id": .string(Format.newID()), "at": .string(ISODate.format(now)), "by": .string(by), "dueDate": .optional(dueDate?.iso),
                  "nextDue": .optional(nextDue?.iso)]
    }
}

struct DoTask: Record, Identifiable {
    var id: String { fields["id"]?.text ?? "" }

    var fields: [String: JSONValue]

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    var projectId: String? {
        get { string("projectId") }
        set { fields["projectId"] = .optional(newValue) }
    }

    var sectionId: String? {
        get { string("sectionId") }
        set { fields["sectionId"] = .optional(newValue) }
    }

    var parentId: String? {
        get { string("parentId") }
        set { fields["parentId"] = .optional(newValue) }
    }

    var content: String {
        get { string("content") ?? "" }
        set { fields["content"] = .string(newValue) }
    }

    var description: String? {
        get { fields["description"]?.string }
        set { fields["description"] = .optional(newValue?.isEmpty == true ? nil : newValue) }
    }

    /// 1 (highest) … 4 (none).
    var priority: Int {
        get { Int(fields["priority"]?.int ?? 4).clamped(1, 4) }
        set { fields["priority"] = .int(Int64(newValue)) }
    }

    var dueDate: LocalDate? {
        get { date("dueDate") }
        set { fields["dueDate"] = .optional(newValue?.iso) }
    }

    var dueTime: LocalTime? {
        get { fields["dueTime"]?.string.flatMap { LocalTime(text: $0) } }
        set { fields["dueTime"] = .optional(newValue?.text) }
    }

    var recurrence: String? {
        get { fields["recurrence"]?.string }
        set { fields["recurrence"] = .optional(newValue) }
    }

    var recurrenceText: String? {
        get { fields["recurrenceText"]?.string }
        set { fields["recurrenceText"] = .optional(newValue) }
    }

    var deadlineDate: LocalDate? {
        get { date("deadlineDate") }
        set { fields["deadlineDate"] = .optional(newValue?.iso) }
    }

    /// The ids of the labels.
    var labels: [String] {
        get { (fields["labels"]?.array ?? []).compactMap(\.text) }
        set { fields["labels"] = .array(newValue.map(JSONValue.string)) }
    }

    var isCompleted: Bool {
        get { bool("isCompleted") }
        set { fields["isCompleted"] = .bool(newValue) }
    }

    var completedAt: Date? {
        get { moment("completedAt") }
        set { fields["completedAt"] = newValue.map { .string(ISODate.format($0)) } ?? .null }
    }

    var createdAt: Date? { moment("createdAt") }
    var sortOrder: Double {
        get { number("sortOrder") }
        set { fields["sortOrder"] = .double(newValue) }
    }

    var assigneeId: String? { string("assigneeId") }
    var assigneeName: String? { string("assigneeName") }

    /// The people a repeating task of a MatDo team project hands over to in turn (the "Putzplan"): user ids in order; empty without.
    var rotation: [String] { (fields["rotation"]?.array ?? []).compactMap(\.text) }

    var comments: [DoComment] {
        get { (fields["comments"]?.array ?? []).compactMap { $0.object.map(DoComment.init(fields:)) } }
        set { fields["comments"] = .array(newValue.map { .object($0.fields) }) }
    }

    /// Newest first, at most 100.
    var completions: [DoCompletion] {
        get { (fields["completions"]?.array ?? []).compactMap { $0.object.map(DoCompletion.init(fields:)) } }
        set { fields["completions"] = .array(newValue.prefix(100).map { .object($0.fields) }) }
    }

    var isRepeating: Bool { Recurrence.isValid(recurrence) }

    static func new(content: String, projectId: String?, by device: String, now: Date = Date()) -> DoTask {
        DoTask(fields: [
            "id": .string(Format.newID()), "revision": 1, "updatedAt": .string(ISODate.format(now)), "updatedBy": .string(device),
            "createdAt": .string(ISODate.format(now)), "projectId": .optional(projectId), "sectionId": .null, "parentId": .null,
            "content": .string(content), "description": .null, "priority": 4, "dueDate": .null, "dueTime": .null, "recurrence": .null,
            "recurrenceText": .null, "deadlineDate": .null, "labels": .array([]), "isCompleted": false, "completedAt": .null, "sortOrder": 0,
            "assigneeId": .null, "assigneeName": .null, "source": "Mobile", "comments": .array([]), "completions": .array([]),
            "formatVersion": .int(Int64(Format.version)),
        ])
    }
}

/// The settings of a list: the keywords of the person (MatDo's `KeywordKind`).
struct DoSettings: Hashable, Sendable {
    var fields: [String: JSONValue]

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    var keywords: [KeywordKind: [String]] {
        var out: [KeywordKind: [String]] = [:]
        for kind in KeywordKind.allCases {
            // MatDo writes the kinds as their names (`Project`), the format in camelCase: either is read
            let value = fields["keywords"]?[kind.rawValue] ?? fields["keywords"]?[kind.rawValue.prefix(1).uppercased() + kind.rawValue.dropFirst()]
            let words = (value?.array ?? []).compactMap(\.string)
            if !words.isEmpty {
                out[kind] = words
            }
        }

        return out
    }

    /// MatDo's keywords of a new account (`AccountService.DefaultKeywords`): a new ThixCloud list starts with them.
    static func defaults(by device: String, now: Date = Date()) -> DoSettings {
        DoSettings(fields: [
            "id": "settings", "revision": 1, "updatedAt": .string(ISODate.format(now)), "updatedBy": .string(device),
            "keywords": [
                "project": ["Projekt", "Project"], "label": ["Label", "Etikett"], "priority": ["Priorität", "Priority"], "section": ["Abschnitt"],
                "deadline": ["Deadline", "Frist"], "description": ["Beschreibung", "Notiz"],
            ],
        ])
    }
}

extension Comparable {
    func clamped(_ low: Self, _ high: Self) -> Self {
        min(max(self, low), high)
    }
}

import Foundation
import MatKit

/// What the buttons of the quick add chose by hand, as MatDo's dialog (`_QuickAdd`, `quickadd.js`) and Todoist: a choice wins over what the text says,
/// and a date, a priority or a deadline picked by hand stops the text's reading of it (its words stay in the title). The x of a chip stops the reading of
/// that kind (`off`: a date that is really part of the title). Labels chosen come in addition to those of the text; a project chosen wins over `#project`.
struct QuickChoices: Equatable {
    /// The date with its time and repetition from the schedule sheet – `DueValue()` = no date.
    var due: DueValue?
    var priority: Int?
    var labelIds: [String] = []
    var projectId: String?
    var sectionId: String?
    var deadline: LocalDate?
    var description = ""
    /// The kinds the person switched off with the x of a chip.
    var off: Set<TokenKind> = []

    /// The kinds of the text that are not read: those switched off and those chosen by hand.
    var disabled: Set<TokenKind> {
        var kinds = off
        if due != nil {
            kinds.formUnion([.date, .time, .recurrence])
        }

        if priority != nil {
            kinds.insert(.priority)
        }

        if deadline != nil {
            kinds.insert(.deadline)
        }

        return kinds
    }

    /// The defaults of the page with the project, section and labels chosen (the text still wins over the defaults; `changes` makes the choices win).
    func defaults(_ page: QuickDefaults) -> QuickDefaults {
        var out = page
        if let projectId, projectId != page.projectId {
            out.projectId = projectId
            out.sectionId = sectionId
            out.parentId = nil
        } else if let sectionId {
            out.sectionId = sectionId
        }

        for id in labelIds where !out.labelIds.contains(id) {
            out.labelIds.append(id)
        }

        return out
    }

    /// The fields of the task just added that the choices change (`ListStore.update`; MatDo: a `PATCH` queued after the quick add).
    func changes(_ task: DoTask) -> [String: JSONValue] {
        var changes: [String: JSONValue] = [:]
        if let projectId, task.projectId != projectId {
            changes["projectId"] = .string(projectId)
            changes["sectionId"] = .optional(sectionId)
            changes["parentId"] = .null
        } else if projectId != nil, task.sectionId != sectionId {
            changes["sectionId"] = .optional(sectionId)
        }

        if let due {
            changes.merge(Schedule.changes(task, to: due)) { _, new in new }
        }

        if let priority, task.priority != priority {
            changes["priority"] = .int(Int64(priority))
        }

        let missing = labelIds.filter { !task.labels.contains($0) }
        if !missing.isEmpty {
            changes["labels"] = .array((task.labels + missing).map(JSONValue.string))
        }

        if let deadline, task.deadlineDate != deadline {
            changes["deadlineDate"] = .string(deadline.iso)
        }

        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, task.description != text {
            changes["description"] = .string(text)
        }

        return changes
    }

    /// After a task was added: the next one starts in the same project and section, everything else as the page gives it.
    var forNext: QuickChoices {
        QuickChoices(projectId: projectId, sectionId: sectionId)
    }
}

/// What the quick add offers for the word being typed at the end of the text: `#` projects, `@` labels, `/` sections of the project in effect.
enum QuickSuggestions {
    struct Item: Hashable {
        let prefix: Character
        let name: String
    }

    /// The word being typed (after the last space or line) when it starts with `#`, `@` or `/`.
    static func word(in text: String) -> (prefix: Character, query: String)? {
        guard let last = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " || $0 == "\n" }).last,
              let first = last.first, "#@/".contains(first) else {
            return nil
        }

        return (first, String(last.dropFirst()))
    }

    /// At most `limit` names that start with the query (first) or contain it, case and accents ignored; an exact name is left out (typed already).
    static func items(for text: String, projects: [String], labels: [String], sections: [String], limit: Int = 8) -> [Item] {
        guard let (prefix, query) = word(in: text) else {
            return []
        }

        let names: [String]
        switch prefix {
        case "#": names = projects
        case "@": names = labels
        default: names = sections
        }

        let needle = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let matching = names.filter { name in
            let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return folded != needle && (needle.isEmpty || folded.contains(needle))
        }

        let starting = matching.filter { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).hasPrefix(needle) }
        let rest = matching.filter { !starting.contains($0) }
        return (starting + rest).prefix(limit).map { Item(prefix: prefix, name: $0) }
    }

    /// The text with the word being typed replaced by the item (and a space after it).
    static func apply(_ item: Item, to text: String) -> String {
        guard let (_, query) = word(in: text) else {
            return text
        }

        return String(text.dropLast(query.count + 1)) + String(item.prefix) + item.name + " "
    }
}

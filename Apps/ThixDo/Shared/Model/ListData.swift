import Foundation
import MatKit

extension DoProject: Codable {
    init(from decoder: Decoder) throws {
        self.init(fields: try JSONValue(from: decoder).object ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }
}

extension DoLabel: Codable {
    init(from decoder: Decoder) throws {
        self.init(fields: try JSONValue(from: decoder).object ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }
}

extension DoTask: Codable {
    init(from decoder: Decoder) throws {
        self.init(fields: try JSONValue(from: decoder).object ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }
}

extension DoSettings: Codable {
    init(from decoder: Decoder) throws {
        self.init(fields: try JSONValue(from: decoder).object ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        try JSONValue.object(fields).encode(to: encoder)
    }
}

/// What a list holds: its projects, labels, tasks and settings. The rules of a check-off, a reopen, a delete and a move are here – what MatDo's
/// `TaskService` does on the server, done by the app in a ThixCloud list (and shown at once in a MatDo list, whose answer then replaces it).
struct ListData: Codable, Equatable, Sendable {
    var projects: [String: DoProject] = [:]
    var labels: [String: DoLabel] = [:]
    var tasks: [String: DoTask] = [:]
    var settings: DoSettings?

    /// The inbox: the project `inbox` of a ThixCloud list, else the one with `isInbox` (MatDo's, with its number).
    var inbox: DoProject? {
        projects[DoProject.inboxID] ?? projects.values.filter(\.isInbox).min { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }

    /// A ThixCloud list keeps the project `inbox` (FORMAT.md): another project with `isInbox` (written by hand or by an older client) gives its tasks to it –
    /// they lose its sections – and goes. Answers the ids of the tasks moved and of the projects removed.
    mutating func adoptStrayInboxes(now: Date = Date(), device: String) -> (tasks: [String], projects: [String]) {
        guard projects[DoProject.inboxID] != nil else {
            return ([], [])
        }

        let strays = projects.values.filter { $0.isInbox && $0.id != DoProject.inboxID }.map(\.id)
        var moved: [String] = []
        for stray in strays {
            for (key, var task) in tasks where task.projectId == stray {
                task.projectId = DoProject.inboxID
                task.sectionId = nil
                task.stamp(by: device, at: now)
                tasks[key] = task
                moved.append(key)
            }

            projects.removeValue(forKey: stray)
        }

        return (moved, strays)
    }

    /// The sub-tasks of a task, any depth.
    func descendants(of id: String) -> [String] {
        var children: [String: [String]] = [:]
        for task in tasks.values {
            if let parent = task.parentId {
                children[parent, default: []].append(task.id)
            }
        }

        var out: [String] = []
        var queue = children[id] ?? []
        var seen: Set<String> = [id]
        while let next = queue.first {
            queue.removeFirst()
            guard seen.insert(next).inserted else { continue }
            out.append(next)
            queue.append(contentsOf: children[next] ?? [])
        }

        return out
    }

    /// Checks a task off as MatDo does (`TaskService.CompleteAsync`): a repeating task moves on (its deadline keeps the distance, its sub-tasks open again)
    /// unless it is past its end date; any other task is completed with its open sub-tasks. Every check-off is noted in `completions`.
    /// Answers the ids of the tasks it changed.
    @discardableResult
    mutating func complete(_ id: String, today: LocalDate, now: Date = Date(), by person: String, device: String) -> [String] {
        guard var task = tasks[id], !task.isCompleted else {
            return []
        }

        if task.isRepeating, let next = Recurrence.nextDue(task.recurrence, due: task.dueDate, today: today) {
            if let deadline = task.deadlineDate, let old = task.dueDate {
                task.deadlineDate = deadline.adding(days: next.dayNumber - old.dayNumber)
            }

            task.completions = [DoCompletion(at: now, by: person, dueDate: task.dueDate, nextDue: next)] + task.completions
            task.dueDate = next
            task.stamp(by: device, at: now)
            tasks[id] = task
            var changed = [id]
            for child in descendants(of: id) where tasks[child]?.isCompleted == true {
                tasks[child]!.isCompleted = false
                tasks[child]!.completedAt = nil
                tasks[child]!.stamp(by: device, at: now)
                changed.append(child)
            }

            return changed
        }

        var changed: [String] = []
        for target in [id] + descendants(of: id) {
            guard var t = tasks[target], !t.isCompleted else { continue }
            t.isCompleted = true
            t.completedAt = now
            t.completions = [DoCompletion(at: now, by: person, dueDate: t.dueDate, nextDue: nil)] + t.completions
            t.stamp(by: device, at: now)
            tasks[target] = t
            changed.append(target)
        }

        return changed
    }

    /// Takes the newest check-off back (`TaskService.ReopenAsync`): a completed task opens; a repeating task goes back to that date while nobody moved it since.
    @discardableResult
    mutating func reopen(_ id: String, now: Date = Date(), device: String) -> [String] {
        guard var task = tasks[id] else {
            return []
        }

        let last = task.completions.first
        if task.isCompleted {
            task.isCompleted = false
            task.completedAt = nil
            if let last, last.nextDue == nil {
                task.completions = Array(task.completions.dropFirst())
            }
        } else {
            guard let last, let after = last.nextDue, task.dueDate == after else {
                return []
            }

            if let deadline = task.deadlineDate, let before = last.dueDate {
                task.deadlineDate = deadline.adding(days: before.dayNumber - after.dayNumber)
            }

            task.dueDate = last.dueDate
            task.completions = Array(task.completions.dropFirst())
        }

        task.stamp(by: device, at: now)
        tasks[id] = task
        return [id]
    }

    /// Removes a task with its sub-tasks; answers their ids.
    @discardableResult
    mutating func deleteTask(_ id: String) -> [String] {
        let ids = [id] + descendants(of: id)
        for target in ids {
            tasks.removeValue(forKey: target)
        }

        return ids
    }

    /// Moves a task (into another project, section or under another task); its sub-tasks go along into the project and section.
    @discardableResult
    mutating func move(_ id: String, projectId: String?, sectionId: String?, parentId: String?, now: Date = Date(), device: String) -> [String] {
        guard var task = tasks[id], parentId != id, !(parentId.map { descendants(of: id).contains($0) } ?? false) else {
            return []
        }

        task.projectId = projectId
        task.sectionId = sectionId
        task.parentId = parentId
        task.sortOrder = nextSortOrder(projectId: projectId)
        task.stamp(by: device, at: now)
        tasks[id] = task
        var changed = [id]
        for child in descendants(of: id) {
            guard var t = tasks[child], t.projectId != projectId || t.sectionId != sectionId else { continue }
            t.projectId = projectId
            t.sectionId = sectionId
            t.stamp(by: device, at: now)
            tasks[child] = t
            changed.append(child)
        }

        return changed
    }

    /// A new date (today, tomorrow …); none removes the time and the repetition too (`TaskService.SetDueAsync`). The time of day stays.
    @discardableResult
    mutating func setDue(_ id: String, _ date: LocalDate?, now: Date = Date(), device: String) -> [String] {
        guard var task = tasks[id] else {
            return []
        }

        task.dueDate = date
        if date == nil {
            task.dueTime = nil
            task.recurrence = nil
            task.recurrenceText = nil
        }

        task.stamp(by: device, at: now)
        tasks[id] = task
        return [id]
    }

    func nextSortOrder(projectId: String?) -> Double {
        (tasks.values.filter { $0.projectId == projectId }.map(\.sortOrder).max() ?? -1) + 1
    }

    // MARK: what the parser needs to know

    func parseContext(today: LocalDate, now: LocalTime) -> ParseContext {
        var sections: [String: [String]] = [:]
        for project in projects.values {
            let key = project.isInbox ? "" : project.name.lowercased()
            sections[key, default: []].append(contentsOf: project.sections.map(\.name))
            if project.isInbox {
                sections[project.name.lowercased(), default: []].append(contentsOf: project.sections.map(\.name))
            }
        }

        return ParseContext(today: today, now: now, projects: projects.values.filter { !$0.isArchived }.map(\.name), labels: labels.values.map(\.name),
                            sections: sections, keywords: settings?.keywords ?? [:])
    }

    func project(named name: String) -> DoProject? {
        projects.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func label(named name: String) -> DoLabel? {
        labels.values.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

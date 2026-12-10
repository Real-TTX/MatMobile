import Foundation
import MatKit
@testable import MatDo

/// MatDo's app API in memory, as ThixDo `docs/MATDO-API.md` describes it: the change feed with a cursor, the tasks (quick add with its parser, fields,
/// PATCH, complete, reopen, delete, comments – a `clientId` given twice answers the same task), projects, sections, labels, `parse`. Modes for the tests:
/// offline, an answer that is lost after the work was done, a revoked token.
final class FakeMatDo: FakeServer, @unchecked Sendable {
    private let lock = NSLock()
    var data = ListData()
    private var rev: Int64 = 0
    private var nextID = 100
    private var clientIDs: [String: String] = [:]
    private var deleted: [(kind: String, id: String, rev: Int64)] = []
    var today = LocalDate(2026, 10, 19)!
    var offline = false
    /// The next request is done, but its answer never arrives (the network broke on the way back).
    var loseNextAnswer = false
    var token = "mdo_test"
    /// The teams of the person (`GET teams`) and their members.
    var teams: [JSONValue] = [["id": "7", "name": "WG", "description": .null, "color": "#299438", "role": "owner", "members": 2, "projects": 1]]
    var members: [JSONValue] = [["id": "70", "userId": "1", "name": "Admin", "email": "admin@example.com", "role": "owner", "isMe": true],
                                ["id": "71", "userId": "5", "name": "Ben", "email": "ben@example.com", "role": "member", "isMe": false]]
    private(set) var calls: [String] = []

    init() {
        var inbox = DoProject.new(name: "Eingang", isInbox: true, sortOrder: 0, by: "server")
        inbox.fields["id"] = "1"
        var work = DoProject.new(name: "Arbeit", color: "#246fe0", sortOrder: 1, by: "server")
        work.fields["id"] = "2"
        work.sections = [DoSection(id: "20", name: "Planung", sortOrder: 0)]
        var label = DoLabel.new(name: "telefon", sortOrder: 0, by: "server")
        label.fields["id"] = "30"
        save(project: inbox)
        save(project: work)
        save(label: label)
        data.settings = DoSettings.defaults(by: "server")
    }

    private func stamp<R: Record>(_ record: inout R) {
        rev += 1
        record.revision = rev
        record.updatedAt = Date()
        record.updatedBy = "server"
    }

    private func save(project: DoProject) {
        var p = project
        stamp(&p)
        data.projects[p.id] = p
    }

    private func save(label: DoLabel) {
        var l = label
        stamp(&l)
        data.labels[l.id] = l
    }

    private func save(task: DoTask) {
        var t = task
        stamp(&t)
        data.tasks[t.id] = t
    }

    private func newID() -> String {
        nextID += 1
        return String(nextID)
    }

    /// A task made in MatDo's pages (another device).
    @discardableResult
    func addTask(_ content: String, project: String = "1", due: LocalDate? = nil) -> String {
        lock.withLock {
            var t = DoTask.new(content: content, projectId: project, by: "web")
            t.fields["id"] = .string(newID())
            t.dueDate = due
            t.fields["source"] = "App"
            save(task: t)
            return t.id
        }
    }

    /// A project becomes one of the team "WG" (its members: `members`).
    func makeTeamProject(_ id: String) {
        lock.withLock {
            guard var p = data.projects[id] else { return }
            p.fields["teamId"] = "7"
            p.fields["teamName"] = "WG"
            save(project: p)
        }
    }

    func rename(_ id: String, _ content: String) {
        lock.withLock {
            guard var t = data.tasks[id] else { return }
            t.content = content
            save(task: t)
        }
    }

    func task(_ id: String) -> DoTask? { lock.withLock { data.tasks[id] } }
    var tasks: [DoTask] { lock.withLock { Array(data.tasks.values) } }

    func handle(_ request: URLRequest, body: Data, reply: @escaping @Sendable (FakeReply) -> Void) {
        if offline {
            reply(.fail(.notConnectedToInternet))
            return
        }

        guard let path = request.path(below: "/api/apps/v1/") else {
            reply(.error(404, "Nicht gefunden."))
            return
        }

        let method = request.httpMethod ?? "GET"
        lock.withLock { calls.append("\(method) \(path)") }
        if path == "device/start" {
            reply(.json(200, ["deviceCode": "dc", "userCode": "WXYZ-1234", "verificationUrl": "https://matdo.test/Account/Apps/Link?code=WXYZ-1234", "interval": 1, "expiresIn": 600]))
            return
        }

        if path == "device/poll" {
            reply(.json(200, ["token": .string(token), "accountName": "Admin"]))
            return
        }

        guard request.bearer == lock.withLock({ token }) else {
            reply(.error(401, "Bitte melde dich an."))
            return
        }

        let json = (try? JSONValue.parse(body)) ?? .null
        let answer = lock.withLock { route(method, path, json, request) }
        if loseNextAnswer {
            loseNextAnswer = false
            reply(.fail(.networkConnectionLost))
            return
        }

        reply(answer)
    }

    private func route(_ method: String, _ path: String, _ body: JSONValue, _ request: URLRequest) -> FakeReply {
        let parts = path.split(separator: "/").map(String.init)
        switch (method, parts.count, parts.first ?? "") {
        case ("GET", 1, "me"):
            return .json(200, ["id": "1", "name": "Admin", "email": "admin@example.com", "timeZone": "Europe/Berlin", "today": .string(today.iso),
                               "keywords": data.settings!.fields["keywords"]!, "features": ["quick", "parse", "comments", "teams", "teamAdmin", "rotation", "reorder"]])
        case ("GET", 1, "changes"):
            let since = request.query("since").flatMap { Int64($0) }
            let full = since == nil
            let cut = since ?? .min
            let tasks = data.tasks.values.filter { $0.revision > cut && (full ? !$0.isCompleted || true : true) }
            return .json(200, [
                "full": .bool(full),
                "projects": .array(data.projects.values.filter { $0.revision > cut }.map(\.json)),
                "labels": .array(data.labels.values.filter { $0.revision > cut }.map(\.json)),
                "tasks": .array(tasks.map(\.json)),
                "settings": .object(data.settings!.fields),
                "deleted": .array(full ? [] : deleted.filter { $0.rev > cut }.map { ["kind": .string($0.kind), "id": .string($0.id)] }),
                "cursor": .string(String(rev)),
            ])
        case ("POST", 2, "tasks") where parts[1] == "quick":
            if let client = body["clientId"]?.string, let existing = clientIDs[client], let t = data.tasks[existing] {
                return .json(200, t.json)
            }

            let text = body["text"]?.string ?? ""
            let result = QuickAddParser.parse(text, data.parseContext(today: today, now: LocalTime(10, 0)!))
            var t = DoTask.new(content: result.title, projectId: result.project.flatMap { data.project(named: $0)?.id } ?? body["projectId"]?.text ?? "1", by: "server")
            t.fields["id"] = .string(newID())
            t.dueDate = result.dueDate ?? body["dueDate"]?.string.flatMap(LocalDate.init(iso:))
            t.dueTime = result.dueTime
            t.recurrence = result.recurrence
            t.priority = result.priority ?? 4
            t.labels = result.labels.compactMap { data.label(named: $0)?.id }
            t.parentId = body["parentId"]?.text
            t.sectionId = body["sectionId"]?.text
            t.fields["source"] = "Mobile"
            save(task: t)
            if let client = body["clientId"]?.string {
                clientIDs[client] = t.id
            }

            return .json(200, data.tasks[t.id]!.json)
        case ("POST", 1, "tasks"):
            if let client = body["clientId"]?.string, let existing = clientIDs[client], let t = data.tasks[existing] {
                return .json(200, t.json)
            }

            var t = DoTask(fields: body.object ?? [:])
            t.fields.removeValue(forKey: "clientId")
            t.fields["id"] = .string(newID())
            save(task: t)
            if let client = body["clientId"]?.string {
                clientIDs[client] = t.id
            }

            return .json(200, data.tasks[t.id]!.json)
        case ("POST", 2, "tasks") where parts[1] == "reorder":
            for (index, id) in (body["ids"]?.array ?? []).compactMap(\.text).enumerated() {
                if var t = data.tasks[id] {
                    t.sortOrder = Double(index + 1)
                    save(task: t)
                }
            }

            return .answer(204, Data())
        case ("PATCH", 2, "sections"):
            guard var p = data.projects.values.first(where: { $0.sections.contains { $0.id == parts[1] } }) else { return .error(404, "Nicht gefunden.") }
            p.sections = p.sections.map { section in
                var section = section
                if section.id == parts[1] {
                    if let order = body["sortOrder"] { section.fields["sortOrder"] = order }
                    if let name = body["name"]?.string { section.name = name }
                }
                return section
            }
            save(project: p)
            return .json(200, data.projects[p.id]!.json)
        case ("PATCH", 2, "projects"):
            guard var p = data.projects[parts[1]] else { return .error(404, "Nicht gefunden.") }
            for (key, value) in body.object ?? [:] {
                p.fields[key] = value
            }
            if let team = body["teamId"] {
                p.fields["teamName"] = team == .null ? .null : "WG"
            }
            save(project: p)
            return .json(200, data.projects[p.id]!.json)
        case ("GET", 3, "projects") where parts[2] == "members":
            guard data.projects[parts[1]]?.teamId != nil else { return .json(200, .array([])) }
            return .json(200, .array(members.map { ["id": $0["userId"] ?? .null, "name": $0["name"] ?? .null] }))
        case ("GET", 1, "teams"):
            return .json(200, .array(teams))
        case ("GET", 3, "teams") where parts[2] == "members":
            return .json(200, .array(members))
        case ("GET", 3, "teams") where parts[2] == "plan":
            return .json(200, ["teamId": .string(parts[1]), "teamName": "WG", "weekStart": "2026-10-19", "weekEnd": "2026-10-25", "anyPlan": true,
                               "members": .array(members),
                               "entries": [["taskId": "9", "content": "Bad putzen", "projectId": "2", "projectName": "Haushalt", "date": "2026-10-21",
                                            "assigneeId": "5", "assigneeName": "Ben", "isNext": true, "done": false, "doneBy": .null],
                                           ["taskId": "9", "content": "Bad putzen", "projectId": "2", "projectName": "Haushalt", "date": "2026-10-19",
                                            "assigneeId": "1", "assigneeName": "Admin", "isNext": false, "done": true, "doneBy": "Admin"]]])
        case ("PATCH", 2, "tasks"):
            guard var t = data.tasks[parts[1]] else { return .error(404, "Nicht gefunden.") }
            if let content = body["content"]?.string, content.isEmpty {
                return .error(422, "Der Titel fehlt.", field: "content")
            }

            for (key, value) in body.object ?? [:] {
                t.fields[key] = value
            }

            save(task: t)
            return .json(200, data.tasks[t.id]!.json)
        case ("POST", 3, "tasks") where parts[2] == "complete" || parts[2] == "reopen":
            guard data.tasks[parts[1]] != nil else { return .error(404, "Nicht gefunden.") }
            let ids = parts[2] == "complete" ? data.complete(parts[1], today: today, by: "Admin", device: "server") : data.reopen(parts[1], device: "server")
            for id in ids {
                save(task: data.tasks[id]!)
            }

            return .json(200, data.tasks[parts[1]]!.json)
        case ("POST", 3, "tasks") where parts[2] == "comments":
            guard var t = data.tasks[parts[1]] else { return .error(404, "Nicht gefunden.") }
            t.comments = t.comments + [DoComment(author: "Admin", text: body["text"]?.string ?? "")]
            save(task: t)
            return .json(200, data.tasks[t.id]!.json)
        case ("DELETE", 2, "tasks"):
            guard data.tasks[parts[1]] != nil else { return .error(404, "Nicht gefunden.") }
            for id in data.deleteTask(parts[1]) {
                rev += 1
                deleted.append(("task", id, rev))
            }

            return .answer(204, Data())
        case ("POST", 1, "projects"):
            var p = DoProject.new(name: body["name"]?.string ?? "", color: body["color"]?.string ?? "#808080", sortOrder: data.projects.count, by: "server")
            p.fields["id"] = .string(newID())
            if let team = body["teamId"]?.text {
                p.fields["teamId"] = .string(team)
                p.fields["teamName"] = "WG"
            }
            save(project: p)
            return .json(200, data.projects[p.id]!.json)
        case ("POST", 3, "projects") where parts[2] == "sections":
            guard var p = data.projects[parts[1]] else { return .error(404, "Nicht gefunden.") }
            p.sections = p.sections + [DoSection(id: newID(), name: body["name"]?.string ?? "", sortOrder: p.sections.count)]
            save(project: p)
            return .json(200, data.projects[p.id]!.json)
        case ("POST", 1, "labels"):
            var l = DoLabel.new(name: body["name"]?.string ?? "", sortOrder: data.labels.count, by: "server")
            l.fields["id"] = .string(newID())
            save(label: l)
            return .json(200, data.labels[l.id]!.json)
        case ("POST", 1, "parse"):
            let result = QuickAddParser.parse(body["text"]?.string ?? "", data.parseContext(today: today, now: LocalTime(10, 0)!))
            return .json(200, ["content": .string(result.title), "dueDate": .optional(result.dueDate?.iso), "priority": .optional(result.priority),
                               "projectName": .optional(result.project), "labels": .array(result.labels.map(JSONValue.string)),
                               "marks": .array(result.tokens.map { ["start": .int(Int64($0.start)), "length": .int(Int64($0.length)),
                                                                    "kind": .string($0.kind.rawValue.prefix(1).uppercased() + $0.kind.rawValue.dropFirst())] })])
        default:
            return .error(404, "Nicht gefunden.")
        }
    }
}

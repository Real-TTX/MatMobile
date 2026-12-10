import Foundation
import MatKit

/// A team of the person (MatDo `GET teams`): their role, how many members and projects it has.
struct MatDoTeam: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String?
    var color: String
    var isOwner: Bool
    var members: Int
    var projects: Int

    /// A team known only by its projects (the page of the team reads the rest).
    init(id: String, name: String) {
        self.id = id
        self.name = name
        color = "#d03d33"
        isOwner = false
        members = 0
        projects = 0
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.text else { return nil }
        self.id = id
        name = json["name"]?.string ?? ""
        description = json["description"]?.string
        color = json["color"]?.string ?? "#d03d33"
        isOwner = json["role"]?.string == "owner"
        members = Int(json["members"]?.int ?? 0)
        projects = Int(json["projects"]?.int ?? 0)
    }
}

/// A member of a team: `id` is the membership (role, removing), `userId` the person (assignee, rotation).
struct MatDoTeamMember: Identifiable, Hashable, Sendable {
    var id: String
    var userId: String
    var name: String
    var email: String
    var isOwner: Bool
    var isMe: Bool

    init?(json: JSONValue) {
        guard let id = json["id"]?.text, let userId = json["userId"]?.text else { return nil }
        self.id = id
        self.userId = userId
        name = json["name"]?.string ?? ""
        email = json["email"]?.string ?? ""
        isOwner = json["role"]?.string == "owner"
        isMe = json["isMe"]?.bool ?? false
    }
}

/// The cleaning plan of a team for a week (MatDo `GET teams/{id}/plan`, the page `/Teams/Putzplan`).
struct TeamPlan: Sendable {
    struct Entry: Identifiable, Hashable, Sendable {
        var taskId: String
        var content: String
        var projectName: String
        var date: LocalDate
        var assigneeId: String?
        var assigneeName: String?
        var isNext: Bool
        var done: Bool
        var doneBy: String?

        var id: String { "\(taskId)/\(date.iso)/\(done)" }
    }

    var weekStart: LocalDate
    var weekEnd: LocalDate
    var anyPlan: Bool
    var members: [MatDoTeamMember]
    var entries: [Entry]

    init(json: JSONValue) {
        let today = LocalDate.today()
        weekStart = json["weekStart"]?.string.flatMap(LocalDate.init(iso:)) ?? today
        weekEnd = json["weekEnd"]?.string.flatMap(LocalDate.init(iso:)) ?? today.adding(days: 6)
        anyPlan = json["anyPlan"]?.bool ?? false
        members = (json["members"]?.array ?? []).compactMap(MatDoTeamMember.init(json:))
        entries = (json["entries"]?.array ?? []).compactMap { e in
            guard let task = e["taskId"]?.text, let date = e["date"]?.string.flatMap(LocalDate.init(iso:)) else { return nil }
            return Entry(taskId: task, content: e["content"]?.string ?? "", projectName: e["projectName"]?.string ?? "", date: date,
                         assigneeId: e["assigneeId"]?.text, assigneeName: e["assigneeName"]?.string, isNext: e["isNext"]?.bool ?? false,
                         done: e["done"]?.bool ?? false, doneBy: e["doneBy"]?.string)
        }
    }

    /// The entries whose turn-holder is not (or no longer) a member.
    var unassigned: [Entry] {
        entries.filter { entry in entry.assigneeId.map { id in !members.contains { $0.userId == id } } ?? true }
    }

    func entries(of member: MatDoTeamMember) -> [Entry] {
        entries.filter { $0.assigneeId == member.userId }
    }
}

/// The teams of MatDo's API for apps (`teams…`, feature `teamAdmin`): they need the network – the views say so without it.
extension MatDoAPI {
    func teams() async throws -> [MatDoTeam] {
        (try await call("GET", "teams")?.array ?? []).compactMap(MatDoTeam.init(json:))
    }

    func createTeam(name: String, description: String?, color: String) async throws -> MatDoTeam? {
        try await call("POST", "teams", body: ["name": .string(name), "description": .optional(description), "color": .string(color)]).flatMap(MatDoTeam.init(json:))
    }

    func updateTeam(_ id: String, name: String, description: String?, color: String) async throws -> MatDoTeam? {
        try await call("PATCH", "teams/\(id)", body: ["name": .string(name), "description": .optional(description), "color": .string(color)]).flatMap(MatDoTeam.init(json:))
    }

    func deleteTeam(_ id: String) async throws {
        _ = try await call("DELETE", "teams/\(id)")
    }

    func teamMembers(_ id: String) async throws -> [MatDoTeamMember] {
        (try await call("GET", "teams/\(id)/members")?.array ?? []).compactMap(MatDoTeamMember.init(json:))
    }

    func addTeamMember(_ id: String, email: String) async throws -> [MatDoTeamMember] {
        (try await call("POST", "teams/\(id)/members", body: ["email": .string(email)])?.array ?? []).compactMap(MatDoTeamMember.init(json:))
    }

    func setTeamRole(_ id: String, member: String, owner: Bool) async throws -> [MatDoTeamMember] {
        (try await call("PATCH", "teams/\(id)/members/\(member)", body: ["role": .string(owner ? "owner" : "member")])?.array ?? [])
            .compactMap(MatDoTeamMember.init(json:))
    }

    func removeTeamMember(_ id: String, member: String) async throws {
        _ = try await call("DELETE", "teams/\(id)/members/\(member)")
    }

    func plan(team id: String, from: LocalDate?) async throws -> TeamPlan {
        let query = from.map { [URLQueryItem(name: "from", value: $0.iso)] } ?? []
        return TeamPlan(json: try await call("GET", "teams/\(id)/plan", query: query) ?? .null)
    }
}

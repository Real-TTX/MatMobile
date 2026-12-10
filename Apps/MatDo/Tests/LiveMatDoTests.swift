import MatKit
import XCTest
@testable import MatDo

/// The same calls against a real test MatDo (`MATDO_SERVER` + `MATDO_TOKEN`, a token of the device sign-in of the test account; build.sh
/// hands both to the tests). Skipped without them. Writes a task and removes it again.
@MainActor
final class LiveMatDoTests: XCTestCase {
    func testAQuickAddCheckedOffTakenBackCommentedAndDeleted() async throws {
        let environment = ProcessInfo.processInfo.environment
        // XCTUnwrap would make the skip a failure: skip first
        guard let server = environment["MATDO_SERVER"].flatMap({ $0.isEmpty ? nil : MatServer.normalize($0) }) else {
            throw XCTSkip("no test MatDo")
        }

        let token = environment["MATDO_TOKEN"] ?? ""
        try XCTSkipIf(token.isEmpty, "no token of the test MatDo")

        let connection = Connection(id: "live-matdo", kind: .matdo, name: "Test", server: server.absoluteString, accountName: nil)
        let store = ListStore(connection: connection, session: .shared, folder: nil, token: { token })
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertNotNil(store.data.inbox)
        XCTAssertNotNil(store.me)

        let marker = "MatDo-Test \(Int(Date().timeIntervalSince1970))"
        store.quickAdd("\(marker) morgen um 9 Uhr p2")
        await store.sync()
        let task = try XCTUnwrap(store.data.tasks.values.first { $0.content == marker })
        XCTAssertFalse(PendingOp.isLocal(task.id))
        XCTAssertEqual(task.priority, 2)
        XCTAssertEqual(task.dueTime, LocalTime(9, 0))
        XCTAssertEqual(task.fields["source"], "Mobile")

        store.update(task.id, ["description": "aus dem Test", "priority": 1])
        store.addComment(task.id, text: "Ein Kommentar")
        store.complete(task.id)
        await store.sync()
        XCTAssertEqual(store.pending, 0)
        XCTAssertNil(store.message)
        let done = try XCTUnwrap(store.data.tasks[task.id])
        XCTAssertTrue(done.isCompleted)
        XCTAssertEqual(done.priority, 1)
        XCTAssertEqual(done.comments.map(\.text), ["Ein Kommentar"])

        store.reopen(task.id)
        await store.sync()
        XCTAssertFalse(store.data.tasks[task.id]?.isCompleted ?? true)

        // the schedule sheet: a day, a time and a repetition (PATCH dueDate/dueTime/recurrence/recurrenceText), then no date
        let today = LocalDate.today()
        let planned = Schedule.resolve(DueValue(date: today.adding(days: 3), time: LocalTime(14, 30), rule: "d:2"),
                                       was: DueValue(try XCTUnwrap(store.data.tasks[task.id])), today: today)
        store.schedule(task.id, planned)
        await store.sync()
        XCTAssertEqual(store.pending, 0)
        XCTAssertNil(store.message)
        XCTAssertEqual(store.data.tasks[task.id]?.dueDate, today.adding(days: 3))
        XCTAssertEqual(store.data.tasks[task.id]?.dueTime, LocalTime(14, 30))
        XCTAssertEqual(store.data.tasks[task.id]?.recurrence, "d:2")
        store.schedule(task.id, DueValue())
        await store.sync()
        XCTAssertNil(store.message)
        XCTAssertNil(store.data.tasks[task.id]?.dueDate)
        XCTAssertNil(store.data.tasks[task.id]?.recurrence)

        store.delete(task.id)
        await store.sync()
        XCTAssertNil(store.data.tasks[task.id])
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(store.pending, 0)
    }

    /// The teams of the web (MatDo with `teamAdmin`): a team, a project of it, a repeating task that goes round, the plan of the week, the order of a
    /// list – then all of it removed again. Skipped against a MatDo without the teams in its API.
    func testATeamWithAProjectARotationAndItsPlan() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["MATDO_SERVER"].flatMap({ $0.isEmpty ? nil : MatServer.normalize($0) }) else {
            throw XCTSkip("no test MatDo")
        }

        let token = environment["MATDO_TOKEN"] ?? ""
        try XCTSkipIf(token.isEmpty, "no token of the test MatDo")
        let connection = Connection(id: "live-matdo-teams", kind: .matdo, name: "Test", server: server.absoluteString, accountName: nil)
        let store = ListStore(connection: connection, session: .shared, folder: nil, token: { token })
        await store.sync()
        try XCTSkipIf(!store.managesTeams, "this MatDo has no teams in its API yet")
        let api = try XCTUnwrap(store.api)

        let marker = "Team-Test \(Int(Date().timeIntervalSince1970))"
        let made = try await api.createTeam(name: marker, description: "aus dem Test", color: "#299438")
        let team = try XCTUnwrap(made)
        XCTAssertTrue(team.isOwner)
        let members = try await api.teamMembers(team.id)
        let me = try XCTUnwrap(members.first(where: \.isMe))

        let projectID = store.addProject(name: marker, color: "#299438", team: (team.id, team.name))
        await store.sync()
        let project = try XCTUnwrap(store.data.projects.values.first { $0.name == marker })
        XCTAssertFalse(PendingOp.isLocal(project.id))
        XCTAssertEqual(project.teamId, team.id)
        _ = projectID

        let today = LocalDate.today()
        store.quickAdd("Bad putzen jede Woche", defaults: QuickDefaults(projectId: project.id))
        store.quickAdd("Küche", defaults: QuickDefaults(projectId: project.id))
        await store.sync()
        let bath = try XCTUnwrap(store.data.tasks.values.first { $0.projectId == project.id && $0.content == "Bad putzen" })
        let kitchen = try XCTUnwrap(store.data.tasks.values.first { $0.projectId == project.id && $0.content == "Küche" })
        XCTAssertTrue(bath.isRepeating)
        store.update(bath.id, ["rotation": .array([.string(me.userId)])])
        store.reorder([kitchen.id, bath.id])
        await store.sync()
        XCTAssertNil(store.message)
        XCTAssertEqual(store.data.tasks[bath.id]?.rotation, [me.userId])
        XCTAssertEqual(store.data.tasks[bath.id]?.assigneeId, me.userId)
        XCTAssertEqual(store.index.byProject[project.id]?.map(\.id), [kitchen.id, bath.id])

        let plan = try await api.plan(team: team.id, from: today)
        XCTAssertTrue(plan.anyPlan)
        XCTAssertTrue(plan.entries.contains { $0.taskId == bath.id && $0.assigneeId == me.userId })

        let renamed = try await api.updateTeam(team.id, name: marker + " WG", description: nil, color: "#246fe0")
        XCTAssertEqual(renamed?.name, marker + " WG")
        try await api.deleteTeam(team.id)
        await store.sync()
        XCTAssertNil(store.data.projects[project.id]?.teamId, "the projects of a deleted team stay as one's own")
        store.deleteProject(project.id)
        await store.sync()
        XCTAssertNil(store.data.projects[project.id])
        XCTAssertEqual(store.pending, 0)
    }
}

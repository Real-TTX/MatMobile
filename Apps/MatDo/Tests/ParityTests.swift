import MatKit
import XCTest
@testable import MatDo

/// What the app learned from MatDo's web (docs/MATDO-PARITY.md): the order of tasks and sections, team projects, the rotation, the teams and their plan,
/// the filter "Assigned to me", archived projects, labels changed, the keywords of a list on this iPhone.
@MainActor
final class ParityMatDoTests: XCTestCase {
    var matdo: FakeMatDo!
    let host = "parity.matdo.test"

    override func setUp() async throws {
        matdo = FakeMatDo()
        FakeServerProtocol.register(matdo, host: host)
    }

    override func tearDown() async throws {
        FakeServerProtocol.unregister(host: host)
    }

    private func store() -> ListStore {
        let connection = Connection(id: "p1", kind: .matdo, name: "Firma", server: "https://\(host)", accountName: "Admin")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "mdo_test" })
        store.today = { LocalDate(2026, 10, 19)! }
        return store
    }

    func testTheOrderOfAListGoesToMatDoAsOneCall() async throws {
        let a = matdo.addTask("A", project: "2")
        let b = matdo.addTask("B", project: "2")
        let c = matdo.addTask("C", project: "2")
        let store = store()
        await store.sync()
        store.reorder([c, a, b])
        XCTAssertEqual(store.index.byProject["2"]?.map(\.id), [c, a, b], "the new order at once")
        XCTAssertEqual(store.pending, 1)
        await store.sync()
        XCTAssertTrue(matdo.calls.contains("POST tasks/reorder"))
        XCTAssertEqual(matdo.task(c)?.sortOrder, 1)
        XCTAssertEqual(matdo.task(b)?.sortOrder, 3)
        XCTAssertEqual(store.index.byProject["2"]?.map(\.id), [c, a, b])
        XCTAssertEqual(store.pending, 0)
        store.reorder([c, a, b])
        XCTAssertEqual(store.pending, 0, "the same order again sends nothing")
    }

    func testSectionsInANewOrderSendTheirSortOrder() async throws {
        let store = store()
        await store.sync()
        store.addSection("2", name: "Umsetzung")
        await store.sync()
        let ids = try XCTUnwrap(store.data.projects["2"]?.sections.map(\.id))
        XCTAssertEqual(ids.count, 2)
        store.reorderSections("2", ids.reversed())
        XCTAssertEqual(store.data.projects["2"]?.sections.map(\.id), ids.reversed())
        await store.sync()
        XCTAssertTrue(matdo.calls.contains { $0.hasPrefix("PATCH sections/") })
        XCTAssertEqual(matdo.data.projects["2"]?.sections.map(\.name), ["Umsetzung", "Planung"])
    }

    func testATeamProjectTheRotationAndAnArchivedProjectGoToMatDo() async throws {
        let store = store()
        await store.sync()
        XCTAssertTrue(store.managesTeams)
        XCTAssertTrue(store.rotates)
        let local = store.addProject(name: "Haushalt", color: "#299438", team: (id: "7", name: "WG"))
        XCTAssertEqual(store.data.projects[local]?.teamName, "WG")
        await store.sync()
        let made = try XCTUnwrap(matdo.data.projects.values.first { $0.name == "Haushalt" })
        XCTAssertEqual(made.teamId, "7")
        XCTAssertTrue(store.hasTeamProjects)
        XCTAssertEqual(store.teamsOfProjects.map(\.name), ["WG"])

        let task = matdo.addTask("Bad putzen", project: made.id)
        await store.sync()
        store.update(task, ["recurrence": "w:1", "dueDate": "2026-10-21", "rotation": ["1", "5"], "assigneeId": "1"])
        await store.sync()
        XCTAssertEqual(matdo.task(task)?.rotation, ["1", "5"])
        XCTAssertEqual(store.data.tasks[task]?.rotation, ["1", "5"])

        store.updateProject(made.id, ["isArchived": true])
        XCTAssertTrue(store.index.archived.contains { $0.id == made.id })
        XCTAssertFalse(store.index.projects.contains { $0.id == made.id })
        await store.sync()
        XCTAssertEqual(matdo.data.projects[made.id]?.isArchived, true)
    }

    func testAssignedToMeFindsTheTasksOfThePerson() async throws {
        let mine = matdo.addTask("Meins", project: "2")
        let bens = matdo.addTask("Bens", project: "2")
        let store = store()
        await store.sync()
        store.update(mine, ["assigneeId": "1", "assigneeName": "Admin"])
        store.update(bens, ["assigneeId": "5", "assigneeName": "Ben"])
        store.updateProject("2", ["teamId": "7", "teamName": "WG"])
        await store.sync()
        XCTAssertEqual(TaskFilter.presets(for: store).first?.id, "mine")
        let today = LocalDate(2026, 10, 19)!
        let me = TaskFilter(id: "x", title: "", icon: "", assigned: .me)
        let others = TaskFilter(id: "y", title: "", icon: "", assigned: .others)
        XCTAssertEqual(store.index.open.filter { me.matches($0, store: store, today: today) }.map(\.id), [mine])
        XCTAssertEqual(store.index.open.filter { others.matches($0, store: store, today: today) }.map(\.id), [bens])
    }

    func testTheTeamsTheirMembersAndThePlanAreRead() async throws {
        let store = store()
        await store.sync()
        let api = try XCTUnwrap(store.api)
        let teams = try await api.teams()
        XCTAssertEqual(teams.first?.name, "WG")
        XCTAssertEqual(teams.first?.isOwner, true)
        let members = try await api.teamMembers("7")
        XCTAssertEqual(members.map(\.name), ["Admin", "Ben"])
        XCTAssertEqual(members.first?.isMe, true)
        let plan = try await api.plan(team: "7", from: LocalDate(2026, 10, 21))
        XCTAssertTrue(plan.anyPlan)
        XCTAssertEqual(plan.weekStart, LocalDate(2026, 10, 19))
        XCTAssertEqual(plan.entries(of: members[1]).first?.isNext, true)
        XCTAssertEqual(plan.entries(of: members[0]).first?.doneBy, "Admin")
        XCTAssertTrue(plan.unassigned.isEmpty)
        XCTAssertEqual(PutzplanView.monday(of: LocalDate(2026, 10, 25)!), LocalDate(2026, 10, 19))
    }

    func testLabelsAreChanged() async throws {
        let store = store()
        await store.sync()
        store.updateLabel("30", ["name": "anrufen", "color": "#eb8909", "isFavorite": true])
        XCTAssertEqual(store.index.labelsByID["30"]?.isFavorite, true)
        await store.sync()
        XCTAssertTrue(matdo.calls.contains("PATCH labels/30"))
    }
}

/// The keywords of a list on this iPhone are its settings (with the sync: the account's, as ThixDo reads them); the quick add reads them at once.
@MainActor
final class ParityLocalTests: XCTestCase {
    func testTheKeywordsOfAListOnThisIPhoneAreKeptAndRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Parity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let connection = Connection(id: "parity-local", kind: .local, name: "Mein iPhone", server: "", accountName: nil)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder, token: { nil })
        store.today = { LocalDate(2026, 10, 19)! }
        let project = store.addProject(name: "EIMER", color: "#246fe0")
        var words = store.data.settings?.keywords ?? [:]
        words[.project] = ["Kunde"]
        store.setKeywords(words)
        let id = try XCTUnwrap(store.quickAdd("Kunde EIMER Angebot schreiben"))
        XCTAssertEqual(store.data.tasks[id]?.projectId, project)
        XCTAssertEqual(store.data.tasks[id]?.content, "Angebot schreiben")
        await store.flush()

        let again = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder, token: { nil })
        XCTAssertEqual(again.data.settings?.keywords[.project], ["Kunde"])
    }

    func testReorderChangesTheRecordsOfALocalList() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Parity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let connection = Connection(id: "parity-order", kind: .local, name: "Mein iPhone", server: "", accountName: nil)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder, token: { nil })
        let a = try XCTUnwrap(store.quickAdd("A"))
        let b = try XCTUnwrap(store.quickAdd("B"))
        store.reorder([b, a])
        XCTAssertEqual(store.index.byProject[DoProject.inboxID]?.map(\.id), [b, a])
        XCTAssertTrue(store.snapshotForTests.queue.isEmpty)
    }
}

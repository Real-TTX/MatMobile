import MatKit
import XCTest
@testable import MatDo

/// A list on this iPhone: the records of a ThixCloud list in a file of their own, no account, no network.
@MainActor
final class LocalStoreTests: XCTestCase {
    var folder: URL!
    let connection = Connection(id: "local-test", kind: .local, name: "Mein iPhone", server: "", accountName: nil)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LocalStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func store() -> ListStore {
        // no session of its own: a local list must never ask the network (the fake has no host for it, a request would fail the sync)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder, token: { nil })
        store.today = { LocalDate(2026, 10, 19)! }
        return store
    }

    func testANewLocalListHasItsInboxAndKeywordsAtOnce() async throws {
        let store = store()
        XCTAssertTrue(store.isLocal)
        XCTAssertTrue(store.keepsRecords)
        XCTAssertEqual(store.data.inbox?.id, DoProject.inboxID)
        XCTAssertEqual(store.data.projects.count, 1)
        XCTAssertNotNil(store.data.settings)
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(store.pending, 0)
        XCTAssertTrue(store.snapshotForTests.dirty.isEmpty, "nothing waits to be pushed")
        XCTAssertTrue(store.snapshotForTests.queue.isEmpty)
    }

    func testQuickAddReadsTheTextAndMakesTheLabel() async throws {
        let store = store()
        let id = try XCTUnwrap(store.quickAdd("Mama anrufen morgen um 15 Uhr @telefon p1"))
        let task = try XCTUnwrap(store.data.tasks[id])
        XCTAssertFalse(PendingOp.isLocal(id), "a GUID as in the cloud, no id of a queue")
        XCTAssertEqual(task.content, "Mama anrufen")
        XCTAssertEqual(task.projectId, DoProject.inboxID)
        XCTAssertEqual(task.dueDate, LocalDate(2026, 10, 20))
        XCTAssertEqual(task.dueTime?.minutes, 15 * 60)
        XCTAssertEqual(task.priority, 1)
        let label = try XCTUnwrap(store.data.label(named: "telefon"))
        XCTAssertEqual(task.labels, [label.id])
        XCTAssertEqual(store.pending, 0)
    }

    func testARepeatingTaskMovesOnAndReopenTakesItBack() async throws {
        let store = store()
        let id = try XCTUnwrap(store.quickAdd("Müll rausbringen jeden Montag"))
        XCTAssertEqual(store.data.tasks[id]?.dueDate, LocalDate(2026, 10, 19))
        store.complete(id)
        let moved = try XCTUnwrap(store.data.tasks[id])
        XCTAssertFalse(moved.isCompleted)
        XCTAssertEqual(moved.dueDate, LocalDate(2026, 10, 26))
        XCTAssertEqual(moved.completions.count, 1)
        store.reopen(id)
        XCTAssertEqual(store.data.tasks[id]?.dueDate, LocalDate(2026, 10, 19))
        XCTAssertTrue(store.data.tasks[id]?.completions.isEmpty == true)
    }

    func testTheListSurvivesARestart() async throws {
        let first = store()
        let project = first.addProject(name: "Garten", color: "#2e7d32")
        let id = try XCTUnwrap(first.quickAdd("Hecke schneiden", defaults: QuickDefaults(projectId: project)))
        first.complete(try XCTUnwrap(first.quickAdd("Rasen mähen")))
        await first.flush()
        let file = try XCTUnwrap(first.fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // the app starts again: the same list from the disk
        let second = store()
        XCTAssertEqual(second.data.tasks[id]?.content, "Hecke schneiden")
        XCTAssertEqual(second.data.tasks[id]?.projectId, project)
        XCTAssertEqual(second.data.tasks.count, 2)
        XCTAssertEqual(second.data.tasks.values.filter(\.isCompleted).count, 1)
        XCTAssertEqual(second.data.projects.count, 2)
        XCTAssertEqual(second.data.inbox?.id, DoProject.inboxID)
        // the file is the records of FORMAT.md, as the cloud has them
        let json = try JSONValue.parse(String(decoding: try Data(contentsOf: file), as: UTF8.self))
        XCTAssertEqual(json["data"]?["tasks"]?[id]?["content"], "Hecke schneiden")
    }

    func testDeletingTheListRemovesItsData() async throws {
        let store = store()
        store.quickAdd("Weg damit")
        await store.flush()
        let file = try XCTUnwrap(store.fileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        store.forget()
        store.quickAdd("nach dem Löschen")
        await store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(self.store().data.tasks.isEmpty)
    }

    func testMovingIntoThixCloudJoinsProjectsAndLabelsAndPushesEverything() async throws {
        let cloud = FakeCloud()
        FakeServerProtocol.register(cloud, host: "cloud.local-move.test")
        defer { FakeServerProtocol.unregister(host: "cloud.local-move.test") }
        let target = ListStore(connection: Connection(id: "c-move", kind: .matcloud, name: "ThixCloud", server: "https://cloud.local-move.test", accountName: "Anna"),
                               session: FakeServerProtocol.session(), folder: nil, token: { "tok" })
        target.today = { LocalDate(2026, 10, 19)! }
        await target.sync()
        let work = target.addProject(name: "Arbeit", color: "#1565c0")
        target.addLabel(name: "telefon", color: "#808080")
        await target.sync()

        let local = store()
        let localWork = local.addProject(name: "arbeit", color: "#ff0000")
        local.addSection(localWork, name: "Kunden")
        let section = try XCTUnwrap(local.data.projects[localWork]?.sections.first?.id)
        let inInbox = try XCTUnwrap(local.quickAdd("Mama anrufen @telefon"))
        let inWork = try XCTUnwrap(local.quickAdd("Angebot schreiben", defaults: QuickDefaults(projectId: localWork, sectionId: section)))
        let garden = local.addProject(name: "Garten", color: "#2e7d32")
        let inGarden = try XCTUnwrap(local.quickAdd("Hecke schneiden", defaults: QuickDefaults(projectId: garden)))

        XCTAssertEqual(target.adopt(local.data), 3)
        await target.sync()
        XCTAssertEqual(target.state, .ok)
        XCTAssertEqual(target.pending, 0)
        XCTAssertEqual(cloud.record("tasks", inInbox)?["projectId"], "inbox")
        XCTAssertEqual(cloud.record("tasks", inWork)?["projectId"], .string(work), "the project of the same name is joined")
        let joined = try XCTUnwrap(target.data.projects[work]?.sections.first)
        XCTAssertEqual(joined.name, "Kunden")
        XCTAssertEqual(cloud.record("tasks", inWork)?["sectionId"], .string(joined.id))
        XCTAssertEqual(cloud.record("tasks", inGarden)?["projectId"], .string(garden))
        XCTAssertNotNil(cloud.record("projects", garden))
        XCTAssertEqual(cloud.all("labels").count, 1, "the label of the same name is joined")
        XCTAssertEqual(cloud.record("tasks", inInbox)?["labels"]?.array?.first, cloud.all("labels").first?["id"])
        XCTAssertEqual(cloud.all("projects").filter { $0["isInbox"] == true }.count, 1)
    }
}

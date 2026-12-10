import MatKit
import XCTest
@testable import MatDo

/// The schedule sheet's arithmetic (`Schedule`) – the quick days, what a choice keeps and clears, the fields it sends.
final class ScheduleTests: XCTestCase {
    private func days(_ today: LocalDate) -> [String] {
        Schedule.quickDays(today: today).map { "\($0.quick.rawValue) \($0.date.iso)" }
    }

    func testTheQuickDaysWithTheDayEachOneMeans() {
        // Monday 19 Oct 2026
        XCTAssertEqual(days(LocalDate(2026, 10, 19)!), ["today 2026-10-19", "tomorrow 2026-10-20", "laterThisWeek 2026-10-21", "weekend 2026-10-24",
                                                       "nextWeek 2026-10-26"])
        // Thursday: no "later this week"
        XCTAssertEqual(days(LocalDate(2026, 10, 22)!), ["today 2026-10-22", "tomorrow 2026-10-23", "weekend 2026-10-24", "nextWeek 2026-10-26"])
        // Friday: the weekend is tomorrow
        XCTAssertEqual(days(LocalDate(2026, 10, 23)!), ["today 2026-10-23", "tomorrow 2026-10-24", "nextWeek 2026-10-26"])
        // Sunday: the weekend is today (as MatDo), next week is tomorrow's Monday
        XCTAssertEqual(days(LocalDate(2026, 10, 25)!), ["today 2026-10-25", "tomorrow 2026-10-26", "nextWeek 2026-10-26"])
    }

    func testANewDayKeepsTheTimeAndARepeatingTaskMovesOnlyThisOccurrence() {
        let today = LocalDate(2026, 10, 19)!
        let was = DueValue(date: today, time: LocalTime(18, 0), rule: "w:1:1")
        let moved = Schedule.resolve(DueValue(date: LocalDate(2026, 10, 21), time: was.time, rule: was.rule), was: was, today: today)
        XCTAssertEqual(moved, DueValue(date: LocalDate(2026, 10, 21), time: LocalTime(18, 0), rule: "w:1:1"), "a Wednesday stays a Wednesday")

        // a rule chosen anew starts on its first day on or after the day
        let weekly = Schedule.resolve(DueValue(date: LocalDate(2026, 10, 21), rule: "w:1:5"), was: DueValue(), today: today)
        XCTAssertEqual(weekly.date, LocalDate(2026, 10, 23))
        // a rule without a day: from today
        XCTAssertEqual(Schedule.resolve(DueValue(rule: "d:1"), was: DueValue(), today: today).date, today)
        // no day: no time, no repetition
        XCTAssertEqual(Schedule.resolve(DueValue(time: LocalTime(9, 0)), was: was, today: today), DueValue())
    }

    func testOnlyTheFieldsThatChangeAreSent() {
        var task = DoTask.new(content: "Müll", projectId: "inbox", by: "t")
        task.dueDate = LocalDate(2026, 10, 19)
        task.dueTime = LocalTime(7, 30)
        task.recurrence = "w:1:1"
        task.recurrenceText = "jeden Montag"
        let moved = Schedule.changes(task, to: DueValue(date: LocalDate(2026, 10, 20), time: LocalTime(7, 30), rule: "w:1:1"))
        XCTAssertEqual(moved, ["dueDate": "2026-10-20"])

        let cleared = Schedule.changes(task, to: DueValue())
        XCTAssertEqual(cleared["dueDate"], .null)
        XCTAssertEqual(cleared["dueTime"], .null)
        XCTAssertEqual(cleared["recurrence"], .null)
        XCTAssertEqual(cleared["recurrenceText"], .null)

        let daily = Schedule.changes(task, to: DueValue(date: LocalDate(2026, 10, 19), time: nil, rule: "d:1"))
        XCTAssertEqual(daily["dueTime"], .null)
        XCTAssertEqual(daily["recurrence"], "d:1")
        XCTAssertNotNil(daily["recurrenceText"]?.string)
        XCTAssertNil(daily["dueDate"])
    }

    func testOverdueTasksMovedTogetherKeepTheirOwnTimeAndRepetition() {
        var weekly = DoTask.new(content: "Müll", projectId: "inbox", by: "t")
        weekly.dueDate = LocalDate(2026, 10, 12)
        weekly.dueTime = LocalTime(7, 30)
        weekly.recurrence = "w:1:1"
        var plain = DoTask.new(content: "Brief", projectId: "inbox", by: "t")
        plain.dueDate = LocalDate(2026, 10, 15)

        let day = LocalDate(2026, 10, 21)!
        XCTAssertEqual(Schedule.moved(weekly, to: day), DueValue(date: day, time: LocalTime(7, 30), rule: "w:1:1"))
        XCTAssertEqual(Schedule.changes(weekly, to: Schedule.moved(weekly, to: day)), ["dueDate": "2026-10-21"], "only this occurrence moves")
        XCTAssertEqual(Schedule.moved(plain, to: day), DueValue(date: day))
        XCTAssertEqual(Schedule.moved(weekly, to: nil), DueValue(), "no date clears time and repetition")
    }
}

/// Deleting and scheduling through the store, in every kind of list: on this iPhone, synced with ThixCloud, a MatDo – the task goes with its
/// sub-tasks, here and on the server, and stays gone (a restart, the widgets' snapshot, MatDo's answer to an earlier change).
@MainActor
final class TaskActionStoreTests: XCTestCase {
    var folder: URL!
    var cloud: FakeCloud!
    var matdo: FakeMatDo!
    let today = LocalDate(2026, 10, 19)!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TaskActionTests-\(UUID().uuidString)", isDirectory: true)
        WidgetFeed.folderOverride = folder.appendingPathComponent("Widgets", isDirectory: true)
        cloud = FakeCloud()
        FakeServerProtocol.register(cloud, host: "actions-cloud.test")
        matdo = FakeMatDo()
        FakeServerProtocol.register(matdo, host: "actions-matdo.test")
    }

    override func tearDown() async throws {
        FakeServerProtocol.unregister(host: "actions-cloud.test")
        FakeServerProtocol.unregister(host: "actions-matdo.test")
        WidgetFeed.folderOverride = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func local() -> ListStore {
        let connection = Connection(id: "actions-local", kind: .local, name: "Mein iPhone", server: "", accountName: nil)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder.appendingPathComponent("Lists"), token: { nil })
        store.today = { self.today }
        return store
    }

    private func synced() -> ListStore {
        let connection = Connection(id: "actions-cloud", kind: .local, name: "ThixCloud", server: "https://actions-cloud.test", accountName: "Anna")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "tok" })
        store.today = { self.today }
        return store
    }

    private func server() -> ListStore {
        let connection = Connection(id: "actions-matdo", kind: .matdo, name: "Firma", server: "https://actions-matdo.test", accountName: "Admin")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "mdo_test" })
        store.today = { self.today }
        return store
    }

    private func widgetTasks(_ store: ListStore) -> Set<String> {
        WidgetFeed.write(WidgetSync.snapshot([store], current: store.connection.id))
        return Set(WidgetFeed.read().list(nil)?.tasks.map(\.id) ?? [])
    }

    func testDeletingOnThisIPhoneTakesTheSubTasksAlongAndStaysDeleted() async throws {
        let store = local()
        let parent = try XCTUnwrap(store.quickAdd("Umzug planen heute"))
        let child = try XCTUnwrap(store.quickAdd("Kartons holen", defaults: QuickDefaults(parentId: parent)))
        let other = try XCTUnwrap(store.quickAdd("Milch kaufen heute"))
        XCTAssertEqual(widgetTasks(store), [parent, child, other])

        store.delete(parent)
        XCTAssertNil(store.data.tasks[parent])
        XCTAssertNil(store.data.tasks[child])
        XCTAssertFalse(store.index.open.contains { $0.id == parent || $0.id == child }, "the lists no longer show it")
        XCTAssertEqual(widgetTasks(store), [other], "nor the widgets")

        await store.flush()
        let again = local()
        XCTAssertNil(again.data.tasks[parent], "still gone after a restart")
        XCTAssertNil(again.data.tasks[child])
        XCTAssertNotNil(again.data.tasks[other])
    }

    func testDeletingInAListSyncedWithThixCloudLeavesTombstones() async throws {
        let store = synced()
        await store.sync()
        let parent = try XCTUnwrap(store.quickAdd("Umzug planen"))
        let child = try XCTUnwrap(store.quickAdd("Kartons holen", defaults: QuickDefaults(parentId: parent)))
        await store.sync()
        XCTAssertNotNil(cloud.record("tasks", child))

        store.delete(parent)
        XCTAssertNil(store.data.tasks[parent])
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(store.pending, 0)
        XCTAssertTrue(cloud.item("tasks", parent)?.isDeleted == true)
        XCTAssertTrue(cloud.item("tasks", child)?.isDeleted == true)
        await store.sync()
        XCTAssertNil(store.data.tasks[parent], "the pull does not bring it back")
        XCTAssertNil(store.data.tasks[child])
    }

    func testDeletingInAMatDoListDeletesItThereAndAnEarlierChangeDoesNotBringItBack() async throws {
        let parent = matdo.addTask("Bericht", due: today)
        let store = server()
        await store.sync()
        let child = try XCTUnwrap(store.quickAdd("Zahlen holen", defaults: QuickDefaults(parentId: parent)))
        await store.sync()
        let childID = try XCTUnwrap(matdo.tasks.first { $0.content == "Zahlen holen" }?.id)
        XCTAssertNil(store.data.tasks[child])

        // offline: a change, then the delete – replayed in order, MatDo's answer to the change must not show the task again
        matdo.offline = true
        store.update(parent, ["priority": 1])
        store.delete(parent)
        XCTAssertNil(store.data.tasks[parent])
        XCTAssertNil(store.data.tasks[childID], "the sub-task goes along at once")
        matdo.offline = false
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(store.pending, 0)
        XCTAssertNil(matdo.data.tasks[parent], "deleted in MatDo")
        XCTAssertNil(matdo.data.tasks[childID])
        XCTAssertNil(store.data.tasks[parent])
        XCTAssertNil(store.data.tasks[childID])
        XCTAssertNil(store.message)
    }

    func testScheduleChangesOnlyTheDateFieldsInEveryKindOfList() async throws {
        // on this iPhone: the record
        let store = local()
        let id = try XCTUnwrap(store.quickAdd("Müll rausbringen jeden Montag um 7 Uhr"))
        XCTAssertEqual(store.data.tasks[id]?.recurrence, "w:1:1")
        let value = Schedule.resolve(DueValue(date: today.adding(days: 1), time: LocalTime(7, 0), rule: "w:1:1"),
                                     was: DueValue(store.data.tasks[id]!), today: today)
        store.schedule(id, value)
        XCTAssertEqual(store.data.tasks[id]?.dueDate, today.adding(days: 1))
        XCTAssertEqual(store.data.tasks[id]?.dueTime, LocalTime(7, 0))
        XCTAssertEqual(store.data.tasks[id]?.recurrence, "w:1:1", "only this occurrence moved")

        // MatDo: a PATCH of the date fields, the time and the repetition cleared there too
        let task = matdo.addTask("Angebot", due: today)
        let remote = server()
        await remote.sync()
        remote.schedule(task, DueValue(date: today.adding(days: 7), time: LocalTime(9, 30), rule: nil))
        await remote.sync()
        XCTAssertEqual(remote.pending, 0)
        XCTAssertEqual(matdo.data.tasks[task]?.dueDate, today.adding(days: 7))
        XCTAssertEqual(matdo.data.tasks[task]?.dueTime, LocalTime(9, 30))
        remote.schedule(task, DueValue())
        await remote.sync()
        XCTAssertNil(matdo.data.tasks[task]?.dueDate)
        XCTAssertNil(matdo.data.tasks[task]?.dueTime)

        // ThixCloud: the record goes up
        let cloudStore = synced()
        await cloudStore.sync()
        let up = try XCTUnwrap(cloudStore.quickAdd("Packliste"))
        cloudStore.schedule(up, DueValue(date: today.adding(days: 5)))
        await cloudStore.sync()
        XCTAssertEqual(cloud.record("tasks", up)?["dueDate"], "2026-10-24")
    }
}

import MatKit
import XCTest
@testable import MatDo

/// The calendar of a project (`ProjectCalendar`, the port of MatDo's – the same expected days as its `ProjectCalendarTests` and ThixDo's): the period of a
/// month or a week, the paging, the later dates of a repeating task, the order of a day; and the field `view` of a project (`ProjectLayout`).
final class ProjectCalendarTests: XCTestCase {
    let thursday = LocalDate(2026, 12, 10)!

    private func task(_ id: String, due: LocalDate?, rule: String? = nil, time: LocalTime? = nil, priority: Int = 4) -> DoTask {
        var task = DoTask.new(content: "T\(id)", projectId: "p", by: "t")
        task.fields["id"] = .string(id)
        task.dueDate = due
        task.dueTime = time
        task.recurrence = rule
        task.priority = priority
        return task
    }

    func testAMonthIsTheWeeksThatHoldItAndAWeekIsMondayToSunday() {
        let month = ProjectCalendar.range(.month, thursday)
        XCTAssertEqual(month.from, LocalDate(2026, 11, 30))
        XCTAssertEqual(month.to, LocalDate(2027, 1, 3))
        let week = ProjectCalendar.range(.week, LocalDate(2026, 12, 13)!)
        XCTAssertEqual(week.from, LocalDate(2026, 12, 7))
        XCTAssertEqual(week.to, LocalDate(2026, 12, 13))
        XCTAssertEqual(ProjectCalendar.weekNumber(LocalDate(2026, 12, 7)!), 50)
        XCTAssertEqual(ProjectCalendar.weekNumber(LocalDate(2026, 12, 28)!), 53)
        XCTAssertEqual(ProjectCalendar.weekNumber(LocalDate(2027, 1, 4)!), 1)
        XCTAssertEqual(ProjectCalendar.step(.month, thursday, by: 1), LocalDate(2027, 1, 1))
        XCTAssertEqual(ProjectCalendar.step(.month, LocalDate(2026, 12, 31)!, by: -1), LocalDate(2026, 11, 1))
        XCTAssertEqual(ProjectCalendar.step(.week, thursday, by: 1), LocalDate(2026, 12, 17))
    }

    func testARepeatingTaskShowsItsLaterDatesUntilItsEnd() {
        let days = ProjectCalendar.occurrences("d:3", due: thursday, from: LocalDate(2026, 11, 30)!, to: LocalDate(2027, 1, 3)!).filter { $0.month == 12 }.map(\.day)
        XCTAssertEqual(days, [13, 16, 19, 22, 25, 28, 31])
        XCTAssertEqual(ProjectCalendar.occurrences("w:1:2;u=2026-12-22", due: LocalDate(2026, 12, 15), from: thursday, to: LocalDate(2027, 1, 3)!),
                       [LocalDate(2026, 12, 22)!])
        XCTAssertTrue(ProjectCalendar.occurrences("d:3;c", due: thursday, from: thursday, to: LocalDate(2027, 1, 3)!).isEmpty, "from the check-off: none")
        XCTAssertTrue(ProjectCalendar.occurrences(nil, due: thursday, from: thursday, to: LocalDate(2027, 1, 3)!).isEmpty)
        XCTAssertTrue(ProjectCalendar.occurrences("w:1", due: LocalDate(2026, 11, 25), from: LocalDate(2026, 11, 30)!, to: LocalDate(2027, 1, 3)!)
            .contains(LocalDate(2026, 12, 2)!), "an overdue task still rolls into the month")
    }

    func testTheDaysHoldTheTasksTimeFirstAndMarkTheLaterDates() {
        let tasks = [task("1", due: thursday, priority: 1), task("2", due: thursday, time: LocalTime(9, 0)), task("3", due: LocalDate(2026, 12, 8), rule: "d:2"),
                     task("4", due: nil), task("5", due: LocalDate(2027, 3, 1))]
        let days = ProjectCalendar.days(.week, anchor: thursday, today: thursday, tasks: tasks)
        XCTAssertEqual(days.count, 7)
        let day = try? XCTUnwrap(days.first { $0.date == thursday })
        XCTAssertEqual(day?.isToday, true)
        XCTAssertEqual(day?.items.map(\.task.id), ["2", "1", "3"])
        XCTAssertEqual(day?.items.last?.occurrence, true)
        XCTAssertEqual(days.reduce(0) { $0 + $1.items.filter { $0.task.id == "3" }.count }, 3)
        XCTAssertFalse(days.contains { $0.items.contains { ["4", "5"].contains($0.task.id) } })
        XCTAssertTrue(ProjectCalendar.days(.month, anchor: thursday, today: thursday, tasks: tasks).contains { !$0.inPeriod })
    }

    func testTheViewOfAProjectAndANewerClientsView() {
        var project = DoProject.new(name: "Haus", sortOrder: 1, by: "t")
        XCTAssertEqual(project.layout, .list, "without the field: the list")
        project.fields["view"] = "board"
        XCTAssertEqual(project.layout, .board)
        project.fields["view"] = "timeline"
        XCTAssertEqual(project.layout, .list, "a newer client's view shows as the list")
        XCTAssertEqual(project.fields["view"], "timeline", "and stays in the record")
    }
}

/// The layouts through the store: the view saved with the project (this iPhone, MatDo's `PATCH`), a card moved into another column with its sub-tasks
/// and the column's order, a task moved onto a day of the calendar (only this date).
@MainActor
final class ProjectLayoutStoreTests: XCTestCase {
    var folder: URL!
    var matdo: FakeMatDo!
    let today = LocalDate(2026, 10, 19)!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ProjectLayoutTests-\(UUID().uuidString)", isDirectory: true)
        WidgetFeed.folderOverride = folder.appendingPathComponent("Widgets", isDirectory: true)
        matdo = FakeMatDo()
        FakeServerProtocol.register(matdo, host: "layout-matdo.test")
    }

    override func tearDown() async throws {
        FakeServerProtocol.unregister(host: "layout-matdo.test")
        WidgetFeed.folderOverride = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func local() -> ListStore {
        let connection = Connection(id: "layout-local", kind: .local, name: "Mein iPhone", server: "", accountName: nil)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder.appendingPathComponent("Lists"), token: { nil })
        store.today = { self.today }
        return store
    }

    func testTheViewIsSavedWithTheProjectOnThisIPhone() async throws {
        let store = local()
        let id = store.addProject(name: "Haus", color: "#299438")
        XCTAssertEqual(store.data.projects[id]?.layout, .list)
        store.updateProject(id, ["view": "calendar"])
        XCTAssertEqual(store.data.projects[id]?.layout, .calendar)
        await store.flush()
        XCTAssertEqual(local().data.projects[id]?.layout, .calendar, "still after a restart")
    }

    func testACardMovesIntoAnotherColumnWithItsSubTasksAndTheOrder() throws {
        let store = local()
        let id = store.addProject(name: "Haus", color: "#299438")
        store.addSection(id, name: "Planung")
        store.addSection(id, name: "Erledigen")
        let sections = try XCTUnwrap(store.data.projects[id]?.sections)
        let beet = try XCTUnwrap(store.quickAdd("Hochbeet", defaults: QuickDefaults(projectId: id, sectionId: sections[0].id)))
        let holz = try XCTUnwrap(store.quickAdd("Holz", defaults: QuickDefaults(parentId: beet)))
        let hecke = try XCTUnwrap(store.quickAdd("Hecke", defaults: QuickDefaults(projectId: id, sectionId: sections[1].id)))
        let board = ProjectBoardView(store: store, projectID: id, options: ViewOptions(sort: .manual), addSection: {}, renameSection: { _ in })

        let target = ProjectBoardView.Column(section: sections[1], tasks: [store.data.tasks[hecke]!])
        XCTAssertTrue(board.drop([beet], into: target, before: store.data.tasks[hecke]))
        XCTAssertEqual(store.data.tasks[beet]?.sectionId, sections[1].id)
        XCTAssertEqual(store.data.tasks[holz]?.sectionId, sections[1].id, "the sub-task goes along")
        XCTAssertLessThan(store.data.tasks[beet]!.sortOrder, store.data.tasks[hecke]!.sortOrder, "dropped onto Hecke: before it")

        // a sub-task dropped on its own is a card of its own, in the column without a section
        XCTAssertTrue(board.drop([holz], into: ProjectBoardView.Column(section: nil, tasks: []), before: nil))
        XCTAssertNil(store.data.tasks[holz]?.sectionId)
        XCTAssertNil(store.data.tasks[holz]?.parentId)
        XCTAssertFalse(board.drop(["gibt-es-nicht"], into: target, before: nil))
    }

    func testAMatDoListSendsTheViewAndAMoveOntoADay() async throws {
        let taskID = matdo.addTask("Bericht", due: today)
        let connection = Connection(id: "layout-matdo", kind: .matdo, name: "Firma", server: "https://layout-matdo.test", accountName: "Admin")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "mdo_test" })
        store.today = { self.today }
        await store.sync()
        let project = try XCTUnwrap(store.data.tasks[taskID]?.projectId)
        store.updateProject(project, ["view": "board"])
        await store.sync()
        XCTAssertEqual(store.state, .ok)
        XCTAssertEqual(matdo.data.projects[project]?.layout, .board, "MatDo has it")
        XCTAssertTrue(matdo.calls.contains("PATCH projects/\(project)"))

        var task = try XCTUnwrap(store.data.tasks[taskID])
        store.update(taskID, ["dueTime": "17:00", "recurrence": "w:1:1"])
        await store.sync()
        task = try XCTUnwrap(store.data.tasks[taskID])
        store.schedule(taskID, Schedule.moved(task, to: today.adding(days: 2)))
        await store.sync()
        XCTAssertEqual(matdo.data.tasks[taskID]?.dueDate, today.adding(days: 2))
        XCTAssertEqual(matdo.data.tasks[taskID]?.dueTime, LocalTime(17, 0), "the time stays")
        XCTAssertEqual(matdo.data.tasks[taskID]?.recurrence, "w:1:1", "only this date moves")
    }
}

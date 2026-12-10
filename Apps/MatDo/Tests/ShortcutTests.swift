import AppIntents
import MatKit
import XCTest
@testable import MatDo

/// Siri and Shortcuts (`App/Intents`): the intents run against the lists the tests give (`IntentLists.override`) – a list on this iPhone, and a MatDo
/// (`FakeMatDo`) whose changes go through the queue and its sync.
@MainActor
final class ShortcutTests: XCTestCase {
    var folder: URL!
    var matdo: FakeMatDo!
    /// Monday 19 Oct 2026
    let today = LocalDate(2026, 10, 19)!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShortcutTests-\(UUID().uuidString)", isDirectory: true)
        WidgetFeed.folderOverride = folder.appendingPathComponent("Widgets", isDirectory: true)
        matdo = FakeMatDo()
        FakeServerProtocol.register(matdo, host: "shortcuts-matdo.test")
        IntentLists.syncWait = 10
    }

    override func tearDown() async throws {
        IntentLists.override = nil
        IntentLists.syncWait = 6
        FakeServerProtocol.unregister(host: "shortcuts-matdo.test")
        WidgetFeed.folderOverride = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func local(_ id: String = "shortcuts-local", name: String = "Mein iPhone") -> ListStore {
        let connection = Connection(id: id, kind: .local, name: name, server: "", accountName: nil)
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: folder.appendingPathComponent("Lists"), token: { nil })
        store.today = { self.today }
        return store
    }

    private func server() async -> ListStore {
        let connection = Connection(id: "shortcuts-matdo", kind: .matdo, name: "Firma", server: "https://shortcuts-matdo.test", accountName: "Admin")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "mdo_test" })
        store.today = { self.today }
        await store.sync()
        return store
    }

    private func use(_ stores: ListStore..., current: String? = nil) {
        IntentLists.override = IntentLists(stores: stores, currentID: current ?? stores.first?.connection.id)
    }

    private func moment(_ date: LocalDate, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        date.date(time: LocalTime(hour, minute))
    }

    // MARK: add

    func testAddingToAListOnThisIPhoneTheChoicesWinOverTheText() async throws {
        let store = local()
        use(store)
        let work = store.addProject(name: "Arbeit", color: "#246fe0")
        store.addSection(work, name: "Planung")
        let section = try XCTUnwrap(store.data.projects[work]?.sections.first)
        let phone = store.addLabel(name: "telefon", color: "#808080")

        var intent = AddTaskIntent()
        intent.text = "Angebot schreiben morgen p3"
        intent.project = ProjectEntity(store.data.projects[work]!, in: store)
        intent.section = SectionEntity(id: EntityID.make(store.connection.id, work, section.id), name: section.name, projectName: "Arbeit")
        intent.labels = [LabelEntity(id: EntityID.make(store.connection.id, phone), name: "telefon", listName: "Mein iPhone"),
                         LabelEntity(id: EntityID.make(store.connection.id, "+kunde"), name: "kunde", listName: "Mein iPhone")]
        intent.priority = .p1
        intent.due = moment(LocalDate(2026, 10, 21)!, 17, 30)
        intent.deadline = moment(LocalDate(2026, 10, 23)!)
        intent.details = "Mit Preisen"
        let entity = try await intent.run()

        let task = try XCTUnwrap(store.data.tasks[entity.taskID])
        XCTAssertEqual(task.content, "Angebot schreiben")
        XCTAssertEqual(task.projectId, work)
        XCTAssertEqual(task.sectionId, section.id)
        XCTAssertEqual(task.priority, 1, "the choice wins over p3 of the text")
        XCTAssertEqual(task.dueDate, LocalDate(2026, 10, 21), "the choice wins over “morgen”")
        XCTAssertEqual(task.dueTime, LocalTime(17, 30))
        XCTAssertEqual(task.deadlineDate, LocalDate(2026, 10, 23))
        XCTAssertEqual(task.description, "Mit Preisen")
        let kunde = try XCTUnwrap(store.data.label(named: "kunde"), "a new label is made")
        XCTAssertEqual(Set(task.labels), [phone, kunde.id])

        XCTAssertEqual(entity.title, "Angebot schreiben")
        XCTAssertEqual(entity.project, "Arbeit")
        XCTAssertEqual(entity.list, "Mein iPhone")
        XCTAssertEqual(entity.priority, .p1)
        XCTAssertEqual(Set(entity.labels), ["telefon", "kunde"])
        XCTAssertEqual(entity.due, moment(LocalDate(2026, 10, 21)!, 17, 30))
        XCTAssertEqual(entity.link, WidgetLink.url("task", task.id, list: store.connection.id))
        XCTAssertFalse(entity.isCompleted)
    }

    func testTheTextAloneAndARepetitionInWords() async throws {
        let store = local()
        use(store)
        var plain = AddTaskIntent(text: "Milch kaufen heute um 18 Uhr")
        let milk = try await plain.run()
        let task = try XCTUnwrap(store.data.tasks[milk.taskID])
        XCTAssertEqual(task.projectId, store.data.inbox?.id, "no project chosen: the inbox")
        XCTAssertEqual(task.dueDate, today)
        XCTAssertEqual(task.dueTime, LocalTime(18, 0))
        XCTAssertEqual(milk.project, String(localized: "Inbox"))

        var repeating = AddTaskIntent(text: "Müll rausbringen")
        repeating.repetition = "jeden Donnerstag"
        let bin = try await repeating.run()
        let binTask = try XCTUnwrap(store.data.tasks[bin.taskID])
        XCTAssertNotNil(binTask.recurrence)
        XCTAssertEqual(binTask.dueDate, LocalDate(2026, 10, 22), "the first Thursday")
        XCTAssertNotNil(bin.repetition)

        var unreadable = AddTaskIntent(text: "Blumen gießen")
        unreadable.repetition = "ab und zu"
        do {
            _ = try await unreadable.run()
            XCTFail("a repetition MatDo cannot read is refused")
        } catch ShortcutError.unreadableRepetition {}
        XCTAssertFalse(store.data.tasks.values.contains { $0.content == "Blumen gießen" }, "nothing is made when the shortcut is refused")

        _ = try await AddTaskIntent(text: "Über Siri").perform()
        XCTAssertTrue(store.data.tasks.values.contains { $0.content == "Über Siri" })
    }

    func testAProjectOfAnotherListIsRefusedAndWithoutAListItsListIsTaken() async throws {
        let home = local()
        let other = local("shortcuts-other", name: "Familie")
        use(home, other)
        let garden = other.addProject(name: "Garten", color: "#299438")
        let gardenEntity = ProjectEntity(other.data.projects[garden]!, in: other)

        var intent = AddTaskIntent(text: "Rasen mähen")
        intent.project = gardenEntity
        let made = try await intent.run()
        XCTAssertEqual(made.listID, other.connection.id, "no list chosen: the project's")
        XCTAssertEqual(other.data.tasks[made.taskID]?.projectId, garden)

        intent.list = ListEntity(id: home.connection.id, name: home.connection.name)
        do {
            _ = try await intent.run()
            XCTFail("a project of another list")
        } catch ShortcutError.projectElsewhere(let name) {
            XCTAssertEqual(name, "Familie")
        }

        var assign = AddTaskIntent(text: "Bad putzen")
        assign.assignee = MemberEntity(id: EntityID.make(home.connection.id, "inbox", "5"), name: "Ben")
        do {
            _ = try await assign.run()
            XCTFail("a list on this iPhone has no teams")
        } catch ShortcutError.notATeamProject {}
        XCTAssertFalse(home.data.tasks.values.contains { $0.content == "Bad putzen" }, "nothing is made when the shortcut is refused")
    }

    // MARK: get, complete, reschedule

    func testGettingTodayUpcomingAProjectALabelAndTheOverdue() async throws {
        let store = local()
        use(store)
        let work = store.addProject(name: "Arbeit", color: "#246fe0")
        let a = try XCTUnwrap(store.quickAdd("A heute p1"))
        let b = try XCTUnwrap(store.quickAdd("B morgen @telefon"))
        let c = try XCTUnwrap(store.quickAdd("C"))
        store.setDue(c, today.adding(days: -2))
        let d = try XCTUnwrap(store.quickAdd("D", defaults: QuickDefaults(projectId: work)))
        let e = try XCTUnwrap(store.quickAdd("E in drei Wochen"))

        func ids(_ intent: GetTasksIntent) throws -> [String] { try intent.run().map(\.taskID) }

        XCTAssertEqual(try ids(GetTasksIntent(scope: .today)), [c, a], "overdue first")
        XCTAssertEqual(try ids(GetTasksIntent(scope: .upcoming)), [a, b])
        XCTAssertEqual(Set(try ids(GetTasksIntent(scope: .inbox))), [a, b, c, e])
        var overdue = GetTasksIntent(scope: .all)
        overdue.overdueOnly = true
        XCTAssertEqual(try ids(overdue), [c])
        var urgent = GetTasksIntent(scope: .all)
        urgent.priority = .p1
        XCTAssertEqual(try ids(urgent), [a])

        var project = GetTasksIntent(scope: .project)
        project.project = ProjectEntity(store.data.projects[work]!, in: store)
        XCTAssertEqual(try ids(project), [d])
        var label = GetTasksIntent(scope: .label)
        let phone = try XCTUnwrap(store.data.label(named: "telefon"))
        label.label = LabelEntity(id: EntityID.make(store.connection.id, phone.id), name: phone.name, listName: "Mein iPhone")
        XCTAssertEqual(try ids(label), [b])
        XCTAssertEqual(try ids(GetTasksIntent(scope: .assignedToMe)), [], "no team on this iPhone")

        XCTAssertEqual(TaskSpeech.say([], empty: "Nichts."), "Nichts.")
        let said = TaskSpeech.say(try GetTasksIntent(scope: .today).run(), empty: "")
        XCTAssertTrue(said.hasSuffix("C, A"), said)
        _ = try await GetTasksIntent(scope: .today).perform()
    }

    func testCompletingAndReschedulingOnThisIPhone() async throws {
        let store = local()
        use(store)
        let bin = try await AddTaskIntent(text: "Müll rausbringen jeden Montag").run()
        let (moved, next) = try await MarkTaskDoneIntent(task: bin).run()
        XCTAssertFalse(moved.isCompleted, "a repeating task moves on")
        XCTAssertEqual(store.data.tasks[bin.taskID]?.dueDate, LocalDate(2026, 10, 26))
        XCTAssertNotNil(next)

        let call = try await AddTaskIntent(text: "Zahnarzt anrufen heute um 18 Uhr").run()
        let (done, none) = try await MarkTaskDoneIntent(task: call).run()
        XCTAssertTrue(done.isCompleted)
        XCTAssertNil(none)
        XCTAssertTrue(store.data.tasks[call.taskID]?.isCompleted == true)

        let letter = try await AddTaskIntent(text: "Brief schreiben heute um 9 Uhr").run()
        let tomorrow = try await RescheduleTaskIntent(task: letter, target: .tomorrow).run()
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueDate, LocalDate(2026, 10, 20))
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueTime, LocalTime(9, 0), "the time stays")
        XCTAssertEqual(tomorrow.due, moment(LocalDate(2026, 10, 20)!, 9, 0))

        _ = try await RescheduleTaskIntent(task: letter, target: .nextWeek).run()
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueDate, LocalDate(2026, 10, 26))

        _ = try await RescheduleTaskIntent(task: letter, target: .date, date: moment(LocalDate(2026, 10, 30)!, 14, 15)).run()
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueDate, LocalDate(2026, 10, 30))
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueTime, LocalTime(14, 15))

        let cleared = try await RescheduleTaskIntent(task: letter, target: .noDate).run()
        XCTAssertNil(cleared.due)
        XCTAssertNil(store.data.tasks[letter.taskID]?.dueTime)

        _ = try await RescheduleTaskIntent(task: letter, target: .today).perform()
        XCTAssertEqual(store.data.tasks[letter.taskID]?.dueDate, today)
    }

    // MARK: a MatDo

    func testAMatDoListThroughItsQueue() async throws {
        let store = await server()
        use(store)
        let work = try XCTUnwrap(store.data.projects["2"])
        let phone = LabelEntity(id: EntityID.make(store.connection.id, "30"), name: "telefon", listName: "Firma")

        var intent = AddTaskIntent(text: "Angebot schreiben #Arbeit")
        intent.labels = [phone, LabelEntity(id: EntityID.make(store.connection.id, "+kunde"), name: "kunde", listName: "Firma")]
        intent.priority = .p2
        intent.due = moment(LocalDate(2026, 10, 22)!)
        let entity = try await intent.run()
        XCTAssertFalse(PendingOp.isLocal(entity.taskID), "MatDo's number once it answered")
        let made = try XCTUnwrap(matdo.task(entity.taskID))
        XCTAssertEqual(made.content, "Angebot schreiben")
        XCTAssertEqual(made.projectId, "2", "#Arbeit of the text")
        XCTAssertEqual(made.priority, 2)
        XCTAssertEqual(made.dueDate, LocalDate(2026, 10, 22))
        let kunde = try XCTUnwrap(matdo.data.label(named: "kunde"), "the new label is made in MatDo")
        XCTAssertEqual(Set(made.labels), ["30", kunde.id])
        XCTAssertEqual(entity.project, "Arbeit")
        XCTAssertEqual(store.pending, 0)

        // the project chosen wins over #Arbeit
        var inbox = AddTaskIntent(text: "Bericht lesen #Arbeit")
        inbox.project = ProjectEntity(store.data.projects["1"]!, in: store)
        inbox.section = nil
        let report = try await inbox.run()
        XCTAssertEqual(matdo.task(report.taskID)?.projectId, "1")

        // a section of the project
        var planned = AddTaskIntent(text: "Termine sammeln")
        planned.section = SectionEntity(id: EntityID.make(store.connection.id, "2", "20"), name: "Planung", projectName: work.name)
        let dates = try await planned.run()
        XCTAssertEqual(matdo.task(dates.taskID)?.projectId, "2")
        XCTAssertEqual(matdo.task(dates.taskID)?.sectionId, "20")

        // a team project: its members come from MatDo, the assignee goes along
        matdo.makeTeamProject("2")
        await store.sync()
        let members = await MemberQuery.members(list: store.connection.id, project: "2")
        XCTAssertEqual(members.map(\.name), ["Admin", "Ben"])
        var assigned = AddTaskIntent(text: "Bad putzen")
        assigned.project = ProjectEntity(store.data.projects["2"]!, in: store)
        assigned.assignee = try XCTUnwrap(members.first { $0.name == "Ben" })
        let bath = try await assigned.run()
        XCTAssertEqual(matdo.task(bath.taskID)?.assigneeId, "5")
        XCTAssertEqual(ProjectEntity(store.data.projects["2"]!, in: store).teamName, "WG")

        // completed and moved through MatDo
        _ = try await MarkTaskDoneIntent(task: entity).run()
        XCTAssertTrue(matdo.task(entity.taskID)?.isCompleted == true)
        _ = try await RescheduleTaskIntent(task: report, target: .tomorrow).run()
        XCTAssertEqual(matdo.task(report.taskID)?.dueDate, LocalDate(2026, 10, 20))
        XCTAssertEqual(try GetTasksIntent(scope: .upcoming).run().map(\.taskID), [report.taskID])
    }

    func testOfflineTheTaskWaitsAndItsEntityFindsMatDosNumberLater() async throws {
        let store = await server()
        use(store)
        matdo.offline = true
        let entity = try await AddTaskIntent(text: "Offline notiert").run()
        XCTAssertTrue(PendingOp.isLocal(entity.taskID), "offline: the id of this iPhone")
        XCTAssertEqual(store.pending, 1)

        matdo.offline = false
        await store.sync()
        XCTAssertEqual(store.pending, 0)
        let found = TaskQuery.tasks([entity.id])
        XCTAssertEqual(found.count, 1)
        XCTAssertFalse(PendingOp.isLocal(found.first?.taskID), "the entity of before finds the task under MatDo's number")
        XCTAssertEqual(found.first?.title, "Offline notiert")

        // and it can be checked off with the entity of before
        _ = try await MarkTaskDoneIntent(task: entity).run()
        XCTAssertTrue(matdo.tasks.contains { $0.content == "Offline notiert" && $0.isCompleted })
    }

    // MARK: queries

    func testTheQueriesOfTasksProjectsSectionsAndLabels() async throws {
        let home = local()
        let firm = await server()
        use(home, firm)
        let a = try XCTUnwrap(home.quickAdd("Steuererklärung abgeben morgen"))
        _ = try XCTUnwrap(home.quickAdd("Steuerberater anrufen heute"))
        let done = try XCTUnwrap(home.quickAdd("Steuern 2025"))
        home.complete(done)
        matdo.addTask("Steuer-Termin", project: "2", due: today)
        await firm.sync()

        XCTAssertEqual(TaskQuery.search("steuer", list: nil, completed: false, limit: 50).map(\.title).sorted(),
                       ["Steuer-Termin", "Steuerberater anrufen", "Steuererklärung abgeben"])
        XCTAssertEqual(TaskQuery.search("STEUERERKLARUNG", list: home.connection.id, completed: false, limit: 50).map(\.taskID), [a],
                       "case and accents do not matter")
        XCTAssertEqual(TaskQuery.search("steuern", list: nil, completed: true, limit: 50).map(\.title), ["Steuern 2025"])
        let suggested = TaskQuery.suggested(limit: 10).map(\.title)
        XCTAssertEqual(suggested.first.map { ["Steuerberater anrufen", "Steuer-Termin"].contains($0) }, true, "today first")
        XCTAssertFalse(suggested.contains("Steuern 2025"))

        let projects = ProjectQuery.all(list: nil)
        XCTAssertEqual(projects.first?.isInbox, true)
        XCTAssertEqual(projects.filter { $0.listID == firm.connection.id }.map(\.name), [String(localized: "Inbox"), "Arbeit"])
        XCTAssertEqual(ProjectQuery.projects([EntityID.make(firm.connection.id, "2")]).map(\.name), ["Arbeit"])

        XCTAssertEqual(SectionQuery.all(list: firm.connection.id, project: "2").map(\.name), ["Planung"])
        XCTAssertEqual(SectionQuery.all(list: home.connection.id, project: nil), [])

        let labels = LabelQuery.matching("tel", list: firm.connection.id, offerNew: true)
        XCTAssertEqual(labels.map(\.name), ["telefon", "tel"], "a new label of that name is offered")
        XCTAssertEqual(LabelQuery.matching("telefon", list: firm.connection.id, offerNew: true).map(\.name), ["telefon"])
        XCTAssertEqual(LabelQuery.matching("tel", list: firm.connection.id, offerNew: false).map(\.name), ["telefon"])
        XCTAssertEqual(LabelEntity.cleanName("@neues Label "), "neues-Label")
        XCTAssertEqual(LabelQuery.labels([EntityID.make(home.connection.id, "+x y")]).first?.isNew, true)
    }
}

extension SectionEntity: Equatable {
    public static func == (a: SectionEntity, b: SectionEntity) -> Bool { a.id == b.id }
}

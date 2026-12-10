import MatKit
import XCTest
@testable import MatDo

/// The buttons of the quick add (`QuickChoices`): what they switch off in the text, what they change after the add; the suggestions while typing.
final class QuickChoicesTests: XCTestCase {
    func testAChoiceByHandStopsTheTextsReadingOfIt() {
        XCTAssertEqual(QuickChoices().disabled, [])
        XCTAssertEqual(QuickChoices(due: DueValue(date: LocalDate(2026, 10, 21))).disabled, [.date, .time, .recurrence])
        XCTAssertEqual(QuickChoices(priority: 1, deadline: LocalDate(2026, 10, 30)).disabled, [.priority, .deadline])
        XCTAssertEqual(QuickChoices(labelIds: ["30"], projectId: "2").disabled, [], "labels add to the text's, a project wins over it")
        XCTAssertEqual(QuickChoices(off: [.label]).disabled, [.label])
    }

    func testTheDefaultsTakeTheChosenProjectSectionAndLabels() {
        let page = QuickDefaults(projectId: "1", sectionId: "5", parentId: "9", dueDate: LocalDate(2026, 10, 19), labelIds: ["31"])
        XCTAssertEqual(QuickChoices().defaults(page), page)
        let moved = QuickChoices(labelIds: ["30", "31"], projectId: "2", sectionId: "20").defaults(page)
        XCTAssertEqual(moved, QuickDefaults(projectId: "2", sectionId: "20", parentId: nil, dueDate: LocalDate(2026, 10, 19), labelIds: ["31", "30"]))
    }

    func testTheChangesAfterTheAdd() {
        var task = DoTask.new(content: "Mama anrufen", projectId: "1", by: "t")
        task.labels = ["30"]
        task.priority = 4
        let choices = QuickChoices(due: DueValue(date: LocalDate(2026, 10, 21), time: LocalTime(17, 0)), priority: 1, labelIds: ["30", "31"],
                                   projectId: "2", sectionId: "20", deadline: LocalDate(2026, 10, 30), description: "  die Nummer ist im Telefon  ")
        let changes = choices.changes(task)
        XCTAssertEqual(changes["projectId"], "2")
        XCTAssertEqual(changes["sectionId"], "20")
        XCTAssertEqual(changes["dueDate"], "2026-10-21")
        XCTAssertEqual(changes["dueTime"], "17:00")
        XCTAssertEqual(changes["priority"], 1)
        XCTAssertEqual(changes["labels"], ["30", "31"])
        XCTAssertEqual(changes["deadlineDate"], "2026-10-30")
        XCTAssertEqual(changes["description"], "die Nummer ist im Telefon")

        XCTAssertEqual(QuickChoices().changes(task), [:], "nothing chosen, nothing changed")
        XCTAssertEqual(QuickChoices(due: DueValue()).changes(task), [:], "no date on a task without one")
        XCTAssertEqual(choices.forNext, QuickChoices(projectId: "2", sectionId: "20"), "the next one goes into the same project")
    }

    func testSuggestionsForTheWordBeingTyped() {
        let projects = ["Arbeit", "Haus und Garten", "Ärzte"]
        let labels = ["telefon", "einkauf"]
        func names(_ text: String) -> [String] {
            QuickSuggestions.items(for: text, projects: projects, labels: labels, sections: ["Planung"]).map { String($0.prefix) + $0.name }
        }

        XCTAssertEqual(names("Rasen mähen"), [])
        XCTAssertEqual(names("Rasen mähen #"), ["#Arbeit", "#Haus und Garten", "#Ärzte"])
        XCTAssertEqual(names("Rasen mähen #ha"), ["#Haus und Garten"])
        XCTAssertEqual(names("Termin #ar"), ["#Arbeit", "#Ärzte", "#Haus und Garten"], "accents ignored, those starting with it first")
        XCTAssertEqual(names("Mama @tel"), ["@telefon"])
        XCTAssertEqual(names("Mama @telefon"), [], "typed already")
        XCTAssertEqual(names("Bericht /pl"), ["/Planung"])

        let item = QuickSuggestions.Item(prefix: "#", name: "Haus und Garten")
        XCTAssertEqual(QuickSuggestions.apply(item, to: "Rasen mähen #ha"), "Rasen mähen #Haus und Garten ")
    }
}

/// The quick add with the buttons against a MatDo: a part switched off goes as fields, the choices as a `PATCH` after it.
@MainActor
final class QuickChoicesStoreTests: XCTestCase {
    var matdo: FakeMatDo!
    let host = "matdo-quick.test"

    override func setUp() async throws {
        matdo = FakeMatDo()
        FakeServerProtocol.register(matdo, host: host)
    }

    override func tearDown() async throws {
        FakeServerProtocol.unregister(host: host)
    }

    private func store() -> ListStore {
        let connection = Connection(id: "m2", kind: .matdo, name: "Firma", server: "https://\(host)", accountName: "Admin")
        let store = ListStore(connection: connection, session: FakeServerProtocol.session(), folder: nil, token: { "mdo_test" })
        store.today = { LocalDate(2026, 10, 19)! }
        return store
    }

    func testAPartSwitchedOffStaysInTheTitleAndGoesAsFields() async throws {
        let store = store()
        await store.sync()
        XCTAssertEqual(store.localParse("Brief an Morgenstern morgen", off: [.date]).dueDate, nil)

        let local = try XCTUnwrap(store.quickAdd("Film Bis morgen ansehen @telefon", off: [.date]))
        XCTAssertEqual(store.data.tasks[local]?.content, "Film Bis morgen ansehen")
        XCTAssertNil(store.data.tasks[local]?.dueDate)
        await store.sync()
        XCTAssertTrue(matdo.calls.contains("POST tasks"), "as fields: MatDo would read the date again")
        XCTAssertFalse(matdo.calls.contains("POST tasks/quick"))
        let server = try XCTUnwrap(matdo.tasks.first { $0.content == "Film Bis morgen ansehen" })
        XCTAssertNil(server.dueDate)
        XCTAssertEqual(server.labels, ["30"])
        XCTAssertEqual(store.pending, 0)
    }

    func testTheChoicesWinOverTheText() async throws {
        let store = store()
        await store.sync()
        let choices = QuickChoices(due: DueValue(date: LocalDate(2026, 10, 23), time: LocalTime(9, 30)), priority: 1, projectId: "2",
                                   sectionId: "20", description: "Zahlen vom Oktober")
        let id = try XCTUnwrap(store.quickAdd("Bericht schreiben morgen", defaults: choices.defaults(QuickDefaults()), off: choices.disabled))
        let task = try XCTUnwrap(store.data.tasks[id])
        XCTAssertEqual(task.content, "Bericht schreiben morgen", "the date picked by hand leaves the text's in the title")
        store.update(id, choices.changes(task))
        await store.sync()
        let server = try XCTUnwrap(matdo.tasks.first { $0.content == "Bericht schreiben morgen" })
        XCTAssertEqual(server.dueDate, LocalDate(2026, 10, 23))
        XCTAssertEqual(server.dueTime, LocalTime(9, 30))
        XCTAssertEqual(server.priority, 1)
        XCTAssertEqual(server.projectId, "2")
        XCTAssertEqual(server.sectionId, "20")
        XCTAssertEqual(server.description, "Zahlen vom Oktober")
        XCTAssertEqual(store.pending, 0)
    }
}

import XCTest

/// Walks through MatDo and keeps a screenshot of every screen (light and dark): a ThixCloud list in memory with sample tasks (`MATDO_DEMO=1`), and with `MATDO_SERVER` + `MATDO_TOKEN` a test MatDo beside it. `SCREENSHOT_DIR` is where
/// the PNGs go.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(reset: Bool = false, appearance: String = "light", show: String? = nil, gallery: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        // no question of the system over the list
        app.launchEnvironment["MATDO_NO_ASK"] = "1"
        if reset {
            app.launchEnvironment["MATDO_RESET"] = "1"
        } else {
            for (name, value) in environment where name.hasPrefix("MATDO_") {
                app.launchEnvironment[name] = value
            }

            app.launchEnvironment["MATDO_DEMO"] = "1"
            app.launchEnvironment["MATDO_NO_ASK"] = "1"

            if let show {
                app.launchEnvironment["MATDO_SHOW"] = show
            }
        }

        app.launchEnvironment["MATDO_APPEARANCE"] = appearance
        if let gallery {
            app.launchEnvironment["MATDO_WIDGET_GALLERY"] = "\(gallery)"
        }

        app.launch()
        return app
    }

    func test1Welcome() throws {
        let app = launch(reset: true)
        XCTAssertTrue(app.buttons["chooseCloud"].waitForExistence(timeout: 10))
        shot(app, "01-welcome")
        app.buttons["chooseCloud"].tap()
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 5))
        shot(app, "01b-sign-in-cloud")
    }

    /// The first start without an account: one tap makes a list on this iPhone and opens Heute.
    func test5Local() throws {
        try localTour(appearance: "light", suffix: "")
    }

    func test6LocalDark() throws {
        try localTour(appearance: "dark", suffix: "-dark")
    }

    private func localTour(appearance: String, suffix: String) throws {
        let app = launch(reset: true, appearance: appearance)
        let start = app.buttons["startLocal"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        sleep(1)
        shot(app, "12-local-welcome" + suffix)
        start.tap()
        XCTAssertTrue(app.buttons["add"].firstMatch.waitForExistence(timeout: 10), "Heute opens")
        XCTAssertTrue(app.tabBars.buttons.element(boundBy: 0).isSelected)
        sleep(1)
        shot(app, "13-local-today-empty" + suffix)

        app.buttons["add"].firstMatch.tap()
        let text = app.textViews["quickText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("Blumen gießen heute um 18 Uhr jeden Tag @haus p2")
        sleep(1)
        app.buttons["addTask"].tap()
        sleep(1)
        text.tap()
        text.typeText("Zahnarzt anrufen heute p1")
        app.buttons["addTask"].tap()
        sleep(1)
        app.swipeDown(velocity: .fast)
        if app.navigationBars.buttons.element(boundBy: 0).exists && app.textViews["quickText"].exists {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        let task = app.descendants(matching: .any).matching(identifier: "task").firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 5), "the task is on Heute")
        sleep(1)
        shot(app, "14-local-today" + suffix)

        app.buttons["settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["closeSettings"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "15-local-settings" + suffix)
        app.buttons["connection"].firstMatch.tap()
        XCTAssertTrue(app.buttons["deleteList"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "16-local-list" + suffix)

        // the sync with ThixCloud: switched on, the sign-in opens (the demo cloud would answer – the tour stops at the address)
        app.switches["cloudSync"].coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "16b-local-sync" + suffix)
    }

    /// The widgets as the extension draws them (the app's gallery of them, fed from the demo list): home screen and lock screen, light and dark.
    func test7Widgets() throws {
        for (appearance, suffix) in [("light", ""), ("dark", "-dark")] {
            for (page, name) in [(1, "17-widgets"), (2, "18-widgets-lock")] {
                let app = launch(appearance: appearance, show: "demo-cloud", gallery: page)
                XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "widgetGallery").firstMatch.waitForExistence(timeout: 20))
                sleep(3)
                shot(app, name + suffix)
                app.terminate()
            }
        }
    }

    func test2Tour() throws {
        try tour(appearance: "light", suffix: "", show: "demo-cloud")
    }

    func test3Dark() throws {
        try tour(appearance: "dark", suffix: "-dark", show: "demo-cloud", short: true)
    }

    func test4MatDo() throws {
        try XCTSkipIf((environment["MATDO_TOKEN"] ?? "").isEmpty, "no test MatDo to walk through")
        try tour(appearance: "light", suffix: "-matdo", show: "test-matdo", short: true, quick: "Angebot an Müller morgen um 10 Uhr p2 @telefon")
    }

    private func tour(appearance: String, suffix: String, show: String, short: Bool = false,
                      quick: String = "Mama anrufen morgen um 17 Uhr #Arbeit @telefon p1") throws {
        let app = launch(appearance: appearance, show: show)
        let tabs = app.tabBars.buttons
        let task = app.descendants(matching: .any).matching(identifier: "task").firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 30), "no task on Today")
        sleep(1)
        shot(app, "02-today" + suffix)

        // the quick add with the marks of the parser
        app.buttons["add"].firstMatch.tap()
        let text = app.textViews["quickText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText(quick)
        sleep(2)
        shot(app, "03-quick-add" + suffix)
        app.buttons["addTask"].tap()
        sleep(1)
        app.swipeDown(velocity: .fast)
        if app.navigationBars.buttons.element(boundBy: 0).exists && app.textViews["quickText"].exists {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        sleep(1)

        tabs.element(boundBy: 1).tap()
        sleep(1)
        shot(app, "04-upcoming" + suffix)

        if short {
            tabs.element(boundBy: 3).tap()
            sleep(1)
            shot(app, "07-projects" + suffix)
            return
        }

        // a task: its page
        task.tap()
        XCTAssertTrue(app.buttons["saveTask"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "05-task")
        app.buttons["due"].tap()
        XCTAssertTrue(app.buttons["dueDone"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "05b-date")
        app.buttons["dueDone"].tap()
        sleep(1)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)

        // the long press menu
        let row = app.descendants(matching: .any).matching(identifier: "task").firstMatch
        row.press(forDuration: 1.2)
        sleep(1)
        shot(app, "06-menu")
        app.tap()
        if app.buttons.matching(identifier: "Dismiss context menu").firstMatch.exists {
            app.buttons.matching(identifier: "Dismiss context menu").firstMatch.tap()
        }
        sleep(1)

        tabs.element(boundBy: 2).tap()
        sleep(1)
        shot(app, "06b-inbox")

        tabs.element(boundBy: 3).tap()
        sleep(1)
        shot(app, "07-projects")
        let project = app.descendants(matching: .any).matching(identifier: "project").element(boundBy: 1)
        if project.waitForExistence(timeout: 5) {
            project.tap()
            sleep(1)
            shot(app, "08-project")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            sleep(1)
        }

        app.swipeUp()
        sleep(1)
        let completed = app.descendants(matching: .any).matching(identifier: "completed").firstMatch
        if completed.waitForExistence(timeout: 3) {
            completed.tap()
            sleep(1)
            shot(app, "09-completed")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            sleep(1)
        }

        tabs.element(boundBy: 4).tap()
        sleep(1)
        shot(app, "10-search")

        app.buttons["settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["closeSettings"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "11-settings")
    }

    /// Swipe left = "Planen" / "Löschen", the long press menu: a delete really deletes (the row goes, also from the inbox – in 0.1.0 the list only hid
    /// the row: its question was asked by the row the list had taken away), the schedule sheet moves a task and keeps its time.
    func test8SwipeAndSchedule() throws {
        let app = launch(show: "demo-cloud")
        let tabs = app.tabBars.buttons

        // swipe → Löschen → the question → gone, here and in the inbox
        let milk = row(app, "Milch kaufen")
        XCTAssertTrue(milk.waitForExistence(timeout: 30))
        sleep(1)
        swipeOpen(milk)
        XCTAssertTrue(app.buttons["Planen"].firstMatch.waitForExistence(timeout: 5), "the swipe offers Planen")
        shot(app, "19-swipe-actions")
        app.buttons["Löschen"].firstMatch.tap()
        confirmDelete(app)
        XCTAssertTrue(milk.waitForNonExistence(timeout: 5), "the row is gone")
        tabs.element(boundBy: 2).tap()
        XCTAssertTrue(row(app, "Ideen sammeln").waitForExistence(timeout: 5))
        XCTAssertFalse(row(app, "Milch kaufen").exists, "deleted, not hidden: the inbox has it no more")
        tabs.element(boundBy: 0).tap()
        sleep(1)

        // swipe → Planen → the sheet → Morgen: off Heute, in Demnächst tomorrow at its time
        let mama = row(app, "Mama anrufen")
        XCTAssertTrue(mama.waitForExistence(timeout: 5))
        swipeOpen(mama)
        app.buttons["Planen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dueDone"].waitForExistence(timeout: 5), "the schedule sheet opens")
        XCTAssertTrue(app.buttons["schedule.nextWeek"].exists)
        XCTAssertTrue(app.buttons["schedule.none"].exists)
        sleep(1)
        shot(app, "21-schedule")
        app.buttons["schedule.tomorrow"].tap()
        XCTAssertTrue(mama.waitForNonExistence(timeout: 5), "moved off Heute")
        tabs.element(boundBy: 1).tap()
        let moved = app.descendants(matching: .any).matching(identifier: "task")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", "Mama anrufen", "Morgen", "18:00")).firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 5), "tomorrow, still at 18:00")
        tabs.element(boundBy: 0).tap()
        sleep(1)

        // the long press: "Planen" opens the same sheet; "Löschen" asks and deletes
        let pills = row(app, "Tabletten nehmen")
        XCTAssertTrue(pills.waitForExistence(timeout: 5))
        pills.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Planen"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "22-menu")
        app.buttons["Planen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dueDone"].waitForExistence(timeout: 5), "the menu opens the schedule sheet")
        app.buttons["scheduleCancel"].tap()
        sleep(1)

        let bike = row(app, "Fahrrad reparieren")
        XCTAssertTrue(bike.waitForExistence(timeout: 5))
        bike.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Löschen"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Löschen"].firstMatch.tap()
        confirmDelete(app)
        XCTAssertTrue(bike.waitForNonExistence(timeout: 5), "deleted from the menu")
        tabs.element(boundBy: 2).tap()
        XCTAssertTrue(row(app, "Ideen sammeln").waitForExistence(timeout: 5))
        XCTAssertFalse(row(app, "Fahrrad reparieren").exists)

        // Heute › Überfällig › "Verschieben": the sheet of the swipe for all of them, only the day
        tabs.element(boundBy: 0).tap()
        let taxes = row(app, "Steuererklärung abgeben")
        XCTAssertTrue(taxes.waitForExistence(timeout: 5))
        app.buttons["rescheduleOverdue"].tap()
        XCTAssertTrue(app.buttons["dueDone"].waitForExistence(timeout: 5), "Verschieben opens the schedule sheet")
        XCTAssertTrue(app.buttons["schedule.nextWeek"].exists)
        XCTAssertFalse(app.switches["scheduleTime"].exists, "several tasks keep their own times")
        sleep(1)
        shot(app, "21b-reschedule-overdue")
        app.buttons["schedule.tomorrow"].tap()
        XCTAssertTrue(taxes.waitForNonExistence(timeout: 5), "no longer overdue")
        XCTAssertFalse(app.buttons["rescheduleOverdue"].exists, "nothing overdue left")
        tabs.element(boundBy: 1).tap()
        let tomorrow = app.descendants(matching: .any).matching(identifier: "task")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Steuererklärung abgeben", "Morgen")).firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5), "moved to tomorrow")
    }

    /// The quick add with its buttons: a suggestion while typing #, a chip switched off, priority, labels, deadline, description, the project with a
    /// section – the task lands as chosen.
    func test10QuickAdd() throws {
        let app = launch(show: "demo-cloud")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "task").firstMatch.waitForExistence(timeout: 30))
        sleep(1)
        app.buttons["add"].firstMatch.tap()
        let text = app.textViews["quickText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.typeText("Steuern zahlen morgen p2 #Arb")
        let suggestion = app.buttons["#Arbeit"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "# offers the projects")
        sleep(1)
        shot(app, "03b-quick-suggestions")
        suggestion.tap()
        XCTAssertEqual(text.value as? String, "Steuern zahlen morgen p2 #Arbeit ")

        // the x of the date chip leaves "morgen" in the title
        let keep = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "als Text lassen")).firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(app.buttons["readAgain"].waitForExistence(timeout: 5))

        app.buttons["quickPriority"].tap()
        app.buttons["Priorität 1"].tap()
        app.buttons["quickLabels"].tap()
        app.buttons["telefon"].firstMatch.tap()
        app.buttons["labelsDone"].tap()
        app.buttons["quickDeadline"].tap()
        XCTAssertTrue(app.buttons["deadlineDone"].waitForExistence(timeout: 5))
        app.buttons["deadlineDone"].tap()
        let description = app.textFields["quickDescription"].exists ? app.textFields["quickDescription"] : app.textViews["quickDescription"]
        description.tap()
        description.typeText("Belege liegen im Ordner")
        sleep(1)
        shot(app, "03c-quick-buttons")

        app.buttons["quickProject"].tap()
        XCTAssertTrue(app.buttons["Haus und Garten"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "03d-quick-project")
        app.buttons["Haus und Garten"].tap()
        XCTAssertTrue(app.buttons["Planung"].waitForExistence(timeout: 5))
        app.buttons["Planung"].tap()
        XCTAssertTrue(app.buttons["quickProject"].label.contains("Haus und Garten / Planung"), app.buttons["quickProject"].label)
        app.buttons["addTask"].tap()
        sleep(1)
        app.buttons["quickClose"].tap()

        // on Heute (the page's day: the text's date was switched off), with what was chosen
        let made = row(app, "Steuern zahlen morgen")
        XCTAssertTrue(made.waitForExistence(timeout: 5), "the date words stay in the title")
        made.tap()
        XCTAssertTrue(app.staticTexts["Belege liegen im Ordner"].waitForExistence(timeout: 5) || app.textViews["Belege liegen im Ordner"].exists
                      || app.textFields.matching(NSPredicate(format: "value == %@", "Belege liegen im Ordner")).firstMatch.exists)
        sleep(1)
        shot(app, "03e-quick-made")
    }

    /// The button "Ansicht" beside the settings: show completed on Heute, then a project sorted by priority with its check-offs.
    func test11View() throws {
        let app = launch(show: "demo-cloud")
        let tabs = app.tabBars.buttons
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "task").firstMatch.waitForExistence(timeout: 30))
        let menu = app.buttons["viewMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Heute has the button Ansicht")
        menu.tap()
        let showCompleted = app.buttons["Erledigte zeigen"].firstMatch
        XCTAssertTrue(showCompleted.waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "24-view-menu")
        showCompleted.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "completedSection").firstMatch.waitForExistence(timeout: 5)
                      || app.staticTexts["Heute erledigt"].waitForExistence(timeout: 5), "the check-offs of today show")

        // a project: sorted by priority, with what was checked off
        tabs.element(boundBy: 3).tap()
        let work = app.staticTexts["Arbeit"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        work.tap()
        let projectMenu = app.buttons["viewMenu"].firstMatch
        XCTAssertTrue(projectMenu.waitForExistence(timeout: 5))
        projectMenu.tap()
        app.buttons["Erledigte zeigen"].firstMatch.tap()
        XCTAssertTrue(row(app, "Rechnung bezahlt").waitForExistence(timeout: 5) || app.staticTexts["Rechnung bezahlt"].waitForExistence(timeout: 5),
                      "the project's check-offs show")
        projectMenu.tap()
        let sortBy = app.buttons["Sortieren nach"].firstMatch
        XCTAssertTrue(sortBy.waitForExistence(timeout: 5))
        sortBy.tap()
        app.buttons["Priorität"].firstMatch.tap()
        sleep(1)
        shot(app, "25-view-project")
        XCTAssertTrue(app.buttons["viewMenu"].firstMatch.exists)
    }

    /// A project as a board and a calendar (the layout in "Ansicht", kept with the project): a card moved to the next column by its menu, the calendar's
    /// month with the chosen day, its quick add with that day, the week.
    func test12Layouts() throws {
        try layoutsTour(appearance: "light", suffix: "")
    }

    func test13LayoutsDark() throws {
        try layoutsTour(appearance: "dark", suffix: "-dark")
    }

    private func layoutsTour(appearance: String, suffix: String) throws {
        let app = launch(appearance: appearance, show: "demo-cloud")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "task").firstMatch.waitForExistence(timeout: 30))
        app.tabBars.buttons.element(boundBy: 3).tap()
        let home = app.staticTexts["Haus und Garten"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()

        // the board: chosen in Ansicht
        let menu = app.buttons["viewMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let board = app.buttons["Kanban"].firstMatch
        XCTAssertTrue(board.waitForExistence(timeout: 5), "Ansicht offers the layouts")
        if suffix.isEmpty {
            shot(app, "26-view-layouts")
        }
        board.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "board").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ohne Abschnitt"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "27-board\(suffix)")
        if suffix.isEmpty {
            // a card into the next column by its menu
            let card = app.descendants(matching: .any).matching(identifier: "boardCard").containing(NSPredicate(format: "label CONTAINS %@", "Müll rausbringen")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            card.press(forDuration: 1.0)
            let next = app.buttons["Nach „Planung“"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 5), "the menu moves a card to the next column")
            next.tap()
            sleep(1)
            app.swipeLeft()
            sleep(1)
            shot(app, "27b-board-planung")
        }

        // the calendar: the month, a day chosen, its quick add, the week
        menu.tap()
        let calendar = app.buttons["Kalender"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        calendar.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "calendar").firstMatch.waitForExistence(timeout: 5))
        let month = app.buttons["Monat"].firstMatch
        if month.waitForExistence(timeout: 3) && !month.isSelected {
            month.tap()
        }
        sleep(1)
        shot(app, "28-calendar\(suffix)")
        if suffix.isEmpty {
            let today = app.descendants(matching: .any).matching(identifier: "calendarDay").matching(NSPredicate(format: "selected == true")).firstMatch
            XCTAssertTrue(today.waitForExistence(timeout: 5), "today is chosen")
            today.tap()
            XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "a tap on the chosen day opens the quick add")
            sleep(1)
            shot(app, "28b-calendar-add")
            app.buttons["Abbrechen"].firstMatch.tap()
        }

        app.buttons["Woche"].firstMatch.tap()
        sleep(1)
        shot(app, "29-calendar-week\(suffix)")
        app.buttons["Monat"].firstMatch.tap()

        // back to the list (the demo is seeded anew at every start anyway)
        menu.tap()
        app.buttons["Liste"].firstMatch.tap()
    }

    func test14BoardTop() throws {
        try boardTop(appearance: "light", suffix: "")
    }

    func test15BoardTopDark() throws {
        try boardTop(appearance: "dark", suffix: "-dark")
    }

    /// Where the board starts (user 11.12.2026: "zu viel Abstand oben drüber"): the board has its title in the bar (it never scrolls up, so a large
    /// title would stay) and starts right under it – entered from the list and again from the projects.
    private func boardTop(appearance: String, suffix: String) throws {
        let app = launch(appearance: appearance, show: "demo-cloud")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "task").firstMatch.waitForExistence(timeout: 30))
        app.tabBars.buttons.element(boundBy: 3).tap()
        let home = app.staticTexts["Haus und Garten"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        let menu = app.buttons["viewMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "30-board-top-list\(suffix)")
        menu.tap()
        app.buttons["Kanban"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "board").firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        assertBoardUnderBar(app)
        shot(app, "30b-board-top-board\(suffix)")

        // back and in again: the board as the project's layout
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "board").firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        assertBoardUnderBar(app)
        shot(app, "30c-board-top-again\(suffix)")
        menu.tap()
        app.buttons["Liste"].firstMatch.tap()
    }

    /// The first column's head right under the bar: no band where a large title is or was.
    private func assertBoardUnderBar(_ app: XCUIApplication) {
        let bar = app.navigationBars.firstMatch.frame.maxY
        let head = app.staticTexts["Ohne Abschnitt"].firstMatch.frame.minY
        XCTAssertLessThan(head - bar, 40, "the board starts under the bar (bar ends at \(bar), the first column's head at \(head))")
    }

    /// The swipe and the schedule sheet in dark.
    func test9SwipeAndScheduleDark() throws {
        let app = launch(appearance: "dark", show: "demo-cloud")
        let mama = row(app, "Mama anrufen")
        XCTAssertTrue(mama.waitForExistence(timeout: 30))
        sleep(1)
        swipeOpen(mama)
        XCTAssertTrue(app.buttons["Planen"].firstMatch.waitForExistence(timeout: 5))
        shot(app, "19-swipe-actions-dark")
        app.buttons["Planen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dueDone"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "21-schedule-dark")
        app.buttons["scheduleCancel"].tap()
    }

    private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "task").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    /// Opens the actions of a row without a full swipe (that would take the first action).
    private func swipeOpen(_ row: XCUIElement) {
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)))
        sleep(1)
    }

    /// The question before a delete: its "Löschen".
    private func confirmDelete(_ app: XCUIApplication) {
        let byID = app.buttons["confirmDelete"].firstMatch
        if byID.waitForExistence(timeout: 5) {
            byID.tap()
            return
        }

        let sheetButton = app.sheets.buttons["Löschen"]
        XCTAssertTrue(sheetButton.waitForExistence(timeout: 3), "the question before the delete")
        sheetButton.tap()
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = environment["SCREENSHOT_DIR"], !dir.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}

import XCTest

/// The iPad's layout with the demo list (`MATDO_DEMO=1`, a ThixCloud in memory; `SCREENSHOT_CLASS=IPadScreenshotTests`, on an iPad simulator of its
/// own): the sidebar beside Heute, a task in the column at the right, the quick add by ⌘N, a project as a board and as a calendar across the width,
/// ⌘2 Demnächst – held across and upright, light and dark – and a narrow window with the tabs of the phone (`MATDO_NARROW=1`).
final class IPadScreenshotTests: IPadScreenshotCase {
    override var prefix: String { "MATDO_" }

    private func launchDemo(_ look: String, narrow: Bool = false) -> XCUIApplication {
        launch(look, narrow: narrow, extra: ["MATDO_DEMO": "1", "MATDO_NO_ASK": "1", "MATDO_SHOW": "demo-cloud"])
    }

    func test1Light() throws {
        tour("light")
    }

    func test2Dark() throws {
        tour("dark")
    }

    func test3Narrow() throws {
        let app = launchDemo("light", narrow: true)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30), "a narrow window shows the tabs")
        XCTAssertFalse(item(app, "sidebar.today").exists)
        XCTAssertTrue(item(app, "task").waitForExistence(timeout: 30))
        sleep(1)
        shot(app, "ipad-30-narrow")
    }

    private func tour(_ look: String) {
        let app = launchDemo(look)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "task"), in: app, "ipad-01-today-across-\(look)", timeout: 30)
        XCTAssertTrue(item(app, "sidebar.today").waitForExistence(timeout: 5), "held across, the sidebar is shown")
        sleep(1)
        shot(app, "ipad-01-today-across-\(look)")

        // a task: the column at the right, the list stays beside it
        item(app, "task").tap()
        XCTAssertTrue(app.buttons["saveTask"].waitForExistence(timeout: 5), "the task opens beside the list")
        sleep(1)
        shot(app, "ipad-02-task-across-\(look)")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        if !app.buttons["saveTask"].exists {
            item(app, "task").tap()
            sleep(2)
        }
        shot(app, "ipad-03-task-upright-\(look)")
        app.buttons["cancelTask"].firstMatch.tap()
        XCTAssertTrue(app.buttons["saveTask"].waitForNonExistence(timeout: 5), "the column closes")
        sleep(1)
        shot(app, "ipad-04-today-upright-\(look)")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)

        // ⌘N: the quick add, a sheet of a form's size
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "⌘N opens the quick add")
        app.textViews.firstMatch.typeText("Rasen mähen morgen 10 Uhr #Haus")
        sleep(1)
        shot(app, "ipad-05-quick-add-across-\(look)")
        app.buttons["Abbrechen"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForNonExistence(timeout: 5), "the quick add closes")

        // a project from the sidebar as a board, then as a calendar: the width is used
        let home = app.staticTexts["Haus und Garten"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        let menu = app.buttons["viewMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        shot(app, "ipad-06-project-across-\(look)")
        menu.tap()
        app.buttons["Kanban"].firstMatch.tap()
        XCTAssertTrue(item(app, "board").waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "ipad-07-board-across-\(look)")
        menu.tap()
        app.buttons["Kalender"].firstMatch.tap()
        XCTAssertTrue(item(app, "calendar").waitForExistence(timeout: 5))
        let month = app.buttons["Monat"].firstMatch
        if month.waitForExistence(timeout: 3) && !month.isSelected {
            month.tap()
        }
        sleep(1)
        shot(app, "ipad-08-calendar-across-\(look)")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "ipad-09-calendar-upright-\(look)")
        // back to the list (the layout is a field of the project)
        menu.tap()
        app.buttons["Liste"].firstMatch.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)

        // ⌘2 Demnächst
        app.typeKey("2", modifierFlags: .command)
        sleep(2)
        shot(app, "ipad-10-upcoming-across-\(look)")

        // the rows with a number are chosen too (a badge after the tag made them deaf)
        item(app, "sidebar.inbox").tap()
        XCTAssertTrue(app.navigationBars["Eingang"].waitForExistence(timeout: 5), "Eingang of the sidebar")
        item(app, "sidebar.today").tap()
        XCTAssertTrue(app.navigationBars["Heute"].waitForExistence(timeout: 5), "Heute of the sidebar")

        // the settings: a sheet of a form's size
        item(app, "sidebar.settings").tap()
        sleep(2)
        shot(app, "ipad-11-settings-across-\(look)")
    }
}

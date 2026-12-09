import XCTest

/// Walks through ThixDo and keeps a screenshot of every screen (light and dark): a ThixCloud list in memory with sample tasks (`THIXDO_DEMO=1`), and with `THIXDO_MATDO_SERVER` + `THIXDO_MATDO_TOKEN` a test MatDo beside it. `SCREENSHOT_DIR` is where
/// the PNGs go.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(reset: Bool = false, appearance: String = "light", show: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if reset {
            app.launchEnvironment["THIXDO_RESET"] = "1"
        } else {
            for (name, value) in environment where name.hasPrefix("THIXDO_") {
                app.launchEnvironment[name] = value
            }

            app.launchEnvironment["THIXDO_DEMO"] = "1"
            app.launchEnvironment["THIXDO_NO_ASK"] = "1"

            if let show {
                app.launchEnvironment["THIXDO_SHOW"] = show
            }
        }

        app.launchEnvironment["THIXDO_APPEARANCE"] = appearance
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

    func test2Tour() throws {
        try tour(appearance: "light", suffix: "", show: "demo-cloud")
    }

    func test3Dark() throws {
        try tour(appearance: "dark", suffix: "-dark", show: "demo-cloud", short: true)
    }

    func test4MatDo() throws {
        try XCTSkipIf((environment["THIXDO_MATDO_TOKEN"] ?? "").isEmpty, "no test MatDo to walk through")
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

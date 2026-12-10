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

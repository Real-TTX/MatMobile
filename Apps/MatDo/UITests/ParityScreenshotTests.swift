import XCTest

/// What MatDo's web has and the app learned (docs/MATDO-PARITY.md), on a test MatDo with a team (`MATDO_SERVER` + `MATDO_TOKEN`; skipped without):
/// the long-press menu with "Projekt" and the sections, Projekte with the team, the team and its members, the cleaning plan, a team project and its menu,
/// putting tasks in order, a task with its assignee, the people who take turns and its history, "Mir zugewiesen", the settings with the app at the top and
/// the keywords – light and dark. Every screen is also checked for English words left in the German app.
final class ParityScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Words of the app's English keys that must not show in German (words German shares – Team, Label, Version – are not in it).
    private static let english: Set<String> = [
        "Move to", "Move To", "Today", "Tomorrow", "Upcoming", "Inbox", "Projects", "Project", "Search", "Settings", "Cancel", "Save", "Done", "Delete",
        "Edit", "Priority", "Completed", "Schedule", "Members", "Member", "Owner", "Add", "Remove", "Section", "No section", "Favourites", "Archive",
        "Keywords", "Notifications", "Reminders", "Assigned to", "Assigned to me", "Takes turns", "Cleaning plan", "Description", "Comments", "History",
        "Sub-tasks", "Filters", "Sort", "Reorder tasks", "Edit project", "Team and members", "Add section", "Delete project", "Complete", "Reopen",
        "Overdue", "Date", "Deadline", "Nobody", "This week", "Leave the team", "Delete team", "Add member", "New team project", "Lists", "This device",
        "Language", "My projects", "Collaboration", "Filters", "Anyone",
    ]

    override func setUp() {
        // the check for English words reports every screen; a missing element still ends the walk at the next step
        continueAfterFailure = true
    }

    private func launch(appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        for (name, value) in environment where name.hasPrefix("MATDO_") {
            app.launchEnvironment[name] = value
        }

        app.launchEnvironment["MATDO_NO_ASK"] = "1"
        app.launchEnvironment["MATDO_SHOW"] = "test-matdo"
        app.launchEnvironment["MATDO_APPEARANCE"] = appearance
        app.launch()
        return app
    }

    func test10TeamsAndGerman() throws {
        try tour(appearance: "light", suffix: "")
    }

    func test11TeamsDark() throws {
        try tour(appearance: "dark", suffix: "-dark", short: true)
    }

    private func tour(appearance: String, suffix: String, short: Bool = false) throws {
        try XCTSkipIf((environment["MATDO_TOKEN"] ?? "").isEmpty, "no test MatDo with a team")
        let app = launch(appearance: appearance)
        let tabs = app.tabBars.buttons
        XCTAssertTrue(row(app, "Müll rausbringen").waitForExistence(timeout: 30), "the test MatDo is seeded (scratchpad seed.mjs)")
        sleep(1)
        german(app, "Heute")
        if !short {
            shot(app, "20-today-matdo")

            // the long press: "Projekt" (as the field of the web's page of a task), with the sections of a project
            row(app, "Müll rausbringen").press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["Projekt"].firstMatch.waitForExistence(timeout: 5), "the menu names it Projekt")
            sleep(1)
            german(app, "Menü")
            shot(app, "21-menu")
            app.buttons["Projekt"].firstMatch.tap()
            sleep(1)
            if app.buttons["Haushalt"].firstMatch.waitForExistence(timeout: 3) {
                app.buttons["Haushalt"].firstMatch.tap()
                sleep(1)
            }
            german(app, "Menü Projekt")
            shot(app, "21b-menu-project")
            dismissMenu(app)
        }

        // Projekte: favourites, my projects, the team with its projects, Zusammenarbeit
        for _ in 0..<3 where !app.navigationBars["Projekte"].exists {
            tabs.element(boundBy: 3).tap()
            sleep(1)
        }
        XCTAssertTrue(app.navigationBars["Projekte"].waitForExistence(timeout: 5), "Projekte opens")
        german(app, "Projekte")
        shot(app, "22-projects-team" + suffix)

        // the team: who is in it (roles), add by address, its projects, the cleaning plan
        let teams = app.descendants(matching: .any).matching(identifier: "teams").firstMatch
        for _ in 0..<4 where !(teams.exists && teams.isHittable) {
            app.swipeUp()
            sleep(1)
        }
        XCTAssertTrue(teams.waitForExistence(timeout: 5))
        teams.tap()
        let team = app.descendants(matching: .any).matching(identifier: "team").firstMatch
        XCTAssertTrue(team.waitForExistence(timeout: 10), "the teams of the test MatDo")
        sleep(1)
        german(app, "Teams")
        if !short { shot(app, "23-teams") }
        team.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "member").firstMatch.waitForExistence(timeout: 10), "the members")
        sleep(1)
        german(app, "Team")
        shot(app, "24-team" + suffix)
        let plan = app.descendants(matching: .any).matching(identifier: "putzplan").firstMatch
        if !plan.isHittable { app.swipeUp() }
        plan.tap()
        sleep(3)
        german(app, "Putzplan")
        shot(app, "25-putzplan" + suffix)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)

        // a team project (from the page of its team): its menu (team and members, sections, order) and putting its tasks in order
        let haushalt = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Haushalt")).firstMatch
        XCTAssertTrue(haushalt.waitForExistence(timeout: 5))
        haushalt.tap()
        XCTAssertTrue(row(app, "Bad putzen").waitForExistence(timeout: 5))
        sleep(1)
        german(app, "Teamprojekt")
        shot(app, "26-team-project" + suffix)
        if !short {
            app.buttons["projectMenu"].tap()
            sleep(1)
            german(app, "Projektmenü")
            shot(app, "26b-project-menu")
            app.buttons["reorderTasks"].tap()
            XCTAssertTrue(app.buttons["reorderDone"].waitForExistence(timeout: 5))
            sleep(1)
            german(app, "Sortieren")
            shot(app, "27-reorder")
            app.buttons["reorderDone"].tap()
            sleep(1)
        }

        // a task of the team: assigned, the people who take turns, comments and the history of check-offs
        row(app, "Bad putzen").tap()
        XCTAssertTrue(app.buttons["saveTask"].waitForExistence(timeout: 5))
        sleep(2)
        let rotation = app.descendants(matching: .any).matching(identifier: "rotation").firstMatch
        if !rotation.isHittable { app.swipeUp() }
        sleep(1)
        german(app, "Aufgabe")
        shot(app, "28-task-team" + suffix)
        if !short {
            app.swipeUp()
            sleep(1)
            german(app, "Aufgabe unten")
            shot(app, "28b-task-history")
            app.swipeDown()
            sleep(1)
            if rotation.waitForExistence(timeout: 3) {
                rotation.tap()
                sleep(1)
                german(app, "Reihum")
                shot(app, "28c-rotation")
                app.navigationBars.buttons.element(boundBy: 0).tap()
                sleep(1)
            }
        }

        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)

        if !short {
            // Suche: "Mir zugewiesen" and the order
            tabs.element(boundBy: 4).tap()
            sleep(1)
            app.descendants(matching: .any).matching(identifier: "filterAssigned").firstMatch.tap()
            sleep(1)
            if app.buttons["Mir zugewiesen"].firstMatch.waitForExistence(timeout: 3) {
                app.buttons["Mir zugewiesen"].firstMatch.tap()
            }
            sleep(1)
            german(app, "Suche")
            shot(app, "29-search-assigned")
        }

        // the settings (the gear of a tab's first page): the app at the top (logo, name, version, the list shown), the keywords
        if !app.buttons["settings"].firstMatch.exists {
            tabs.element(boundBy: 0).tap()
            sleep(1)
        }
        app.buttons["settings"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "appHeader").firstMatch.waitForExistence(timeout: 5), "logo and name at the top")
        sleep(1)
        german(app, "Einstellungen")
        shot(app, "30-settings-header" + suffix)
        if !short {
            app.swipeUp()
            sleep(1)
            german(app, "Einstellungen unten")
            shot(app, "30b-settings-notifications")
            app.swipeDown()
            sleep(1)
            let keywords = app.descendants(matching: .any).matching(identifier: "keywords").firstMatch
            if !keywords.isHittable { app.swipeUp() }
            keywords.tap()
            sleep(1)
            // no check for English here: the keywords themselves are words of both languages ("Projekt", "Project" …)
            shot(app, "31-keywords")
        }
    }

    private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "task").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func dismissMenu(_ app: XCUIApplication) {
        for _ in 0..<3 {
            let dismiss = app.buttons.matching(identifier: "Dismiss context menu").firstMatch
            if dismiss.exists {
                dismiss.tap()
            } else if app.buttons["Projekt"].exists || app.buttons["Bearbeiten"].exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
            } else {
                break
            }
            sleep(1)
        }
    }

    /// Fails on a text or button of the screen that is one of the app's English words.
    private func german(_ app: XCUIApplication, _ screen: String) {
        var found: Set<String> = []
        for query in [app.staticTexts, app.buttons] {
            for label in query.allElementsBoundByIndex.prefix(150).map(\.label) where Self.english.contains(label) {
                found.insert(label)
            }
        }

        XCTAssertTrue(found.isEmpty, "English on the screen \(screen): \(found.sorted().joined(separator: ", "))")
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

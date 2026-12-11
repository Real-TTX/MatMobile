import XCTest

/// Walks through MatGate on the iPhone and keeps a screenshot of every screen in `SCREENSHOT_DIR`: the first start on this device (`MATGATE_RESET`,
/// nothing kept), then the invented library of `MATGATE_DEMO` (folders, RDP and VNC, an SSH connection shown as unsupported, the invented Matgate
/// "Matgate Büro"), light and dark. No screen shows the address of a real server.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(reset: Bool = false, demo: Bool = false, appearance: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if reset {
            app.launchEnvironment["MATGATE_RESET"] = "1"
        }
        if demo {
            app.launchEnvironment["MATGATE_DEMO"] = "1"
        }
        app.launchEnvironment["MATGATE_APPEARANCE"] = appearance
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launch()
        return app
    }

    private func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 15) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    // MARK: - the first start

    /// Welcome, "Auf diesem Gerät loslegen", the empty library, the first connection through the form.
    func test1FirstStart() throws {
        let app = launch(reset: true)
        let start = app.buttons["startLocal"]
        expect(start, in: app, "01-welcome")
        XCTAssertTrue(app.buttons["signInMatgate"].exists, "Matgate is offered second")
        sleep(1)
        shot(app, "01-welcome")

        app.buttons["signInMatgate"].tap()
        expect(app.textFields["server"], in: app, "02-sign-in")
        sleep(1)
        shot(app, "02-sign-in")
        app.buttons["Abbrechen"].firstMatch.tap()

        start.tap()
        let first = item(app, "addFirstConnection")
        expect(first, in: app, "03-empty")
        sleep(1)
        shot(app, "03-empty")

        first.tap()
        let name = app.textFields["connectionName"]
        expect(name, in: app, "04-form")
        name.tap()
        name.typeText("Arbeitsplatz")
        let host = app.textFields["connectionHost"]
        host.tap()
        host.typeText("192.168.10.21")
        let user = app.textFields["connectionUser"]
        user.tap()
        user.typeText("anna")
        sleep(1)
        shot(app, "04-form")
        app.buttons["saveConnection"].tap()

        expect(item(app, "connection"), in: app, "05-first-connection")
        sleep(1)
        shot(app, "05-first-connection")
    }

    // MARK: - the library

    func test2Library() throws {
        tour(appearance: "light", suffix: "")
    }

    func test3LibraryDark() throws {
        tour(appearance: "dark", suffix: "-dark")
    }

    private func tour(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        expect(item(app, "connection"), in: app, "10-library\(suffix)")
        sleep(1)
        shot(app, "10-library\(suffix)")

        // the Matgate below the own library
        app.swipeUp()
        sleep(1)
        shot(app, "11-library-matgate\(suffix)")
        app.swipeDown()

        // a folder
        let office = app.staticTexts["Büro"].firstMatch
        expect(office, in: app, "12-folder\(suffix)")
        office.tap()
        expect(item(app, "connection"), in: app, "12-folder\(suffix)")
        sleep(1)
        shot(app, "12-folder\(suffix)")

        // the form of a connection of the folder (its context menu: Bearbeiten)
        item(app, "connection").press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"].firstMatch
        expect(edit, in: app, "13-menu\(suffix)", timeout: 5)
        sleep(1)
        shot(app, "13-menu\(suffix)")
        edit.tap()
        expect(app.textFields["connectionName"], in: app, "14-form\(suffix)")
        sleep(1)
        shot(app, "14-form\(suffix)")
        app.swipeUp()
        sleep(1)
        shot(app, "15-form-session\(suffix)")
        app.buttons["cancelConnection"].tap()

        // a session (a stub until the session lane): opens full screen, "Trennen" ends it
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "16-session\(suffix)")
        sleep(1)
        shot(app, "16-session\(suffix)")
        item(app, "toLibrary").tap()
        app.tabBars.buttons["Sitzungen"].tap()
        expect(item(app, "session"), in: app, "17-sessions\(suffix)")
        sleep(1)
        shot(app, "17-sessions\(suffix)")

        // the settings
        app.tabBars.buttons["Einstellungen"].tap()
        expect(item(app, "appHeader"), in: app, "18-settings\(suffix)")
        sleep(1)
        shot(app, "18-settings\(suffix)")
        app.swipeUp()
        sleep(1)
        shot(app, "19-settings-more\(suffix)")

        // a search
        app.tabBars.buttons["Verbindungen"].tap()
        let back = app.navigationBars.buttons.firstMatch
        if back.exists && !app.searchFields.firstMatch.exists { back.tap() }
        app.swipeDown()
        let search = app.searchFields.firstMatch
        expect(search, in: app, "20-search\(suffix)")
        search.tap()
        search.typeText("pi")
        sleep(1)
        shot(app, "20-search\(suffix)")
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

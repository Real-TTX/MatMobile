import XCTest

/// The iPad's layout with the invented library (`MATGATE_DEMO=1`; `SCREENSHOT_CLASS=IPadScreenshotTests`, on the simulator "MatGate iPad Pro 13 (M5)"):
/// the sidebar (Offene Sitzungen, Favoriten, Auf diesem Gerät with its folders, the Matgate) beside a level of the library, a session in the detail,
/// the settings as a sheet – held across and upright, light and dark – and a narrow window with the tabs of the phone (`MATGATE_NARROW=1`).
final class IPadScreenshotTests: IPadScreenshotCase {
    override var prefix: String { "MATGATE_" }

    private func launchDemo(_ look: String, narrow: Bool = false) -> XCUIApplication {
        launch(look, narrow: narrow, extra: ["MATGATE_DEMO": "1", "MATGATE_NO_BROWSER": "1"])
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
        XCTAssertFalse(item(app, "sidebar.own").exists)
        XCTAssertTrue(item(app, "connection").waitForExistence(timeout: 30))
        sleep(1)
        shot(app, "ipad-30-narrow")
    }

    private func tour(_ look: String) {
        let app = launchDemo(look)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "sidebar.own"), in: app, "ipad-01-library-across-\(look)", timeout: 30)
        expect(item(app, "connection"), in: app, "ipad-01-library-across-\(look)")
        sleep(1)
        expectReadable(app, "ipad-01-library-across-\(look)")
        shot(app, "ipad-01-library-across-\(look)")

        // a folder of this device from the sidebar
        let office = app.staticTexts["Büro"].firstMatch
        expect(office, in: app, "ipad-02-folder-across-\(look)")
        office.tap()
        sleep(1)
        shot(app, "ipad-02-folder-across-\(look)")

        // the Matgate
        let matgate = item(app, "sidebar.matgate")
        expect(matgate, in: app, "ipad-03-matgate-across-\(look)")
        matgate.tap()
        sleep(1)
        shot(app, "ipad-03-matgate-across-\(look)")

        // a session in the detail, then upright
        item(app, "sidebar.own").tap()
        expect(item(app, "connection"), in: app, "ipad-04-session-across-\(look)")
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "ipad-04-session-across-\(look)")
        XCTAssertTrue(item(app, "sidebar.session").waitForExistence(timeout: 5), "the session is in the sidebar")
        sleep(1)
        shot(app, "ipad-04-session-across-\(look)")
        // back to the library and the same connection again: its running session shows (the second open once left the folder on screen)
        item(app, "sidebar.own").tap()
        expect(item(app, "connection"), in: app, "ipad-04b-reopen-\(look)")
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "ipad-04b-reopen-\(look)")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "ipad-05-session-upright-\(look)")
        item(app, "disconnect").tap()
        XCTAssertTrue(item(app, "sidebar.session").waitForNonExistence(timeout: 5), "Trennen ends it")
        sleep(1)
        shot(app, "ipad-06-library-upright-\(look)")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)

        // the settings: a sheet of a form's size
        item(app, "sidebar.settings").tap()
        expect(item(app, "appHeader"), in: app, "ipad-07-settings-across-\(look)")
        sleep(1)
        shot(app, "ipad-07-settings-across-\(look)")
    }
}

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

        // a session in a narrow window: the phone's full screen
        item(app, "connection").tap()
        waitForPicture(app, "ipad-31-narrow-session")
        let disconnect = item(app, "disconnect")
        if !disconnect.isHittable, item(app, "showToolbar").exists { item(app, "showToolbar").tap() }
        sleep(1)
        shot(app, "ipad-31-narrow-session")
        disconnect.tap()
    }

    /// A terminal (the invented shell of "NAS-Konsole") beside a desktop session: the tab strip shows both, held across and upright – the
    /// terminal's columns follow the window – light and dark.
    func test4Terminal() throws {
        for look in ["light", "dark"] {
            let app = launchDemo(look)
            XCUIDevice.shared.orientation = .landscapeLeft
            expect(item(app, "sidebar.own"), in: app, "ipad-40-terminal-\(look)", timeout: 30)
            item(app, "sidebar.own").tap()
            // a desktop first, then the terminal: two tabs
            expect(item(app, "connection"), in: app, "ipad-40-terminal-\(look)")
            item(app, "connection").tap()
            waitForPicture(app, "ipad-40-terminal-\(look)")
            item(app, "sidebar.own").tap()
            let row = app.staticTexts["NAS-Konsole"].firstMatch
            expect(row, in: app, "ipad-40-terminal-\(look)")
            row.tap()
            let trust = item(app, "certificateTrust")
            expect(trust, in: app, "ipad-40-terminal-\(look)")
            trust.tap()
            let terminal = item(app, "terminal")
            waitForText(app, terminal, "demo@werkstatt", "ipad-40-terminal-\(look)")
            app.typeText("ls\n")
            waitForText(app, terminal, "projekte", "ipad-40-terminal-\(look)")
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "sessionTab").count, 2, "a desktop and a terminal")
            let across = terminal.value as? String ?? ""
            sleep(1)
            shot(app, "ipad-40-terminal-across-\(look)")
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
            XCTAssertNotEqual(terminal.value as? String ?? "", across, "upright: another size")
            shot(app, "ipad-41-terminal-upright-\(look)")
            app.terminate()
        }
    }

    private func waitForText(_ app: XCUIApplication, _ terminal: XCUIElement, _ text: String, _ name: String, timeout: TimeInterval = 20) {
        expect(terminal, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let value = terminal.value as? String, value.hasPrefix("phase=live"), value.contains(text) { return }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no \(text) – \(terminal.value as? String ?? "no value")")
    }

    /// The key bar's two rows (every key one line high) and the picture under the keyboard: it is not shrunk by the keyboard's height (it
    /// resized an "auto" desktop each time; the 20 points the split view then gives the home indicator still go – docs/MATGATE.md › 8) (11.12.2026).
    func test5SafeArea() throws {
        let app = launchDemo("light")
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "connection"), in: app, "ipad-40-keybar", timeout: 30)
        item(app, "connection").tap()
        waitForPicture(app, "ipad-40-keybar")
        let screen = item(app, "sessionScreen")
        sleep(3)
        let before = screen.frame.height
        item(app, "keyboard").tap()
        let bar = item(app, "keyBar")
        expect(bar, in: app, "ipad-40-keybar")
        sleep(2)
        XCTAssertGreaterThanOrEqual(screen.frame.height, before - 24, "the keyboard does not shrink the picture: \(before) → \(screen.frame.height)")
        for id in ["esc", "tab", "ctrl", "alt", "win", "delete", "ctrl-c", "ctrl-v", "ctrl-alt-delete", "f1", "f12", "home", "pageup", "printscreen", "altgr"] {
            let key = item(app, "key." + id)
            guard key.exists else { continue }
            XCTAssertLessThan(key.frame.height, 40, "\(id) is one line: \(key.frame)")
        }
        shot(app, "ipad-40-keybar")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot(app, "ipad-40b-keybar-upright")
        item(app, "key.hideKeyboard").tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        item(app, "disconnect").tap()
    }

    /// The numbers in the picture on the iPad: large with the graph, then medium in the bottom right corner; light and dark (11.12.2026).
    func test6Performance() throws {
        performance("light")
    }

    func test7PerformanceDark() throws {
        performance("dark")
    }

    private func performance(_ look: String) {
        let app = launchDemo(look)
        XCUIDevice.shared.orientation = .landscapeLeft
        expect(item(app, "connection"), in: app, "ipad-50-perf-\(look)", timeout: 30)
        item(app, "connection").tap()
        waitForPicture(app, "ipad-50-perf-\(look)")
        choose(app, "perfSize", "Groß (mit Graph)")
        let overlay = item(app, "perfOverlay")
        expect(overlay, in: app, "ipad-50-perf-\(look)", timeout: 5)
        sleep(6)
        XCTAssertTrue(overlay.label.contains("fps"), "the numbers: \(overlay.label)")
        shot(app, "ipad-50-perf-large-\(look)")
        choose(app, "perfSize", "Mittel")
        choose(app, "perfCorner", "Unten rechts")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        shot(app, "ipad-51-perf-medium-upright-\(look)")
        XCUIDevice.shared.orientation = .landscapeLeft
        choose(app, "perfCorner", "Oben links")
        choose(app, "perfSize", "Aus")
        item(app, "disconnect").tap()
    }

    private func choose(_ app: XCUIApplication, _ picker: String, _ option: String) {
        item(app, "display").tap()
        let menu = item(app, picker)
        expect(menu, in: app, "menu-" + picker, timeout: 5)
        menu.tap()
        let choice = app.buttons[option].firstMatch
        expect(choice, in: app, "menu-" + option, timeout: 5)
        choice.tap()
        sleep(1)
        // the panel closes with a tap beside it
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
    }

    /// Waits until the session is live and shows a picture (the DEBUG probe of its screen: frames > 0, more than 5 % not one colour).
    private func waitForPicture(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 30) {
        let screen = item(app, "sessionScreen")
        expect(screen, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            var values: [String: String] = [:]
            for part in (screen.value as? String ?? "").split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            if values["phase"] == "live", (Int(values["frames"] ?? "0") ?? 0) > 0, (Double(values["variety"] ?? "0") ?? 0) > 0.05 {
                return
            }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no picture – \(screen.value as? String ?? "no value")")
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
        waitForPicture(app, "ipad-04-session-across-\(look)")
        sleep(1)
        shot(app, "ipad-04-session-across-\(look)")

        // a second session from the favourites: the tab strip above the session shows both
        item(app, "sidebar.favorite").tap()
        expect(item(app, "sessionTabs"), in: app, "ipad-04c-tabs-\(look)")
        waitForPicture(app, "ipad-04c-tabs-\(look)")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "sessionTab").count, 2, "two tabs")
        sleep(1)
        shot(app, "ipad-04c-tabs-\(look)")
        // the other tab, then this one ends ("Trennen")
        app.descendants(matching: .any).matching(identifier: "sessionTab").element(boundBy: 0).tap()
        sleep(1)
        app.descendants(matching: .any).matching(identifier: "sessionTab").element(boundBy: 1).tap()
        sleep(1)
        item(app, "disconnect").tap()
        sleep(1)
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

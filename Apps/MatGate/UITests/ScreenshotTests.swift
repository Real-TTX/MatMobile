import XCTest

/// Walks through MatGate on the iPhone and keeps a screenshot of every screen in `SCREENSHOT_DIR`: the first start on this device (`MATGATE_RESET`,
/// nothing kept), then the invented library of `MATGATE_DEMO` (folders, RDP and VNC, an SSH connection opening the invented shell, the invented Matgate
/// "Matgate Büro"), light and dark. No screen shows the address of a real server.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(reset: Bool = false, demo: Bool = false, appearance: String = "light", live: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if reset {
            app.launchEnvironment["MATGATE_RESET"] = "1"
        }
        if demo {
            app.launchEnvironment["MATGATE_DEMO"] = "1"
        }
        if live {
            // the throwaway targets and the test Matgate – only for the live tests (their screens are never for the docs)
            for (name, value) in environment where name.hasPrefix("MATGATE_LIVE_") || name == "MATGATE_SERVER" || name == "MATGATE_TOKEN" {
                app.launchEnvironment[name] = value
            }
        }
        if let render = environment["MATGATE_RENDER"] {
            app.launchEnvironment["MATGATE_RENDER"] = render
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
        // a password typed is kept: the keychain switch goes on by itself (it was off and the password thrown away – 11.12.2026)
        let keep = app.switches["keepPassword"]
        XCTAssertEqual(keep.value as? String, "0", "off while no password is typed")
        let password = app.secureTextFields["connectionPassword"]
        password.tap()
        password.typeText("not-a-real-password")
        XCTAssertEqual(keep.value as? String, "1", "a typed password switches the keychain on")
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

        // a session of the invented desktop: full screen, the toolbar; "Zur Bibliothek" leaves it running
        item(app, "connection").tap()
        expect(item(app, "disconnect"), in: app, "16-session\(suffix)")
        waitForPicture(app, "16-session\(suffix)")
        controls(app)
        shot(app, "16-session\(suffix)")
        controls(app)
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

    // MARK: - sessions

    /// The invented desktop (`MATGATE_DEMO`): the picture comes, a tap and typed text change it, the keyboard with the key bar (both pages), the
    /// display menu, held across – light.
    func test4DemoSession() throws {
        demoSession(appearance: "light", suffix: "")
    }

    func test5DemoSessionDark() throws {
        demoSession(appearance: "dark", suffix: "-dark")
    }

    private func demoSession(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "30-session\(suffix)")
        anna.tap()
        let before = waitForPicture(app, "30-session\(suffix)")
        controls(app)
        sleep(1)
        shot(app, "30-session\(suffix)")

        // a tap on the picture is a click: the desktop draws a mark
        let screen = item(app, "sessionScreen")
        screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()

        // the keyboard and the key bar; typed text appears in the invented window
        controls(app)
        item(app, "keyboard").tap()
        let bar = item(app, "keyBar")
        expect(bar, in: app, "31-keyboard\(suffix)")
        if app.keyboards.firstMatch.waitForExistence(timeout: 5) {
            for key in ["h", "a", "l", "l", "o"] {
                app.keyboards.keys[key].firstMatch.tap()
            }
        } else {
            app.typeText("hallo")
        }
        sleep(2)
        let after = probe(screen)
        XCTAssertGreaterThan(Int(after["frames"] ?? "0") ?? 0, Int(before["frames"] ?? "0") ?? 0, "typing changed the picture")
        shot(app, "31-keyboard\(suffix)")

        // a sticky Ctrl, then the second page of the key bar (phone: one row)
        let ctrl = item(app, "key.ctrl")
        if ctrl.exists {
            ctrl.tap()
            XCTAssertTrue(ctrl.isSelected, "Ctrl stays down until the next key")
            item(app, "key.esc").tap()
            XCTAssertFalse(ctrl.isSelected, "and lets go after it")
        }
        let page = item(app, "key.page")
        if page.exists {
            page.tap()
            expect(item(app, "key.f1"), in: app, "32-keybar-more\(suffix)", timeout: 5)
            sleep(1)
            shot(app, "32-keybar-more\(suffix)")
            page.tap()
        }
        item(app, "key.hideKeyboard").tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "the keyboard went")

        // the display panel: quality, resolution (fit to window) with its scale, the whole picture
        let scaleBefore = probe(screen)["size"]?.split(separator: "x").compactMap { Int($0) } ?? []
        controls(app)
        item(app, "display").tap()
        let step100 = app.buttons["scale-100"].firstMatch
        XCTAssertTrue(step100.waitForExistence(timeout: 5), "the panel with the scale")
        sleep(1)
        shot(app, "33-display\(suffix)")
        // the scale (Matgate: 50 % on a phone): 100 % halves the desktop; the panel stays open meanwhile
        step100.tap()
        sleep(6)
        XCTAssertTrue(step100.exists, "the panel (and the bar) stays while it is open")
        shot(app, "33b-scale\(suffix)")
        let scaleAfter = probe(screen)["size"]?.split(separator: "x").compactMap { Int($0) } ?? []
        if scaleBefore.count == 2, scaleAfter.count == 2 {
            XCTAssertLessThan(scaleAfter[1], scaleBefore[1], "100 % is a smaller desktop than 50 %: \(scaleBefore) → \(scaleAfter)")
        }
        // back to 50 % (the scale is kept per connection: the next run starts there again), then the whole picture closes the panel
        app.buttons["scale-50"].firstMatch.tap()
        sleep(2)
        app.buttons["wholePicture"].firstMatch.tap()
        XCTAssertTrue(step100.waitForNonExistence(timeout: 5))

        // held across: the desktop follows the view
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let across = probe(screen)
        XCTAssertEqual(across["phase"], "live")
        if let size = across["size"]?.split(separator: "x").compactMap({ Int($0) }), size.count == 2 {
            XCTAssertGreaterThan(size[0], size[1], "a desktop as wide as the view across: \(across["size"] ?? "")")
        }
        controls(app)
        shot(app, "34-session-across\(suffix)")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        controls(app)
        item(app, "disconnect").tap()
        expect(item(app, "connection"), in: app, "35-after\(suffix)")
    }

    /// The safe area (11.12.2026) and the key bar on one line: the invented desktop inside the safe area (the default) – the size of "fit to
    /// window" leaves the Dynamic Island and the home indicator out –, the key bar scrolled to its end and its second page (every key one line
    /// high), then "Sicherer Bereich" off in the display panel: the picture and the desktop reach the edges; upright and across.
    func test12SafeArea() throws {
        let app = launch(demo: true, appearance: "light")
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "36-safe-area")
        anna.tap()
        waitForPicture(app, "36-safe-area")
        let screen = item(app, "sessionScreen")
        controls(app)
        sleep(1)
        shot(app, "36-safe-area")
        let inside = size(probe(screen))

        // the key bar: every key on one line, at the end of the row and on the second page
        controls(app)
        item(app, "keyboard").tap()
        let bar = item(app, "keyBar")
        expect(bar, in: app, "37-keybar-end")
        sleep(1)
        oneLine(app, ["esc", "tab", "ctrl", "alt", "win", "delete"])
        bar.swipeLeft()
        bar.swipeLeft()
        sleep(1)
        oneLine(app, ["ctrl-c", "ctrl-v", "ctrl-alt-delete"])
        shot(app, "37-keybar-end")
        let page = item(app, "key.page")
        if page.exists {
            page.tap()
            expect(item(app, "key.f1"), in: app, "37b-keybar-more-end", timeout: 5)
            oneLine(app, ["f1", "f10", "f12"])
            bar.swipeLeft()
            bar.swipeLeft()
            sleep(1)
            oneLine(app, ["home", "end", "pageup", "pagedown", "insert", "printscreen", "menu", "altgr"])
            shot(app, "37b-keybar-more-end")
            page.tap()
        }
        item(app, "key.hideKeyboard").tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "the keyboard went")

        // the whole screen
        safeArea(app, on: false)
        sleep(3)
        let whole = size(probe(screen))
        XCTAssertGreaterThan(whole.height, inside.height, "the desktop grew into the whole screen: \(inside) → \(whole)")
        controls(app)
        shot(app, "38-whole-screen")

        // across: the island's side and the home indicator
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let wholeAcross = size(probe(screen))
        shot(app, "38b-whole-screen-across")
        safeArea(app, on: true)
        sleep(3)
        let insideAcross = size(probe(screen))
        XCTAssertGreaterThan(wholeAcross.width, insideAcross.width, "across, the safe area leaves the sides out: \(insideAcross) / \(wholeAcross)")
        controls(app)
        shot(app, "36b-safe-area-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        controls(app)
        let disconnect = item(app, "disconnect")
        if disconnect.waitForExistence(timeout: 3) && disconnect.isHittable { disconnect.tap() }
    }

    /// The numbers in the picture (11.12.2026, as Matgate's page and ThixGate): chosen in the display menu – large with the graph of the last
    /// minute in the top left corner, then small in the bottom right –, the chips of the status line; light and dark. The invented desktop has no
    /// latency or data rate: only the pictures shown a second (and the frames it sends).
    func test13Performance() throws {
        performance(appearance: "light", suffix: "")
    }

    func test14PerformanceDark() throws {
        performance(appearance: "dark", suffix: "-dark")
    }

    private func performance(appearance: String, suffix: String) {
        let app = launch(demo: true, appearance: appearance)
        let anna = app.staticTexts["Arbeitsplatz Anna"].firstMatch
        expect(anna, in: app, "39-perf\(suffix)")
        anna.tap()
        waitForPicture(app, "39-perf\(suffix)")
        choose(app, "perfSize", "Groß (mit Graph)")
        let overlay = item(app, "perfOverlay")
        expect(overlay, in: app, "39-perf\(suffix)", timeout: 5)
        sleep(6)
        XCTAssertTrue(overlay.label.contains("fps"), "the numbers: \(overlay.label)")
        controls(app)
        XCTAssertTrue(item(app, "sessionStatus").label.contains("fps"), "the chips: \(item(app, "sessionStatus").label)")
        sleep(1)
        shot(app, "39-perf-large\(suffix)")
        choose(app, "perfSize", "Klein")
        choose(app, "perfCorner", "Unten rechts")
        sleep(2)
        shot(app, "39b-perf-small\(suffix)")
        XCUIDevice.shared.orientation = .landscapeLeft
        choose(app, "perfSize", "Mittel")
        sleep(3)
        shot(app, "39c-perf-medium-across\(suffix)")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        choose(app, "perfCorner", "Oben links")
        choose(app, "perfSize", "Aus")
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3), "off: no numbers")
    }

    /// An option of a picker in the display menu.
    private func choose(_ app: XCUIApplication, _ picker: String, _ option: String) {
        let menu = item(app, picker)
        // the bar may just be hiding (after turning): once more when the panel did not come
        for _ in 0..<3 where !menu.exists {
            controls(app)
            item(app, "display").tap()
            _ = menu.waitForExistence(timeout: 3)
        }
        expect(menu, in: app, "menu-" + picker, timeout: 2)
        menu.tap()
        let choice = app.buttons[option].firstMatch
        expect(choice, in: app, "menu-" + option, timeout: 5)
        choice.tap()
        sleep(1)
        // the panel closes with a tap beside it
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        sleep(1)
    }

    private func size(_ values: [String: String]) -> (width: Int, height: Int) {
        let parts = (values["size"] ?? "").split(separator: "x").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : (0, 0)
    }

    /// Keys of the bar on screen are one line high (a wrapped label made a key twice as high).
    private func oneLine(_ app: XCUIApplication, _ ids: [String]) {
        for id in ids {
            let key = item(app, "key." + id)
            guard key.exists else { continue }
            XCTAssertLessThan(key.frame.height, 40, "\(id) is one line: \(key.frame)")
        }
    }

    /// "Sicherer Bereich" in the display panel.
    private func safeArea(_ app: XCUIApplication, on: Bool) {
        controls(app)
        item(app, "display").tap()
        let toggle = app.switches["safeAreaToggle"].firstMatch
        expect(toggle, in: app, "safe-area-toggle", timeout: 5)
        if ((toggle.value as? String) == "1") != on {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        }
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
    }

    /// The throwaway TigerVNC as an own connection (`MATGATE_LIVE_VNC=10.10.238.204:14853`, `MATGATE_LIVE_VNC_PASSWORD`): a picture comes.
    func test6LiveVNC() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_VNC"] ?? "").isEmpty, "MATGATE_LIVE_VNC is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live VNC")
        waitForPicture(app, "live-vnc", timeout: 40)
        controls(app)
        sleep(1)
        shot(app, "live-vnc")
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The throwaway xrdp with TLS (`MATGATE_LIVE_RDP_TLS=10.10.238.204:14851`, `MATGATE_LIVE_RDP_USER`, `MATGATE_LIVE_RDP_PASSWORD`): the unknown
    /// certificate is asked for ("Nur diesmal"), then a picture. Needs the RDP engine (lane rdp-core): with the interface stub it ends at once.
    func test7LiveRDP() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_RDP_TLS"] ?? "").isEmpty, "MATGATE_LIVE_RDP_TLS is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live RDP")
        let once = item(app, "certificateOnce")
        if once.waitForExistence(timeout: 20) {
            shot(app, "live-rdp-certificate")
            once.tap()
        }
        waitForPicture(app, "live-rdp", timeout: 40)
        controls(app)
        shot(app, "live-rdp")
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The test Matgate (`MATGATE_SERVER`, `MATGATE_TOKEN`): "Test VNC" and "Test RDP" of its folder "Labor" through Matgate's screen socket.
    func test8Matgate() throws {
        try XCTSkipIf((environment["MATGATE_SERVER"] ?? "").isEmpty || (environment["MATGATE_TOKEN"] ?? "").isEmpty, "no test Matgate")
        let app = launch(demo: true, live: true)
        let lab = app.staticTexts["Labor"].firstMatch
        expect(lab, in: app, "live-matgate-library", timeout: 30)
        for _ in 0..<6 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        for name in ["Test VNC", "Test RDP"] {
            let row = app.staticTexts[name].firstMatch
            expect(row, in: app, "live-matgate-\(name)")
            row.tap()
            let file = "live-matgate-" + name.lowercased().replacingOccurrences(of: " ", with: "-")
            waitForPicture(app, file, timeout: 45)
            controls(app)
            shot(app, file)
            controls(app)
            item(app, "toLibrary").tap()
        }
        // both run: the tab Sitzungen lists them
        app.tabBars.buttons["Sitzungen"].tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "session").count, 2)
        shot(app, "live-matgate-sessions")
        for _ in 0..<2 {
            item(app, "session").tap()
            controls(app)
            item(app, "disconnect").tap()
            sleep(1)
        }
    }

    // MARK: - terminals (SSH)

    /// The invented shell of `MATGATE_DEMO` ("NAS-Konsole"): its invented host key asked first (Vertrauen), the greeting and the prompt, `ls`
    /// typed, Ctrl of the key bar and C (^C), the second page of the keys, the text size, held across (the server is told the new size); the
    /// form of an SSH connection with its key. Light library, the terminal dark.
    func test9Terminal() throws {
        let app = launch(demo: true)
        openConnection(app, "NAS-Konsole")
        let trust = item(app, "certificateTrust")
        expect(trust, in: app, "40-host-key")
        sleep(1)
        shot(app, "40-host-key")
        trust.tap()

        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "demo@werkstatt", "41-terminal")
        app.typeText("ls\n")
        waitForTerminal(app, terminal, containing: "projekte", "41-terminal")
        app.typeText("uptime\n")
        waitForTerminal(app, terminal, containing: "12 days", "41-terminal")
        sleep(1)
        shot(app, "41-terminal")

        item(app, "key.ctrl").tap()
        XCTAssertTrue(item(app, "key.ctrl").isSelected, "Ctrl stays down for the next key")
        app.typeText("c")
        waitForTerminal(app, terminal, containing: "^C", "42-ctrl-c")
        XCTAssertFalse(item(app, "key.ctrl").isSelected, "and lets go after it")
        item(app, "key.page").tap()
        expect(item(app, "key.f1"), in: app, "42-keys-page-2")
        sleep(1)
        shot(app, "42-keys-page-2")
        item(app, "key.page").tap()

        // the text size
        item(app, "textSize").tap()
        let larger = app.buttons["Größere Schrift"].firstMatch
        expect(larger, in: app, "43-text-size")
        larger.tap()
        // and back: the tour keeps the default size
        item(app, "textSize").tap()
        let smaller = app.buttons["Kleinere Schrift"].firstMatch
        expect(smaller, in: app, "43-text-size")
        smaller.tap()

        // held across: more columns, the shell is told (the demo answers stty size)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        expectSizeAnswer(app, terminal, command: "stty size", prefix: "", "44-across")
        shot(app, "44-across")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)

        // exit: the shell ends, "Neu verbinden" brings a new one below a line
        app.typeText("exit\n")
        let reconnect = item(app, "reconnect")
        expect(reconnect, in: app, "45-ended")
        sleep(1)
        shot(app, "45-ended")
        reconnect.tap()
        waitForTerminal(app, terminal, containing: "Neue Verbindung", "45-reconnected")
        item(app, "disconnect").tap()

        // the form of an SSH connection: the key section
        let row = app.staticTexts["NAS-Konsole"].firstMatch
        expect(row, in: app, "46-form")
        row.press(forDuration: 1.2)
        app.buttons["Bearbeiten"].firstMatch.tap()
        expect(app.textFields["connectionName"], in: app, "46-form")
        app.swipeUp()
        expect(item(app, "importKey"), in: app, "46-form")
        sleep(1)
        shot(app, "46-form-ssh")
        app.buttons["cancelConnection"].tap()
    }

    /// The throwaway SSH server (`MATGATE_LIVE_SSH=10.10.238.204:14854`, `MATGATE_LIVE_SSH_USER`, `MATGATE_LIVE_SSH_PASSWORD`): its host key asked
    /// ("Nur diesmal"), signed in with the saved password, a command, `stty size` as the terminal says, the size after turning, exit. Its screens
    /// show the test server: never for the docs.
    func test10LiveSSH() throws {
        try XCTSkipIf((environment["MATGATE_LIVE_SSH"] ?? "").isEmpty, "MATGATE_LIVE_SSH is not set")
        let app = launch(demo: true, live: true)
        openConnection(app, "Live SSH")
        let once = item(app, "certificateOnce")
        expect(once, in: app, "live-ssh-host-key", timeout: 30)
        shot(app, "live-ssh-host-key")
        once.tap()

        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "$", "live-ssh", timeout: 30)
        app.typeText("echo MATGATE-$((6*7))\n")
        waitForTerminal(app, terminal, containing: "MATGATE-42", "live-ssh")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            expectSizeAnswer(app, terminal, command: "clear; echo SIZE $(stty size)", prefix: "SIZE ", "live-ssh-size-\(orientation.rawValue)")
        }
        XCUIDevice.shared.orientation = .portrait
        shot(app, "live-ssh")
        app.typeText("exit\n")
        expect(item(app, "reconnect"), in: app, "live-ssh-ended")
        XCTAssertTrue((item(app, "endReason").label).contains("beendet"), item(app, "endReason").label)
        item(app, "disconnect").tap()
    }

    /// SSH through Matgate (docs/MATGATE.md › 16, Matgate ≥ 0.75.0): "Test SSH" of the test Matgate opens as a terminal ON Matgate – no sheet, the
    /// login is Matgate's –, a command, the size; "Test SSH ohne Passwort": Matgate asks in the terminal ("login as:", the password). Needs
    /// `MATGATE_SERVER` + `MATGATE_TOKEN` of a Matgate seeded with them (`matgate-test-token.mjs --seed`) and `MATGATE_LIVE_SSH_PASSWORD`.
    func test11MatgateSSH() throws {
        try XCTSkipIf((environment["MATGATE_SERVER"] ?? "").isEmpty || (environment["MATGATE_TOKEN"] ?? "").isEmpty, "no test Matgate")
        let password = try XCTUnwrap(environment["MATGATE_LIVE_SSH_PASSWORD"].flatMap { $0.isEmpty ? nil : $0 }, "MATGATE_LIVE_SSH_PASSWORD")
        let app = launch(demo: true, live: true)
        let lab = app.staticTexts["Labor"].firstMatch
        expect(lab, in: app, "live-matgate-ssh-library", timeout: 30)
        for _ in 0..<6 where !lab.isHittable { app.swipeUp() }
        lab.tap()

        let stored = app.staticTexts["Test SSH"].firstMatch
        expect(stored, in: app, "live-matgate-ssh-row")
        stored.tap()
        let terminal = item(app, "terminal")
        waitForTerminal(app, terminal, containing: "$", "live-matgate-ssh", timeout: 30)
        XCTAssertFalse(item(app, "certificateTrust").exists, "Matgate signs in: no host key asked here")
        app.typeText("echo VIA-MATGATE-$((6*7))\n")
        waitForTerminal(app, terminal, containing: "VIA-MATGATE-42", "live-matgate-ssh")
        expectSizeAnswer(app, terminal, command: "clear; echo SIZE $(stty size)", prefix: "SIZE ", "live-matgate-ssh-size")
        shot(app, "live-matgate-ssh")
        controls(app)
        item(app, "toLibrary").tap()

        let asking = app.staticTexts["Test SSH ohne Passwort"].firstMatch
        expect(asking, in: app, "live-matgate-ssh-ask-row")
        asking.tap()
        let second = item(app, "terminal")
        waitForTerminal(app, second, containing: "login as:", "live-matgate-ssh-ask", timeout: 30)
        app.typeText("demo\n")
        waitForTerminal(app, second, containing: "password:", "live-matgate-ssh-ask")
        app.typeText(password + "\n")
        waitForTerminal(app, second, containing: "$", "live-matgate-ssh-ask", timeout: 30)
        app.typeText("echo ASKED-$((6*7))\n")
        waitForTerminal(app, second, containing: "ASKED-42", "live-matgate-ssh-ask")
        shot(app, "live-matgate-ssh-ask")
        app.typeText("exit\n")
        expect(item(app, "reconnect"), in: app, "live-matgate-ssh-ended")
        item(app, "disconnect").tap()

        app.tabBars.buttons["Sitzungen"].tap()
        item(app, "session").tap()
        controls(app)
        item(app, "disconnect").tap()
    }

    /// The DEBUG probe of the terminal: phase, size (columns x rows), text (the last lines).
    private func terminalProbe(_ terminal: XCUIElement) -> [String: String] {
        var values: [String: String] = [:]
        let value = terminal.value as? String ?? ""
        for part in value.split(separator: " ", maxSplits: 3) {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        if let range = value.range(of: "text=") { values["text"] = String(value[range.upperBound...]) }
        return values
    }

    /// The size reaches the shell: the probe's `sent` (what the engine was told last) is the terminal's size, and `stty size` ("rows columns")
    /// answers its columns. (Not its rows: XCUITest types with hardware key events, so iOS hides the on-screen keyboard while it types and the
    /// terminal is taller for that moment – the shell rightly says so.)
    private func expectSizeAnswer(_ app: XCUIApplication, _ terminal: XCUIElement, command: String, prefix: String, _ name: String) {
        let end = Date().addingTimeInterval(20)
        var last = ""
        while Date() < end {
            app.typeText(command + "\n")
            sleep(2)
            let values = terminalProbe(terminal)
            last = terminal.value as? String ?? ""
            let size = (values["size"] ?? "0x0").split(separator: "x")
            guard size.count == 2, values["sent"] == values["size"], let text = values["text"] else { continue }
            if text.range(of: NSRegularExpression.escapedPattern(for: prefix) + "[0-9]+ \(size[0])\\b", options: .regularExpression) != nil { return }
        }
        shot(app, name + "-failed")
        XCTFail("\(name): the shell does not have the terminal's size – \(last)")
    }

    private func waitForTerminal(_ app: XCUIApplication, _ terminal: XCUIElement, containing text: String, _ name: String, timeout: TimeInterval = 15) {
        expect(terminal, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let values = terminalProbe(terminal)
            if values["phase"] == "live", values["text"]?.contains(text) == true { return }
            usleep(300_000)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no \(text) – \(terminal.value as? String ?? "no value")")
    }

    private func openConnection(_ app: XCUIApplication, _ name: String) {
        let row = app.staticTexts[name].firstMatch
        expect(row, in: app, "open-\(name)", timeout: 30)
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        row.tap()
    }

    /// The DEBUG probe of the session's screen: phase, size, frames, variety.
    private func probe(_ screen: XCUIElement) -> [String: String] {
        var values: [String: String] = [:]
        for part in (screen.value as? String ?? "").split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return values
    }

    /// Waits until the session is live and shows a picture (frames > 0, more than 5 % of it not one colour).
    @discardableResult
    private func waitForPicture(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 30) -> [String: String] {
        let screen = item(app, "sessionScreen")
        expect(screen, in: app, name, timeout: 20)
        let end = Date().addingTimeInterval(timeout)
        var values: [String: String] = [:]
        while Date() < end {
            values = probe(screen)
            if values["phase"] == "live", (Int(values["frames"] ?? "0") ?? 0) > 0, (Double(values["variety"] ?? "0") ?? 0) > 0.05 {
                return values
            }
            sleep(1)
        }
        shot(app, name + "-failed")
        XCTFail("\(name): no picture – \(screen.value as? String ?? "no value")")
        return values
    }

    /// The toolbar of the phone's session hides by itself: brings it back.
    private func controls(_ app: XCUIApplication) {
        let disconnect = item(app, "disconnect")
        if disconnect.exists && disconnect.isHittable { return }
        let show = item(app, "showToolbar")
        if show.waitForExistence(timeout: 3) {
            show.tap()
            _ = disconnect.waitForExistence(timeout: 3)
        }
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // held across, the screen comes as the upright panel: turned as a person sees it (IPadScreenshotCase.upright)
        let across = XCUIDevice.shared.orientation.isLandscape
        let screenshot = across ? XCUIScreen.main.screenshot() : app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = environment["SCREENSHOT_DIR"], !dir.isEmpty {
            let data = across ? IPadScreenshotCase.upright(screenshot) : screenshot.pngRepresentation
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}

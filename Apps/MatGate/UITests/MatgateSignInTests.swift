import XCTest

/// The device sign-in at a TEST Matgate, live (`MATGATE_SIGNIN_SERVER`, e.g. the throwaway http://10.10.238.204:14850 seeded by
/// `node scripts/matgate-test-token.mjs <server> --seed`; skipped without): a first start (`MATGATE_RESET`, nothing kept), Welcome → "Mit Matgate
/// anmelden" → the address → the code, which the test allows on Matgate's page as the test account (`MatgateWebSignIn`, as a person would in the
/// browser) → the app polls, gets its token, reads `me` and the library → the Matgate's section with the folder "Labor" and its four test connections.
/// Matgate keeps one device per person, app and name: each run replaces the device of the run before (the simulator's name). The screenshots show
/// the address of the test Matgate – they stay in build/screenshots, never in the docs.
final class MatgateSignInTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var server: String? { environment["MATGATE_SIGNIN_SERVER"].flatMap { $0.isEmpty ? nil : $0 } }

    /// What `matgate-test-token.mjs --seed` puts into the folder "Labor".
    private let connections = ["Test RDP", "Test RDP NLA", "Test VNC", "Test RDP ohne Passwort"]

    override func setUp() {
        continueAfterFailure = false
    }

    func testSignInWithACodeShowsTheLibraryOfMatgate() throws {
        guard let server, let url = URL(string: server) else { throw XCTSkip("no test Matgate (MATGATE_SIGNIN_SERVER)") }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        app.launchEnvironment["MATGATE_RESET"] = "1"
        app.launchEnvironment["MATGATE_NO_BROWSER"] = "1"
        app.launchEnvironment["MATGATE_APPEARANCE"] = "light"
        app.launch()

        let signIn = app.buttons["signInMatgate"]
        expect(signIn, in: app, "40-welcome")
        signIn.tap()

        let field = app.textFields["server"]
        expect(field, in: app, "41-address")
        field.tap()
        field.typeText(server)
        shot(app, "41-address")
        let connect = app.buttons["connect"]
        connect.tap()

        let code = app.staticTexts["userCode"]
        if !code.waitForExistence(timeout: 8), connect.exists, connect.isHittable {
            // the iPad's form sheet still moving with the keyboard swallowed the tap (nothing started: no progress, no error) – once more
            shot(app, "41b-no-start")
            connect.tap()
        }
        expect(code, in: app, "42-code", timeout: 20)
        let userCode = code.label
        XCTAssertTrue(userCode.range(of: #"^[A-Z]{4}-[0-9]{4}$"#, options: .regularExpression) != nil, "Matgate's code as KQPM-4821: \(userCode)")
        shot(app, "42-code")

        // as a person in the browser: sign in on Matgate and allow the code the app shows
        try MatgateWebSignIn(server: url).allow(code: userCode)

        // the app polls (every 5 s), reads me and the library and leaves the sheet: the Matgate's section with its folder
        let folder = app.staticTexts["Labor"]
        expect(folder, in: app, "43-library", timeout: 45)
        XCTAssertTrue(app.staticTexts["Matgate"].exists, "the section of the Matgate, named without its address")
        // the address as the app would write it (`MatServer.display`: no scheme) – any text naming the host counts
        let host = url.host ?? server
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", host)).count, 0, "the library never shows the address")
        sleep(1)
        shot(app, "43-library")

        folder.tap()
        for name in connections {
            expect(app.staticTexts[name], in: app, "44-labor")
        }
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "connection").count, connections.count, "exactly the four of the folder")
        sleep(1)
        shot(app, "44-labor")
    }

    // MARK: - helpers

    private func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 15) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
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

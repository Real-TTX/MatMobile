import XCTest

/// The base of every app's `IPadScreenshotTests` (compiled into each UI-test target, project.yml): runs only on an iPad, launches the app in German with
/// every `<prefix>*` of the environment and a look (`<prefix>APPEARANCE`) or a narrow window (`<prefix>NARROW=1`), and writes each screen as a person sees
/// it into `SCREENSHOT_DIR` – XCUIScreen gives a device held across as the upright panel, `upright` turns it.
class IPadScreenshotCase: XCTestCase {
    /// The prefix of the app's DEBUG hooks: MATPHOTO_, MATDO_, MATPAPER_.
    var prefix: String { "" }
    var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the layout of the iPad: on an iPad simulator only")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    func launch(_ look: String, narrow: Bool = false, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        for (name, value) in environment where name.hasPrefix(prefix) {
            app.launchEnvironment[name] = value
        }
        for (name, value) in extra {
            app.launchEnvironment[name] = value
        }
        app.launchEnvironment[prefix + "APPEARANCE"] = look
        if narrow {
            app.launchEnvironment[prefix + "NARROW"] = "1"
        }

        app.launch()
        return app
    }

    func item(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func expect(_ element: XCUIElement, in app: XCUIApplication, _ name: String, timeout: TimeInterval = 10) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    /// A form no wider than a page (MatLayout.readableWidth, 680 points): its first row.
    func expectReadable(_ app: XCUIApplication, _ name: String) {
        let row = app.cells.firstMatch
        guard row.exists else { return }
        XCTAssertLessThanOrEqual(row.frame.width, 700, "\(name): the rows of the form are \(row.frame.width) wide")
    }

    func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? Self.upright(screenshot).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// The screen as a person sees it.
    static func upright(_ screenshot: XCUIScreenshot) -> Data {
        let image = screenshot.image
        let orientation = XCUIDevice.shared.orientation
        guard orientation.isLandscape else {
            return screenshot.pngRepresentation
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        if image.size.width > image.size.height {
            // the turn is in the image's orientation (its PNG is the panel): drawn, it is applied
            return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
        }

        let size = CGSize(width: image.size.height, height: image.size.width)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            if orientation == .landscapeLeft {
                cg.translateBy(x: 0, y: size.height)
                cg.rotate(by: -.pi / 2)
            } else {
                cg.translateBy(x: size.width, y: 0)
                cg.rotate(by: .pi / 2)
            }
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

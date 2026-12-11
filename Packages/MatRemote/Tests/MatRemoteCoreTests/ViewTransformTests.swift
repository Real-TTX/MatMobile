import XCTest
@testable import MatRemoteCore

final class ViewTransformTests: XCTestCase {
    func testJavaScriptRoundingTakesHalvesUp() {
        XCTAssertEqual(jsRound(2.5), 3)
        XCTAssertEqual(jsRound(2.4999), 2)
        XCTAssertEqual(jsRound(-2.5), -2)
        XCTAssertEqual(jsRound(-0.5), 0)
        XCTAssertEqual(jsRound(-0.51), -1)
        // Math.round(0.49999999999999994) is 0 (floor(x + 0.5) would give 1), and nothing traps.
        XCTAssertEqual(jsRound(0.49999999999999994), 0)
        XCTAssertEqual(jsRound(.nan), 0)
        XCTAssertEqual(jsRound(.infinity), Int.max)
        XCTAssertEqual(jsRound(-.infinity), Int.min)
    }

    func testThePictureIsFittedIntoTheViewAndCentred() {
        // A phone held upright and a desktop of 1280 × 720.
        let view = ViewTransform(width: 390, height: 844, remote: PixelSize(width: 1280, height: 720))
        XCTAssertEqual(view.fit, 390.0 / 1280, accuracy: 1e-9)
        XCTAssertEqual(view.picture.width, 390, accuracy: 1e-9)
        XCTAssertEqual(view.picture.height, 219.375, accuracy: 1e-9)
        XCTAssertEqual(view.picture.x, 0, accuracy: 1e-9)
        XCTAssertEqual(view.picture.y, (844 - 219.375) / 2, accuracy: 1e-9)
        XCTAssertFalse(view.overflows)
        // Held across: the height decides.
        let across = ViewTransform(width: 844, height: 390, remote: PixelSize(width: 1280, height: 720))
        XCTAssertEqual(across.fit, 390.0 / 720, accuracy: 1e-9)
        XCTAssertEqual(across.picture.x, (844 - 1280 * 390.0 / 720) / 2, accuracy: 1e-9)
    }

    func testViewAndDesktopPointsGoBothWays() {
        let view = ViewTransform(width: 390, height: 844, remote: PixelSize(width: 1280, height: 720))
        XCTAssertTrue(view.viewToRemote(ViewPoint(x: 195, y: 422)) == (640, 360))
        XCTAssertEqual(view.remoteToView(x: 640, y: 360), ViewPoint(x: 195, y: 422))
        XCTAssertTrue(view.viewToRemote(ViewPoint(x: 0, y: view.picture.y)) == (0, 0))
        // Off the picture: kept on the desktop (or not, when asked).
        XCTAssertTrue(view.viewToRemote(ViewPoint(x: 195, y: 10)) == (640, 0))
        XCTAssertLessThan(view.viewToRemote(ViewPoint(x: 195, y: 10), clamped: false).y, 0)
        XCTAssertTrue(view.viewToRemote(ViewPoint(x: 500, y: 844)) == (1279, 719))
        for (x, y) in [(10, 20), (1000, 700), (333, 444)] {
            let back = view.viewToRemote(view.remoteToView(x: x, y: y))
            XCTAssertTrue(back == (x, y), "\(x),\(y) → \(back)")
        }
    }

    func testZoomIsKeptBetweenOneAndFiveAndKeepsThePointUnderTheFingers() {
        var view = ViewTransform(width: 768, height: 800, remote: PixelSize(width: 1280, height: 1280))
        let anchor = ViewPoint(x: 390, y: 600)
        let before = content(view, anchor)
        view.zoom(to: 2, anchor: anchor)
        XCTAssertEqual(view.zoom, 2)
        XCTAssertEqual(content(view, anchor).x, before.x, accuracy: 1e-6)
        XCTAssertEqual(content(view, anchor).y, before.y, accuracy: 1e-6)
        view.zoom(to: 9, anchor: anchor)
        XCTAssertEqual(view.zoom, 5)
        view.zoom(to: 0.2, anchor: anchor)
        XCTAssertEqual(view.zoom, 1)
        XCTAssertFalse(view.overflows)
    }

    func testThePinchStartsFromWhereTheGestureStarted() {
        // Matgate pan-and-zoom.js: pinching zooms around the fingers – what is under them stays under them, also when they move.
        var view = ViewTransform(width: 768, height: 800, remote: PixelSize(width: 1280, height: 1280))
        view.set(zoom: 2, panX: -300, panY: -300)
        let start = view
        let wasUnder = content(view, ViewPoint(x: 390, y: 600))
        view.pinch(from: start, startCenter: ViewPoint(x: 390, y: 600), center: ViewPoint(x: 380, y: 610), scale: 1.5)
        XCTAssertEqual(view.zoom, 3)
        let nowUnder = content(view, ViewPoint(x: 380, y: 610))
        XCTAssertEqual(nowUnder.x, wasUnder.x, accuracy: 1e-6)
        XCTAssertEqual(nowUnder.y, wasUnder.y, accuracy: 1e-6)
    }

    func testThePanIsKeptWithinThePictureAndCentresWhatFits() {
        var view = ViewTransform(width: 768, height: 800, remote: PixelSize(width: 1280, height: 1280))
        view.set(zoom: 2, panX: 0, panY: 0)
        XCTAssertTrue(view.overflows)
        view.pan(dx: 1000, dy: 1000)
        XCTAssertEqual(view.panX, 0)
        XCTAssertEqual(view.panY, 0)
        view.pan(dx: -10000, dy: -10000)
        XCTAssertEqual(view.panX, 768 - 1536, accuracy: 1e-9)
        XCTAssertEqual(view.panY, 800 - 1536, accuracy: 1e-9)
        view.resetZoom()
        XCTAssertEqual(view.panX, 0)
        XCTAssertEqual(view.panY, (800 - 768) / 2)
    }

    func testTheKeyboardLeavesLessToSeeAndThePictureFollowsThePointer() {
        // The desktop fills the phone; the keyboard covers all but the top 500 points.
        var view = ViewTransform(width: 390, height: 844, remote: PixelSize(width: 390, height: 844))
        XCTAssertFalse(view.autoPan(keep: 200, 800))
        view.setVisible(ViewRect(width: 390, height: 500))
        XCTAssertTrue(view.overflows)
        XCTAssertEqual(view.panY, 0)
        // The pointer near the bottom: the picture moves up until it is 40 points inside what is seen.
        XCTAssertTrue(view.autoPan(keep: 200, 800))
        XCTAssertEqual(view.remoteToView(x: 200, y: 800).y, 460, accuracy: 1e-9)
        // Further down than the picture can go: as far as it goes.
        view.autoPan(keep: 200, 843)
        XCTAssertEqual(view.panY, 500 - 844, accuracy: 1e-9)
        // Already inside: nothing moves.
        XCTAssertFalse(view.autoPan(keep: 200, 700))
        // The keyboard goes: centred again.
        view.setVisible(nil)
        XCTAssertEqual(view.panY, 0)
    }

    func testAZoomedPictureFollowsThePointerSideways() {
        var view = ViewTransform(width: 390, height: 844, remote: PixelSize(width: 1280, height: 720))
        view.zoom(to: 3, anchor: ViewPoint(x: 0, y: 422))
        XCTAssertEqual(view.panX, 0)
        XCTAssertTrue(view.autoPan(keep: 1200, 360))
        XCTAssertEqual(view.remoteToView(x: 1200, y: 360).x, 390 - 40, accuracy: 1e-9)
    }

    private func content(_ view: ViewTransform, _ point: ViewPoint) -> (x: Double, y: Double) {
        ((point.x - view.picture.x) / view.scale, (point.y - view.picture.y) / view.scale)
    }
}

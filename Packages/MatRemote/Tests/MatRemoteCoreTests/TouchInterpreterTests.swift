import XCTest
@testable import MatRemoteCore

// The touch rules of Matgate's screen page (AgentScreenPage.cs) as vectors: what Matgate's browser tests tests/touch-pointer.js and
// tests/pan-and-zoom.js check against a VNC server that writes down what it receives, and the numbers of the handler (hold 550 ms, the
// ring at half of it, the drag window 300 ms, the press after 100 ms, thresholds 6/8, two fingers 12/8/30, scroll × 4, taps 400/600 ms).
final class TouchInterpreterTests: XCTestCase {
    private var time = 1000.0
    private var outputs: [TouchOutput] = []

    private func make(_ mode: PointerMode, width: Double = 390, height: Double = 844, remote: PixelSize = PixelSize(width: 1280, height: 720),
                      rightClick: RightClickStyle = .both, holdMs: Double = 550, fast: Bool = false) -> TouchInterpreter {
        time = 1000
        outputs = []
        return TouchInterpreter(settings: TouchSettings(mode: mode, rightClick: rightClick, holdMs: holdMs, fastResponse: fast),
                                transform: ViewTransform(width: width, height: height, remote: remote))
    }

    // Each step: the time moves on, then the event; a frame after every move (the display link).
    @discardableResult
    private func down(_ touch: TouchInterpreter, _ id: Int, _ x: Double, _ y: Double, after ms: Double = 0) -> [TouchOutput] {
        time += ms
        return record(touch.touchDown(id: id, at: ViewPoint(x: x, y: y), time: time))
    }

    @discardableResult
    private func move(_ touch: TouchInterpreter, _ id: Int, _ x: Double, _ y: Double, after ms: Double = 0, frame: Bool = true) -> [TouchOutput] {
        time += ms
        var got = touch.touchMoved(id: id, to: ViewPoint(x: x, y: y), time: time)
        if frame { got += touch.frame(at: time) }
        return record(got)
    }

    @discardableResult
    private func up(_ touch: TouchInterpreter, _ id: Int, _ x: Double, _ y: Double, after ms: Double = 0) -> [TouchOutput] {
        time += ms
        return record(touch.touchUp(id: id, at: ViewPoint(x: x, y: y), time: time) + touch.frame(at: time))
    }

    @discardableResult
    private func wait(_ touch: TouchInterpreter, _ ms: Double) -> [TouchOutput] {
        time += ms
        return record(touch.tick(at: time))
    }

    private func record(_ got: [TouchOutput]) -> [TouchOutput] {
        outputs += got
        return got
    }

    private func tap(_ touch: TouchInterpreter, _ x: Double, _ y: Double, after ms: Double = 500) -> [RemoteInput] {
        down(touch, 1, x, y, after: ms).inputs + up(touch, 1, x, y, after: 60).inputs
    }

    private func moves(_ inputs: [RemoteInput]) -> [(x: Int, y: Int)] {
        inputs.compactMap { if case .move(let x, let y) = $0 { return (x, y) } else { return nil } }
    }

    private func wheels(_ inputs: [RemoteInput]) -> [Int] {
        inputs.compactMap { if case .wheel(let dy, _) = $0 { return dy } else { return nil } }
    }

    private func near(_ a: (x: Int, y: Int)?, _ b: (x: Int, y: Int), _ tolerance: Int) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }

    private func click(_ button: MouseButton) -> [RemoteInput] { [.button(button, down: true), .button(button, down: false)] }

    // ---- the settings --------------------------------------------------------------------------------------------------

    func testPhonesStartWithTheTouchpadAndTabletsWithDirectTouch() {
        XCTAssertEqual(PointerMode.defaultMode(screenWidth: 390, screenHeight: 844), .touchpad)
        XCTAssertEqual(PointerMode.defaultMode(screenWidth: 844, screenHeight: 390), .touchpad)
        XCTAssertEqual(PointerMode.defaultMode(screenWidth: 1024, screenHeight: 1366), .direct)
        XCTAssertEqual(PointerMode.defaultMode(screenWidth: 744, screenHeight: 1133), .direct)
    }

    func testHoldingTakesBetween300And1500Milliseconds() {
        XCTAssertEqual(TouchSettings(mode: .direct).holdMs, 550)
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: 100).holdMs, 300)
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: 5000).holdMs, 1500)
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: .nan).holdMs, 550)
        // parseInt(…) || 550: 0 is the default, a negative number the least, a fraction whole milliseconds.
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: 0).holdMs, 550)
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: -5).holdMs, 300)
        XCTAssertEqual(TouchSettings(mode: .direct, holdMs: 850.9).holdMs, 850)
    }

    // ---- touch-pointer.js: direct touch ----------------------------------------------------------------------------------

    func testATapGoesWhereTheFingerIs() {
        let touch = make(.direct)
        let under = touch.transform.viewToRemote(ViewPoint(x: 200, y: 480))
        XCTAssertEqual(tap(touch, 200, 480), [.move(x: under.x, y: under.y)] + click(.left))
    }

    func testAPinchZoomsInAndATapOnTheZoomedPictureGoesWhereTheFingerIs() {
        let touch = make(.direct)
        // Pinch out around the middle of the screen.
        down(touch, 1, 150, 420)
        down(touch, 2, 240, 420, after: 60)
        for i in 1...12 {
            move(touch, 1, 150 - Double(i) * 8, 420, after: 15)
            move(touch, 2, 240 + Double(i) * 8, 420, after: 15)
        }
        up(touch, 1, 54, 420, after: 30)
        up(touch, 2, 336, 420)
        XCTAssertGreaterThan(touch.transform.zoom, 1.5, "the pinch zoomed the picture in")
        XCTAssertEqual(touch.transform.zoom, (336.0 - 54) / 90, accuracy: 1e-9)
        XCTAssertEqual(outputs.inputs, [], "a pinch sends nothing to the machine")
        XCTAssertTrue(outputs.contains { if case .transform = $0 { return true } else { return false } })

        // A tap on the zoomed picture goes where the finger is, not where it would be un-zoomed.
        let view = touch.transform
        for (x, y) in [(200.0, 300.0), (60.0, 700.0)] {
            let got = moves(tap(touch, x, y))
            XCTAssertEqual(got.count, 1)
            let shown = view.remoteToView(x: got[0].x, y: got[0].y)
            XCTAssertEqual(shown.x, x, accuracy: view.scale)
            XCTAssertEqual(shown.y, y, accuracy: view.scale)
            let unzoomed = ViewTransform(width: 390, height: 844, remote: PixelSize(width: 1280, height: 720)).viewToRemote(ViewPoint(x: x, y: y))
            XCTAssertFalse(near(got[0], unzoomed, 3))
        }
    }

    // ---- touch-pointer.js: the touchpad -------------------------------------------------------------------------------

    func testTheTouchpadStartsFromTheMiddleWhenNothingMovedThePointerYet() {
        let touch = make(.touchpad)
        XCTAssertEqual(tap(touch, 50, 50), [.move(x: 640, y: 360)] + click(.left))
    }

    func testASwipeAfterATapInDirectModeMovesThePointerOnFromWhereItWas() {
        let touch = make(.direct)
        let tapped = moves(tap(touch, 195, 480)).first!
        touch.settings.mode = .touchpad
        outputs = []
        down(touch, 1, 150, 480, after: 500)
        for i in 1...6 { move(touch, 1, 150 + Double(i) * 6, 480, after: 40) }
        up(touch, 1, 186, 480, after: 40)
        let swipe = moves(outputs.inputs)
        XCTAssertGreaterThanOrEqual(swipe.count, 2, "a swipe after a tap in direct mode moves the pointer")
        XCTAssertTrue(near(swipe.first, tapped, 80), "it starts from where the pointer was - not from the top left corner")
        XCTAssertGreaterThan(swipe.last!.x, swipe.first!.x)
        XCTAssertTrue(swipe.allSatisfy { abs($0.y - swipe[0].y) <= 3 }, "and goes right with the finger")
        XCTAssertFalse(outputs.inputs.contains { if case .button = $0 { return true } else { return false } }, "no click")

        // Two fingers scrolling: the wheel turns where the pointer is, and the pointer stays there.
        let before = swipe.last!
        outputs = []
        down(touch, 1, 150, 400, after: 500)
        down(touch, 2, 240, 400)
        for i in 1...10 {
            move(touch, 1, 150, 400 + Double(i) * 14, after: 20)
            move(touch, 2, 240, 400 + Double(i) * 14, after: 20)
        }
        up(touch, 1, 150, 540)
        up(touch, 2, 240, 540)
        let ticks = wheels(outputs.inputs)
        XCTAssertFalse(ticks.isEmpty, "two fingers dragging turn the wheel")
        XCTAssertTrue(ticks.allSatisfy { $0 > 0 }, "natural scrolling: fingers down = the wheel up")
        XCTAssertEqual(ticks.reduce(0, +), 140 * 4)
        XCTAssertEqual(moves(outputs.inputs).count, 0, "at the pointer, not somewhere the fingers happen to be")
        XCTAssertTrue(outputs.inputs.allSatisfy { if case .wheel = $0 { return true } else { return false } })
        XCTAssertFalse(outputs.contains { if case .cursor = $0 { return true } else { return false } }, "the cursor did not move")
        let cursorAfter = touch.pointerReported(x: before.x, y: before.y)
        XCTAssertEqual(cursorAfter, [], "and the pointer is still there afterwards")
    }

    func testTheTouchpadMovesTheCursorOnceAFrameAndFasterTheQuickerTheFingerIs() {
        // The desktop shown at half its size: a point of the finger is two pixels; a quick finger counts up to three times.
        let touch = make(.touchpad, width: 640, height: 400, remote: PixelSize(width: 1280, height: 800))
        down(touch, 1, 100, 100)
        // Not past the threshold of 6 points: nothing moves.
        XCTAssertEqual(move(touch, 1, 104, 100, after: 16).inputs, [])
        // Past it: 6 points × 2 × (1 + 6/15) = 16.8 → 17 (the 4 before went into nothing but the threshold).
        let first = touch.touchMoved(id: 1, to: ViewPoint(x: 110, y: 100), time: time + 16)
        XCTAssertEqual(first.inputs, [], "the move waits for the frame")
        let second = touch.touchMoved(id: 1, to: ViewPoint(x: 113, y: 100), time: time + 20)
        XCTAssertEqual(second.inputs, [])
        // 3 points × 2 × 1.2 = 7.2 → 7: one move for both, in the frame.
        XCTAssertEqual(touch.frame(at: time + 24).inputs, [.move(x: 640 + 17 + 7, y: 400)])
        XCTAssertEqual(touch.frame(at: time + 40).inputs, [], "nothing more to send")
        // A quick finger: 45 points × 2 × 3 = 270.
        _ = touch.touchMoved(id: 1, to: ViewPoint(x: 158, y: 100), time: time + 50)
        XCTAssertEqual(touch.frame(at: time + 56).inputs, [.move(x: 664 + 270, y: 400)])
        // Kept on the desktop.
        _ = touch.touchMoved(id: 1, to: ViewPoint(x: 400, y: 100), time: time + 70)
        XCTAssertEqual(touch.frame(at: time + 72).inputs, [.move(x: 1279, y: 400)])
    }

    // ---- holding: the right button ---------------------------------------------------------------------------------------

    func testHoldingStillClicksTheRightButtonWhereTheFingerIsWithTheRingFirst() {
        let touch = make(.direct)
        XCTAssertEqual(down(touch, 1, 100, 300), [])
        XCTAssertEqual(touch.nextDeadline, time + 275)
        XCTAssertEqual(wait(touch, 274), [])
        XCTAssertEqual(wait(touch, 1), [.holdRing(.show(at: ViewPoint(x: 100, y: 300), fillMs: 275))])
        let fired = wait(touch, 275)
        let under = touch.transform.viewToRemote(ViewPoint(x: 100, y: 300))
        XCTAssertEqual(fired.first, .holdRing(.done))
        XCTAssertEqual(fired.inputs, [.move(x: under.x, y: under.y)] + click(.right))
        // Lifting then clicks nothing more, and the full ring goes by itself.
        XCTAssertEqual(up(touch, 1, 100, 300, after: 100).inputs, [])
        XCTAssertFalse(outputs.contains(.holdRing(.hide)))
    }

    func testOnTheTouchpadHoldingClicksTheRightButtonAtTheCursor() {
        let touch = make(.touchpad)
        down(touch, 1, 30, 30)
        let ring = wait(touch, 275)
        XCTAssertEqual(ring, [.holdRing(.show(at: touch.transform.remoteToView(x: 640, y: 360), fillMs: 275))], "the ring stands where it clicks")
        XCTAssertEqual(wait(touch, 275).inputs, [.move(x: 640, y: 360)] + click(.right))
    }

    func testTheTimeToHoldIsTheSettingsAndTheRingWaitsHalfOfIt() {
        let touch = make(.direct, holdMs: 850)
        down(touch, 1, 100, 300)
        XCTAssertEqual(wait(touch, 425), [.holdRing(.show(at: ViewPoint(x: 100, y: 300), fillMs: 425))])
        XCTAssertEqual(wait(touch, 300).inputs, [], "550 ms is not enough with 850")
        XCTAssertEqual(wait(touch, 125).inputs.count, 3)
        // The shortest: the ring after 200 ms (never sooner), full after 300.
        let quick = make(.direct, holdMs: 300)
        down(quick, 1, 100, 300)
        XCTAssertEqual(wait(quick, 200), [.holdRing(.show(at: ViewPoint(x: 100, y: 300), fillMs: 100))])
    }

    func testAFingerThatMovesDragsWithTheLeftButtonAndMakesNoRightClick() {
        let touch = make(.direct)
        down(touch, 1, 100, 300)
        XCTAssertEqual(move(touch, 1, 105, 300, after: 50).inputs, [], "within 8 points nothing happens")
        let start = touch.transform.viewToRemote(ViewPoint(x: 100, y: 300))
        let dragged = move(touch, 1, 112, 300, after: 50).inputs
        XCTAssertEqual(Array(dragged.prefix(2)), [.move(x: start.x, y: start.y), .button(.left, down: true)], "the drag starts where the finger touched")
        let next = touch.transform.viewToRemote(ViewPoint(x: 112, y: 300))
        XCTAssertEqual(Array(dragged.dropFirst(2)), [.move(x: next.x, y: next.y)])
        XCTAssertEqual(wait(touch, 1000).inputs, [], "no right click after moving")
        let end = touch.transform.viewToRemote(ViewPoint(x: 150, y: 320))
        XCTAssertEqual(up(touch, 1, 150, 320, after: 10).inputs, [.move(x: end.x, y: end.y), .button(.left, down: false)])
    }

    func testWithTwoFingersForTheRightClickHoldingIsAClickAtLifting() {
        let touch = make(.direct, rightClick: .two)
        down(touch, 1, 100, 300)
        XCTAssertEqual(wait(touch, 2000), [], "no ring, no right click")
        XCTAssertEqual(Array(up(touch, 1, 100, 300).inputs.suffix(2)), click(.left))
    }

    // ---- tap, then touch again: the left button held -----------------------------------------------------------------

    func testTouchingAgainRightAfterATapDragsWithTheLeftButton() {
        let touch = make(.direct)
        _ = tap(touch, 100, 300)
        outputs = []
        XCTAssertEqual(down(touch, 1, 110, 305, after: 150), [], "the button goes down a moment later")
        XCTAssertEqual(wait(touch, 99), [])
        let pressed = touch.transform.viewToRemote(ViewPoint(x: 110, y: 305))
        XCTAssertEqual(wait(touch, 1).inputs, [.move(x: pressed.x, y: pressed.y), .button(.left, down: true)])
        XCTAssertEqual(wait(touch, 2000).inputs, [], "no right click while dragging, and no ring")
        XCTAssertFalse(outputs.contains { if case .holdRing = $0 { return true } else { return false } })
        let moved = move(touch, 1, 200, 400, after: 10).inputs
        XCTAssertEqual(moves(moved).count, 1)
        XCTAssertEqual(up(touch, 1, 200, 400, after: 10).inputs.last, .button(.left, down: false))
    }

    func testTheSecondTapOfADoubleTapIsADoubleClick() {
        let touch = make(.direct)
        let first = tap(touch, 100, 300)
        let second = tap(touch, 102, 301, after: 120)
        XCTAssertEqual(Array(first.suffix(2)), click(.left))
        // The second touch presses on lifting (before its 100 ms were up).
        XCTAssertEqual(second.filter { if case .button = $0 { return true } else { return false } }, click(.left))
    }

    func testTooLateOrTooFarIsANewTap() {
        let touch = make(.direct)
        _ = tap(touch, 100, 300)
        // 300 ms after the tap: a new tap (with the ring of a hold).
        XCTAssertEqual(down(touch, 1, 100, 300, after: 300), [])
        XCTAssertEqual(touch.nextDeadline, time + 275)
        _ = up(touch, 1, 100, 300, after: 50)
        // Soon, but 100 points away: no drag - and right after a tap no right click either.
        _ = tap(touch, 100, 300)
        outputs = []
        down(touch, 1, 200, 300, after: 100)
        XCTAssertNil(touch.nextDeadline, "no hold, no press waiting")
        XCTAssertEqual(wait(touch, 1000).inputs, [])
        XCTAssertEqual(Array(up(touch, 1, 200, 300).inputs.suffix(2)), click(.left))
    }

    func testOnTheTouchpadTouchingAgainAnywhereDragsFromTheCursor() {
        let touch = make(.touchpad)
        _ = tap(touch, 50, 50)
        down(touch, 1, 300, 700, after: 200)
        let dragged = move(touch, 1, 320, 700, after: 30).inputs
        XCTAssertEqual(Array(dragged.prefix(2)), [.move(x: 640, y: 360), .button(.left, down: true)], "moving presses at once")
        XCTAssertGreaterThan(moves(dragged).last!.x, 640)
        XCTAssertEqual(up(touch, 1, 320, 700, after: 30).inputs.last, .button(.left, down: false))
    }

    func testASecondFingerInTheMomentBeforeThePressMakesNoStrayLeftClick() {
        let touch = make(.touchpad)
        _ = tap(touch, 50, 50)
        outputs = []
        down(touch, 1, 100, 400, after: 100)
        down(touch, 2, 180, 400, after: 40)
        up(touch, 1, 100, 400, after: 60)
        up(touch, 2, 180, 400, after: 10)
        XCTAssertEqual(outputs.inputs, [.move(x: 640, y: 360)] + click(.right), "a two-finger tap: the right button, nothing of the left")
    }

    // ---- two and three fingers ---------------------------------------------------------------------------------------

    func testTwoFingersTappedClickTheRightButton() {
        let pad = make(.touchpad)
        down(pad, 1, 100, 400)
        down(pad, 2, 180, 400, after: 30)
        up(pad, 1, 100, 400, after: 100)
        up(pad, 2, 180, 400, after: 10)
        XCTAssertEqual(outputs.inputs, [.move(x: 640, y: 360)] + click(.right), "at the cursor on the touchpad")

        let direct = make(.direct)
        down(direct, 1, 100, 400)
        down(direct, 2, 180, 400, after: 30)
        up(direct, 1, 100, 400, after: 100)
        up(direct, 2, 180, 400, after: 10)
        let center = direct.transform.viewToRemote(ViewPoint(x: 140, y: 400))
        XCTAssertEqual(outputs.inputs, [.move(x: center.x, y: center.y)] + click(.right), "between the fingers when touching directly")

        // Too slow, moved, or only holding makes the right click: nothing.
        let slow = make(.direct)
        down(slow, 1, 100, 400)
        down(slow, 2, 180, 400)
        up(slow, 1, 100, 400, after: 400)
        up(slow, 2, 180, 400)
        XCTAssertEqual(outputs.inputs, [])
        let longOnly = make(.direct, rightClick: .long)
        down(longOnly, 1, 100, 400)
        down(longOnly, 2, 180, 400)
        up(longOnly, 1, 100, 400, after: 100)
        up(longOnly, 2, 180, 400)
        XCTAssertEqual(outputs.inputs, [])
    }

    func testThreeFingersTappedShowTheControls() {
        let touch = make(.direct)
        down(touch, 1, 100, 400)
        down(touch, 2, 180, 400, after: 20)
        down(touch, 3, 260, 400, after: 20)
        up(touch, 1, 100, 400, after: 200)
        up(touch, 2, 180, 400)
        XCTAssertFalse(outputs.contains(.toggleControls), "not before the last finger lifts")
        up(touch, 3, 260, 400)
        XCTAssertEqual(outputs.filter { $0 == .toggleControls }.count, 1)
        XCTAssertEqual(outputs.inputs, [])

        let moved = make(.direct)
        down(moved, 1, 100, 400)
        down(moved, 2, 180, 400)
        down(moved, 3, 260, 400)
        move(moved, 3, 260, 420, after: 50)
        up(moved, 1, 100, 400, after: 50)
        up(moved, 2, 180, 400)
        up(moved, 3, 260, 420)
        XCTAssertFalse(outputs.contains(.toggleControls), "a finger moved more than 14 points")

        let slow = make(.direct)
        down(slow, 1, 100, 400)
        down(slow, 2, 180, 400)
        down(slow, 3, 260, 400)
        up(slow, 1, 100, 400, after: 600)
        up(slow, 2, 180, 400)
        up(slow, 3, 260, 400)
        XCTAssertFalse(outputs.contains(.toggleControls), "600 ms or more")
    }

    // ---- pan-and-zoom.js ------------------------------------------------------------------------------------------------

    func testTwoFingersPanAZoomedPictureZoomAroundThemselvesAndScrollWhenItFits() {
        // An iPad-sized view, the desktop zoomed in: bigger than the display.
        let touch = make(.direct, width: 768, height: 800, remote: PixelSize(width: 1280, height: 1280))
        touch.transform.set(zoom: 2, panX: -300, panY: -300)
        XCTAssertTrue(touch.transform.overflows, "the remote screen is bigger than the display")

        // Two fingers dragging pan the view.
        twoFingers(touch, from: [(400, 600), (480, 600)], to: [(280, 500), (360, 500)], steps: 10)
        XCTAssertEqual(touch.transform.panX, -420, accuracy: 0.5, "dragging two fingers left moves the view right by as much")
        XCTAssertEqual(touch.transform.panY, -400, accuracy: 0.5, "and up moves it down by as much")
        XCTAssertEqual(touch.transform.zoom, 2, accuracy: 1e-9)
        XCTAssertEqual(outputs.inputs, [])

        // Pinching zooms around the fingers: what is under them stays under them.
        let before = touch.transform
        let wasUnder = content(before, 390, 600)
        twoFingers(touch, from: [(350, 600), (430, 600)], to: [(310, 600), (470, 600)], steps: 12)
        XCTAssertGreaterThan(touch.transform.zoom, before.zoom * 1.6, "pinching apart zoomed in")
        let nowUnder = content(touch.transform, 390, 600)
        XCTAssertEqual(nowUnder.x, wasUnder.x, accuracy: 0.5)
        XCTAssertEqual(nowUnder.y, wasUnder.y, accuracy: 0.5)

        // Pinching together far enough that the whole screen fits: nothing left to pan.
        twoFingers(touch, from: [(200, 600), (560, 600)], to: [(385, 600), (395, 600)], steps: 14)
        twoFingers(touch, from: [(200, 600), (560, 600)], to: [(385, 600), (395, 600)], steps: 14)
        XCTAssertEqual(touch.transform.zoom, 1, "zoomed out until the whole screen fits")
        XCTAssertFalse(touch.transform.overflows)
        XCTAssertEqual(outputs.inputs, [])

        // ... and then the same drag turns the wheel of the remote, where the fingers are.
        let picture = touch.transform.picture
        let fx = (picture.x + picture.width / 2).rounded(), fy = (picture.y + picture.height / 2).rounded()
        twoFingers(touch, from: [(fx - 40, fy - 20), (fx + 40, fy - 20)], to: [(fx - 40, fy + 80), (fx + 40, fy + 80)], steps: 10)
        let inputs = outputs.inputs
        XCTAssertFalse(wheels(inputs).isEmpty, "with nothing to pan, two fingers dragging turn the wheel")
        let want = touch.transform.viewToRemote(ViewPoint(x: fx, y: fy - 20))
        let wantEnd = touch.transform.viewToRemote(ViewPoint(x: fx, y: fy + 80))
        // Each turn comes right after the move to the fingers' centre.
        for (index, input) in inputs.enumerated() {
            guard case .wheel = input else { continue }
            guard index > 0, case .move(let x, let y) = inputs[index - 1] else { XCTFail("a wheel without a move before it"); continue }
            XCTAssertTrue(abs(x - want.x) <= 30 && y >= want.y - 30 && y <= wantEnd.y + 30, "over the picture, on the way the fingers went: \(x),\(y)")
        }
    }

    func testWithTheKeyboardUpTwoFingersMoveTheViewFirst() {
        // The desktop fills the phone; the keyboard covers its lower part.
        let touch = make(.direct, width: 390, height: 844, remote: PixelSize(width: 390, height: 844))
        touch.transform.setVisible(ViewRect(width: 390, height: 500))
        twoFingers(touch, from: [(150, 400), (240, 400)], to: [(150, 300), (240, 300)], steps: 10)
        XCTAssertEqual(touch.transform.panY, -100, accuracy: 0.5, "the view moved up with the fingers, as far as they went")
        XCTAssertEqual(outputs.inputs, [], "nothing scrolled while the view could move")
    }

    // ---- the pointer reported by the engine ---------------------------------------------------------------------------

    func testThePointerThatTheServerMovesIsFollowedUnlessItIsWhereThisSidePutIt() {
        let touch = make(.touchpad)
        _ = tap(touch, 50, 50)
        XCTAssertEqual(touch.serverMovedPointer(x: 641, y: 359), [], "where this side put it")
        XCTAssertEqual(touch.serverMovedPointer(x: 100, y: 100), [.cursor(x: 100, y: 100)])
        XCTAssertEqual(touch.pointerReported(x: 900, y: 500), [.cursor(x: 900, y: 500)])
        XCTAssertEqual(tap(touch, 50, 50).first, .move(x: 900, y: 500), "the touchpad goes on from where the engine says the pointer is")
    }

    func testAfterASmallerResolutionTheTouchpadsCursorStaysOnTheDesktop() {
        let touch = make(.touchpad)
        _ = touch.pointerReported(x: 1200, y: 700)
        touch.transform.setRemote(PixelSize(width: 800, height: 600))
        XCTAssertEqual(tap(touch, 50, 50), [.move(x: 799, y: 599)] + click(.left))
    }

    func testTheFastestResponseSendsAMoveAtOnce() {
        let touch = make(.direct, fast: true)
        down(touch, 1, 100, 300)
        let dragged = touch.touchMoved(id: 1, to: ViewPoint(x: 120, y: 300), time: time + 10)
        let start = touch.transform.viewToRemote(ViewPoint(x: 100, y: 300))
        XCTAssertEqual(Array(dragged.inputs.prefix(2)), [.move(x: start.x, y: start.y), .button(.left, down: true)], "the start without waiting for a frame")
        XCTAssertEqual(moves(dragged.inputs).count, 1, "the finger's own move: not in the same 4 ms")
        let soon = touch.touchMoved(id: 1, to: ViewPoint(x: 130, y: 300), time: time + 12)
        XCTAssertEqual(moves(soon.inputs).count, 0, "at least 4 ms apart")
        let later = touch.touchMoved(id: 1, to: ViewPoint(x: 140, y: 300), time: time + 16)
        let at = touch.transform.viewToRemote(ViewPoint(x: 140, y: 300))
        XCTAssertEqual(later.inputs, [.move(x: at.x, y: at.y)], "then at once, the newest")
        XCTAssertEqual(touch.frame(at: time + 17).inputs, [])
    }

    func testReleasingLetsGoOfTheButtonHeld() {
        let touch = make(.direct)
        down(touch, 1, 100, 300)
        move(touch, 1, 140, 300, after: 20)
        XCTAssertEqual(touch.releaseAll().inputs, [.releaseAll])
        XCTAssertEqual(touch.releaseAll().inputs, [])
        XCTAssertEqual(touch.touchCount, 0)
    }

    // ---- helpers -------------------------------------------------------------------------------------------------------

    private func twoFingers(_ touch: TouchInterpreter, from: [(Double, Double)], to: [(Double, Double)], steps: Int) {
        time += 400
        outputs = []
        down(touch, 1, from[0].0, from[0].1)
        down(touch, 2, from[1].0, from[1].1)
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            for k in 0..<2 {
                move(touch, k + 1, from[k].0 + (to[k].0 - from[k].0) * f, from[k].1 + (to[k].1 - from[k].1) * f, after: 15)
            }
        }
        up(touch, 1, to[0].0, to[0].1, after: 30)
        up(touch, 2, to[1].0, to[1].1)
    }

    private func content(_ view: ViewTransform, _ x: Double, _ y: Double) -> (x: Double, y: Double) {
        ((x - view.picture.x) / view.scale, (y - view.picture.y) / view.scale)
    }
}

import Foundation

// ---- touch: one finger is the mouse, two fingers zoom, move the picture or scroll ------------------------------------
// Matgate Agent/AgentScreenPage.cs (the touch handler of the screen page: pointerdown/pointermove/endTouch of touch pointers, the hold
// ring, the touchpad's cursor, queueMove/flushMove/button/tap) in Swift, without UIKit and without timers of its own: the view hands in
// the touches with their ids, positions (view points) and times (milliseconds of a monotonic clock), calls `tick(at:)` when
// `nextDeadline` has passed and `frame(at:)` once per display frame; it gets back the input for the engine and what the view does
// (zoom/pan, the cursor, the hold ring, the controls).

/// The pointer mode: "touchpad" = the screen is one large trackpad (a finger moves the cursor from where it is, a tap clicks there),
/// "direct" = a tap clicks where the finger is. Phones start with the touchpad, tablets with direct touch.
public enum PointerMode: String, Sendable, Codable, CaseIterable {
    case touchpad, direct

    /// Phones (the shorter side of the screen under 640 points) start with the touchpad, tablets with direct touch.
    public static func defaultMode(screenWidth: Double, screenHeight: Double) -> PointerMode {
        min(screenWidth, screenHeight) < 640 ? .touchpad : .direct
    }
}

/// How a finger makes a right click: holding it still, tapping with two fingers, or either.
public enum RightClickStyle: String, Sendable, Codable, CaseIterable {
    case both, two, long
}

public struct TouchSettings: Sendable, Equatable {
    public var mode: PointerMode
    public var rightClick: RightClickStyle
    /// How long holding takes (400, 550 or 850 in the settings; clamped to 300–1500).
    public var holdMs: Double
    /// The quality "fast": a move goes out at once instead of once a frame (at least 4 ms apart).
    public var fastResponse: Bool

    public static let defaultHoldMs = 550.0

    public init(mode: PointerMode, rightClick: RightClickStyle = .both, holdMs: Double = TouchSettings.defaultHoldMs, fastResponse: Bool = false) {
        self.mode = mode
        self.rightClick = rightClick
        // As the page reads it: Math.min(1500, Math.max(300, parseInt(holdMs, 10) || 550)) – whole milliseconds, nothing (0, NaN) is the
        // default, anything else is clamped.
        let whole = holdMs.isFinite ? holdMs.rounded(.towardZero) : 0
        self.holdMs = min(1500, max(300, whole != 0 ? whole : TouchSettings.defaultHoldMs))
        self.fastResponse = fastResponse
    }
}

/// The ring that fills while a finger is held.
public enum HoldRingCommand: Sendable, Equatable {
    /// Show it empty at this point and fill it within `fillMs` – it is full exactly when the right click happens.
    case show(at: ViewPoint, fillMs: Double)
    case hide
    /// The right click happened: show it full (and a light haptic); it goes by itself 300 ms later.
    case done
}

public enum TouchOutput: Sendable, Equatable {
    /// Input for the engine.
    case input(RemoteInput)
    /// Zoom or pan changed: show the picture so.
    case transform(ViewTransform)
    /// Where the pointer is now (desktop pixels): the touchpad's cursor is drawn there.
    case cursor(x: Int, y: Int)
    case holdRing(HoldRingCommand)
    /// Three fingers tapped: the toolbar and the key bar.
    case toggleControls
}

public final class TouchInterpreter {
    // Tap, then touch again within this time and this near: the left button goes down and stays down while the finger does - to select
    // text or move something, as on a laptop's trackpad. Also after a double tap (tap, tap, hold). Holding still then is not a right
    // click - and right after a tap a finger never makes one: the ring does not even show. On the touchpad it does not matter where the
    // finger touches again (as on a laptop's); touching the picture directly, a touch somewhere else is a new tap.
    // Short, as on a laptop's trackpad: with longer, tapping and then moving the cursor straight away (the most common thing on the pad)
    // held the left button and dragged instead.
    public static let dragWindowMs = 300.0
    /// Touching the picture directly: how near the last tap a touch must be to drag.
    public static let dragWindowDistance = 80.0
    /// Touching again presses the left button a moment later (or as soon as the finger moves or lifts).
    public static let pressDelayMs = 100.0
    public static let padMoveThreshold = 6.0
    public static let directMoveThreshold = 8.0
    /// Two fingers moved: the distance changed by more than this, or their centre moved by more than `twoFingerCenterMove`.
    public static let twoFingerDistanceMove = 12.0
    public static let twoFingerCenterMove = 8.0
    /// Two fingers pinch when their distance changed by more than this (or the picture is zoomed already).
    public static let pinchDistance = 30.0
    /// Two fingers scroll: wheel units per point the centre moved.
    public static let scrollFactor = 4.0
    public static let twoFingerTapMs = 400.0
    public static let threeFingerTapMs = 600.0
    public static let threeFingerMove = 14.0
    /// How long the full ring stays after the right click.
    public static let ringDoneMs = 300.0

    public var settings: TouchSettings
    /// What is shown; the view sets its size, the keyboard's part and the desktop's size here (`transform.setBounds`, …).
    public var transform: ViewTransform

    private struct Touch {
        var id: Int
        var x: Double, y: Double
        var startX: Double, startY: Double
    }

    private struct Gesture {
        enum Kind { case pad, one, two, three, done }
        var kind: Kind
        var moved = false
        var dragging = false
        var start: Double
        // pad: where the finger was last.
        var x = 0.0, y = 0.0
        // two: the fingers' distance and centre at the start, the picture then.
        var distance = 0.0
        var center = ViewPoint.zero
        var startTransform: ViewTransform?
        var pinched = false
        var lastY: Double?
    }

    private enum Press: Equatable {
        case atCursor
        case at(ViewPoint)
    }

    private enum LongPress {
        case pad
        case one(ViewPoint)
    }

    private enum Ring: Equatable {
        case idle
        case pending(at: Double, point: ViewPoint)
        case shown
        case done(until: Double)
    }

    private var touches: [Touch] = []
    private var gesture: Gesture?
    private var lastTap: (time: Double, point: ViewPoint)?
    private var longPress: (at: Double, kind: LongPress)?
    private var pendingPress: (at: Double, press: Press)?
    private var ring = Ring.idle
    private var buttonsDown = Set<Int>()
    // Where the machine's pointer is, in its pixels - the touchpad moves it on from there.
    private var cursor: (x: Int, y: Int)?
    private var pointerAt: (x: Int, y: Int, visible: Bool) = (0, 0, false)
    private var lastMove: (x: Int, y: Int)?
    private var moveQueued: (x: Int, y: Int)?
    private var moveFrame = false
    private var moveSentAt = -Double.infinity
    private var cursorQueued = false
    private var lastCursorShown: (x: Int, y: Int)?
    private var out: [TouchOutput] = []

    public init(settings: TouchSettings, transform: ViewTransform) {
        self.settings = settings
        self.transform = transform
    }

    // ---- the settings ------------------------------------------------------------------------------------------------

    private var holdMs: Double { settings.holdMs }
    private var holdRightClicks: Bool { settings.rightClick != .two }
    private var twoFingerRightClicks: Bool { settings.rightClick != .long }
    // How long a finger may rest and still have tapped: until holding would right-click (without that, a little longer than a quick tap).
    private var tapMs: Double { holdRightClicks ? holdMs : 500 }
    // Only once half of the time to hold is gone: a slow tap or a finger resting before a swipe is no right click and shows none coming.
    private var ringDelay: Double { max(200, Double(jsRound(holdMs / 2))) }

    /// How many fingers are down.
    public var touchCount: Int { touches.count }

    /// Whether a frame is wanted for a queued move (`frame(at:)`).
    public var wantsFrame: Bool { moveFrame || cursorQueued }

    /// The next moment `tick(at:)` has something to do (nil: nothing waits).
    public var nextDeadline: Double? {
        var times: [Double] = []
        if let longPress { times.append(longPress.at) }
        if let pendingPress { times.append(pendingPress.at) }
        if case .pending(let at, _) = ring { times.append(at) }
        if case .done(let until) = ring { times.append(until) }
        return times.min()
    }

    // ---- the input -----------------------------------------------------------------------------------------------------

    /// A finger touched.
    public func touchDown(id: Int, at point: ViewPoint, time: Double) -> [TouchOutput] {
        runTimers(until: time)
        if let index = touches.firstIndex(where: { $0.id == id }) {
            touches[index] = Touch(id: id, x: point.x, y: point.y, startX: point.x, startY: point.y)
        } else {
            touches.append(Touch(id: id, x: point.x, y: point.y, startX: point.x, startY: point.y))
        }
        longPress = nil
        if touches.count == 1 && settings.mode == .touchpad {
            var pad = Gesture(kind: .pad, start: time)
            pad.x = point.x
            pad.y = point.y
            // Tap, then touch again: dragging with the left button, as on a laptop's trackpad.
            if tapAgain(point, time) {
                pad.dragging = true
                pressSoon(.atCursor, time)
            }
            gesture = pad
            if holdRightClicks && !pad.dragging {
                showRing(at: cursorOnScreen(), time)
                longPress = (time + holdMs, .pad)
            }
        } else if touches.count == 1 {
            var one = Gesture(kind: .one, start: time)
            if tapAgain(point, time) {
                // Tap, then touch again: the left button down right here, held as long as the finger is.
                one.dragging = true
                pressSoon(.at(point), time)
            } else if holdRightClicks && !recentTap(time) {
                showRing(at: point, time)
                longPress = (time + holdMs, .one(point))
            }
            gesture = one
        } else if touches.count == 2 {
            hideRing()
            if let gesture, gesture.dragging, !dropPress() {
                button(0, down: false, time)
            }
            longPress = nil
            let a = touches[0], b = touches[1]
            var two = Gesture(kind: .two, start: time)
            two.distance = hypot(a.x - b.x, a.y - b.y)
            two.center = ViewPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            two.startTransform = transform
            gesture = two
        } else if touches.count == 3 {
            // Three fingers, tapped: the controls - in full screen the bar is away, and a picture that fills the screen leaves no other
            // place to ask for it.
            longPress = nil
            hideRing()
            gesture = Gesture(kind: .three, start: gesture?.start ?? time)
        }
        return take()
    }

    /// A finger moved.
    public func touchMoved(id: Int, to point: ViewPoint, time: Double) -> [TouchOutput] {
        runTimers(until: time)
        guard let index = touches.firstIndex(where: { $0.id == id }) else { return take() }
        touches[index].x = point.x
        touches[index].y = point.y
        let touch = touches[index]
        guard var current = gesture else { return take() }
        let fromStart = hypot(touch.x - touch.startX, touch.y - touch.startY)
        switch current.kind {
        case .three:
            if fromStart > Self.threeFingerMove { current.moved = true }
            gesture = current
        case .pad:
            let dx = touch.x - current.x
            let dy = touch.y - current.y
            current.x = touch.x
            current.y = touch.y
            if !current.moved && fromStart > Self.padMoveThreshold {
                current.moved = true
                longPress = nil
                hideRing()
            }
            gesture = current
            if current.moved {
                pressNow(time)
                moveCursorBy(dx, dy, time)
            }
        case .one:
            if !current.moved && fromStart > Self.directMoveThreshold {
                current.moved = true
                longPress = nil
                hideRing()
                // Finger down and moving: a drag with the left button, like a mouse (already down after a tap and touching again).
                if !current.dragging {
                    gesture = current
                    queueMove(ViewPoint(x: touch.startX, y: touch.startY), time)
                    flushMove()
                    button(0, down: true, time)
                    current.dragging = true
                }
            }
            gesture = current
            if current.dragging {
                pressNow(time)
                queueMove(point, time)
            }
        case .two where touches.count == 2:
            let a = touches[0], b = touches[1]
            let distance = hypot(a.x - b.x, a.y - b.y)
            let center = ViewPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if !current.moved && (abs(distance - current.distance) > Self.twoFingerDistanceMove
                                  || center.distance(to: current.center) > Self.twoFingerCenterMove) {
                current.moved = true
            }
            let startZoom = current.startTransform?.zoom ?? 1
            let pinching = abs(distance - current.distance) > Self.pinchDistance || startZoom > 1 || current.pinched
            if pinching, let start = current.startTransform, current.distance > 0 {
                current.pinched = true
                gesture = current
                transform.pinch(from: start, startCenter: current.center, center: center, scale: distance / current.distance)
                emitTransform()
            } else if current.moved {
                let moved = center.y - (current.lastY ?? current.center.y)
                let step = moved * Self.scrollFactor
                current.lastY = center.y
                gesture = current
                // The picture is taller than what is seen of it (the keyboard is up): two fingers move the view first, and scroll on the
                // machine once the view is at its end.
                if transform.overflows && abs(moved) >= 1 {
                    let before = transform.panY
                    transform.pan(dx: 0, dy: moved)
                    if abs(transform.panY - before) >= 1 {
                        emitTransform()
                        return take()
                    }
                }
                if abs(step) >= 1 {
                    // On the touchpad the cursor stays where it is and scrolls there.
                    if settings.mode != .touchpad {
                        queueMove(center, time)
                        flushMove()
                    }
                    send(.wheel(dy: jsRound(step), dx: 0))
                }
            } else {
                gesture = current
            }
        case .two, .done:
            break
        }
        return take()
    }

    /// A finger lifted (or the system took it: the same as the browser's pointercancel).
    public func touchUp(id: Int, at point: ViewPoint, time: Double) -> [TouchOutput] {
        runTimers(until: time)
        guard let index = touches.firstIndex(where: { $0.id == id }) else { return take() }
        touches.remove(at: index)
        longPress = nil
        if case .done = ring {} else { hideRing() }
        guard let current = gesture else { return take() }
        switch current.kind {
        case .pad:
            if current.dragging {
                pressNow(time)
                button(0, down: false, time)
                // Down and up again without moving: the second tap of a double tap - a third touch then drags.
                lastTap = wasTap(current, time) ? (time, point) : nil
            } else if wasTap(current, time) {
                clickAtCursor(0, time)
                lastTap = (time, point)
            }
            gesture = nil
        case .done:
            gesture = nil
        case .three:
            if touches.isEmpty {
                if !current.moved && time - current.start < Self.threeFingerTapMs {
                    out.append(.toggleControls)
                }
                gesture = nil
            }
        case .one:
            if current.dragging {
                pressNow(time)
                queueMove(point, time)
                button(0, down: false, time)
                lastTap = wasTap(current, time) ? (time, point) : nil
            } else if !current.moved {
                tap(point, 0, time)
                lastTap = (time, point)
            }
            gesture = nil
        case .two:
            if touches.isEmpty {
                // Two fingers, tapped: the right mouse button (unless only holding is to do that).
                if twoFingerRightClicks && !current.moved && time - current.start < Self.twoFingerTapMs {
                    if settings.mode == .touchpad {
                        clickAtCursor(2, time)
                    } else {
                        tap(current.center, 2, time)
                    }
                }
                gesture = nil
            }
        }
        return take()
    }

    public func touchCancelled(id: Int, at point: ViewPoint, time: Double) -> [TouchOutput] {
        touchUp(id: id, at: point, time: time)
    }

    /// The timers due by `time` (the hold, the delayed press, the ring).
    public func tick(at time: Double) -> [TouchOutput] {
        runTimers(until: time)
        return take()
    }

    /// One display frame: the queued move goes out (one move a frame is enough for the eye).
    public func frame(at time: Double) -> [TouchOutput] {
        runTimers(until: time)
        if moveFrame {
            moveFrame = false
            sendMove(time)
        }
        if cursorQueued {
            cursorQueued = false
            if let cursor {
                sendMoveData(cursor)
                showCursor()
            }
        }
        return take()
    }

    /// The engine reports where the pointer is (a local engine: where it was sent; Matgate's `screen.pointer`). The touchpad goes on
    /// from there unless a finger moves it right now.
    public func pointerReported(x: Int, y: Int, visible: Bool = true) -> [TouchOutput] {
        pointerAt = (x, y, visible)
        if gesture?.kind != .pad {
            cursor = (x, y)
        }
        emitCursor(x, y)
        return take()
    }

    /// The remote desktop moved its pointer by itself (BackendEvent.pointerMoved) – unless it is just where this side put it.
    public func serverMovedPointer(x: Int, y: Int) -> [TouchOutput] {
        if let lastMove, abs(lastMove.x - x) <= 2, abs(lastMove.y - y) <= 2 {
            return take()
        }
        pointerAt = (x, y, pointerAt.visible)
        emitCursor(x, y)
        return take()
    }

    /// Lets go of every button held (the app went to the background, the mode changed); `.releaseAll` when one was down.
    public func releaseAll() -> [TouchOutput] {
        if !buttonsDown.isEmpty { send(.releaseAll) }
        buttonsDown = []
        touches = []
        gesture = nil
        longPress = nil
        pendingPress = nil
        if case .shown = ring { out.append(.holdRing(.hide)) }
        ring = .idle
        return take()
    }

    // ---- timers ------------------------------------------------------------------------------------------------------

    private func runTimers(until time: Double) {
        while let due = nextDeadline, due <= time {
            if case .pending(let at, let point) = ring, at == due {
                // Restart the animation from empty.
                ring = .shown
                out.append(.holdRing(.show(at: point, fillMs: max(50, holdMs - ringDelay))))
            } else if case .done(let until) = ring, until == due {
                ring = .idle
            } else if let pending = pendingPress, pending.at == due {
                pressNow(due)
            } else if let hold = longPress, hold.at == due {
                longPress = nil
                fireLongPress(hold.kind, due)
            } else {
                break
            }
        }
    }

    private func fireLongPress(_ kind: LongPress, _ time: Double) {
        guard var current = gesture else { return }
        switch kind {
        case .pad:
            if current.kind == .pad && !current.moved && !current.dragging {
                current.kind = .done
                gesture = current
                ringDone(time)
                clickAtCursor(2, time)
            }
        case .one(let point):
            if current.kind == .one && !current.moved {
                current.kind = .done
                gesture = current
                ringDone(time)
                tap(point, 2, time)
            }
        }
    }

    // ---- the hold ring -------------------------------------------------------------------------------------------------

    private func showRing(at point: ViewPoint, _ time: Double) {
        hideRing()
        ring = .pending(at: time + ringDelay, point: point)
    }

    private func hideRing() {
        switch ring {
        case .shown, .done: out.append(.holdRing(.hide))
        case .idle, .pending: break
        }
        ring = .idle
    }

    private func ringDone(_ time: Double) {
        ring = .done(until: time + Self.ringDoneMs)
        out.append(.holdRing(.done))
    }

    // ---- taps ----------------------------------------------------------------------------------------------------------

    private func recentTap(_ time: Double) -> Bool {
        guard let lastTap else { return false }
        return time - lastTap.time < Self.dragWindowMs
    }

    private func tapAgain(_ point: ViewPoint, _ time: Double) -> Bool {
        guard recentTap(time), let lastTap else { return false }
        return settings.mode == .touchpad || point.distance(to: lastTap.point) < Self.dragWindowDistance
    }

    private func wasTap(_ gesture: Gesture, _ time: Double) -> Bool {
        !gesture.moved && time - gesture.start < tapMs
    }

    // Touching again presses the left button a moment later (or as soon as the finger moves or lifts): a second finger in that moment
    // makes it a two-finger gesture without a stray left click.
    private func pressSoon(_ press: Press, _ time: Double) {
        pendingPress = (time + Self.pressDelayMs, press)
    }

    private func pressNow(_ time: Double) {
        guard let pending = pendingPress else { return }
        pendingPress = nil
        switch pending.press {
        case .atCursor:
            buttonAtCursor(0, down: true, time)
        case .at(let point):
            queueMove(point, time)
            flushMove()
            button(0, down: true, time)
        }
    }

    private func dropPress() -> Bool {
        let pending = pendingPress != nil
        pendingPress = nil
        return pending
    }

    // ---- the pointer -------------------------------------------------------------------------------------------------

    private func send(_ input: RemoteInput) {
        out.append(.input(input))
    }

    private func sendMoveData(_ point: (x: Int, y: Int)) {
        lastMove = point
        send(.move(x: point.x, y: point.y))
        // A local engine reports no pointer: it is where it was sent (Matgate's server says so in screen.pointer).
        pointerAt = (point.x, point.y, true)
        if gesture?.kind != .pad {
            cursor = point
        }
        emitCursor(point.x, point.y)
    }

    private func sendMove(_ time: Double) {
        guard let queued = moveQueued else { return }
        sendMoveData(queued)
        moveQueued = nil
        moveSentAt = time
    }

    // One move a frame is enough for the eye. The fastest response sends it at once instead - a few milliseconds apart at the least.
    private func queueMove(_ point: ViewPoint, _ time: Double) {
        let first = moveQueued == nil
        let remote = transform.viewToRemote(point)
        moveQueued = (remote.x, remote.y)
        if settings.fastResponse && time - moveSentAt >= 4 {
            sendMove(time)
        } else if first {
            moveFrame = true
        }
    }

    private func flushMove() {
        if let queued = moveQueued {
            sendMoveData(queued)
            moveQueued = nil
        }
    }

    private func button(_ number: Int, down: Bool, _ time: Double) {
        if down ? buttonsDown.contains(number) : !buttonsDown.contains(number) { return }
        if down { buttonsDown.insert(number) } else { buttonsDown.remove(number) }
        flushMove()
        send(.button(MouseButton(rawValue: number) ?? .left, down: down))
    }

    private func tap(_ point: ViewPoint, _ number: Int, _ time: Double) {
        queueMove(point, time)
        flushMove()
        button(number, down: true, time)
        button(number, down: false, time)
    }

    private func ensureCursor() -> (x: Int, y: Int) {
        let remote = transform.remote
        if let cursor {
            // The browser's move carries the size it was computed for and Matgate's server scales it to the monitor as it is now; the
            // engines here take pixels as they are – a cursor of a larger desktop before (a new resolution) is kept on this one.
            guard remote.width > 0, remote.height > 0, cursor.x >= remote.width || cursor.y >= remote.height else { return cursor }
            let kept = (x: min(cursor.x, remote.width - 1), y: min(cursor.y, remote.height - 1))
            self.cursor = kept
            return kept
        }
        let made = pointerAt.x != 0 || pointerAt.y != 0
            ? (pointerAt.x, pointerAt.y)
            : (jsRound(Double(remote.width) / 2), jsRound(Double(remote.height) / 2))
        cursor = made
        return made
    }

    // Where the touchpad's cursor is on the screen: there the ring stands, because there it clicks.
    private func cursorOnScreen() -> ViewPoint {
        let at = ensureCursor()
        return transform.remote.width > 0 ? transform.remoteToView(x: at.x, y: at.y) : transform.picture.center
    }

    private func showCursor() {
        guard let cursor else { return }
        pointerAt = (cursor.x, cursor.y, true)
        emitCursor(cursor.x, cursor.y)
        keepCursorInView()
    }

    // Then the picture follows the cursor, so it never leaves what is seen.
    private func keepCursorInView() {
        let at = cursor ?? (pointerAt.x != 0 || pointerAt.y != 0 ? (pointerAt.x, pointerAt.y) : nil)
        guard let at else { return }
        if transform.autoPan(keep: at.x, at.y) {
            emitTransform()
        }
    }

    // A finger on the touchpad: the cursor moves by as much, a little faster the quicker the finger is.
    private func moveCursorBy(_ dx: Double, _ dy: Double, _ time: Double) {
        var at = ensureCursor()
        let remote = transform.remote
        let width = transform.picture.width
        let factor = width > 0 ? Double(remote.width) / width : 1
        let speed = 1 + min(2, hypot(dx, dy) / 15)
        at.x = max(0, min(remote.width - 1, jsRound(Double(at.x) + dx * factor * speed)))
        at.y = max(0, min(remote.height - 1, jsRound(Double(at.y) + dy * factor * speed)))
        cursor = at
        cursorQueued = true
    }

    private func buttonAtCursor(_ number: Int, down: Bool, _ time: Double) {
        let at = ensureCursor()
        sendMoveData(at)
        button(number, down: down, time)
    }

    private func clickAtCursor(_ number: Int, _ time: Double) {
        buttonAtCursor(number, down: true, time)
        button(number, down: false, time)
        showCursor()
    }

    // ---- what goes out -----------------------------------------------------------------------------------------------

    private func emitCursor(_ x: Int, _ y: Int) {
        if let last = lastCursorShown, last == (x, y) { return }
        lastCursorShown = (x, y)
        out.append(.cursor(x: x, y: y))
    }

    private func emitTransform() {
        if let index = out.lastIndex(where: { if case .transform = $0 { return true } else { return false } }), index == out.count - 1 {
            out[index] = .transform(transform)
        } else {
            out.append(.transform(transform))
        }
    }

    private func take() -> [TouchOutput] {
        defer { out = [] }
        return out
    }
}

public extension Array where Element == TouchOutput {
    /// Only the input for the engine.
    var inputs: [RemoteInput] {
        compactMap { if case .input(let input) = $0 { return input } else { return nil } }
    }
}

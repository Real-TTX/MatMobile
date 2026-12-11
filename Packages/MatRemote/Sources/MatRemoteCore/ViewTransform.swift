import Foundation

// What is shown: the desktop's picture in a view – Matgate Agent/AgentScreenPage.cs (layout, toRemote, the pinch of the touch handler,
// viewOverflows, keepCursorInView) in Swift, without UIKit. Everything is in view points; the picture is fitted into the view (aspect fit,
// centred), zoomed 1–5 and moved by a pan that keeps it inside what is seen.

/// A point in view points.
public struct ViewPoint: Sendable, Hashable, CustomStringConvertible {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public static let zero = ViewPoint(x: 0, y: 0)
    public func distance(to other: ViewPoint) -> Double { hypot(x - other.x, y - other.y) }
    public var description: String { "\(x),\(y)" }
}

/// A rectangle in view points.
public struct ViewRect: Sendable, Hashable, CustomStringConvertible {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public init(width: Double, height: Double) { self.init(x: 0, y: 0, width: width, height: height) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: ViewPoint { ViewPoint(x: x + width / 2, y: y + height / 2) }
    public var description: String { "\(x),\(y) \(width)x\(height)" }
}

/// JavaScript's Math.round: halves go up (towards +∞), as the browser rounds – Swift's `rounded()` takes them away from zero. Exact
/// (floor, then up when the fraction is a half or more: `floor(x + 0.5)` is wrong for 0.49999999999999994), and total: NaN gives 0 and
/// what is out of range the nearest Int, where `Int(_:)` would trap.
@inlinable
public func jsRound(_ value: Double) -> Int {
    guard !value.isNaN else { return 0 }
    let floor = value.rounded(.down)
    let rounded = value - floor >= 0.5 ? floor + 1 : floor
    if rounded >= Double(Int.max) { return Int.max }
    if rounded <= Double(Int.min) { return Int.min }
    return Int(rounded)
}

public struct ViewTransform: Sendable, Hashable {
    public static let minZoom = 1.0
    public static let maxZoom = 5.0
    /// How far inside what is seen the pointer is kept (keepCursorInView).
    public static let cursorMargin = 40.0

    /// The whole view: the picture is fitted into it (the browser's stage without the keyboard – "rest").
    public private(set) var bounds: ViewRect
    /// The part of the view that is seen (the browser's stage: the view minus what the keyboard covers); the picture is centred and
    /// clamped in it. The same as `bounds` unless the keyboard is up.
    public private(set) var visible: ViewRect
    /// The desktop's size in pixels.
    public private(set) var remote: PixelSize
    public private(set) var zoom: Double = 1
    /// Where the zoomed picture's top-left corner is, relative to the top-left of `visible` (the browser's panX/panY).
    public private(set) var panX: Double = 0
    public private(set) var panY: Double = 0

    public init(bounds: ViewRect, remote: PixelSize, visible: ViewRect? = nil) {
        self.bounds = bounds
        self.visible = visible ?? bounds
        self.remote = remote
        layout()
    }

    public init(width: Double, height: Double, remote: PixelSize) {
        self.init(bounds: ViewRect(width: width, height: height), remote: remote)
    }

    // ---- what is shown: the monitor's size (for input) and the picture's size in the view ------------------------

    /// The scale of the picture at zoom 1: the desktop fitted into the view.
    public var fit: Double {
        guard remote.width > 0, remote.height > 0 else { return 1 }
        let value = min(bounds.width / Double(remote.width), bounds.height / Double(remote.height))
        return value.isFinite && value > 0 ? value : 1
    }

    /// The size of the picture at zoom 1 (the browser's frameBox).
    public var shownWidth: Double { Double(remote.width) * fit }
    public var shownHeight: Double { Double(remote.height) * fit }

    /// Where the picture is in the view, zoomed (the browser's canvas.getBoundingClientRect()).
    public var picture: ViewRect {
        ViewRect(x: visible.x + panX, y: visible.y + panY, width: shownWidth * zoom, height: shownHeight * zoom)
    }

    /// View points per desktop pixel.
    public var scale: Double { fit * zoom }

    /// Centred while it fits, otherwise moved by the pan within its edges.
    public mutating func layout() {
        let scaledWidth = shownWidth * zoom
        let scaledHeight = shownHeight * zoom
        panX = scaledWidth <= visible.width ? (visible.width - scaledWidth) / 2 : min(0, max(visible.width - scaledWidth, panX))
        panY = scaledHeight <= visible.height ? (visible.height - scaledHeight) / 2 : min(0, max(visible.height - scaledHeight, panY))
    }

    /// Whether the picture is larger than what is seen of it: zoomed in, or the keyboard is up.
    public var overflows: Bool {
        let box = picture
        return box.width > visible.width + 1 || box.height > visible.height + 1
    }

    // ---- changes from outside --------------------------------------------------------------------------------------

    public mutating func setBounds(_ rect: ViewRect, visible: ViewRect? = nil) {
        bounds = rect
        self.visible = visible ?? rect
        layout()
    }

    /// What the keyboard leaves of the view (nil: all of it).
    public mutating func setVisible(_ rect: ViewRect?) {
        visible = rect ?? bounds
        layout()
    }

    public mutating func setRemote(_ size: PixelSize) {
        remote = size
        layout()
    }

    /// Back to the whole picture.
    public mutating func resetZoom() {
        zoom = 1
        layout()
    }

    /// Sets zoom and pan as they are (clamped as the layout does).
    public mutating func set(zoom: Double, panX: Double, panY: Double) {
        self.zoom = min(Self.maxZoom, max(Self.minZoom, zoom))
        self.panX = panX
        self.panY = panY
        layout()
    }

    /// Moves the picture by so many points (clamped).
    public mutating func pan(dx: Double, dy: Double) {
        panX += dx
        panY += dy
        layout()
    }

    /// Two fingers pinching: from where the gesture started (`start`, the fingers' centre `startCenter`), the fingers now `center`,
    /// their distance `scale` times the first. Keeps the point between the fingers under the fingers; zoom 1–5.
    public mutating func pinch(from start: ViewTransform, startCenter: ViewPoint, center: ViewPoint, scale: Double) {
        let next = min(Self.maxZoom, max(Self.minZoom, start.zoom * scale))
        // Keep the point between the fingers under the fingers.
        let originX = (startCenter.x - visible.x - start.panX) / start.zoom
        let originY = (startCenter.y - visible.y - start.panY) / start.zoom
        zoom = next
        panX = center.x - visible.x - originX * next
        panY = center.y - visible.y - originY * next
        layout()
    }

    /// Zooms to `zoom` keeping `anchor` (a view point) where it is (the trackpad's pinch, a double tap).
    public mutating func zoom(to value: Double, anchor: ViewPoint) {
        let start = self
        pinch(from: start, startCenter: anchor, center: anchor, scale: value / max(start.zoom, 0.0001))
    }

    // ---- view ↔ desktop --------------------------------------------------------------------------------------------

    /// Browser coordinates to the machine's: the picture shows the whole monitor, scaled and maybe zoomed (the browser's toRemote,
    /// rounded as JavaScript rounds). `clamped`: kept on the desktop (the browser leaves that to the server; the engines here take no
    /// pixel outside it).
    public func viewToRemote(_ point: ViewPoint, clamped: Bool = true) -> (x: Int, y: Int) {
        let box = picture
        guard box.width > 0, box.height > 0 else { return (0, 0) }
        var x = jsRound((point.x - box.x) / box.width * Double(remote.width))
        var y = jsRound((point.y - box.y) / box.height * Double(remote.height))
        if clamped {
            x = max(0, min(remote.width - 1, x))
            y = max(0, min(remote.height - 1, y))
        }
        return (x, y)
    }

    /// Where a desktop pixel is in the view.
    public func remoteToView(x: Double, y: Double) -> ViewPoint {
        let box = picture
        guard remote.width > 0, remote.height > 0 else { return box.center }
        return ViewPoint(x: box.x + x * box.width / Double(remote.width), y: box.y + y * box.height / Double(remote.height))
    }

    public func remoteToView(x: Int, y: Int) -> ViewPoint { remoteToView(x: Double(x), y: Double(y)) }

    /// The picture follows the pointer (a desktop pixel) so that it never leaves what is seen: kept `margin` points inside `visible`.
    /// Only while the picture overflows. Returns whether it moved.
    @discardableResult
    public mutating func autoPan(keep x: Int, _ y: Int, margin: Double = ViewTransform.cursorMargin) -> Bool {
        guard remote.width > 0, overflows else { return false }
        let at = remoteToView(x: x, y: y)
        let area = visible
        let shiftX = at.x < area.x + margin ? area.x + margin - at.x : at.x > area.maxX - margin ? area.maxX - margin - at.x : 0
        let shiftY = at.y < area.y + margin ? area.y + margin - at.y : at.y > area.maxY - margin ? area.maxY - margin - at.y : 0
        guard shiftX != 0 || shiftY != 0 else { return false }
        let before = (panX, panY)
        panX += shiftX
        panY += shiftY
        layout()
        return before != (panX, panY)
    }
}

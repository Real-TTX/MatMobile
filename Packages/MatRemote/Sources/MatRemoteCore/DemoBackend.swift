import Foundation

// A made-up desktop for the screenshots, App Review and trying the app without a server: a ScreenBackend that draws an invented desktop
// (a window with text-like bars, a taskbar with a clock, a rectangle that moves with the seconds) into the Framebuffer and answers input
// – the pointer leaves a trail, a click a mark, typed text appears as blocks in the window. It resizes to whatever the view asks. Nothing
// goes over the network; the picture says nothing about any real machine.

public final class DemoBackend: ScreenBackend, @unchecked Sendable {
    public let name = "demo"
    public let framebuffer = Framebuffer()
    public var capabilities: BackendCapabilities { [.canResize, .clipboardText] }

    public static let defaultSize = PixelSize(width: 1280, height: 800)
    public static let minSize = PixelSize(width: 320, height: 240)
    public static let maxSize = PixelSize(width: 4096, height: 2304)
    /// How many points of the pointer's way stay drawn.
    public static let trailLength = 240
    /// How many characters the window keeps.
    public static let maxText = 2000

    private let lock = NSLock()
    private weak var host: ScreenHost?
    private var size: PixelSize
    private var trail: [(x: Int, y: Int)] = []
    private var clicks: [(x: Int, y: Int, button: MouseButton)] = []
    private var buttons = Set<MouseButton>()
    private var typed: [Unicode.Scalar] = []
    private var clipboard = ""
    private var secureAttentions = 0
    private var connected = false
    private var closed = false
    private let now: @Sendable () -> Date
    private let tickInterval: TimeInterval
    private let calendar: Calendar

    /// `now` gives the time the clock shows (a fixed one for screenshots); `tickInterval` how often `run` draws the clock again.
    public init(size: PixelSize = DemoBackend.defaultSize, now: @escaping @Sendable () -> Date = { Date() }, tickInterval: TimeInterval = 1,
                timeZone: TimeZone = .current) {
        self.size = DemoBackend.clamp(size)
        self.now = now
        // At least 10 ms (0 would spin, a negative or NaN one trap in the sleep below), at most an hour.
        self.tickInterval = tickInterval.isNaN ? 1 : min(3600, max(0.01, tickInterval))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    static func clamp(_ size: PixelSize) -> PixelSize {
        PixelSize(width: max(minSize.width, min(maxSize.width, size.width)), height: max(minSize.height, min(maxSize.height, size.height)))
    }

    // ---- ScreenBackend ---------------------------------------------------------------------------------------------

    public func connect(host: ScreenHost) async throws {
        let size: PixelSize = lock.withLock {
            self.host = host
            connected = true
            closed = false
            return self.size
        }
        framebuffer.resize(size)
        drawAll()
        host.event(.capabilities(capabilities))
        host.event(.resized(size))
        host.event(.cursor(nil))
        host.event(.status("demo", message: nil))
    }

    public func run() async -> EndReason {
        var lastTick = Date.distantPast
        while true {
            if lock.withLock({ closed }) || Task.isCancelled { return .userClosed }
            let time = now()
            if time.timeIntervalSince(lastTick) >= tickInterval || time < lastTick {
                lastTick = time
                drawClock()
                lock.withLock { host }?.event(.stats(SessionStats(fps: 1 / max(tickInterval, 0.001), kbps: 0, rttMs: 0)))
            }
            try? await Task.sleep(nanoseconds: UInt64(min(tickInterval, 0.1) * 1_000_000_000))
        }
    }

    public func send(_ input: RemoteInput) {
        lock.lock()
        guard connected, !closed else { lock.unlock(); return }
        var redrawText = false
        var dots: [(x: Int, y: Int)] = []
        var marks: [(x: Int, y: Int, button: MouseButton)] = []
        switch input {
        case .move(let x, let y):
            let point = (x: max(0, min(size.width - 1, x)), y: max(0, min(size.height - 1, y)))
            trail.append(point)
            if trail.count > Self.trailLength { trail.removeFirst(trail.count - Self.trailLength) }
            dots.append(point)
        case .button(let button, let down):
            if down {
                buttons.insert(button)
                if let at = trail.last {
                    clicks.append((at.x, at.y, button))
                    if clicks.count > 64 { clicks.removeFirst() }
                    marks.append((at.x, at.y, button))
                }
            } else {
                buttons.remove(button)
            }
        case .wheel:
            break
        case .key(_, _, let keysym, let down, _):
            if down { redrawText = type(keysym: keysym) }
        case .text(let text):
            for scalar in text.unicodeScalars { append(scalar) }
            redrawText = true
        case .releaseAll:
            buttons = []
        }
        lock.unlock()
        if redrawText { drawWindow() }
        for dot in dots { drawDot(dot) }
        for mark in marks { drawClick(mark) }
    }

    public func resize(to size: PixelSize) {
        let changed: PixelSize? = lock.withLock {
            let next = Self.clamp(size)
            guard next != self.size else { return nil }
            // The pointer's way belongs to the old picture.
            trail = []
            clicks = []
            self.size = next
            return connected ? next : nil
        }
        guard let changed else { return }
        framebuffer.resize(changed)
        drawAll()
        lock.withLock { host }?.event(.resized(changed))
    }

    public func setClipboard(_ text: String, paste: Bool) {
        lock.withLock {
            clipboard = text
            if paste { for scalar in text.unicodeScalars { append(scalar) } }
        }
        if paste { drawWindow() }
    }

    public func secureAttention() {
        lock.withLock { secureAttentions += 1 }
        drawTaskbar()
    }

    public func requestFullUpdate() {
        drawAll()
    }

    public func close() {
        lock.withLock {
            closed = true
            connected = false
        }
    }

    // ---- what the tests read ---------------------------------------------------------------------------------------

    /// The text typed so far.
    public var text: String { lock.withLock { String(String.UnicodeScalarView(typed)) } }
    /// What was put on the clipboard last.
    public var clipboardText: String { lock.withLock { clipboard } }
    /// The buttons held.
    public var buttonsDown: Set<MouseButton> { lock.withLock { buttons } }
    /// How many points of the pointer's way are drawn.
    public var trailCount: Int { lock.withLock { trail.count } }

    // ---- typing ----------------------------------------------------------------------------------------------------

    private func type(keysym: UInt32) -> Bool {
        switch keysym {
        case 0xff08:
            if !typed.isEmpty { typed.removeLast() }
            return true
        case 0xff0d, 0xff8d:
            append("\n")
            return true
        case 0xff09:
            append(" ")
            return true
        case 0x20...0x7e, 0xa0...0xff:
            if let scalar = Unicode.Scalar(keysym) { append(scalar) }
            return true
        case 0x0100_0100...0x0110_FFFF:
            if let scalar = Unicode.Scalar(keysym & 0x00FF_FFFF) { append(scalar) }
            return true
        default:
            return false
        }
    }

    private func append(_ scalar: Unicode.Scalar) {
        if scalar == "\r" { return }
        if scalar.properties.generalCategory == .control && scalar != "\n" { return }
        typed.append(scalar)
        if typed.count > Self.maxText { typed.removeFirst(typed.count - Self.maxText) }
    }

    // ---- the picture -------------------------------------------------------------------------------------------------

    private struct Layout {
        var size: PixelSize
        var taskbar: PixelRect { PixelRect(x: 0, y: size.height - taskbarHeight, width: size.width, height: taskbarHeight) }
        var taskbarHeight: Int { max(32, size.height / 20) }
        var window: PixelRect {
            let width = max(240, size.width * 62 / 100), height = max(160, (size.height - taskbarHeight) * 70 / 100)
            return PixelRect(x: size.width * 6 / 100, y: size.height * 6 / 100, width: min(width, size.width - 16), height: height)
        }
        var titleHeight: Int { max(24, size.height / 32) }
        var body: PixelRect {
            let w = window
            return PixelRect(x: w.x + 1, y: w.y + titleHeight, width: w.width - 2, height: w.height - titleHeight - 1)
        }
        var clock: PixelRect {
            let t = taskbar
            let width = 6 * 14 + 2 * 6 + 16
            return PixelRect(x: t.maxX - width - 12, y: t.y + (t.height - 22) / 2, width: width, height: 22)
        }
        /// The track the seconds' rectangle moves along (in the window, under its title).
        var track: PixelRect {
            let b = body
            return PixelRect(x: b.x + 16, y: b.y + 12, width: b.width - 32, height: 10)
        }
    }

    private var layout: Layout { Layout(size: framebuffer.size) }

    private struct Painter {
        let pixels: UnsafeMutableRawPointer
        let stride: Int
        let size: PixelSize

        func fill(_ rect: PixelRect, _ rgb: UInt32) {
            let r = rect.clamped(to: size)
            if r.isEmpty { return }
            let b = UInt8(rgb & 0xFF), g = UInt8((rgb >> 8) & 0xFF), red = UInt8((rgb >> 16) & 0xFF)
            for row in r.y..<r.maxY {
                let line = pixels.advanced(by: row * stride + r.x * 4).assumingMemoryBound(to: UInt8.self)
                for column in 0..<r.width {
                    line[column * 4] = b
                    line[column * 4 + 1] = g
                    line[column * 4 + 2] = red
                    line[column * 4 + 3] = 0xFF
                }
            }
        }

        func frame(_ rect: PixelRect, _ rgb: UInt32, thickness: Int = 1) {
            fill(PixelRect(x: rect.x, y: rect.y, width: rect.width, height: thickness), rgb)
            fill(PixelRect(x: rect.x, y: rect.maxY - thickness, width: rect.width, height: thickness), rgb)
            fill(PixelRect(x: rect.x, y: rect.y, width: thickness, height: rect.height), rgb)
            fill(PixelRect(x: rect.maxX - thickness, y: rect.y, width: thickness, height: rect.height), rgb)
        }
    }

    /// Draws under the framebuffer's lock and marks `dirty` changed.
    private func paint(_ dirty: PixelRect?, _ body: (Painter, Layout) -> Void) {
        framebuffer.withLockedPixels { pixels, stride, size in
            guard let pixels, !size.isEmpty else { return }
            body(Painter(pixels: pixels, stride: stride, size: size), Layout(size: size))
            framebuffer.markDirtyLocked(dirty ?? PixelRect(x: 0, y: 0, width: size.width, height: size.height))
        }
    }

    private func drawAll() {
        let (trail, clicks) = lock.withLock { (self.trail, self.clicks) }
        paint(nil) { painter, layout in
            // A calm background from teal at the top to a deeper blue at the bottom.
            let size = layout.size
            let bands = 24
            for band in 0..<bands {
                let t = Double(band) / Double(bands - 1)
                let r = UInt32(18 + 10 * t), g = UInt32(92 - 40 * t), b = UInt32(112 + 30 * t)
                let y0 = size.height * band / bands, y1 = size.height * (band + 1) / bands
                painter.fill(PixelRect(x: 0, y: y0, width: size.width, height: y1 - y0), (r << 16) | (g << 8) | b)
            }
            // Icons on the desktop, on the right.
            for index in 0..<4 {
                let icon = PixelRect(x: size.width - 88, y: 24 + index * 84, width: 48, height: 48)
                painter.fill(icon, [0xF2C94C, 0x6FCF97, 0xEB5757, 0x56CCF2][index])
                painter.fill(PixelRect(x: icon.x - 4, y: icon.maxY + 8, width: 56, height: 6), 0xE6EEF0)
            }
        }
        drawWindow()
        drawTaskbar()
        drawClock()
        paint(nil) { painter, _ in
            for point in trail { Self.dot(painter, point) }
            for click in clicks { Self.click(painter, click) }
        }
    }

    private func drawWindow() {
        let typed = lock.withLock { self.typed }
        let window = layout.window
        paint(PixelRect(x: window.x - 3, y: window.y - 3, width: window.width + 6, height: window.height + 6)) { painter, layout in
            let window = layout.window
            // A shadow, the frame, the title bar with its three buttons.
            painter.fill(PixelRect(x: window.x + 3, y: window.y + 3, width: window.width, height: window.height), 0x0B2530)
            painter.fill(window, 0xFFFFFF)
            painter.frame(window, 0x9AA5B1)
            let title = PixelRect(x: window.x, y: window.y, width: window.width, height: layout.titleHeight)
            painter.fill(title, 0x2F5D9E)
            painter.fill(PixelRect(x: title.x + 12, y: title.y + title.height / 2 - 4, width: min(180, title.width / 3), height: 8), 0xDCE6F5)
            for index in 0..<3 {
                let side = title.height - 10
                painter.fill(PixelRect(x: title.maxX - (index + 1) * (side + 8), y: title.y + 5, width: side, height: side),
                             index == 0 ? 0xE5534B : 0x5B83C2)
            }
            // The text-like bars of a document.
            let body = layout.body
            painter.fill(layout.track, 0xE3E8EE)
            let lengths = [92, 78, 85, 60, 88, 71, 95, 40, 83, 66, 90, 74]
            var y = layout.track.maxY + 18
            for (index, length) in lengths.enumerated() where y + 8 < body.y + body.height / 2 {
                painter.fill(PixelRect(x: body.x + 16, y: y, width: (body.width - 32) * length / 100, height: 8), index % 4 == 0 ? 0x4A5568 : 0xA0AEC0)
                y += 18
            }
            // What was typed, as blocks: one per character, a line per Enter, wrapped at the edge.
            let top = body.y + body.height / 2 + 8
            painter.fill(PixelRect(x: body.x + 8, y: top - 6, width: body.width - 16, height: 1), 0xCBD5E0)
            let cell = (width: 10, height: 16)
            let columns = max(1, (body.width - 32) / (cell.width + 2))
            let rows = max(1, (body.y + body.height - 8 - top) / (cell.height + 4))
            var lines: [[Unicode.Scalar]] = [[]]
            for scalar in typed {
                if scalar == "\n" { lines.append([]); continue }
                if lines[lines.count - 1].count >= columns { lines.append([]) }
                lines[lines.count - 1].append(scalar)
            }
            let shown = lines.suffix(rows)
            for (row, line) in shown.enumerated() {
                for (column, scalar) in line.enumerated() {
                    Self.glyph(painter, scalar, x: body.x + 16 + column * (cell.width + 2), y: top + row * (cell.height + 4))
                }
            }
            // The caret.
            let lastRow = shown.count - 1
            let caretColumn = shown.last?.count ?? 0
            painter.fill(PixelRect(x: body.x + 16 + caretColumn * (cell.width + 2), y: top + lastRow * (cell.height + 4), width: 2, height: cell.height),
                         0x2F5D9E)
        }
    }

    private func drawTaskbar() {
        let attentions = lock.withLock { secureAttentions }
        paint(layout.taskbar) { painter, layout in
            let bar = layout.taskbar
            painter.fill(bar, 0x1F2933)
            painter.fill(PixelRect(x: bar.x, y: bar.y, width: bar.width, height: 1), 0x3E4C59)
            // The start button: red for a moment after Ctrl+Alt+Del.
            let side = bar.height - 10
            painter.fill(PixelRect(x: 8, y: bar.y + 5, width: side, height: side), attentions % 2 == 1 ? 0xE5534B : 0x7B61FF)
            for index in 0..<5 {
                painter.fill(PixelRect(x: 8 + (index + 1) * (side + 10), y: bar.y + 7, width: side - 4, height: side - 4),
                             [0x56CCF2, 0xF2C94C, 0x6FCF97, 0xBB6BD9, 0xF2994A][index])
            }
        }
        drawClock()
    }

    /// The clock in the taskbar (HH:MM:SS in segments) and the rectangle that moves along the window's track with the seconds.
    public func drawClock() {
        let time = now()
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: time)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0, second = parts.second ?? 0
        let digits = [hour / 10, hour % 10, minute / 10, minute % 10, second / 10, second % 10]
        paint(layout.clock) { painter, layout in
            let clock = layout.clock
            painter.fill(clock, 0x1F2933)
            var x = clock.x + 4
            for (index, digit) in digits.enumerated() {
                Self.segments(painter, digit, x: x, y: clock.y + 2)
                x += 14
                if index == 1 || index == 3 {
                    painter.fill(PixelRect(x: x, y: clock.y + 6, width: 2, height: 2), 0xE6EEF0)
                    painter.fill(PixelRect(x: x, y: clock.y + 13, width: 2, height: 2), 0xE6EEF0)
                    x += 6
                }
            }
        }
        paint(layout.track) { painter, layout in
            let track = layout.track
            painter.fill(track, 0xE3E8EE)
            let width = max(12, track.width / 20)
            let x = track.x + (track.width - width) * second / 59
            painter.fill(PixelRect(x: x, y: track.y, width: width, height: track.height), 0x7B61FF)
        }
    }

    private func drawDot(_ point: (x: Int, y: Int)) {
        paint(PixelRect(x: point.x - 3, y: point.y - 3, width: 7, height: 7)) { painter, _ in Self.dot(painter, point) }
    }

    private func drawClick(_ click: (x: Int, y: Int, button: MouseButton)) {
        paint(PixelRect(x: click.x - 9, y: click.y - 9, width: 19, height: 19)) { painter, _ in Self.click(painter, click) }
    }

    private static func dot(_ painter: Painter, _ point: (x: Int, y: Int)) {
        painter.fill(PixelRect(x: point.x - 2, y: point.y - 2, width: 5, height: 5), 0xF2994A)
    }

    private static func click(_ painter: Painter, _ click: (x: Int, y: Int, button: MouseButton)) {
        let color: UInt32 = click.button == .right ? 0x27AE60 : click.button == .left ? 0xEB5757 : 0x2D9CDB
        painter.frame(PixelRect(x: click.x - 8, y: click.y - 8, width: 17, height: 17), color, thickness: 3)
    }

    /// A character as a block of 5 × 7 cells (two pixels each) from its code point: text-like, never readable.
    private static func glyph(_ painter: Painter, _ scalar: Unicode.Scalar, x: Int, y: Int) {
        if scalar.properties.isWhitespace { return }
        var bits = scalar.value &* 2_654_435_761
        let color: UInt32 = scalar.properties.isUppercase ? 0x2F5D9E : scalar.properties.numericType != nil ? 0x8E44AD : 0x1A202C
        for row in 0..<7 {
            for column in 0..<5 {
                // Always the middle column, the rest by the bits: every character looks a little different.
                if column == 2 || bits & 1 == 1 {
                    painter.fill(PixelRect(x: x + column * 2, y: y + 1 + row * 2, width: 2, height: 2), color)
                }
                bits = (bits >> 1) | ((bits & 1) << 31)
            }
        }
    }

    /// A digit of seven segments, 10 × 18 pixels.
    private static func segments(_ painter: Painter, _ digit: Int, x: Int, y: Int) {
        // a b c d e f g
        let table: [[Bool]] = [
            [true, true, true, true, true, true, false], [false, true, true, false, false, false, false],
            [true, true, false, true, true, false, true], [true, true, true, true, false, false, true],
            [false, true, true, false, false, true, true], [true, false, true, true, false, true, true],
            [true, false, true, true, true, true, true], [true, true, true, false, false, false, false],
            [true, true, true, true, true, true, true], [true, true, true, true, false, true, true],
        ]
        let on = table[max(0, min(9, digit))]
        let color: UInt32 = 0xE6EEF0
        let rects = [
            PixelRect(x: x + 2, y: y, width: 6, height: 2), PixelRect(x: x + 8, y: y + 2, width: 2, height: 6),
            PixelRect(x: x + 8, y: y + 10, width: 2, height: 6), PixelRect(x: x + 2, y: y + 16, width: 6, height: 2),
            PixelRect(x: x, y: y + 10, width: 2, height: 6), PixelRect(x: x, y: y + 2, width: 2, height: 6),
            PixelRect(x: x + 2, y: y + 8, width: 6, height: 2),
        ]
        for (index, rect) in rects.enumerated() where on[index] { painter.fill(rect, color) }
    }
}

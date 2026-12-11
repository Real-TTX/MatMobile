import MatRemoteCore
import QuartzCore
import UIKit
import UniformTypeIdentifiers

/// The screen of a session as the person touches and types on it (docs/MATGATE.md › 6–7): the picture (`RenderView`), the remote cursor (a layer at
/// its hotspot), the hold ring, and every input – touches through MatRemoteCore's `TouchInterpreter` (touchpad or direct, zoom, pan, scroll, right
/// click), a mouse or trackpad of the iPad (hover = absolute moves, `.indirectPointer` touches = buttons, scrolling = the wheel, pinching = zoom), the
/// hardware keyboard (`pressesBegan` → `KeyTables.hardwareKey`, ⌘ = Ctrl or Win), the on-screen keyboard (`UIKeyInput`) with the key bar above it,
/// and pasting (the paste control, ⌘V). A `CADisplayLink` (30–60 Hz, 120 only with the quality "fast") draws what changed and drives the
/// interpreter's timers. Nothing goes out while the session is watch-only (the model drops it); zoom and pan still work.
final class SessionInputView: UIView, UIKeyInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    let model: SessionModel
    let renderView = RenderView()

    private let cursorLayer = CALayer()
    private let ringLayer = CAShapeLayer()
    private var interpreter: TouchInterpreter
    private var held = HeldKeys()
    /// Modifiers pressed sticky on the key bar: down with the next key, then let go.
    private(set) var sticky: [KeyCode] = []
    private var link: CADisplayLink?
    private var touchIDs: [ObjectIdentifier: Int] = [:]
    private var nextTouchID = 1
    private var pointerButtons: [ObjectIdentifier: MouseButton] = [:]
    /// Where a mouse or trackpad hovers (view points; nil: none).
    private var hoverPoint: CGPoint?
    private var hoverMove: (x: Int, y: Int)?
    /// Where the touchpad's cursor is (desktop pixels).
    private var touchCursor: (x: Int, y: Int)?
    private var lastScroll = CGPoint.zero
    private var wheel = (x: 0.0, y: 0.0)
    private var pinchStart = 1.0
    private var lastBounds = CGRect.zero
    private var keyboardFrame: CGRect?
    private var zoomResetToken = 0
    private var cursorKey: CursorImage??
    private var shownCursorImage: CGImage?
    /// Keys typed with Option as a character (German Mac layouts: ⌥L = @): their release sends nothing.
    private var optionTexted = Set<Int>()
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private lazy var emptyInput = UIView(frame: .zero)
    private(set) lazy var keyBar = KeyBarView(canvas: self)

    /// The on-screen keyboard and the key bar (the toolbar's keyboard button).
    var keyboardWanted = false {
        didSet {
            guard keyboardWanted != oldValue else { return }
            reloadInputViews()
            if keyboardWanted && !isFirstResponder { becomeFirstResponder() }
        }
    }

    init(model: SessionModel) {
        self.model = model
        interpreter = TouchInterpreter(settings: Self.touchSettings(model), transform: ViewTransform(width: 1, height: 1, remote: PixelSize(width: 1, height: 1)))
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        clipsToBounds = true
        addSubview(renderView)

        cursorLayer.zPosition = 10
        cursorLayer.isHidden = true
        cursorLayer.magnificationFilter = .nearest
        layer.addSublayer(cursorLayer)

        ringLayer.zPosition = 11
        ringLayer.fillColor = UIColor.white.withAlphaComponent(0.12).cgColor
        ringLayer.strokeColor = UIColor.white.cgColor
        ringLayer.lineWidth = 4
        ringLayer.lineCap = .round
        ringLayer.isHidden = true
        ringLayer.path = UIBezierPath(arcCenter: CGPoint(x: 30, y: 30), radius: 26, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        ringLayer.bounds = CGRect(x: 0, y: 0, width: 60, height: 60)
        layer.addSublayer(ringLayer)

        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier, UTType.utf8PlainText.identifier,
                                                                              UTType.text.identifier])

        // a mouse or trackpad (iPad): hover, scroll, pinch
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        addGestureRecognizer(hover)
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        scroll.delegate = self
        addGestureRecognizer(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pinch.cancelsTouchesInView = false
        pinch.delegate = self
        addGestureRecognizer(pinch)
        if UIDevice.current.userInterfaceIdiom == .pad {
            addInteraction(UIPointerInteraction(delegate: self))
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(releaseEverything), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(releaseEverything), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardHidden(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)

        model.onPointerMoved = { [weak self] x, y in
            guard let self else { return }
            self.apply(self.interpreter.serverMovedPointer(x: x, y: y))
        }
        isAccessibilityElement = true
        accessibilityIdentifier = "sessionScreen"
        accessibilityLabel = model.name
        accessibilityTraits = [.allowsDirectInteraction]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        link?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    static func touchSettings(_ model: SessionModel) -> TouchSettings {
        let defaults = UserDefaults.standard
        let style = RightClickStyle(rawValue: defaults.string(forKey: Preferences.rightClick) ?? "both") ?? .both
        // 0 (never set) = the default; TouchSettings clamps the rest to 300–1500
        let holdMs = Double(defaults.integer(forKey: Preferences.holdMs))
        return TouchSettings(mode: model.pointerMode, rightClick: style, holdMs: holdMs, fastResponse: model.quality == .fast)
    }

    private var showsHoldRing: Bool {
        UserDefaults.standard.object(forKey: Preferences.holdRing) as? Bool ?? true
    }

    /// The settings the session changed (the toolbar: pointer mode, quality, zoom reset).
    func refresh() {
        let settings = Self.touchSettings(model)
        if settings != interpreter.settings {
            apply(interpreter.releaseAll())
            interpreter.settings = settings
            updateFrameRate()
        }
        if model.zoomResetToken != zoomResetToken {
            zoomResetToken = model.zoomResetToken
            interpreter.transform.resetZoom()
        }
        if keyboardWanted != model.keyboardShown {
            keyboardWanted = model.keyboardShown
        }
        keyBar.refresh()
    }

    // MARK: - the view's life

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if link == nil {
                let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
                updateFrameRate()
            }
            renderView.invalidate()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        } else {
            link?.invalidate()
            link = nil
            releaseEverything()
        }
    }

    private func updateFrameRate() {
        let fast = model.quality == .fast
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fast ? 120 : 60, preferred: fast ? 120 : 60)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        renderView.frame = bounds
        if bounds.size != lastBounds.size {
            lastBounds = bounds
            interpreter.transform.setBounds(ViewRect(width: bounds.width, height: bounds.height), visible: visibleRect)
            model.viewSizeChanged(bounds.size)
        }
    }

    /// What the keyboard leaves of the view.
    private var visibleRect: ViewRect? {
        guard let keyboardFrame, let window else { return nil }
        let frame = convert(keyboardFrame, from: window.screen.coordinateSpace)
        let top = max(0, min(bounds.height, frame.minY))
        guard top < bounds.height - 1 else { return nil }
        return ViewRect(x: 0, y: 0, width: bounds.width, height: top)
    }

    @objc private func keyboardChanged(_ note: Notification) {
        keyboardFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        interpreter.transform.setVisible(visibleRect)
        if let cursor = touchCursor {
            interpreter.transform.autoPan(keep: cursor.x, cursor.y)
        }
    }

    @objc private func keyboardHidden(_ note: Notification) {
        keyboardFrame = nil
        interpreter.transform.setVisible(nil)
    }

    @objc private func memoryWarning() {
        if window == nil { renderView.dropTexture() }
    }

    /// One display frame.
    fileprivate func tick() {
        guard !model.renderingPaused else { return }
        let now = CACurrentMediaTime() * 1000
        if let due = interpreter.nextDeadline, due <= now {
            apply(interpreter.tick(at: now))
        }
        if interpreter.wantsFrame {
            apply(interpreter.frame(at: now))
        }
        if let move = hoverMove {
            hoverMove = nil
            model.send(.move(x: move.x, y: move.y))
        }

        renderView.show(model.backend?.framebuffer)
        let remote = renderView.pictureSize
        if !remote.isEmpty && remote != interpreter.transform.remote {
            interpreter.transform.setRemote(remote)
        }
        let pictures = renderView.pictures
        renderView.draw(interpreter.transform)
        if renderView.pictures != pictures { model.meter.pictures &+= 1 }
        updateCursor()
    }

    // MARK: - what the interpreter says

    private func apply(_ outputs: [TouchOutput]) {
        for output in outputs {
            switch output {
            case .input(let input):
                model.send(input)
                if case .button(.right, true) = input, !model.isWatchOnly {
                    haptic.impactOccurred()
                }
            case .transform:
                break // the interpreter keeps it; the next frame draws it
            case .cursor(let x, let y):
                touchCursor = (x, y)
            case .holdRing(let command):
                ring(command)
            case .toggleControls:
                model.controlsShown.toggle()
            }
        }
    }

    private func ring(_ command: HoldRingCommand) {
        switch command {
        case .show(let point, let fillMs):
            guard showsHoldRing else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ringLayer.position = CGPoint(x: point.x, y: point.y)
            ringLayer.opacity = 1
            ringLayer.isHidden = false
            ringLayer.strokeEnd = 1
            CATransaction.commit()
            let fill = CABasicAnimation(keyPath: "strokeEnd")
            fill.fromValue = 0
            fill.toValue = 1
            fill.duration = max(0.05, fillMs / 1000)
            ringLayer.add(fill, forKey: "fill")
        case .hide:
            ringLayer.removeAllAnimations()
            ringLayer.isHidden = true
        case .done:
            // the right click happened: full, a light tap, gone 300 ms later
            ringLayer.removeAnimation(forKey: "fill")
            haptic.impactOccurred()
            guard showsHoldRing, !ringLayer.isHidden else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.3
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            ringLayer.add(fade, forKey: "fade")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.ringLayer.removeAllAnimations()
                self?.ringLayer.isHidden = true
            }
        }
    }

    // MARK: - the remote cursor

    private func updateCursor() {
        let transform = interpreter.transform
        var at: (x: Int, y: Int)?
        if let hoverPoint {
            at = transform.viewToRemote(ViewPoint(x: hoverPoint.x, y: hoverPoint.y))
        } else if model.pointerMode == .touchpad {
            at = touchCursor
        }
        guard let at, !model.cursorHidden, !transform.remote.isEmpty, model.phase == .live || model.phase == .ended else {
            if !cursorLayer.isHidden { cursorLayer.isHidden = true }
            return
        }

        if cursorKey == nil || cursorKey! != model.cursor {
            cursorKey = .some(model.cursor)
            shownCursorImage = Self.cursorImage(model.cursor)
            cursorLayer.contents = shownCursorImage
        }
        let image = model.cursor ?? Self.arrow
        // never smaller than three quarters of a point a pixel: a phone shows the desktop small, the pointer must stay findable
        let scale = max(transform.scale, 0.75)
        let point = transform.remoteToView(x: at.x, y: at.y)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.frame = CGRect(x: point.x - Double(image.hotX) * scale, y: point.y - Double(image.hotY) * scale,
                                   width: Double(image.width) * scale, height: Double(image.height) * scale)
        cursorLayer.isHidden = false
        CATransaction.commit()
    }

    /// The plain arrow (a backend that sent no shape).
    static let arrow: CursorImage = {
        let rows = [
            "X..........",
            "XX.........",
            "XWX........",
            "XWWX.......",
            "XWWWX......",
            "XWWWWX.....",
            "XWWWWWX....",
            "XWWWWWWX...",
            "XWWWWWWWX..",
            "XWWWWWWWWX.",
            "XWWWWWXXXXX",
            "XWWXWWX....",
            "XWX.XWWX...",
            "XX..XWWX...",
            "X....XWWX..",
            ".....XWWX..",
            "......XX...",
        ]
        var rgba: [UInt8] = []
        for row in rows {
            for character in row {
                switch character {
                case "X": rgba += [0, 0, 0, 255]
                case "W": rgba += [255, 255, 255, 255]
                default: rgba += [0, 0, 0, 0]
                }
            }
        }
        return CursorImage(hotX: 0, hotY: 0, width: 11, height: rows.count, rgba: rgba)
    }()

    static func cursorImage(_ cursor: CursorImage?) -> CGImage? {
        let image = cursor ?? arrow
        guard image.width > 0, image.height > 0, image.rgba.count >= image.width * image.height * 4 else { return nil }
        // straight alpha → premultiplied, as Core Animation draws it
        var pixels = image.rgba
        for index in stride(from: 0, to: image.width * image.height * 4, by: 4) {
            let alpha = UInt16(pixels[index + 3])
            pixels[index] = UInt8(UInt16(pixels[index]) * alpha / 255)
            pixels[index + 1] = UInt8(UInt16(pixels[index + 1]) * alpha / 255)
            pixels[index + 2] = UInt8(UInt16(pixels[index + 2]) * alpha / 255)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - touches

    private func viewPoint(_ touch: UITouch) -> ViewPoint {
        let point = touch.location(in: self)
        return ViewPoint(x: point.x, y: point.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !isFirstResponder { becomeFirstResponder() }
        for touch in touches {
            if touch.type == .indirectPointer {
                pointerDown(touch, event)
                continue
            }
            let id = nextTouchID
            nextTouchID += 1
            touchIDs[ObjectIdentifier(touch)] = id
            apply(interpreter.touchDown(id: id, at: viewPoint(touch), time: touch.timestamp * 1000))
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch.type == .indirectPointer {
                pointerMoved(touch)
                continue
            }
            guard let id = touchIDs[ObjectIdentifier(touch)] else { continue }
            apply(interpreter.touchMoved(id: id, to: viewPoint(touch), time: touch.timestamp * 1000))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        for touch in touches {
            if touch.type == .indirectPointer {
                pointerUp(touch)
                continue
            }
            guard let id = touchIDs.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            let time = touch.timestamp * 1000
            apply(cancelled ? interpreter.touchCancelled(id: id, at: viewPoint(touch), time: time)
                            : interpreter.touchUp(id: id, at: viewPoint(touch), time: time))
        }
    }

    // MARK: - a mouse or trackpad (iPad)

    private func remote(_ point: CGPoint) -> (x: Int, y: Int) {
        interpreter.transform.viewToRemote(ViewPoint(x: point.x, y: point.y))
    }

    private func pointerDown(_ touch: UITouch, _ event: UIEvent?) {
        let mask = event?.buttonMask ?? .primary
        let button: MouseButton = mask.contains(.secondary) ? .right : mask.contains(.button(3)) ? .middle : .left
        pointerButtons[ObjectIdentifier(touch)] = button
        let at = remote(touch.location(in: self))
        hoverPoint = touch.location(in: self)
        model.send(.move(x: at.x, y: at.y))
        model.send(.button(button, down: true))
    }

    private func pointerMoved(_ touch: UITouch) {
        hoverPoint = touch.location(in: self)
        let at = remote(touch.location(in: self))
        hoverMove = at
    }

    private func pointerUp(_ touch: UITouch) {
        guard let button = pointerButtons.removeValue(forKey: ObjectIdentifier(touch)) else { return }
        let at = remote(touch.location(in: self))
        hoverMove = nil
        model.send(.move(x: at.x, y: at.y))
        model.send(.button(button, down: false))
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            let point = gesture.location(in: self)
            hoverPoint = point
            hoverMove = remote(point)
        default:
            if pointerButtons.isEmpty { hoverPoint = nil }
        }
    }

    @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            lastScroll = translation
            wheel = (0, 0)
            let at = remote(gesture.location(in: self))
            model.send(.move(x: at.x, y: at.y))
        case .changed:
            // Windows' units (120 a notch): 1.2 a point, natural direction, the remainder kept
            wheel.y += (translation.y - lastScroll.y) * 1.2
            wheel.x -= (translation.x - lastScroll.x) * 1.2
            lastScroll = translation
            let dy = Int(wheel.y.rounded(.towardZero)), dx = Int(wheel.x.rounded(.towardZero))
            if dy != 0 || dx != 0 {
                wheel.y -= Double(dy)
                wheel.x -= Double(dx)
                model.send(.wheel(dy: dy, dx: dx))
            }
        default:
            wheel = (0, 0)
        }
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            pinchStart = interpreter.transform.zoom
        case .changed:
            interpreter.transform.zoom(to: pinchStart * Double(gesture.scale), anchor: ViewPoint(x: point.x, y: point.y))
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        // the remote desktop draws its own pointer
        model.phase == .live ? .hidden() : nil
    }

    // MARK: - the hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    override var inputView: UIView? { keyboardWanted ? nil : emptyInput }

    override var inputAccessoryView: UIView? { keyboardWanted ? keyBar : nil }

    private var commandIsControl: Bool { model.commandIsControl }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !press($0, down: true) }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !press($0, down: false) }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !press($0, down: false) }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    /// A key of the hardware keyboard; false: not ours (the system's).
    private func press(_ press: UIPress, down: Bool) -> Bool {
        guard let key = press.key else { return false }
        let usage = key.keyCode.rawValue
        if !down, optionTexted.remove(usage) != nil {
            return true
        }

        let flags = key.modifierFlags
        // ⌥ + a key that types another character than the key itself (German Mac layouts: ⌥L = @, ⌥5 = [): the character as text
        if down, flags.contains(.alternate), !flags.contains(.control), !flags.contains(.command),
           key.characters != key.charactersIgnoringModifiers, key.characters.unicodeScalars.count == 1,
           let scalar = key.characters.unicodeScalars.first, scalar.value >= 0x20, scalar.value != 0x7F,
           !(0xF700...0xF8FF).contains(scalar.value) {
            for alt in [0xE2, 0xE6] {
                if let code = KeyTables.key(hidUsage: alt), let input = held.key(code, down: false) { model.send(input) }
            }
            optionTexted.insert(usage)
            model.send(.text(key.characters))
            return true
        }

        guard let code = KeyTables.hardwareKey(hidUsage: usage, characters: key.characters, unmodified: key.charactersIgnoringModifiers,
                                               commandIsControl: commandIsControl) else {
            return false
        }
        if let input = held.key(code, down: down) {
            model.send(input)
        }
        return true
    }

    /// Every key and button let go (the app leaves the front, the view goes).
    @objc func releaseEverything() {
        if held.releaseAll() != nil || !pointerButtons.isEmpty || !sticky.isEmpty {
            model.send(.releaseAll)
        }
        held = HeldKeys()
        pointerButtons = [:]
        sticky = []
        optionTexted = []
        apply(interpreter.releaseAll())
        keyBar.refresh()
    }

    // MARK: - pasting (the person's own action: never a programmatic read)

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            return model.isLive && !model.isWatchOnly
        }
        return false
    }

    override func paste(_ sender: Any?) {
        if let text = UIPasteboard.general.string {
            model.paste(text)
        }
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        model.isLive && !model.isWatchOnly
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: String.self) }) else { return }
        _ = provider.loadObject(ofClass: String.self) { [weak self] text, _ in
            guard let text else { return }
            DispatchQueue.main.async { self?.model.paste(text) }
        }
    }

    // MARK: - the on-screen keyboard (UIKeyInput)

    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var inlinePredictionType: UITextInlinePredictionType = .no

    func insertText(_ text: String) {
        if text == "\n" {
            tap(KeyBar.namedKey("Enter")!.code)
            return
        }
        guard !sticky.isEmpty else {
            model.send(.text(text))
            return
        }

        // a sticky Ctrl, Alt or Win: the first character as the key of the layout (Ctrl+C is a key, not a "c"), the rest as text
        var rest = Substring(text)
        if let first = rest.first, let code = Self.layoutKey(first) {
            tap(code)
            rest = rest.dropFirst()
        } else {
            clearSticky()
        }
        if !rest.isEmpty {
            model.send(.text(String(rest)))
        }
    }

    func deleteBackward() {
        tap(KeyBar.namedKey("Backspace")!.code)
    }

    /// A letter, a digit or the space as the key that types it on a US layout (the sticky modifiers' keys).
    static func layoutKey(_ character: Character) -> KeyCode? {
        let text = String(character).uppercased()
        guard text.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII else { return nil }
        switch scalar {
        case "A"..."Z": return KeyTables.key(domCode: "Key" + text)
        case "0"..."9": return KeyTables.key(domCode: "Digit" + text)
        case " ": return KeyTables.key(domCode: "Space")
        default: return nil
        }
    }

    /// A key tapped with the sticky modifiers around it (then they let go).
    func tap(_ code: KeyCode) {
        let mods = sticky
        for mod in mods { model.send(mod.input(down: true)) }
        model.send(code.input(down: true))
        model.send(code.input(down: false))
        for mod in mods.reversed() { model.send(mod.input(down: false)) }
        clearSticky()
    }

    // MARK: - the key bar

    /// A button of the key bar.
    func perform(_ button: KeyBar.ScreenButton) {
        if button.action == KeyBar.actionSecureAttention {
            model.secureAttention()
            clearSticky()
            return
        }
        if button.sticky {
            if button.mods.allSatisfy(sticky.contains) {
                sticky.removeAll { button.mods.contains($0) }
            } else {
                for mod in button.mods where !sticky.contains(mod) { sticky.append(mod) }
            }
            keyBar.refresh()
            return
        }

        var mods = sticky
        for mod in button.mods where !mods.contains(mod) { mods.append(mod) }
        for mod in mods { model.send(mod.input(down: true)) }
        if let key = button.key {
            model.send(key.input(down: true))
            model.send(key.input(down: false))
        } else if let text = button.text {
            if text.count == 1, let code = Self.layoutKey(Character(text)) {
                model.send(code.input(down: true))
                model.send(code.input(down: false))
            } else {
                model.send(.text(text))
            }
        }
        for mod in mods.reversed() { model.send(mod.input(down: false)) }
        clearSticky()
    }

    private func clearSticky() {
        guard !sticky.isEmpty else { return }
        sticky = []
        keyBar.refresh()
    }

    func togglePointerMode() {
        model.pointerMode = model.pointerMode == .touchpad ? .direct : .touchpad
        refresh()
    }

    // MARK: - the probe of the UI tests

    #if DEBUG
    override var accessibilityValue: String? {
        get {
            let framebuffer = model.backend?.framebuffer
            let size = framebuffer?.size ?? .zero
            let frames = framebuffer?.frames ?? 0
            let variety = framebuffer?.varietyShare() ?? 0
            let phase: String
            switch model.phase {
            case .waiting: phase = "waiting"
            case .connecting: phase = "connecting"
            case .authenticating: phase = "authenticating"
            case .certificate: phase = "certificate"
            case .live: phase = "live"
            case .reconnecting: phase = "reconnecting"
            case .suspended: phase = "suspended"
            case .ended: phase = "ended"
            }
            return String(format: "phase=%@ size=%dx%d frames=%llu variety=%.2f drawn=%d render=%@ view=%dx%d", phase, size.width, size.height, frames,
                          variety, renderView.drawn, renderView.usesMetal ? "metal" : "cg", Int(bounds.width), Int(bounds.height))
        }
        set {}
    }
    #endif
}

/// The display link holds its target strongly: this one holds the view weakly.
private final class DisplayLinkProxy {
    weak var view: SessionInputView?

    init(_ view: SessionInputView) {
        self.view = view
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else {
            link.invalidate()
            return
        }
        view.tick()
    }
}

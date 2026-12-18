import AppKit
import QuartzCore

class WidgetMotionView: NSView, WidgetAnimationComponent {
    private static let longestStep = 0.1
    private static let settleDuration: CFTimeInterval = 0.6
    private static let levelStep: Float = 0.004
    private static let changeFrameRate: Float = 60
    private static let activeFrameRate: Float = 30
    private static let ambientFrameRate: Float = 12

    let motion: any WidgetMotion
    private(set) var preparation: Task<Void, Never>?
    private(set) var frameRate: Float = 0

    private var renderer: WidgetRenderer?
    private let surface = WidgetSurface()
    private let fallback = CAShapeLayer()
    private var input = WidgetAnimationInput(state: .idle)
    private var pace: WidgetMotionPace
    private var link: CADisplayLink?
    private var previousTimestamp: CFTimeInterval?
    private var leftAt: CFTimeInterval = 0
    private var settlesAt: CFTimeInterval = 0
    private var tintHandoffUntil: CFTimeInterval = 0
    private var drawnLevel: Float = -1
    private var screensSleep = false
    private var reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    init(frame: NSRect, motion: any WidgetMotion, renderers: WidgetRendererCache) {
        self.motion = motion
        pace = WidgetMotionPace(style: motion.style)
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(surface.layer)
        layer?.addSublayer(fallback)
        surface.catchUp = { [weak self] in
            guard let self else { return }
            if surface.isBehind {
                present()
            } else {
                showFallback(false)
            }
        }
        advance(0, at: CACurrentMediaTime())
        observeWorkspace()
        let shader = motion.shader
        preparation = Task { [weak self] in
            do {
                let renderer = try await renderers.renderer(for: shader)
                self?.use(renderer)
            } catch {
                Log.event(.app, .error, "widget.gpu.unavailable shader=\(shader.rawValue) error=\(error)")
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var isOnScreen: Bool {
        guard let window else { return false }
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor && !screensSleep
    }

    private var isRemounting: Bool { CACurrentMediaTime() - leftAt < Self.longestStep }

    private var isMoving: Bool { reducesMotion ? input.isVoiceReactive : !input.state.isStill }

    private var needsFrames: Bool {
        !input.isParked && (isMoving || pace.isTintMoving || surface.isBehind || CACurrentMediaTime() < settlesAt)
    }

    var currentTint: StateColor { pace.tint }

    func update(_ input: WidgetAnimationInput) { update(input, carryingTint: nil) }

    func update(_ input: WidgetAnimationInput, carryingTint: StateColor?) {
        let changed = self.input.state != input.state || self.input.isParked != input.isParked
        self.input = input
        surface.isParked = input.isParked
        if input.isParked { tintHandoffUntil = 0 }
        if changed || carryingTint != nil, !input.isParked {
            let now = CACurrentMediaTime()
            settlesAt = now + Self.settleDuration
            if input.state == .cancelled { settlesAt = now + WidgetShudder.duration }
            if let carryingTint {
                pace.setTint(carryingTint)
                tintHandoffUntil = settlesAt
            }
            pace.enter(input.state, at: now)
            if isOnScreen || isRemounting { beginMorph() } else { refresh() }
        }
        updateClock()
    }

    override func layout() {
        super.layout()
        placeSurface()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        placeSurface()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if isOnScreen { leftAt = CACurrentMediaTime() }
        let center = NotificationCenter.default
        if let window {
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        if let newWindow {
            center.addObserver(
                self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            surface.clear()
        } else if isRemounting {
            present()
        } else {
            refresh()
        }
        updateClock()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(
            self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func screensDidSleep() {
        screensSleep = true
        updateClock()
    }

    @objc private func screensDidWake() {
        screensSleep = false
        visibilityChanged()
    }

    @objc private func displayOptionsChanged() {
        reduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func reduceMotion(_ reduces: Bool) {
        guard reduces != reducesMotion else { return }
        reducesMotion = reduces
        pace.restart()
        settlesAt = CACurrentMediaTime() + Self.settleDuration
        updateClock()
    }

    @objc private func visibilityChanged() {
        if isOnScreen, link == nil, !isRemounting { refresh() }
        updateClock()
    }

    private func beginMorph() {
        previousTimestamp = CACurrentMediaTime()
        advance(WidgetMotionPace.firstStep, at: CACurrentMediaTime())
        surface.discardUnfinishedPictures()
        present()
    }

    private func refresh() {
        guard !input.isParked else { return }
        let now = CACurrentMediaTime()
        pace.restart()
        if now >= tintHandoffUntil {
            pace.setTint(WidgetAnimationPalette.color(for: input.state, style: motion.style))
        }
        advance(0, at: now)
        present()
    }

    private func use(_ renderer: WidgetRenderer) {
        self.renderer = renderer
        present()
    }

    private func placeSurface() {
        let scale = window?.backingScaleFactor ?? 2
        let widget = motion.style.widgetSize
        let zoom = min(bounds.width / widget.width, bounds.height / widget.height) * motion.fit
        guard zoom > 0 else { return }
        func aligned(_ length: CGFloat, in space: CGFloat) -> (origin: CGFloat, length: CGFloat) {
            let room = (space * scale).rounded()
            var pixels = (length * zoom * scale).rounded()
            if (Int(room) - Int(pixels)).isMultiple(of: 2) == false { pixels += 1 }
            return ((room - pixels) / 2 / scale, pixels / scale)
        }
        let across = aligned(motion.canvas.width, in: bounds.width)
        let down = aligned(motion.canvas.height, in: bounds.height)
        let frame = CGRect(x: across.origin, y: down.origin, width: across.length, height: down.length)
        guard frame != surface.layer.frame || surface.layer.contentsScale != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.layer.contentsScale = scale
        surface.layer.frame = frame
        surface.resize(
            to: CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded()))
        fallback.contentsScale = scale
        fallback.setAffineTransform(CGAffineTransform(scaleX: zoom, y: -zoom))
        fallback.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        present()
    }

    private func updateClock() {
        guard isOnScreen, needsFrames else {
            link?.invalidate()
            link = nil
            previousTimestamp = nil
            frameRate = 0
            return
        }
        if link == nil {
            let link = displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        let rate = wantedFrameRate
        guard rate != frameRate else { return }
        frameRate = rate
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
    }

    private var wantedFrameRate: Float {
        if CACurrentMediaTime() < settlesAt || pace.isTintMoving || pace.signal.isRising { return Self.changeFrameRate }
        return input.state.isAmbient ? Self.ambientFrameRate : Self.activeFrameRate
    }

    @objc private func step(_ link: CADisplayLink) {
        guard link === self.link else { return }
        let elapsed = min(Self.longestStep, max(0, link.targetTimestamp - (previousTimestamp ?? link.timestamp)))
        previousTimestamp = link.targetTimestamp
        let previousTint = pace.tint
        advance(elapsed, at: link.targetTimestamp)
        if !reducesMotion || previousTint != pace.tint || abs(pace.signal.level - drawnLevel) > Self.levelStep {
            present()
        }
        updateClock()
    }

    private func advance(_ elapsed: Double, at time: CFTimeInterval) {
        motion.advance(pace.frame(input, after: elapsed, at: time, reduced: reducesMotion))
    }

    private func present() {
        guard window != nil, !input.isParked else { return }
        drawnLevel = pace.signal.level
        guard let renderer else { return showFallback(true) }
        var isDrawn = surface.draw(motion, with: renderer)
        if surface.isBehind && !isOnScreen {
            surface.clear()
            isDrawn = surface.draw(motion, with: renderer)
        }
        showFallback(!isDrawn)
    }

    private func showFallback(_ visible: Bool) {
        if !visible, fallback.path == nil { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallback.path = visible ? motion.silhouette : nil
        fallback.fillRule = .evenOdd
        fallback.fillColor = pace.tint.cgColor
        CATransaction.commit()
    }
}

import AppKit
import QuartzCore

class WidgetMotionView: NSView, WidgetAnimationComponent {
    private static let longestStep = 0.1
    private static let settleDuration: CFTimeInterval = 0.6
    private static let levelStep: Float = 0.004
    private static let changeFrameRate: Float = 60
    private static let activeFrameRate: Float = 30
    private static let ambientFrameRate: Float = 12
    private static let ambientFrameDuration: CFTimeInterval = 1.0 / Double(ambientFrameRate)
    private static let stretchAnimationKeys = ["idle.stretch.a", "idle.stretch.b"]

    private struct ActiveIdlePlayback {
        let generation: UInt64
        var slot: Int
        var current: WidgetIdleStretch
        var next: WidgetIdleStretch?
        var isPrefetching = false
        var prefetchTask: Task<Void, Never>?
        var joinTask: Task<Void, Never>?
    }

    private enum IdlePlayback {
        case live
        case warmingFirst(generation: UInt64, buildTask: Task<Void, Never>)
        case playing(ActiveIdlePlayback)
    }

    let motion: any WidgetMotion
    private(set) var theme: WidgetTheme
    var finish: WidgetFinish { theme.finish }
    private(set) var preparation: Task<Void, Never>?
    private(set) var frameRate: Float = 0

    private let renderers: WidgetRendererCache
    private let idlePolicy: WidgetIdlePlaybackPolicy
    private var renderer: WidgetRenderer?
    private var rendererFinish: WidgetFinish?
    private var cachedRenderers: [WidgetFinish: WidgetRenderer] = [:]
    private var preparationID: UInt64 = 0
    private var preparingFinish: WidgetFinish?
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
    private var idlePlayback: IdlePlayback = .live
    private var idleGeneration: UInt64 = 0
    private var idleRetryBackoff = WidgetIdleRetryBackoff()
    private var hasLoggedIdleFallback = false
    private var remountImage: CGImage?

    init(
        frame: NSRect,
        motion: any WidgetMotion,
        renderers: WidgetRendererCache,
        theme: WidgetTheme,
        idlePolicy: WidgetIdlePlaybackPolicy = .standard
    ) {
        self.motion = motion
        self.renderers = renderers
        self.theme = theme
        self.idlePolicy = idlePolicy
        pace = WidgetMotionPace(style: motion.style, theme: theme)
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
        prepare(for: theme.finish)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        preparation?.cancel()
        link?.invalidate()
        cancelIdlePlaybackTasks()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private var isOnScreen: Bool {
        guard let window else { return false }
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor && !screensSleep
    }

    private var isRemounting: Bool { CACurrentMediaTime() - leftAt < Self.longestStep }

    private var isMoving: Bool { reducesMotion ? input.isVoiceReactive : !input.state.isStill }

    private var needsFrames: Bool {
        !input.isParked && (isMoving || pace.isTintMoving || surface.isBehind || CACurrentMediaTime() < settlesAt)
    }

    var isPlayingIdleStretch: Bool {
        if case .playing = idlePlayback { return true }
        return false
    }

    var currentTint: StateColor { pace.tint }
    var surfaceAllocationCount: Int { surface.bufferAllocationCount }
    var surfaceBufferCount: Int { surface.allocatedBufferCount }

    func setFinish(_ next: WidgetFinish) {
        setTheme(WidgetTheme.forFinish(next))
    }

    func setTheme(_ next: WidgetTheme) {
        guard next != theme else { return }
        let finishChanged = next.finish != theme.finish
        exitIdlePlayback(preserveShownFrame: !finishChanged)
        resetIdleRetryBackoff()
        theme = next
        if finishChanged { tintHandoffUntil = 0 }
        pace.setTheme(next, for: input.state)
        if finishChanged {
            surface.invalidateDisplay()
            if let warm = cachedRenderers[next.finish] {
                preparation?.cancel()
                preparation = nil
                preparingFinish = nil
                preparationID &+= 1
                renderer = warm
                rendererFinish = next.finish
            } else {
                renderer = nil
                rendererFinish = nil
                if !input.isParked { prepare(for: next.finish) }
            }
        }
        advance(0, at: CACurrentMediaTime())
        present()
        updateClock()
    }

    func update(_ input: WidgetAnimationInput) { update(input, carryingTint: nil) }

    func update(_ input: WidgetAnimationInput, carryingTint: StateColor?) {
        let changed = self.input.state != input.state || self.input.isParked != input.isParked
        let leavesSteadyIdle = changed || carryingTint != nil || input.isParked || input.state != .idle
        if leavesSteadyIdle {
            exitIdlePlayback(preserveShownFrame: !input.isParked)
            if changed { resetIdleRetryBackoff() }
        }
        self.input = input
        surface.isParked = input.isParked
        if input.isParked { tintHandoffUntil = 0 }
        if !input.isParked, rendererFinish != finish, preparingFinish != finish {
            if let warm = cachedRenderers[finish] {
                renderer = warm
                rendererFinish = finish
            } else {
                prepare(for: finish)
            }
        }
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
        if newWindow !== window {
            remountImage = exitIdlePlayback(preserveShownFrame: newWindow != nil)
        }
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
            _ = exitIdlePlayback(preserveShownFrame: false)
            surface.clear()
        } else if isRemounting {
            if let restored = remountImage {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                surface.layer.contentsRect = WidgetIdleStretch.unitContentsRect
                surface.layer.contents = restored
                CATransaction.commit()
            }
            remountImage = nil
            present()
        } else {
            remountImage = nil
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
        _ = exitIdlePlayback(preserveShownFrame: true)
        updateClock()
    }

    @objc private func screensDidWake() {
        screensSleep = false
        resetIdleRetryBackoff()
        visibilityChanged()
    }

    @objc private func displayOptionsChanged() {
        reduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func reduceMotion(_ reduces: Bool) {
        guard reduces != reducesMotion else { return }
        exitIdlePlayback(preserveShownFrame: true)
        resetIdleRetryBackoff()
        reducesMotion = reduces
        pace.restart()
        settlesAt = CACurrentMediaTime() + Self.settleDuration
        updateClock()
    }

    @objc private func visibilityChanged() {
        if !isOnScreen {
            _ = exitIdlePlayback(preserveShownFrame: true)
            updateClock()
            return
        }
        if !isPlayingIdleStretch, link == nil, !isRemounting {
            refresh()
        }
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
            pace.setStateColors(for: input.state)
        }
        advance(0, at: now)
        present()
    }

    private func prepare(for target: WidgetFinish) {
        preparation?.cancel()
        preparationID &+= 1
        let token = preparationID
        preparingFinish = target
        let shader = motion.shader
        let renderers = renderers
        preparation = Task { [weak self] in
            do {
                let renderer = try await renderers.renderer(for: shader, finish: target)
                guard let self, !Task.isCancelled else { return }
                self.use(renderer, for: target, token: token)
            } catch {
                guard let self, self.preparationID == token else { return }
                self.preparingFinish = nil
                Log.event(.app, .error, "widget.gpu.unavailable shader=\(shader.rawValue) error=\(error)")
            }
        }
    }

    private func use(_ renderer: WidgetRenderer, for target: WidgetFinish, token: UInt64) {
        cachedRenderers[target] = renderer
        guard preparationID == token, finish == target else { return }
        preparingFinish = nil
        self.renderer = renderer
        rendererFinish = target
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
        exitIdlePlayback(preserveShownFrame: true)
        resetIdleRetryBackoff()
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
            exitIdlePlayback(preserveShownFrame: isOnScreen && !input.isParked)
            stopDisplayLink()
            frameRate = 0
            return
        }
        if isPlayingIdleStretch {
            stopDisplayLink()
            frameRate = Self.ambientFrameRate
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

    private func stopDisplayLink() {
        link?.invalidate()
        link = nil
        previousTimestamp = nil
    }

    private var wantedFrameRate: Float {
        if CACurrentMediaTime() < settlesAt || pace.isTintMoving || pace.signal.isRising { return Self.changeFrameRate }
        return input.state.isAmbient ? Self.ambientFrameRate : Self.activeFrameRate
    }

    private func canEnterIdlePlayback(at now: CFTimeInterval) -> Bool {
        isOnScreen
            && !input.isParked
            && input.state == .idle
            && !reducesMotion
            && !pace.isTintMoving
            && now >= settlesAt
            && idleRetryBackoff.canAttempt(at: now)
            && renderer != nil
            && rendererFinish == finish
            && surface.pixelSize.width > 0
            && surface.pixelSize.height > 0
            && idlePolicy.firstStretchFrames > 0
            && idlePolicy.rollingStretchFrames > 0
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
        if case .live = idlePlayback, canEnterIdlePlayback(at: link.targetTimestamp) {
            beginFirstIdleStretch(anchorTime: link.targetTimestamp)
        }
        updateClock()
    }

    private func beginFirstIdleStretch(anchorTime: CFTimeInterval) {
        guard let renderer, rendererFinish == finish else { return }
        let pixels = surface.pixelSize
        guard pixels.width > 0, pixels.height > 0 else { return }
        idleGeneration &+= 1
        let generation = idleGeneration
        let start = WidgetIdleCheckpoint(clock: anchorTime, pace: pace, motion: motion.snapshot())
        let beginTime = anchorTime + Self.ambientFrameDuration
        let spec = WidgetIdleStretchBuilder.Spec(
            start: start,
            frameCount: idlePolicy.firstStretchFrames,
            frameDuration: Self.ambientFrameDuration,
            beginTime: beginTime,
            width: pixels.width,
            height: pixels.height,
            theme: theme,
            renderer: renderer,
            priority: .userInitiated)
        let renderFn = idlePolicy.render
        let buildTask = Task { @MainActor [weak self] in
            let stretch = await renderFn(spec)
            guard let self, !Task.isCancelled else { return }
            self.finishFirstIdleStretch(stretch, generation: generation)
        }
        idlePlayback = .warmingFirst(generation: generation, buildTask: buildTask)
    }

    private func finishFirstIdleStretch(_ stretch: WidgetIdleStretch?, generation: UInt64) {
        guard case .warmingFirst(let activeGen, _) = idlePlayback, activeGen == generation else { return }
        let now = CACurrentMediaTime()
        guard canEnterIdlePlayback(at: now) else {
            idlePlayback = .live
            updateClock()
            return
        }
        guard let stretch else {
            fallBackToLiveIdle(reason: "buildFailed")
            return
        }
        if now > stretch.beginTime + Self.ambientFrameDuration * 0.5 {
            fallBackToLiveIdle(reason: "firstStretchLate")
            return
        }
        let layerBegin = surface.layer.convertTime(stretch.beginTime, from: nil)
        let animation = stretch.makeAnimation(frameRate: Self.ambientFrameRate, layerBeginTime: layerBegin)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surface.layer.contents == nil {
            surface.layer.contents = stretch.frameImage(at: 0)
            surface.layer.contentsRect = WidgetIdleStretch.unitContentsRect
        }
        surface.layer.add(animation, forKey: Self.stretchAnimationKeys[0])
        CATransaction.commit()
        showFallback(false)
        surface.retainSingleSpareBuffer(on: renderer?.device)
        stopDisplayLink()
        frameRate = Self.ambientFrameRate
        resetIdleRetryBackoff()

        var active = ActiveIdlePlayback(
            generation: generation, slot: 0, current: stretch, next: nil, prefetchTask: nil, joinTask: nil)
        schedulePrefetchAndJoin(for: &active)
        idlePlayback = .playing(active)
    }

    private func schedulePrefetchAndJoin(for active: inout ActiveIdlePlayback) {
        active.prefetchTask?.cancel()
        active.joinTask?.cancel()
        let generation = active.generation
        let current = active.current
        let lead = min(idlePolicy.prefetchLead, max(Self.ambientFrameDuration * 2, current.duration * 0.5))
        let prefetchAt = current.endTime - lead
        let joinAt = current.endTime + 0.04

        active.prefetchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let wait = prefetchAt - CACurrentMediaTime()
                guard wait > 0.005 else { break }
                try? await Task.sleep(for: .seconds(wait), clock: .suspending)
            }
            guard let self, !Task.isCancelled else { return }
            self.startNextIdleStretch(generation: generation)
        }

        active.joinTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let wait = joinAt - CACurrentMediaTime()
                guard wait > 0.005 else { break }
                try? await Task.sleep(for: .seconds(wait), clock: .suspending)
            }
            guard let self, !Task.isCancelled else { return }
            self.completeStretchJoin(generation: generation)
        }
    }

    private func startNextIdleStretch(generation: UInt64) {
        guard case .playing(var active) = idlePlayback,
            active.generation == generation,
            active.next == nil,
            !active.isPrefetching
        else {
            return
        }
        guard let renderer, rendererFinish == finish else {
            fallBackToLiveIdle(reason: "rendererUnavailable")
            return
        }
        let pixels = surface.pixelSize
        guard pixels.width > 0, pixels.height > 0 else { return }
        active.isPrefetching = true
        let start = WidgetIdleCheckpoint(
            clock: active.current.endCheckpoint.clock,
            pace: active.current.endCheckpoint.pace,
            motion: active.current.endCheckpoint.motion)
        let spec = WidgetIdleStretchBuilder.Spec(
            start: start,
            frameCount: idlePolicy.rollingStretchFrames,
            frameDuration: Self.ambientFrameDuration,
            beginTime: active.current.endTime,
            width: pixels.width,
            height: pixels.height,
            theme: theme,
            renderer: renderer,
            priority: .utility)
        let renderFn = idlePolicy.render
        active.prefetchTask = Task { @MainActor [weak self] in
            let stretch = await renderFn(spec)
            guard let self, !Task.isCancelled else { return }
            self.attachNextIdleStretch(stretch, generation: generation)
        }
        idlePlayback = .playing(active)
    }

    private func attachNextIdleStretch(_ stretch: WidgetIdleStretch?, generation: UInt64) {
        guard case .playing(var active) = idlePlayback, active.generation == generation else { return }
        active.isPrefetching = false
        guard let stretch else {
            fallBackToLiveIdle(reason: "buildFailed")
            return
        }
        let now = CACurrentMediaTime()
        if now > stretch.beginTime + Self.ambientFrameDuration * 0.5 {
            fallBackToLiveIdle(reason: "stretchLate")
            return
        }
        let nextSlot = 1 - active.slot
        let layerBegin = surface.layer.convertTime(stretch.beginTime, from: nil)
        let animation = stretch.makeAnimation(frameRate: Self.ambientFrameRate, layerBeginTime: layerBegin)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.layer.add(animation, forKey: Self.stretchAnimationKeys[nextSlot])
        CATransaction.commit()
        active.next = stretch
        idlePlayback = .playing(active)
    }

    private func completeStretchJoin(generation: UInt64) {
        guard case .playing(var active) = idlePlayback, active.generation == generation else { return }
        guard let next = active.next else {
            fallBackToLiveIdle(reason: "joinMissed")
            return
        }
        let oldKey = Self.stretchAnimationKeys[active.slot]
        let retired = active.current
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.layer.contents = next.frameImage(at: 0)
        surface.layer.contentsRect = WidgetIdleStretch.unitContentsRect
        surface.layer.removeAnimation(forKey: oldKey)
        CATransaction.commit()
        active.slot = 1 - active.slot
        active.current = next
        active.next = nil
        schedulePrefetchAndJoin(for: &active)
        idlePlayback = .playing(active)
        WidgetIdleStretch.dispose(retired)
    }

    private func resetIdleRetryBackoff() {
        idleRetryBackoff.reset()
        hasLoggedIdleFallback = false
    }

    private func fallBackToLiveIdle(reason: String) {
        let delay = idleRetryBackoff.recordFailure(at: CACurrentMediaTime())
        let shouldLog = !hasLoggedIdleFallback
        hasLoggedIdleFallback = true
        exitIdlePlayback(preserveShownFrame: true)
        if shouldLog {
            Log.event(
                .app, .notice,
                "widget.idle.stretchFallback style=\(motion.style.rawValue) reason=\(reason) retrySeconds=\(Int(delay.rounded()))"
            )
        }
        updateClock()
    }

    private func cancelIdlePlaybackTasks() {
        switch idlePlayback {
        case .live:
            break
        case .warmingFirst(_, let buildTask):
            buildTask.cancel()
        case .playing(let active):
            active.prefetchTask?.cancel()
            active.joinTask?.cancel()
        }
    }

    @discardableResult
    private func exitIdlePlayback(
        preserveShownFrame: Bool, now: CFTimeInterval = CACurrentMediaTime()
    ) -> CGImage? {
        idleGeneration &+= 1
        switch idlePlayback {
        case .live:
            return nil
        case .warmingFirst(_, let buildTask):
            buildTask.cancel()
            idlePlayback = .live
            return nil
        case .playing(let active):
            active.prefetchTask?.cancel()
            active.joinTask?.cancel()
            let shownStretch = (active.next.flatMap { now >= $0.beginTime ? $0 : nil }) ?? active.current
            let shownImage = preserveShownFrame ? shownStretch.shownImage(at: now) : nil
            _ = shownStretch.restore(at: now, into: motion, pace: &pace)
            previousTimestamp = now
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer.contentsRect = WidgetIdleStretch.unitContentsRect
            if preserveShownFrame, let shownImage {
                surface.layer.contents = shownImage
            } else if !preserveShownFrame {
                surface.layer.contents = nil
            }
            for key in Self.stretchAnimationKeys {
                surface.layer.removeAnimation(forKey: key)
            }
            CATransaction.commit()
            idlePlayback = .live
            WidgetIdleStretch.dispose(active.current)
            if let next = active.next {
                WidgetIdleStretch.dispose(next)
            }
            return shownImage
        }
    }

    private func advance(_ elapsed: Double, at time: CFTimeInterval) {
        motion.advance(pace.frame(input, after: elapsed, at: time, reduced: reducesMotion))
    }

    private func present() {
        guard window != nil, !input.isParked else { return }
        drawnLevel = pace.signal.level
        guard let renderer, rendererFinish == finish else { return showFallback(true) }
        var isDrawn = surface.draw(
            motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow, isDarkPaper: theme.isDark, with: renderer)
        if surface.isBehind && !isOnScreen {
            surface.clear()
            isDrawn = surface.draw(
                motion, inkTone: pace.inkTone, inkShadow: theme.inkShadow, isDarkPaper: theme.isDark, with: renderer)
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

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class EmberCaptionView: NSView {
    struct Configuration {
        var message = ""
        var readout: WidgetReadout?
        var stop: WidgetCard.Action?
        var badge: WidgetBadge?
    }

    static let maxWidth: CGFloat = 416
    static let bleed = WidgetPanelGeometry.Outsets(top: 8, bottom: 24, side: 20)
    private static let restingWidth: CGFloat = 40
    private static let lineHeight: CGFloat = 21
    private static let sidePadding: CGFloat = 18
    private static let widthDuration: CFTimeInterval = 0.34
    private static let finalizingLevel: CGFloat = 0.08
    private static let tintAnimationKey = "caption.colors"

    static func surfaceSize(isTimed: Bool) -> CGSize { CGSize(width: maxWidth, height: isTimed ? 72 : 40) }

    static func capsuleWidth(textWidth: CGFloat, isTimed: Bool) -> CGFloat {
        isTimed ? maxWidth : max(48, min(380, textWidth + 2)) + sidePadding * 2
    }

    static func capsuleOrigin(anchorX: CGFloat, width: CGFloat) -> CGFloat {
        min(max(0, anchorX - width / 2), maxWidth - width)
    }

    private let shadowLayer = CALayer()
    private let capsule = NSView()
    private let grainLayer = CALayer()
    private let glow = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let rimMask = CALayer()
    private let scroller: TranscriptScroller
    private var counter: NSHostingView<WidgetTranscriptCounter>?
    private var badgeView: NSHostingView<WidgetQueueBadge>?
    private var configuration = Configuration()
    private(set) var widgetTheme: WidgetTheme
    var theme: AppTheme { widgetTheme.id }
    private var level: (() -> Float)?
    private var signalColor: StateColor?
    private var link: CADisplayLink?
    private var loudness: Float = 0
    private var lastTick: CFTimeInterval = 0
    private var anchorX = maxWidth / 2
    private(set) var isPresented = false
    private var screensAsleep = false
    private var reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private static func scrollerStyle(for widgetTheme: WidgetTheme) -> TranscriptScroller.Style {
        TranscriptScroller.Style(
            axis: .horizontal, font: .systemFont(ofSize: 14.5), lineHeight: Self.lineHeight,
            past: WidgetTheme.nsColor(widgetTheme.chrome.captionPast),
            fresh: WidgetTheme.nsColor(widgetTheme.chrome.captionFresh),
            correction: WidgetTheme.nsColor(widgetTheme.chrome.captionCorrection),
            fadeLength: 30)
    }

    convenience init(center: LiveTranscriptCenter = .shared, theme: AppTheme = .prism) {
        self.init(center: center, widgetTheme: WidgetTheme.named(theme))
    }

    init(center: LiveTranscriptCenter = .shared, widgetTheme: WidgetTheme) {
        self.widgetTheme = widgetTheme
        scroller = TranscriptScroller(style: Self.scrollerStyle(for: widgetTheme), center: center)
        super.init(frame: NSRect(origin: .zero, size: Self.surfaceSize(isTimed: false)))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(shadowLayer)
        capsule.wantsLayer = true
        capsule.layer?.masksToBounds = true
        addSubview(capsule)
        grainLayer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        capsule.layer?.addSublayer(grainLayer)
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        capsule.layer?.addSublayer(glow)
        rim.type = .radial
        rim.zPosition = 1
        rim.locations = [0, 0.19, 0.6, 1]
        rimMask.borderWidth = 1.4
        rimMask.borderColor = .white
        rim.mask = rimMask
        capsule.layer?.addSublayer(rim)
        capsule.addSubview(scroller)
        applyThemeSurface()
        scroller.onContentSizeChange = { [weak self] _ in self?.layoutCapsule() }
        observeWorkspace()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    isolated deinit {
        link?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(handleScreensDidSleep),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(
            self, selector: #selector(handleScreensDidWake),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(handleDisplayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc func handleScreensDidSleep() {
        screensAsleep = true
        stopLink()
    }

    @objc func handleScreensDidWake() {
        screensAsleep = false
        visibilityChanged()
    }

    @objc private func handleDisplayOptionsChanged() {
        reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var isTimed: Bool { configuration.readout != nil }

    var capsuleFrame: CGRect {
        let width = Self.capsuleWidth(textWidth: scroller.contentSize.width, isTimed: isTimed)
        return CGRect(
            x: Self.capsuleOrigin(anchorX: anchorX, width: width), y: 0, width: width,
            height: Self.surfaceSize(isTimed: isTimed).height)
    }

    var displayedCapsuleFrame: CGRect {
        guard let layer = capsule.layer else { return capsule.frame }
        return (layer.presentation() ?? layer).frame
    }

    func present(_ configuration: Configuration, anchorX: CGFloat, from start: CGRect? = nil) {
        let opens = !isPresented
        self.configuration = configuration
        self.anchorX = anchorX
        isPresented = true
        setFrameSize(Self.surfaceSize(isTimed: isTimed))
        updateCounter()
        updateBadge()
        let resting = CGRect(
            x: Self.capsuleOrigin(anchorX: anchorX, width: Self.restingWidth), y: 0,
            width: Self.restingWidth, height: bounds.height)
        layoutCapsule(from: start ?? (opens ? resting : displayedCapsuleFrame))
    }

    func makeGhost() -> WidgetPanelGhost? {
        WidgetPanelGhost(of: capsule, in: capsule.bounds, anchor: .center)
    }

    func fade(_ ghost: WidgetPanelGhost) {
        ghost.fade(over: capsule, in: capsule.bounds)
    }

    var displayedTint: StateColor? {
        guard let rgb = displayedColors(of: glow)?.first?.components, rgb.count >= 3 else { return nil }
        return StateColor(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    func setTheme(_ next: WidgetTheme) {
        guard next != widgetTheme else { return }
        widgetTheme = next
        scroller.update(style: Self.scrollerStyle(for: next))
        applyThemeSurface()
        updateCounter()
        updateBadge()
        if let signalColor {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let target = colors(for: signalColor)
            glow.removeAnimation(forKey: Self.tintAnimationKey)
            rim.removeAnimation(forKey: Self.tintAnimationKey)
            glow.colors = target.glow
            rim.colors = target.rim
            light(level: CGFloat(loudness), phase: 0)
            CATransaction.commit()
        }
    }

    func setSignal(
        color: StateColor, level: (() -> Float)?, carryingTint: StateColor? = nil, resetTint: Bool = false
    ) {
        let lights = [rim, glow].map { light in (light, (light.presentation() ?? light).opacity) }
        self.level = level
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if resetTint {
            let target = colors(for: color)
            glow.removeAnimation(forKey: Self.tintAnimationKey)
            rim.removeAnimation(forKey: Self.tintAnimationKey)
            glow.colors = target.glow
            rim.colors = target.rim
            signalColor = color
        } else if signalColor != color || carryingTint != nil {
            let target = colors(for: color)
            let start = carryingTint.map(colors(for:))
            retint(glow, to: target.glow, from: start?.glow)
            retint(rim, to: target.rim, from: start?.rim)
            signalColor = color
        }
        light(level: CGFloat(loudness), phase: 0)
        if isPresented, !resetTint {
            for (light, opacity) in lights {
                light.fade(from: opacity, to: light.opacity)
            }
        }
        CATransaction.commit()
        startLinkIfNeeded()
    }

    private func applyThemeSurface() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let chrome = widgetTheme.chrome
        if widgetTheme.usesVibrancy {
            let bg = WidgetTheme.nsColor(chrome.emberSurface).cgColor
            shadowLayer.backgroundColor = bg
            shadowLayer.shadowColor = WidgetTheme.nsColor(chrome.captionShadow).cgColor
            shadowLayer.shadowOpacity = chrome.captionShadowOpacity
            shadowLayer.shadowRadius = 9
            shadowLayer.shadowOffset = CGSize(width: 0, height: -5)
            capsule.layer?.backgroundColor = bg
            capsule.layer?.borderWidth = 0
            capsule.layer?.borderColor = nil
            grainLayer.isHidden = true
        } else {
            let fill = WidgetTheme.nsColor(chrome.paperFill).cgColor
            shadowLayer.backgroundColor = fill
            shadowLayer.shadowColor = WidgetTheme.nsColor(chrome.captionShadow).cgColor
            shadowLayer.shadowOpacity = chrome.captionShadowOpacity
            shadowLayer.shadowRadius = 9
            shadowLayer.shadowOffset = CGSize(width: 0, height: -4)
            capsule.layer?.backgroundColor = fill
            if chrome.captionRim.opacity > 0 {
                capsule.layer?.borderColor = WidgetTheme.nsColor(chrome.captionRim).cgColor
                capsule.layer?.borderWidth = 1
            } else {
                capsule.layer?.borderColor = nil
                capsule.layer?.borderWidth = 0
            }
            grainLayer.backgroundColor = widgetTheme.grainPatternColor
            grainLayer.isHidden = false
        }
        CATransaction.commit()
    }

    private func colors(for color: StateColor) -> (glow: [CGColor], rim: [CGColor]) {
        let hot = color.nsColor
        if widgetTheme.usesVibrancy {
            let core = hot.blended(withFraction: 0.62, of: .white) ?? hot
            return (
                glow: [hot.cgColor, hot.withAlphaComponent(0).cgColor],
                rim: [
                    core.cgColor, hot.cgColor, hot.withAlphaComponent(0.38).cgColor,
                    hot.withAlphaComponent(0.15).cgColor,
                ]
            )
        }
        return (
            glow: [hot.cgColor, hot.withAlphaComponent(0).cgColor],
            rim: [
                hot.cgColor, hot.withAlphaComponent(0.72).cgColor, hot.withAlphaComponent(0.38).cgColor,
                hot.withAlphaComponent(0.22).cgColor,
            ]
        )
    }

    private func displayedColors(of light: CAGradientLayer) -> [CGColor]? {
        let pending = light.animation(forKey: Self.tintAnimationKey) as? CABasicAnimation
        return light.presentation()?.colors as? [CGColor] ?? pending?.fromValue as? [CGColor]
            ?? light.colors as? [CGColor]
    }

    private func retint(_ light: CAGradientLayer, to goal: [CGColor], from seed: [CGColor]?) {
        let start = seed ?? displayedColors(of: light)
        light.colors = goal
        light.removeAnimation(forKey: Self.tintAnimationKey)
        guard isPresented || seed != nil, let start, start != goal else { return }
        let animation = CABasicAnimation(keyPath: "colors")
        animation.fromValue = start
        animation.duration = WidgetMotionPace.tintDuration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 1.0 / 3, 1.0 / 3, 2.0 / 3, 1)
        light.add(animation, forKey: Self.tintAnimationKey)
    }

    func park() {
        isPresented = false
        level = nil
        loudness = 0
        stopLink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let name = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: name, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
        }
        visibilityChanged()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    var isAnimating: Bool { link != nil }

    private var isOnScreen: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && !screensAsleep
    }

    @objc private func visibilityChanged() {
        if isOnScreen { startLinkIfNeeded() } else { stopLink() }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    private func updateCounter() {
        guard let readout = configuration.readout else {
            if let counter {
                WidgetPanelGhost(of: counter, in: counter.bounds, anchor: .leading(0))?.fade(
                    over: capsule, in: counter.frame)
            }
            counter?.removeFromSuperview()
            counter = nil
            return
        }
        let counterTheme = widgetTheme.usesVibrancy ? widgetTheme.darkVariant : widgetTheme
        let chrome = counterTheme.chrome
        let content = WidgetTranscriptCounter(
            message: configuration.message, readout: readout, stop: configuration.stop,
            labelColor: WidgetTheme.color(chrome.captionLabel),
            timeColor: WidgetTheme.color(chrome.captionTitle),
            alertColor: WidgetTheme.color(chrome.alert),
            widgetTheme: counterTheme)
        let appearance = NSAppearance(named: counterTheme.isDark ? .darkAqua : .aqua)
        if let counter {
            counter.appearance = appearance
            counter.rootView = content
        } else {
            let view = NSHostingView(rootView: content)
            view.sizingOptions = []
            view.appearance = appearance
            capsule.addSubview(view)
            view.layer?.fade(from: 0, to: 1)
            counter = view
        }
    }

    private func updateBadge() {
        guard let badge = configuration.badge else {
            if let badgeView {
                WidgetPanelGhost(of: badgeView, in: badgeView.bounds, anchor: .center)?
                    .fade(over: self, in: badgeView.frame)
            }
            badgeView?.removeFromSuperview()
            badgeView = nil
            return
        }
        let content = WidgetQueueBadge(badge: badge, widgetTheme: widgetTheme)
        if let badgeView {
            badgeView.rootView = content
        } else {
            let view = NSHostingView(rootView: content)
            addSubview(view)
            view.layer?.fade(from: 0, to: 1)
            badgeView = view
        }
    }

    private func layoutCapsule(from start: CGRect? = nil) {
        guard isPresented else { return }
        let frame = capsuleFrame
        guard
            start != nil || capsule.frame != frame || scroller.frame.width != frame.width - Self.sidePadding * 2
        else { return }
        let animates = window != nil && !reducesMotion
        place(frame, from: animates ? start ?? displayedCapsuleFrame : frame)
    }

    private func place(_ frame: CGRect, from start: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = min(frame.height / 2, 21)
        for layer in [shadowLayer, capsule.layer, grainLayer, rim, rimMask].compactMap(\.self) {
            layer.cornerRadius = radius
        }
        move(capsule, from: start, to: frame)
        move(shadowLayer, from: start, to: frame)
        for layer in [grainLayer, rim, rimMask] {
            move(layer, from: CGRect(origin: .zero, size: start.size), to: CGRect(origin: .zero, size: frame.size))
        }
        move(glow, from: Self.glowFrame(in: start), to: Self.glowFrame(in: frame))
        rim.startPoint = CGPoint(x: 1, y: 0.5)
        rim.endPoint = CGPoint(x: 1 + 122 / frame.width, y: 2.05)
        if let badgeView {
            let size = badgeView.fittingSize
            move(badgeView, from: Self.badgeFrame(size, on: start), to: Self.badgeFrame(size, on: frame))
        }
        let textHeight = Self.lineHeight
        let textY = isTimed ? 12 : (frame.height - textHeight) / 2
        scroller.frame = CGRect(
            x: Self.sidePadding, y: textY, width: frame.width - Self.sidePadding * 2, height: textHeight)
        counter?.frame = CGRect(
            x: Self.sidePadding, y: frame.height - 36, width: frame.width - Self.sidePadding * 2 + 7, height: 28)
        CATransaction.commit()
    }

    private static func glowFrame(in capsule: CGRect) -> CGRect {
        CGRect(x: capsule.width - 41, y: capsule.height / 2 - 42, width: 84, height: 84)
    }

    private static func badgeFrame(_ size: CGSize, on capsule: CGRect) -> CGRect {
        let overhang = WidgetPanelGeometry.badgeOverhang
        return CGRect(
            x: capsule.maxX + overhang - size.width, y: capsule.maxY + overhang - size.height, width: size.width,
            height: size.height)
    }

    private func move(_ view: NSView, from start: CGRect, to frame: CGRect) {
        view.frame = frame
        if let layer = view.layer { animate(layer, from: start, to: layer.frame) }
    }

    private func move(_ layer: CALayer, from start: CGRect, to frame: CGRect) {
        layer.frame = frame
        animate(layer, from: start, to: frame)
    }

    private func animate(_ layer: CALayer, from start: CGRect, to end: CGRect) {
        guard start != end else {
            layer.removeAnimation(forKey: "caption.position")
            layer.removeAnimation(forKey: "caption.size")
            return
        }
        let anchor = layer.anchorPoint
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = CGPoint(x: start.minX + start.width * anchor.x, y: start.minY + start.height * anchor.y)
        let bounds = CABasicAnimation(keyPath: "bounds.size")
        bounds.fromValue = start.size
        for animation in [position, bounds] {
            animation.duration = Self.widthDuration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.17, 0.79, 0.25, 1)
        }
        layer.add(position, forKey: "caption.position")
        layer.add(bounds, forKey: "caption.size")
    }

    private func light(level: CGFloat, phase: CFTimeInterval) {
        let strength = self.level == nil ? Self.finalizingLevel : level
        if widgetTheme.usesVibrancy {
            rim.opacity = Float(0.53 + 0.47 * strength)
            glow.opacity = Float(0.15 + 0.69 * strength)
        } else {
            rim.opacity = Float(0.45 + 0.48 * strength)
            glow.opacity = Float(0.06 + 0.16 * strength)
        }
        let drift = reducesMotion ? 0 : CGFloat(sin(phase * 4.6)) * strength * 0.41
        rim.startPoint.y = 0.5 - drift
        rim.endPoint.y = 2.05 - drift
        glow.position.y = capsule.bounds.height * (0.5 - drift)
    }

    private func startLinkIfNeeded() {
        guard link == nil, isPresented, level != nil, isOnScreen else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTick = CACurrentMediaTime()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let level else {
            stopLink()
            return
        }
        let now = CACurrentMediaTime()
        loudness = WidgetVoiceSignal.envelope(
            current: loudness, target: WidgetVoiceSignal.normalizedMicrophone(level()), elapsed: now - lastTick)
        lastTick = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light(level: CGFloat(loudness), phase: now)
        CATransaction.commit()
    }
}

import AppKit
import SwiftUI

struct WidgetStageView: NSViewRepresentable {
    let model: StudioModel
    let look: WidgetFace.Look
    let zoom: CGFloat
    var onFit: (CGFloat) -> Void = { _ in }

    func makeNSView(context: Context) -> WidgetMount { WidgetMount(look: look, zoom: zoom, voice: model.voice) }

    func updateNSView(_ mount: WidgetMount, context: Context) {
        mount.onPress = { [weak model] in model?.press() }
        mount.onFit = onFit
        mount.render(look, zoom: zoom)
    }
}

final class WidgetMount: NSView {
    private static let margin: CGFloat = 24
    private static let longestStep = 1.0 / 30
    private static let zoomRate = 18.0
    private static let shadowRadius: CGFloat = 21

    var onPress: () -> Void = {}
    var onFit: (CGFloat) -> Void = { _ in }
    let face: WidgetFace

    private let canvas = NSView()
    private let shade = CALayer()
    private var look: WidgetFace.Look
    private var wantedZoom: CGFloat
    private var motion = WidgetPanelMotion()
    private var zoom = WidgetGlide(1)
    private var targetZoom: CGFloat = 1
    private var link: CADisplayLink?
    private var previousTimestamp: CFTimeInterval?
    private var refitPending = false
    private var isPlaced = false
    private var reportedFit: CGFloat = 0
    private var isSharpening = false
    private weak var pressedControl: WidgetInteractiveRegionView?
    private var textLink: CADisplayLink?

    init(look: WidgetFace.Look, zoom: CGFloat, voice: VoiceInput) {
        self.look = look
        wantedZoom = zoom
        face = WidgetFace(look: look, voice: voice)
        super.init(frame: .zero)
        wantsLayer = true
        canvas.wantsLayer = true
        canvas.layer?.masksToBounds = false
        shade.shadowColor = NSColor(srgbRed: 0.07, green: 0.06, blue: 0.11, alpha: 1).cgColor
        shade.shadowOpacity = 0.34
        shade.shadowRadius = 9
        shade.shadowOffset = CGSize(width: 0, height: -5)
        addSubview(canvas)
        canvas.layer?.addSublayer(shade)
        canvas.addSubview(face.interaction)
        face.interaction.onLeftClick = { [weak self] in self?.onPress() }
        face.onResize = { [weak self] in self?.scheduleRefit() }
        face.signal(look)
        _ = face.apply(look)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func render(_ next: WidgetFace.Look, zoom: CGFloat) {
        look = next
        face.signal(next)
        followText()
        let changes = face.needsUpdate(to: next)
        guard changes || zoom != wantedZoom else { return }
        pressedControl = nil
        wantedZoom = zoom
        let start = face.displayedShape(on: motion.frame)
        let ghost = changes ? face.apply(next) : nil
        settle(from: isPlaced ? start : nil)
        if let ghost { face.show(ghost) }
        blendWithinWindow(face.interaction)
    }

    override func layout() {
        super.layout()
        settle(from: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, zoom.value != 1, let superview, control(at: superview.convert(point, to: nil)) != nil
        else { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { pressedControl = control(at: event.locationInWindow) }

    override func mouseUp(with event: NSEvent) {
        let pressed = pressedControl
        pressedControl = nil
        if let pressed, control(at: event.locationInWindow) === pressed { pressed.activate?() }
    }

    private func control(at point: NSPoint) -> WidgetInteractiveRegionView? {
        face.controls.first { $0.bounds.contains($0.convert(point, from: nil)) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() }
        followText()
    }

    private func settle(from start: NSRect?) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let size = face.surfaceSize
        let outer = CGSize(
            width: size.width + face.overhang.size.width, height: size.height + face.overhang.size.height)
        let fits = min((bounds.width - 2 * Self.margin) / outer.width, (bounds.height - 2 * Self.margin) / outer.height)
        report(fits)
        targetZoom = min(wantedZoom, fits)
        face.magnify(targetZoom)
        let target = NSRect(
            x: -size.width / 2, y: -(size.height + face.overhang.top - face.overhang.bottom) / 2, width: size.width,
            height: size.height)
        if let start, !face.isShowingCaption, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            motion.jump(to: start)
            motion.head(to: target)
        } else {
            motion.jump(to: target)
        }
        if start == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { zoom.jump(to: targetZoom) }
        isPlaced = true
        place()
        face.presentCaption(on: motion.frame, anchorX: 0, from: start)
        if motion.isMoving || zoom.value != targetZoom { run() }
    }

    private func report(_ fit: CGFloat) {
        guard abs(fit - reportedFit) > 0.01 else { return }
        reportedFit = fit
        Task { [weak self] in self?.onFit(fit) }
    }

    private func place() {
        let scale = CGFloat(zoom.value)
        canvas.frame = bounds
        canvas.setBoundsSize(NSSize(width: bounds.width / scale, height: bounds.height / scale))
        canvas.setBoundsOrigin(NSPoint(x: -canvas.bounds.width / 2, y: -canvas.bounds.height / 2))
        face.interaction.frame = WidgetPanelGeometry.expand(motion.frame, by: face.outsets)
        face.fill()
        face.interaction.layoutSubtreeIfNeeded()
        blendWithinWindow(face.interaction)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.isHidden = face.isShowingCaption
        let radius = min(motion.frame.height / 2, Self.shadowRadius)
        sharpen()
        shade.shadowPath = CGPath(
            roundedRect: motion.frame.insetBy(dx: 1, dy: 1), cornerWidth: radius - 1, cornerHeight: radius - 1,
            transform: nil)
        CATransaction.commit()
    }

    private func followText() {
        let redraws = look.card?.readout != nil || look.card?.kind == .download
        guard redraws, window != nil else {
            textLink?.invalidate()
            textLink = nil
            return
        }
        guard textLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(sharpenText))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        textLink = link
    }

    @objc private func sharpenText() { face.sharpen(for: window?.backingScaleFactor ?? 2) }

    private func sharpen() {
        guard !isSharpening, window != nil else { return }
        isSharpening = true
        Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            isSharpening = false
            CATransaction.flush()
            sharpenText()
        }
    }

    private func blendWithinWindow(_ view: NSView) {
        if let material = view as? NSVisualEffectView { material.blendingMode = .withinWindow }
        for subview in view.subviews { blendWithinWindow(subview) }
    }

    private func scheduleRefit() {
        guard !refitPending else { return }
        refitPending = true
        Task { [weak self] in
            guard let self else { return }
            refitPending = false
            guard face.surfaceSize != motion.target.size else { return }
            settle(from: face.displayedShape(on: motion.frame))
        }
    }

    private func run() {
        guard link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stop() {
        link?.invalidate()
        link = nil
        previousTimestamp = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let elapsed = min(Self.longestStep, max(0, link.targetTimestamp - (previousTimestamp ?? link.timestamp)))
        previousTimestamp = link.targetTimestamp
        motion.advance(by: elapsed)
        zoom.follow(targetZoom, rate: Self.zoomRate, elapsed: elapsed)
        if abs(zoom.value - targetZoom) < 0.002 { zoom.jump(to: targetZoom) }
        place()
        if !motion.isMoving, zoom.value == targetZoom { stop() }
    }
}

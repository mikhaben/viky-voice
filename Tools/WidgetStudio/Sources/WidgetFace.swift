import AppKit
import SwiftUI

@MainActor
final class WidgetFace {
    @MainActor
    struct Look {
        let style: WidgetStyle
        let scene: WidgetScene
        let card: WidgetCard?
        var replays = 0

        var showsAnimation: Bool {
            !opensCaption && WidgetFace.showsAnimation(card: card, state: scene.state)
        }

        var opensCaption: Bool { style == .ember && card?.kind == .transcript }

        var label: String { card?.message ?? scene.title }
    }

    private struct Key: Equatable {
        let style: WidgetStyle
        let card: String?
        let face: String?
        let badge: WidgetBadge?
        let route: String?
        let showsAnimation: Bool
        let hasStop: Bool

        @MainActor
        init(_ look: Look) {
            style = look.style
            card = look.card?.renderIdentity
            face = look.card?.fadeIdentity
            badge = look.scene.badge
            route = look.scene.route
            showsAnimation = look.showsAnimation
            hasStop = look.card?.stop != nil
        }
    }

    private static let chromeEdge: CGFloat = 2

    let interaction = WidgetInteractionView()
    private(set) var overhang = WidgetPanelGeometry.Outsets()
    private(set) var outsets = WidgetPanelGeometry.Outsets()
    private(set) var isShowingCaption = false
    var onResize: () -> Void = {}

    private let voice: VoiceInput
    private let hosting: FirstMouseHostingView<StatusWidgetContent>
    private var lenses: [WidgetStyle: WidgetLens] = [:]
    private lazy var caption = EmberCaptionView()
    private var look: Look
    private var shown: Key?
    private var active: WidgetMotionView?
    private var activeState: WidgetVisualState?
    private var captionState: WidgetVisualState?
    private var keepsLeading = false
    private var density: CGFloat

    init(look: Look, voice: VoiceInput, density: CGFloat = 1) {
        self.look = look
        self.voice = voice
        self.density = density
        let lens = WidgetLens(style: look.style, density: density)
        lenses[look.style] = lens
        hosting = FirstMouseHostingView(rootView: StatusWidgetContent(style: look.style, componentView: lens))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = interaction.bounds
        interaction.addSubview(hosting)
        interaction.setAccessibilityElement(true)
        interaction.setAccessibilityRole(.group)
    }

    static func showsAnimation(card: WidgetCard?, state: WidgetVisualState) -> Bool {
        guard let card, !card.keepsAnimation else { return true }
        if card.kind == .approval || card.kind == .error { return false }
        return state != .idle && state != .paused && state != .cancelled
    }

    var surfaceSize: CGSize {
        let fitting = hosting.fittingSize
        return CGSize(
            width: fitting.width.rounded(.up) - outsets.size.width,
            height: fitting.height.rounded(.up) - outsets.size.height)
    }

    var motionView: WidgetMotionView? { active }

    func magnify(_ density: CGFloat) {
        self.density = density
        for lens in lenses.values { lens.density = density }
    }

    var controls: [WidgetInteractiveRegionView] {
        func regions(in view: NSView) -> [WidgetInteractiveRegionView] {
            if let region = view as? WidgetInteractiveRegionView { return [region] }
            return view.subviews.flatMap(regions)
        }
        func place(_ view: NSView) -> NSRect { view.convert(view.bounds, to: interaction) }
        return regions(in: interaction).sorted { first, second in
            let (first, second) = (place(first), place(second))
            let sharesRow = first.minY < second.maxY && second.minY < first.maxY
            return sharesRow ? first.minX < second.minX : first.minY > second.minY
        }
    }

    func fill() { hosting.frame = interaction.bounds }

    func sharpen(for backingScale: CGFloat) {
        if let layer = hosting.layer { sharpen(layer, to: backingScale * max(1, density)) }
    }

    private func sharpen(_ layer: CALayer, to scale: CGFloat) {
        if layer.contentsScale != scale, layer.contents != nil, drawsItself(layer) {
            layer.contentsScale = scale
            layer.setNeedsDisplay()
        }
        for sublayer in layer.sublayers ?? [] { sharpen(sublayer, to: scale) }
    }

    private func drawsItself(_ layer: CALayer) -> Bool {
        let draw = #selector(CALayer.draw(in:))
        return !(layer.delegate is NSView)
            && class_getMethodImplementation(type(of: layer), draw)
                != class_getMethodImplementation(CALayer.self, draw)
    }

    func needsUpdate(to next: Look) -> Bool { shown != Key(next) }

    func signal(_ next: Look) {
        let isReplay = next.replays != look.replays
        look = next
        interaction.setAccessibilityLabel(next.label)
        interaction.toolTip = next.label
        let captionTint = next.opensCaption && active?.motion.style == .ember ? active?.currentTint : nil
        let motionTint = next.style == .ember && isShowingCaption && next.showsAnimation ? caption.displayedTint : nil
        updateCaptionSignal(next, carryingTint: captionTint)
        guard next.showsAnimation else {
            active?.update(.parked)
            active = nil
            activeState = nil
            return
        }
        let view = lens(next.style).motionView
        if active !== view { active?.update(.parked) }
        if isReplay { view.update(WidgetAnimationInput(state: .idle)) }
        guard isReplay || active !== view || activeState != next.scene.state else { return }
        active = view
        activeState = next.scene.state
        view.update(
            WidgetAnimationInput(state: next.scene.state, levelProvider: level(for: next.scene.state)),
            carryingTint: motionTint)
    }

    func apply(_ next: Look) -> WidgetPanelGhost? {
        let key = Key(next)
        let previous = shown
        let opensCaption = next.opensCaption
        let ghost = previous.flatMap { makeGhost(of: $0, before: key, opensCaption: opensCaption) }
        shown = key
        let card = next.card
        keepsLeading =
            key.showsAnimation && previous?.showsAnimation == true
            && (card != nil || previous?.card != nil || keepsLeading)
        let compactWidth = card?.compactLabelWidth
        let width = next.style.widgetSize.width + (compactWidth ?? 0)
        overhang = WidgetPanelGeometry.outsets(
            surfaceWidth: card == nil || compactWidth != nil ? width : max(width, WidgetRouteTag.maxWidth),
            hasBadge: key.badge != nil, routeTagWidth: key.route.map(WidgetRouteTag.width))
        outsets = opensCaption ? overhang.covering(EmberCaptionView.bleed) : overhang
        hosting.rootView = StatusWidgetContent(
            style: next.style, componentView: lens(next.style), card: card, showsAnimation: key.showsAnimation,
            keepsLeading: keepsLeading, caption: opensCaption ? caption : nil, badge: key.badge,
            routeLabel: key.route, outsets: outsets, onResize: { [weak self] in self?.onResize() })
        isShowingCaption = opensCaption
        return ghost
    }

    func show(_ ghost: WidgetPanelGhost) {
        if isShowingCaption {
            caption.fade(ghost)
        } else {
            ghost.fade(over: interaction, in: WidgetPanelGeometry.contract(interaction.bounds, by: outsets))
        }
    }

    func presentCaption(on surface: NSRect, anchorX: CGFloat, from start: NSRect?) {
        guard isShowingCaption, let card = look.card else { return }
        caption.present(
            EmberCaptionView.Configuration(
                message: card.message, readout: card.readout, stop: card.stop, badge: look.scene.badge),
            anchorX: anchorX - surface.minX, from: start?.offsetBy(dx: -surface.minX, dy: -surface.minY))
    }

    func displayedShape(on surface: NSRect) -> NSRect {
        guard isShowingCaption else { return surface }
        CATransaction.flush()
        return caption.displayedCapsuleFrame.offsetBy(dx: surface.minX, dy: surface.minY)
    }

    func targetShape(on surface: NSRect, target: NSRect) -> NSRect {
        isShowingCaption ? caption.capsuleFrame.offsetBy(dx: surface.minX, dy: surface.minY) : target
    }

    private func lens(_ style: WidgetStyle) -> WidgetLens {
        if let lens = lenses[style] { return lens }
        let lens = WidgetLens(style: style, density: density)
        lenses[style] = lens
        return lens
    }

    private func level(for state: WidgetVisualState) -> (() -> Float)? {
        switch state {
        case .recording, .listening: { [voice] in voice.decibels }
        case .speaking: { [voice] in AudioLevelMath.normalizeLevel(voice.decibels) }
        default: nil
        }
    }

    private func updateCaptionSignal(_ next: Look, carryingTint: StateColor?) {
        guard next.opensCaption else {
            if captionState != nil { caption.park() }
            captionState = nil
            return
        }
        guard captionState != next.scene.state else { return }
        captionState = next.scene.state
        caption.setSignal(
            color: WidgetAnimationPalette.emberCapture, level: level(for: .recording), carryingTint: carryingTint)
    }

    private func makeGhost(of shown: Key, before next: Key, opensCaption: Bool) -> WidgetPanelGhost? {
        let switches = shown.style != next.style || isShowingCaption != opensCaption
        let keepsAnimation = shown.showsAnimation && next.showsAnimation
        let leaves = shown.face != nil && shown.face != next.face || shown.showsAnimation && !next.showsAnimation
        guard switches || leaves else { return nil }
        if isShowingCaption { return opensCaption ? nil : caption.makeGhost() }
        var surface = WidgetPanelGeometry.contract(interaction.bounds, by: outsets)
        let anchor: WidgetPanelGhost.Anchor
        if opensCaption {
            anchor = .fill(stretches: !shown.hasStop)
        } else {
            surface = surface.insetBy(dx: Self.chromeEdge, dy: Self.chromeEdge)
            let width = shown.style.widgetSize.width
            if !switches, keepsAnimation {
                surface.origin.x += width - Self.chromeEdge
                surface.size.width -= width - Self.chromeEdge
                anchor = .leading(width)
            } else {
                anchor = .center
            }
        }
        return WidgetPanelGhost(
            of: hosting, in: interaction.convert(surface, to: hosting), anchor: anchor,
            topInset: opensCaption ? 0 : Self.chromeEdge, showsMaterial: shown.style != .ember || shown.card != nil)
    }
}

final class WidgetLens: NSView {
    let motionView: WidgetMotionView
    var density: CGFloat {
        didSet { if density != oldValue { focus() } }
    }

    init(style: WidgetStyle, density: CGFloat) {
        let frame = NSRect(origin: .zero, size: style.widgetSize)
        motionView =
            switch style {
            case .fluid: FluidWidgetView(frame: frame)
            case .matrix: MatrixDotView(frame: frame)
            case .voiceBars: VoiceBarsWidgetView(frame: frame)
            case .voiceWave: VoiceWaveWidgetView(frame: frame)
            case .ember: EmberWidgetView(frame: frame)
            }
        self.density = density
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(motionView)
        focus()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        focus()
    }

    private func focus() {
        guard frame.width > 0, frame.height > 0 else { return }
        setBoundsSize(NSSize(width: frame.width * density, height: frame.height * density))
        motionView.frame = bounds
    }
}

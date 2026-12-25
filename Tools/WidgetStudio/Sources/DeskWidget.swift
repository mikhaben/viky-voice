import AppKit

@MainActor
final class DeskWidget {
    private static let clearance: CGFloat = 160

    private let model: StudioModel
    private let face: WidgetFace
    private let placement = WidgetPanelPlacement(screens: WidgetPanelPlacement.connectedScreens)
    private let panel: WidgetPanel
    private var style: WidgetStyle
    private var refitPending = false

    init(model: StudioModel) {
        self.model = model
        style = model.style
        let look = Self.look(of: model)
        let isFirstVisit =
            UserDefaults.standard.string(
                forKey: "NSWindow Frame \(WidgetPanelPlacement.positionName)") == nil
        face = WidgetFace(look: look, voice: model.voice)
        panel = WidgetPanel(
            frame: placement.restore(size: style.widgetSize), collectionBehavior: [.canJoinAllSpaces])
        placement.panel = panel
        face.interaction.frame = NSRect(origin: .zero, size: style.widgetSize)
        face.interaction.autoresizingMask = [.width, .height]
        panel.contentView = face.interaction
        face.interaction.onLeftClick = { [weak model] in model?.press() }
        face.interaction.onDragBegan = { [weak self] in self?.grab(at: $0) }
        face.interaction.onDragMoved = { [weak self] in self?.placement.drag(to: $0) }
        face.interaction.onDragEnded = { [weak self] in self?.drop() }
        face.onResize = { [weak self] in self?.scheduleRefit() }
        face.signal(look)
        _ = face.apply(look)
        layoutPanel(from: nil)
        if isFirstVisit { standClearOfViky() }
        face.interaction.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()
        observe()
    }

    func close() { panel.close() }

    private func standClearOfViky() {
        let start = NSPoint(x: placement.surface.midX, y: placement.surface.midY)
        grab(at: start)
        placement.drag(to: NSPoint(x: start.x, y: start.y - Self.clearance))
        drop()
    }

    private static func look(of model: StudioModel) -> WidgetFace.Look {
        WidgetFace.Look(
            widgetTheme: model.widgetTheme, style: model.style, scene: model.scene, card: model.card,
            replays: model.replays)
    }

    private func observe() {
        observeRecurring(owner: self) { owner in
            _ = owner.model.colors
            _ = owner.model.style
            _ = owner.model.scene
            _ = owner.model.card?.isExpanded
            _ = owner.model.replays
            _ = owner.model.isDark
        } onChange: { owner in
            owner.render()
        }
        panel.appearance = NSAppearance(named: model.isDark ? .darkAqua : .aqua)
    }

    private func render() {
        panel.appearance = NSAppearance(named: model.isDark ? .darkAqua : .aqua)
        if style != model.style {
            style = model.style
            placement.restyle(size: style.widgetSize)
        }
        let look = Self.look(of: model)
        face.signal(look)
        guard face.needsUpdate(to: look) else { return }
        let start = face.displayedShape(on: placement.surface)
        let ghost = face.apply(look)
        layoutPanel(from: start)
        if let ghost { face.show(ghost) }
    }

    private func layoutPanel(from start: NSRect?) {
        panel.hasShadow = !face.isShowingCaption
        placement.place(
            face.surfaceSize, overhang: face.overhang, outsets: face.outsets, from: face.isShowingCaption ? nil : start)
        face.presentCaption(on: placement.surface, anchorX: placement.parkedBase.midX, from: start)
    }

    private func scheduleRefit() {
        guard !refitPending else { return }
        refitPending = true
        Task { [weak self] in
            guard let self else { return }
            refitPending = false
            guard face.surfaceSize != placement.target.size else { return }
            layoutPanel(from: placement.isMoving ? face.displayedShape(on: placement.surface) : nil)
        }
    }

    private func grab(at point: NSPoint) {
        let shape = face.displayedShape(on: placement.surface)
        placement.grab(shape, at: point)
        layoutPanel(from: shape)
    }

    private func drop() {
        let shape = face.displayedShape(on: placement.surface)
        placement.drop(face.targetShape(on: placement.surface, target: placement.target))
        layoutPanel(from: shape)
    }
}

import AppKit

@MainActor
final class WidgetPanelPlacement: NSObject {
    struct Screen {
        let frame: NSRect
        let visible: NSRect

        var parking: NSRect {
            NSRect(x: visible.minX, y: frame.minY, width: visible.width, height: visible.maxY - frame.minY)
        }
    }

    static let positionName = "com.vikyvoice.widget.position"
    private static let longestStep = 1.0 / 30

    var panel: WidgetPanel?
    var onSettled: (() -> Void)?

    private let screens: @MainActor () -> [Screen]
    private var base = NSRect.zero
    private var size = CGSize.zero
    private var overhang = WidgetPanelGeometry.Outsets()
    private var outsets = WidgetPanelGeometry.Outsets()
    private var motion = WidgetPanelMotion()
    private var pointer: NSPoint?
    private var link: CADisplayLink?
    private var previousTimestamp: CFTimeInterval?

    init(screens: @escaping @MainActor () -> [Screen]) {
        self.screens = screens
        super.init()
    }

    static func connectedScreens() -> [Screen] {
        NSScreen.screens.map { Screen(frame: $0.frame, visible: $0.visibleFrame) }
    }

    var surface: NSRect { motion.frame }
    var target: NSRect { motion.target }
    var isMoving: Bool { motion.isMoving }
    var isDragging: Bool { pointer != nil }
    var fittedSize: CGSize { CGSize(width: size.width + outsets.size.width, height: size.height + outsets.size.height) }

    var parkedBase: NSRect {
        guard !isDragging, parkingFrame(for: base) == nil, let primary = screens().first?.visible else { return base }
        return WidgetPanelGeometry.defaultBase(size: base.size, visible: primary)
    }

    func restore(size: CGSize) -> NSRect {
        if let saved = Self.savedBase() {
            base = WidgetPanelGeometry.recentre(saved, size: size)
        } else if let primary = screens().first?.visible {
            base = WidgetPanelGeometry.defaultBase(size: size, visible: primary)
        } else {
            base = NSRect(origin: .zero, size: size)
        }
        motion.jump(to: parkedBase)
        return parkedBase
    }

    func restyle(size: CGSize) {
        base = WidgetPanelGeometry.recentre(base, size: size)
        persist()
    }

    func place(
        _ size: CGSize, overhang: WidgetPanelGeometry.Outsets, outsets: WidgetPanelGeometry.Outsets,
        from start: NSRect?
    ) {
        self.size = size
        self.overhang = overhang
        self.outsets = outsets
        let target = restingSurface
        guard let start, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            motion.jump(to: target)
            finish()
            return
        }
        if start != motion.frame { motion.jump(to: start) }
        motion.head(to: target)
        apply()
        if isMoving { run() } else { finish() }
    }

    func grab(_ shape: NSRect, at point: NSPoint) {
        base = WidgetPanelGeometry.base(under: shape, size: base.size, visible: nil)
        pointer = point
    }

    func drag(to point: NSPoint) {
        guard let pointer else { return }
        let offset = CGVector(dx: point.x - pointer.x, dy: point.y - pointer.y)
        self.pointer = point
        base = base.offsetBy(dx: offset.dx, dy: offset.dy)
        motion.translate(by: offset)
        apply()
    }

    func drop(_ shape: NSRect) {
        guard isDragging else { return }
        pointer = nil
        let parking = parkingFrame(for: shape)
        let settled = parking.map { WidgetPanelGeometry.clamp(shape, with: overhang, to: $0) } ?? shape
        base = WidgetPanelGeometry.base(under: settled, size: base.size, visible: parking)
        persist()
    }

    private var restingSurface: NSRect {
        let base = parkedBase
        guard let pointer else {
            return WidgetPanelGeometry.surfaceFrame(
                base: base, size: size, outsets: overhang, visible: parkingFrame(for: base))
        }
        return WidgetPanelGeometry.reach(
            WidgetPanelGeometry.surfaceFrame(base: base, size: size, outsets: overhang, visible: nil), to: pointer)
    }

    private func parkingFrame(for frame: NSRect) -> NSRect? {
        let screens = screens()
        let holder = WidgetPanelGeometry.visibleFrame(for: frame, screens: screens.map(\.frame))
        return screens.first { $0.frame == holder }?.parking
    }

    private func apply() {
        guard let panel else { return }
        let frame = WidgetPanelGeometry.aligned(WidgetPanelGeometry.expand(motion.frame, by: outsets))
        guard panel.frame != frame else { return }
        if panel.frame.size == frame.size {
            panel.setFrameOrigin(frame.origin)
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func run() {
        guard link == nil else { return }
        guard let screen = panel?.screen ?? NSScreen.screens.first else {
            motion.jump(to: motion.target)
            finish()
            return
        }
        let link = screen.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let elapsed = link.targetTimestamp - (previousTimestamp ?? link.timestamp)
        previousTimestamp = link.targetTimestamp
        motion.advance(by: min(Self.longestStep, max(0, elapsed)))
        if isMoving { apply() } else { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        previousTimestamp = nil
        apply()
        onSettled?()
        Task { @MainActor [weak self] in self?.panel?.invalidateShadow() }
    }

    private func persist() {
        NSWindow(contentRect: base, styleMask: .borderless, backing: .buffered, defer: true)
            .saveFrame(usingName: Self.positionName)
    }

    private static func savedBase() -> NSRect? {
        let numbers = UserDefaults.standard.string(forKey: "NSWindow Frame \(positionName)")?
            .split(separator: " ").prefix(4).compactMap { Double($0) }
        guard let numbers, numbers.count == 4 else { return nil }
        return NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

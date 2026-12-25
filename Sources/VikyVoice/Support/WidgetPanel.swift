import AppKit
import SwiftUI

final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect, collectionBehavior behavior: NSWindow.CollectionBehavior) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        worksWhenModal = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        allowsToolTipsWhenApplicationIsInactive = true
        level = .screenSaver
        collectionBehavior = behavior
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            (contentView as? WidgetInteractionView)?.admitPress(at: event.timestamp)
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        (contentView as? WidgetInteractionView)?.releasePress()
        super.orderOut(sender)
    }
}

final class WidgetInteractionView: NSView {
    var onPressBegan: (() -> Void)?
    var onLeftClick: (() -> Void)?
    var onDragBegan: ((NSPoint) -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?
    var contextMenu: NSMenu?
    var controlsReadyAt: TimeInterval = 0

    private enum Press {
        case held(NSPoint, clicks: Bool)
        case dragging
    }

    private var press: Press?
    private var controlsTakePress = true
    private static let dragThreshold: CGFloat = 3

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return controlsTakePress && isControl(at: local) ? super.hitTest(point) : self
    }

    func admitPress(at time: TimeInterval) {
        controlsTakePress = time >= controlsReadyAt
    }

    func isControl(at point: NSPoint) -> Bool {
        descendant(of: self, containing: point) { $0 is WidgetInteractiveRegionView } != nil
    }

    override func mouseDown(with event: NSEvent) {
        releasePress()
        let clicks = !isControl(at: convert(event.locationInWindow, from: nil))
        press = .held(event.screenPoint, clicks: clicks)
        if clicks { onPressBegan?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = event.screenPoint
        if case .held(let start, _) = press {
            guard hypot(point.x - start.x, point.y - start.y) > Self.dragThreshold else { return }
            self.press = .dragging
            onDragBegan?(start)
        }
        onDragMoved?(point)
    }

    override func mouseUp(with event: NSEvent) {
        if case .held(_, let clicks) = press {
            press = nil
            if clicks { onLeftClick?() }
        } else {
            releasePress()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        releasePress()
        guard let contextMenu else { return }
        NSMenu.popUpContextMenu(contextMenu, with: event, for: self)
    }

    func releasePress() {
        let released = press
        press = nil
        if case .dragging = released { onDragEnded?() }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        descendant(of: self, containing: point) { $0 is TranscriptScroller || $0 is NSScrollView }?
            .scrollWheel(with: event)
    }

    private func descendant(
        of view: NSView, containing point: NSPoint, where matches: (NSView) -> Bool
    ) -> NSView? {
        for subview in view.subviews.reversed() where !subview.isHidden {
            if let match = descendant(of: subview, containing: point, where: matches) { return match }
            if matches(subview), subview.convert(subview.bounds, to: self).contains(point) { return subview }
        }
        return nil
    }
}

extension NSEvent {
    @MainActor
    fileprivate var screenPoint: NSPoint {
        guard let location = cgEvent?.location, let primary = NSScreen.screens.first else {
            return NSEvent.mouseLocation
        }
        return NSPoint(x: location.x, y: primary.frame.maxY - location.y)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var onEffectiveAppearanceChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?()
    }
}

final class WidgetAnimationHostView: NSView {
    private(set) var mountedComponent: NSView?

    func mount(_ component: NSView) {
        guard mountedComponent !== component || component.superview !== self else {
            component.frame = bounds
            return
        }
        let replaces = mountedComponent != nil && mountedComponent !== component
        mountedComponent?.removeFromSuperview()
        component.removeFromSuperview()
        component.frame = bounds
        component.autoresizingMask = [.width, .height]
        addSubview(component)
        mountedComponent = component
        if replaces { component.layer?.fade(from: 0, to: 1) }
    }

    override func layout() {
        super.layout()
        mountedComponent?.frame = bounds
    }
}

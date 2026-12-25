import AppKit
import SwiftUI

struct VisualEffectBackground: NSViewRepresentable {
    var radius: CGFloat

    final class Coordinator {
        var lastRadius: CGFloat?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.cornerMask(radius: radius)
        context.coordinator.lastRadius = radius
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        guard context.coordinator.lastRadius != radius else { return }
        context.coordinator.lastRadius = radius
        nsView.maskImage = Self.cornerMask(radius: radius)
        nsView.window?.invalidateShadow()
    }

    @MainActor private static var maskCache: [CGFloat: NSImage] = [:]

    @MainActor private static func cornerMask(radius r: CGFloat) -> NSImage {
        let key = (r * 2).rounded() / 2
        if let cached = maskCache[key] { return cached }
        let side = max(r, 0.5)
        let img = NSImage(size: NSSize(width: side * 2 + 1, height: side * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: side, bottom: r, right: side)
        img.resizingMode = .stretch
        maskCache[key] = img
        return img
    }
}

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

extension View {
    func pointerOnHover(onHover: ((Bool) -> Void)? = nil) -> some View {
        modifier(PointerOnHoverModifier(onHover: onHover))
    }
}

private struct PointerOnHoverModifier: ViewModifier {
    let onHover: ((Bool) -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        let target = content.pointerStyle(isEnabled ? .link : nil)
        if let onHover {
            target
                .onHover { hovering = $0 }
                .onChange(of: isEnabled && hovering) { _, highlighted in onHover(highlighted) }
                .onDisappear {
                    if isEnabled && hovering { onHover(false) }
                    hovering = false
                }
        } else {
            target
        }
    }
}

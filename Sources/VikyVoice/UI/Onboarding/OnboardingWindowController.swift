import AppKit
import SwiftUI

/// Owns the first-run onboarding window: a centered, fixed-size borderless glass window (the rounded
/// glass shape comes from `.glassChrome` on the SwiftUI content, same idiom as `WindowManager`). The
/// app is `.accessory`, so presenting explicitly promotes to `.regular` and activates — otherwise the
/// window can't come forward on its own. A fresh model is built on each present, so replaying the tour
/// from Settings restarts at the welcome step.
@MainActor
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()

    private var window: OnboardingWindow?

    private init() {}

    func present() {
        if let window {
            activate(window)
            return
        }
        let model = OnboardingModel(onFinish: { [weak self] in self?.close() })
        let w = OnboardingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear  // transparent rect; the rounded SwiftUI glass defines the visible shape
        w.hasShadow = true
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.onCancel = { [weak self] in self?.close() }  // Escape closes only the tour, not the main window
        w.contentView = NSHostingView(rootView: OnboardingView(model: model, onClose: { [weak self] in self?.close() }))
        w.center()
        window = w
        activate(w)
    }

    var isWindowVisible: Bool { window?.isVisible ?? false }

    /// Hides and drops the window. Only demotes back to `.accessory` when the main window doesn't
    /// still need the Dock presence. Checking all of `NSApp.windows` would NEVER demote — the
    /// status item's bar window and the always-on widget panel are always "visible".
    func close() {
        // Detach the hierarchy first so the widget-preview components see `window == nil` and
        // invalidate their display links (a straight dealloc skips that teardown and leaks them).
        window?.contentView = nil
        window?.orderOut(nil)
        window = nil
        if !WindowManager.shared.isWindowVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func activate(_ w: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/// Borderless glass window for the tour: becomes key AND main so the try-it text field and
/// `ShortcutRecorder` behave like a normal focused window; Escape routes to `onCancel` (set by the
/// controller) rather than the shared `WindowManager.close()` path that `GlassWindow` hardcodes.
final class OnboardingWindow: NSWindow {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

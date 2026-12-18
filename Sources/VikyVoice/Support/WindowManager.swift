import AppKit
import Observation
import SwiftUI

/// Owns the unified window: a borderless, transparent, shadowed `NSWindow` whose rounded SwiftUI glass
/// (`glassChrome`) defines the visible shape. A titled `Window` scene — even with `.hiddenTitleBar` and every
/// button hidden — still has AppKit draw its own frame (a rounded border + title-bar strip) behind the glass;
/// borderless is the only styleMask that stops that draw entirely. Created lazily on first `show()`, then
/// reused across opens while its hosted content is unmounted on close, so SwiftUI tasks and lifecycle
/// hooks end without losing the user's drag position, size, or selected pane. Ported from mac-utils/Hivemind's `GlassWindow` pattern (`Windows/WindowManager.swift` in
/// both).
///
/// Diverges from that pattern in two ways: this window is `.resizable` (the Recordings/Transformations lists
/// want more room; their Settings windows are fixed-size), and it becomes both key AND main — their Settings
/// window is a satellite of an always-`.accessory` app, while this window doubles as the whole app's
/// Dock-visible, Cmd-Tab-able surface while open, so it needs full main-window semantics.
@MainActor
@Observable
final class WindowManager {
    static let shared = WindowManager()

    private var appState: AppState?
    private var window: GlassWindow?
    private var hostingView: NSHostingView<MainWindowView>?

    /// The pane a deep-link (e.g. a card's "Fix in Settings") wants selected once the window is
    /// up. `MainWindowView` consumes and clears it — `nil` means no pending request, not "select
    /// the default pane."
    private(set) var requestedPane: Pane?
    private(set) var requestedMeetingID: UUID?
    private(set) var highlightedSetting: SettingFocus?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    private static let highlightDuration: Duration = .milliseconds(2_450)

    private init() {}

    func configure(appState: AppState) {
        self.appState = appState
    }

    /// Returns the pending requested pane and clears it, so a deep-link is applied exactly once.
    func consumeRequestedPane() -> Pane? {
        defer { requestedPane = nil }
        return requestedPane
    }

    func consumeRequestedMeetingID() -> UUID? {
        defer { requestedMeetingID = nil }
        return requestedMeetingID
    }

    func highlight(_ setting: SettingFocus?) {
        highlightTask?.cancel()
        highlightedSetting = setting
        guard setting != nil else { return }
        highlightTask = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.highlightDuration)) != nil else { return }
            self?.highlightedSetting = nil
        }
    }

    func show(meeting id: UUID) {
        requestedMeetingID = id
        show(pane: .meetings)
    }

    func startMeetingRecording(_ coordinator: MeetingCoordinator?) {
        coordinator?.requestRecording { show(pane: .meetings) }
    }

    func show(pane: Pane? = nil, focus: SettingFocus? = nil) {
        if let pane {
            requestedPane = pane
        }
        highlight(focus)
        if let window {
            if window.contentView == nil, let hostingView {
                window.contentView = hostingView
            }
            present(window)
            return
        }
        guard let appState else { return }
        let w = GlassWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 750),
            styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear  // transparent rect; the rounded SwiftUI glass defines the visible shape
        w.hasShadow = true
        w.isMovableByWindowBackground = false  // drag only by the header strip (WindowDragHandle)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 610)  // AppKit-level floor to match MainWindowView's SwiftUI minimum
        let hostingView = NSHostingView(rootView: MainWindowView(appState: appState))
        self.hostingView = hostingView
        w.contentView = hostingView
        w.center()  // first open only; re-shows preserve the user's drag/resize
        window = w
        present(w)
    }

    var isWindowVisible: Bool { window?.isVisible ?? false }

    /// Unmounts the hosted content, hides the window, and returns the app to accessory (no Dock icon /
    /// Cmd-Tab entry) — unless the onboarding tour is still on screen and needs the Dock presence kept.
    /// The hosting view stays retained so `MainWindowView`'s selected pane survives the next show.
    /// The single close path — the header's close button and Escape (`GlassWindow.cancelOperation`) both
    /// route here.
    func close() {
        appState?.meetingCoordinator?.cancelStart()
        window?.contentView = nil
        window?.orderOut(nil)
        if !OnboardingWindowController.shared.isWindowVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func present(_ w: NSWindow) {
        NSApp.setActivationPolicy(.regular)  // Dock icon + Cmd-Tab entry while the window is open
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/// A borderless glass window: becomes key AND main so text fields and shortcut capture behave
/// like a normal focused window, and closes (via `WindowManager.close()`, not `NSWindow.close()`) on Escape.
final class GlassWindow: NSWindow {
    override init(
        contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { WindowManager.shared.close() }
}

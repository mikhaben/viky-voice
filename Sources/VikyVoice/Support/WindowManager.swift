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
    @ObservationIgnored private var savedFrame: NSRect?
    @ObservationIgnored private var savedPane: Pane = .recordings
    @ObservationIgnored private var savedSearchTextByPane: [Pane: String] = [:]
    @ObservationIgnored private var savedScrollOffsetY: CGFloat?
    @ObservationIgnored private var savedTranscriptSearchText = ""
    @ObservationIgnored private var savedTranscriptSearchMeetingID: UUID?
    @ObservationIgnored var savedExpandedRecordingPartIDs: Set<UUID> = []
    @ObservationIgnored var savedRememberedSpeakersExpanded = false
    @ObservationIgnored var savedHFAddExpanded = false
    @ObservationIgnored var savedHFAddLinkText = ""
    @ObservationIgnored private let defaultsOverride: UserDefaults?
    @ObservationIgnored private let keychainBackend: (any KeychainBackend)?
    @ObservationIgnored private let presentHandler: (@MainActor (GlassWindow) -> Void)?
    @ObservationIgnored private let closePolicyHandler: (@MainActor () -> Void)?

    /// The pane a deep-link (e.g. a card's "Fix in Settings") wants selected once the window is
    /// up. `MainWindowView` consumes and clears it — `nil` means no pending request, not "select
    /// the default pane."
    private(set) var requestedPane: Pane?
    private(set) var requestedMeetingID: UUID?
    private(set) var highlightedSetting: SettingFocus?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    private static let highlightDuration: Duration = .milliseconds(2_450)
    static let defaultSize = NSSize(width: 940, height: 750)
    static let minimumSize = NSSize(width: 720, height: 610)

    private init() {
        self.defaultsOverride = nil
        self.keychainBackend = nil
        self.presentHandler = nil
        self.closePolicyHandler = nil
    }

    init(
        defaults: UserDefaults? = nil,
        keychainBackend: (any KeychainBackend)? = nil,
        presentWindow: (@MainActor (GlassWindow) -> Void)? = nil,
        onCloseWindow: (@MainActor () -> Void)? = nil
    ) {
        self.defaultsOverride = defaults
        self.keychainBackend = keychainBackend
        self.presentHandler = presentWindow
        self.closePolicyHandler = onCloseWindow
    }

    static func makeWindow(
        frame: NSRect = NSRect(origin: .zero, size: defaultSize),
        owner: WindowManager? = nil
    ) -> GlassWindow {
        let w = GlassWindow(
            contentRect: frame,
            styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear  // transparent rect; the rounded SwiftUI glass defines the visible shape
        w.hasShadow = true
        w.isMovableByWindowBackground = false  // drag only by the header strip (WindowDragHandle)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 610)  // AppKit-level floor to match MainWindowView's SwiftUI minimum
        w.contentMinSize = minimumSize
        w.owner = owner
        return w
    }

    static func makeHostingView<Content: View>(rootView: Content) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: rootView)
        view.sizingOptions = []
        return view
    }

    var activeWindowForTesting: GlassWindow? { window }

    func recordSelectedPane(_ pane: Pane) {
        if savedPane != pane {
            savedScrollOffsetY = nil
        }
        savedPane = pane
    }

    func consumeSavedScrollOffsetY() -> CGFloat? {
        defer { savedScrollOffsetY = nil }
        return savedScrollOffsetY
    }

    func savedSearchText(for pane: Pane) -> String {
        savedSearchTextByPane[pane] ?? ""
    }

    func setSavedSearchText(_ text: String, for pane: Pane) {
        if text.isEmpty {
            savedSearchTextByPane.removeValue(forKey: pane)
        } else {
            savedSearchTextByPane[pane] = text
        }
    }

    func savedTranscriptSearchText(for meetingID: UUID) -> String {
        savedTranscriptSearchMeetingID == meetingID ? savedTranscriptSearchText : ""
    }

    func setSavedTranscriptSearchText(_ text: String, for meetingID: UUID) {
        if text.isEmpty {
            if savedTranscriptSearchMeetingID == meetingID {
                savedTranscriptSearchText = ""
                savedTranscriptSearchMeetingID = nil
            }
        } else {
            savedTranscriptSearchText = text
            savedTranscriptSearchMeetingID = meetingID
        }
    }

    func clearSavedTranscriptSearchText() {
        savedTranscriptSearchText = ""
        savedTranscriptSearchMeetingID = nil
    }

    func clearLeaveState(for pane: Pane) {
        savedSearchTextByPane.removeValue(forKey: pane)
        switch pane {
        case .recordings:
            savedExpandedRecordingPartIDs.removeAll()
        case .meetings:
            clearSavedTranscriptSearchText()
        case .meetingSettings:
            savedRememberedSpeakersExpanded = false
        case .transcription:
            savedHFAddExpanded = false
            savedHFAddLinkText = ""
        default:
            break
        }
    }

    static func restorableFrame(for savedFrame: NSRect, screens: [NSRect]) -> NSRect? {
        let minOverlap: CGFloat = 80
        let visible = screens.contains { screen in
            let intersection = screen.intersection(savedFrame)
            return !intersection.isNull && intersection.width >= minOverlap && intersection.height >= minOverlap
        }
        return visible ? savedFrame : nil
    }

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
        let requested = consumeRequestedPane()
        let initialPane = requested ?? savedPane
        if initialPane != savedPane || focus != nil {
            savedScrollOffsetY = nil
        }
        savedPane = initialPane
        let w = Self.makeWindow(owner: self)
        let hostingView = Self.makeHostingView(
            rootView: MainWindowView(
                appState: appState,
                initialPane: initialPane,
                windowManager: self,
                keychainBackend: keychainBackend,
                defaults: defaultsOverride ?? SettingsPreferences.defaults
            )
        )
        self.hostingView = hostingView
        w.contentView = hostingView
        place(w)
        window = w
        present(w)
    }

    var isWindowVisible: Bool { window?.isVisible ?? false }
    var visiblePane: Pane? { isWindowVisible ? savedPane : nil }

    func place(_ target: NSWindow) {
        if let window, window.isVisible {
            target.setFrame(window.frame, display: false)
            return
        }
        target.center()
        if let savedFrame,
            let restored = Self.restorableFrame(for: savedFrame, screens: NSScreen.screens.map(\.visibleFrame))
        {
            target.setFrame(restored, display: false)
        }
    }

    func rememberFrame(_ frame: NSRect) { savedFrame = frame }

    /// Unmounts the hosted content, hides the window, and returns the app to accessory (no Dock icon /
    /// Cmd-Tab entry) — unless the onboarding tour is still on screen and needs the Dock presence kept.
    /// The hosting view stays retained so `MainWindowView`'s selected pane survives the next show.
    /// The single close path — the header's close button and Escape (`GlassWindow.cancelOperation`) both
    /// route here.
    func close() {
        appState?.meetingCoordinator?.cancelStart()
        if let window {
            savedFrame = window.frame
            savedScrollOffsetY = Self.currentContentScrollOffsetY(in: window.contentView)
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        hostingView = nil
        window = nil
        WidgetStylePreviewCache.shared.releaseMetalResources()
        if let closePolicyHandler {
            closePolicyHandler()
            return
        }
        if !WelcomeWindowController.shared.isWindowVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private static func currentContentScrollOffsetY(in root: NSView?) -> CGFloat? {
        guard let root else { return nil }
        var scrolls: [NSScrollView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            if let scroll = view as? NSScrollView, scroll.frame.width > 300 {
                scrolls.append(scroll)
            }
            stack.append(contentsOf: view.subviews)
        }
        guard
            let target = scrolls.max(by: { lhs, rhs in
                let leftTravel = (lhs.documentView?.frame.height ?? 0) - lhs.contentView.bounds.height
                let rightTravel = (rhs.documentView?.frame.height ?? 0) - rhs.contentView.bounds.height
                return leftTravel < rightTravel
            })
        else { return nil }
        let offset = target.contentView.bounds.minY
        return offset > 0.5 ? offset : nil
    }

    private func present(_ w: GlassWindow) {
        if let presentHandler {
            presentHandler(w)
            return
        }
        NSApp.setActivationPolicy(.regular)  // Dock icon + Cmd-Tab entry while the window is open
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.invalidateShadow()
    }
}

/// A borderless glass window: becomes key AND main so text fields and shortcut capture behave
/// like a normal focused window, and closes (via `WindowManager.close()`, not `NSWindow.close()`) on Escape.
final class GlassWindow: NSWindow {
    private let shadowDelegate = ShadowSyncDelegate()
    weak var owner: WindowManager?
    var onCancel: (() -> Void)?

    override init(
        contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        acceptsMouseMovedEvents = true
        delegate = shadowDelegate
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { (owner ?? .shared).close() }
    }
}

private final class ShadowSyncDelegate: NSObject, NSWindowDelegate {
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, sender.minSize.width),
            height: max(frameSize.height, sender.minSize.height)
        )
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        (notification.object as? NSWindow)?.invalidateShadow()
    }
}

import AppKit
import SwiftUI

/// The floating live-transcript window. It opens when a meeting starts (Settings → Meetings → "Show
/// live transcript window"), floats above other apps on every Space without activating Viky, and
/// stays on the final transcript after the meeting until the user closes it. Closing it never
/// stops the meeting; the menu bar and the widget's right-click menu reopen it.
@MainActor
final class MeetingLiveWindowController: NSObject, NSWindowDelegate {
    static let frameAutosaveName = "MeetingLiveWindow"
    static let defaultContentSize = NSSize(width: 432, height: 550)
    static let minimumContentSize = NSSize(width: 320, height: 280)
    /// The widget's screen margin, so the two floating surfaces share one inset.
    private static let screenMargin: CGFloat = 16

    private let coordinator: MeetingCoordinator
    private let speakers: MeetingSpeakerStore
    private let defaults: UserDefaults
    private let orderFront: @MainActor (NSPanel) -> Void
    private let makeKey: @MainActor (NSPanel) -> Void
    private var panel: MeetingLivePanel?

    init(
        coordinator: MeetingCoordinator,
        speakers: MeetingSpeakerStore,
        defaults: UserDefaults = .standard,
        orderFront: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() },
        makeKey: @escaping @MainActor (NSPanel) -> Void = { $0.makeKey() }
    ) {
        self.coordinator = coordinator
        self.speakers = speakers
        self.defaults = defaults
        self.orderFront = orderFront
        self.makeKey = makeKey
        super.init()
        coordinator.onMeetingStarted = { [weak self] in self?.meetingStarted() }
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// The menus offer the window while a meeting records or its transcript is still on hand.
    var hasTranscript: Bool { coordinator.isActive || !coordinator.liveTranscript.isEmpty }

    /// Never `makeKeyAndOrderFront`: showing the window must not take focus from the call.
    func show() {
        let panel = self.panel ?? makeHostingPanel()
        self.panel = panel
        if Self.visibleScreenFrame(intersecting: panel.frame) == nil {
            panel.setFrame(Self.defaultFrame(), display: false)
        }
        orderFront(panel)
        panel.invalidateShadow()
    }

    func close() {
        panel?.close()
    }

    /// A nonactivating panel takes keystrokes only once it is key. Making it key does not activate
    /// Viky, so the call app stays frontmost while the user types a speaker's name.
    func prepareForTyping() {
        guard let panel else { return }
        makeKey(panel)
    }

    func windowDidResize(_ notification: Notification) {
        panel?.invalidateShadow()
    }

    private func meetingStarted() {
        guard defaults.setting(SettingsKeys.meetingLiveWindow, default: SettingsDefaults.meetingLiveWindow) else {
            return
        }
        show()
    }

    private func makeHostingPanel() -> MeetingLivePanel {
        let panel = Self.makePanel()
        let view = MeetingLiveView(
            coordinator: coordinator, speakers: speakers, models: .shared,
            onClose: { [weak self] in self?.close() },
            onWillEditText: { [weak self] in self?.prepareForTyping() })
        let hostingView = FirstMouseHostingView(rootView: view)
        // The user sizes the window; the view's ideal size must not fight the resize.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.delegate = self
        panel.onCopyTranscript = { [weak self] in self?.copyTranscript() }
        return panel
    }

    private func copyTranscript() {
        MeetingUIProjection.copy(
            MeetingUIProjection.segments(fromRows: coordinator.liveTranscript.committedRows),
            names: MeetingUIProjection.speakerNames(speakers.speakers))
    }

    /// The panel without content, so its window behavior is testable without showing it.
    static func makePanel() -> MeetingLivePanel {
        let panel = MeetingLivePanel(
            contentRect: NSRect(origin: .zero, size: defaultContentSize),
            styleMask: [.borderless, .nonactivatingPanel, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        // Transparent window: the SwiftUI view draws the rounded shape, and the system shadow
        // follows it.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentMinSize = minimumContentSize
        if panel.setFrameUsingName(frameAutosaveName),
            let visible = visibleScreenFrame(intersecting: panel.frame)
        {
            panel.setFrame(clamped(panel.frame, to: visible), display: false)
        } else {
            panel.setFrame(defaultFrame(), display: false)
        }
        panel.setFrameAutosaveName(frameAutosaveName)
        return panel
    }

    private static func clamped(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var clamped = frame
        clamped.size.width = min(frame.width, visible.width)
        clamped.size.height = min(frame.height, visible.height)
        clamped.origin.x = min(max(frame.minX, visible.minX), visible.maxX - clamped.width)
        clamped.origin.y = min(max(frame.minY, visible.minY), visible.maxY - clamped.height)
        return clamped
    }

    private static func visibleScreenFrame(intersecting frame: NSRect) -> NSRect? {
        NSScreen.screens.first { $0.visibleFrame.intersects(frame) }?.visibleFrame
    }

    /// Against the right edge of the main screen, vertically centered, clear of the widget's
    /// top-right corner.
    private static func defaultFrame() -> NSRect {
        let size = defaultContentSize
        guard let visible = NSScreen.main?.visibleFrame else { return NSRect(origin: .zero, size: size) }
        return clamped(
            NSRect(
                x: visible.maxX - size.width - screenMargin, y: visible.midY - size.height / 2,
                width: size.width, height: size.height),
            to: visible)
    }
}

/// A borderless, nonactivating floating panel. It can become key (the rename field, Escape, ⌘C)
/// but never main.
final class MeetingLivePanel: NSPanel {
    /// ⌘C with no text selected copies the whole transcript.
    var onCopyTranscript: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// SwiftUI hosting claims more of the mouse pipeline each release, so background drag alone is
    /// not reliable; a mouse-down no view took moves the window explicitly (daisy,
    /// `FloatingPanelController.swift:225-229`).
    override func mouseDown(with event: NSEvent) {
        performDrag(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.isEmpty, event.charactersIgnoringModifiers == "\u{1b}" {
            close()
            return true
        }
        guard modifiers == .command, event.charactersIgnoringModifiers == "c"
        else { return super.performKeyEquivalent(with: event) }
        if copySelection() { return true }
        guard let onCopyTranscript else { return super.performKeyEquivalent(with: event) }
        onCopyTranscript()
        return true
    }

    /// Sends Copy down this panel's responder chain, to the first responder that would enable a
    /// Copy menu item: one holding a selection. The walk stops at the panel, so Copy never reaches
    /// another window's selection.
    private func copySelection() -> Bool {
        let copy = #selector(NSText.copy(_:))
        let probe = NSMenuItem(title: "", action: copy, keyEquivalent: "")
        var responder = firstResponder
        while let current = responder, current !== self {
            if current.responds(to: copy) {
                let enabled =
                    (current as? any NSMenuItemValidation)?.validateMenuItem(probe)
                    ?? (current as? any NSUserInterfaceValidations)?.validateUserInterfaceItem(probe)
                    ?? true
                return enabled && current.tryToPerform(copy, with: self)
            }
            responder = current.nextResponder
        }
        return false
    }
}

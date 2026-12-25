import AppKit
import SwiftUI

private struct MeetingLiveWindowRoot: View {
    let coordinator: MeetingCoordinator
    let speakers: MeetingSpeakerStore
    let onClose: () -> Void
    let onWillEditText: () -> Void

    var body: some View {
        MeetingLiveView(
            coordinator: coordinator,
            speakers: speakers,
            models: .shared,
            onClose: onClose,
            onWillEditText: onWillEditText
        )
        .themed()
    }
}

@MainActor
final class MeetingLiveWindowController: NSObject, NSWindowDelegate {
    static let frameAutosaveName = "MeetingLiveWindow"
    static let defaultContentSize = NSSize(width: 432, height: 550)
    static let minimumContentSize = NSSize(width: 320, height: 280)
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
        defaults: UserDefaults = SettingsPreferences.defaults,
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
    var activePanelForTesting: MeetingLivePanel? { panel }

    var hasTranscript: Bool { coordinator.isActive || !coordinator.liveTranscript.isEmpty }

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
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.onCopyTranscript = nil
        panel.contentView = nil
        panel.orderOut(nil)
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? MeetingLivePanel, closed === panel else { return }
        panel = nil
        closed.delegate = nil
        closed.onCopyTranscript = nil
        closed.contentView = nil
    }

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
        let view = MeetingLiveWindowRoot(
            coordinator: coordinator,
            speakers: speakers,
            onClose: { [weak self] in self?.close() },
            onWillEditText: { [weak self] in self?.prepareForTyping() }
        )
        let hostingView = FirstMouseHostingView(rootView: view)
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
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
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

final class MeetingLivePanel: NSPanel {
    var onCopyTranscript: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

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

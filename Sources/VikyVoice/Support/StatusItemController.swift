import AppKit

/// Builds the two quick-switch submenus — widget animation and recording mode — shared by the
/// menu-bar dropdown and the widget's right-click menu, and handles their selections. Both host
/// menus rebuild on every open (`menuNeedsUpdate`), so the checkmarks always reflect the current
/// settings; selecting an entry writes the same `UserDefaults` key the settings pane binds to.
@MainActor
final class StatusMenuSelectors: NSObject {
    static let shared = StatusMenuSelectors()
    /// Wired by `AppDelegate`. Switching away from Voice Activated stops a live listening session
    /// (mirrors the settings pane — no UI path would remain to turn the mic tap off).
    var appState: AppState?

    private override init() { super.init() }

    /// Appends the "Recording Mode ▸" and "Widget Animation ▸" items to `menu`, in that order.
    func append(to menu: NSMenu) {
        if appState?.isBluetoothMicWarm == true {
            menu.addItem(NSMenuItem(title: "Bluetooth microphone active", action: nil, keyEquivalent: ""))
            let release = NSMenuItem(
                title: "Stop keeping mic warm", action: #selector(releaseBluetoothMic), keyEquivalent: "")
            release.target = self
            menu.addItem(release)
            menu.addItem(.separator())
        }
        let currentMode =
            UserDefaults.standard.string(forKey: SettingsKeys.hotkeyMode)
            .flatMap(HotkeyMode.init(rawValue:)) ?? SettingsDefaults.hotkeyMode
        menu.addItem(
            submenuItem(
                title: "Recording Mode",
                entries: HotkeyMode.allCases.map { ($0.label, $0, $0 == currentMode) },
                action: #selector(selectMode(_:))))

        let currentStyle =
            UserDefaults.standard.string(forKey: SettingsKeys.widgetStyle)
            .flatMap(WidgetStyle.init(rawValue:)) ?? SettingsDefaults.widgetStyle
        menu.addItem(
            submenuItem(
                title: "Widget Animation",
                entries: WidgetStyle.allCases.map { ($0.label, $0, $0 == currentStyle) },
                action: #selector(selectAnimation(_:))))
    }

    private func submenuItem(
        title: String, entries: [(label: String, value: Any, selected: Bool)], action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for entry in entries {
            let choice = NSMenuItem(title: entry.label, action: action, keyEquivalent: "")
            choice.target = self
            choice.representedObject = entry.value
            choice.state = entry.selected ? .on : .off
            submenu.addItem(choice)
        }
        item.submenu = submenu
        return item
    }

    @objc private func selectAnimation(_ sender: NSMenuItem) {
        guard let style = sender.representedObject as? WidgetStyle,
            sender.state != .on  // re-picking the checked style must not reset an open drawer
        else { return }
        UserDefaults.standard.set(style.rawValue, forKey: SettingsKeys.widgetStyle)
        StatusWidgetController.shared.refreshStyle()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? HotkeyMode, sender.state != .on else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: SettingsKeys.hotkeyMode)
        appState?.hotkeyModeDidChange(to: mode)
    }

    @objc private func releaseBluetoothMic() { appState?.releaseBluetoothMicWarmth() }
}

/// The menu-bar status item: a static template glyph plus the dropdown menu. State and activity
/// rendering live entirely in the always-on floating widget (`StatusWidgetController`) — the
/// menu-bar icon deliberately never changes, keeping the menu bar calm. The dropdown still
/// carries the action items — Approve/Deny for a pending MCP request, Stop Speaking while the
/// agent talks, the animation/mode selectors, Settings, Quit — rebuilt on every open via
/// `menuNeedsUpdate(_:)`.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    var appState: AppState?
    var meetingLiveWindow: MeetingLiveWindowController?
    private let item: NSStatusItem
    private var dictationRouter: DictationRouter { appState?.dictationRouter ?? .shared }

    private static let symbolPointSize: CGFloat = 17

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "viky-voice"
        item.button?.imagePosition = .imageOnly
        super.init()
        item.button?.image = BrandAssets.menuBarIcon ?? Self.symbolImage(named: "waveform")
        item.menu = makeMenu()
    }

    /// Template glyph — follows the light/dark menu-bar tint automatically.
    private static func symbolImage(named name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .medium)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    // MARK: menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self  // rebuilt per open via menuNeedsUpdate(_:)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // A second approval surface alongside the widget's drawer: Approve/Deny pinned at the
        // top of the dropdown while a destructive tool waits, above the standing items.
        if let request = MCPServerController.shared.pendingApproval {
            let approve = add(
                menu, "Approve: \(Self.truncatedSummary(request.summary))", #selector(approveRequest(_:)))
            approve.representedObject = request.id
            let deny = add(menu, "Deny", #selector(denyRequest(_:)))
            deny.representedObject = request.id
            menu.addItem(.separator())
        }
        // A stop affordance whenever the app is speaking, below Approve/Deny (which keep priority) and
        // above the standing items. Names the requesting client when `speak` supplied a source label.
        if let speech = appState?.speech, speech.isSpeaking {
            let title = speech.sourceLabel.map { "Stop Speaking — \($0)" } ?? "Stop Speaking"
            add(menu, title, #selector(stopSpeaking))
            menu.addItem(.separator())
        }
        // The second place the dictation route can be ended, alongside the widget card — the user's
        // words are going somewhere they can't see, so ending it is never more than one menu away.
        if let holder = dictationRouter.holder {
            add(menu, "Stop routing to \(Self.truncatedSummary(holder.clientLabel))", #selector(stopRouting))
            menu.addItem(.separator())
        }
        if let coordinator = appState?.meetingCoordinator {
            if coordinator.canStop, let id = coordinator.activeEntry?.id {
                add(menu, "Stop Meeting Recording", #selector(stopMeeting(_:))).representedObject = id
            } else if coordinator.canRequestRecording {
                add(menu, "Start Meeting Recording", #selector(startMeeting))
            }
        }
        if meetingLiveWindow?.hasTranscript == true {
            add(menu, "Show Live Transcript", #selector(showLiveTranscript))
        }
        menu.addItem(.separator())
        StatusMenuSelectors.shared.append(to: menu)
        menu.addItem(.separator())
        if DebugSink.isEnabled {
            add(menu, "Open Debug Logs", #selector(openDebugLogs))
            menu.addItem(.separator())
        }
        add(menu, "Settings…", #selector(showSettings))
        add(menu, "Quit", #selector(quit), key: "q")
    }

    /// Keeps a client-supplied menu title glanceable (~40 chars) in the menu-bar dropdown.
    private static func truncatedSummary(_ text: String) -> String {
        let limit = 40
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "\u{2026}"
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func approveRequest(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { MCPServerController.shared.approve(id) }
    }

    @objc private func denyRequest(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { MCPServerController.shared.deny(id) }
    }

    @objc private func stopSpeaking() { appState?.speech.stop() }
    @objc private func stopRouting() { dictationRouter.release(reason: .released) }
    @objc private func startMeeting() { WindowManager.shared.startMeetingRecording(appState?.meetingCoordinator) }
    @objc private func showLiveTranscript() { meetingLiveWindow?.show() }
    @objc private func stopMeeting(_ sender: NSMenuItem) {
        guard let coordinator = appState?.meetingCoordinator, let id = sender.representedObject as? UUID else { return }
        Task { await coordinator.stopRecording(id) }
    }

    @objc private func showSettings() { WindowManager.shared.show() }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
    @objc private func openDebugLogs() { NSWorkspace.shared.open(DebugFileSink.logsDirectory) }
}

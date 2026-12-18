import AppKit

@MainActor
final class WidgetFullScreenVisibility {
    private weak var panel: NSWindow?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var pollingTask: Task<Void, Never>?
    private var overFullScreen = true

    init(panel: NSWindow) {
        self.panel = panel
    }

    func refresh(overFullScreen: Bool) {
        self.overFullScreen = overFullScreen
        panel?.collectionBehavior =
            overFullScreen
            ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.canJoinAllSpaces]
        if overFullScreen {
            stopObserving()
        } else if pollingTask == nil {
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.activeSpaceDidChangeNotification,
                NSWorkspace.didActivateApplicationNotification,
            ] {
                observe(name, center: workspace)
            }
            observe(
                NSApplication.didChangeScreenParametersNotification,
                center: NotificationCenter.default)
            pollingTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .milliseconds(500))
                    } catch {
                        return
                    }
                    guard let self else { return }
                    self.applyVisibility()
                }
            }
        }
        applyVisibility()
    }

    private func observe(_ name: Notification.Name, center: NotificationCenter) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.applyVisibility() }
        }
        observers.append((center, token))
    }

    private func stopObserving() {
        pollingTask?.cancel()
        pollingTask = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func applyVisibility() {
        guard let panel else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        let number =
            screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let id = number.flatMap { FullScreenSpaces.displayID($0.uint32Value) }
        if !overFullScreen, let id, FullScreenSpaces.fullscreenDisplayIDs().contains(id) {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    isolated deinit {
        pollingTask?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
    }
}

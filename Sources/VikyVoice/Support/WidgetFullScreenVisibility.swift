import AppKit

@MainActor
final class WidgetFullScreenVisibility {
    private struct CachedScreen {
        let frame: CGRect
        let displayID: String
    }

    private weak var panel: NSWindow?
    private let presentPanel: @MainActor (NSWindow) -> Void
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var sleepObservers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var pollingTask: Task<Void, Never>?
    private var overFullScreen = true
    private var screensAsleep = false
    private var cachedScreens: [CachedScreen] = []
    private var cachedDisplayBounds: [String: CGRect] = [:]
    private let monitor = FullScreenSpaces.Monitor()

    var isPolling: Bool { pollingTask != nil }

    init(
        panel: NSWindow,
        presentPanel: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }
    ) {
        self.panel = panel
        self.presentPanel = presentPanel
        let workspace = NSWorkspace.shared.notificationCenter
        observeSleep(NSWorkspace.screensDidSleepNotification, center: workspace) { controller in
            controller.handleScreensDidSleep()
        }
        observeSleep(NSWorkspace.screensDidWakeNotification, center: workspace) { controller in
            controller.handleScreensDidWake()
        }
    }

    func refresh(overFullScreen: Bool) {
        self.overFullScreen = overFullScreen
        panel?.collectionBehavior =
            overFullScreen
            ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.canJoinAllSpaces]
        if overFullScreen {
            stopObserving()
            applyVisibility(reason: .notification)
            return
        }
        rebuildScreenCache()
        if observers.isEmpty {
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.activeSpaceDidChangeNotification,
                NSWorkspace.didActivateApplicationNotification,
            ] {
                observe(name, center: workspace) { controller in
                    controller.applyVisibility(reason: .notification)
                }
            }
            observe(
                NSApplication.didChangeScreenParametersNotification,
                center: NotificationCenter.default
            ) { controller in
                controller.rebuildScreenCache()
                controller.applyVisibility(reason: .notification)
            }
        }
        if !screensAsleep {
            startPollingIfNeeded()
        }
        applyVisibility(reason: .notification)
    }

    private func startPollingIfNeeded() {
        guard pollingTask == nil, !overFullScreen, !screensAsleep else { return }
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
                guard let self, !self.overFullScreen, !self.screensAsleep else { return }
                self.applyVisibility(reason: .timer)
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    func handleScreensDidSleep() {
        screensAsleep = true
        stopPolling()
    }

    func handleScreensDidWake() {
        screensAsleep = false
        guard !overFullScreen else { return }
        rebuildScreenCache()
        applyVisibility(reason: .notification)
        startPollingIfNeeded()
    }

    private func rebuildScreenCache() {
        var entries: [CachedScreen] = []
        var bounds: [String: CGRect] = [:]
        for screen in NSScreen.screens {
            guard
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? NSNumber,
                let id = FullScreenSpaces.displayID(number.uint32Value)
            else { continue }
            let rect = CGDisplayBounds(number.uint32Value)
            entries.append(CachedScreen(frame: screen.frame, displayID: id))
            bounds[id] = rect
        }
        cachedScreens = entries
        cachedDisplayBounds = bounds
    }

    private func observe(
        _ name: Notification.Name,
        center: NotificationCenter,
        handler: @escaping @MainActor (WidgetFullScreenVisibility) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                handler(self)
            }
        }
        observers.append((center, token))
    }

    private func observeSleep(
        _ name: Notification.Name,
        center: NotificationCenter,
        handler: @escaping @MainActor (WidgetFullScreenVisibility) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                handler(self)
            }
        }
        sleepObservers.append((center, token))
    }

    private func stopObserving() {
        stopPolling()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func applyVisibility(reason: FullScreenCheckReason = .timer) {
        guard let panel else { return }
        if overFullScreen {
            if !panel.isVisible { presentPanel(panel) }
            return
        }
        if cachedScreens.isEmpty { rebuildScreenCache() }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = cachedScreens.first { $0.frame.contains(center) } ?? cachedScreens.first
        if let id = screen?.displayID,
            monitor.fullscreenDisplayIDs(reason: reason, displayBounds: cachedDisplayBounds).contains(id)
        {
            panel.orderOut(nil)
        } else if !panel.isVisible {
            presentPanel(panel)
        }
    }

    isolated deinit {
        pollingTask?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
        for (center, token) in sleepObservers { center.removeObserver(token) }
    }
}

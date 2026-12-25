import AppKit
import Foundation

/// Collapses the burst of wake and display-reconfiguration notifications macOS posts around a sleep
/// or a monitor change into one settled callback. `didChangeScreenParameters` in particular arrives
/// several times in a row, and the recovery work behind it (rebuilding the widget panel, re-warming
/// the local model) must run once, after the system has stopped moving.
///
/// Sleep is the exception and gets its own undebounced callback: `willSleep` is the last moment the
/// app has to stop a live capture, and macOS only waits so long before suspending. Debouncing it
/// would mean the callback fires after the machine is already asleep — or not at all.
@MainActor
final class SystemLifecycleObserver {
    private let workspaceCenter: NotificationCenter
    private let defaultCenter: NotificationCenter
    private let debounce: Duration
    private let onSettled: @MainActor () -> Void
    private let onSleep: (@MainActor () -> Void)?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var settleTask: Task<Void, Never>?

    init(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        defaultCenter: NotificationCenter = .default,
        debounce: Duration = .milliseconds(400),
        onSleep: (@MainActor () -> Void)? = nil,
        onSettled: @escaping @MainActor () -> Void
    ) {
        self.workspaceCenter = workspaceCenter
        self.defaultCenter = defaultCenter
        self.debounce = debounce
        self.onSleep = onSleep
        self.onSettled = onSettled
    }

    func start() {
        guard observers.isEmpty else { return }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) {
                [weak self] _ in
                // The observer block is non-isolated; hop before touching main-actor state.
                Task { @MainActor in self?.noteEvent() }
            }
            observers.append((workspaceCenter, token))
        }
        let screens = defaultCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.noteEvent() }
        }
        observers.append((defaultCenter, screens))
        let sleep = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.onSleep?() }
        }
        observers.append((workspaceCenter, sleep))
    }

    func stop() {
        settleTask?.cancel()
        settleTask = nil
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers.removeAll()
    }

    private func noteEvent() {
        settleTask?.cancel()
        settleTask = Task { [debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self.settleTask = nil
            self.onSettled()
        }
    }
}

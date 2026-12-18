import AppKit
import Foundation
import Testing

@testable import VikyVoice

/// macOS posts `didChangeScreenParameters` in bursts around a wake or a monitor change. The
/// recovery it triggers — rebuilding the widget panel, re-warming the model — must run once per
/// burst, and must re-arm for the next one.
@MainActor
@Suite("System lifecycle debounce")
struct SystemLifecycleObserverTests {
    @Test("a burst of wake notifications settles into one callback, and the observer re-arms")
    func burstSettlesOnce() async {
        let workspaceCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        var calls = 0
        let observer = SystemLifecycleObserver(
            workspaceCenter: workspaceCenter, defaultCenter: defaultCenter,
            debounce: .milliseconds(20)
        ) { calls += 1 }
        observer.start()
        defer { observer.stop() }

        // A burst mixing every name the observer watches, on the center it watches it on.
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        defaultCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        defaultCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for _ in 0..<50 where calls == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(calls == 1)

        // Nothing more may arrive from the same burst.
        try? await Task.sleep(for: .milliseconds(60))
        #expect(calls == 1)

        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<50 where calls == 1 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(calls == 2)
    }

    /// One name per case: in a mixed burst a dropped subscription hides behind the others, since
    /// the debounce collapses the burst to one callback either way.
    @Test(
        "each watched notification alone reaches the callback, on its own center",
        arguments: [
            (NSWorkspace.didWakeNotification, true),
            (NSWorkspace.screensDidWakeNotification, true),
            (NSApplication.didChangeScreenParametersNotification, false),
        ])
    func eachNotificationIsSubscribed(name: Notification.Name, onWorkspaceCenter: Bool) async {
        let workspaceCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        var calls = 0
        let observer = SystemLifecycleObserver(
            workspaceCenter: workspaceCenter, defaultCenter: defaultCenter,
            debounce: .milliseconds(20)
        ) { calls += 1 }
        observer.start()
        defer { observer.stop() }

        (onWorkspaceCenter ? workspaceCenter : defaultCenter).post(name: name, object: nil)
        for _ in 0..<50 where calls == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(calls == 1)
    }

    /// Sleep must act immediately: `willSleep` is the last moment to stop a live capture, and macOS
    /// suspends without waiting for a debounce window to close.
    @Test("a sleep notification reaches its own callback without the settle debounce")
    func sleepIsUndebouncedAndSeparate() async {
        let workspaceCenter = NotificationCenter()
        let defaultCenter = NotificationCenter()
        var sleeps = 0
        var settles = 0
        let observer = SystemLifecycleObserver(
            workspaceCenter: workspaceCenter, defaultCenter: defaultCenter,
            debounce: .seconds(10), onSleep: { sleeps += 1 },
            onSettled: { settles += 1 })
        observer.start()
        defer { observer.stop() }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        for _ in 0..<50 where sleeps == 0 { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(sleeps == 1)
        // The 10 s debounce is still pending, so nothing can have settled — proving sleep took a
        // different path and not the debounced one.
        #expect(settles == 0)
    }

    @Test("a sleep fires once per notification, never collapsed")
    func everySleepIsDelivered() async {
        let workspaceCenter = NotificationCenter()
        var sleeps = 0
        let observer = SystemLifecycleObserver(
            workspaceCenter: workspaceCenter, defaultCenter: NotificationCenter(),
            debounce: .milliseconds(20), onSleep: { sleeps += 1 },
            onSettled: {})
        observer.start()
        defer { observer.stop() }

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        for _ in 0..<50 where sleeps < 2 { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(sleeps == 2)
    }

    @Test("stopping the observer unsubscribes the sleep notification too")
    func stopRemovesTheSleepObserver() async {
        let workspaceCenter = NotificationCenter()
        var sleeps = 0
        let observer = SystemLifecycleObserver(
            workspaceCenter: workspaceCenter, defaultCenter: NotificationCenter(),
            debounce: .milliseconds(20), onSleep: { sleeps += 1 },
            onSettled: {})
        observer.start()
        observer.stop()

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(60))

        #expect(sleeps == 0)
    }
}

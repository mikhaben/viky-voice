import AppKit
import SwiftUI

extension HostedPagesView {
    @MainActor
    final class Coordinator: NSObject {
        struct Entry {
            let themeState: HostedPageThemeState
            let visibility: PageVisibility
            let host: NSHostingView<HostedPageRoot>
        }

        struct EnvironmentSnapshot {
            let theme: Theme
            let colorScheme: ColorScheme
            let store: Store
            let appState: AppState
            let permissions: PermissionsMonitor
            let updates: UpdateChecker
            let toasts: ToastCenter
            let windowManager: WindowManager
            let keychainBackend: (any KeychainBackend)?
            let defaults: UserDefaults
            let hooks: MainWindowPageHooks
        }

        static let warmOrder: [Pane] = [
            .general, .transcription, .voice, .appearance, .recording,
            .meetings, .transformations, .snippets, .meetingSettings,
            .personalization, .apiKeys, .shortcuts, .mcp, .about, .recordings,
        ]

        let actions = HostedPageActions(onSelectPane: { _ in })
        weak var container: HostedPagesContainerView?
        var snapshot: EnvironmentSnapshot?
        var activeEntry: (pane: Pane, entry: Entry)?
        var preparedEntries: [Pane: Entry] = [:]
        var staleEntries: [Entry] = []
        var prepareQueue: [Pane] = []
        var theme: Theme?
        var colorScheme: ColorScheme?
        var pendingScrollRestore: (pane: Pane, offsetY: CGFloat, attempts: Int)?
        var windowMountedUptime: TimeInterval = 0
        var lastActivityUptime: TimeInterval = 0
        var lastTypingUptime: TimeInterval = 0
        var hasUserActivity = false
        var didEnqueueInitialWarm = false
        var isLiveScrolling = false
        var isLiveResizing = false
        var isMenuTracking = false
        var hasActiveSheet = false
        private weak var activeLiveScrollView: NSScrollView?
        private var quietTask: Task<Void, Never>?
        private var eventMonitor: Any?
        private var monitorsInstalled = false

        var shown: Pane? { activeEntry?.pane }

        deinit {
            MainActor.assumeIsolated {
                uninstallActivityMonitors()
                quietTask?.cancel()
            }
        }

        func installActivityMonitors() {
            guard !monitorsInstalled else { return }
            monitorsInstalled = true
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [
                    .mouseMoved, .keyDown, .scrollWheel,
                    .leftMouseDown, .leftMouseDragged, .leftMouseUp,
                    .rightMouseDown, .rightMouseUp,
                    .otherMouseDown, .otherMouseUp,
                ]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.container?.window else { return }
                    let isMouseUp =
                        event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp
                    if isMouseUp {
                        self.noteActivity()
                        return
                    }
                    let belongsToWindow =
                        event.window === window
                        || event.window?.sheetParent === window
                        || event.window?.parent === window
                    guard belongsToWindow else { return }
                    if event.type == .keyDown {
                        self.noteTyping()
                    } else {
                        self.noteActivity()
                    }
                }
                return event
            }
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(handleWillStartLiveScroll(_:)),
                name: NSScrollView.willStartLiveScrollNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleDidLiveScroll(_:)),
                name: NSScrollView.didLiveScrollNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleDidEndLiveScroll(_:)),
                name: NSScrollView.didEndLiveScrollNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleWillStartLiveResize(_:)),
                name: NSWindow.willStartLiveResizeNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleDidEndLiveResize(_:)),
                name: NSWindow.didEndLiveResizeNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleMenuDidBeginTracking(_:)),
                name: NSMenu.didBeginTrackingNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleMenuDidEndTracking(_:)),
                name: NSMenu.didEndTrackingNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleWillBeginSheet(_:)),
                name: NSWindow.willBeginSheetNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleDidEndSheet(_:)),
                name: NSWindow.didEndSheetNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(handleDidBecomeActive(_:)),
                name: NSApplication.didBecomeActiveNotification,
                object: nil
            )
        }

        @objc private func handleWillStartLiveScroll(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView,
                let container, scroll.isDescendant(of: container)
            else { return }
            activeLiveScrollView = scroll
            isLiveScrolling = true
            noteActivity()
        }

        @objc private func handleDidLiveScroll(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView,
                let container, scroll.isDescendant(of: container)
            else { return }
            noteActivity()
        }

        @objc private func handleDidEndLiveScroll(_ notification: Notification) {
            guard let scroll = notification.object as? NSScrollView else { return }
            let matchesActive = activeLiveScrollView === scroll
            let inContainer = container.map { scroll.isDescendant(of: $0) } ?? false
            guard matchesActive || inContainer else { return }
            if matchesActive { activeLiveScrollView = nil }
            isLiveScrolling = false
            noteActivity()
        }

        @objc private func handleWillStartLiveResize(_ notification: Notification) {
            guard let window = container?.window, (notification.object as? NSWindow) === window else { return }
            isLiveResizing = true
            noteActivity()
        }

        @objc private func handleDidEndLiveResize(_ notification: Notification) {
            guard let window = container?.window, (notification.object as? NSWindow) === window else { return }
            isLiveResizing = false
            noteActivity()
        }

        @objc private func handleMenuDidBeginTracking(_ notification: Notification) {
            isMenuTracking = true
            noteActivity()
        }

        @objc private func handleMenuDidEndTracking(_ notification: Notification) {
            isMenuTracking = false
            noteActivity()
        }

        @objc private func handleWillBeginSheet(_ notification: Notification) {
            guard let window = container?.window, (notification.object as? NSWindow) === window else { return }
            hasActiveSheet = true
            noteActivity()
        }

        @objc private func handleDidEndSheet(_ notification: Notification) {
            guard let window = container?.window, (notification.object as? NSWindow) === window else { return }
            hasActiveSheet = false
            noteActivity()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.noteActivity()
                }
            }
        }

        @objc private func handleDidBecomeActive(_ notification: Notification) {
            noteActivity()
        }

        func uninstallActivityMonitors() {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
            if monitorsInstalled {
                NotificationCenter.default.removeObserver(self)
                monitorsInstalled = false
            }
            isLiveScrolling = false
            isLiveResizing = false
            isMenuTracking = false
            hasActiveSheet = false
            activeLiveScrollView = nil
        }

        func clearLiveScroll() {
            isLiveScrolling = false
            activeLiveScrollView = nil
        }

        func handleAttachToWindow() {
            installActivityMonitors()
            if windowMountedUptime == 0 {
                windowMountedUptime = ProcessInfo.processInfo.systemUptime
            }
            enqueueUnpreparedPanesIfNeeded()
            scheduleQuietWorkIfNeeded()
        }

        func handleContainerDidLayout() {
            applyPendingScrollRestore()
            scheduleQuietWorkIfNeeded()
        }

        func noteActivity() {
            hasUserActivity = true
            lastActivityUptime = ProcessInfo.processInfo.systemUptime
            scheduleQuietWorkIfNeeded()
        }

        func noteTyping() {
            let now = ProcessInfo.processInfo.systemUptime
            hasUserActivity = true
            lastTypingUptime = now
            lastActivityUptime = now
            scheduleQuietWorkIfNeeded()
        }

        func enqueueUnpreparedPanesIfNeeded() {
            guard !didEnqueueInitialWarm else { return }
            didEnqueueInitialWarm = true
            enqueueAllUnpreparedPanes()
        }

        func enqueueAllUnpreparedPanes() {
            for pane in Self.warmOrder where pane != shown && preparedEntries[pane] == nil {
                if !prepareQueue.contains(pane) {
                    prepareQueue.append(pane)
                }
            }
        }

        func enqueuePrepare(_ pane: Pane) {
            guard pane != shown, preparedEntries[pane] == nil else { return }
            if let existing = prepareQueue.firstIndex(of: pane) {
                prepareQueue.remove(at: existing)
            }
            prepareQueue.append(pane)
        }

        func movePreparedToStale() {
            guard !preparedEntries.isEmpty else { return }
            staleEntries.append(contentsOf: preparedEntries.values)
            preparedEntries.removeAll()
        }

        func parkLeftEntry(_ entry: Entry, pane: Pane, in container: HostedPagesContainerView) {
            entry.visibility.setShown(false)
            Self.resetScrollPositions(in: entry.host)
            entry.host.isHidden = true
            preparedEntries[pane] = entry
            prepareQueue.removeAll { $0 == pane }
        }

        func makeEntry(pane: Pane, isShown: Bool, env: EnvironmentSnapshot) -> Entry {
            let themeState = HostedPageThemeState(theme: env.theme, colorScheme: env.colorScheme)
            let visibility = PageVisibility(isShown: isShown)
            let root = HostedPageRoot(
                pane: pane,
                themeState: themeState,
                visibility: visibility,
                store: env.store,
                appState: env.appState,
                permissions: env.permissions,
                updates: env.updates,
                toasts: env.toasts,
                windowManager: env.windowManager,
                keychainBackend: env.keychainBackend,
                defaults: env.defaults,
                hooks: env.hooks,
                actions: actions
            )
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            host.appearance = Self.nsAppearance(for: env.colorScheme)
            if !isShown {
                host.isHidden = true
            }
            return Entry(themeState: themeState, visibility: visibility, host: host)
        }

        static func nsAppearance(for colorScheme: ColorScheme) -> NSAppearance? {
            NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        }

        private func durationSeconds(_ duration: Duration) -> TimeInterval {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000
        }

        private func requiredWaitRemaining(now: TimeInterval) -> TimeInterval {
            if !hasUserActivity {
                let initialDelay = durationSeconds(snapshot?.hooks.initialWarmDelay ?? .milliseconds(50))
                let anchor = windowMountedUptime > 0 ? windowMountedUptime : now
                return initialDelay - (now - anchor)
            }
            let generalDelay = durationSeconds(snapshot?.hooks.quietPrepareDelay ?? .milliseconds(1200))
            let typingDelay = durationSeconds(snapshot?.hooks.typingQuietDelay ?? .milliseconds(1200))
            var remaining = generalDelay - (now - lastActivityUptime)
            if lastTypingUptime > 0 {
                remaining = max(remaining, typingDelay - (now - lastTypingUptime))
            }
            return remaining
        }

        private func canStartQuietLoop() -> Bool {
            guard let container, container.window != nil, container.bounds.size != .zero else { return false }
            return !isLiveScrolling && !isLiveResizing && !isMenuTracking && !hasActiveSheet
        }

        private func hasExternalHold() -> Bool {
            let pressed = snapshot?.hooks.pressedMouseButtons() ?? NSEvent.pressedMouseButtons
            if pressed != 0 { return true }
            guard let window = container?.window else { return true }
            return !window.sheets.isEmpty || !(window.childWindows?.isEmpty ?? true)
        }

        func scheduleQuietWorkIfNeeded() {
            guard !staleEntries.isEmpty || !prepareQueue.isEmpty else {
                quietTask?.cancel()
                quietTask = nil
                return
            }
            guard canStartQuietLoop() else {
                quietTask?.cancel()
                quietTask = nil
                return
            }
            guard quietTask == nil else { return }
            quietTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    guard !self.staleEntries.isEmpty || !self.prepareQueue.isEmpty else {
                        self.quietTask = nil
                        return
                    }
                    guard self.canStartQuietLoop() else {
                        self.quietTask = nil
                        return
                    }
                    if self.hasExternalHold() {
                        self.hasUserActivity = true
                        self.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                        try? await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    let remaining = self.requiredWaitRemaining(now: ProcessInfo.processInfo.systemUptime)
                    if remaining > 0.005 {
                        try? await Task.sleep(for: .milliseconds(max(10, Int((remaining * 1000).rounded(.up)))))
                        continue
                    }
                    self.snapshot?.hooks.onQuietLoopWake?()
                    guard self.canStartQuietLoop() else {
                        self.quietTask = nil
                        return
                    }
                    if self.hasExternalHold() {
                        self.hasUserActivity = true
                        self.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                        try? await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    if self.requiredWaitRemaining(now: ProcessInfo.processInfo.systemUptime) > 0.005 {
                        continue
                    }
                    let drainedStale = !self.staleEntries.isEmpty
                    self.performOneQuietStep()
                    if self.staleEntries.isEmpty && self.prepareQueue.isEmpty {
                        self.quietTask = nil
                        return
                    }
                    let stepMilliseconds =
                        drainedStale
                        ? 35
                        : max(
                            10,
                            Int(
                                (self.durationSeconds(self.snapshot?.hooks.initialWarmStepDelay ?? .milliseconds(16))
                                    * 1000)
                                    .rounded(.up)
                            )
                        )
                    try? await Task.sleep(for: .milliseconds(stepMilliseconds))
                }
            }
        }

        private func performOneQuietStep() {
            guard canStartQuietLoop(),
                !hasExternalHold(),
                requiredWaitRemaining(now: ProcessInfo.processInfo.systemUptime) <= 0.005,
                let container, let env = snapshot
            else {
                return
            }
            if !staleEntries.isEmpty {
                let stale = staleEntries.removeFirst()
                stale.host.removeFromSuperview()
                return
            }
            while !prepareQueue.isEmpty {
                let pane = prepareQueue.removeFirst()
                guard pane != shown, preparedEntries[pane] == nil else { continue }
                if pane == .meetings, env.appState.meetingCoordinator?.isActive == true {
                    continue
                }
                let entry = makeEntry(pane: pane, isShown: false, env: env)
                entry.host.frame = container.bounds
                container.addSubview(entry.host)
                entry.host.layoutSubtreeIfNeeded()
                preparedEntries[pane] = entry
                env.hooks.onHostedPagePrepared?(pane)
                return
            }
        }

        func dropAll() {
            quietTask?.cancel()
            quietTask = nil
            uninstallActivityMonitors()
            if let active = activeEntry {
                active.entry.host.removeFromSuperview()
                activeEntry = nil
            }
            for entry in preparedEntries.values {
                entry.host.removeFromSuperview()
            }
            preparedEntries.removeAll()
            for entry in staleEntries {
                entry.host.removeFromSuperview()
            }
            staleEntries.removeAll()
            prepareQueue.removeAll()
            hasUserActivity = false
            didEnqueueInitialWarm = false
            windowMountedUptime = 0
            lastActivityUptime = 0
            lastTypingUptime = 0
        }

        func applyPendingScrollRestore() {
            guard var pending = pendingScrollRestore else { return }
            guard let active = activeEntry, pending.pane == active.pane else {
                pendingScrollRestore = nil
                return
            }
            if Self.restoreScrollPosition(pending.offsetY, in: active.entry.host) {
                pendingScrollRestore = nil
                return
            }
            pending.attempts += 1
            if pending.attempts >= 12 {
                pendingScrollRestore = nil
                return
            }
            pendingScrollRestore = pending
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    self?.applyPendingScrollRestore()
                }
            }
        }

        static func resetScrollPositions(in root: NSView) {
            var stack: [NSView] = [root]
            while let view = stack.popLast() {
                if let scroll = view as? NSScrollView, scroll.frame.width > 300 {
                    if scroll.contentView.bounds.minY > 0.5 {
                        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: 0))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                }
                stack.append(contentsOf: view.subviews)
            }
        }

        @discardableResult
        static func restoreScrollPosition(_ offsetY: CGFloat, in root: NSView) -> Bool {
            guard root.bounds.width > 300, root.bounds.height > 100 else { return false }
            root.layoutSubtreeIfNeeded()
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
            else { return false }
            let travel = max(0, (target.documentView?.frame.height ?? 0) - target.contentView.bounds.height)
            guard travel > 1 else { return false }
            let clamped = min(max(0, offsetY), travel)
            target.contentView.scroll(to: NSPoint(x: target.contentView.bounds.minX, y: clamped))
            target.reflectScrolledClipView(target.contentView)
            return true
        }

        static func resignFocusIfInside(_ root: NSView) {
            guard let window = root.window,
                let responder = window.firstResponder as? NSView,
                responder.isDescendant(of: root)
            else { return }
            window.makeFirstResponder(nil)
        }
    }
}

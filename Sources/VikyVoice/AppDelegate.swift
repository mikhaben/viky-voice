import AppKit

/// Owns every post-launch side effect that `VikyVoiceApp.init` used to run, now that there's no
/// SwiftUI `App` to run it: creates `AppState`, wires the global hotkey, hands `AppState` to
/// `WindowManager`, and holds the menu-bar status item controller strongly for the app's lifetime.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState?
    private var statusItemController: StatusItemController?
    private var meetingLiveWindowController: MeetingLiveWindowController?
    private var lifecycleObserver: SystemLifecycleObserver?
    private var memoryPressureMonitor: MemoryPressureMonitor?
    private let assembly: VoiceAssembly

    init(assembly: VoiceAssembly) {
        self.assembly = assembly
        super.init()
        assembly.modelStores.becomeAppStores()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Seed debug mode first, before any subsystem logs, so the launch line and everything after it
        // reach the session file when debug mode is on (this also opens the sink if it's enabled).
        _ = DebugModeController.shared
        // Before the first model can be written: marks the models directory as excluded from
        // Time Machine and iCloud.
        AppDataLocations.excludeModelsFromBackup()
        // Delete stale take-residue files left by a crashed recording: `*-take.wav` temp files in
        // the system temp dir and `*-inprogress.m4a` siblings in the recordings dir. Only app-minted
        // name shapes older than 1 hour are touched — never anything else the user may have put there.
        sweepTempResidue()
        // The launch-at-login toggle is fire-and-forget on the way out (every error swallowed, a
        // dev build unregisters instead of registering) and the user can remove the item in System
        // Settings without telling us — so read the truth back before anything renders it.
        LoginItem.reconcileAtLaunch()
        let bundle = Bundle.main
        let version = AppVersion.current
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let engine =
            switch assembly.modelStores.lifecycle {
            case .engine: "swift"
            case .rust: "rust"
            case .unavailable: "unavailable"
            }
        Log.event(
            .app, .info,
            "app.launch version=\(version) build=\(build) pid=\(ProcessInfo.processInfo.processIdentifier) "
                + "os=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) "
                + "debug=\(DebugSink.isEnabled) engine=\(engine)")

        // Let the widget's cursor writes survive while another app is frontmost (see BackgroundCursor).
        BackgroundCursor.enable()
        let (_, appState, meetingCoordinator) = compose()
        Task { try? await meetingCoordinator.speakerStore.load() }
        Task { await meetingCoordinator.load() }
        let meetingLiveWindow = MeetingLiveWindowController(
            coordinator: meetingCoordinator, speakers: meetingCoordinator.speakerStore)
        meetingLiveWindowController = meetingLiveWindow
        StatusWidgetController.shared.meetingLiveWindow = meetingLiveWindow
        RecordingShortcuts.configure(appState: appState)
        appState.configureHotkey()
        // Warm the resident local model (when local dictation is the active setup) so the first
        // take after launch doesn't pay the load; self-gates on provider == .local.
        appState.prewarmLocalModelIfNeeded()
        WindowManager.shared.configure(appState: appState)
        statusItemController = StatusItemController()
        statusItemController?.appState = appState
        statusItemController?.meetingLiveWindow = meetingLiveWindow
        StatusMenuSelectors.shared.appState = appState
        #if DEBUG
            let uiFixture = ProcessInfo.processInfo.environment["VIKY_UI_FIXTURE"]
            let configuresLiveSurfaces = uiFixture == nil
        #else
            let configuresLiveSurfaces = true
        #endif
        if configuresLiveSurfaces {
            appState.bluetoothMicReuse.install(DictationSessionFactory.bluetoothHold)
            StatusWidgetController.shared.configure(appState: appState)
        }
        // Sleep/wake and display changes can leave the widget panel with a dead backing and the
        // local model evicted; recover both once the system has settled.
        let lifecycleObserver = SystemLifecycleObserver(
            onSleep: { [weak appState] in
                Task { @MainActor in await appState?.handleSystemSleep() }
            },
            onSettled: { [weak appState] in
                StatusWidgetController.shared.rebuildPanelIfIdle()
                appState?.prewarmLocalModelIfNeeded()
            })
        lifecycleObserver.start()
        self.lifecycleObserver = lifecycleObserver
        let memoryPressureMonitor = assembly.makeMemoryPressureMonitor(for: appState)
        memoryPressureMonitor.start()
        self.memoryPressureMonitor = memoryPressureMonitor
        if configuresLiveSurfaces { MCPServerController.shared.configure(appState: appState) }
        // Touch the license manager at launch so the trial-start date is stamped on first RUN,
        // not first Settings open — otherwise a user who never opens the window never starts it.
        LicenseManager.shared.refresh()
        UpdateChecker.shared.start()
        #if DEBUG
            if let fixture = uiFixture {
                let pane: Pane = fixture == "general" ? .general : .meetings
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    WindowManager.shared.show(pane: pane)
                }
            } else if !UserDefaults.standard.setting(
                SettingsKeys.onboardingCompleted, default: SettingsDefaults.onboardingCompleted)
            {
                OnboardingWindowController.shared.present()
            }
        #else
            if !UserDefaults.standard.setting(
                SettingsKeys.onboardingCompleted, default: SettingsDefaults.onboardingCompleted)
            {
                OnboardingWindowController.shared.present()
            }
        #endif
    }

    func compose() -> (VoiceAssembly, AppState, MeetingCoordinator) {
        let appState = assembly.makeAppState()
        self.appState = appState
        return (assembly, appState, assembly.makeMeetingCoordinator(for: appState))
    }

    /// Deletes stale take-residue files left behind by a crashed recording — `*-take.wav` temp
    /// files in the system temp directory and `*-inprogress.m4a` siblings in the recordings
    /// directory. Only files matching the app-minted UUID-prefixed name shape that are older than
    /// 1 hour are removed; everything else in a user-configured recordings folder is left untouched.
    private func sweepTempResidue() {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let oneHourAgo = Date().addingTimeInterval(-3600)
            // Stale WAV temp files from an encode that never finished.
            let tempURLs: [URL] =
                (try? fm.contentsOfDirectory(
                    at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles])) ?? []
            for url in tempURLs where url.lastPathComponent.hasSuffix("-take.wav") {
                if let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                    let mod = attrs.contentModificationDate, mod < oneHourAgo
                {
                    try? fm.removeItem(at: url)
                }
            }
            // Stale in-progress AAC siblings in the recordings directory.
            Self.removeInProgressRecordings(in: Store.recordingsDirectory, modifiedBefore: oneHourAgo)
        }
    }

    nonisolated static func removeInProgressRecordings(in recordings: URL, modifiedBefore cutoff: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: recordings.path) else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let recURLs: [URL] =
            (try? fm.contentsOfDirectory(
                at: recordings, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        for url in recURLs where isInProgressRecordingName(url.lastPathComponent) {
            if let attrs = try? url.resourceValues(forKeys: keys),
                attrs.isRegularFile == true, attrs.isSymbolicLink == false,
                let mod = attrs.contentModificationDate, mod < cutoff
            {
                try? fm.removeItem(at: url)
            }
        }
    }

    private nonisolated static func isInProgressRecordingName(_ name: String) -> Bool {
        let suffix = "-inprogress.m4a"
        guard name.hasSuffix(suffix) else { return false }
        let prefix = String(name.dropLast(suffix.count))
        return UUID(uuidString: prefix)?.uuidString == prefix
    }

    /// Every quit path calls `NSApplication.terminate(nil)` directly, so this is the only chance
    /// to let an in-flight recordings save land on disk before the process exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else { return .terminateNow }
        Task { @MainActor in
            let quitStart = Date()
            Log.event(.app, .info, "app.quit.begin")
            guard
                await Self.prepareToQuit(
                    appState: appState,
                    reopenTextModel: { LocalTextModelStore.shared.reopenAdmission() },
                    unloadTextModel: { await LocalTextModelStore.shared.shutdown() })
            else {
                NSApplication.shared.reply(toApplicationShouldTerminate: false)
                return
            }
            // pick up whatever the salvage/settle just added
            await Self.bounded(.seconds(5), step: "flushSalvage") { await appState.store.flush() }
            // Release the listener port before we go, but never let a wedged stop make the app
            // unquittable. `shutdown()` bridges NIO futures that ignore task cancellation, so a stuck
            // stop can only be abandoned, not cancelled — a `withTaskGroup` race would still block on
            // it at scope exit. Instead we race shutdown against a 5 s deadline and reply from whichever
            // fires first; a wedged shutdown task is left running for the exiting process to reclaim.
            let mcpServer = MCPServerController.shared
            let shutdownTask = Task { await mcpServer.shutdown() }
            var mcpCompleted = false
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumer = QuitResumer(continuation)
                Task {
                    await shutdownTask.value
                    mcpCompleted = true
                    resumer.resume()
                }
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    resumer.resume()
                }
            }
            Log.event(
                .app, .info,
                "app.quit.end mcpShutdown=\(mcpCompleted ? "completed" : "timedOut") "
                    + "totalMs=\(Log.elapsedMs(since: quitStart))")
            // Flush and close the debug sink last so the quit tail (through app.quit.end) reaches disk;
            // bounded ~500 ms — mirrors the MCP race so a wedged write can't hang quit. Finish the
            // ingress first so the drain's `for await` can terminate and `flushAndClose` won't hang.
            DebugSink.fileSink.finishIngress()
            let closeTask = Task { await DebugSink.fileSink.flushAndClose() }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let resumer = QuitResumer(c)
                Task {
                    await closeTask.value
                    resumer.resume()
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    resumer.resume()
                }
            }
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension AppDelegate {
    static let textModelQuitDeadline: Duration = .seconds(5)
    static let voiceSampleQuitDeadline: Duration = .seconds(5)

    @MainActor
    static func prepareToQuit(
        appState: AppState, textModelDeadline: Duration = textModelQuitDeadline,
        voiceSampleDeadline: Duration = voiceSampleQuitDeadline,
        reopenTextModel: @escaping @MainActor () -> Void,
        unloadTextModel: @escaping @MainActor () async -> Void
    ) async -> Bool {
        appState.bluetoothMicReuse.suspendAdmission()
        // Completed history lands first: if the system kills the app during the bounded
        // settle below (shutdown deadline), everything already dictated is safe on disk.
        await bounded(.seconds(5), step: "flushHistory") { await appState.store.flush() }
        // A live meeting settles next; the coordinator bounds its own stop and leaves the recovery
        // archives in place when the deadline wins.
        await appState.meetingCoordinator?.prepareForQuit(deadline: .seconds(5))
        await appState.salvageActiveRecordingForQuit()
        await appState.settleInFlightDelivery()
        await appState.speech.stopAndWait()
        guard await bounded(textModelDeadline, step: "unloadTextModel", unloadTextModel) else {
            appState.reopenAfterDeclinedQuit()
            appState.speech.resumeAdmission()
            reopenTextModel()
            Log.event(.app, .error, "app.quit.declined reason=textModelStillStopping")
            Task {
                await Notifier.notify(
                    title: "Viky Voice didn't quit",
                    body: "The on-device text model is still stopping. Try quitting again in a moment.")
            }
            return false
        }
        await bounded(voiceSampleDeadline, step: "discardVoiceSamples") {
            await appState.voiceSampleFiles.discardAll()
        }
        return true
    }

    /// Races one quit step against a deadline and returns which won, so no single step can make the
    /// app unquittable. `store.flush()` needed this as much as the MCP shutdown did: it awaits
    /// three file writes plus every pending disposal, and the recordings directory is
    /// user-configurable — a stalled network volume there used to hang quit indefinitely.
    ///
    /// Same shape as the MCP race above, and for the same reason: a `withTaskGroup` race would
    /// still block on the stuck child at scope exit, so the loser is abandoned for the exiting
    /// process to reclaim rather than awaited.
    @MainActor
    @discardableResult
    static func bounded(
        _ deadline: Duration, step: String, _ work: @escaping @MainActor () async -> Void
    ) async -> Bool {
        let task = Task { @MainActor in await work() }
        var completed = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumer = QuitResumer(continuation)
            Task {
                await task.value
                completed = true
                resumer.resume()
            }
            Task {
                try? await Task.sleep(for: deadline)
                resumer.resume()
            }
        }
        if !completed {
            Log.event(.app, .error, "app.quit.step step=\(step) outcome=timedOut")
        }
        return completed
    }
}

/// Resumes a quit continuation exactly once, from whichever of the shutdown or deadline task fires
/// first. `@MainActor` isolation makes the once-guard race-free without a lock.
@MainActor
private final class QuitResumer {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

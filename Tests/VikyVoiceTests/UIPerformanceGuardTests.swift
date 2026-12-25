import AVFoundation
import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("UI performance regression guards", .serialized, IsolatedSettings())
struct UIPerformanceGuardTests {
    @Test("control probes stay unmounted when probe policy is off and mount in test hosts")
    func controlProbesOmittedOutsideTestHosts() {
        _ = NSApplication.shared

        func mountAndCountProbes() -> Int {
            let content = VStack {
                ActionButton("Save") {}
                IconButton(systemName: "xmark", accessibilityLabel: "Close") {}
                SelectControl(options: [("One", 1), ("Two", 2)], selection: .constant(1))
                ThemeToggle(isOn: .constant(true), label: "Enabled")
                ThemeColorPicker(options: AppTheme.folio.colorOptions, selection: .constant(.lilac))
                DisclosureCountButton(title: "2 parts", subject: "parts", isExpanded: .constant(false))
            }
            .themed(.folio, colorScheme: .light)
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
            host.layoutSubtreeIfNeeded()
            return AccessibilityTestSupport.allProbes(in: host).count
        }

        let shippedCount = ControlProbePolicy.$isEnabledOverride.withValue(false) {
            mountAndCountProbes()
        }
        #expect(shippedCount == 0)

        let testHostCount = mountAndCountProbes()
        #expect(testHostCount >= 6)
    }

    @Test("meeting summary hash skips meetings without summaries and caches until segments, names or summary change")
    func meetingSummaryHashCachingAndInvalidation() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "hash-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        final class NameBox {
            var value = ["speaker-1": "Ada"]
        }

        let store = MeetingStore(rootURL: root)
        let currentNames = NameBox()
        let runner = MeetingSummaryRunner(
            isInstalled: { _ in true },
            waitUntilInstalled: { _ in },
            generate: { _, _, _ in "Summary: ok" },
            names: { currentNames.value }
        )
        let scheduler = MeetingSummaryScheduler(store: store, runner: runner)

        var entry = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            startedAt: Date(timeIntervalSince1970: 1_724_500_000),
            processing: MeetingProcessingSnapshot(
                speakerLabels: true,
                cleanupEnabled: false,
                cleanupProvider: .groq,
                cleanupModel: "llama",
                summaryModelID: LocalTextModelCatalog.qwen3Instruct.id
            )
        )
        entry.state = .completed
        entry.enhancement = .done
        entry.primaryTranscriptionComplete = true
        entry.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 4, text: "First line", speakerID: "speaker-1"
                ))
        ]
        try await store.persist(entry)

        for _ in 0..<10 {
            let display = MeetingSummaryDisplay.resolve(
                entry: entry,
                load: store.summaries[entry.id],
                currentSourceHash: scheduler.currentSourceHash(for: entry),
                isRunning: false,
                saveFailure: nil
            )
            #expect(display == .pending)
        }
        #expect(scheduler.hashComputationsForTesting == 0)

        let initialHash = MeetingSummarySource(segments: entry.segments, names: currentNames.value).hash
        try await store.writeSummary(
            MeetingSummaryRecord(
                modelID: LocalTextModelCatalog.qwen3Instruct.id,
                sourceHash: initialHash,
                phase: .ready(text: "Summary: initial", generatedAt: .now)
            ),
            for: entry.id
        )

        for _ in 0..<10 {
            let display = MeetingSummaryDisplay.resolve(
                entry: entry,
                load: store.summaries[entry.id],
                currentSourceHash: scheduler.currentSourceHash(for: entry),
                isRunning: false,
                saveFailure: nil
            )
            #expect(display == .ready(text: "Summary: initial"))
        }
        #expect(scheduler.hashComputationsForTesting == 1)

        currentNames.value["speaker-1"] = "Grace"
        let staleAfterRename = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: store.summaries[entry.id],
            currentSourceHash: scheduler.currentSourceHash(for: entry),
            isRunning: false,
            saveFailure: nil
        )
        #expect(staleAfterRename == .stale)
        #expect(scheduler.hashComputationsForTesting == 2)

        _ = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: store.summaries[entry.id],
            currentSourceHash: scheduler.currentSourceHash(for: entry),
            isRunning: false,
            saveFailure: nil
        )
        #expect(scheduler.hashComputationsForTesting == 2)

        entry.segments.append(
            try #require(
                MeetingTranscriptSegment(
                    source: .microphone, startSeconds: 4, endSeconds: 8, text: "Second line", speakerID: nil
                ))
        )
        let staleAfterSegment = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: store.summaries[entry.id],
            currentSourceHash: scheduler.currentSourceHash(for: entry),
            isRunning: false,
            saveFailure: nil
        )
        #expect(staleAfterSegment == .stale)
        #expect(scheduler.hashComputationsForTesting == 3)

        let updatedHash = MeetingSummarySource(segments: entry.segments, names: currentNames.value).hash
        try await store.writeSummary(
            MeetingSummaryRecord(
                modelID: LocalTextModelCatalog.qwen3Instruct.id,
                sourceHash: updatedHash,
                phase: .ready(text: "Summary: refreshed", generatedAt: .now)
            ),
            for: entry.id
        )
        let readyAfterSummaryWrite = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: store.summaries[entry.id],
            currentSourceHash: scheduler.currentSourceHash(for: entry),
            isRunning: false,
            saveFailure: nil
        )
        #expect(readyAfterSummaryWrite == .ready(text: "Summary: refreshed"))
        #expect(scheduler.hashComputationsForTesting == 4)
    }

    @Test("system voices list off the main thread, avoid wrong name before load and refresh on voice change")
    func systemVoicesLoadOffMainThreadAndRefresh() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let defaults = SettingsPreferences.defaults
        defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("com.apple.voice.compact.en-US.Samantha", forKey: SettingsKeys.ttsVoice)

        let phase = Mutex(0)
        TTSCatalog.setSystemVoiceEnumeratorForTesting {
            let current = phase.withLock { $0 }
            if current == 0 {
                return [
                    STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")
                ]
            }
            return [
                STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)"),
                STTModelOption(id: "com.apple.voice.compact.en-GB.Daniel", displayName: "Daniel (en-GB)"),
            ]
        }
        defer { TTSCatalog.setSystemVoiceEnumeratorForTesting(nil) }

        let store = IsolatedStore().store
        let appState = AppState(store: store)
        let view = VoiceSettingsView(appState: appState, defaults: defaults, keychainBackend: InMemoryKeychain())
            .defaultAppStorage(defaults)
            .themed(.folio, colorScheme: .light)

        let host = NSHostingView(rootView: view)
        let window = WindowManager.makeWindow(frame: NSRect(x: 40, y: 40, width: 640, height: 520))
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        host.layoutSubtreeIfNeeded()
        let initialProbe = AccessibilityTestSupport.find(in: host, label: "Voice", role: .popUpButton)
        #expect(initialProbe?.probeValue != "System Default")

        let loaded = await Self.waitUntil {
            TTSCatalog.systemVoiceEnumerationCountsForTesting.background >= 1
                && AccessibilityTestSupport.find(in: host, label: "Voice", role: .popUpButton)?.probeValue
                    == "Samantha (en-US)"
        }
        #expect(loaded)
        #expect(TTSCatalog.systemVoiceEnumerationCountsForTesting.mainThread == 0)

        let bgBeforeChange = TTSCatalog.systemVoiceEnumerationCountsForTesting.background
        phase.withLock { $0 = 1 }
        NotificationCenter.default.post(name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
        let refreshed = await Self.waitUntil {
            TTSCatalog.systemVoiceEnumerationCountsForTesting.background > bgBeforeChange
                && TTSCatalog.cachedSystemVoices()?.contains(where: { $0.displayName == "Daniel (en-GB)" }) == true
        }
        #expect(refreshed)
        #expect(TTSCatalog.systemVoiceEnumerationCountsForTesting.mainThread == 0)
    }

    @Test("main window hosting view disables size negotiation while preserving AppKit resize limits")
    func mainWindowDisablesSizeNegotiationWithSameResizeLimits() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let store = IsolatedStore().store
        let appState = AppState(store: store)
        let manager = WindowManager(
            defaults: SettingsPreferences.defaults,
            keychainBackend: InMemoryKeychain(),
            presentWindow: { $0.orderFrontImperceptibly() },
            onCloseWindow: {}
        )
        manager.configure(appState: appState)
        manager.show(pane: .recordings)
        defer { manager.close() }

        guard let window = manager.activeWindowForTesting,
            let host = window.contentView as? NSHostingView<MainWindowView>
        else {
            Issue.record("Expected hosted main window")
            return
        }

        #expect(host.sizingOptions == [])
        #expect(window.minSize == WindowManager.minimumSize)
        #expect(window.contentMinSize == WindowManager.minimumSize)
        #expect(window.frame.size == WindowManager.defaultSize)

        let clamped = window.delegate?.windowWillResize?(window, to: NSSize(width: 400, height: 300))
        #expect(clamped == WindowManager.minimumSize)

        let larger = NSSize(width: 1120, height: 840)
        let allowed = window.delegate?.windowWillResize?(window, to: larger)
        #expect(allowed == larger)
        window.setFrame(NSRect(origin: window.frame.origin, size: larger), display: false)
        #expect(window.frame.size == larger)
    }

    @Test("microphones list off the main thread without flashing unavailable before load and refresh on connect")
    func microphonesLoadOffMainThreadWithoutEmptyFlash() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let defaults = SettingsPreferences.defaults
        defaults.set("usb-mic-1", forKey: SettingsKeys.inputDeviceID)
        defaults.set("usb-model-1", forKey: SettingsKeys.inputDeviceModelID)

        let phase = Mutex(0)
        RecordingMicrophoneCache.setSnapshotLoaderForTesting {
            let current = phase.withLock { $0 }
            if current == 0 {
                return RecordingMicrophoneSnapshot(
                    devices: [MicrophoneDevice(id: "usb-mic-1", name: "Studio USB Mic", modelID: "usb-model-1")],
                    defaultDeviceID: "usb-mic-1",
                    bluetoothIDs: []
                )
            }
            return RecordingMicrophoneSnapshot(
                devices: [
                    MicrophoneDevice(id: "usb-mic-1", name: "Studio USB Mic", modelID: "usb-model-1"),
                    MicrophoneDevice(id: "desk-mic-2", name: "Desk Condenser", modelID: "desk-model-2"),
                ],
                defaultDeviceID: "usb-mic-1",
                bluetoothIDs: []
            )
        }
        defer { RecordingMicrophoneCache.setSnapshotLoaderForTesting(nil) }

        let store = IsolatedStore().store
        let appState = AppState(store: store)
        let view = RecordingSettingsView(appState: appState, defaults: defaults)
            .defaultAppStorage(defaults)
            .themed(.folio, colorScheme: .light)

        let host = NSHostingView(rootView: view)
        let window = WindowManager.makeWindow(frame: NSRect(x: 40, y: 40, width: 640, height: 520))
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        host.layoutSubtreeIfNeeded()
        let initialProbe = AccessibilityTestSupport.find(in: host, label: "Microphone", role: .popUpButton)
        #expect(initialProbe?.probeValue != "Unavailable pinned microphone")

        let loaded = await Self.waitUntil {
            RecordingMicrophoneCache.enumerationCountsForTesting.background >= 1
                && AccessibilityTestSupport.find(in: host, label: "Microphone", role: .popUpButton)?.probeValue
                    == "Studio USB Mic"
        }
        #expect(loaded)
        #expect(RecordingMicrophoneCache.enumerationCountsForTesting.mainThread == 0)

        let bgBeforeConnect = RecordingMicrophoneCache.enumerationCountsForTesting.background
        phase.withLock { $0 = 1 }
        NotificationCenter.default.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        let refreshed = await Self.waitUntil {
            RecordingMicrophoneCache.enumerationCountsForTesting.background > bgBeforeConnect
                && RecordingMicrophoneCache.cachedSnapshot()?.devices.contains(where: { $0.id == "desk-mic-2" })
                    == true
        }
        #expect(refreshed)
        #expect(RecordingMicrophoneCache.enumerationCountsForTesting.mainThread == 0)
    }

    @Test("warmed widget style previews reuse shared widget shaders without local Metal compilation")
    func warmedWidgetPreviewsReuseSharedShaders() async {
        let cache = WidgetStylePreviewCache()
        await cache.warm(.ink)
        for style in WidgetStyle.allCases {
            _ = cache.image(for: style, colors: .lilac, isDark: false)
        }
        #expect(cache.localShaderCompilationsForTesting == 0)
    }

    @Test("every pane conforms to MainWindowPage visibility contract")
    func everyPaneConformsToMainWindowPageContract() {
        for pane in Pane.allCases {
            #expect(MainWindowPageRegistry.pageType(for: pane).pane == pane)
        }
    }

    @Test("unvisited pages pre-warm when quiet, kept pages skip hidden updates and drop on look or close")
    func keptPagesBuildOnceSkipHiddenUpdatesAndDropOnLookOrClose() async throws {
        let hooks = MainWindowPageHooks()
        hooks.initialWarmDelay = .milliseconds(30)
        hooks.initialWarmStepDelay = .milliseconds(10)
        hooks.quietPrepareDelay = .milliseconds(40)
        var builtPanes: [Pane] = []
        var preparedPanes: [Pane] = []
        var promotedPanes: [Pane] = []
        var bodyEvaluatedPanes: [Pane] = []
        var dataEvaluatedPanes: [Pane] = []
        hooks.onHostedPageBuilt = { builtPanes.append($0) }
        hooks.onHostedPagePrepared = { preparedPanes.append($0) }
        hooks.onHostedPagePromoted = { promotedPanes.append($0) }
        hooks.onHostedPageBodyEvaluated = { bodyEvaluatedPanes.append($0) }
        hooks.onPageDataEvaluated = { dataEvaluatedPanes.append($0) }
        let fixture = try await NavigationPinFixture(size: NSSize(width: 940, height: 680), hooks: hooks)
        defer { fixture.tearDown() }

        #expect(builtPanes == [.recordings])
        let allPreWarmed = await Self.waitUntil(seconds: 5) {
            preparedPanes.count == Pane.allCases.count - 1
        }
        #expect(allPreWarmed)

        builtPanes.removeAll()
        preparedPanes.removeAll()
        promotedPanes.removeAll()
        for pane in Pane.allCases where pane != .recordings {
            await fixture.select(pane)
        }
        #expect(builtPanes.isEmpty)
        #expect(preparedPanes.isEmpty)
        #expect(promotedPanes.count == Pane.allCases.count - 1)

        promotedPanes.removeAll()
        for pane in [Pane.recordings, .general, .meetings, .appearance] {
            await fixture.select(pane)
        }
        #expect(builtPanes.isEmpty)
        #expect(preparedPanes.isEmpty)
        #expect(promotedPanes == [.recordings, .general, .meetings, .appearance])

        await fixture.select(.general)
        fixture.pump(milliseconds: 60)
        bodyEvaluatedPanes.removeAll()
        dataEvaluatedPanes.removeAll()

        for index in 0..<5 {
            fixture.store.addRecording(
                RecordingEntry(
                    id: UUID(),
                    date: Date(),
                    duration: 2.0,
                    transcript: "Hidden mutation test \(index)",
                    provider: "Local",
                    model: "whisper",
                    fileName: "hidden-check-\(index).wav"
                )
            )
            fixture.pump(milliseconds: 20)
        }
        let entry = try await fixture.coordinator.store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            startedAt: Date(),
            processing: MeetingProcessingSnapshot(
                speakerLabels: false,
                cleanupEnabled: false,
                cleanupProvider: .groq,
                cleanupModel: "llama",
                summaryModelID: nil
            )
        )
        try await fixture.coordinator.store.persist(entry)
        fixture.pump(milliseconds: 100)

        #expect(!dataEvaluatedPanes.contains(.recordings))
        #expect(!dataEvaluatedPanes.contains(.meetings))
        #expect(!bodyEvaluatedPanes.contains(.recordings))
        #expect(!bodyEvaluatedPanes.contains(.meetings))

        let container = try #require(Self.findHostedPagesContainer(in: fixture.host))
        let visibleHosts = container.subviews.filter { !$0.isHidden }
        #expect(visibleHosts.count == 1)
        let accessibleHosts = (container.accessibilityChildren() as? [NSView]) ?? []
        #expect(accessibleHosts.count == 1)
        #expect(accessibleHosts.first === visibleHosts.first)
        if let hit = container.hitTest(NSPoint(x: container.bounds.midX, y: container.bounds.midY)) {
            #expect(hit.isDescendant(of: visibleHosts[0]))
        }

        fixture.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 20)
        builtPanes.removeAll()
        await fixture.select(.recordings)
        #expect(builtPanes == [.recordings])

        await fixture.select(.about)
        fixture.window.contentView = nil
        fixture.pump(milliseconds: 40)
        fixture.window.contentView = fixture.host
        fixture.host.layoutSubtreeIfNeeded()
        fixture.pump(milliseconds: 40)

        builtPanes.removeAll()
        await fixture.select(.recordings)
        #expect(builtPanes == [.recordings])
    }

    @Test("closing main and meeting live windows releases windows, hosting views and preview Metal objects")
    func closingWindowsReleasesWindowHostingAndPreviewMetal() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "window-release-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = IsolatedStore().store
        let appState = AppState(store: store)
        let manager = WindowManager(
            defaults: SettingsPreferences.defaults,
            keychainBackend: InMemoryKeychain(),
            presentWindow: { window in
                window.ignoresMouseEvents = true
                window.orderFrontImperceptibly()
            },
            onCloseWindow: {}
        )
        manager.configure(appState: appState)
        final class WeakViewBox {
            weak var view: NSView?
            init(_ view: NSView) { self.view = view }
        }
        weak var weakWindow: GlassWindow?
        weak var weakHost: NSView?
        var weakPageHosts: [WeakViewBox] = []
        autoreleasepool {
            manager.show(pane: .appearance)
            weakWindow = manager.activeWindowForTesting
            weakHost = manager.activeWindowForTesting?.contentView
        }
        await WidgetStylePreviewCache.shared.warm(.ink)
        Self.pumpSync(milliseconds: 250)
        autoreleasepool {
            if let root = manager.activeWindowForTesting?.contentView,
                let container = Self.findHostedPagesContainer(in: root)
            {
                weakPageHosts = container.subviews.map(WeakViewBox.init)
            }
        }

        #expect(weakWindow != nil)
        #expect(weakHost != nil)
        #expect(!weakPageHosts.isEmpty)
        autoreleasepool {
            manager.close()
        }
        #expect(manager.activeWindowForTesting == nil)
        #expect(WidgetStylePreviewCache.shared.hasRetainedMetalResourcesForTesting == false)
        let releasedMain = await Self.waitUntil(seconds: 2) {
            weakWindow == nil && weakHost == nil && weakPageHosts.allSatisfy { $0.view == nil }
        }
        #expect(releasedMain)

        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root), speakerStore: speakers
        ) { _, _, _ in ScriptedMeetingSession() }
        let liveController = MeetingLiveWindowController(
            coordinator: coordinator,
            speakers: speakers,
            defaults: SettingsPreferences.defaults,
            orderFront: { _ in },
            makeKey: { _ in }
        )
        weak var weakLivePanel: NSPanel?
        autoreleasepool {
            liveController.show()
            weakLivePanel = liveController.activePanelForTesting
        }
        #expect(weakLivePanel != nil)
        autoreleasepool {
            liveController.close()
        }
        #expect(liveController.activePanelForTesting == nil)
        let releasedLive = await Self.waitUntil(seconds: 2) {
            weakLivePanel == nil
        }
        #expect(releasedLive)
    }

    @Test("saved window frame is ignored when its display is no longer connected")
    func savedWindowFrameIgnoredWhenOffScreen() {
        let laptop = NSRect(x: 0, y: 0, width: 1512, height: 950)
        let onScreen = NSRect(x: 200, y: 120, width: 940, height: 750)
        let offScreen = NSRect(x: 2400, y: 120, width: 940, height: 750)
        let sliver = NSRect(x: 1500, y: 120, width: 940, height: 750)

        #expect(WindowManager.restorableFrame(for: onScreen, screens: [laptop]) == onScreen)
        #expect(WindowManager.restorableFrame(for: offScreen, screens: [laptop]) == nil)
        #expect(WindowManager.restorableFrame(for: sliver, screens: [laptop]) == nil)
    }

    @Test("a late cancelled system voice enumeration cannot replace a newer voice list")
    func lateCancelledSystemVoiceEnumerationCannotReplaceNewerList() async {
        let firstStarted = Mutex(false)
        let releaseFirst = DispatchSemaphore(value: 0)
        let callIndex = Mutex(0)
        TTSCatalog.setSystemVoiceEnumeratorForTesting {
            let current = callIndex.withLock { value -> Int in
                value += 1
                return value
            }
            if current == 1 {
                firstStarted.withLock { $0 = true }
                _ = releaseFirst.wait(timeout: .now() + 2)
                return [STTModelOption(id: "stale-voice", displayName: "Stale Voice")]
            }
            return [STTModelOption(id: "fresh-voice", displayName: "Fresh Voice")]
        }
        defer { TTSCatalog.setSystemVoiceEnumeratorForTesting(nil) }

        let firstTask = Task { await TTSCatalog.loadSystemVoices(forceRefresh: true) }
        let started = await Self.waitUntil { firstStarted.withLock { $0 } }
        #expect(started)
        let newer = await TTSCatalog.loadSystemVoices(forceRefresh: true)
        #expect(newer.map(\.id) == ["fresh-voice"])

        releaseFirst.signal()
        _ = await firstTask.value
        #expect(TTSCatalog.cachedSystemVoices()?.map(\.id) == ["fresh-voice"])
    }

    @Test("Probe I: opening Recording refreshes a default microphone changed after window opened")
    func recordingRefreshesDefaultMicrophoneChangedAfterWindowOpened() async throws {
        let defaultSwitched = Mutex(false)
        RecordingMicrophoneCache.setSnapshotLoaderForTesting {
            let bluetooth = defaultSwitched.withLock { $0 }
            return RecordingMicrophoneSnapshot(
                devices: [
                    MicrophoneDevice(id: "built", name: "Built-in", modelID: "b"),
                    MicrophoneDevice(id: "pods", name: "AirPods", modelID: "p"),
                ],
                defaultDeviceID: bluetooth ? "pods" : "built",
                bluetoothIDs: ["pods"]
            )
        }
        defer { RecordingMicrophoneCache.setSnapshotLoaderForTesting(nil) }

        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        let warmed = await Self.waitUntil(seconds: 2) {
            RecordingMicrophoneCache.cachedSnapshot()?.defaultDeviceID == "built"
        }
        #expect(warmed)
        defaultSwitched.withLock { $0 = true }
        await fixture.select(.recording)
        let refreshed = await Self.waitUntil(seconds: 2) {
            RecordingMicrophoneCache.cachedSnapshot()?.defaultDeviceID == "pods"
        }
        #expect(refreshed)
        #expect(RecordingMicrophoneCache.enumerationCountsForTesting.mainThread == 0)
    }

    @Test("Probe J: returning to a prepared page refreshes changed data before first frame commits")
    func promotedPreparedPageRefreshesChangedDataBeforeFirstFrameCommits() async throws {
        let hooks = MainWindowPageHooks()
        hooks.quietPrepareDelay = .milliseconds(40)
        var evaluated = false
        var promotedRecordings = false
        hooks.onPageDataEvaluated = { if $0 == .recordings { evaluated = true } }
        hooks.onHostedPagePromoted = { if $0 == .recordings { promotedRecordings = true } }

        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        await fixture.select(.recordings)
        await fixture.select(.general)
        fixture.pump(milliseconds: 40)

        fixture.store.addRecording(
            RecordingEntry(
                id: UUID(),
                date: Date(),
                duration: 2,
                transcript: "Fresh before frame 1",
                provider: "Local",
                model: "whisper",
                fileName: "fresh-frame1.wav"
            )
        )
        fixture.pump(milliseconds: 60)
        #expect(!evaluated)

        var commits: [(visibleHosts: Int, refreshed: Bool)] = []
        var active = false
        let host = fixture.host
        let observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            3_000_000
        ) { _, _ in
            MainActor.assumeIsolated {
                guard active, commits.count < 8 else { return }
                let container = Self.findHostedPagesContainer(in: host)
                let visible = container?.subviews.filter { !$0.isHidden && $0.alphaValue > 0 }.count ?? 0
                commits.append((visible, evaluated))
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }

        let selection = fixture.selection
        DispatchQueue.main.async {
            active = true
            selection.pane = .recordings
        }
        let sawCommit = await Self.waitUntil(seconds: 2) { !commits.isEmpty && evaluated }
        #expect(sawCommit)
        #expect(promotedRecordings)
        let firstVisibleCommit = commits.first { $0.visibleHosts >= 1 }
        #expect(firstVisibleCommit?.refreshed == true)
    }

    @Test("N1: invisible meeting row action buttons cannot be clicked")
    func invisibleMeetingRowActionsCannotBeClicked() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        fixture.defaults.set(LibraryViewMode.list.rawValue, forKey: SettingsKeys.meetingsViewMode)
        await fixture.select(.meetings)
        fixture.pump(milliseconds: 200)

        let deleteProbe = try #require(
            AccessibilityTestSupport.allProbes(in: fixture.host).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.probeLabel == "Delete meeting"
            }
        )
        let centerInWindow = deleteProbe.convert(
            NSPoint(x: deleteProbe.bounds.midX, y: deleteProbe.bounds.midY),
            to: nil
        )
        for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: eventType,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: fixture.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) {
                fixture.window.sendEvent(event)
            }
        }
        fixture.pump(milliseconds: 250)
        #expect(fixture.window.sheets.isEmpty)
        #expect(fixture.window.attachedSheet == nil)
    }

    @Test("N4: leaving a page mid-scroll does not block later preparation or poll during live scroll")
    func leavingPageMidScrollDoesNotBlockPreparation() async throws {
        let hooks = MainWindowPageHooks()
        hooks.initialWarmDelay = .milliseconds(400)
        hooks.quietPrepareDelay = .milliseconds(180)
        hooks.typingQuietDelay = .milliseconds(180)
        var prepared: [Pane] = []
        var quietWakes = 0
        hooks.onHostedPagePrepared = { prepared.append($0) }
        hooks.onQuietLoopWake = { quietWakes += 1 }
        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        let scroll = try #require(fixture.scrollableContentScroll())
        prepared.removeAll()
        quietWakes = 0
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        try? await Task.sleep(for: .milliseconds(350))
        fixture.pump(milliseconds: 30)
        #expect(quietWakes == 0)
        #expect(prepared.isEmpty)

        await fixture.select(.general)
        fixture.pump(milliseconds: 60)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)

        let preparedAfterScroll = await fixture.waitUntil(seconds: 2) {
            !prepared.isEmpty
        }
        #expect(preparedAfterScroll)

        await fixture.select(.recordings)
        fixture.pump(milliseconds: 100)
        fixture.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 40)
        prepared.removeAll()
        let secondScroll = try #require(fixture.scrollableContentScroll())
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: secondScroll)
        await fixture.select(.about)

        let preparedWithoutEndNotification = await fixture.waitUntil(seconds: 2.5) {
            !prepared.isEmpty
        }
        #expect(preparedWithoutEndNotification)
    }

    @Test(
        "N6: no page preparation occurs while typing, moving mouse, in a sheet, with a menu, or holding a mouse button")
    func noPagePreparationWhileTypingOrWithSheetOrMenu() async throws {
        let hooks = MainWindowPageHooks()
        hooks.initialWarmDelay = .milliseconds(400)
        hooks.quietPrepareDelay = .milliseconds(180)
        hooks.typingQuietDelay = .milliseconds(700)
        let heldButtons = Mutex(0)
        hooks.pressedMouseButtons = { heldButtons.withLock { $0 } }
        var prepared: [Pane] = []
        hooks.onHostedPagePrepared = { prepared.append($0) }
        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        await fixture.select(.recordings)
        prepared.removeAll()

        let typingStart = Date()
        while Date().timeIntervalSince(typingStart) < 1.0 {
            if let keyEvent = Self.keyDownEvent(characters: "a", keyCode: 0, windowNumber: fixture.window.windowNumber)
            {
                NSApp.sendEvent(keyEvent)
            }
            let stepEnd = Date().addingTimeInterval(0.22)
            while Date() < stepEnd {
                fixture.pump(milliseconds: 10)
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(prepared.isEmpty, "prepared while typing: \(prepared)")

        let resumedAfterTypingPause = await fixture.waitUntil(seconds: 2.5) {
            !prepared.isEmpty
        }
        #expect(resumedAfterTypingPause)

        fixture.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 30)
        prepared.removeAll()
        let moveStart = Date()
        while Date().timeIntervalSince(moveStart) < 0.55 {
            if let moveEvent = NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: 200, y: 200), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: fixture.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ) {
                NSApp.sendEvent(moveEvent)
            }
            fixture.pump(milliseconds: 50)
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(prepared.isEmpty, "prepared while moving mouse: \(prepared)")

        let sheet = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        fixture.window.beginSheet(sheet, completionHandler: nil)
        defer { fixture.window.endSheet(sheet) }
        let sheetTypingStart = Date()
        while Date().timeIntervalSince(sheetTypingStart) < 0.5 {
            if let keyEvent = Self.keyDownEvent(characters: "b", keyCode: 11, windowNumber: sheet.windowNumber) {
                NSApp.sendEvent(keyEvent)
            }
            fixture.pump(milliseconds: 50)
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(prepared.isEmpty, "prepared while sheet open/typing: \(prepared)")
        fixture.window.endSheet(sheet)
        let resumedAfterSheet = await fixture.waitUntil(seconds: 2.5) {
            !prepared.isEmpty
        }
        #expect(resumedAfterSheet)

        fixture.defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 30)
        prepared.removeAll()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        fixture.pump(milliseconds: 350)
        #expect(prepared.isEmpty, "prepared while menu tracking: \(prepared)")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
        let resumedAfterMenu = await fixture.waitUntil(seconds: 2.5) {
            !prepared.isEmpty
        }
        #expect(resumedAfterMenu)

        heldButtons.withLock { $0 = 1 }
        fixture.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 40)
        prepared.removeAll()
        for _ in 0..<8 {
            fixture.pump(milliseconds: 50)
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(prepared.isEmpty, "prepared while external mouse button held: \(prepared)")
        heldButtons.withLock { $0 = 0 }
        let recoveredWithoutEvent = await fixture.waitUntil(seconds: 2.5) {
            !prepared.isEmpty
        }
        #expect(recoveredWithoutEvent)
    }

    @Test("N7: Google voices load once on first visit and hidden Transcription does not redraw during downloads")
    func googleVoicesLoadOnceAndHiddenTranscriptionIgnoresDownloadUpdates() async throws {
        let googleLoads = Mutex(0)
        let failure = EngineFailure(
            module: .stt, kind: .recoverable, code: "offline", message: "Connection timed out."
        )
        let localStore = LocalModelStore(lifecycle: .unavailable(failure))
        var transcriptionBodies = 0
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha")]
        }
        hooks.voiceGoogleVoiceLoader = { _ in
            googleLoads.withLock { $0 += 1 }
            return []
        }
        hooks.transcriptionLocalModels = localStore
        hooks.onTranscriptionBodyEvaluated = { transcriptionBodies += 1 }

        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        fixture.keychain.seed("test-google-key", account: TTSProviderKind.google.keychainAccount)
        fixture.defaults.set(TTSProviderKind.google.rawValue, forKey: SettingsKeys.ttsProvider)
        fixture.defaults.set("gemini-3.8-flash-tts", forKey: SettingsKeys.ttsModel)
        await fixture.select(.voice)
        for _ in 0..<25 {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(googleLoads.withLock { $0 } == 1)

        fixture.defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        await fixture.select(.transcription)
        for _ in 0..<15 {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        }
        await fixture.select(.about)
        for _ in 0..<10 {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        }

        transcriptionBodies = 0
        for model in LocalModelStore.models.prefix(3) {
            await localStore.download(model.id)
        }
        for _ in 0..<10 {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        }
        if let container = Self.findHostedPagesContainer(in: fixture.host) {
            for subview in container.subviews where subview.isHidden {
                #expect(!subview.needsLayout)
                subview.layoutSubtreeIfNeeded()
            }
        }
        #expect(transcriptionBodies == 0)

        await fixture.select(.transcription)
        for _ in 0..<15 {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(transcriptionBodies > 0)
    }

    private static func keyDownEvent(characters: String, keyCode: UInt16, windowNumber: Int) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )
    }

    private static func findHostedPagesContainer(in root: NSView) -> HostedPagesContainerView? {
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let container = view as? HostedPagesContainerView { return container }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    private static func waitUntil(seconds: Double = 2, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            pumpSync(milliseconds: 15)
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private static func pumpSync(milliseconds: Int) {
        let step = Date().addingTimeInterval(Double(milliseconds) / 1000)
        while Date() < step {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}

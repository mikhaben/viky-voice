import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Navigation behavior pin", .serialized, .timeLimit(.minutes(3)), IsolatedSettings())
struct NavigationBehaviorPinTests {
    @Test("leaving and returning to every page resets scroll position")
    func scrollPositionResetsForEveryPage() async throws {
        let fixture = try await NavigationPinFixture(size: NSSize(width: 940, height: 610))
        defer { fixture.tearDown() }

        var testedScrollableCount = 0
        for pane in Pane.allCases {
            await fixture.select(pane)
            if let scroll = fixture.scrollableContentScroll() {
                testedScrollableCount += 1
                let target = min(140, fixture.travel(scroll))
                fixture.scroll(scroll, to: target)
                #expect(scroll.contentView.bounds.minY >= target - 2)

                let other: Pane = pane == .about ? .appearance : .about
                await fixture.select(other)
                await fixture.select(pane)

                let returnedScroll = try #require(fixture.scrollableContentScroll())
                #expect(returnedScroll.contentView.bounds.minY <= 1)
            }
        }
        #expect(testedScrollableCount >= 10)
    }

    @Test("leaving and returning to library pages resets search text")
    func searchTextResetsOnLibraryPages() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        for pane in [Pane.recordings, .meetings, .transformations, .snippets] {
            await fixture.select(pane)
            let field = try #require(fixture.editableTextFields().first)
            fixture.type("alpha", into: field)
            #expect(field.stringValue == "alpha")

            await fixture.select(.about)
            await fixture.select(pane)

            let returnedField = try #require(fixture.editableTextFields().first)
            #expect(returnedField.stringValue.isEmpty)
        }
    }

    @Test("leaving and returning collapses expanded sections across recordings, meeting settings and transcription")
    func expandedSectionsCollapseOnLeave() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.select(.recordings)
        #expect(fixture.clickControl(label: "2 parts", role: .disclosureTriangle))
        let showedParts = await fixture.waitUntil {
            fixture.probe(label: "2 parts", role: .disclosureTriangle)?.probeValue == "Expanded"
        }
        #expect(showedParts)
        await fixture.select(.about)
        await fixture.select(.recordings)
        #expect(fixture.probe(label: "2 parts", role: .disclosureTriangle)?.probeValue == "Collapsed")

        await fixture.select(.meetingSettings)
        if let scroll = fixture.scrollableContentScroll() {
            fixture.scroll(scroll, to: fixture.travel(scroll))
        }
        #expect(fixture.clickControl(label: "1 voice", role: .disclosureTriangle))
        let showedSpeakers = await fixture.waitUntil {
            fixture.probe(label: "1 voice", role: .disclosureTriangle)?.probeValue == "Expanded"
        }
        #expect(showedSpeakers)
        await fixture.select(.about)
        await fixture.select(.meetingSettings)
        if let scroll = fixture.scrollableContentScroll() {
            fixture.scroll(scroll, to: fixture.travel(scroll))
        }
        #expect(fixture.probe(label: "1 voice", role: .disclosureTriangle)?.probeValue == "Collapsed")

        fixture.defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        await fixture.select(.transcription)
        if let scroll = fixture.scrollableContentScroll() {
            fixture.scroll(scroll, to: fixture.travel(scroll))
            fixture.pump(milliseconds: 60)
            fixture.host.layoutSubtreeIfNeeded()
        }
        let addHFProbe = try #require(fixture.probe(label: "Add from Hugging Face…", role: .button))
        addHFProbe.scrollToVisible(addHFProbe.bounds.insetBy(dx: -20, dy: -40))
        fixture.pump(milliseconds: 60)
        fixture.host.layoutSubtreeIfNeeded()
        let hfFrame = addHFProbe.convert(addHFProbe.bounds, to: nil)
        #expect(AccessibilityTestSupport.press(addHFProbe, in: fixture.window))
        let showedHF = await fixture.waitUntil {
            fixture.editableTextFields().isEmpty == false
        }
        #expect(showedHF, "hfFrame=\(hfFrame) windowBounds=\(fixture.window.contentView?.bounds ?? .zero)")
        if let hfField = fixture.editableTextFields().first {
            fixture.type("org/draft-model", into: hfField)
            #expect(hfField.stringValue == "org/draft-model")
        }
        await fixture.select(.about)
        await fixture.select(.transcription)
        #expect(fixture.editableTextFields().isEmpty)
    }

    @Test("selections and persisted drafts survive leaving while open sheets and invalid drafts reset")
    func selectionsDraftsAndSheets() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        fixture.coordinator.openMeetingID = fixture.meetingID
        await fixture.select(.meetings)
        let showsReview = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return findControlWindowFrame(in: fixture.host, identifier: "meeting-review-back") != nil
        }
        #expect(showsReview)
        await fixture.select(.about)
        await fixture.select(.meetings)
        #expect(fixture.coordinator.openMeetingID == fixture.meetingID)
        let stillShowsReview = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return findControlWindowFrame(in: fixture.host, identifier: "meeting-review-back") != nil
        }
        #expect(stillShowsReview)
        fixture.coordinator.openMeetingID = nil

        let chosenPreset = try #require(fixture.store.transformations.first).id
        fixture.store.activeTransformationID = chosenPreset
        await fixture.select(.transformations)
        #expect(fixture.clickControl(label: "Add Preset", role: .button))
        let sheetOpened = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return fixture.window.sheets.isEmpty == false
        }
        #expect(sheetOpened)
        await fixture.select(.about)
        let sheetDismissed = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return fixture.window.sheets.isEmpty
        }
        #expect(sheetDismissed)
        await fixture.select(.transformations)
        #expect(fixture.store.activeTransformationID == chosenPreset)
        #expect(fixture.window.sheets.isEmpty)

        await fixture.select(.mcp)
        let portField = try #require(fixture.editableTextFields().first)
        fixture.type("70000", into: portField)
        await fixture.select(.about)
        await fixture.select(.mcp)
        let returnedPort = try #require(fixture.editableTextFields().first)
        #expect(returnedPort.stringValue == String(SettingsDefaults.mcpServerPort))

        fixture.type("43210", into: returnedPort)
        await fixture.select(.about)
        #expect(fixture.defaults.integer(forKey: SettingsKeys.mcpServerPort) == 43210)
        await fixture.select(.mcp)
        let committedPort = try #require(fixture.editableTextFields().first)
        #expect(committedPort.stringValue == "43210")

        fixture.defaults.set("Kubernetes, SwiftUI", forKey: SettingsKeys.personalizationVocabulary)
        await fixture.select(.personalization)
        await fixture.select(.about)
        await fixture.select(.personalization)
        #expect(fixture.defaults.string(forKey: SettingsKeys.personalizationVocabulary) == "Kubernetes, SwiftUI")
    }

    @Test("API key edits commit on leave and failed writes persist in draft store across leave and return")
    func apiKeyCommitAndFailedDraftOnLeave() async throws {
        let failingKeychain = InMemoryKeychain(dropsWrites: true)
        let draftStore = APIKeyDraftStore()
        let hooks = MainWindowPageHooks()
        hooks.apiKeyDraftStore = draftStore
        let fixture = try await NavigationPinFixture(keychain: failingKeychain, hooks: hooks)
        defer { fixture.tearDown() }

        await fixture.select(.apiKeys)
        let firstField = try #require(fixture.editableTextFields().first)
        fixture.type("sk-unsaved-secret", into: firstField)
        await fixture.select(.about)

        let account = APIKeyAccountInfo.all[0].account
        let failedOnLeave = await fixture.waitUntil {
            draftStore.draft(for: account) == "sk-unsaved-secret" && fixture.toasts.current != nil
        }
        #expect(failedOnLeave)
        #expect(draftStore.draft(for: account) == "sk-unsaved-secret")
        #expect(fixture.toasts.current != nil)

        await fixture.select(.apiKeys)
        let restoredField = try #require(fixture.editableTextFields().first)
        #expect(restoredField.stringValue == "sk-unsaved-secret")
    }

    @Test("leaving recordings and meetings stops playback")
    func playbackStopsOnLeave() async throws {
        let recPlayback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        let meetingPlayback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        let reviewPlayback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        let hooks = MainWindowPageHooks()
        hooks.recordingsPlayback = recPlayback
        hooks.meetingsPlayback = meetingPlayback
        hooks.meetingReviewPlayback = reviewPlayback

        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer {
            recPlayback.stop()
            meetingPlayback.stop()
            reviewPlayback.stop()
            fixture.tearDown()
        }

        await fixture.select(.recordings)
        recPlayback.play(id: fixture.recordingID, urls: [fixture.audioURL])
        #expect(recPlayback.playingID == fixture.recordingID)
        await fixture.select(.about)
        let recStopped = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return recPlayback.playingID == nil
        }
        #expect(recStopped)

        await fixture.select(.meetings)
        meetingPlayback.play(id: fixture.meetingID, urls: [fixture.audioURL])
        #expect(meetingPlayback.playingID == fixture.meetingID)
        await fixture.select(.about)
        let meetingStopped = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return meetingPlayback.playingID == nil
        }
        #expect(meetingStopped)

        fixture.coordinator.openMeetingID = fixture.meetingID
        await fixture.select(.meetings)
        reviewPlayback.play(id: fixture.meetingID, urls: [fixture.audioURL])
        #expect(reviewPlayback.playingID == fixture.meetingID)
        await fixture.select(.about)
        let reviewStopped = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return reviewPlayback.playingID == nil
        }
        #expect(reviewStopped)
    }

    @Test("leaving transformations cancels a running transformation test")
    func runningTransformationTestCancelsOnLeave() async throws {
        let started = Mutex(false)
        let cancelled = Mutex(false)
        let hooks = MainWindowPageHooks()
        hooks.transformRunner = { _, _, _, _ in
            started.withLock { $0 = true }
            do {
                try await Task.sleep(for: .seconds(10))
                return "never"
            } catch {
                cancelled.withLock { $0 = true }
                throw error
            }
        }
        let keychain = InMemoryKeychain()
        if let account = TransformProviderKind.groq.keychainAccount {
            keychain.seed("valid-key", account: account)
        }
        let fixture = try await NavigationPinFixture(keychain: keychain, hooks: hooks)
        defer { fixture.tearDown() }

        await fixture.select(.transformations)
        let preset = try #require(fixture.store.transformations.first)
        let editProbe = try #require(
            AccessibilityTestSupport.find(
                in: fixture.host,
                label: "Edit preset",
                role: .button
            )
        )
        #expect(AccessibilityTestSupport.press(editProbe, in: fixture.window))
        let hasSheet = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return fixture.window.sheets.isEmpty == false
        }
        #expect(hasSheet)
        let sheet = try #require(fixture.window.sheets.first)
        let sheetContent = try #require(sheet.contentView)

        var fields: [NSTextField] = []
        var stack: [NSView] = [sheetContent]
        while let view = stack.popLast() {
            if let field = view as? NSTextField, field.isEditable { fields.append(field) }
            stack.append(contentsOf: view.subviews.reversed())
        }
        let sampleField = try #require(
            fields.first { $0.placeholderString?.contains("Sample") == true } ?? fields.last
        )
        sampleField.stringValue = "sample input for \(preset.name)"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: sampleField)
        fixture.pump(milliseconds: 50)

        let runProbe = try #require(
            AccessibilityTestSupport.find(in: sheetContent, label: "Run test", role: .button)
        )
        #expect(AccessibilityTestSupport.press(runProbe, in: sheet))
        let testStarted = await fixture.waitUntil { started.withLock { $0 } }
        #expect(testStarted)

        await fixture.select(.about)
        let sheetDismissed = await fixture.waitUntil { fixture.window.sheets.isEmpty }
        #expect(sheetDismissed)

        let directStarted = Mutex(false)
        let directCancelled = Mutex(false)
        let directWindow = WindowManager.makeWindow(frame: NSRect(x: 40, y: 40, width: 520, height: 650))
        directWindow.ignoresMouseEvents = true
        defer {
            directWindow.contentView = nil
            directWindow.close()
        }
        let editor = TransformationEditorView(
            title: "Edit Preset",
            keychainBackend: keychain,
            runTransform: { _, _, _, _ in
                directStarted.withLock { $0 = true }
                do {
                    try await Task.sleep(for: .seconds(10))
                    return "never"
                } catch {
                    directCancelled.withLock { $0 = true }
                    throw error
                }
            },
            preset: preset,
            initialTestInput: "sample input",
            onSave: { _ in }
        )
        .themed(.folio, colorScheme: .light)
        let editorHost = WindowManager.makeHostingView(rootView: editor)
        directWindow.contentView = editorHost
        directWindow.orderFrontImperceptibly()
        fixture.pump(milliseconds: 60)
        editorHost.layoutSubtreeIfNeeded()

        let directRunProbe = try #require(
            AccessibilityTestSupport.find(in: editorHost, label: "Run test", role: .button)
        )
        #expect(AccessibilityTestSupport.press(directRunProbe, in: directWindow))
        let ranDirectly = await fixture.waitUntil { directStarted.withLock { $0 } }
        #expect(ranDirectly)

        directWindow.contentView = nil
        let directDidCancel = await fixture.waitUntil { directCancelled.withLock { $0 } }
        #expect(directDidCancel)
    }

    @Test("general polls permissions while shown, stops while away and refreshes values on return")
    func generalPollingAndReturnRefreshes() async throws {
        var pollCount = 0
        var loginCalls = 0
        let micCalls = Mutex(0)
        let voiceCalls = Mutex(0)
        var transcriptionModelCalls = 0
        var meetingModelCalls = 0
        var voiceModelCalls = 0

        let hooks = MainWindowPageHooks()
        hooks.generalPollInterval = .milliseconds(30)
        hooks.onGeneralPermissionPoll = { pollCount += 1 }
        hooks.generalLoginStateProvider = {
            loginCalls += 1
            return .disabled
        }
        hooks.recordingDeviceLoader = {
            let count = micCalls.withLock { value -> Int in
                value += 1
                return value
            }
            return [MicrophoneDevice(id: "mic-\(count)", name: "Studio Mic \(count)", modelID: "model-\(count)")]
        }
        hooks.voiceSystemVoiceLoader = {
            let count = voiceCalls.withLock { value -> Int in
                value += 1
                return value
            }
            return [STTModelOption(id: "voice-\(count)", displayName: "Voice \(count) (en-US)")]
        }
        hooks.onTranscriptionModelRefresh = { transcriptionModelCalls += 1 }
        hooks.onMeetingModelRefresh = { meetingModelCalls += 1 }
        hooks.onVoiceModelRefresh = { voiceModelCalls += 1 }

        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        await fixture.select(.general)
        let polledTwice = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 15)
            return pollCount >= 2 && loginCalls >= 1
        }
        #expect(polledTwice)
        let loginAfterFirst = loginCalls

        await fixture.select(.about)
        fixture.pump(milliseconds: 40)
        let countWhileAway = pollCount
        fixture.pump(milliseconds: 160)
        #expect(pollCount == countWhileAway)

        await fixture.select(.general)
        let resumedPolling = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 15)
            return pollCount > countWhileAway && loginCalls > loginAfterFirst
        }
        #expect(resumedPolling)

        await fixture.select(.recording)
        let loadedMicsFirst = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return micCalls.withLock { $0 } >= 1
        }
        #expect(loadedMicsFirst)
        let micCountFirst = micCalls.withLock { $0 }
        await fixture.select(.about)
        await fixture.select(.recording)
        let reloadedMics = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return micCalls.withLock { $0 } > micCountFirst
        }
        #expect(reloadedMics)

        await fixture.select(.transcription)
        let firstTranscriptionRefresh = transcriptionModelCalls
        #expect(firstTranscriptionRefresh >= 1)
        await fixture.select(.about)
        await fixture.select(.transcription)
        #expect(transcriptionModelCalls > firstTranscriptionRefresh)

        await fixture.select(.meetingSettings)
        let firstMeetingRefresh = meetingModelCalls
        #expect(firstMeetingRefresh >= 1)
        await fixture.select(.about)
        await fixture.select(.meetingSettings)
        #expect(meetingModelCalls > firstMeetingRefresh)

        await fixture.select(.voice)
        let loadedVoiceFirst = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return voiceCalls.withLock { $0 } >= 1 && voiceModelCalls >= 1
        }
        #expect(loadedVoiceFirst)
        let voiceCountFirst = voiceCalls.withLock { $0 }
        let voiceModelFirst = voiceModelCalls
        await fixture.select(.about)
        await fixture.select(.voice)
        let reloadedVoice = await waitForObserved(within: .seconds(2)) {
            fixture.pump(milliseconds: 10)
            return voiceCalls.withLock { $0 } > voiceCountFirst && voiceModelCalls > voiceModelFirst
        }
        #expect(reloadedVoice)
    }

    @Test("deep links switch pane, highlight setting and scroll target into view including repeat visits")
    func deepLinkSwitchesHighlightsAndScrolls() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let defaults = SettingsPreferences.defaults
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)

        let root = TestDataRoot.url.appending(path: "deeplink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = Store(load: { Store.LoadedData(recordings: [], transformations: [], snippets: []) })
        store.recordingsFileOverride = root.appending(path: "recordings.json")
        store.transformationsFileOverride = root.appending(path: "transformations.json")
        store.snippetsFileOverride = root.appending(path: "snippets.json")
        await store.whenLoaded()
        let appState = AppState(store: store)
        let manager = WindowManager(
            defaults: defaults,
            keychainBackend: InMemoryKeychain(),
            presentWindow: { window in
                window.ignoresMouseEvents = true
                window.orderFrontImperceptibly()
            },
            onCloseWindow: {}
        )
        manager.configure(appState: appState)
        defer {
            manager.highlight(nil)
            manager.close()
        }

        manager.show(pane: .transcription)
        Self.pumpSync(milliseconds: 80)
        let window = try #require(manager.activeWindowForTesting)
        window.setFrame(NSRect(x: 100, y: 100, width: 940, height: 610), display: true)
        Self.pumpSync(milliseconds: 60)

        manager.show(pane: .recordings)
        Self.pumpSync(milliseconds: 80)

        let bottomModelID = try #require(LocalModelStore.models.last).id
        let focus = SettingFocus.localModel(bottomModelID)
        manager.show(pane: .transcription, focus: focus)

        let scrolled = await Self.waitUntil(seconds: 3) {
            guard manager.highlightedSetting == focus,
                let content = manager.activeWindowForTesting?.contentView,
                let scroll = Self.scrollableContentScroll(in: content)
            else { return false }
            return scroll.contentView.bounds.minY > 40
        }
        #expect(scrolled)
    }

    @Test("switching pages drops prior page keyboard focus and hides prior page controls")
    func firstKeyboardFocusAndReachability() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.select(.recordings)
        let searchField = try #require(fixture.editableTextFields().first)
        #expect(fixture.window.makeFirstResponder(searchField))
        fixture.pump(milliseconds: 30)
        #expect(searchField.currentEditor() != nil)

        await fixture.select(.general)
        #expect(searchField.window == nil || searchField.isHiddenOrHasHiddenAncestor)
        let responder = fixture.window.firstResponder as? NSView
        #expect(responder == nil || responder?.isDescendant(of: searchField) == false)
        #expect(AccessibilityTestSupport.find(in: fixture.host, label: "Launch at login", role: .checkBox) != nil)
        #expect(AccessibilityTestSupport.find(in: fixture.host, label: "Settings", role: .button) == nil)
    }

    @Test("theme, color set and mode changes update the active and previously visited pages")
    func themeColorAndModeChanges() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.select(.general)
        await fixture.select(.recordings)

        fixture.defaults.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
        let becameDark = await fixture.waitUntil { NSApp.appearance?.name == .darkAqua }
        #expect(becameDark)

        fixture.defaults.set(ThemeColors.quince.rawValue, forKey: SettingsKeys.folioColors)
        fixture.pump(milliseconds: 60)

        fixture.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        fixture.pump(milliseconds: 80)
        await fixture.select(.general)
        #expect(fixture.probe(label: "Launch at login", role: .checkBox) != nil)

        fixture.defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        fixture.defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        let becameLight = await fixture.waitUntil { NSApp.appearance?.name == .aqua }
        #expect(becameLight)
    }

    @Test("closing and reopening the window preserves window frame and selected page")
    func closeAndReopenPreservesFrameAndSelectedPage() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let defaults = SettingsPreferences.defaults
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)

        let root = TestDataRoot.url.appending(path: "close-reopen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = Store(load: {
            Store.LoadedData(
                recordings: [
                    RecordingEntry(
                        id: UUID(),
                        date: Date(timeIntervalSince1970: 1_724_500_000),
                        duration: 5,
                        transcript: "hello world",
                        provider: "Parakeet",
                        model: "Parakeet TDT v3",
                        fileName: "a.m4a"
                    )
                ],
                transformations: [],
                snippets: []
            )
        })
        store.recordingsFileOverride = root.appending(path: "recordings.json")
        store.transformationsFileOverride = root.appending(path: "transformations.json")
        store.snippetsFileOverride = root.appending(path: "snippets.json")
        await store.whenLoaded()
        let appState = AppState(store: store)
        let keychain = InMemoryKeychain()

        let manager = WindowManager(
            defaults: defaults,
            keychainBackend: keychain,
            presentWindow: { window in
                window.ignoresMouseEvents = true
                window.orderFrontImperceptibly()
            },
            onCloseWindow: {}
        )
        manager.configure(appState: appState)
        defer { manager.close() }

        manager.show(pane: .recordings)
        let openedRec = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return Self.editableFields(in: content).isEmpty == false
        }
        #expect(openedRec)
        let recContent = try #require(manager.activeWindowForTesting?.contentView)
        let searchField = try #require(Self.editableFields(in: recContent).first)
        searchField.stringValue = "hello"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: searchField)
        Self.pumpSync(milliseconds: 50)

        manager.close()
        Self.pumpSync(milliseconds: 50)
        manager.show()
        let reopenedRec = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return Self.editableFields(in: content).isEmpty == false
        }
        #expect(reopenedRec)
        let reopenedRecContent = try #require(manager.activeWindowForTesting?.contentView)
        let reopenedSearch = try #require(Self.editableFields(in: reopenedRecContent).first)
        #expect(reopenedSearch.stringValue == "hello")

        manager.show(pane: .general)
        let opened = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return AccessibilityTestSupport.find(in: content, label: "Launch at login", role: .checkBox) != nil
        }
        #expect(opened)

        let window = try #require(manager.activeWindowForTesting)
        let customFrame = NSRect(x: 160, y: 120, width: 860, height: 670)
        window.setFrame(customFrame, display: true)
        Self.pumpSync(milliseconds: 40)

        manager.close()
        #expect(manager.isWindowVisible == false)
        Self.pumpSync(milliseconds: 40)

        manager.show()
        let reopened = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return manager.isWindowVisible
                && AccessibilityTestSupport.find(in: content, label: "Launch at login", role: .checkBox) != nil
        }
        #expect(reopened)
        let reopenedWindow = try #require(manager.activeWindowForTesting)
        #expect(abs(reopenedWindow.frame.origin.x - customFrame.origin.x) <= 1)
        #expect(abs(reopenedWindow.frame.origin.y - customFrame.origin.y) <= 1)
        #expect(abs(reopenedWindow.frame.width - customFrame.width) <= 1)
        #expect(abs(reopenedWindow.frame.height - customFrame.height) <= 1)
    }

    @Test(
        "closing and reopening preserves expanded rows, scroll position, open meeting, drafts, pickers and background work"
    )
    func closeAndReopenPreservesExpandedScrollMeetingDraftsPickersAndWork() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        let defaults = SettingsPreferences.defaults
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)

        let root = TestDataRoot.url.appending(path: "close-reopen-full-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_724_500_000)
        var recordings: [RecordingEntry] = [
            RecordingEntry(
                id: UUID(),
                date: now,
                duration: 12,
                transcript: "multi part entry",
                provider: "Parakeet",
                model: "Parakeet TDT v3",
                fileName: "multi.m4a",
                parts: [
                    RecordingPart(index: 0, start: 0, end: 6, text: "First part", failureReason: nil, silent: false),
                    RecordingPart(index: 1, start: 6, end: 12, text: "Second part", failureReason: nil, silent: false),
                ]
            )
        ]
        for index in 1..<25 {
            recordings.append(
                RecordingEntry(
                    id: UUID(),
                    date: now.addingTimeInterval(Double(-index * 60)),
                    duration: 8,
                    transcript: "Recording line \(index) with enough text to scroll vertically in the list",
                    provider: "Parakeet",
                    model: "Parakeet TDT v3",
                    fileName: "rec-\(index).m4a"
                )
            )
        }
        let preset = TransformationPreset(
            id: UUID(),
            name: "Clean",
            provider: .groq,
            model: TranscriptionCatalog.defaultTransformModel(for: .groq),
            systemPrompt: "Fix punctuation."
        )
        let seededRecordings = recordings
        let store = Store(load: {
            Store.LoadedData(recordings: seededRecordings, transformations: [preset], snippets: [])
        })
        store.recordingsFileOverride = root.appending(path: "recordings.json")
        store.transformationsFileOverride = root.appending(path: "transformations.json")
        store.snippetsFileOverride = root.appending(path: "snippets.json")
        await store.whenLoaded()
        store.activeTransformationID = preset.id

        let appState = AppState(store: store)
        let meetingStore = MeetingStore(rootURL: root.appending(path: "Meetings"))
        let coordinator = makeTestMeetingCoordinator(
            root: root.appending(path: "Meetings"), appState: appState, store: meetingStore
        ) { _, _, _ in ScriptedMeetingSession() }
        appState.configureMeetingCoordinator(coordinator)
        var meeting = try await meetingStore.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            startedAt: now,
            processing: MeetingProcessingSnapshot(
                speakerLabels: false, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "llama",
                summaryModelID: nil)
        )
        meeting.state = .completed
        meeting.primaryTranscriptionComplete = true
        meeting.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .microphone, startSeconds: 0, endSeconds: 4, text: "Saved meeting segment", speakerID: nil))
        ]
        try await meetingStore.persist(meeting)

        let manager = WindowManager(
            defaults: defaults,
            keychainBackend: InMemoryKeychain(),
            presentWindow: { window in
                window.ignoresMouseEvents = true
                window.orderFrontImperceptibly()
            },
            onCloseWindow: {}
        )
        manager.configure(appState: appState)
        defer { manager.close() }

        manager.show(pane: .recordings)
        let readyRec = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return AccessibilityTestSupport.find(in: content, label: "2 parts", role: .disclosureTriangle) != nil
        }
        #expect(readyRec)
        let recWindow = try #require(manager.activeWindowForTesting)
        let recContent = try #require(recWindow.contentView)
        let partsProbe = try #require(
            AccessibilityTestSupport.find(in: recContent, label: "2 parts", role: .disclosureTriangle)
        )
        #expect(AccessibilityTestSupport.press(partsProbe, in: recWindow))
        let expandedParts = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return AccessibilityTestSupport.find(in: content, label: "2 parts", role: .disclosureTriangle)?.probeValue
                == "Expanded"
        }
        #expect(expandedParts)

        let recScroll = try #require(Self.scrollableContentScroll(in: recContent))
        let targetScroll = min(140, (recScroll.documentView?.frame.height ?? 0) - recScroll.contentView.bounds.height)
        #expect(targetScroll > 50)
        recScroll.contentView.scroll(to: NSPoint(x: recScroll.contentView.bounds.minX, y: targetScroll))
        recScroll.reflectScrolledClipView(recScroll.contentView)
        Self.pumpSync(milliseconds: 50)

        manager.close()
        Self.pumpSync(milliseconds: 50)
        manager.show()
        let restoredPartsAndScroll = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            let parts = AccessibilityTestSupport.find(in: content, label: "2 parts", role: .disclosureTriangle)
            let scroll = Self.scrollableContentScroll(in: content)
            return parts?.probeValue == "Expanded" && (scroll?.contentView.bounds.minY ?? 0) >= targetScroll - 10
        }
        #expect(restoredPartsAndScroll)

        coordinator.openMeetingID = meeting.id
        manager.show(pane: .meetings)
        let openedReview = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return findControlWindowFrame(in: content, identifier: "meeting-review-back") != nil
        }
        #expect(openedReview)
        manager.close()
        Self.pumpSync(milliseconds: 50)
        manager.show()
        let reopenedReview = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return coordinator.openMeetingID == meeting.id
                && findControlWindowFrame(in: content, identifier: "meeting-review-back") != nil
        }
        #expect(reopenedReview)
        coordinator.openMeetingID = nil

        defaults.set(LibraryViewMode.grid.rawValue, forKey: SettingsKeys.recordingsViewMode)
        manager.show(pane: .transcription)
        let openedTranscription = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return AccessibilityTestSupport.find(in: content, label: "Add from Hugging Face…", role: .button) != nil
        }
        #expect(openedTranscription)
        let txWindow = try #require(manager.activeWindowForTesting)
        let txContent = try #require(txWindow.contentView)
        if let scroll = Self.scrollableContentScroll(in: txContent) {
            let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: maxY))
            scroll.reflectScrolledClipView(scroll.contentView)
            Self.pumpSync(milliseconds: 60)
        }
        let addHF = try #require(
            AccessibilityTestSupport.find(in: txContent, label: "Add from Hugging Face…", role: .button)
        )
        addHF.scrollToVisible(addHF.bounds.insetBy(dx: -20, dy: -40))
        Self.pumpSync(milliseconds: 50)
        #expect(AccessibilityTestSupport.press(addHF, in: txWindow))
        let showedHFField = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return Self.editableFields(in: content).isEmpty == false
        }
        #expect(showedHFField)
        let hfField = try #require(Self.editableFields(in: txContent).first)
        hfField.stringValue = "org/draft-close-reopen"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: hfField)
        Self.pumpSync(milliseconds: 50)

        let movedFolder = root.appending(path: "moved-recordings")
        let backgroundMove = Task {
            try await Task.sleep(for: .milliseconds(80))
            try await store.updateRecordingsPath(to: movedFolder.path)
        }

        manager.close()
        Self.pumpSync(milliseconds: 120)
        try await backgroundMove.value
        #expect(FileManager.default.fileExists(atPath: movedFolder.path))

        manager.show()
        let restoredDraftAndPickers = await Self.waitUntil {
            guard let content = manager.activeWindowForTesting?.contentView else { return false }
            return Self.editableFields(in: content).first?.stringValue == "org/draft-close-reopen"
        }
        #expect(restoredDraftAndPickers)
        #expect(defaults.string(forKey: SettingsKeys.recordingsViewMode) == LibraryViewMode.grid.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.sttProvider) == STTProviderKind.local.rawValue)
        #expect(store.activeTransformationID == preset.id)
    }

    private static func editableFields(in root: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            guard !view.isHiddenOrHasHiddenAncestor else { continue }
            if let field = view as? NSTextField, field.isEditable { found.append(field) }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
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

    private static func scrollableContentScroll(in root: NSView) -> NSScrollView? {
        var scrolls: [NSScrollView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            guard !view.isHiddenOrHasHiddenAncestor else { continue }
            if let scroll = view as? NSScrollView, scroll.frame.width > 300 {
                scrolls.append(scroll)
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return scrolls.max { lhs, rhs in
            let lTravel = (lhs.documentView?.frame.height ?? 0) - lhs.contentView.bounds.height
            let rTravel = (rhs.documentView?.frame.height ?? 0) - rhs.contentView.bounds.height
            return lTravel < rTravel
        }
    }

    private static func pumpSync(milliseconds: Int) {
        let deadline = Date().addingTimeInterval(Double(milliseconds) / 1000)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}

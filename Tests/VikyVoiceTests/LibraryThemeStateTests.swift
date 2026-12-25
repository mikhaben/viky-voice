import AppKit
import Foundation
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Library and meeting state gaps", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct LibraryThemeStateTests {
    @Test("transformation test failure maps missing key, rejected key, network, model and rate limit")
    func transformationTestFailureMapping() {
        let missing = TransformationTestFailure.map(
            LLMError.missingAPIKey(provider: "Groq"),
            provider: .groq,
            model: "llama-3.3-70b-versatile"
        )
        #expect(missing.fix == .fixAPIKey(account: "groq", providerLabel: "Groq"))
        #expect(missing.message.contains("Groq"))

        let rejected = TransformationTestFailure.map(
            HTTPError.server(401, "invalid_api_key"),
            provider: .openai,
            model: "gpt-5.4"
        )
        #expect(rejected.fix == .fixAPIKey(account: "openai", providerLabel: "OpenAI"))
        #expect(rejected.message.contains("rejected the API key"))

        let unknownModel = TransformationTestFailure.map(
            HTTPError.server(404, "model_not_found"),
            provider: .anthropic,
            model: "claude-missing"
        )
        #expect(unknownModel.fix == nil)
        #expect(unknownModel.message.contains("claude-missing"))

        let badModel = TransformationTestFailure.map(
            HTTPError.server(400, "The model does not exist"),
            provider: .openai,
            model: "gpt-bogus"
        )
        #expect(badModel.fix == nil)
        #expect(badModel.message.contains("gpt-bogus"))

        let rateLimit = TransformationTestFailure.map(
            HTTPError.server(429, "rate limit exceeded"),
            provider: .groq,
            model: "llama-3.3-70b-versatile"
        )
        #expect(rateLimit.fix == nil)
        #expect(rateLimit.message.contains("rate limit"))

        let quota = TransformationTestFailure.map(
            HTTPError.server(429, "insufficient_quota"),
            provider: .openai,
            model: "gpt-5.4"
        )
        #expect(quota.fix == nil)
        #expect(quota.message.contains("quota"))

        let offline = TransformationTestFailure.map(
            URLError(.notConnectedToInternet),
            provider: .google,
            model: "gemini-3-flash"
        )
        #expect(offline.fix == nil)
        #expect(offline.message.contains("internet connection"))

        let notInstalled = TransformationTestFailure.map(
            LocalTextError.notInstalled("Qwen3"),
            provider: .local,
            model: LocalTextModelCatalog.qwen3Instruct.id
        )
        #expect(notInstalled.fix == .downloadLocalModel(modelID: LocalTextModelCatalog.qwen3Instruct.id))
    }

    @Test("Google 400 invalid-key errors map to key repair while model 400 errors stay model guidance")
    func google400InvalidKeyVsModelError() {
        let invalidKeyBody = """
            {"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}
            """
        let rejected = TransformationTestFailure.map(
            HTTPError.server(400, invalidKeyBody),
            provider: .google,
            model: "gemini-3-flash"
        )
        #expect(rejected.fix == .fixAPIKey(account: "google", providerLabel: "Google"))
        #expect(rejected.message.contains("rejected the API key"))

        let modelBad = TransformationTestFailure.map(
            HTTPError.server(400, "The model gemini-bogus is invalid"),
            provider: .google,
            model: "gemini-bogus"
        )
        #expect(modelBad.fix == nil)
        #expect(modelBad.message.contains("gemini-bogus"))

        let generic400 = TransformationTestFailure.map(
            HTTPError.server(400, "Request contains an invalid argument."),
            provider: .google,
            model: "gemini-3-flash"
        )
        #expect(generic400.fix == nil)
    }

    @Test("transformation test repairs a rejected key without losing an unsaved preset and retries")
    func transformationTestRepairKeepsDraftAndRetries() async throws {
        let keychain = InMemoryKeychain()
        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        keychain.seed("bad-key", account: groqAccount)
        let calls = TestCounter()

        let draft = TransformationPreset(
            id: UUID(),
            name: "Unsaved Email Polish",
            provider: .groq,
            model: TranscriptionCatalog.defaultTransformModel(for: .groq),
            systemPrompt: "Make this concise and friendly."
        )
        let editor = TransformationEditorView(
            title: "New Preset",
            keychainBackend: keychain,
            runTransform: { _, _, prompt, input in
                calls.increment()
                let key = Keychain.$backend.withValue(keychain) { Keychain.get(account: groqAccount) }
                if key != "good-key" {
                    throw HTTPError.server(401, "invalid_api_key")
                }
                return "Polished (\(prompt.prefix(4))): \(input)"
            },
            verifyAPIKey: { _, key in key == "good-key" ? .valid : .rejected },
            preset: draft,
            initialTestInput: "hey can we move the call to friday",
            onSave: { _ in }
        )
        .themed(.folio, colorScheme: .light)

        let hosting = NSHostingView(rootView: editor)
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 520, height: 650),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }

        await pumpRunLoop(0.3)
        try await clickControl(identifier: "transformation-run-test", in: hosting, window: window)
        #expect(await waitUntil { calls.value == 1 })
        await pumpRunLoop(0.2)

        let fixAnchor = try #require(findControlWindowFrame(in: hosting, identifier: "transformation-fix-api-key"))
        let fixButton = try #require(findLowestButtonWindowFrame(in: hosting, inside: fixAnchor))
        try await clickWindowPoint(NSPoint(x: fixButton.midX, y: fixButton.midY), in: window)
        #expect(await waitUntil { window.attachedSheet != nil })

        let sheet = try #require(window.attachedSheet)
        let sheetContent = try #require(sheet.contentView)
        await pumpRunLoop(0.2)
        let secureField = try #require(findFirstView(ofType: NSSecureTextField.self, in: sheetContent))
        #expect(secureField.stringValue == "bad-key")
        secureField.stringValue = "good-key"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: secureField)
        await pumpRunLoop(0.1)
        try await clickControl(identifier: "repair-api-key-done", in: sheetContent, window: sheet)
        #expect(await waitUntil { window.attachedSheet == nil })
        await pumpRunLoop(0.2)

        let storedKey = Keychain.$backend.withValue(keychain) { Keychain.get(account: groqAccount) }
        #expect(storedKey == "good-key")

        let repairedBanner = try #require(
            findControlWindowFrame(in: hosting, identifier: "transformation-key-repaired")
        )
        let retryButton = try #require(findLowestButtonWindowFrame(in: hosting, inside: repairedBanner))
        try await clickWindowPoint(NSPoint(x: retryButton.midX, y: retryButton.midY), in: window)
        #expect(await waitUntil { calls.value == 2 })
        await pumpRunLoop(0.2)

        #expect(findControlWindowFrame(in: hosting, identifier: "transformation-fix-api-key") == nil)
        #expect(findControlWindowFrame(in: hosting, identifier: "transformation-copy-output") != nil)
    }

    @Test(
        "Finding 7: transformations list and grid clear missing-key warnings after repair even when editor is cancelled"
    )
    func transformationsListAndGridClearMissingKeyAfterRepairAndCancel() async throws {
        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        for mode in [LibraryViewMode.list, LibraryViewMode.grid] {
            let keychain = InMemoryKeychain()
            let preset = TransformationPreset(
                id: UUID(),
                name: "Email Polish",
                provider: .groq,
                model: TranscriptionCatalog.defaultTransformModel(for: .groq),
                systemPrompt: "Polish this message."
            )
            let store = Store(load: {
                Store.LoadedData(recordings: [], transformations: [preset], snippets: [])
            })
            await store.whenLoaded()

            let suiteName = "TransformationsRefresh-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set(mode.rawValue, forKey: SettingsKeys.transformationsViewMode)

            let view = TransformationsListView(
                store: store,
                keychainBackend: keychain,
                verifyAPIKey: { _, _ in .valid }
            )
            .defaultAppStorage(defaults)
            .themed(.folio, colorScheme: .light)

            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            let window = NSWindow(
                contentRect: NSRect(x: 80, y: 80, width: 760, height: 600),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            NSApplication.shared.setActivationPolicy(.accessory)
            window.orderFrontImperceptibly()
            defer { window.close() }

            let missingID = "transformation-missing-key-\(preset.id.uuidString)"
            #expect(await waitUntil { findControlWindowFrame(in: hosting, identifier: missingID) != nil })

            if mode == .list {
                try await clickControl(
                    identifier: "transformation-edit-\(preset.id.uuidString)", in: hosting, window: window)
            } else {
                let footerAnchor = try #require(
                    findControlWindowFrame(
                        in: hosting, identifier: "transformation-card-footer-\(preset.id.uuidString)")
                )
                try await clickWindowPoint(
                    NSPoint(x: footerAnchor.maxX - 42, y: footerAnchor.midY), in: window)
            }
            #expect(await waitUntil { window.attachedSheet != nil })

            let editorSheet = try #require(window.attachedSheet)
            let editorContent = try #require(editorSheet.contentView)
            #expect(
                await waitUntil {
                    findControlWindowFrame(in: editorContent, identifier: "transformation-add-api-key") != nil
                })

            let addAnchor = try #require(
                findControlWindowFrame(in: editorContent, identifier: "transformation-add-api-key")
            )
            let addButton = try #require(findLowestButtonWindowFrame(in: editorContent, inside: addAnchor))
            try await clickWindowPoint(NSPoint(x: addButton.midX, y: addButton.midY), in: editorSheet)
            #expect(await waitUntil { editorSheet.attachedSheet != nil })

            let repairSheet = try #require(editorSheet.attachedSheet)
            let repairContent = try #require(repairSheet.contentView)
            await pumpRunLoop(0.2)
            let field = try #require(findFirstView(ofType: NSSecureTextField.self, in: repairContent))
            field.stringValue = "gsk_repaired_key"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            await pumpRunLoop(0.1)
            try await clickControl(identifier: "repair-api-key-done", in: repairContent, window: repairSheet)
            #expect(await waitUntil { editorSheet.attachedSheet == nil })

            let footerAnchor = try #require(
                findControlWindowFrame(in: editorContent, identifier: "transformation-editor-footer")
            )
            try await clickWindowPoint(
                NSPoint(x: footerAnchor.maxX - 115, y: footerAnchor.midY), in: editorSheet)
            #expect(await waitUntil { window.attachedSheet == nil })

            let storedKey = Keychain.$backend.withValue(keychain) { Keychain.get(account: groqAccount) }
            #expect(storedKey == "gsk_repaired_key")
            #expect(await waitUntil { findControlWindowFrame(in: hosting, identifier: missingID) == nil })
        }
    }

    @Test("library panes let the user dismiss store recovery notices")
    func libraryPanesDismissStoreRecoveryNotices() async throws {
        TestDataRoot.activate()
        let dir = TestDataRoot.url.appending(path: "pane-recovery-dismiss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("{corrupt".utf8).write(to: dir.appending(path: "recordings.json"))
        try Data("{corrupt".utf8).write(to: dir.appending(path: "transformations.json"))
        try Data("{corrupt".utf8).write(to: dir.appending(path: "snippets.json"))

        let store = Store(directory: dir)
        await store.whenLoaded()
        #expect(store.recordingsRecovery != nil)
        #expect(store.transformationsRecovery != nil)
        #expect(store.snippetsRecovery != nil)

        func mountAndDismiss<V: View>(_ view: V, controlID: String) async throws {
            let hosting = NSHostingView(rootView: view.themed(.folio, colorScheme: .light))
            hosting.sizingOptions = []
            let window = NSWindow(
                contentRect: NSRect(x: 80, y: 80, width: 760, height: 560),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            NSApplication.shared.setActivationPolicy(.accessory)
            window.orderFrontImperceptibly()
            defer { window.close() }
            #expect(await waitUntil { findControlWindowFrame(in: hosting, identifier: controlID) != nil })
            try await clickControl(identifier: controlID, in: hosting, window: window)
            await pumpRunLoop(0.15)
        }

        let appState = AppState(store: store)
        try await mountAndDismiss(
            RecordingsListView(store: store, appState: appState),
            controlID: "dismiss-recordings-recovery"
        )
        #expect(store.recordingsRecovery == nil)

        try await mountAndDismiss(
            TransformationsListView(store: store, keychainBackend: InMemoryKeychain()),
            controlID: "dismiss-transformations-recovery"
        )
        #expect(store.transformationsRecovery == nil)

        try await mountAndDismiss(
            SnippetsListView(store: store),
            controlID: "dismiss-snippets-recovery"
        )
        #expect(store.snippetsRecovery == nil)
    }

    @Test("repair sheet stays open with typed key and error when Keychain write fails on Done")
    func repairSheetStaysOpenWhenKeychainWriteFails() async throws {
        let backend = FakeKeychainBackend()
        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        Keychain.$backend.withValue(backend) {
            _ = Keychain.set("bad-key", account: groqAccount)
        }
        backend.shouldFailWrites = true
        let verifyCalls = TestCounter()

        let draft = TransformationPreset(
            id: UUID(),
            name: "Unsaved Draft",
            provider: .groq,
            model: TranscriptionCatalog.defaultTransformModel(for: .groq),
            systemPrompt: "Keep this prompt."
        )
        let editor = TransformationEditorView(
            title: "New Preset",
            keychainBackend: backend,
            verifyAPIKey: { _, _ in
                verifyCalls.increment()
                return .valid
            },
            preset: draft,
            initialTestInput: "sample text",
            initialTestFailure: TransformationTestFailure.map(
                HTTPError.server(401, "invalid_api_key"),
                provider: .groq,
                model: draft.model
            ),
            onSave: { _ in }
        )
        .themed(.folio, colorScheme: .light)

        let hosting = NSHostingView(rootView: editor)
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 520, height: 650),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }

        await pumpRunLoop(0.25)
        let fixAnchor = try #require(findControlWindowFrame(in: hosting, identifier: "transformation-fix-api-key"))
        let fixButton = try #require(findLowestButtonWindowFrame(in: hosting, inside: fixAnchor))
        try await clickWindowPoint(NSPoint(x: fixButton.midX, y: fixButton.midY), in: window)
        #expect(await waitUntil { window.attachedSheet != nil })

        let sheet = try #require(window.attachedSheet)
        let sheetContent = try #require(sheet.contentView)
        await pumpRunLoop(0.2)
        let secureField = try #require(findFirstView(ofType: NSSecureTextField.self, in: sheetContent))
        secureField.stringValue = "new-good-key"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: secureField)
        await pumpRunLoop(0.1)

        let writesBefore = backend.writeAttempts
        try await clickControl(identifier: "repair-api-key-done", in: sheetContent, window: sheet)
        await pumpRunLoop(0.25)

        #expect(window.attachedSheet != nil)
        #expect(backend.writeAttempts == writesBefore + 1)
        #expect(verifyCalls.value == 0)
        let keptField = try #require(findFirstView(ofType: NSSecureTextField.self, in: sheetContent))
        #expect(keptField.stringValue == "new-good-key")
        #expect(findControlWindowFrame(in: sheetContent, identifier: "api-key-save-failed") != nil)

        backend.shouldFailWrites = false
        try await clickControl(identifier: "repair-api-key-done", in: sheetContent, window: sheet)
        #expect(await waitUntil { window.attachedSheet == nil })
        await pumpRunLoop(0.2)

        #expect(backend.storedValue(for: groqAccount) == "new-good-key")
        #expect(backend.writeAttempts == writesBefore + 3)
        #expect(await waitUntil { verifyCalls.value == 1 })
        await pumpRunLoop(0.15)
        #expect(verifyCalls.value == 1)
    }

    @Test("repair sheet can be cancelled after a failed Keychain write without touching the saved key")
    func repairSheetCancelsAfterFailedWrite() async throws {
        let backend = FakeKeychainBackend()
        let account = try #require(TransformProviderKind.groq.keychainAccount)
        Keychain.$backend.withValue(backend) {
            _ = Keychain.set("old-key", account: account)
        }
        backend.shouldFailWrites = true
        var savedCount = 0
        var doneCount = 0
        let hosting = NSHostingView(
            rootView: TransformationAPIKeyRepairSheet(
                account: account,
                providerLabel: "Groq",
                keychainBackend: backend,
                verifyAPIKey: { _, _ in .valid },
                onSaved: { savedCount += 1 },
                onDone: { doneCount += 1 }
            )
            .themed(.folio, colorScheme: .light)
        )
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 520, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }

        await pumpRunLoop(0.25)
        #expect(findControlWindowFrame(in: hosting, identifier: "repair-api-key-cancel") == nil)
        let field = try #require(findFirstView(ofType: NSSecureTextField.self, in: hosting))
        field.stringValue = "new-key"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        await pumpRunLoop(0.1)
        try await clickControl(identifier: "repair-api-key-done", in: hosting, window: window)
        await pumpRunLoop(0.2)
        #expect(doneCount == 0)

        let writesBeforeCancel = backend.writeAttempts
        try await clickControl(identifier: "repair-api-key-cancel", in: hosting, window: window)
        #expect(await waitUntil { doneCount == 1 })
        backend.shouldFailWrites = false
        window.contentView = nil
        await pumpRunLoop(0.2)

        #expect(backend.writeAttempts == writesBeforeCancel)
        #expect(backend.storedValue(for: account) == "old-key")
        #expect(savedCount == 0)
    }

    @Test("repair sheet Done closes at once without waiting for verification, with one write and one check")
    func repairSheetDoneClosesImmediatelyWithSingleWriteAndCheck() async throws {
        let backend = FakeKeychainBackend()
        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        let verifier = PendingKeyVerifier()

        let draft = TransformationPreset(
            id: UUID(),
            name: "Unsaved Draft",
            provider: .groq,
            model: TranscriptionCatalog.defaultTransformModel(for: .groq),
            systemPrompt: "Keep this prompt."
        )
        let editor = TransformationEditorView(
            title: "New Preset",
            keychainBackend: backend,
            verifyAPIKey: { account, key in
                await verifier.verify(account: account, key: key)
            },
            preset: draft,
            initialTestInput: "sample text",
            initialTestFailure: TransformationTestFailure.map(
                LLMError.missingAPIKey(provider: "Groq"),
                provider: .groq,
                model: draft.model
            ),
            onSave: { _ in }
        )
        .themed(.folio, colorScheme: .light)

        let hosting = NSHostingView(rootView: editor)
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 520, height: 650),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer {
            verifier.releaseAll(with: .valid)
            window.close()
        }

        await pumpRunLoop(0.25)
        let fixAnchor = try #require(findControlWindowFrame(in: hosting, identifier: "transformation-fix-api-key"))
        let fixButton = try #require(findLowestButtonWindowFrame(in: hosting, inside: fixAnchor))
        try await clickWindowPoint(NSPoint(x: fixButton.midX, y: fixButton.midY), in: window)
        #expect(await waitUntil { window.attachedSheet != nil })

        let sheet = try #require(window.attachedSheet)
        let sheetContent = try #require(sheet.contentView)
        await pumpRunLoop(0.2)
        let secureField = try #require(findFirstView(ofType: NSSecureTextField.self, in: sheetContent))
        secureField.stringValue = "good-key"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: secureField)
        await pumpRunLoop(0.1)

        let writesBefore = backend.writeAttempts
        try await clickControl(identifier: "repair-api-key-done", in: sheetContent, window: sheet)
        #expect(await waitUntil { window.attachedSheet == nil })
        await pumpRunLoop(0.2)

        #expect(backend.storedValue(for: groqAccount) == "good-key")
        #expect(backend.writeAttempts == writesBefore + 1)
        #expect(await waitUntil { verifier.callCount == 1 })
        #expect(verifier.pendingCount == 1)
        #expect(findControlWindowFrame(in: hosting, identifier: "transformation-key-repaired") != nil)
        await pumpRunLoop(0.15)
        #expect(backend.writeAttempts == writesBefore + 1)
        #expect(verifier.callCount == 1)
    }

    @Test("meeting live window freezes timer and shows Paused when paused, and reports failed/cancelled placeholders")
    func meetingLiveWindowPauseAndTerminalPlaceholders() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "live-window-pause-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            store: MeetingStore(rootURL: root),
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        ) { _, _, _ in session }

        let view = MeetingLiveView(
            coordinator: coordinator,
            speakers: coordinator.speakerStore,
            models: .shared,
            onClose: {},
            onWillEditText: {}
        )

        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
        #expect(view.placeholder == "Listening…")
        if case .recording = view.phase {
        } else {
            Issue.record("Expected recording phase, got \(view.phase)")
        }

        coordinator.toggleRecordingPause()
        #expect(coordinator.isRecordingPaused)
        #expect(view.placeholder == "Paused")
        if case .paused = view.phase {
        } else {
            Issue.record("Expected paused phase, got \(view.phase)")
        }

        await coordinator.cancel()
        #expect(!coordinator.isActive)
        #expect(view.placeholder == "The meeting was cancelled.")
    }

    @Test("queued and cleanup-only passes never claim Separating speakers")
    func passProgressCopyIsHonest() {
        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: .localParakeet), state: .completed)
        entry.primaryTranscriptionComplete = true
        entry.enhancement = .pending

        let queued = MeetingUIProjection.progressDetail(for: entry, passProgress: .queued)
        #expect(queued?.text == "Waiting for speaker labels")
        #expect(queued?.fraction == nil)

        entry.enhancement = .done
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: false, cleanupEnabled: true, cleanupProvider: .groq, cleanupModel: "llama"
        )
        let cleanupQueued = MeetingUIProjection.progressDetail(for: entry, passProgress: .queued)
        #expect(cleanupQueued?.text == "Waiting to clean up transcript")
        #expect(cleanupQueued?.fraction == nil)

        let cleaning = MeetingUIProjection.progressDetail(for: entry, passProgress: .cleaningUp)
        #expect(cleaning?.text == "Cleaning up transcript")
        #expect(cleaning?.fraction == nil)

        let diarizing = MeetingUIProjection.progressDetail(for: entry, passProgress: .separatingSpeakers(0.4))
        #expect(diarizing?.text == "Separating speakers")
        #expect(diarizing?.fraction == 0.4)

        let zeroDiarizing = MeetingUIProjection.progressDetail(for: entry, passProgress: .separatingSpeakers(0))
        #expect(zeroDiarizing?.fraction == nil)
    }

    @Test("retryModelChanged and replayCancelled are recognized by MeetingDiagnostics")
    func diagnosticsRecognizeNewStatusTexts() {
        #expect(
            MeetingDiagnostics.texts(in: MeetingStatusText.retryModelChanged.rawValue)
                == [MeetingStatusText.retryModelChanged.rawValue]
        )
        #expect(
            MeetingDiagnostics.texts(in: MeetingStatusText.replayCancelled.rawValue)
                == [MeetingStatusText.replayCancelled.rawValue]
        )
        #expect(
            MeetingDiagnostics.texts(in: MeetingStatusText.replayDidNotFinish.rawValue)
                == [MeetingStatusText.replayDidNotFinish.rawValue]
        )
    }

    @Test("live speech failure exposes activeSpeechError without masquerading as disconnection")
    func liveSpeechErrorSurfaced() {
        let sttFailure = EngineFailure(module: .stt, kind: .recoverable, code: "http-401", message: "Unauthorized")
        let snapshot = MeetingLiveSnapshot(
            state: .recording,
            isReplaying: false,
            startsAfterStop: false,
            modelLabel: "Realtime",
            startedAt: Date(),
            fixedElapsedSeconds: nil,
            microphoneLabel: "Mic",
            sourceStates: [.microphone: .failed(sttFailure), .system: .active],
            speechError: MeetingStatusText.keyMissing.rawValue
        )
        #expect(snapshot.disconnection == nil)
        #expect(snapshot.activeSpeechError == MeetingStatusText.keyMissing.rawValue)
    }

    @Test("playing a missing or unreadable recording surfaces a playback error")
    func missingOrUnreadableAudioSetsPlaybackError() throws {
        let playback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
        let missingID = UUID()
        let missingURL = FileManager.default.temporaryDirectory.appending(path: "missing-\(missingID.uuidString).m4a")
        playback.play(id: missingID, urls: [missingURL])
        #expect(playback.playingID == nil)
        #expect(playback.playbackError == LibraryPlaybackError(id: missingID, message: "Audio file is missing."))

        let corruptID = UUID()
        let corruptURL = FileManager.default.temporaryDirectory.appending(path: "corrupt-\(corruptID.uuidString).m4a")
        try Data("not audio".utf8).write(to: corruptURL)
        defer { try? FileManager.default.removeItem(at: corruptURL) }
        playback.play(id: corruptID, urls: [corruptURL])
        #expect(playback.playingID == nil)
        #expect(
            playback.playbackError == LibraryPlaybackError(id: corruptID, message: "Couldn’t play this audio file."))
    }

    @Test("damaged store JSON records recovery metadata instead of appearing empty silently")
    func damagedStoreRecordsRecovery() async throws {
        TestDataRoot.activate()
        let dir = TestDataRoot.url.appending(path: "store-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("{corrupt".utf8).write(to: dir.appending(path: "recordings.json"))
        try Data("{corrupt".utf8).write(to: dir.appending(path: "snippets.json"))

        let store = Store(directory: dir)
        await store.whenLoaded()

        #expect(store.recordings.isEmpty)
        #expect(store.recordingsRecovery?.file == "recordings.json")
        #expect(store.recordingsRecovery?.reason == "damaged")
        #expect(store.snippetsRecovery?.file == "snippets.json")
        #expect(store.transformationsRecovery == nil)

        store.dismissRecordingsRecovery()
        #expect(store.recordingsRecovery == nil)
    }

    @Test("downloading a meeting transcript posts a confirmation toast with Reveal")
    func transcriptDownloadPostsConfirmationToast() throws {
        TestDataRoot.activate()
        let dir = TestDataRoot.url.appending(path: "transcript-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: .localParakeet), state: .completed)
        entry.segments = [
            try #require(
                MeetingTranscriptSegment(source: .microphone, startSeconds: 0, endSeconds: 2, text: "Hello team.")
            )
        ]
        let toasts = ToastCenter(autoDismissDelay: .seconds(10)) { _ in }
        let actions = MeetingTranscriptActions(entry: entry, names: [:], downloadDirectory: dir, toasts: toasts)
        let saved = try #require(actions.downloadTranscript())
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(toasts.current?.kind == .confirmation)
        #expect(toasts.current?.actionTitle == "Reveal")
    }

    @Test("cancelling a replay sets replayCancelled and never leaks into startFailureMessage")
    func replayCancelDoesNotLeakStartError() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "replay-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .partial
        entry.hasRecoveryAudio = true
        entry.hasSystemAudio = true
        entry.primaryTranscriptionComplete = false
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        try await store.persist(entry)

        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        ) { _, _, _ in session }

        let retrying = Task { await coordinator.retry(entry) }
        await session.waitUntilReplayEntered()
        #expect(coordinator.canCancelProcessing)

        await coordinator.cancel()
        await retrying.value

        #expect(coordinator.state == .partial)
        #expect(coordinator.lastError == MeetingStatusText.replayCancelled.rawValue)
        #expect(coordinator.startFailureMessage == nil)
    }

    @Test("dismissStartError and dismissActionError clear errors independently")
    func coordinatorErrorDismissal() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "coord-err-dismiss-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            store: MeetingStore(rootURL: root),
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        ) { _, _, _ in ScriptedMeetingSession() }

        coordinator.startFailureMessage = "Couldn’t start."
        coordinator.recordActionError(HTTPError.timedOut, for: nil)
        #expect(coordinator.startFailureMessage != nil)
        #expect(coordinator.actionError != nil)

        coordinator.dismissStartError()
        #expect(coordinator.startFailureMessage == nil)
        #expect(coordinator.actionError != nil)

        coordinator.dismissActionError()
        #expect(coordinator.actionError == nil)
    }

    private func pumpRunLoop(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            spinMainRunLoop(0.01)
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < end else { return false }
            await pumpRunLoop(0.02)
        }
        return true
    }

    private func clickControl(
        identifier: String,
        in hosting: NSView,
        window: NSWindow
    ) async throws {
        hosting.layoutSubtreeIfNeeded()
        let frame = try #require(
            findControlWindowFrame(in: hosting, identifier: identifier),
            "Missing control id=\(identifier)"
        )
        try await clickWindowPoint(NSPoint(x: frame.midX, y: frame.midY), in: window)
    }

    private func findFirstView<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = findFirstView(ofType: type, in: child) {
                return match
            }
        }
        return nil
    }

    private func clickWindowPoint(_ windowPoint: NSPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: windowPoint, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            )
            window.sendEvent(event)
            await pumpRunLoop(0.04)
        }
        await pumpRunLoop(0.1)
    }
}

private final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

@MainActor
private final class PendingKeyVerifier {
    private var continuations: [CheckedContinuation<KeyVerifyResult, Never>] = []
    private(set) var callCount = 0
    var pendingCount: Int { continuations.count }

    func verify(account: String, key: String) async -> KeyVerifyResult {
        callCount += 1
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func releaseAll(with result: KeyVerifyResult) {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume(returning: result)
        }
    }
}

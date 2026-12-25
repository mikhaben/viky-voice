import Foundation
import MCP
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private struct SnapshotDisposer: MeetingFileDisposing {
    func dispose(_ url: URL, toTrash: Bool) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

private final class SnapshotBox<Value: Sendable>: Sendable {
    let mutex: Mutex<Value>

    init(_ initial: Value) {
        mutex = Mutex(initial)
    }
}

private final class SnapshotSessionBox: Sendable {
    let mutex: Mutex<[ScriptedMeetingSession]>

    init(_ sessions: [ScriptedMeetingSession] = []) {
        mutex = Mutex(sessions)
    }

    func next() -> ScriptedMeetingSession {
        mutex.withLock { queue in
            if !queue.isEmpty { return queue.removeFirst() }
            return ScriptedMeetingSession()
        }
    }
}

@MainActor
private final class ApprovalRaceFixture {
    let isolated: IsolatedStore
    let meetingStore: MeetingStore
    let speakerStore: MeetingSpeakerStore
    let appState: AppState
    let coordinator: MeetingCoordinator
    let sessions: SnapshotSessionBox
    let transformCalls: SnapshotBox<[(TransformProviderKind, String, String, String)]>

    init(queuedSessions: [ScriptedMeetingSession] = []) {
        isolated = IsolatedStore()
        let meetingsDir = isolated.directory.appending(path: "Meetings")
        try? FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
        meetingStore = MeetingStore(
            rootURL: meetingsDir,
            disposer: SnapshotDisposer(),
            playbackEncoder: { _, _ in })
        speakerStore = MeetingSpeakerStore(fileURL: meetingsDir.appending(path: "speakers.json"))
        let calls = SnapshotBox<[(TransformProviderKind, String, String, String)]>([])
        transformCalls = calls
        appState = AppState(
            runTransformation: { provider, model, prompt, text in
                calls.mutex.withLock { $0.append((provider, model, prompt, text)) }
                return "RESULT[\(provider.rawValue):\(model)]: \(text)"
            },
            store: isolated.store)
        let box = SnapshotSessionBox(queuedSessions)
        sessions = box
        let assembly = MeetingAssembly(
            makeControlledSession: { _, _, _, _ in box.next() },
            makeDecoder: { _ in nil },
            transcripts: .swift,
            speakerPasses: MeetingSpeakerPasses(
                diarizerInstalled: { false },
                label: { _, _, _ in throw CancellationError() },
                repairSeams: { segments, _, _, _ in segments }),
            lifecycle: .production)
        coordinator = MeetingCoordinator(
            appState: appState,
            store: meetingStore,
            speakerStore: speakerStore,
            assembly: assembly,
            resolveLabelling: { _ in nil })
        appState.configureMeetingCoordinator(coordinator)
    }

    func tearDown() {
        coordinator.stopMeetingMonitor()
        isolated.removeFiles()
    }
}

private func resultText(_ result: CallTool.Result) -> String {
    for item in result.content {
        if case .text(let text, _, _) = item { return text }
    }
    return ""
}

@MainActor
@Suite("MCP approval snapshot binding", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MCPApprovalSnapshotTests {
    private func enableAllGroups(in defaults: UserDefaults) {
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(true, forKey: SettingsKeys.mcpToolsTransformations)
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)
        defaults.set(true, forKey: SettingsKeys.mcpToolsSnippets)
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
    }

    @Test("approving Pause never resumes when the user manually paused while approval was open")
    func pauseMeetingDoesNotReverseApprovedDirection() async throws {
        let session = ScriptedMeetingSession()
        let fixture = ApprovalRaceFixture(queuedSessions: [session])
        defer { fixture.tearDown() }
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            MeetingStartConsent.remember(
                MeetingStartConfiguration.current(speakerMemory: fixture.speakerStore.memoryEnabled),
                defaults: defaults)
            await fixture.coordinator.start()?.value
            #expect(await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording })
            #expect(fixture.coordinator.isRecordingPaused == false)

            var sawSummary = ""
            let registry = MCPToolRegistry.live(
                appState: fixture.appState,
                requestApproval: { summary in
                    sawSummary = summary
                    fixture.coordinator.toggleRecordingPause()
                    return .approved
                },
                defaults: defaults)

            let res = try await registry.call(name: "pause_meeting", args: [:])
            #expect(sawSummary == "pause the current meeting")
            #expect(res.isError != true)
            #expect(fixture.coordinator.isRecordingPaused == true)

            await fixture.coordinator.stop()
        }
    }

    @Test("pause_meeting and stop_meeting refuse when a replacement meeting started while approval was open")
    func pauseAndStopRefuseReplacementMeeting() async throws {
        let firstSession = ScriptedMeetingSession()
        let secondSession = ScriptedMeetingSession()
        let thirdSession = ScriptedMeetingSession()
        let fourthSession = ScriptedMeetingSession()
        let fixture = ApprovalRaceFixture(queuedSessions: [firstSession, secondSession, thirdSession, fourthSession])
        defer { fixture.tearDown() }
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            MeetingStartConsent.remember(
                MeetingStartConfiguration.current(speakerMemory: fixture.speakerStore.memoryEnabled),
                defaults: defaults)

            await fixture.coordinator.start()?.value
            #expect(await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording })
            let firstID = try #require(fixture.coordinator.activeEntry?.id)

            let pauseRegistry = MCPToolRegistry.live(
                appState: fixture.appState,
                requestApproval: { _ in
                    await fixture.coordinator.stop()
                    await fixture.coordinator.start()?.value
                    _ = await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording }
                    return .approved
                },
                defaults: defaults)

            let pauseResult = try await pauseRegistry.call(name: "pause_meeting", args: ["paused": true])
            let secondID = try #require(fixture.coordinator.activeEntry?.id)
            #expect(secondID != firstID)
            #expect(pauseResult.isError == true)
            #expect(fixture.coordinator.isRecordingPaused == false)

            let stopRegistry = MCPToolRegistry.live(
                appState: fixture.appState,
                requestApproval: { _ in
                    await fixture.coordinator.stop()
                    await fixture.coordinator.start()?.value
                    _ = await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording }
                    return .approved
                },
                defaults: defaults)

            let stopResult = try await stopRegistry.call(name: "stop_meeting", args: [:])
            let thirdID = try #require(fixture.coordinator.activeEntry?.id)
            #expect(thirdID != secondID)
            #expect(stopResult.isError == true)
            #expect(fixture.coordinator.state == .recording)

            await fixture.coordinator.stop()
        }
    }

    @Test("transform_text refuses when the active preset switches to cloud while approval is open")
    func transformTextRefusesActivePresetSwitchToCloud() async throws {
        let fixture = ApprovalRaceFixture()
        defer { fixture.tearDown() }
        await fixture.isolated.store.whenLoaded()
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)

        let localPreset = TransformationPreset(
            id: UUID(), name: "Private Local", provider: .local, model: LocalTextModelCatalog.defaultModel.id,
            systemPrompt: "Fix punctuation.")
        let cloudPreset = TransformationPreset(
            id: UUID(), name: "Cloud Rewrite", provider: .openai, model: "gpt-6.2-sol",
            systemPrompt: "Rewrite.")
        fixture.isolated.store.addTransformation(localPreset)
        fixture.isolated.store.addTransformation(cloudPreset)
        fixture.isolated.store.activeTransformationID = localPreset.id

        var approvedSummary = ""
        let registry = MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { summary in
                approvedSummary = summary
                fixture.isolated.store.activeTransformationID = cloudPreset.id
                return .approved
            },
            defaults: defaults)

        let result = try await registry.call(name: "transform_text", args: ["text": "sensitive local notes"])
        #expect(approvedSummary.contains("Private Local"))
        #expect(result.isError == true)
        #expect(fixture.transformCalls.mutex.withLock { $0.isEmpty })
    }

    @Test("transform_text refuses when the approved preset is edited from local to cloud while approval is open")
    func transformTextRefusesEditedPresetProviderChange() async throws {
        let fixture = ApprovalRaceFixture()
        defer { fixture.tearDown() }
        await fixture.isolated.store.whenLoaded()
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)

        let localPreset = TransformationPreset(
            id: UUID(), name: "Clean", provider: .local, model: LocalTextModelCatalog.defaultModel.id,
            systemPrompt: "Fix punctuation.")
        fixture.isolated.store.addTransformation(localPreset)

        let registry = MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { _ in
                var edited = localPreset
                edited.provider = .openai
                edited.model = "gpt-6.2-sol"
                fixture.isolated.store.updateTransformation(edited)
                return .approved
            },
            defaults: defaults)

        let result = try await registry.call(
            name: "transform_text",
            args: ["text": "private transcript", "id_or_name": .string(localPreset.id.uuidString)])
        #expect(result.isError == true)
        #expect(fixture.transformCalls.mutex.withLock { $0.isEmpty })
    }

    @Test("delete_transformation and set_active_transformation by name refuse when a different preset takes the name")
    func transformationNameLookupsBindResolvedID() async throws {
        let fixture = ApprovalRaceFixture()
        defer { fixture.tearDown() }
        await fixture.isolated.store.whenLoaded()
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)

        let original = TransformationPreset(
            id: UUID(), name: "Summary", provider: .local, model: LocalTextModelCatalog.defaultModel.id,
            systemPrompt: "Old.")
        fixture.isolated.store.addTransformation(original)

        var replacementID: UUID?
        let deleteRegistry = MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { _ in
                fixture.isolated.store.deleteTransformation(original)
                let replacement = TransformationPreset(
                    id: UUID(), name: "Summary", provider: .openai, model: "gpt-6.2-sol", systemPrompt: "New.")
                replacementID = replacement.id
                fixture.isolated.store.addTransformation(replacement)
                return .approved
            },
            defaults: defaults)

        let deleteResult = try await deleteRegistry.call(
            name: "delete_transformation", args: ["id_or_name": "Summary"])
        #expect(deleteResult.isError == true)
        let keptID = try #require(replacementID)
        #expect(fixture.isolated.store.transformations.contains { $0.id == keptID })

        var secondReplacementID: UUID?
        let activateRegistry = MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { _ in
                if let current = fixture.isolated.store.transformations.first(where: { $0.id == keptID }) {
                    fixture.isolated.store.deleteTransformation(current)
                }
                let other = TransformationPreset(
                    id: UUID(), name: "Summary", provider: .groq, model: "openai/gpt-oss-120b",
                    systemPrompt: "Other.")
                secondReplacementID = other.id
                fixture.isolated.store.addTransformation(other)
                return .approved
            },
            defaults: defaults)

        let activateResult = try await activateRegistry.call(
            name: "set_active_transformation", args: ["id_or_name": "Summary"])
        #expect(activateResult.isError == true)
        #expect(fixture.isolated.store.activeTransformationID != secondReplacementID)
    }

    @Test("claim_dictation refuses when another client claims the route while approval is open")
    func claimDictationRefusesChangedHolderDuringApproval() async throws {
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        let router = DictationRouter()
        defer { router.release(reason: .released) }

        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in
                _ = router.claim(clientLabel: "Other Client", leaseSeconds: 120)
                return .approved
            },
            defaults: defaults,
            router: router)

        let result = try await registry.call(name: "claim_dictation", args: [:])
        #expect(result.isError == true)
        #expect(router.holder?.clientLabel == "Other Client")
    }

    @Test("set_voice and set_appearance refuse when omitted parent setting changes while approval is open")
    func settingsToolsRefuseChangedParentSelectionDuringApproval() async throws {
        let suite = "mcp-approval-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        enableAllGroups(in: defaults)
        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-realtime-2.1-mini", forKey: SettingsKeys.ttsModel)
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)

        let voiceRegistry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in
                defaults.set(TTSProviderKind.google.rawValue, forKey: SettingsKeys.ttsProvider)
                defaults.set("gemini-3.8-flash-tts", forKey: SettingsKeys.ttsModel)
                return .approved
            },
            defaults: defaults)

        let voiceRes = try await voiceRegistry.call(name: "set_voice", args: ["voice": "marin"])
        #expect(voiceRes.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) != "marin")

        let appearanceRegistry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in
                defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
                return .approved
            },
            defaults: defaults)

        let appearanceRes = try await appearanceRegistry.call(
            name: "set_appearance", args: ["colors": "herbarium"])
        #expect(appearanceRes.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.folioColors) == nil)
        #expect(resultText(appearanceRes).isEmpty == false)
    }

    @Test("start_meeting refuses when meeting recording settings change while approval is open")
    func startMeetingRefusesChangedConfigurationDuringApproval() async throws {
        let session = ScriptedMeetingSession()
        let fixture = ApprovalRaceFixture(queuedSessions: [session])
        defer { fixture.tearDown() }
        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            MeetingStartConsent.remember(
                MeetingStartConfiguration.current(speakerMemory: fixture.speakerStore.memoryEnabled),
                defaults: defaults)

            let registry = MCPToolRegistry.live(
                appState: fixture.appState,
                requestApproval: { _ in
                    defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
                    return .approved
                },
                defaults: defaults)

            let res = try await registry.call(name: "start_meeting", args: [:])
            #expect(res.isError == true)
            #expect(fixture.coordinator.isActive == false)
            #expect(session.captureStarted == false)
        }
    }

    @Test("approved set_voice refuses when group is disabled and provider switches during async validation")
    func setVoiceRefusesWhenGroupDisabledAndProviderSwitchedDuringAsyncValidation() async throws {
        let suite = "mcp-set-voice-async-race-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        enableAllGroups(in: defaults)
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.supertonic3.id, forKey: SettingsKeys.ttsModel)
        defaults.set("F1", forKey: SettingsKeys.ttsVoice)

        let started = SettlementLatch()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hitCount = SnapshotBox(0)

        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            let count = hitCount.mutex.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                Task { await started.settle() }
                _ = release.wait(timeout: .now() + .seconds(5))
            }
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }

        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in .approved },
            defaults: defaults)

        let callTask = Task {
            try await registry.call(
                name: "set_voice",
                args: ["model": "kokoro", "voice": "af_heart"])
        }

        await started.wait()

        defaults.set(false, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(TTSProviderKind.google.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gemini-3.8-flash-tts", forKey: SettingsKeys.ttsModel)
        defaults.set("Kore", forKey: SettingsKeys.ttsVoice)

        release.signal()
        let result = try await callTask.value

        #expect(result.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == TTSProviderKind.google.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.ttsModel) == "gemini-3.8-flash-tts")
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "Kore")
    }

    @Test("approved set_voice refuses when provider switches during async validation while group stays enabled")
    func setVoiceRefusesWhenProviderSwitchesDuringAsyncValidation() async throws {
        let suite = "mcp-set-voice-provider-race-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        enableAllGroups(in: defaults)
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.supertonic3.id, forKey: SettingsKeys.ttsModel)
        defaults.set("F1", forKey: SettingsKeys.ttsVoice)

        let started = SettlementLatch()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hitCount = SnapshotBox(0)

        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            let count = hitCount.mutex.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                Task { await started.settle() }
                _ = release.wait(timeout: .now() + .seconds(5))
            }
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }

        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in .approved },
            defaults: defaults)

        let callTask = Task {
            try await registry.call(
                name: "set_voice",
                args: ["model": "kokoro", "voice": "af_heart"])
        }

        await started.wait()

        defaults.set(TTSProviderKind.google.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gemini-3.8-flash-tts", forKey: SettingsKeys.ttsModel)
        defaults.set("Kore", forKey: SettingsKeys.ttsVoice)

        release.signal()
        let result = try await callTask.value

        #expect(result.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsProvider) == TTSProviderKind.google.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.ttsModel) == "gemini-3.8-flash-tts")
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "Kore")
    }

    @Test("retranscribe_recording refuses when custom base URL changes while approval is open")
    func retranscribeRecordingRefusesCustomBaseURLChangeDuringApproval() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        await isolated.store.whenLoaded()

        let recording = RecordingEntry(
            id: UUID(), date: Date(), duration: 2.0, transcript: "",
            provider: "Custom", model: "whisper-custom", errorMessage: "Previous failure",
            fileName: "sample.wav")
        try makeSilentWAV(at: recording.fileURL)
        isolated.store.addRecording(recording)

        let seenConfigs = SnapshotBox<[DictationConfig]>([])
        let appState = AppState(
            makeSTTEngine: { config in
                seenConfigs.mutex.withLock { $0.append(config) }
                return SnapshotStubSTTEngine(text: "transcribed")
            },
            store: isolated.store)

        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("http://127.0.0.1:8001/v1", forKey: SettingsKeys.customBaseURL)
        defaults.set("whisper-custom", forKey: SettingsKeys.customModelID)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            let registry = MCPToolRegistry.live(
                appState: appState,
                requestApproval: { _ in
                    defaults.set("http://127.0.0.1:9999/v1", forKey: SettingsKeys.customBaseURL)
                    return .approved
                },
                defaults: defaults)

            let res = try await registry.call(
                name: "retranscribe_recording",
                args: ["id": .string(recording.id.uuidString)])
            #expect(res.isError == true)
            _ = await waitForObserved(within: .milliseconds(150)) { !seenConfigs.mutex.withLock { $0.isEmpty } }
            #expect(seenConfigs.mutex.withLock { $0.isEmpty })
        }
    }

    @Test(
        "retranscribe_recording executes with the approved custom endpoint even if settings change right after return"
    )
    func retranscribeRecordingCarriesApprovedConfigAfterReturn() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        await isolated.store.whenLoaded()

        let recording = RecordingEntry(
            id: UUID(), date: Date(), duration: 2.0, transcript: "",
            provider: "Custom", model: "whisper-custom", errorMessage: "Previous failure",
            fileName: "sample-fixed.wav")
        try makeSilentWAV(at: recording.fileURL)
        isolated.store.addRecording(recording)

        let seenConfigs = SnapshotBox<[DictationConfig]>([])
        let ranLatch = SettlementLatch()
        let appState = AppState(
            makeSTTEngine: { config in
                seenConfigs.mutex.withLock { $0.append(config) }
                ranLatch.settle()
                return SnapshotStubSTTEngine(text: "retranscribed ok")
            },
            store: isolated.store)

        let defaults = SettingsPreferences.defaults
        enableAllGroups(in: defaults)
        defaults.set(STTProviderKind.custom.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("http://127.0.0.1:8001/v1", forKey: SettingsKeys.customBaseURL)
        defaults.set("whisper-custom", forKey: SettingsKeys.customModelID)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            let registry = MCPToolRegistry.live(
                appState: appState,
                requestApproval: { _ in .approved },
                defaults: defaults)

            let res = try await registry.call(
                name: "retranscribe_recording",
                args: ["id": .string(recording.id.uuidString)])
            defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
            defaults.set("http://127.0.0.1:9999/v1", forKey: SettingsKeys.customBaseURL)
            defaults.set("other-model", forKey: SettingsKeys.customModelID)

            #expect(res.isError != true)
            await ranLatch.wait()
            let used = try #require(seenConfigs.mutex.withLock { $0.first })
            #expect(used.provider == .custom)
            #expect(used.customBaseURL == "http://127.0.0.1:8001/v1")
            #expect(used.customModelID == "whisper-custom")
        }
    }

    private func makeSilentWAV(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sampleCount = 1_600
        let sampleRate: UInt32 = 16_000
        let bytesPerSample: UInt16 = 2
        let dataBytes = UInt32(sampleCount) * UInt32(bytesPerSample)
        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(contentsOf: withUnsafeBytes(of: (36 + dataBytes).littleEndian) { $0 })
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: sampleRate.littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: (sampleRate * UInt32(bytesPerSample)).littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: bytesPerSample.littleEndian) { $0 })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { $0 })
        data.append(contentsOf: Array("data".utf8))
        data.append(contentsOf: withUnsafeBytes(of: dataBytes.littleEndian) { $0 })
        data.append(Data(count: Int(dataBytes)))
        try data.write(to: url)
    }
}

private final class SnapshotStubSTTEngine: STTEngine, Sendable {
    let id = ModuleID(rawValue: "snapshot-stub-stt")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)
    let text: String

    init(text: String) {
        self.text = text
    }

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        let reply = text
        return AsyncThrowingStream { continuation in
            continuation.yield(STTResult(text: reply, state: .final))
            continuation.finish()
        }
    }

    func cancel() async {}
}

import AVFoundation
import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import VikyVoice

private final class SlowFakeKeychain: KeychainBackend, @unchecked Sendable {
    private let delaySeconds: TimeInterval
    private let storage: Mutex<[String: String]>
    private let counts = Mutex<(mainThread: Int, background: Int)>((0, 0))

    init(delayMilliseconds: Int = 300, seeded: [String: String] = [:]) {
        self.delaySeconds = TimeInterval(delayMilliseconds) / 1000
        self.storage = Mutex(seeded)
    }

    var callCounts: (mainThread: Int, background: Int) {
        counts.withLock { $0 }
    }

    private func recordAndDelay() {
        counts.withLock { current in
            if Thread.isMainThread {
                current.mainThread += 1
            } else {
                current.background += 1
            }
        }
        Thread.sleep(forTimeInterval: delaySeconds)
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        recordAndDelay()
        guard let account = query[kSecAttrAccount as String] as? String else {
            return (errSecParam, nil)
        }
        guard let value = storage.withLock({ $0[account] }) else {
            return (errSecItemNotFound, nil)
        }
        return (errSecSuccess, Data(value.utf8) as CFData)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        recordAndDelay()
        guard let account = attributes[kSecAttrAccount as String] as? String,
            let data = attributes[kSecValueData as String] as? Data,
            let value = String(data: data, encoding: .utf8)
        else {
            return errSecParam
        }
        storage.withLock { $0[account] = value }
        return errSecSuccess
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        recordAndDelay()
        guard let account = query[kSecAttrAccount as String] as? String,
            let data = changes[kSecValueData as String] as? Data,
            let value = String(data: data, encoding: .utf8)
        else {
            return errSecParam
        }
        return storage.withLock { current in
            guard current[account] != nil else { return errSecItemNotFound }
            current[account] = value
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        recordAndDelay()
        guard let account = query[kSecAttrAccount as String] as? String else {
            return errSecParam
        }
        return storage.withLock { current in
            current.removeValue(forKey: account) != nil ? errSecSuccess : errSecItemNotFound
        }
    }
}

private struct SlowFakeWindowRoot: View {
    let store: Store
    let appState: AppState
    let windowManager: WindowManager
    let keychainBackend: any KeychainBackend
    let defaults: UserDefaults
    let hooks: MainWindowPageHooks
    let toasts: ToastCenter
    @Bindable var selection: PinSelection

    var body: some View {
        MainWindowShell(
            store: store,
            appState: appState,
            selection: $selection.pane,
            permissions: .shared,
            updates: .shared,
            toasts: toasts,
            windowManager: windowManager,
            keychainBackend: keychainBackend,
            defaults: defaults,
            hooks: hooks
        )
        .themed()
        .defaultAppStorage(defaults)
    }
}

@MainActor
private final class MainThreadBlockObserver {
    private var observer: CFRunLoopObserver?
    private var passStart: CFAbsoluteTime?
    private(set) var maxPassMilliseconds: Double = 0
    private(set) var firstVisibleCommitSeen = false
    private weak var container: HostedPagesContainerView?

    init(container: HostedPagesContainerView?) {
        self.container = container
        let activities: CFRunLoopActivity = [.afterWaiting, .beforeTimers, .beforeWaiting]
        observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                self?.handle(activity)
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func reset() {
        passStart = nil
        maxPassMilliseconds = 0
        firstVisibleCommitSeen = false
    }

    func invalidate() {
        if let observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = nil
        }
    }

    private func handle(_ activity: CFRunLoopActivity) {
        let now = CFAbsoluteTimeGetCurrent()
        if activity == .beforeWaiting {
            if let start = passStart {
                let durationMs = (now - start) * 1000
                if durationMs > maxPassMilliseconds {
                    maxPassMilliseconds = durationMs
                }
                passStart = nil
            }
            if let container, container.subviews.contains(where: { !$0.isHidden && $0.alphaValue > 0 }) {
                firstVisibleCommitSeen = true
            }
        } else if passStart == nil {
            passStart = now
        }
    }
}

@MainActor
@Suite("Slow-fake page switching guard", .serialized, IsolatedSettings())
struct SlowFakePageSwitchGuardTests {
    @Test("switching through all 15 pages at clicking pace never blocks on 300 ms system, disk or Keychain fakes")
    func switchingAllPagesNeverBlocksOnSlowSystemDiskOrKeychainFakes() async throws {
        let mainThreadHits = Mutex<[String]>([])
        let backgroundHits = Mutex<Set<String>>([])
        let delay: TimeInterval = 0.3

        let record: @Sendable (String) -> Void = { owner in
            if Thread.isMainThread {
                mainThreadHits.withLock { $0.append(owner) }
            } else {
                _ = backgroundHits.withLock { $0.insert(owner) }
            }
            Thread.sleep(forTimeInterval: delay)
        }

        let slowKeychain = SlowFakeKeychain(
            delayMilliseconds: 300,
            seeded: [
                KeychainAccounts.openai: "sk-test-openai",
                KeychainAccounts.groq: "gsk-test-groq",
            ]
        )

        PermissionsMonitor.setProbeForTesting {
            record("permissions")
            return (.authorized, true)
        }
        LoginItemStore.setProbeForTesting(status: {
            record("loginItem")
            return (true, .enabled)
        })
        RecordingMicrophoneCache.setSnapshotLoaderForTesting {
            record("microphones")
            return RecordingMicrophoneSnapshot(
                devices: [MicrophoneDevice(id: "slow-mic", name: "Studio Mic", modelID: "slow-model")],
                defaultDeviceID: "slow-mic",
                bluetoothIDs: []
            )
        }
        TTSCatalog.setSystemVoiceEnumeratorForTesting {
            record("voices")
            return [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha (en-US)")]
        }
        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            record("kokoroVoices")
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        SystemSounds.setEnumeratorForTesting {
            record("sounds")
            return ["Pop", "Tink"]
        }
        AppDataLocationsStore.setProbeForTesting(
            locations: {
                record("dataLocations")
                return [
                    AppDataLocations.Location(
                        id: "recordings",
                        name: "Recordings",
                        detail: "Audio and transcripts",
                        url: URL(fileURLWithPath: "/tmp/viky-slow-fake-recordings"),
                        isOwned: true
                    )
                ]
            },
            size: { _ in
                record("dataLocationSize")
                return 4096
            }
        )
        defer {
            PermissionsMonitor.setProbeForTesting(nil)
            LoginItemStore.setProbeForTesting(status: nil)
            RecordingMicrophoneCache.setSnapshotLoaderForTesting(nil)
            TTSCatalog.setSystemVoiceEnumeratorForTesting(nil)
            TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil)
            SystemSounds.setEnumeratorForTesting(nil)
            AppDataLocationsStore.setProbeForTesting(locations: nil, size: nil)
        }

        let fixture = try await NavigationPinFixture()
        fixture.window.contentView = nil
        fixture.window.close()
        defer { fixture.tearDown() }

        let hooks = MainWindowPageHooks()
        hooks.initialWarmDelay = .milliseconds(30)
        hooks.initialWarmStepDelay = .milliseconds(10)
        hooks.quietPrepareDelay = .milliseconds(1200)
        let preparedCount = Mutex(0)
        hooks.onHostedPagePrepared = { _ in preparedCount.withLock { $0 += 1 } }

        let customSelection = PinSelection()
        let customWindow = WindowManager.makeWindow(frame: NSRect(x: 40, y: 40, width: 940, height: 680))
        customWindow.ignoresMouseEvents = true
        let rootView = SlowFakeWindowRoot(
            store: fixture.store,
            appState: fixture.appState,
            windowManager: fixture.windowManager,
            keychainBackend: slowKeychain,
            defaults: fixture.defaults,
            hooks: hooks,
            toasts: fixture.toasts,
            selection: customSelection
        )
        let host = WindowManager.makeHostingView(rootView: rootView)
        customWindow.contentView = host
        customWindow.orderFrontImperceptibly()
        defer {
            customWindow.contentView = nil
            customWindow.close()
        }

        let warmed = await fixture.waitUntil(seconds: 6) {
            preparedCount.withLock { $0 } >= Pane.allCases.count - 1
        }
        #expect(warmed)

        let container = Self.findHostedPagesContainer(in: host)
        let observer = MainThreadBlockObserver(container: container)
        defer { observer.invalidate() }

        let order = Pane.allCases.filter { $0 != .recordings } + [.recordings]
        for round in 0..<2 {
            for pane in order {
                observer.reset()
                let switchStart = CFAbsoluteTimeGetCurrent()
                customSelection.pane = pane
                let sliceDeadline = Date().addingTimeInterval(0.25)
                while Date() < sliceDeadline {
                    fixture.pump(milliseconds: 8)
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - switchStart) * 1000
                #expect(
                    observer.firstVisibleCommitSeen,
                    "round \(round) pane \(pane.rawValue) lost its first visible frame commit"
                )
                #expect(
                    observer.maxPassMilliseconds < 180,
                    "round \(round) pane \(pane.rawValue) blocked main thread for \(Int(observer.maxPassMilliseconds)) ms (elapsed \(Int(elapsedMs)) ms)"
                )
            }
        }

        #expect(
            mainThreadHits.withLock { $0 }.isEmpty,
            "slow fakes called on main thread: \(mainThreadHits.withLock { $0 })"
        )
        #expect(slowKeychain.callCounts.mainThread == 0, "Keychain called on main thread")
        #expect(slowKeychain.callCounts.background > 0, "expected background Keychain reads")
        let seenBackground = backgroundHits.withLock { $0 }
        #expect(seenBackground.contains("permissions"))
        #expect(seenBackground.contains("loginItem"))
        #expect(seenBackground.contains("microphones"))
        #expect(seenBackground.contains("voices"))
        #expect(seenBackground.contains("sounds"))
        #expect(seenBackground.contains("dataLocations"))
    }

    @Test("MCP list_models reads Keychain presence off the main thread under SlowFakeKeychain")
    func mcpListModelsNeverReadsKeychainOnMainThread() async throws {
        let slowKeychain = SlowFakeKeychain(
            delayMilliseconds: 20,
            seeded: [
                KeychainAccounts.groq: "fixture-groq-value",
                KeychainAccounts.openai: "fixture-openai-value",
            ]
        )
        let suite = "slow-mcp-list-models-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)

        try await Keychain.$backend.withValue(slowKeychain) {
            let registry = MCPToolRegistry.live(
                appState: nil, requestApproval: { _ in .denied }, defaults: defaults)
            let result = try await registry.call(name: "list_models", args: [:])
            #expect(result.isError != true)
        }

        #expect(slowKeychain.callCounts.mainThread == 0, "MCP list_models read Keychain on main thread")
        #expect(slowKeychain.callCounts.background > 0, "expected background Keychain reads for list_models")
    }

    @Test("TTSEngineFactory async voice list helpers never read Keychain on the main thread")
    func ttsEngineFactoryVoiceHelpersNeverReadKeychainOnMainThread() async throws {
        let slowKeychain = SlowFakeKeychain(
            delayMilliseconds: 20,
            seeded: [
                KeychainAccounts.elevenLabs: "",
                KeychainAccounts.google: "",
            ]
        )
        await Keychain.$backend.withValue(slowKeychain) {
            _ = try? await TTSEngineFactory.elevenLabsVoices()
            _ = try? await TTSEngineFactory.googleVoices(model: "gemini-3.8-flash-tts")
        }
        #expect(
            slowKeychain.callCounts.mainThread == 0,
            "TTSEngineFactory read Keychain on the main thread")
    }

    @Test("VoiceSettingsView on Kokoro never enumerates Kokoro voices or reads Keychain on the main thread")
    func voiceSettingsViewKokoroNeverBlocksMainThread() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let slowKeychain = SlowFakeKeychain(delayMilliseconds: 20)
        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            Thread.sleep(forTimeInterval: 0.05)
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(store: isolated.store)
        await isolated.store.whenLoaded()

        let suite = "slow-voice-kokoro-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.kokoro.id, forKey: SettingsKeys.ttsModel)
        defaults.set("af_heart", forKey: SettingsKeys.ttsVoice)

        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = { [] }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: slowKeychain,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontImperceptibly()
        defer {
            window.contentView = nil
            window.close()
        }

        let loaded = await waitForObserved(within: .seconds(5)) {
            TTSCatalog.kokoroVoiceEnumerationCountsForTesting.background > 0
        }
        #expect(loaded)
        #expect(TTSCatalog.kokoroVoiceEnumerationCountsForTesting.mainThread == 0)
        #expect(slowKeychain.callCounts.mainThread == 0)
    }

    @Test("MCP set_voice Kokoro answer never enumerates Kokoro voices on the main thread")
    func setVoiceKokoroAnswerNeverEnumeratesKokoroOnMainThread() async throws {
        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            Thread.sleep(forTimeInterval: 0.02)
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }

        let suite = "slow-set-voice-kokoro-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.supertonic3.id, forKey: SettingsKeys.ttsModel)
        defaults.set("F1", forKey: SettingsKeys.ttsVoice)

        let registry = MCPToolRegistry.live(
            appState: nil, requestApproval: { _ in .approved }, defaults: defaults)
        let res = try await registry.call(
            name: "set_voice",
            args: ["provider": "local", "model": "kokoro", "voice": "af_heart"])

        #expect(res.isError != true)
        #expect(TTSCatalog.kokoroVoiceEnumerationCountsForTesting.mainThread == 0)
        #expect(TTSCatalog.kokoroVoiceEnumerationCountsForTesting.background > 0)
    }

    @Test("MCP set_voice refuses a switch to Kokoro during approval without listing its voices on the main thread")
    func setVoiceModelSwitchDuringApprovalNeverEnumeratesOnMainThread() async throws {
        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }

        let suite = "set-voice-switch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.supertonic3.id, forKey: SettingsKeys.ttsModel)
        defaults.set("F1", forKey: SettingsKeys.ttsVoice)

        let registry = MCPToolRegistry.live(
            appState: nil,
            requestApproval: { _ in
                UserDefaults(suiteName: suite)?.set(LocalTTSBackend.kokoro.id, forKey: SettingsKeys.ttsModel)
                return .approved
            },
            defaults: defaults)
        let res = try await registry.call(name: "set_voice", args: ["voice": "M1"])

        #expect(res.isError == true)
        #expect(defaults.string(forKey: SettingsKeys.ttsVoice) == "F1")
        #expect(TTSCatalog.kokoroVoiceEnumerationCountsForTesting.mainThread == 0)
    }

    @Test("MCP list_models with Kokoro selected never enumerates Kokoro voices or checks local model files on main")
    func mcpListModelsWithKokoroNeverEnumeratesOnMainThread() async throws {
        let slowKeychain = SlowFakeKeychain(delayMilliseconds: 10)
        TTSCatalog.setKokoroVoiceEnumeratorForTesting {
            Thread.sleep(forTimeInterval: 0.02)
            return [STTModelOption(id: "af_heart", displayName: "Heart", note: "American female")]
        }
        defer { TTSCatalog.setKokoroVoiceEnumeratorForTesting(nil) }
        MCPToolCatalog.setLocalModelFileChecksForTesting(
            stt: { _ in
                Thread.sleep(forTimeInterval: 0.005)
                return false
            },
            tts: { _ in
                Thread.sleep(forTimeInterval: 0.005)
                return false
            })
        defer { MCPToolCatalog.setLocalModelFileChecksForTesting(stt: nil, tts: nil) }

        let suite = "slow-list-models-kokoro-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsSettings)
        defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set(LocalTTSBackend.kokoro.id, forKey: SettingsKeys.ttsModel)
        defaults.set("af_heart", forKey: SettingsKeys.ttsVoice)

        try await Keychain.$backend.withValue(slowKeychain) {
            let registry = MCPToolRegistry.live(
                appState: nil, requestApproval: { _ in .denied }, defaults: defaults)
            let res = try await registry.call(name: "list_models", args: [:])
            #expect(res.isError != true)
        }

        let fileChecks = MCPToolCatalog.localModelFileCheckCountsForTesting
        #expect(slowKeychain.callCounts.mainThread == 0)
        #expect(TTSCatalog.kokoroVoiceEnumerationCountsForTesting.mainThread == 0)
        #expect(fileChecks.sttMainThread == 0)
        #expect(fileChecks.sttBackground > 0)
        #expect(fileChecks.ttsMainThread == 0)
        #expect(fileChecks.ttsBackground > 0)
    }

    @Test("cloud speech preview never reads Keychain on the main thread in either speech route")
    func cloudSpeechPreviewNeverReadsKeychainOnMainThread() async throws {
        let slowKeychain = SlowFakeKeychain(
            delayMilliseconds: 20,
            seeded: [KeychainAccounts.openai: ""]
        )
        let selection = ResolvedTTSSelection(
            provider: .openai, model: "gpt-realtime-2.1-mini", voice: "marin")

        let engineCoordinator = SpeechCoordinator(audioOutput: TestAudioOutput())
        await Keychain.$backend.withValue(slowKeychain) {
            _ = try? await engineCoordinator.speak(
                selection: selection,
                instructions: "",
                text: "Preview",
                sourceLabel: VoiceSettingsView.previewSourceLabel,
                mode: .interrupt)
        }
        await engineCoordinator.stopAndWait()

        let rustCoordinator = SpeechCoordinator.rust(lifecycle: .production, audioOutput: TestAudioOutput())
        await Keychain.$backend.withValue(slowKeychain) {
            _ = try? await rustCoordinator.speak(
                selection: selection,
                instructions: "",
                text: "Preview",
                sourceLabel: VoiceSettingsView.previewSourceLabel,
                mode: .interrupt)
        }
        await rustCoordinator.stopAndWait()

        #expect(
            slowKeychain.callCounts.mainThread == 0,
            "cloud speech preview read Keychain on the main thread")
        #expect(slowKeychain.callCounts.background > 0)
    }

    @Test("mounted VoiceSettingsView cloud preview preloads Keychain off main and supplies it to Rust speech route")
    func mountedVoicePreviewPreloadsKeyOffMainForRustRoute() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let slowKeychain = SlowFakeKeychain(
            delayMilliseconds: 15,
            seeded: [KeychainAccounts.openai: "fixture-openai-preview-value"]
        )
        let receivedKeys = Mutex<[String]>([])
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let speech = SpeechCoordinator(
            makeAdapter: { _, _ in .engine(engine) },
            makeAdapterWithKey: { _, _, apiKey in
                receivedKeys.withLock { $0.append(apiKey) }
                return .engine(engine)
            },
            audioOutput: TestAudioOutput())

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let appState = AppState(store: isolated.store, speech: speech)
        await isolated.store.whenLoaded()

        let suite = "slow-voice-preview-cloud-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
        defaults.set("gpt-realtime-2.1-mini", forKey: SettingsKeys.ttsModel)
        defaults.set("marin", forKey: SettingsKeys.ttsVoice)

        let visibility = PageVisibility(isShown: true)
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = { [] }

        let view = VoiceSettingsView(
            appState: appState,
            defaults: defaults,
            keychainBackend: slowKeychain,
            hooks: hooks
        )
        .environment(\.pageVisibility, visibility)
        .themed(.folio, colorScheme: .light)
        .defaultAppStorage(defaults)

        try await ControlProbePolicy.$isEnabledOverride.withValue(true) {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 720, height: 640),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: view)
            window.contentView = hosting
            window.orderFrontImperceptibly()
            defer {
                window.contentView = nil
                window.close()
            }

            Self.pumpRunLoop(milliseconds: 150)
            let probe = try #require(
                AccessibilityTestSupport.find(in: hosting, label: "Play voice sample", role: .button))
            #expect(AccessibilityTestSupport.press(probe, in: window) == true)

            #expect(
                await waitForObserved(within: .seconds(5)) {
                    speech.isSpeaking && speech.sourceLabel == VoiceSettingsView.previewSourceLabel
                })
            #expect(receivedKeys.withLock { $0 } == ["fixture-openai-preview-value"])
            #expect(slowKeychain.callCounts.mainThread == 0)
            #expect(slowKeychain.callCounts.background > 0)
            await speech.stopAndWait()
        }
    }

    private static func pumpRunLoop(milliseconds: Int) {
        RunLoop.main.run(until: Date().addingTimeInterval(Double(milliseconds) / 1000))
    }

    private static func findHostedPagesContainer(in root: NSView) -> HostedPagesContainerView? {
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let container = view as? HostedPagesContainerView { return container }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
}

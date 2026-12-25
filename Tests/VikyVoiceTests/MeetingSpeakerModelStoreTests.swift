import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import VikyEngineAppleSupport
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MeetingSpeakerModelStoreTests {
    private func defaults() throws -> (String, UserDefaults) {
        let name = "speaker-picker-\(UUID().uuidString)"
        return (name, try #require(UserDefaults(suiteName: name)))
    }

    @Test func providerPickersCallTheLocalOptionLocal() {
        #expect(STTProviderKind.local.label == "Local")
        #expect(TransformProviderKind.local.label == "Local")
        #expect(TTSProviderKind.local.label == "Local")
    }

    @Test func individualActionsRetainHiddenModelsAndProtectOnlyTheirTarget() async throws {
        let (suite, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: SettingsKeys.meetingSpeakerMemory)
        let fixture = SpeakerProvisioningFixture()
        let store = fixture.store(defaults: defaults)
        var ready = 0
        store.onInstalled = { ready += 1 }
        await store.refresh()
        #expect(store.requiredModels == [.diarizer])
        #expect(store.requiredBytes(.diarizer) == 1_024)
        #expect(store.requiredBytes(.embedder) == 2_048)
        await store.download(.embedder)
        #expect(fixture.installs == ["embedder"])
        #expect(store.isInstalled(.embedder))
        #expect(store.isInstalled == false)
        #expect(ready == 0)
        defaults.set(true, forKey: SettingsKeys.meetingSpeakerMemory)
        #expect(store.requiredModels == [.diarizer, .embedder])
        #expect(fixture.installs == ["embedder"])
        await store.download(.diarizer)
        #expect(fixture.installs == ["embedder", "diarizer"])
        #expect(store.isInstalled)
        #expect(ready == 1)
        defaults.set(false, forKey: SettingsKeys.meetingSpeakerMemory)
        #expect(store.requiredModels == [.diarizer])
        #expect(store.isInstalled(.embedder))
        #expect(fixture.removals.isEmpty)
        store.blockDeletion { $0 == .diarizer ? "Current meeting uses labels" : nil }
        #expect(store.deletionBlockedReason(for: .diarizer) == "Current meeting uses labels")
        #expect(store.deletionBlockedReason(for: .embedder) == nil)
        await store.remove(.diarizer)
        #expect(store.isInstalled(.diarizer))
        #expect(fixture.removals.isEmpty)
        await store.remove(.embedder)
        #expect(fixture.removals == ["embedder"])
        #expect(store.isInstalled(.embedder) == false)
        #expect(store.isInstalled)
    }

    @Test(arguments: [false, true])
    func combinedConsumersStillDownloadTheirRequiredModels(memory: Bool) async throws {
        let (suite, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(memory, forKey: SettingsKeys.meetingSpeakerMemory)
        let fixture = SpeakerProvisioningFixture()
        let store = fixture.store(defaults: defaults)
        await store.refresh()
        #expect(fixture.installs.isEmpty)
        await store.download()
        #expect(fixture.installs == (memory ? ["diarizer", "embedder"] : ["diarizer"]))
        #expect(store.isInstalled)
        #expect(store.labelsNeedDownload(labelsEnabled: true) == false)
        #expect(store.isInstalled(.embedder) == memory)
    }

    @Test func eachRowOwnsItsProgressAndFailure() async throws {
        let (suite, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.meetingSpeakerMemory)
        let fixture = SpeakerProvisioningFixture(hold: "diarizer", fail: "embedder")
        let store = fixture.store(defaults: defaults)
        await store.refresh()
        let download = Task { await store.download(.diarizer) }
        defer { fixture.complete("diarizer") }
        #expect(await waitForObserved(within: .seconds(3)) { store.progress(.diarizer) == 0.25 })
        #expect(store.progress(.embedder) == nil)
        #expect(store.isDownloading)
        await store.download(.embedder)
        #expect(store.error(.embedder) == "Fixture embedder failed")
        #expect(store.error(.diarizer) == nil)
        #expect(store.progress(.diarizer) == 0.25)
        fixture.complete("diarizer")
        await download.value
        #expect(store.isInstalled(.diarizer))
        #expect(store.isInstalled(.embedder) == false)
        #expect(store.isDownloading == false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIKY_PICKER_FIX_UI"] == "1"))
    func realPaneToggleDoesNotDownloadAndKeepsTheHiddenMemoryInstallation() async throws {
        TestDataRoot.activate()
        let (suite, defaults) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(true, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(TransformProviderKind.local.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        defaults.set(LocalTextModelCatalog.qwen3Instruct.id, forKey: SettingsKeys.meetingCleanupModel)
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set(false, forKey: SettingsKeys.meetingSpeakerMemory)
        let provisioning = SpeakerProvisioningFixture(installed: ["diarizer"])
        let models = provisioning.store(defaults: defaults)
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let textModels = LocalTextModelStore(
            root: fixture.directory.appending(path: "text"), transfer: { _, _, _ in throw CancellationError() })
        await textModels.whenScanned()
        let pane = MeetingsSettingsView(
            appState: AppState(store: fixture.store), keychainBackend: InMemoryKeychain(), speakerModels: models)
        let host = NSHostingView(
            rootView:
                pane
                .defaultAppStorage(defaults)
                .environment(\.localTextModelStore, textModels)
                .themed(.prism, colorScheme: .dark)
                .padding(18)
                .frame(width: 680, height: 1300, alignment: .top)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
        )
        host.sizingOptions = []
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 1300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        func pump() async {
            for _ in 0..<25 {
                spin()
                await Task.yield()
            }
        }
        func capture(_ name: String) async throws {
            await pump()
            host.layoutSubtreeIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"] {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: directory).appending(path: "picker-\(name).png")
                )
            }
        }
        try await capture("memory-off-labels-installed")
        #expect(models.isInstalled(.diarizer))
        #expect(models.isInstalled(.embedder) == false)
        #expect(provisioning.installs.isEmpty)
        let memoryToggle = try #require(
            AccessibilityTestSupport.find(in: host, label: "Speaker memory", role: .checkBox)
        )
        #expect(AccessibilityTestSupport.press(memoryToggle, in: window))
        try await capture("memory-on-required")
        #expect(defaults.bool(forKey: SettingsKeys.meetingSpeakerMemory))
        #expect(provisioning.installs.isEmpty)
        await models.download(.embedder)
        #expect(provisioning.installs == ["embedder"])
        let memoryToggleAfter = try #require(
            AccessibilityTestSupport.find(in: host, label: "Speaker memory", role: .checkBox)
        )
        #expect(AccessibilityTestSupport.press(memoryToggleAfter, in: window))
        try await capture("memory-off-retained")
        #expect(defaults.bool(forKey: SettingsKeys.meetingSpeakerMemory) == false)
        #expect(models.isInstalled(.embedder))
        #expect(provisioning.removals.isEmpty)
    }
}

final class SpeakerProvisioningFixture: Sendable {
    private struct State {
        var installed: Set<String>
        var installs: [String] = []
        var removals: [String] = []
        var held: [String: AsyncThrowingStream<ModelInstallProgress, Error>.Continuation] = [:]
    }
    private let state: Mutex<State>
    private let hold: String?
    private let fail: String?
    init(installed: Set<String> = [], hold: String? = nil, fail: String? = nil) {
        state = Mutex(State(installed: installed))
        self.hold = hold
        self.fail = fail
    }
    var installs: [String] { state.withLock { $0.installs } }
    var removals: [String] { state.withLock { $0.removals } }
    func complete(_ model: String) {
        let continuation = state.withLock { value in
            value.installed.insert(model)
            return value.held.removeValue(forKey: model)
        }
        continuation?.finish()
    }
    @MainActor func store(defaults: UserDefaults) -> MeetingSpeakerModelStore {
        MeetingSpeakerModelStore(
            lifecycle: .engine, defaults: defaults,
            route: { model in
                ModelProvisioners.Route(
                    provisioner: Provisioner(fixture: self), root: FileManager.default.temporaryDirectory,
                    modelID: model.rawValue)
            })
    }
    private struct Provisioner: ModelProvisioner {
        let fixture: SpeakerProvisioningFixture
        let family = ModuleID(rawValue: "speaker-settings-fixture")
        func requiredBytes(model: String) async throws(EngineFailure) -> Int64 { model == "diarizer" ? 1_024 : 2_048 }
        func isInstalled(model: String) async -> Bool { fixture.state.withLock { $0.installed.contains(model) } }
        func install(model: String) -> AsyncThrowingStream<ModelInstallProgress, Error> {
            AsyncThrowingStream { continuation in
                fixture.state.withLock { $0.installs.append(model) }
                if fixture.fail == model {
                    continuation.finish(
                        throwing: EngineFailure(
                            module: .stt, kind: .recoverable, code: "fixture-failed", message: "Fixture embedder failed"
                        ))
                } else if fixture.hold == model {
                    fixture.state.withLock { $0.held[model] = continuation }
                    continuation.yield(ModelInstallProgress(receivedBytes: 0, fraction: 0.25))
                } else {
                    _ = fixture.state.withLock { $0.installed.insert(model) }
                    continuation.finish()
                }
            }
        }
        func remove(model: String) async throws(EngineFailure) {
            fixture.state.withLock {
                $0.removals.append(model)
                $0.installed.remove(model)
            }
        }
    }
}

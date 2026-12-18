import Foundation
import Testing

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_LOCAL_TEXT_COLD_CHECK"] == "1"),
    .serialized, .timeLimit(.minutes(1)))
struct LocalTextRuntimeInitializationTests {
    @Test func onlyAdmittedNativeWorkInitializesTheBackendOnceOffMain() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "runtime-init-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LocalTextRuntime()
        let second = LocalTextRuntime()
        #expect(LocalTextRuntime.backendInitializationCount == 0)
        await first.unloadAll()
        await second.unloadAll()
        #expect(LocalTextRuntime.backendInitializationCount == 0)
        let file = root.appending(path: "invalid.gguf")
        try Data("not a model".utf8).write(to: file)
        let model = LocalTextModelCatalog.qwen3Instruct
        let cancelled = LocalTextInterrupt(timeout: .seconds(30))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            try await first.generate(
                model: model, fileURL: file, systemPrompt: "s", userMessage: "u",
                maximumOutputTokens: 8, interrupt: cancelled)
        }
        #expect(LocalTextRuntime.backendInitializationCount == 0)
        for runtime in [first, second] {
            await #expect(throws: LocalTextError.loadFailed(model.displayName)) {
                try await runtime.generate(
                    model: model, fileURL: file, systemPrompt: "s", userMessage: "u",
                    maximumOutputTokens: 8, interrupt: LocalTextInterrupt(timeout: .seconds(30)))
            }
        }
        #expect(LocalTextRuntime.backendInitializationCount == 1)
        #expect(LocalTextRuntime.backendInitializedOnMainThread == false)
        #expect(first.residentModelID == nil)
        #expect(second.residentModelID == nil)
        print(
            "INITIALIZATION count=\(LocalTextRuntime.backendInitializationCount) main=\(LocalTextRuntime.backendInitializedOnMainThread)"
        )
    }
}

import Foundation
import Observation

struct VoiceSample {
    let url: URL
    let duration: TimeInterval
    let label: String
    let isTemporary: Bool

    static func chosen(_ url: URL, duration: TimeInterval = 0) -> VoiceSample {
        VoiceSample(url: url, duration: duration, label: url.lastPathComponent, isTemporary: false)
    }

    static func recorded(_ url: URL, duration: TimeInterval = 0) -> VoiceSample {
        VoiceSample(url: url, duration: duration, label: "Recorded sample", isTemporary: true)
    }
}

@MainActor
@Observable
final class VoiceSampleRecorder {
    private(set) var sample: VoiceSample?
    private(set) var isRecording = false
    private(set) var elapsed: Duration = .zero
    var errorMessage: String?
    private var captureID: UUID?
    private var isDismissed = false
    private var clock: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?
    private let appState: AppState
    private let measureDuration: @Sendable (URL) async -> TimeInterval

    var isBusy: Bool { captureID != nil }

    init(
        appState: AppState,
        measureDuration: @escaping @Sendable (URL) async -> TimeInterval = {
            await LibraryAudioLoader.audioDuration(of: $0)
        }
    ) {
        self.appState = appState
        self.measureDuration = measureDuration
    }

    func choose(_ url: URL) {
        guard !isBusy, !isDismissed else { return }
        errorMessage = nil
        durationTask?.cancel()
        replaceSample(with: .chosen(url))
        let measure = measureDuration
        durationTask = Task { [weak self] in
            let measured = await measure(url)
            guard !Task.isCancelled, let self, !self.isDismissed,
                self.sample?.url == url, self.sample?.isTemporary == false
            else {
                return
            }
            self.sample = .chosen(url, duration: measured)
        }
    }

    func start() {
        guard !isBusy else { return }
        let id = UUID()
        captureID = id
        errorMessage = nil
        Task { await open(id) }
    }

    func stop() async {
        guard isRecording, let id = captureID else { return }
        stopClock()
        let url = await appState.finishVoiceSample(id)
        guard !isDismissed, captureID == id else {
            if let url { appState.voiceSampleFiles.discard(url) }
            return
        }
        guard let url else {
            captureID = nil
            errorMessage =
                appState.voiceSampleError
                ?? "That sample was too short — PocketTTS needs at least a second of speech."
            return
        }
        let measured = await measureDuration(url)
        guard !isDismissed, captureID == id else {
            appState.voiceSampleFiles.discard(url)
            return
        }
        captureID = nil
        replaceSample(with: .recorded(url, duration: measured))
    }

    func dismiss(whileCloning isCloning: Bool = false) {
        isDismissed = true
        stopClock()
        durationTask?.cancel()
        durationTask = nil
        if let id = captureID {
            captureID = nil
            appState.cancelVoiceSample(id)
        }
        if !isCloning { replaceSample(with: nil) }
    }

    func cloningEnded(succeeded: Bool) {
        if succeeded || isDismissed { replaceSample(with: nil) }
    }

    private func open(_ id: UUID) async {
        guard captureID == id else { return }
        let started = await appState.startVoiceSample(id)
        guard captureID == id else { return }
        guard started else {
            captureID = nil
            errorMessage =
                appState.voiceSampleError
                ?? appState.microphoneState.errorMessage
                ?? "Couldn't start recording — check microphone access in Settings → Recording."
            return
        }
        replaceSample(with: nil)
        isRecording = true
        elapsed = .zero
        clock = Task {
            while elapsed < ClonedVoiceStore.maxSampleDuration {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                elapsed += .seconds(1)
            }
            await stop()
        }
    }

    private func stopClock() {
        isRecording = false
        clock?.cancel()
        clock = nil
    }

    private func replaceSample(with next: VoiceSample?) {
        if let sample, sample.isTemporary { appState.voiceSampleFiles.discard(sample.url) }
        sample = next
    }
}

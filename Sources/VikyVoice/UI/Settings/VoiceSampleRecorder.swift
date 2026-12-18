import AVFoundation
import Observation

struct VoiceSample {
    let url: URL
    let duration: TimeInterval
    let label: String
    let isTemporary: Bool

    static func chosen(_ url: URL) -> VoiceSample {
        VoiceSample(url: url, duration: duration(of: url), label: url.lastPathComponent, isTemporary: false)
    }

    static func recorded(_ url: URL) -> VoiceSample {
        VoiceSample(url: url, duration: duration(of: url), label: "Recorded sample", isTemporary: true)
    }

    private static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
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
    private let appState: AppState

    var isBusy: Bool { captureID != nil }

    init(appState: AppState) {
        self.appState = appState
    }

    func choose(_ url: URL) {
        guard !isBusy else { return }
        errorMessage = nil
        replaceSample(with: .chosen(url))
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
        guard captureID == id else {
            if let url { appState.voiceSampleFiles.discard(url) }
            return
        }
        captureID = nil
        guard let url else {
            errorMessage =
                appState.voiceSampleError
                ?? "That sample was too short — PocketTTS needs at least a second of speech."
            return
        }
        replaceSample(with: .recorded(url))
    }

    func dismiss(whileCloning isCloning: Bool = false) {
        isDismissed = true
        stopClock()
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

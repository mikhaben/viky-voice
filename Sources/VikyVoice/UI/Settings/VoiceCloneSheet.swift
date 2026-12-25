import AVFoundation
import AppKit
import SwiftUI

enum VoiceCloneValidation {
    static func canSave(sampleDuration: TimeInterval?, isCloning: Bool, isBusy: Bool) -> Bool {
        guard let sampleDuration, sampleDuration >= ClonedVoiceStore.minSampleSeconds else { return false }
        return !isCloning && !isBusy
    }

    static func durationStatus(for duration: TimeInterval) -> (kind: InlineStatusKind, message: String)? {
        if duration < ClonedVoiceStore.minSampleSeconds {
            return (.warning, "Too short — needs at least a second of speech.")
        }
        if duration > 10 {
            return (.info, "Only the first 10 seconds will be used.")
        }
        return nil
    }
}

struct VoiceCloneSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    let store: ClonedVoiceStore
    let onCreated: (String) -> Void

    @State private var name = ""
    @State private var recorder: VoiceSampleRecorder
    @State private var player = SamplePlayer()
    @State private var dismissedStoreError: String?
    @State private var isFinishingCapture = false

    init(appState: AppState, store: ClonedVoiceStore, onCreated: @escaping (String) -> Void) {
        self.store = store
        self.onCreated = onCreated
        _recorder = State(initialValue: VoiceSampleRecorder(appState: appState))
    }

    private var canSave: Bool {
        VoiceCloneValidation.canSave(
            sampleDuration: recorder.sample?.duration,
            isCloning: store.isCloning,
            isBusy: recorder.isBusy
        )
    }

    private var visibleStoreError: String? {
        guard let error = store.cloneError, error != dismissedStoreError else { return nil }
        return error
    }

    private var captureStatusMessage: String? {
        guard recorder.isBusy && !recorder.isRecording else { return nil }
        return isFinishingCapture ? "Finishing recording…" : "Opening microphone…"
    }

    var body: some View {
        ModalSheet(title: "New Voice", width: 480) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsCard("Voice") {
                        SettingRow("Name", subtitle: "Shown in the voice picker") {
                            EntryField(placeholder: "e.g. My Voice", text: $name, width: 210)
                        }
                    }
                    SettingsCard("Reference Audio") {
                        sourceRow
                        if let status = captureStatusMessage {
                            InlineStatus(.working, status)
                                .padding(.top, 2)
                                .padding(.bottom, theme.metrics.rowVerticalPadding)
                        }
                        if let sample = recorder.sample {
                            RowDivider()
                            sampleRow(sample)
                        }
                    }
                    if store.isCloning {
                        InlineStatus(.working, "Cloning voice…")
                    }
                    if let message = recorder.errorMessage ?? visibleStoreError {
                        InlineStatus(.error, message)
                    }
                    HelperText(
                        "1–10 seconds of clear speech works best — longer samples are trimmed, and the encoder only keeps the part that isn't silence. Get consent before cloning someone's voice, and tell listeners when audio is synthetic."
                    )
                    .padding(.horizontal, 4)
                }
            }
            .frame(maxHeight: 380)
        } footer: {
            ActionButton("Cancel", action: cancel)
            ActionButton("Save", role: .primary, action: save)
                .disabled(!canSave)
        }
        .onAppear {
            dismissedStoreError = store.cloneError
        }
        .onDisappear(perform: discardCapture)
    }

    @ViewBuilder
    private var sourceRow: some View {
        let busyTransition = captureStatusMessage != nil
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sourceTitle)
                    .textRole(.row)
                    .foregroundStyle(recorder.isRecording ? .ink(.accent) : .ink(.title))
                Text(sourceSubtitle)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if store.isCloning {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
                    .accessibilityLabel("Cloning voice")
            } else if recorder.isRecording {
                ActionButton("Stop", role: .destructive) {
                    isFinishingCapture = true
                    Task {
                        await recorder.stop()
                        isFinishingCapture = false
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ActionButton("Choose File…", action: chooseFile)
                    ActionButton(recorder.sample == nil ? "Record" : "Re-record", action: startRecording)
                }
                .disabled(recorder.isBusy)
            }
        }
        .padding(.top, theme.metrics.rowVerticalPadding)
        .padding(.bottom, busyTransition ? 5 : theme.metrics.rowVerticalPadding)
    }

    private var sourceTitle: String {
        if recorder.isRecording { return "Recording…" }
        if recorder.isBusy { return isFinishingCapture ? "Finishing recording…" : "Opening microphone…" }
        return "Capture a sample"
    }

    private var sourceSubtitle: String {
        if recorder.isRecording {
            return "\(mmss(Double(recorder.elapsed.components.seconds))) — stops itself at 0:10"
        }
        return "Record with your usual microphone, or pick a file you already have"
    }

    @ViewBuilder
    private func sampleRow(_ sample: VoiceSample) -> some View {
        let status = VoiceCloneValidation.durationStatus(for: sample.duration)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconButton(
                    systemName: player.isPlaying ? "stop.fill" : "play.fill",
                    accessibilityLabel: player.isPlaying ? "Stop sample" : "Play sample",
                    hoverTint: .accent
                ) {
                    player.toggle(url: sample.url)
                }
                .help(player.isPlaying ? "Stop" : "Play the sample")

                VStack(alignment: .leading, spacing: 4) {
                    Text(sample.label)
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if player.isPlaying {
                        SamplePlaybackBar(progress: player.progress)
                    } else if status == nil {
                        Text("Ready to clone")
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                    }
                }
                Spacer(minLength: 8)
                Text(mmss(sample.duration))
                    .textRole(.mono)
                    .foregroundStyle(.ink(.faint))
            }
            .padding(.top, theme.metrics.rowVerticalPadding)
            .padding(.bottom, status == nil ? theme.metrics.rowVerticalPadding : 5)

            if let status {
                InlineStatus(status.kind, status.message)
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
        }
    }

    private func chooseFile() {
        recorder.errorMessage = nil
        dismissedStoreError = store.cloneError
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a recording with 1–10 seconds of clear speech."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        player.stop()
        recorder.choose(url)
    }

    private func startRecording() {
        dismissedStoreError = store.cloneError
        isFinishingCapture = false
        player.stop()
        recorder.start()
    }

    private func save() {
        guard let sample = recorder.sample, canSave else { return }
        recorder.errorMessage = nil
        dismissedStoreError = nil
        player.stop()
        Task {
            let before = Set(store.voices.map(\.id))
            await store.addVoice(named: name, from: sample.url)
            let created = store.cloneError == nil ? store.voices.first { !before.contains($0.id) } : nil
            recorder.cloningEnded(succeeded: created != nil)
            guard let created else { return }
            onCreated(created.voiceID)
            dismiss()
        }
    }

    private func cancel() {
        discardCapture()
        dismiss()
    }

    private func discardCapture() {
        player.stop()
        recorder.dismiss(whileCloning: store.isCloning)
    }
}

private struct SamplePlaybackBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.fill(.well))
                Capsule().fill(.fill(.accentFill))
                    .frame(width: max(4, geo.size.width * min(1, max(0, progress))))
            }
        }
        .frame(height: 5)
    }
}

@MainActor
@Observable
private final class SamplePlayer {
    private(set) var isPlaying = false
    private(set) var progress: Double = 0

    private var player: AVAudioPlayer?
    private var progressTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    func toggle(url: URL) {
        if isPlaying {
            stop()
        } else {
            play(url: url)
        }
    }

    private func play(url: URL) {
        stop()
        loadGeneration &+= 1
        let activeGeneration = loadGeneration
        isPlaying = true
        progress = 0
        loadTask = Task { @MainActor [weak self] in
            let prepared = await LibraryAudioLoader.loadSinglePlayer(url: url)
            guard !Task.isCancelled, let self, self.loadGeneration == activeGeneration else { return }
            self.loadTask = nil
            guard let player = prepared.player else {
                self.stop()
                return
            }
            self.player = player
            player.play()
            self.progressTask = Task { [weak self] in
                while let self, !Task.isCancelled, self.isPlaying {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard let player = self.player else { return }
                    guard player.isPlaying else { return self.stop() }
                    self.progress = player.duration > 0 ? min(1, player.currentTime / player.duration) : 0
                }
            }
        }
    }

    func stop() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        isPlaying = false
        progress = 0
    }
}

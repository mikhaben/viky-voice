import AVFoundation
import AppKit
import SwiftUI

/// The "New Voice" editor sheet — the same shell the Transformations and Snippets editors use
/// (`EditorHeader` / `EditorFooter` over `sheetChrome`), so cloning a voice reads like every other
/// create flow in the app rather than an inline row wedged into a settings list.
///
/// The important behavioural difference from the row it replaces: the reference audio is captured
/// *and auditioned* first, and the clone only runs when the user commits. Encoding took whatever
/// arrived — a cough, a clipped first syllable, the wrong take — with no way to hear it beforehand
/// and no way back except deleting the finished voice.
struct VoiceCloneSheet: View {
    let store: ClonedVoiceStore
    /// Handed the finished voice's id so the caller can select what was just made.
    let onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var recorder: VoiceSampleRecorder
    @State private var player = SamplePlayer()

    init(appState: AppState, store: ClonedVoiceStore, onCreated: @escaping (String) -> Void) {
        self.store = store
        self.onCreated = onCreated
        _recorder = State(initialValue: VoiceSampleRecorder(appState: appState))
    }

    private var canSave: Bool {
        recorder.sample != nil && !store.isCloning && !recorder.isBusy
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(title: "New Voice")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SettingsGroup("Voice") {
                        SettingsRow("Name", subtitle: "Shown in the voice picker") {
                            GlassTextField(placeholder: "e.g. My Voice", text: $name)
                        }
                    }
                    SettingsGroup("Reference Audio") {
                        sourceRow
                        if let sample = recorder.sample {
                            GlassDivider()
                            sampleRow(sample)
                        }
                    }
                    if let message = recorder.errorMessage ?? store.cloneError {
                        AlertHint(text: message)
                    }
                    Footnote(
                        "1–10 seconds of clear speech works best — longer samples are trimmed, and the encoder only keeps the part that isn't silence. Get consent before cloning someone's voice, and tell listeners when audio is synthetic."
                    )
                }
                .padding(16)
            }
            EditorFooter(canSave: canSave, onCancel: cancel, onSave: save)
        }
        .frame(width: 460, height: 520)
        .sheetChrome()
        .onDisappear(perform: discardCapture)
    }

    // MARK: - Rows

    @ViewBuilder
    private var sourceRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(recorder.isRecording ? "Recording…" : "Capture a sample")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(recorder.isRecording ? Color.csVoice : Color.csTitle)
                Text(
                    recorder.isRecording
                        ? "\(mmss(Double(recorder.elapsed.components.seconds))) — stops itself at 0:10"
                        : "Record with your usual microphone, or pick a file you already have"
                )
                .font(.system(size: 10.5))
                .foregroundStyle(Color.csFaint)
            }
            Spacer(minLength: 8)
            if store.isCloning {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else if recorder.isRecording {
                GlassButton("Stop", action: { Task { await recorder.stop() } })
            } else {
                Group {
                    GlassButton("Choose File…", action: chooseFile)
                    GlassButton(recorder.sample == nil ? "Record" : "Re-record", action: startRecording)
                }
                .disabled(recorder.isBusy)
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }

    /// The captured take, with the Recordings pane's play affordance so it can be heard before it
    /// becomes a voice — the whole point of the sheet.
    private func sampleRow(_ sample: VoiceSample) -> some View {
        HStack(spacing: 12) {
            GhostIconButton(systemName: player.isPlaying ? "stop.fill" : "play.fill") {
                player.toggle(url: sample.url)
            }
            .help(player.isPlaying ? "Stop" : "Play the sample")

            VStack(alignment: .leading, spacing: 4) {
                Text(sample.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if player.isPlaying {
                    SamplePlaybackBar(progress: player.progress)
                } else {
                    Text(durationNote(sample.duration))
                        .font(.system(size: 10.5))
                        .foregroundStyle(sample.duration > 10 ? Color.csLabel : Color.csFaint)
                }
            }
            Spacer(minLength: 8)
            Text(mmss(sample.duration))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color.csFaint)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }

    /// Says what will actually be used, rather than just how long the file is — the cloner truncates
    /// past 10 s, and a sample under a second is refused outright.
    private func durationNote(_ duration: TimeInterval) -> String {
        if duration > 10 { return "Only the first 10 seconds will be used" }
        if duration < ClonedVoiceStore.minSampleSeconds { return "Too short — needs at least a second of speech" }
        return "Ready to clone"
    }

    // MARK: - Actions

    private func chooseFile() {
        recorder.errorMessage = nil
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
        player.stop()
        recorder.start()
    }

    private func save() {
        guard let sample = recorder.sample else { return }
        recorder.errorMessage = nil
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

/// The sample's playback position while auditioning — the Recordings pane's bar, rebuilt locally
/// because that pane's own `PlaybackController` is private to it and this needs only one file.
private struct SamplePlaybackBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.csWell)
                Capsule().fill(Color.csVoice)
                    .frame(width: max(3, geo.size.width * min(1, max(0, progress))))
            }
        }
        .frame(height: 4)
    }
}

/// One `AVAudioPlayer` for auditioning the reference take. Deliberately minimal — a single file,
/// play/stop, and a position poll — rather than reaching for the Recordings pane's controller,
/// which tracks a selected row across a list this sheet doesn't have.
@MainActor
@Observable
private final class SamplePlayer {
    private(set) var isPlaying = false
    private(set) var progress: Double = 0

    private var player: AVAudioPlayer?
    private var progressTask: Task<Void, Never>?

    func toggle(url: URL) {
        if isPlaying {
            stop()
        } else {
            play(url: url)
        }
    }

    private func play(url: URL) {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        self.player = player
        player.play()
        isPlaying = true
        progress = 0
        progressTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isPlaying {
                try? await Task.sleep(for: .milliseconds(50))
                guard let player = self.player else { return }
                guard player.isPlaying else { return self.stop() }
                self.progress = player.duration > 0 ? min(1, player.currentTime / player.duration) : 0
            }
        }
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        player?.stop()
        player = nil
        isPlaying = false
        progress = 0
    }
}

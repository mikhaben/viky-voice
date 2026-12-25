import SwiftUI
import VikyEngineCore

struct MeetingLiveSnapshot {
    let state: MeetingCoordinatorState
    let isReplaying: Bool
    let startsAfterStop: Bool
    let modelLabel: String
    let startedAt: Date
    let fixedElapsedSeconds: TimeInterval?
    let microphoneLabel: String
    let sourceStates: [MeetingAudioSource: MeetingSourceState]
    var captureMessage: String?
    var speechError: String?
    var labellingNotice: String?
    var showsSpeakerLabels = true
    var providerLabel: String?
    var recordingID: UUID?
    var isRecordingPaused = false
    var isMicrophoneMuted = false
    var isMicrophoneCutOffByLid = false
    var canControlRecording = false
    var canStop = false
    var canCancelProcessing = false
    var possibleSpeakerPickup = false
    var savedReplayError: String?
    var hasSavedText = false

    var isProcessing: Bool { MeetingUIProjection.isProcessing(state) }

    var status: String {
        if isProcessing { return "Processing" }
        if state == .preparing { return "Connecting" }
        if isRecordingPaused { return "Paused" }
        if hasLostCapture(.system) && (isMicrophoneMuted || hasLostCapture(.microphone)) {
            return "No audio"
        }
        return isMicrophoneMuted ? "Recording Mac audio" : "Recording"
    }

    var modelDetail: String {
        guard let providerLabel else { return modelLabel }
        return startsAfterStop ? "\(providerLabel) · \(modelLabel)" : "\(modelLabel) · \(providerLabel)"
    }

    var processingDetail: String {
        if isReplaying { return "Transcribing retained audio" }
        if state == .stopping { return "Saving audio" }
        return startsAfterStop ? "Transcribing saved audio" : "Finalizing transcript"
    }

    var transcriptTitle: String? {
        if isReplaying && hasSavedText { return "Saved transcript" }
        if isProcessing { return "Transcript" }
        return startsAfterStop ? nil : "Live transcript"
    }

    var placeholder: String {
        if isProcessing { return "Waiting for transcript…" }
        if isRecordingPaused { return "Paused" }
        return state == .preparing ? "Connecting…" : "Listening…"
    }

    var showsSpeakerPickup: Bool {
        possibleSpeakerPickup && state == .recording && !isRecordingPaused && !isMicrophoneMuted
            && !hasLostCapture(.microphone)
    }

    func hasLostCapture(_ source: MeetingAudioSource) -> Bool {
        sourceStates[source]?.lostCapture == true
    }

    var microphoneFailureCode: String? {
        if case .failed(let failure) = sourceStates[.microphone] { return failure.code }
        return nil
    }

    var hasSpeechFailure: Bool {
        sourceStates.values.contains { state in
            if case .failed(let failure) = state { return failure.module == .stt }
            return false
        }
    }

    var activeSpeechError: String? {
        guard !isProcessing, hasSpeechFailure else { return nil }
        return speechError ?? MeetingStatusText.speechFailed.rawValue
    }

    var disconnection: String? {
        guard !isProcessing else { return nil }
        switch (hasLostCapture(.microphone), hasLostCapture(.system)) {
        case (true, true): return "The microphone and Mac audio are disconnected. Nothing is being recorded."
        case (true, false):
            if isRecordingPaused { return "The microphone disconnected." }
            return "The microphone disconnected. Mac audio is still recording."
        case (false, true):
            if isMicrophoneMuted { return "Mac audio disconnected. Unmute the microphone to capture sound." }
            return "Mac audio is disconnected. Check System Audio Recording."
        case (false, false): return nil
        }
    }
}

struct MeetingLiveStudio: View {
    let snapshot: MeetingLiveSnapshot
    let transcript: MeetingLiveTranscript
    let levels: [MeetingAudioSource: MeetingLevelTrace]
    let speakerStore: MeetingSpeakerStore?
    let speakerModels: MeetingSpeakerModelStore?
    let elapsed: (Date) -> TimeInterval
    let onPause: () -> Void
    let onMute: () -> Void
    let onStop: () -> Void
    let onDiscard: (UUID) -> Void
    var onCancelProcessing: (() -> Void)? = nil
    @State private var pendingDiscard: UUID?
    @AppStorage(SettingsKeys.meetingWarnSpeakerPickup) private var warnSpeakerPickup = true

    var body: some View {
        MeetingStudioFrame { width in
            VStack(spacing: 0) {
                notices(inset: width.inset)
                if let title = snapshot.transcriptTitle {
                    switch width {
                    case .roomy:
                        MeetingStudioSplit {
                            aside
                        } main: {
                            liveTranscript(title, width: width)
                        }
                    case .compact:
                        band(inset: width.inset)
                        RowDivider()
                        liveTranscript(title, width: width)
                    }
                } else {
                    wideRecorder(width: width)
                }
            }
        }
        .alert(
            "Discard recording?",
            isPresented: Binding(
                get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }),
            presenting: pendingDiscard
        ) { id in
            Button("Discard recording", role: .destructive) { onDiscard(id) }
            Button("Keep recording", role: .cancel) { pendingDiscard = nil }
        } message: { _ in
            Text("The current meeting and both captured tracks will be deleted.")
        }
    }

    @ViewBuilder private func notices(inset: CGFloat) -> some View {
        if snapshot.isReplaying, let detail = snapshot.savedReplayError {
            MeetingNoticeRow(
                text: "Previous transcription attempt failed",
                tone: .problem,
                details: [detail],
                inset: inset
            ) { EmptyView() }
        }
        if let disconnection = snapshot.disconnection {
            MeetingNoticeRow(text: disconnection, inset: inset) {
                if snapshot.hasLostCapture(.system) || snapshot.microphoneFailureCode == "mic-denied" {
                    ActionButton("Open General") { WindowManager.shared.show(pane: .general) }.fixedSize()
                } else if snapshot.hasLostCapture(.microphone) {
                    ActionButton("Open Recording") { WindowManager.shared.show(pane: .recording) }.fixedSize()
                }
            }
        }
        if snapshot.isMicrophoneCutOffByLid, !snapshot.isProcessing {
            MeetingNoticeRow(
                text: "The lid is closed, so the MacBook’s microphone is off. Mac audio is still recording.",
                tone: .warning,
                inset: inset
            ) { EmptyView() }
        }
        if let speechError = snapshot.activeSpeechError {
            MeetingNoticeRow(text: speechError, details: [speechError], inset: inset) {
                if speechError.localizedCaseInsensitiveContains("API key") {
                    ActionButton("Open API Keys") { WindowManager.shared.show(pane: .apiKeys) }.fixedSize()
                } else if speechError.localizedCaseInsensitiveContains("Settings → Meetings") {
                    ActionButton("Open Meetings") { WindowManager.shared.show(pane: .meetingSettings) }.fixedSize()
                }
            }
        }
        if let message = snapshot.captureMessage {
            MeetingNoticeRow(text: message, details: [message], inset: inset) { EmptyView() }
        }
        if let notice = snapshot.labellingNotice {
            MeetingNoticeRow(text: notice, tone: .information, inset: inset) { EmptyView() }
        }
        if let speakerModels,
            speakerModels.labelsNeedDownload(labelsEnabled: snapshot.showsSpeakerLabels)
        {
            MeetingSpeakerModelsNotice(models: speakerModels, inset: inset)
        }
    }

    private func liveTranscript(_ title: String, width: MeetingStudioWidth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .textRole(.sectionTitle)
                    .foregroundStyle(.ink(.heading))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if snapshot.state == .recording && snapshot.isRecordingPaused {
                    Text("Paused")
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
                }
            }
            .padding(.horizontal, width.inset)
            .frame(height: 52)
            RowDivider()
            MeetingLiveTranscriptView(
                transcript: transcript, speakerStore: speakerStore, showsSpeakerLabels: snapshot.showsSpeakerLabels,
                placeholder: snapshot.placeholder, width: width)
        }
    }

    private var aside: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    MeetingLiveClock(snapshot: snapshot, size: 44, elapsed: elapsed)
                    tracks(wide: false)
                }
                .padding(21)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !snapshot.isProcessing {
                controls.padding(21)
            } else if snapshot.canCancelProcessing, let onCancelProcessing {
                cancelProcessingButton(action: onCancelProcessing).padding(21)
            }
        }
    }

    private func band(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                MeetingLiveClock(snapshot: snapshot, size: 32, elapsed: elapsed)
                Spacer(minLength: 8)
                if !snapshot.isProcessing {
                    controls.frame(maxWidth: 244)
                } else if snapshot.canCancelProcessing, let onCancelProcessing {
                    cancelProcessingButton(action: onCancelProcessing)
                }
            }
            HStack(alignment: .top, spacing: 18) {
                sourceMonitor(.microphone, wide: false, meterHeight: 34)
                sourceMonitor(.system, wide: false, meterHeight: 34)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 15)
        .background(.fill(.well))
    }

    private func wideRecorder(width: MeetingStudioWidth) -> some View {
        let inset = width == .roomy ? 30.0 : width.inset
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: width == .roomy ? 64 : 32) {
                    MeetingLiveClock(snapshot: snapshot, size: 47, elapsed: elapsed, isWide: true)
                    tracks(wide: true)
                }
                .padding(.horizontal, inset)
                .padding(.vertical, inset)
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 21) {
                RowDivider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) {
                        deferredCaption.fixedSize()
                        Spacer(minLength: 0)
                        controls.frame(width: 244)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        deferredCaption
                        controls.frame(maxWidth: 244)
                    }
                }
            }
            .padding(.horizontal, inset)
            .padding(.bottom, inset)
        }
    }

    private func cancelProcessingButton(action: @escaping () -> Void) -> some View {
        ActionButton(
            snapshot.isReplaying ? "Cancel retry" : "Cancel transcription",
            systemImage: "xmark",
            role: .destructive,
            action: action
        )
        .accessibilityIdentifier("monitor-cancel-processing")
    }

    private var deferredCaption: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Transcript after Stop")
                .textRole(.control)
                .foregroundStyle(.ink(.title))
            Text(snapshot.modelDetail)
                .textRole(.caption)
                .foregroundStyle(.ink(.faint))
        }
    }

    private func tracks(wide: Bool) -> some View {
        VStack(spacing: wide ? 20 : 25) {
            sourceMonitor(.microphone, wide: wide, meterHeight: wide ? 72 : 51)
            sourceMonitor(.system, wide: wide, meterHeight: wide ? 72 : 51)
        }
    }

    private func sourceMonitor(_ source: MeetingAudioSource, wide: Bool, meterHeight: CGFloat) -> some View {
        MeetingSourceMonitor(
            snapshot: snapshot, source: source, trace: levels[source], isWide: wide, meterHeight: meterHeight,
            showsPickup: source == .microphone && warnSpeakerPickup && snapshot.showsSpeakerPickup)
    }

    private var controls: some View {
        MeetingRecordingButtons(
            snapshot: snapshot, onPause: onPause, onMute: onMute, onStop: onStop,
            onDiscard: { pendingDiscard = snapshot.recordingID })
    }
}

private struct MeetingLiveClock: View {
    @Environment(\.theme) private var theme
    let snapshot: MeetingLiveSnapshot
    let size: CGFloat
    let elapsed: (Date) -> TimeInterval
    var isWide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isWide {
                    Text("Meeting")
                        .textRole(.sectionTitle)
                        .foregroundStyle(.ink(.heading))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.trailing, 6)
                }
                if snapshot.isProcessing {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(statusInk).frame(width: 7, height: 7)
                }
                Text(snapshot.status)
                    .textRole(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(statusInk)
            }
            Group {
                if let elapsed = snapshot.fixedElapsedSeconds {
                    Text(MeetingUIProjection.duration(elapsed))
                } else {
                    TimelineView(.periodic(from: snapshot.startedAt, by: 1)) { context in
                        Text(MeetingUIProjection.duration(elapsed(context.date)))
                    }
                }
            }
            .displayTimerFont(size: size)
            .foregroundStyle(.ink(.heading))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            if !isWide {
                VStack(alignment: .leading, spacing: 3) {
                    if snapshot.isProcessing { Text(snapshot.processingDetail) }
                    Text(snapshot.modelDetail)
                }
                .textRole(.caption)
                .foregroundStyle(.ink(.faint))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusInk: ThemeInk {
        if snapshot.isProcessing { return .ink(.success) }
        if snapshot.state == .preparing || snapshot.isRecordingPaused { return .ink(.faint) }
        return .ink(.danger)
    }
}

private struct MeetingSourceMonitor: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let snapshot: MeetingLiveSnapshot
    let source: MeetingAudioSource
    let trace: MeetingLevelTrace?
    let isWide: Bool
    let meterHeight: CGFloat
    let showsPickup: Bool

    private var isMuted: Bool { source == .microphone && snapshot.isMicrophoneMuted }

    private var state: MeetingSourceState? {
        snapshot.isProcessing && !snapshot.hasLostCapture(source) ? .stopped : snapshot.sourceStates[source]
    }

    var body: some View {
        let meterRadius: CGFloat = theme.id == .folio ? 12 : 9
        VStack(alignment: .leading, spacing: 6) {
            if isWide {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        sourceLabel
                        Rectangle().fill(.fill(.divider)).frame(width: 1, height: 14)
                        inputName
                        Spacer(minLength: 4)
                        statusLabel
                    }
                    stackedHeading
                }
            } else {
                stackedHeading
            }
            if let trace, !snapshot.isProcessing {
                MeetingLevelView(
                    trace: trace, color: resolvedMeterColor,
                    isListening: state == .active && !isMuted && !snapshot.isRecordingPaused,
                    height: meterHeight
                )
                .background {
                    if isWide {
                        Surface(kind: .well, cornerRadius: meterRadius)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: meterRadius, style: .continuous))
            }
            if showsPickup {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .iconRole(.badge)
                        .foregroundStyle(.ink(.warning))
                        .accessibilityHidden(true)
                    Text("The mic may be picking up your speakers. Use headphones or mute the mic when listening.")
                        .textRole(.caption)
                        .foregroundStyle(.ink(.warning))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var stackedHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    sourceLabel.fixedSize()
                    Spacer(minLength: 0)
                    statusLabel
                }
                VStack(alignment: .leading, spacing: 4) {
                    sourceLabel
                    statusLabel
                }
            }
            inputName
        }
    }

    private var sourceLabel: some View {
        Label {
            Text(source == .microphone ? "Microphone" : "Mac audio").foregroundStyle(.ink(.title))
        } icon: {
            Image(systemName: sourceIcon).foregroundStyle(resolvedMeterColor.swiftUIColor)
        }
        .textRole(.control)
        .lineLimit(1)
    }

    private var inputName: some View {
        Text(source == .microphone ? snapshot.microphoneLabel : "All apps")
            .textRole(.caption)
            .foregroundStyle(.ink(.faint))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            if state == .active && !isMuted && !snapshot.isRecordingPaused {
                Circle().fill(statusInk).frame(width: 5, height: 5).accessibilityHidden(true)
            }
            Text(status)
                .textRole(.caption)
                .fontWeight(.semibold)
                .lineLimit(1)
        }
        .foregroundStyle(statusInk)
        .fixedSize()
    }

    private var status: String {
        if snapshot.state == .recording && !snapshot.hasLostCapture(source) {
            if snapshot.isRecordingPaused { return "Paused" }
            if isMuted { return "Muted" }
        }
        return MeetingUIProjection.sourceStatus(state)
    }

    private var sourceIcon: String {
        if source == .system { return "display" }
        return isMuted ? "mic.slash" : "mic"
    }

    private var resolvedMeterColor: Color.Resolved {
        if isMuted { return theme.palette.ink(.danger, for: colorScheme) }
        if source == .microphone { return theme.palette.ink(.accent, for: colorScheme) }
        return MeetingSpeakerPalette.systemSourceResolved(theme: theme, scheme: colorScheme)
    }

    private var statusInk: ThemeInk {
        if snapshot.state == .recording && !snapshot.hasLostCapture(source) {
            if snapshot.isRecordingPaused { return .ink(.faint) }
            if isMuted { return .ink(.danger) }
        }
        switch state {
        case .active: return .ink(.success)
        case .failed: return .ink(.danger)
        default: return .ink(.faint)
        }
    }
}

private struct MeetingRecordingButtons: View {
    let snapshot: MeetingLiveSnapshot
    let onPause: () -> Void
    let onMute: () -> Void
    let onStop: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ActionButton(
                    snapshot.isRecordingPaused ? "Resume" : "Pause",
                    systemImage: snapshot.isRecordingPaused ? "play.fill" : "pause.fill",
                    role: .standard,
                    expands: true,
                    action: onPause
                )
                .disabled(!snapshot.canControlRecording)
                .accessibilityIdentifier("monitor-pause")

                ActionButton(
                    snapshot.isMicrophoneMuted ? "Unmute" : "Mute",
                    systemImage: snapshot.isMicrophoneMuted ? "mic.slash" : "mic",
                    role: snapshot.isMicrophoneMuted ? .destructive : .standard,
                    expands: true,
                    action: onMute
                )
                .disabled(!snapshot.canControlRecording)
                .accessibilityLabel(snapshot.isMicrophoneMuted ? "Unmute microphone" : "Mute microphone")
                .accessibilityIdentifier("monitor-mute")
            }
            HStack(spacing: 8) {
                ActionButton(
                    "Stop & save",
                    systemImage: "stop.fill",
                    role: .primary,
                    expands: true,
                    action: onStop
                )
                .disabled(!snapshot.canStop)
                .libraryControlID("monitor-stop")

                ActionButton(
                    "",
                    systemImage: "trash",
                    role: .destructive,
                    action: onDiscard
                )
                .disabled(!(snapshot.canStop && snapshot.recordingID != nil))
                .help("Discard recording…")
                .accessibilityLabel("Discard recording…")
                .accessibilityIdentifier("monitor-discard")
            }
        }
    }
}

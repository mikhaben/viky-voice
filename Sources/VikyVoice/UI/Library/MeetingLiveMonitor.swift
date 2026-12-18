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
    var labellingNotice: String?
    var showsSpeakerLabels = true
    var providerLabel: String?
    var recordingID: UUID?
    var isRecordingPaused = false
    var isMicrophoneMuted = false
    var canControlRecording = false
    var canStop = false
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
                        GlassDivider()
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
            HStack(alignment: .top, spacing: 8) {
                MeetingErrorDetails(details: [detail])
                Spacer()
                MeetingCopyErrorButton(details: [detail])
            }
            .padding(.horizontal, inset)
            .padding(.vertical, 10)
            GlassDivider()
        }
        if let disconnection = snapshot.disconnection {
            MeetingNoticeRow(text: disconnection, inset: inset) {
                if snapshot.hasLostCapture(.system) {
                    GlassButton("Open General") { WindowManager.shared.show(pane: .general) }.fixedSize()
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
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if snapshot.state == .recording && snapshot.isRecordingPaused {
                    Text("Paused").font(.system(size: 11.5)).foregroundStyle(Color.meetingSub)
                }
            }
            .padding(.horizontal, width.inset)
            .frame(height: 52)
            GlassDivider()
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
            if !snapshot.isProcessing { controls.padding(21) }
        }
    }

    private func band(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                MeetingLiveClock(snapshot: snapshot, size: 32, elapsed: elapsed)
                Spacer(minLength: 8)
                if !snapshot.isProcessing { controls.frame(maxWidth: 238) }
            }
            HStack(alignment: .top, spacing: 18) {
                sourceMonitor(.microphone, wide: false, meterHeight: 34)
                sourceMonitor(.system, wide: false, meterHeight: 34)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 15)
        .background(Color.csSidebar)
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
                GlassDivider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) {
                        deferredCaption.fixedSize()
                        Spacer(minLength: 0)
                        controls.frame(width: 238)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        deferredCaption
                        controls.frame(maxWidth: 238)
                    }
                }
            }
            .padding(.horizontal, inset)
            .padding(.bottom, inset)
        }
    }

    private var deferredCaption: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Transcript after Stop").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.csTitle)
            Text(snapshot.modelDetail).font(.system(size: 12)).foregroundStyle(Color.meetingSub)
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
    let snapshot: MeetingLiveSnapshot
    let size: CGFloat
    let elapsed: (Date) -> TimeInterval
    var isWide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isWide {
                    Text("Meeting")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Color.csTitle)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.trailing, 6)
                }
                if snapshot.isProcessing {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                }
                Text(snapshot.status)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(statusColor)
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
            .font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.csTitle)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            if !isWide {
                VStack(alignment: .leading, spacing: 3) {
                    if snapshot.isProcessing { Text(snapshot.processingDetail) }
                    Text(snapshot.modelDetail)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Color.meetingSub)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusColor: Color {
        if snapshot.isProcessing { return .meetingGreen }
        if snapshot.state == .preparing || snapshot.isRecordingPaused { return .meetingSub }
        return .meetingDanger
    }
}

private struct MeetingSourceMonitor: View {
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
        VStack(alignment: .leading, spacing: 6) {
            if isWide {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        sourceLabel
                        Rectangle().fill(Color.csDivider).frame(width: 1, height: 14)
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
                    trace: trace, color: color,
                    isListening: state == .active && !isMuted && !snapshot.isRecordingPaused,
                    height: meterHeight
                )
                .background(isWide ? Color.csSidebar : .clear, in: RoundedRectangle(cornerRadius: 9))
            }
            if showsPickup {
                Text("The mic may be picking up your speakers. Use headphones or mute the mic when listening.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(nsColor: .meetingAmber))
                    .fixedSize(horizontal: false, vertical: true)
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
            Text(source == .microphone ? "Microphone" : "Mac audio").foregroundStyle(Color.csTitle)
        } icon: {
            Image(systemName: sourceIcon).foregroundStyle(Color(nsColor: color))
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
    }

    private var inputName: some View {
        Text(source == .microphone ? snapshot.microphoneLabel : "All apps")
            .font(.system(size: 11.5))
            .foregroundStyle(Color.meetingSub)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            if state == .active && !isMuted && !snapshot.isRecordingPaused {
                Circle().fill(statusColor).frame(width: 4, height: 4).accessibilityHidden(true)
            }
            Text(status)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(statusColor)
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

    private var color: NSColor {
        if isMuted { return .meetingDanger }
        return source == .microphone ? .meetingVoice : .meetingBlue
    }

    private var statusColor: Color {
        if snapshot.state == .recording && !snapshot.hasLostCapture(source) {
            if snapshot.isRecordingPaused { return .meetingSub }
            if isMuted { return .meetingDanger }
        }
        switch state {
        case .active: return .meetingGreen
        case .failed: return .meetingDanger
        default: return .meetingSub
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
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                control(
                    snapshot.isRecordingPaused ? "Resume" : "Pause",
                    systemImage: snapshot.isRecordingPaused ? "play.fill" : "pause.fill",
                    enabled: snapshot.canControlRecording, action: onPause
                )
                .accessibilityIdentifier("monitor-pause")
                control(
                    snapshot.isMicrophoneMuted ? "Unmute" : "Mute mic",
                    systemImage: snapshot.isMicrophoneMuted ? "mic.slash" : "mic",
                    enabled: snapshot.canControlRecording,
                    foreground: snapshot.isMicrophoneMuted ? .meetingDanger : .csTitle,
                    fill: snapshot.isMicrophoneMuted ? .meetingDanger.opacity(0.13) : .csWell,
                    action: onMute
                )
                .accessibilityIdentifier("monitor-mute")
            }
            HStack(spacing: 7) {
                control(
                    "Stop & save", systemImage: "stop.fill", enabled: snapshot.canStop,
                    foreground: .csOnAccent, fill: .csAccent, hover: .csOnAccent.opacity(0.12), action: onStop
                )
                .accessibilityIdentifier("monitor-stop")
                control(
                    "Discard recording…", systemImage: "trash",
                    enabled: snapshot.canStop && snapshot.recordingID != nil,
                    iconOnly: true, foreground: .csLabel, hover: .meetingDanger.opacity(0.16),
                    action: onDiscard
                )
                .frame(width: 38)
                .help("Discard recording…")
                .accessibilityIdentifier("monitor-discard")
            }
        }
    }

    private func control(
        _ title: String, systemImage: String, enabled: Bool, iconOnly: Bool = false,
        foreground: Color = .csTitle, fill: Color = .csWell, hover: Color = .csControlHover,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).accessibilityHidden(true)
                if !iconOnly { Text(title).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .glassHoverHighlight(cornerRadius: 8, fill: hover)
            .chipBackground(fill: fill, radius: 8)
            .contentShape(.rect(cornerRadius: 8))
        }
        .accessibilityLabel(title)
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

extension MeetingAudioSource {
    static let displayOrder: [Self] = [.microphone, .system]
}

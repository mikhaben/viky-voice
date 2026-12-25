import SwiftUI
import VikyEngineCore

struct MeetingLiveView: View {
    @Environment(\.theme) private var theme
    let coordinator: MeetingCoordinator
    let speakers: MeetingSpeakerStore
    let models: MeetingSpeakerModelStore
    let onClose: () -> Void
    let onWillEditText: () -> Void

    private static let inset: CGFloat = 22

    static let speakerPalette = MeetingSpeakerPalette.colors(for: .prism, scheme: .dark)

    private var savedEntry: MeetingEntry? {
        coordinator.liveMeetingID.flatMap { id in coordinator.store.entries.first { $0.id == id } }
    }

    private var showsSpeakerLabels: Bool { savedEntry?.effectiveProcessing.speakerLabels ?? true }

    private var hasLostMic: Bool { coordinator.sourceStates[.microphone]?.lostCapture == true }
    private var hasLostSystem: Bool { coordinator.sourceStates[.system]?.lostCapture == true }
    private var hasSpeechFailure: Bool {
        coordinator.sourceStates.values.contains { state in
            if case .failed(let failure) = state { return failure.module == .stt }
            return false
        }
    }

    private var disconnectionMessage: String? {
        guard coordinator.isActive, !MeetingUIProjection.isProcessing(coordinator.state) else { return nil }
        switch (hasLostMic, hasLostSystem) {
        case (true, true): return "The microphone and Mac audio are disconnected. Nothing is being recorded."
        case (true, false):
            return coordinator.isRecordingPaused
                ? "The microphone disconnected."
                : "The microphone disconnected. Mac audio is still recording."
        case (false, true):
            return coordinator.isMicrophoneMuted
                ? "Mac audio disconnected. Unmute the microphone to capture sound."
                : "Mac audio is disconnected. Check System Audio Recording."
        case (false, false): return nil
        }
    }

    private var captureMessage: String? {
        guard coordinator.isActive, !coordinator.replayingPrimary else { return nil }
        return MeetingDiagnostics.texts(in: coordinator.activeEntry?.errorMessage).first
    }

    private var speechErrorMessage: String? {
        guard coordinator.isActive, !MeetingUIProjection.isProcessing(coordinator.state), hasSpeechFailure else {
            return nil
        }
        return MeetingDiagnostics.texts(in: coordinator.lastError).first ?? MeetingStatusText.speechFailed.rawValue
    }

    private var headerBadge: (label: String, icon: String, ink: InkRole, fill: FillRole)? {
        guard coordinator.state == .recording else { return nil }
        if coordinator.isRecordingPaused {
            return ("Paused", "pause.fill", .label, .well)
        }
        if hasLostSystem && (coordinator.isMicrophoneMuted || hasLostMic) {
            return ("No audio", "exclamationmark.triangle.fill", .danger, .errorFill)
        }
        if coordinator.isMicrophoneMuted {
            return ("Muted", "mic.slash.fill", .danger, .errorFill)
        }
        return nil
    }

    var phase: MeetingLiveTitle.Phase {
        let passRunning = coordinator.liveMeetingID.map { coordinator.enhancementProgress[$0] != nil } ?? false
        if MeetingUIProjection.isProcessing(coordinator.state) || passRunning { return .processing }
        if coordinator.state == .preparing { return .connecting }
        if coordinator.state == .recording, coordinator.isRecordingPaused {
            return .paused(coordinator.recordingElapsed(at: Date()))
        }
        if coordinator.state == .recording, let startedAt = coordinator.startedAt { return .recording(startedAt) }
        return .finished(savedEntry?.startedAt)
    }

    var placeholder: String? {
        if !coordinator.isActive {
            if coordinator.state == .failed || savedEntry?.state == .failed {
                return MeetingDiagnostics.texts(in: coordinator.lastError, savedEntry?.errorMessage).first
                    ?? MeetingFailure.title
            }
            if coordinator.state == .cancelled || savedEntry?.state == .cancelled {
                return "The meeting was cancelled."
            }
            return "No speech was transcribed"
        }
        if coordinator.state == .preparing { return "Connecting…" }
        if MeetingUIProjection.isProcessing(coordinator.state) { return "Waiting for transcript…" }
        if coordinator.isRecordingPaused { return "Paused" }
        return coordinator.providerSnapshot?.requiresArchive == true
            ? "Transcription starts after Stop" : "Listening…"
    }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 22 : 18
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                MeetingLiveTitle(phase: phase, elapsed: { coordinator.recordingElapsed(at: $0) })
                if let badge = headerBadge {
                    HStack(spacing: 4) {
                        Image(systemName: badge.icon)
                            .iconRole(.badge)
                            .accessibilityHidden(true)
                        Text(badge.label)
                            .textRole(.caption)
                    }
                    .foregroundStyle(.ink(badge.ink))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.fill(badge.fill)))
                }
                Spacer(minLength: 8)
                closeButton
            }
            .padding(.leading, Self.inset)
            .padding(.trailing, 13)
            .padding(.vertical, 12)
            .background(WindowDragHandle())
            RowDivider()
            liveNotices
            transcript
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomNotice
            MeetingLiveFooter(transcript: coordinator.liveTranscript)
                .padding(.vertical, 13)
                .background(WindowDragHandle())
        }
        .background { Surface(kind: .sheet, cornerRadius: radius) }
        .clipShape(shape)
        .task { await models.refresh() }
    }

    @ViewBuilder private var liveNotices: some View {
        if let disconnectionMessage {
            liveNoticeStrip(disconnectionMessage, kind: .error)
        }
        if coordinator.isActive, coordinator.isMicrophoneCutOffByLid,
            !MeetingUIProjection.isProcessing(coordinator.state)
        {
            liveNoticeStrip(
                "The lid is closed, so the MacBook’s microphone is off. Mac audio is still recording.",
                kind: .warning
            )
        }
        if let speechErrorMessage {
            liveNoticeStrip(speechErrorMessage, kind: .error)
        }
        if let captureMessage {
            liveNoticeStrip(captureMessage, kind: .warning)
        }
    }

    private func liveNoticeStrip(_ message: String, kind: InlineStatusKind) -> some View {
        InlineStatus(kind, message)
            .padding(.horizontal, Self.inset)
            .padding(.top, 8)
    }

    @ViewBuilder private var transcript: some View {
        if coordinator.liveTranscript.isEmpty {
            ZStack {
                WindowDragHandle()
                if let placeholder {
                    MeetingPlaceholder(text: placeholder).allowsHitTesting(false)
                }
            }
        } else {
            MeetingLiveScroll {
                MeetingFloatingTurns(
                    transcript: coordinator.liveTranscript, speakers: speakers,
                    showsSpeakerLabels: showsSpeakerLabels, inset: Self.inset, onWillRename: onWillEditText)
                MeetingFloatingPreviews(transcript: coordinator.liveTranscript, inset: Self.inset)
            }
        }
    }

    @ViewBuilder private var bottomNotice: some View {
        let needsModels = models.labelsNeedDownload(labelsEnabled: showsSpeakerLabels)
        if needsModels || coordinator.labellingNotice != nil {
            HStack(spacing: 8) {
                Text(
                    needsModels
                        ? models.error ?? "Speaker labels need the speaker models." : coordinator.labellingNotice ?? ""
                )
                .textRole(.caption)
                .foregroundStyle(models.error != nil ? .ink(.danger) : .ink(.faint))
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if needsModels {
                    if let progress = models.progress {
                        HStack(spacing: 6) {
                            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                                .textRole(.mono)
                                .foregroundStyle(.ink(.label))
                            IconButton(
                                systemName: "xmark",
                                accessibilityLabel: "Cancel speaker model download",
                                size: 24,
                                iconSize: 10,
                                hoverTint: .danger
                            ) {
                                models.cancelDownloads()
                            }
                            .help("Cancel download")
                        }
                    } else {
                        ActionButton("Download", role: .standard) { Task { await models.download() } }
                    }
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, 9)
        }
    }

    private var closeButton: some View {
        IconButton(
            systemName: "xmark",
            accessibilityLabel: "Close",
            filled: true,
            size: 28,
            iconSize: 11,
            hoverTint: .danger,
            action: onClose
        )
        .help("Close")
    }
}

struct MeetingLiveTitle: View {
    enum Phase: Equatable {
        case connecting
        case recording(Date)
        case paused(TimeInterval)
        case processing
        case finished(Date?)
    }

    let phase: Phase
    var elapsed: ((Date) -> TimeInterval)? = nil

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                Text("Preparing meeting")
            case .recording(let startedAt):
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(
                        MeetingUIProjection.duration(
                            elapsed?(context.date) ?? context.date.timeIntervalSince(startedAt)))
                }
            case .paused(let seconds):
                Text(MeetingUIProjection.duration(seconds))
            case .processing:
                Text("Processing…")
            case .finished(let startedAt):
                Text(startedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Meeting")
            }
        }
        .textRole(.timer)
        .foregroundStyle(.ink(.heading))
        .lineLimit(1)
    }
}

private struct MeetingLiveFooter: View {
    let transcript: MeetingLiveTranscript

    var body: some View {
        Text(
            transcript.isEmpty
                ? " " : MeetingUIProjection.liveFooter(transcript.committedRows, wordCount: transcript.wordCount)
        )
        .textRole(.caption)
        .monospacedDigit()
        .foregroundStyle(.ink(.faint))
        .frame(maxWidth: .infinity)
    }
}

private struct MeetingFloatingTurns: View {
    let transcript: MeetingLiveTranscript
    let speakers: MeetingSpeakerStore
    let showsSpeakerLabels: Bool
    let inset: CGFloat
    let onWillRename: () -> Void

    var body: some View {
        let rows = transcript.committedRows
        let names = MeetingUIProjection.speakerNames(speakers.speakers)
        let ordinals = MeetingUIProjection.speakerOrdinalMap(inRows: rows)
        let label: (MeetingLiveTranscript.Row) -> String = { row in
            MeetingUIProjection.rowLabel(
                row, showsSpeakerLabels: showsSpeakerLabels, names: names, ordinals: ordinals)
        }
        let runStarts = MeetingUIProjection.runStartIDs(rows, label: label)
        ForEach(rows) { row in
            MeetingFloatingTurn(
                row: row, label: runStarts.contains(row.id) ? label(row) : nil,
                showsSpeakerLabels: showsSpeakerLabels, speakers: speakers, inset: inset, onWillRename: onWillRename)
        }
    }
}

private struct MeetingFloatingPreviews: View {
    let transcript: MeetingLiveTranscript
    let inset: CGFloat

    var body: some View {
        ForEach(transcript.previewRows) { row in
            MeetingFloatingTurn(
                row: row,
                label: MeetingUIProjection.rowLabel(row, showsSpeakerLabels: false, names: [:], ordinals: [:]),
                showsSpeakerLabels: false, speakers: nil, inset: inset, onWillRename: {})
        }
    }
}

private struct MeetingFloatingTurn: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let row: MeetingLiveTranscript.Row
    let label: String?
    let showsSpeakerLabels: Bool
    let speakers: MeetingSpeakerStore?
    let inset: CGFloat
    let onWillRename: () -> Void

    var body: some View {
        let tint = MeetingSpeakerPalette.speakerColor(
            for: row, showsSpeakerLabels: showsSpeakerLabels, theme: theme, scheme: colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            if let label {
                HStack(spacing: 8) {
                    MeetingSpeakerLabel(
                        label: label, tint: tint,
                        renameID: MeetingUIProjection.renameID(for: row, showsSpeakerLabels: showsSpeakerLabels),
                        speakerStore: speakers, onWillRename: onWillRename)
                    Text(row.kind == .preview ? "Now" : MeetingTranscriptFormatter.timestamp(row.startSeconds))
                        .textRole(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.ink(.faint))
                }
            }
            MeetingTurnText(row: row, tint: tint, size: 15.5)
        }
        .padding(.top, label == nil ? 0 : 15)
        .padding(.bottom, 12)
        .overlay(alignment: .top) {
            if label != nil { RowDivider() }
        }
        .padding(.horizontal, inset)
        .background(WindowDragHandle())
    }
}

import SwiftUI
import VikyEngineCore

struct MeetingLiveView: View {
    let coordinator: MeetingCoordinator
    let speakers: MeetingSpeakerStore
    let models: MeetingSpeakerModelStore
    let onClose: () -> Void
    let onWillEditText: () -> Void

    private static let cornerRadius: CGFloat = 16
    private static let background = Color(red: 0.102, green: 0.098, blue: 0.118).opacity(0.97)
    private static let inset: CGFloat = 22

    static let speakerPalette = Color.meetingSpeakers

    private var savedEntry: MeetingEntry? {
        coordinator.liveMeetingID.flatMap { id in coordinator.store.entries.first { $0.id == id } }
    }

    private var showsSpeakerLabels: Bool { savedEntry?.effectiveProcessing.speakerLabels ?? true }

    var phase: MeetingLiveTitle.Phase {
        let passRunning = coordinator.liveMeetingID.map { coordinator.enhancementProgress[$0] != nil } ?? false
        if MeetingUIProjection.isProcessing(coordinator.state) || passRunning { return .processing }
        if coordinator.state == .preparing { return .connecting }
        if coordinator.state == .recording, let startedAt = coordinator.startedAt { return .recording(startedAt) }
        return .finished(savedEntry?.startedAt)
    }

    var placeholder: String? {
        guard coordinator.isActive else { return "No speech was transcribed" }
        if coordinator.state == .preparing { return "Connecting…" }
        if MeetingUIProjection.isProcessing(coordinator.state) { return "Waiting for transcript…" }
        return coordinator.providerSnapshot?.requiresArchive == true
            ? "Transcription starts after Stop" : "Listening…"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            HStack {
                MeetingLiveTitle(phase: phase)
                Spacer(minLength: 8)
                closeButton
            }
            .padding(.leading, Self.inset)
            .padding(.trailing, 13)
            .padding(.vertical, 12)
            .background(WindowDragHandle())
            transcript
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            notice
            MeetingLiveFooter(transcript: coordinator.liveTranscript)
                .padding(.vertical, 13)
                .background(WindowDragHandle())
        }
        .background(Self.background)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
        .task { await models.refresh() }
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

    @ViewBuilder private var notice: some View {
        let needsModels = models.labelsNeedDownload(labelsEnabled: showsSpeakerLabels)
        if needsModels || coordinator.labellingNotice != nil {
            HStack(spacing: 8) {
                Text(
                    needsModels
                        ? models.error ?? "Speaker labels need the speaker models." : coordinator.labellingNotice ?? ""
                )
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if needsModels {
                    if let progress = models.progress {
                        Text(progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    } else {
                        Button("Download") { Task { await models.download() } }
                            .buttonStyle(.plain)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.csTitle)
                            .pointerOnHover()
                    }
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.meetingSub)
            .padding(.horizontal, Self.inset)
            .padding(.top, 9)
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.meetingSub)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .help("Close")
        .accessibilityLabel("Close")
    }
}

struct MeetingLiveTitle: View {
    enum Phase: Equatable {
        case connecting
        case recording(Date)
        case processing
        case finished(Date?)
    }

    let phase: Phase

    var body: some View {
        Group {
            switch phase {
            case .connecting:
                Text("Preparing meeting")
            case .recording(let startedAt):
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(MeetingUIProjection.duration(context.date.timeIntervalSince(startedAt)))
                }
            case .processing:
                Text("Processing…")
            case .finished(let startedAt):
                Text(startedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Meeting")
            }
        }
        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.meetingSub)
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
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Color.meetingSub)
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
    let row: MeetingLiveTranscript.Row
    let label: String?
    let showsSpeakerLabels: Bool
    let speakers: MeetingSpeakerStore?
    let inset: CGFloat
    let onWillRename: () -> Void

    var body: some View {
        let tint = Color.meetingSpeaker(for: row, showsSpeakerLabels: showsSpeakerLabels)
        VStack(alignment: .leading, spacing: 6) {
            if let label {
                HStack(spacing: 8) {
                    MeetingSpeakerLabel(
                        label: label, tint: tint,
                        renameID: MeetingUIProjection.renameID(for: row, showsSpeakerLabels: showsSpeakerLabels),
                        speakerStore: speakers, onWillRename: onWillRename)
                    Text(row.kind == .preview ? "Now" : MeetingTranscriptFormatter.timestamp(row.startSeconds))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Color.meetingSub)
                }
            }
            MeetingTurnText(row: row, tint: tint, size: 16)
        }
        .padding(.top, label == nil ? 0 : 15)
        .padding(.bottom, 12)
        .overlay(alignment: .top) {
            if label != nil { GlassDivider() }
        }
        .padding(.horizontal, inset)
        .background(WindowDragHandle())
    }
}

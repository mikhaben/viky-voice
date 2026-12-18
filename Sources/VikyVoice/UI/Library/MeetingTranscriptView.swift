import SwiftUI
import VikyEngineCore

struct MeetingTurnStyle {
    let whoWidth: CGFloat
    let gap: CGFloat
    let textSize: CGFloat

    init(_ width: MeetingStudioWidth) {
        whoWidth = width == .compact ? 84 : 108
        gap = width == .compact ? 10 : 16
        textSize = width == .compact ? 14 : 15
    }
}

struct MeetingSpeakerLabel: View {
    let label: String
    let tint: Color
    let renameID: String?
    let speakerStore: MeetingSpeakerStore?
    var onWillRename: (() -> Void)?
    var explainsOthers = false
    @State private var showsOthersInfo = false

    var body: some View {
        if let renameID, let speakerStore {
            MeetingSpeakerRenameButton(
                speakerID: renameID, speakerStore: speakerStore, onWillRename: onWillRename
            ) {
                HStack(spacing: 5) {
                    name
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(tint.opacity(0.6))
                }
                .glassHoverHighlight(cornerRadius: 6)
            }
            .help("Rename speaker")
            .accessibilityLabel("Rename \(label)")
        } else if explainsOthers {
            Button {
                showsOthersInfo = true
            } label: {
                HStack(spacing: 5) {
                    name
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.meetingSub)
                }
                .glassHoverHighlight(cornerRadius: 6)
            }
            .buttonStyle(.plain)
            .pointerOnHover()
            .help("Who is Others?")
            .accessibilityLabel("Who is Others?")
            .popover(isPresented: $showsOthersInfo, arrowEdge: .trailing) {
                Text("Others is speech from Mac audio that Viky hasn’t assigned to individual speakers.")
                    .frame(width: 225, alignment: .leading)
                    .padding(14)
            }
        } else {
            name
        }
    }

    private var name: some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

struct MeetingTurnText: View {
    let row: MeetingLiveTranscript.Row
    let tint: Color
    let size: CGFloat

    var body: some View {
        Group {
            if row.kind == .preview {
                Text("\(Text(row.text).foregroundStyle(Color.meetingSub)) \(Text("▏").foregroundStyle(tint))")
            } else {
                Text(row.text)
                    .foregroundStyle(Color.csTitle)
                    .textSelection(.enabled)
            }
        }
        .font(.system(size: size))
        .lineSpacing(size * 0.3)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MeetingTurnRow: View {
    let row: MeetingLiveTranscript.Row
    let label: String
    let showsSpeakerLabels: Bool
    let speakerStore: MeetingSpeakerStore?
    let style: MeetingTurnStyle
    var explainsOthers = false
    var onPlayFrom: ((TimeInterval) -> Void)?

    private var tint: Color { .meetingSpeaker(for: row, showsSpeakerLabels: showsSpeakerLabels) }

    var body: some View {
        HStack(alignment: .top, spacing: style.gap) {
            VStack(alignment: .leading, spacing: 4) {
                MeetingSpeakerLabel(
                    label: label, tint: tint,
                    renameID: MeetingUIProjection.renameID(for: row, showsSpeakerLabels: showsSpeakerLabels),
                    speakerStore: speakerStore, explainsOthers: explainsOthers)
                timestamp
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Color.meetingSub)
            }
            .frame(width: style.whoWidth, alignment: .leading)
            MeetingTurnText(row: row, tint: tint, size: style.textSize)
        }
        .padding(.vertical, style.textSize)
        .overlay(alignment: .bottom) {
            if row.kind != .preview { GlassDivider() }
        }
    }

    @ViewBuilder private var timestamp: some View {
        let label = row.kind == .preview ? "Now" : MeetingTranscriptFormatter.timestamp(row.startSeconds)
        if let onPlayFrom {
            Button(label) { onPlayFrom(row.startSeconds) }
                .buttonStyle(.plain)
                .pointerOnHover()
                .help("Play from \(label)")
                .accessibilityLabel("Play from \(label)")
        } else {
            Text(label)
        }
    }
}

struct MeetingLiveTranscriptView: View {
    let transcript: MeetingLiveTranscript
    let speakerStore: MeetingSpeakerStore?
    let showsSpeakerLabels: Bool
    let placeholder: String
    let width: MeetingStudioWidth

    var body: some View {
        if transcript.isEmpty {
            MeetingPlaceholder(text: placeholder)
        } else {
            MeetingLiveScroll {
                MeetingCommittedTurns(
                    transcript: transcript, speakerStore: speakerStore, showsSpeakerLabels: showsSpeakerLabels,
                    style: MeetingTurnStyle(width)
                )
                .padding(.horizontal, width.inset)
                MeetingPreviewTurns(transcript: transcript, style: MeetingTurnStyle(width))
                    .padding(.horizontal, width.inset)
            }
        }
    }
}

private struct MeetingCommittedTurns: View {
    let transcript: MeetingLiveTranscript
    let speakerStore: MeetingSpeakerStore?
    let showsSpeakerLabels: Bool
    let style: MeetingTurnStyle

    var body: some View {
        let rows = transcript.committedRows
        let names = MeetingUIProjection.speakerNames(speakerStore?.speakers ?? [])
        let ordinals = MeetingUIProjection.speakerOrdinalMap(inRows: rows)
        ForEach(rows) { row in
            MeetingTurnRow(
                row: row,
                label: MeetingUIProjection.rowLabel(
                    row, showsSpeakerLabels: showsSpeakerLabels, names: names, ordinals: ordinals),
                showsSpeakerLabels: showsSpeakerLabels, speakerStore: speakerStore, style: style)
        }
    }
}

private struct MeetingPreviewTurns: View {
    let transcript: MeetingLiveTranscript
    let style: MeetingTurnStyle

    var body: some View {
        ForEach(transcript.previewRows) { row in
            MeetingTurnRow(
                row: row,
                label: MeetingUIProjection.rowLabel(row, showsSpeakerLabels: false, names: [:], ordinals: [:]),
                showsSpeakerLabels: false, speakerStore: nil, style: style)
        }
    }
}

struct MeetingReviewTranscript<Leading: View>: View {
    let entry: MeetingEntry
    let speakerStore: MeetingSpeakerStore?
    let width: MeetingStudioWidth
    let playbackDuration: TimeInterval?
    let onPlayFrom: (TimeInterval) -> Void
    @ViewBuilder let leading: () -> Leading
    @State private var searchText = ""

    var body: some View {
        let names = MeetingUIProjection.speakerNames(speakerStore?.speakers ?? [])
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                leading()
                header(names: names)
                turns(names: names)
            }
            .padding(.bottom, width.inset)
        }
    }

    private func header(names: [String: String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                transcriptTitle
                Spacer(minLength: 4)
                transcriptControls(names: names)
            }
            VStack(alignment: .leading, spacing: 8) {
                transcriptTitle
                transcriptControls(names: names)
            }
        }
        .padding(.horizontal, width.inset)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var transcriptTitle: some View {
        Text("Transcript")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.csTitle)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func transcriptControls(names: [String: String]) -> some View {
        if !entry.segments.isEmpty {
            HStack(spacing: 7) {
                GlassTextField(
                    placeholder: "Find in transcript", text: $searchText, leadingIcon: "magnifyingglass", width: 150)
                MeetingTranscriptActions(entry: entry, names: names)
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func turns(names: [String: String]) -> some View {
        let rows = MeetingUIProjection.rows(entry.segments)
        let ordinals = MeetingUIProjection.speakerOrdinalMap(inRows: rows)
        let unfinished = MeetingUIProjection.transcriptIncomplete(entry)
        let label: (MeetingLiveTranscript.Row) -> String = { row in
            MeetingUIProjection.rowLabel(row, showsSpeakerLabels: true, names: names, ordinals: ordinals)
        }
        let matches = MeetingUIProjection.rows(rows, matching: searchText) { row in
            "\(label(row)) \(MeetingTranscriptFormatter.timestamp(row.startSeconds))"
        }
        if matches.isEmpty {
            MeetingPlaceholder(text: rows.isEmpty ? "No speech was transcribed" : "No matches")
                .padding(.vertical, 72)
        } else {
            ForEach(matches) { row in
                MeetingTurnRow(
                    row: row,
                    label: label(row), showsSpeakerLabels: true, speakerStore: speakerStore,
                    style: MeetingTurnStyle(width),
                    explainsOthers: unfinished && row.source == .system && row.speakerID == nil,
                    onPlayFrom: playbackDuration.map { row.startSeconds < $0 } == true ? onPlayFrom : nil
                )
                .padding(.horizontal, width.inset)
            }
        }
    }
}

struct MeetingLiveScroll<Content: View>: View {
    private enum LiveEdge { case near, between, far }

    private static var detachDistance: CGFloat { 150 }
    private static var reattachDistance: CGFloat { 60 }
    let content: Content
    @State private var isFollowingLive = true
    @State private var position = ScrollPosition(edge: .bottom)

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .onScrollGeometryChange(for: LiveEdge.self) { geometry in
            let distance = geometry.contentSize.height - geometry.visibleRect.maxY
            return distance > Self.detachDistance ? .far : distance < Self.reattachDistance ? .near : .between
        } action: { _, edge in
            if edge == .far { isFollowingLive = false }
            if edge == .near { isFollowingLive = true }
        }
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentSize.height
        } action: { _, _ in
            if isFollowingLive { position.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isFollowingLive {
                Button {
                    isFollowingLive = true
                    withAnimation { position.scrollTo(edge: .bottom) }
                } label: {
                    Label("Resume live", systemImage: "arrow.down.to.line")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .glassHoverHighlight(cornerRadius: 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.csBorder))
                }
                .buttonStyle(.plain)
                .padding(10)
                .transition(.opacity)
            }
        }
    }
}

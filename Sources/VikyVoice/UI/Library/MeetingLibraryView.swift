import AppKit
import SwiftUI
import VikyEngineCore

struct MeetingLibraryActions {
    let open: (MeetingEntry) -> Void
    let delete: (MeetingEntry) -> Void
    let openFolder: () -> Void
}

struct MeetingLibraryView: View {
    let entries: [MeetingEntry]
    let coordinator: MeetingCoordinator?
    let speakerModels: MeetingSpeakerModelStore?
    let playback: LibraryPlaybackController
    let playbackURLs: (MeetingEntry) -> [URL]
    let speakerNames: [String: String]
    @Binding var viewMode: LibraryViewMode
    @Binding var searchText: String
    let actions: MeetingLibraryActions
    @State private var matches: [MeetingEntry]?

    private var displayed: [MeetingEntry] { searchText.isEmpty ? entries : matches ?? entries }

    private var startError: String? {
        guard let coordinator, coordinator.state == .failed, let error = coordinator.lastError,
            !entries.contains(where: { $0.errorMessage == error })
        else { return nil }
        return error
    }

    var body: some View {
        MeetingStudioFrame { width in
            VStack(spacing: 0) {
                toolbar(inset: width.inset)
                GlassDivider()
                notices(inset: width.inset)
                content(inset: width.inset)
            }
        }
        .task(id: searchText) {
            guard !searchText.isEmpty else {
                matches = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            search()
        }
        .onChange(of: entries) { if matches != nil { search() } }
    }

    private func search() {
        matches = MeetingUIProjection.filtered(entries, query: searchText, names: speakerNames)
    }

    private func toolbar(inset: CGFloat) -> some View {
        HStack(spacing: 8) {
            GlassTextField(
                placeholder: "Search meetings", text: $searchText, leadingIcon: "magnifyingglass", width: 180)
            Spacer(minLength: 8)
            ViewModeSwitcher(mode: $viewMode)
            GlassButton("", systemImage: "folder", action: actions.openFolder)
                .help("Open meetings folder in Finder")
                .accessibilityLabel("Open meetings folder in Finder")
            MeetingStartButton(coordinator: coordinator)
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 14)
    }

    @ViewBuilder private func notices(inset: CGFloat) -> some View {
        if let startError {
            MeetingNoticeRow(text: startError, details: [startError], inset: inset) { EmptyView() }
        }
        if let issues = coordinator?.store.loadIssues, !issues.isEmpty {
            MeetingNoticeRow(
                text: issues.count == 1
                    ? "A saved meeting could not be read." : "\(issues.count) saved meetings could not be read.",
                details: issues.map(\.message), inset: inset
            ) {
                GlassButton("Show in Finder", systemImage: "folder", action: actions.openFolder)
            }
        }
        if let speakerModels, speakerModels.labelsNeedDownload(labelsEnabled: true) {
            MeetingSpeakerModelsNotice(models: speakerModels, inset: inset)
        }
    }

    @ViewBuilder private func content(inset: CGFloat) -> some View {
        if entries.isEmpty {
            MeetingPlaceholder(text: "No meetings", systemImage: "waveform")
        } else if displayed.isEmpty {
            MeetingPlaceholder(text: "No matching meetings", systemImage: "magnifyingglass")
        } else {
            ScrollView {
                switch viewMode {
                case .list:
                    LazyVStack(spacing: 0) {
                        ForEach(displayed) { MeetingLibraryRow(item: item($0)) }
                    }
                    .padding(.horizontal, inset - 8)
                    .padding(.vertical, 5)
                case .grid:
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                        ForEach(displayed) { MeetingLibraryTile(item: item($0)) }
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, 18)
                }
            }
        }
    }

    private func item(_ entry: MeetingEntry) -> MeetingLibraryItem {
        MeetingLibraryItem(
            entry: entry, names: speakerNames, stage: coordinator?.enhancementProgress[entry.id]?.0,
            playback: playback, playbackURLs: playbackURLs(entry), actions: actions)
    }
}

private struct MeetingLibraryItem {
    let entry: MeetingEntry
    let names: [String: String]
    let stage: MeetingEnhancementStage?
    let playback: LibraryPlaybackController
    let playbackURLs: [URL]
    let actions: MeetingLibraryActions

    @MainActor var isPlaying: Bool { playback.playingID == entry.id }

    @MainActor func open() {
        playback.stop()
        actions.open(entry)
    }

    @MainActor func delete() {
        playback.stop()
        actions.delete(entry)
    }
}

private struct MeetingLibraryRow: View {
    let item: MeetingLibraryItem
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: item.open) {
                excerpt
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerOnHover()
            .accessibilityHint("Open meeting from \(MeetingUIProjection.metadata(item.entry))")
            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    Text(MeetingUIProjection.metadata(item.entry))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.meetingSub)
                        .lineLimit(1)
                    if let issue = MeetingUIProjection.issue(for: item.entry),
                        issue != "\(MeetingFailure.title)."
                    {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: .meetingAmber))
                            .lineLimit(1)
                            .help(issue)
                            .layoutPriority(1)
                    }
                    if let progress = MeetingUIProjection.progress(for: item.entry, stage: item.stage) {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(progress).lineLimit(1)
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.meetingSub)
                    }
                    Spacer(minLength: 0)
                }
                .background {
                    Button(action: item.open) { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .accessibilityHidden(true)
                }
                MeetingLibraryRowActions(item: item, isVisible: isHovering)
                if item.entry.durationSeconds > 0 { MeetingLibraryDuration(item: item) }
                if !item.playbackURLs.isEmpty { MeetingPlayButton(item: item) }
            }
            .frame(minHeight: 28)
            if item.isPlaying { PlaybackProgressBar(playback: item.playback) }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .background(isHovering ? Color.csWell : .clear, in: .rect(cornerRadius: 10))
        .overlay(alignment: .bottom) { GlassDivider().padding(.horizontal, 8) }
    }

    private var excerpt: Text {
        let opening = Array(item.entry.segments.prefix(2))
        guard let first = opening.first else {
            let empty =
                MeetingUIProjection.failure(for: item.entry) != nil
                ? MeetingFailure.title : "No speech was transcribed"
            return Text(empty).foregroundStyle(Color.meetingSub)
        }
        let ordinals = MeetingUIProjection.speakerOrdinalMap(in: opening)
        let speaker = MeetingUIProjection.speakerLabel(for: first, names: item.names, ordinals: ordinals)
        let tail = opening.dropFirst().map { segment in
            let nextSpeaker = MeetingUIProjection.speakerLabel(for: segment, names: item.names, ordinals: ordinals)
            return nextSpeaker == speaker ? segment.text : "\(nextSpeaker): \(segment.text)"
        }
        let text = ([first.text] + tail).joined(separator: " ")
        return Text("\(Text(speaker).fontWeight(.semibold)) \(text)").foregroundStyle(Color.csTitle)
    }
}

private struct MeetingLibraryTile: View {
    let item: MeetingLibraryItem
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: item.open) {
                MeetingLibraryText(item: item, lineLimit: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerOnHover()
            .accessibilityHint("Open meeting from \(MeetingUIProjection.metadata(item.entry))")
            HStack(spacing: 9) {
                if !item.playbackURLs.isEmpty { MeetingPlayButton(item: item) }
                MeetingLibraryDuration(item: item)
                Spacer(minLength: 4)
                MeetingLibraryRowActions(item: item, isVisible: isHovering)
            }
            .frame(minHeight: 34)
            if item.isPlaying { PlaybackProgressBar(playback: item.playback) }
        }
        .padding(16)
        .frame(minHeight: 184, alignment: .topLeading)
        .cardBackground()
        .onHover { isHovering = $0 }
    }
}

private struct MeetingLibraryText: View {
    let item: MeetingLibraryItem
    let lineLimit: Int

    var body: some View {
        let entry = item.entry
        VStack(alignment: .leading, spacing: 5) {
            Text(MeetingUIProjection.date(entry))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Color.csTitle)
            if !entry.segments.isEmpty {
                Text(MeetingUIProjection.preview(entry, names: item.names))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.csTitle.opacity(0.85))
                    .lineSpacing(3)
                    .lineLimit(lineLimit)
            }
            if let issue = MeetingUIProjection.issue(for: entry) {
                Text(issue).font(.system(size: 12)).foregroundStyle(Color.meetingDanger).lineLimit(2)
            }
            if let progress = MeetingUIProjection.progress(for: entry, stage: item.stage) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(progress)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Color.meetingSub)
            }
            Text(entry.provider.modelLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.meetingSub)
                .lineLimit(1)
        }
        .multilineTextAlignment(.leading)
    }
}

private struct MeetingLibraryDuration: View {
    let item: MeetingLibraryItem

    var body: some View {
        let total = MeetingUIProjection.duration(item.entry.durationSeconds)
        Text(
            item.isPlaying ? "\(MeetingUIProjection.duration(item.playback.elapsed)) / \(total)" : total
        )
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(item.isPlaying ? Color.meetingVoice : Color.meetingSub)
        .fixedSize()
    }
}

private struct MeetingPlayButton: View {
    let item: MeetingLibraryItem

    var body: some View {
        PlayGlyphButton(isPlaying: item.isPlaying) {
            item.isPlaying
                ? item.playback.stop() : item.playback.play(id: item.entry.id, urls: item.playbackURLs)
        }
    }
}

private struct MeetingLibraryRowActions: View {
    let item: MeetingLibraryItem
    let isVisible: Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 2) {
            if !item.entry.segments.isEmpty {
                CopyIconButton(systemName: "doc.on.doc") {
                    MeetingUIProjection.copy(item.entry.segments, names: item.names)
                }
                .help("Copy transcript")
                .accessibilityLabel("Copy transcript")
            }
            GhostIconButton(systemName: "trash", hoverTint: .csRed, action: item.delete)
                .help("Delete")
                .accessibilityLabel("Delete")
        }
        .focused($isFocused)
        .frame(width: 48, alignment: .trailing)
        .opacity(isVisible || isFocused ? 1 : 0.001)
    }
}

import AppKit
import SwiftUI
import VikyEngineCore

@MainActor
private final class ScrollActivityGate {
    private var lastScrollTime: Double = 0
    private var pendingHovers: [(id: UUID, apply: @MainActor () -> Void)] = []
    private var settleTimer: Timer?

    var isScrolling: Bool { CACurrentMediaTime() - lastScrollTime < 0.12 }

    deinit {
        MainActor.assumeIsolated {
            settleTimer?.invalidate()
        }
    }

    func noteScroll() {
        lastScrollTime = CACurrentMediaTime()
        rescheduleSettle()
    }

    func hoverChanged(id: UUID, hovered: Bool, apply: @escaping @MainActor () -> Void) {
        pendingHovers.removeAll { $0.id == id }
        if !hovered {
            return
        }
        if !isScrolling {
            apply()
        } else {
            pendingHovers.append((id, apply))
            rescheduleSettle()
        }
    }

    func cancel(id: UUID) {
        pendingHovers.removeAll { $0.id == id }
    }

    private func rescheduleSettle() {
        settleTimer?.invalidate()
        guard !pendingHovers.isEmpty else { return }
        let timer = Timer(timeInterval: 0.13, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isScrolling {
                    self.rescheduleSettle()
                    return
                }
                let pending = self.pendingHovers.last
                self.pendingHovers.removeAll()
                pending?.apply()
            }
        }
        settleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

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
    @State private var scrollGate = ScrollActivityGate()

    private var displayed: [MeetingEntry] { searchText.isEmpty ? entries : matches ?? entries }

    private var startError: String? {
        guard let message = coordinator?.startFailureMessage,
            !entries.contains(where: { $0.errorMessage == message })
        else { return nil }
        return message
    }

    var body: some View {
        MeetingStudioFrame { width in
            VStack(spacing: 0) {
                toolbar(inset: width.inset)
                RowDivider()
                notices(inset: width.inset)
                content(inset: width.inset)
            }
        }
        .pageTask(id: searchText) {
            guard !searchText.isEmpty else {
                matches = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            search()
        }
        .onChange(of: entries) { if matches != nil { search() } }
        .onPageHidden {
            if matches != nil { matches = nil }
        }
    }

    private func search() {
        matches = MeetingUIProjection.filtered(entries, query: searchText, names: speakerNames)
    }

    private func toolbar(inset: CGFloat) -> some View {
        HStack(spacing: 8) {
            EntryField(
                placeholder: "Search meetings",
                text: $searchText,
                leadingIcon: "magnifyingglass",
                width: 200,
                clearable: true
            )
            Spacer(minLength: 8)
            LibraryViewModeSwitcher(mode: $viewMode)
            ActionButton("", systemImage: "folder", action: actions.openFolder)
                .help("Open meetings folder in Finder")
                .accessibilityLabel("Open meetings folder in Finder")
            MeetingStartButton(coordinator: coordinator)
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 14)
    }

    @ViewBuilder private func notices(inset: CGFloat) -> some View {
        if let startError {
            MeetingNoticeRow(text: startError, details: [startError], inset: inset) {
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss error",
                    size: 26,
                    iconSize: 11,
                    tint: .danger
                ) {
                    coordinator?.dismissStartError()
                }
                .help("Dismiss")
            }
        }
        if let actionError = coordinator?.actionError {
            MeetingNoticeRow(text: actionError.message, details: [actionError.message], inset: inset) {
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss error",
                    size: 26,
                    iconSize: 11,
                    tint: .danger
                ) {
                    coordinator?.dismissActionError()
                }
                .help("Dismiss")
            }
        }
        if let issues = coordinator?.store.loadIssues, !issues.isEmpty {
            MeetingNoticeRow(
                text: issues.count == 1
                    ? "A saved meeting could not be read." : "\(issues.count) saved meetings could not be read.",
                details: issues.map(\.message), inset: inset
            ) {
                ActionButton("Show in Finder", systemImage: "folder", action: actions.openFolder)
            }
        }
        if let speakerModels, speakerModels.labelsNeedDownload(labelsEnabled: true) {
            MeetingSpeakerModelsNotice(models: speakerModels, inset: inset)
        }
    }

    @ViewBuilder private func content(inset: CGFloat) -> some View {
        if entries.isEmpty {
            LibraryEmptyState(icon: "person.2", title: "No Meetings", description: nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayed.isEmpty {
            LibraryEmptyState(
                icon: "magnifyingglass",
                title: "No Matching Meetings",
                description: "No matches for “\(searchText)”."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                switch viewMode {
                case .list:
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayed.enumerated()), id: \.element.id) { index, entry in
                            MeetingLibraryRow(item: item(entry), isFirst: index == 0, scrollGate: scrollGate)
                        }
                    }
                    .padding(.horizontal, inset - 8)
                    .padding(.vertical, 6)
                case .grid:
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: 12)], spacing: 12) {
                        ForEach(Array(displayed.enumerated()), id: \.element.id) { index, entry in
                            MeetingLibraryTile(item: item(entry), isFirst: index == 0, scrollGate: scrollGate)
                        }
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, 18)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { old, new in
                if abs(new - old) > 0.5 { scrollGate.noteScroll() }
            }
        }
    }

    private func item(_ entry: MeetingEntry) -> MeetingLibraryItem {
        let summaryDisplay: MeetingSummaryDisplay? = coordinator.flatMap { coordinator in
            MeetingSummaryDisplay.resolve(
                entry: entry,
                load: coordinator.store.summaries[entry.id],
                currentSourceHash: coordinator.summaries.currentSourceHash(for: entry),
                isRunning: coordinator.summaries.running.contains(entry.id),
                saveFailure: coordinator.summaries.saveFailures[entry.id]
            )
        }
        return MeetingLibraryItem(
            entry: entry,
            names: speakerNames,
            passProgress: coordinator?.enhancementProgress[entry.id],
            summaryDisplay: summaryDisplay,
            playback: playback,
            playbackURLs: playbackURLs(entry),
            actions: actions
        )
    }
}

private struct MeetingLibraryItem {
    let entry: MeetingEntry
    let names: [String: String]
    let passProgress: MeetingPassProgress?
    let summaryDisplay: MeetingSummaryDisplay?
    let playback: LibraryPlaybackController
    let playbackURLs: [URL]
    let actions: MeetingLibraryActions

    @MainActor var isPlaying: Bool { playback.playingID == entry.id }
    @MainActor var playbackError: String? {
        playback.playbackError?.id == entry.id ? playback.playbackError?.message : nil
    }

    var rowIssue: (text: String, isWarning: Bool)? {
        if let issue = MeetingUIProjection.issue(for: entry), issue != "\(MeetingFailure.title)." {
            return (issue, false)
        }
        if entry.enhancement == .awaitingModels {
            return ("Waiting for speaker models", true)
        }
        if case .failed = summaryDisplay {
            return ("Summary failed", false)
        }
        if summaryDisplay == .unreadable {
            return ("Summary couldn’t be read", false)
        }
        return nil
    }

    var tileIssue: (text: String, isWarning: Bool)? {
        if let issue = MeetingUIProjection.issue(for: entry) {
            return (issue, false)
        }
        if entry.enhancement == .awaitingModels {
            return ("Waiting for speaker models", true)
        }
        if case .failed = summaryDisplay {
            return ("Summary failed", false)
        }
        if summaryDisplay == .unreadable {
            return ("Summary couldn’t be read", false)
        }
        return nil
    }

    var progressText: String? {
        if let pass = MeetingUIProjection.progressDetail(for: entry, passProgress: passProgress) {
            return pass.text
        }
        if summaryDisplay == .running {
            return "Summarizing"
        }
        return nil
    }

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
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MeetingLibraryItem
    let isFirst: Bool
    let scrollGate: ScrollActivityGate
    @State private var isHovering = false

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 14 : 10
        let metadata = MeetingUIProjection.metadata(item.entry)
        VStack(alignment: .leading, spacing: 5) {
            Button(action: item.open) {
                excerpt
                    .textRole(.row)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerOnHover()
            .accessibilityHint("Open meeting from \(metadata)")
            .libraryControlID(
                isFirst ? "meeting-library-first-row" : "meeting-library-row-\(item.entry.id.uuidString)")
            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    Text(metadata)
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
                        .lineLimit(1)
                    if let issue = item.rowIssue {
                        Label(
                            issue.text,
                            systemImage: issue.isWarning
                                ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill"
                        )
                        .textRole(.caption)
                        .foregroundStyle(issue.isWarning ? .ink(.warning) : .ink(.danger))
                        .lineLimit(1)
                        .help(issue.text)
                        .layoutPriority(1)
                    }
                    if let progress = item.progressText {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(progress).lineLimit(1)
                        }
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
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
            .frame(minHeight: 30)
            if item.isPlaying { PlaybackProgressBar(playback: item.playback) }
            if let playbackError = item.playbackError {
                InlineStatus(.error, playbackError)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 9)
        .contentShape(Rectangle())
        .onHover { hovered in
            if !hovered {
                scrollGate.hoverChanged(id: item.entry.id, hovered: false) {}
                if isHovering { isHovering = false }
            } else {
                scrollGate.hoverChanged(id: item.entry.id, hovered: true) {
                    if !isHovering { isHovering = true }
                }
            }
        }
        .onDisappear {
            scrollGate.cancel(id: item.entry.id)
        }
        .background {
            if isHovering {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.id == .folio ? .fill(.card) : .fill(.well))
            }
        }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isHovering)
        .overlay(alignment: .bottom) { RowDivider().padding(.horizontal, 10) }
    }

    private var excerpt: Text {
        let opening = Array(item.entry.segments.prefix(2))
        guard let first = opening.first else {
            let empty =
                MeetingUIProjection.failure(for: item.entry) != nil
                ? MeetingFailure.title : "No speech was transcribed"
            return Text(empty).foregroundStyle(.ink(.faint))
        }
        let ordinals = MeetingUIProjection.speakerOrdinalMap(in: opening)
        let speaker = MeetingUIProjection.speakerLabel(for: first, names: item.names, ordinals: ordinals)
        let tail = opening.dropFirst().map { segment in
            let nextSpeaker = MeetingUIProjection.speakerLabel(for: segment, names: item.names, ordinals: ordinals)
            return nextSpeaker == speaker ? segment.text : "\(nextSpeaker): \(segment.text)"
        }
        let text = ([first.text] + tail).joined(separator: " ")
        return Text("\(Text(speaker).fontWeight(.semibold)) \(text)").foregroundStyle(.ink(.title))
    }
}

private struct MeetingLibraryTile: View {
    @Environment(\.theme) private var theme
    let item: MeetingLibraryItem
    let isFirst: Bool
    let scrollGate: ScrollActivityGate
    @State private var isHovering = false

    private var cornerRadius: CGFloat { theme.metrics.compactCardRadius }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            Button(action: item.open) {
                MeetingLibraryText(item: item, lineLimit: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerOnHover()
            .accessibilityHint("Open meeting from \(MeetingUIProjection.metadata(item.entry))")
            .libraryControlID(
                isFirst ? "meeting-library-first-row" : "meeting-library-tile-\(item.entry.id.uuidString)")
            HStack(spacing: 9) {
                if !item.playbackURLs.isEmpty { MeetingPlayButton(item: item) }
                MeetingLibraryDuration(item: item)
                Spacer(minLength: 4)
                MeetingLibraryRowActions(item: item, isVisible: isHovering)
            }
            .frame(minHeight: 34)
            if item.isPlaying { PlaybackProgressBar(playback: item.playback) }
            if let playbackError = item.playbackError {
                InlineStatus(.error, playbackError)
            }
        }
        .padding(16)
        .frame(minHeight: 184, alignment: .topLeading)
        .background { Surface(kind: .card, cornerRadius: cornerRadius) }
        .clipShape(shape)
        .onHover { hovered in
            if !hovered {
                scrollGate.hoverChanged(id: item.entry.id, hovered: false) {}
                if isHovering { isHovering = false }
            } else {
                scrollGate.hoverChanged(id: item.entry.id, hovered: true) {
                    if !isHovering { isHovering = true }
                }
            }
        }
        .onDisappear {
            scrollGate.cancel(id: item.entry.id)
        }
    }
}

private struct MeetingLibraryText: View {
    let item: MeetingLibraryItem
    let lineLimit: Int

    var body: some View {
        let entry = item.entry
        VStack(alignment: .leading, spacing: 5) {
            Text(MeetingUIProjection.date(entry))
                .textRole(.row)
                .fontWeight(.semibold)
                .foregroundStyle(.ink(.title))
            if !entry.segments.isEmpty {
                Text(MeetingUIProjection.preview(entry, names: item.names))
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
                    .lineSpacing(3)
                    .lineLimit(lineLimit)
            }
            if let issue = item.tileIssue {
                Label(
                    issue.text,
                    systemImage: issue.isWarning ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill"
                )
                .textRole(.caption)
                .foregroundStyle(issue.isWarning ? .ink(.warning) : .ink(.danger))
                .lineLimit(2)
            }
            if let progress = item.progressText {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(progress)
                }
                .textRole(.caption)
                .foregroundStyle(.ink(.faint))
            }
            Text(entry.provider.modelLabel)
                .textRole(.caption)
                .foregroundStyle(.ink(.faint))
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
        .textRole(.caption)
        .monospacedDigit()
        .foregroundStyle(item.isPlaying ? .ink(.accent) : .ink(.faint))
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
                CopyActionButton(accessibilityLabel: "Copy transcript") {
                    MeetingUIProjection.copy(item.entry.segments, names: item.names)
                }
                .help("Copy transcript")
            }
            IconButton(
                systemName: "trash",
                accessibilityLabel: "Delete meeting",
                size: 28,
                iconSize: 12,
                hoverTint: .danger,
                action: item.delete
            )
            .help("Delete")
        }
        .focused($isFocused)
        .frame(width: 60, alignment: .trailing)
        .opacity(isVisible || isFocused ? 1 : 0.001)
        .allowsHitTesting(isVisible || isFocused)
    }
}

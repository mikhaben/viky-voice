import AVFoundation
import AppKit
import SwiftUI

struct RecordingsListView: MainWindowPage {
    static var pane: Pane { .recordings }

    private struct LiveData: Equatable {
        let recordings: [RecordingEntry]
        let loadFailure: StoreLoadFailure?
        let recordingsRecovery: StoreFileRecovery?
        let retranscribingIDs: Set<UUID>
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager
    @Bindable var store: Store
    let appState: AppState
    var externalPlayback: LibraryPlaybackController? = nil
    var hooks: MainWindowPageHooks? = nil
    @State private var ownedPlayback = LibraryPlaybackController()
    @State private var feedHolder = PageDataFeedHolder<LiveData>()
    @State private var isPresentingSettings = false
    @State private var searchText: String
    @State private var expandedPartsIDs: Set<UUID>
    @AppStorage(SettingsKeys.recordingsViewMode) private var viewMode = SettingsDefaults.recordingsViewMode
    @State private var searchResults: [RecordingEntry]?

    init(
        store: Store,
        appState: AppState,
        externalPlayback: LibraryPlaybackController? = nil,
        hooks: MainWindowPageHooks? = nil,
        initialSearchText: String = "",
        initialExpandedPartsIDs: Set<UUID> = []
    ) {
        self.store = store
        self.appState = appState
        self.externalPlayback = externalPlayback
        self.hooks = hooks
        self._searchText = State(initialValue: initialSearchText)
        self._expandedPartsIDs = State(initialValue: initialExpandedPartsIDs)
        self._searchResults = State(
            initialValue: initialSearchText.isEmpty ? nil : Self.matching(store.recordings, initialSearchText)
        )
    }

    private var playback: LibraryPlaybackController { externalPlayback ?? ownedPlayback }
    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    private static func matching(_ recordings: [RecordingEntry], _ query: String) -> [RecordingEntry] {
        recordings.filter { recording in
            recording.transcript.localizedStandardContains(query)
                || (recording.transformedText?.localizedStandardContains(query) ?? false)
                || recording.provider.localizedStandardContains(query)
                || recording.model.localizedStandardContains(query)
        }
    }

    func handlePageShown() {}

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .recordings,
            hooks: hooks,
            read: {
                LiveData(
                    recordings: store.recordings,
                    loadFailure: store.loadFailure,
                    recordingsRecovery: store.recordingsRecovery,
                    retranscribingIDs: appState.retranscribingIDs
                )
            }
        )
        let live = feed.value
        let displayed = searchText.isEmpty ? live.recordings : (searchResults ?? live.recordings)
        LibraryPane(
            items: displayed,
            isStoreEmpty: live.recordings.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "waveform",
            emptyTitle: "No Recordings",
            emptyDescription: "Dictate something to see it here.",
            sectionLabel: "Recordings",
            toolbarTrailing: {
                ActionButton("", systemImage: "folder") { NSWorkspace.shared.open(Store.recordingsDirectory) }
                    .help("Open recordings folder in Finder")
                    .accessibilityLabel("Open recordings folder in Finder")
                ActionButton("Settings", systemImage: "gearshape") { isPresentingSettings = true }
                    .help("Retention & save location")
                    .popover(isPresented: $isPresentingSettings, arrowEdge: .bottom) {
                        RecordingsSettingsPopover(store: store)
                            .environment(\.theme, theme)
                            .environment(\.colorScheme, colorScheme)
                            .presentationBackground(theme.color(.menu, for: colorScheme))
                    }
            },
            listHeader: { EmptyView() },
            notice: {
                storeNotice(loadFailure: live.loadFailure, recovery: live.recordingsRecovery)
            },
            row: { recording in
                RecordingRow(
                    recording: recording,
                    playback: playback,
                    isRetranscribing: live.retranscribingIDs.contains(recording.id),
                    partsExpanded: Binding(
                        get: { expandedPartsIDs.contains(recording.id) },
                        set: { expanded in
                            if expanded {
                                expandedPartsIDs.insert(recording.id)
                            } else {
                                expandedPartsIDs.remove(recording.id)
                            }
                        }
                    ),
                    onCopyTranscript: { copy(recording.transcript) },
                    onCopyTransformed: recording.transformedText.map { text in { copy(text) } },
                    onDelete: {
                        if playback.playingID == recording.id { playback.stop() }
                        store.deleteRecording(recording)
                    },
                    onRetranscribe: { Task { await appState.retranscribe(recording.id) } },
                    onCopyPart: { copy($0) }
                )
            },
            card: { recording in
                RecordingCard(
                    recording: recording,
                    playback: playback,
                    isRetranscribing: live.retranscribingIDs.contains(recording.id),
                    partsExpanded: Binding(
                        get: { expandedPartsIDs.contains(recording.id) },
                        set: { expanded in
                            if expanded {
                                expandedPartsIDs.insert(recording.id)
                            } else {
                                expandedPartsIDs.remove(recording.id)
                            }
                        }
                    ),
                    onCopyTranscript: { copy(recording.transcript) },
                    onCopyTransformed: recording.transformedText.map { text in { copy(text) } },
                    onDelete: {
                        if playback.playingID == recording.id { playback.stop() }
                        store.deleteRecording(recording)
                    },
                    onRetranscribe: { Task { await appState.retranscribe(recording.id) } },
                    onCopyPart: { copy($0) }
                )
            }
        )
        .pageTask(id: searchText) {
            guard !searchText.isEmpty else {
                searchResults = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            searchResults = Self.matching(store.recordings, searchText)
        }
        .onChange(of: searchText) { _, newValue in
            activeWindowManager.setSavedSearchText(newValue, for: .recordings)
        }
        .onChange(of: expandedPartsIDs) { _, newValue in
            activeWindowManager.savedExpandedRecordingPartIDs = newValue
        }
        .onChange(of: live.recordings) { _, newValue in
            guard !searchText.isEmpty else { return }
            searchResults = Self.matching(newValue, searchText)
        }
        .onPageHidden {
            if !searchText.isEmpty { searchText = "" }
            if searchResults != nil { searchResults = nil }
            if !expandedPartsIDs.isEmpty { expandedPartsIDs = [] }
            if isPresentingSettings { isPresentingSettings = false }
            playback.stop()
            playback.clearError()
        }
        .onDisappear {
            if pageVisibility?.wasEverShown ?? true {
                playback.stop()
                playback.clearError()
            }
            feedHolder.stop()
        }
    }

    @ViewBuilder
    private func storeNotice(loadFailure: StoreLoadFailure?, recovery: StoreFileRecovery?) -> some View {
        if let failure = loadFailure {
            InlineStatus(
                .error,
                "\(failure.localizedDescription). New recordings won’t be saved until it is resolved.",
                actionTitle: "Show in Finder"
            ) {
                NSWorkspace.shared.open(Store.appSupportDirectory)
            }
        } else if let recovery {
            HStack(spacing: 8) {
                InlineStatus(
                    .warning,
                    "Saved recordings were \(recovery.reason) and backed up to \(recovery.backupName).",
                    actionTitle: "Show in Finder"
                ) {
                    NSWorkspace.shared.open(Store.appSupportDirectory)
                }
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss notice",
                    size: 28,
                    iconSize: 11
                ) {
                    store.dismissRecordingsRecovery()
                }
                .help("Dismiss")
                .libraryControlID("dismiss-recordings-recovery")
            }
        }
    }

    private func copy(_ text: String) {
        if let handler = hooks?.copyToClipboard {
            handler(text)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct RecordingsSettingsPopover: View {
    @Environment(\.theme) private var theme
    @Bindable var store: Store
    @AppStorage(SettingsKeys.maxRecordings) private var maxRecordings = SettingsDefaults.maxRecordings
    @AppStorage(SettingsKeys.deleteToTrash) private var deleteToTrash = SettingsDefaults.deleteToTrash
    @AppStorage(SettingsKeys.recordingsPath) private var recordingsPath = SettingsDefaults.recordingsPath
    @State private var isMovingFolder = false
    @State private var pathErrorMessage: String?
    @State private var moveCompleted = false

    private static let retentionOptions: [(String, Int)] = [
        ("Never delete", 0), ("Keep last 300", 300), ("Keep last 100", 100), ("Keep last 25", 25),
    ]

    private var currentFolder: URL { Store.recordingsDirectory }

    private var locationHint: String {
        let short = AppDataLocations.abbreviatedPath(currentFolder)
        return recordingsPath.isEmpty ? "Default path is \(short)" : short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Retention") {
                SettingRow("Keep recordings") {
                    SelectControl(options: Self.retentionOptions, selection: $maxRecordings, minWidth: 148)
                }
                RowDivider()
                SettingRow(
                    "Move deleted to Trash",
                    subtitle: "Includes retention cleanup and discarded takes; off deletes permanently"
                ) {
                    ThemeToggle(isOn: $deleteToTrash, label: "Move deleted to Trash")
                }
            }
            SettingsCard("Save Location") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingRow(currentFolder.lastPathComponent, subtitle: locationHint) {
                        HStack(spacing: 6) {
                            if !recordingsPath.isEmpty {
                                ActionButton("Reset") { moveRecordings(to: "") }
                                    .disabled(isMovingFolder)
                                    .help("Reset to default folder")
                            }
                            ActionButton("Choose…") { chooseFolder() }
                                .disabled(isMovingFolder)
                        }
                    }
                    .help(currentFolder.path)
                    if isMovingFolder {
                        InlineStatus(.working, "Moving recordings…")
                            .padding(.bottom, 8)
                    } else if let pathErrorMessage {
                        InlineStatus(.error, pathErrorMessage)
                            .padding(.bottom, 8)
                    } else if moveCompleted {
                        InlineStatus(.success, "Recordings folder updated.")
                            .padding(.bottom, 8)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 410)
        .background {
            if theme.id == .folio {
                ZStack {
                    Rectangle().fill(.fill(.menu))
                    PaperGrainOverlay(opacity: 0.72)
                }
            }
        }
        .onChange(of: maxRecordings) { _, _ in store.enforceRetention() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        moveRecordings(to: url.path)
    }

    private func moveRecordings(to path: String) {
        guard !isMovingFolder else { return }
        isMovingFolder = true
        pathErrorMessage = nil
        moveCompleted = false
        Task {
            defer { isMovingFolder = false }
            do {
                try await store.updateRecordingsPath(to: path)
                moveCompleted = true
            } catch {
                pathErrorMessage = error.localizedDescription
            }
        }
    }
}

private struct RecordingActionButtons: View {
    let recording: RecordingEntry
    let isRetranscribing: Bool
    let onCopyTranscript: () -> Void
    let onCopyTransformed: (() -> Void)?
    let onDelete: () -> Void
    let onRetranscribe: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if !recording.transcript.isEmpty {
                if let onCopyTransformed {
                    CopyChooserButton(onCopyTranscript: onCopyTranscript, onCopyTransformed: onCopyTransformed)
                } else {
                    CopyActionButton(accessibilityLabel: "Copy transcript", action: onCopyTranscript)
                        .help("Copy transcript")
                }
            }
            if isRetranscribing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("Retranscribing")
            } else {
                IconButton(
                    systemName: "arrow.clockwise",
                    accessibilityLabel: "Retranscribe",
                    size: 28,
                    iconSize: 12,
                    action: onRetranscribe
                )
                .help("Retranscribe")
            }
            IconButton(
                systemName: "trash",
                accessibilityLabel: "Delete recording",
                size: 28,
                iconSize: 12,
                hoverTint: .danger,
                action: onDelete
            )
            .help("Delete")
        }
    }
}

private struct RecordingTranscriptBlock: View {
    let recording: RecordingEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = recording.errorMessage, recording.transcript.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .iconRole(.inlineEmphasis)
                        .foregroundStyle(.ink(.danger))
                        .accessibilityHidden(true)
                    Text(error)
                        .textRole(.detail)
                        .foregroundStyle(.ink(.danger))
                        .lineLimit(4)
                }
            } else if recording.transcript.isEmpty {
                Text("No transcript")
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
            } else {
                Text(recording.transcript)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.title))
                    .lineLimit(recording.transformedText?.isEmpty == false ? 2 : 4)
                if let transformed = recording.transformedText, !transformed.isEmpty {
                    Text(transformed)
                        .textRole(.caption)
                        .foregroundStyle(.ink(.label))
                        .lineLimit(2)
                }
                if let error = recording.errorMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .iconRole(.badge)
                            .foregroundStyle(.ink(.danger))
                            .accessibilityHidden(true)
                        Text(error)
                            .textRole(.caption)
                            .foregroundStyle(.ink(.danger))
                            .lineLimit(2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecordingRow: View {
    let recording: RecordingEntry
    let playback: LibraryPlaybackController
    let isRetranscribing: Bool
    @Binding var partsExpanded: Bool
    let onCopyTranscript: () -> Void
    let onCopyTransformed: (() -> Void)?
    let onDelete: () -> Void
    let onRetranscribe: () -> Void
    let onCopyPart: (String) -> Void

    private static let metadataDateFormat: Date.FormatStyle = .dateTime.month().day().hour().minute()

    private var isPlaying: Bool { playback.playingID == recording.id }
    private var playbackError: String? {
        playback.playbackError?.id == recording.id ? playback.playbackError?.message : nil
    }
    private var metaLine: String {
        "\(recording.date.formatted(Self.metadataDateFormat)) · \(recording.provider) · \(recording.model)"
    }

    var body: some View {
        LibraryHistoryRowLayout(
            bodyContent: {
                LibraryHistoryTextBlock(metadata: metaLine, pushesMetadataToBottom: true) {
                    RecordingTranscriptBlock(recording: recording)
                } metadataTrailing: {
                    if let parts = recording.multipleParts {
                        DisclosureCountButton(
                            title: "\(parts.count) parts", subject: "parts", isExpanded: $partsExpanded)
                    }
                }
            },
            actions: {
                RecordingActionButtons(
                    recording: recording, isRetranscribing: isRetranscribing,
                    onCopyTranscript: onCopyTranscript, onCopyTransformed: onCopyTransformed,
                    onDelete: onDelete, onRetranscribe: onRetranscribe)
            },
            accessory: {
                HStack(alignment: .bottom, spacing: 6) {
                    DurationChip(seconds: recording.duration, elapsed: isPlaying ? playback.elapsed : nil)
                    PlayGlyphButton(isPlaying: isPlaying) {
                        isPlaying ? playback.stop() : playback.play(id: recording.id, urls: [recording.fileURL])
                    }
                }
            },
            progress: {
                if isPlaying { PlaybackProgressBar(playback: playback) }
                if let playbackError {
                    InlineStatus(.error, playbackError)
                }
                if partsExpanded, let parts = recording.multipleParts {
                    RecordingPartsList(parts: parts, lineLimit: 2, onCopy: onCopyPart)
                }
            }
        )
    }
}

private struct RecordingCard: View {
    let recording: RecordingEntry
    let playback: LibraryPlaybackController
    let isRetranscribing: Bool
    @Binding var partsExpanded: Bool
    let onCopyTranscript: () -> Void
    let onCopyTransformed: (() -> Void)?
    let onDelete: () -> Void
    let onRetranscribe: () -> Void
    let onCopyPart: (String) -> Void

    private static let metadataDateFormat: Date.FormatStyle = .dateTime.month().day().hour().minute()

    private var isPlaying: Bool { playback.playingID == recording.id }
    private var playbackError: String? {
        playback.playbackError?.id == recording.id ? playback.playbackError?.message : nil
    }
    private var metaLine: String {
        "\(recording.date.formatted(Self.metadataDateFormat)) · \(recording.provider) · \(recording.model)"
    }

    var body: some View {
        LibraryHistoryCardLayout(
            bodyContent: {
                LibraryHistoryTextBlock(metadata: metaLine) {
                    RecordingTranscriptBlock(recording: recording)
                    if let parts = recording.multipleParts {
                        DisclosureCountButton(
                            title: "\(parts.count) parts", subject: "parts", isExpanded: $partsExpanded)
                        if partsExpanded {
                            RecordingPartsList(
                                parts: parts, lineLimit: recording.transformedText?.isEmpty == false ? 2 : 4,
                                onCopy: onCopyPart)
                        }
                    }
                }
            },
            actions: {
                RecordingActionButtons(
                    recording: recording, isRetranscribing: isRetranscribing,
                    onCopyTranscript: onCopyTranscript, onCopyTransformed: onCopyTransformed,
                    onDelete: onDelete, onRetranscribe: onRetranscribe)
            },
            accessory: {
                HStack(alignment: .bottom, spacing: 6) {
                    PlayGlyphButton(isPlaying: isPlaying) {
                        isPlaying ? playback.stop() : playback.play(id: recording.id, urls: [recording.fileURL])
                    }
                    DurationChip(seconds: recording.duration, elapsed: isPlaying ? playback.elapsed : nil)
                }
            },
            progress: {
                if isPlaying { PlaybackProgressBar(playback: playback) }
                if let playbackError { InlineStatus(.error, playbackError) }
            }
        )
    }
}

extension RecordingEntry {
    fileprivate var multipleParts: [RecordingPart]? {
        guard let parts, parts.count > 1 else { return nil }
        return parts
    }
}

private struct RecordingPartsList: View {
    @Environment(\.theme) private var theme
    let parts: [RecordingPart]
    let lineLimit: Int
    let onCopy: (String) -> Void

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 12 : 9
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.element.index) { offset, part in
                if offset > 0 { RowDivider() }
                partRow(part)
            }
        }
        .background { Surface(kind: .well, cornerRadius: radius) }
        .clipShape(shape)
    }

    private func partRow(_ part: RecordingPart) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Part \(part.index + 1) · \(part.timeRange)")
                    .textRole(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.ink(.faint))
                    .lineLimit(1)
                if let reason = part.failureReason {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .iconRole(.badge)
                            .foregroundStyle(.ink(.danger))
                            .accessibilityHidden(true)
                        Text(reason)
                            .textRole(.caption)
                            .foregroundStyle(.ink(.danger))
                            .lineLimit(lineLimit)
                    }
                } else if part.silent {
                    Text("Silent")
                        .textRole(.caption)
                        .foregroundStyle(.ink(.faint))
                } else {
                    Text(part.text)
                        .textRole(.detail)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(lineLimit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if part.failureReason == nil, !part.silent, !part.text.isEmpty {
                CopyActionButton(accessibilityLabel: "Copy part") { onCopy(part.text) }
                    .help("Copy part")
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
    }
}

private struct CopyChooserButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let onCopyTranscript: () -> Void
    let onCopyTransformed: () -> Void
    @State private var open = false
    @State private var confirmed = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        IconButton(
            systemName: confirmed ? "checkmark" : "doc.on.doc",
            accessibilityLabel: confirmed ? "Copied" : "Copy options",
            size: 28,
            iconSize: 12,
            tint: confirmed ? .success : nil
        ) {
            open.toggle()
        }
        .help("Copy…")
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                CopyChooserRow(label: "Transcript", icon: "waveform") {
                    onCopyTranscript()
                    open = false
                    markConfirmed()
                }
                CopyChooserRow(label: "Transformed", icon: "wand.and.stars") {
                    onCopyTransformed()
                    open = false
                    markConfirmed()
                }
            }
            .padding(6)
            .frame(minWidth: 160)
            .background {
                if theme.id == .folio { PaperGrainOverlay(opacity: 0.72) }
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
            .presentationBackground(theme.color(.menu, for: colorScheme))
        }
        .onPageHidden {
            resetTask?.cancel()
            resetTask = nil
            if open { open = false }
            if confirmed { confirmed = false }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
            confirmed = false
        }
    }

    private func markConfirmed() {
        confirmed = true
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            confirmed = false
            resetTask = nil
        }
    }
}

private struct CopyChooserRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let icon: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.menuItemRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .iconRole(.menu)
                    .foregroundStyle(.ink(.accent))
                Text(label)
                    .textRole(.control)
                    .foregroundStyle(.ink(.title))
                Spacer(minLength: 10)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if hovering {
                    shape.fill(.fill(.controlHover))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
    }
}

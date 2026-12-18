import AVFoundation
import AppKit
import SwiftUI

struct RecordingsListView: View {
    @Bindable var store: Store
    let appState: AppState
    @State private var playback = LibraryPlaybackController()
    @State private var isPresentingSettings = false
    @State private var searchText = ""
    @AppStorage(SettingsKeys.recordingsViewMode) private var viewMode = SettingsDefaults.recordingsViewMode
    /// Debounced match against `searchText` (see the `.task(id:)` below). Ignored while
    /// `searchText` is empty — `displayedRecordings` reads `store.recordings` directly then, so
    /// there's no stale-results flash the moment a search is cleared.
    @State private var searchResults: [RecordingEntry] = []

    private var displayedRecordings: [RecordingEntry] {
        searchText.isEmpty ? store.recordings : searchResults
    }

    /// Case- and diacritic-insensitive transcript/transformed-text/provider/model match
    /// (`localizedStandardContains`, the same comparison Spotlight and Finder search use).
    private static func matching(_ recordings: [RecordingEntry], _ query: String) -> [RecordingEntry] {
        recordings.filter { recording in
            recording.transcript.localizedStandardContains(query)
                || (recording.transformedText?.localizedStandardContains(query) ?? false)
                || recording.provider.localizedStandardContains(query)
                || recording.model.localizedStandardContains(query)
        }
    }

    var body: some View {
        LibraryPane(
            items: displayedRecordings,
            isStoreEmpty: store.recordings.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "waveform",
            emptyTitle: "No Recordings",
            emptyDescription: "Dictate something to see it here.",
            sectionLabel: "Recordings",
            toolbarTrailing: {
                GlassButton("", systemImage: "folder") { NSWorkspace.shared.open(Store.recordingsDirectory) }
                    .help("Open recordings folder in Finder")
                GlassButton("Settings", systemImage: "gearshape") { isPresentingSettings = true }
                    .help("Retention & save location")
                    .popover(isPresented: $isPresentingSettings, arrowEdge: .bottom) {
                        RecordingsSettingsPopover(store: store)
                    }
            },
            listHeader: { EmptyView() },
            row: { recording in
                RecordingRow(
                    recording: recording,
                    playback: playback,
                    isRetranscribing: appState.retranscribingIDs.contains(recording.id),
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
                    isRetranscribing: appState.retranscribingIDs.contains(recording.id),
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
        // Debounces `searchResults` off the typing cadence: `.task(id:)` cancels and restarts on
        // every keystroke, so only a query the user paused on for ~200ms actually runs the filter
        // over the full (unbounded) recordings history.
        .task(id: searchText) {
            guard !searchText.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            searchResults = Self.matching(store.recordings, searchText)
        }
        // A recording added/deleted while a search is active must not wait out the debounce to
        // show up (or disappear) in the filtered list.
        .onChange(of: store.recordings) { _, newValue in
            guard !searchText.isEmpty else { return }
            searchResults = Self.matching(newValue, searchText)
        }
        .onDisappear { playback.stop() }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct RecordingsSettingsPopover: View {
    @Bindable var store: Store
    @AppStorage(SettingsKeys.maxRecordings) private var maxRecordings = SettingsDefaults.maxRecordings
    @AppStorage(SettingsKeys.deleteToTrash) private var deleteToTrash = SettingsDefaults.deleteToTrash
    @AppStorage(SettingsKeys.recordingsPath) private var recordingsPath = SettingsDefaults.recordingsPath
    @State private var pathErrorMessage: String?

    private static let retentionOptions: [(String, Int)] = [
        ("Never delete", 0), ("Keep last 300", 300), ("Keep last 100", 100), ("Keep last 25", 25),
    ]

    private var currentFolder: URL { Store.recordingsDirectory }

    /// "Default path is …" while on the default location; the chosen path once customized.
    /// Home-relative (`~/…`) so the hint stays readable at popover width.
    private var locationHint: String {
        let path = currentFolder.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let short = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        return recordingsPath.isEmpty ? "Default path is \(short)" : short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup("Retention") {
                SettingsRow("Keep recordings") {
                    PopupControl(options: Self.retentionOptions, selection: $maxRecordings)
                }
                GlassDivider()
                SettingsRow(
                    "Move deleted to Trash",
                    subtitle: "Includes retention cleanup and discarded takes; off deletes permanently"
                ) {
                    SettingsToggle(isOn: $deleteToTrash)
                }
            }
            SettingsGroup("Save Location") {
                SettingsRow(currentFolder.lastPathComponent, subtitle: locationHint) {
                    HStack(spacing: 6) {
                        if !recordingsPath.isEmpty {
                            GlassButton("Reset to Default") { moveRecordings(to: "") }
                        }
                        GlassButton("Choose…") { chooseFolder() }
                    }
                }
                .help(currentFolder.path)
            }
        }
        .padding(10)
        .frame(width: 340)
        .onChange(of: maxRecordings) { _, _ in store.enforceRetention() }
        .alert(
            "Couldn't move recordings",
            isPresented: Binding(
                get: { pathErrorMessage != nil },
                set: { if !$0 { pathErrorMessage = nil } }
            )
        ) {
            Button("OK") { pathErrorMessage = nil }
        } message: {
            Text(pathErrorMessage ?? "The recordings folder wasn't changed.")
        }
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
        Task {
            do {
                try await store.updateRecordingsPath(to: path)
            } catch {
                pathErrorMessage = error.localizedDescription
            }
        }
    }
}

/// Copy / retranscribe / delete(red) — the trailing action set shared by the Recordings row
/// and card. The retranscribe button flips to a spinner while a retranscribe is in flight.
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
                    CopyIconButton(systemName: "doc.on.doc", action: onCopyTranscript)
                        .help("Copy transcript")
                }
            }
            if isRetranscribing {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else {
                GhostIconButton(systemName: "arrow.clockwise", action: onRetranscribe)
                    .help("Retranscribe")
            }
            GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
                .help("Delete")
        }
    }
}

/// Recording content shared by both history layouts; the library shell supplies the row/card
/// geometry and optional playback accessory.
private struct RecordingTranscriptBlock: View {
    let recording: RecordingEntry

    var body: some View {
        Group {
            if let error = recording.errorMessage, recording.transcript.isEmpty {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csRed)
                    .lineLimit(4)
            } else {
                Text(recording.transcript)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csTitle)
                    .lineLimit(recording.transformedText?.isEmpty == false ? 2 : 4)
                if let transformed = recording.transformedText, !transformed.isEmpty {
                    Text(transformed)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.csLabel)
                        .lineLimit(2)
                }
                if let error = recording.errorMessage {
                    Text(error).font(.system(size: 10)).foregroundStyle(Color.csRed).lineLimit(2)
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
    let onCopyTranscript: () -> Void
    let onCopyTransformed: (() -> Void)?
    let onDelete: () -> Void
    let onRetranscribe: () -> Void
    let onCopyPart: (String) -> Void
    @State private var partsExpanded = false

    private var isPlaying: Bool { playback.playingID == recording.id }
    private var metaLine: String {
        "\(recording.date.formatted(.dateTime.month().day().hour().minute())) · \(recording.provider) · \(recording.model)"
    }

    var body: some View {
        LibraryHistoryRowLayout(
            bodyContent: {
                LibraryHistoryTextBlock(metadata: metaLine, pushesMetadataToBottom: true) {
                    RecordingTranscriptBlock(recording: recording)
                } metadataTrailing: {
                    if let parts = recording.multipleParts {
                        CountDisclosureButton(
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
                if partsExpanded, let parts = recording.multipleParts {
                    RecordingPartsList(parts: parts, lineLimit: 2, onCopy: onCopyPart)
                }
            })
    }
}

private struct RecordingCard: View {
    let recording: RecordingEntry
    let playback: LibraryPlaybackController
    let isRetranscribing: Bool
    let onCopyTranscript: () -> Void
    let onCopyTransformed: (() -> Void)?
    let onDelete: () -> Void
    let onRetranscribe: () -> Void
    let onCopyPart: (String) -> Void
    @State private var partsExpanded = false

    private var isPlaying: Bool { playback.playingID == recording.id }
    private var metaLine: String {
        "\(recording.date.formatted(.dateTime.month().day().hour().minute())) · \(recording.provider) · \(recording.model)"
    }

    var body: some View {
        LibraryHistoryCardLayout(
            bodyContent: {
                LibraryHistoryTextBlock(metadata: metaLine) {
                    RecordingTranscriptBlock(recording: recording)
                    if let parts = recording.multipleParts {
                        CountDisclosureButton(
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
            progress: { if isPlaying { PlaybackProgressBar(playback: playback) } })
    }
}

extension RecordingEntry {
    /// The parts of a take transcribed in more than one request; nil for every other recording, whose
    /// row stays unchanged.
    fileprivate var multipleParts: [RecordingPart]? {
        guard let parts, parts.count > 1 else { return nil }
        return parts
    }
}

/// A multi-part recording's parts as one inset group of connected sub-rows, in take order: each
/// headed by its number and time range, then its text (copyable), its failure reason in red, or a
/// dimmed "Silent".
private struct RecordingPartsList: View {
    let parts: [RecordingPart]
    /// The line limit the enclosing row or card gives its transcript.
    let lineLimit: Int
    let onCopy: (String) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.element.index) { offset, part in
                if offset > 0 { GlassDivider() }
                partRow(part)
            }
        }
        .background { shape.fill(Color.csWell) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.csBorder, lineWidth: 1) }
    }

    private func partRow(_ part: RecordingPart) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Part \(part.index + 1) · \(part.timeRange)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Color.csFaint)
                    .lineLimit(1)
                if let reason = part.failureReason {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.csRed)
                        .lineLimit(lineLimit)
                } else if part.silent {
                    Text("Silent")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.csFaint)
                } else {
                    Text(part.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.csTitle)
                        .lineLimit(lineLimit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if part.failureReason == nil, !part.silent, !part.text.isEmpty {
                CopyIconButton(systemName: "doc.on.doc") { onCopy(part.text) }
                    .help("Copy part")
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
    }
}

/// One copy anchor for rows carrying both texts: clicking opens a chooser popover above the
/// button (same popover pattern as GlassKit's `PopupControl`) instead of stacking two near-
/// identical copy icons in the row. The anchor flashes `CopyConfirmingButton`'s checkmark after
/// either choice.
private struct CopyChooserButton: View {
    let onCopyTranscript: () -> Void
    let onCopyTransformed: () -> Void
    @State private var open = false

    var body: some View {
        CopyConfirmingButton { isConfirming, trigger in
            GhostIconButton(
                systemName: isConfirming ? "checkmark" : "doc.on.doc",
                tint: isConfirming ? .csOk : nil
            ) {
                open.toggle()
            }
            .help("Copy…")
            .popover(isPresented: $open, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    // Same icons the sidebar uses for these concepts (Recordings / Transformations).
                    choiceRow("Transcript", icon: "waveform", action: onCopyTranscript, trigger: trigger)
                    choiceRow("Transformed", icon: "wand.and.stars", action: onCopyTransformed, trigger: trigger)
                }
                .padding(6)
                .frame(minWidth: 150)
            }
        }
    }

    private func choiceRow(_ label: String, icon: String, action: @escaping () -> Void, trigger: @escaping () -> Void)
        -> some View
    {
        Button {
            action()
            open = false
            trigger()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.csAccent)
                Text(label).font(.system(size: 12)).foregroundStyle(Color.csTitle)
                Spacer(minLength: 12)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassHoverHighlight(cornerRadius: 6)
        }
        .buttonStyle(.plain)
    }
}

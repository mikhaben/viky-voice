import SwiftUI

struct StorageSettingsSection: View {
    enum RemovalState: Equatable {
        case idle
        case removed
        case partialFailure([String])
    }

    private struct StorageLive: Equatable {
        let locations: [AppDataLocations.Location]
        let hasLoadedLocations: Bool
        let sizes: [String: Int64]
        let isMeasuring: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.hasLoadedLocations == rhs.hasLoadedLocations
                && lhs.sizes == rhs.sizes
                && lhs.isMeasuring == rhs.isMeasuring
                && lhs.locations.count == rhs.locations.count
                && zip(lhs.locations, rhs.locations).allSatisfy {
                    $0.id == $1.id && $0.url == $1.url && $0.isOwned == $1.isOwned
                }
        }
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageVisibility) private var pageVisibility
    let store: Store
    private let locationsStore: AppDataLocationsStore
    var removeAction: @MainActor () async -> AppDataLocations.RemovalResult

    @State private var isConfirmingRemoval = false
    @State private var isRemoving = false
    @State private var removalState: RemovalState = .idle
    @State private var feedHolder = PageDataFeedHolder<StorageLive>()

    init(
        store: Store,
        locationsStore: AppDataLocationsStore = .shared,
        removeAction: (@MainActor () async -> AppDataLocations.RemovalResult)? = nil
    ) {
        self.store = store
        self.locationsStore = locationsStore
        self.removeAction = removeAction ?? { await locationsStore.removeAllDataAsync() }
    }

    var body: some View {
        let live = feedHolder.resolve(
            visibility: pageVisibility,
            read: {
                StorageLive(
                    locations: locationsStore.locations,
                    hasLoadedLocations: locationsStore.hasLoadedLocations,
                    sizes: locationsStore.sizes,
                    isMeasuring: locationsStore.isMeasuring
                )
            }
        ).value
        let hasExternalRecordings = live.locations.contains { !$0.isOwned }
        SettingsCard("Storage") {
            if live.locations.isEmpty && !live.hasLoadedLocations {
                PlaceholderLocationRow(
                    name: "Downloaded Models",
                    detail: "Speech and text models and the on-device voices"
                )
                RowDivider()
                PlaceholderLocationRow(
                    name: "App Data",
                    detail: "History, transformations, snippets, cloned voices, debug logs"
                )
            } else {
                ForEach(Array(live.locations.enumerated()), id: \.element.id) { index, location in
                    if index > 0 { RowDivider() }
                    LocationRow(
                        location: location,
                        size: live.sizes[location.id],
                        isMeasuring: live.isMeasuring,
                        onReveal: { AppDataLocations.reveal(location.url) }
                    )
                }
            }
        }
        .pageTask {
            locationsStore.refreshSizes()
        }
        .onPageHidden {
            if isConfirmingRemoval { isConfirmingRemoval = false }
        }
        .onDisappear {
            feedHolder.stop()
        }
        .sheet(isPresented: $isConfirmingRemoval) {
            RemoveAllDataConfirmationSheet(
                hasExternalRecordings: hasExternalRecordings,
                onCancel: { isConfirmingRemoval = false },
                onConfirm: {
                    isConfirmingRemoval = false
                    performRemoval()
                }
            )
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
            .presentationBackground(.clear)
        }
        dangerZone
    }

    private func performRemoval() {
        guard !isRemoving else { return }
        isRemoving = true
        Task { @MainActor in
            defer { isRemoving = false }
            let result = await removeAction()
            APIKeyDraftStore.shared.clearAll()
            store.removeAllInMemory()
            if result.isComplete {
                removalState = .removed
                locationsStore.markRemoved()
            } else {
                removalState = .partialFailure(result.allFailures)
                locationsStore.refreshSizes()
            }
        }
    }

    private var dangerZone: some View {
        SettingsCard("Danger Zone") {
            switch removalState {
            case .idle:
                SettingRow("Remove all data") {
                    ActionButton("Remove All Data…", role: .destructive) {
                        isConfirmingRemoval = true
                    }
                }
            case .removed:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Data removed")
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                    Text(
                        "Your files are in the Trash — empty it to reclaim the space, or put them back if this was a mistake. Settings and API keys are gone. Quit the app and drag it to the Trash to finish uninstalling."
                    )
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .partialFailure(let failures):
                VStack(alignment: .leading, spacing: 2) {
                    SettingRow("Remove all data", compactBottom: true) {
                        ActionButton("Remove All Data…", role: .destructive) {
                            isConfirmingRemoval = true
                        }
                    }
                    InlineStatus(
                        .error,
                        "Could not remove \(failures.joined(separator: ", ")). Use Reveal in Storage above to remove remaining files, or try again."
                    )
                    .padding(.bottom, 10)
                }
            }
        }
    }
}

struct RemoveAllDataConfirmationSheet: View {
    let hasExternalRecordings: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ModalSheet(title: "Remove all Viky Voice data?", width: 460) {
            VStack(alignment: .leading, spacing: 14) {
                breakdownGroup(
                    heading: "Moved to the Trash — recoverable until you empty it",
                    items: [
                        "Downloaded speech, text and voice models",
                        "Dictation history, transformations, snippets and cloned voices",
                    ]
                )
                RowDivider()
                breakdownGroup(
                    heading: "Deleted outright — cannot be recovered",
                    items: [
                        "Every setting, back to first-run defaults",
                        "API keys and the MCP token in your Keychain",
                    ],
                    isDanger: true
                )
                RowDivider()
                breakdownGroup(
                    heading: "Left in place",
                    items: leftInPlaceItems
                )
            }
        } footer: {
            ActionButton("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            ActionButton("Remove", role: .destructive, action: onConfirm)
        }
    }

    private var leftInPlaceItems: [String] {
        var items = ["The Viky Voice app itself — quit and drag it to the Trash to uninstall"]
        if hasExternalRecordings {
            items.append("Recordings stored in the folder you chose")
        } else {
            items.append("Any recordings stored in a custom folder you chose")
        }
        return items
    }

    private func breakdownGroup(heading: String, items: [String], isDanger: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(heading)
                .textRole(.control)
                .foregroundStyle(isDanger ? .ink(.danger) : .ink(.title))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•")
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                        Text(item)
                            .textRole(.detail)
                            .foregroundStyle(.ink(.label))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct PlaceholderLocationRow: View {
    @Environment(\.theme) private var theme
    let name: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .textRole(.row)
                    .foregroundStyle(.ink(.title))
                Text(detail)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("…")
                .textRole(.mono)
                .foregroundStyle(.ink(.label))
            ActionButton("Reveal") {}
                .disabled(true)
        }
        .padding(.vertical, theme.metrics.rowVerticalPadding)
        .frame(minHeight: theme.metrics.rowMinHeight)
    }
}

private struct LocationRow: View {
    @Environment(\.theme) private var theme
    let location: AppDataLocations.Location
    let size: Int64?
    let isMeasuring: Bool
    let onReveal: () -> Void

    private var sizeText: String {
        guard let size else { return isMeasuring ? "…" : "—" }
        return size == 0 ? "Empty" : size.formatted(.byteCount(style: .file))
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(location.name)
                    .textRole(.row)
                    .foregroundStyle(.ink(.title))
                Text(location.detail)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(sizeText)
                .textRole(.mono)
                .foregroundStyle(.ink(.label))
                .help(location.url.path)
            ActionButton("Reveal", action: onReveal)
        }
        .padding(.vertical, theme.metrics.rowVerticalPadding)
        .frame(minHeight: theme.metrics.rowMinHeight)
    }
}

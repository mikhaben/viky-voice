import SwiftUI

struct ModelDownloadRow<Details: View, Trailing: View>: View {
    @Environment(\.theme) private var theme

    struct Selection {
        let isSelected: Bool
        let isEnabled: Bool
        let action: () -> Void
    }

    struct Badge {
        let text: String
        let help: String
    }

    let title: String
    let badge: Badge?
    let selection: Selection?
    let progress: Double?
    let errorMessage: String?
    let onRetry: (() -> Void)?
    let details: Details
    let trailing: Trailing

    init(
        title: String,
        badge: Badge? = nil,
        selection: Selection? = nil,
        progress: Double?,
        errorMessage: String?,
        onRetry: (() -> Void)? = nil,
        @ViewBuilder details: () -> Details,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.badge = badge
        self.selection = selection
        self.progress = progress
        self.errorMessage = errorMessage
        self.onRetry = onRetry
        self.details = details()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let selection {
                    SelectionRadioControl(
                        isSelected: selection.isSelected,
                        label: "Select \(title)",
                        action: selection.action
                    )
                    .disabled(!selection.isEnabled)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .textRole(.row)
                            .foregroundStyle(.ink(.title))
                        if let badge {
                            Text(badge.text)
                                .textRole(.caption)
                                .foregroundStyle(.ink(.accent))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: theme.metrics.badgeRadius, style: .continuous)
                                        .fill(.fill(.badgeFill))
                                )
                                .help(badge.help)
                        }
                    }
                    details
                    if let progress {
                        DownloadProgressLine(progress: progress)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.top, theme.metrics.rowVerticalPadding)
            .padding(.bottom, errorMessage == nil ? theme.metrics.rowVerticalPadding : 5)

            if let errorMessage {
                InlineStatus(
                    .error,
                    errorMessage,
                    actionTitle: onRetry != nil ? "Retry" : nil,
                    action: onRetry
                )
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model-row-\(title)")
    }
}

extension ModelDownloadRow where Trailing == DownloadStateControl {
    init(
        title: String,
        isDownloaded: Bool,
        progress: Double?,
        errorMessage: String?,
        onDownload: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onCancel: (() -> Void)? = nil,
        deleteBlockedReason: String? = nil,
        isRemoving: Bool = false,
        isScanning: Bool = false,
        @ViewBuilder details: () -> Details
    ) {
        self.init(
            title: title, progress: progress, errorMessage: errorMessage, onRetry: onDownload, details: details
        ) {
            DownloadStateControl(
                progress: progress,
                isDownloaded: isDownloaded,
                onDownload: onDownload,
                onDelete: onDelete,
                onCancel: onCancel,
                deleteBlockedReason: deleteBlockedReason,
                isRemoving: isRemoving,
                isScanning: isScanning
            )
        }
    }
}

struct LocalModelMetaLine: View {
    let model: LocalModelStore.LocalModel

    private var prefix: String {
        [model.sizeLabel.isEmpty ? nil : model.sizeLabel, model.speed]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 5) {
            if !prefix.isEmpty { Text(prefix) }
            if let languages = model.languages {
                if !prefix.isEmpty { Text("·") }
                Text(languages.summary)
                    .help(languages.tooltip)
            }
        }
        .textRole(.detail)
        .foregroundStyle(.ink(.faint))
    }
}

extension EnvironmentValues {
    @Entry var localTextModelStore: LocalTextModelStore?
}

struct LocalTextModelRow: View {
    let modelID: String
    @Environment(\.localTextModelStore) private var injectedStore
    @State private var isRemoving = false
    @State private var scanSettled = false

    private var store: LocalTextModelStore { injectedStore ?? .shared }

    var body: some View {
        if let model = LocalTextModelCatalog.model(id: modelID) {
            let installed = store.isInstalled(model.id)
            ModelDownloadRow(
                title: model.displayName,
                isDownloaded: installed,
                progress: store.progress(model.id),
                errorMessage: store.error(model.id),
                onDownload: { Task { await store.download(model.id) } },
                onDelete: {
                    Task {
                        isRemoving = true
                        defer { isRemoving = false }
                        await store.delete(model.id)
                    }
                },
                onCancel: { store.cancelDownload(model.id) },
                deleteBlockedReason: store.isClaimed(model.id) ? LocalTextModelStore.inUseReason : nil,
                isRemoving: isRemoving || store.isRemoving(model.id),
                isScanning: !scanSettled && !installed,
                details: {
                    Text(DiskSpace.format(model.byteCount))
                        .textRole(.detail)
                        .foregroundStyle(.ink(.faint))
                }
            )
            .pageTask(id: modelID) {
                scanSettled = false
                await store.whenScanned()
                scanSettled = true
            }
        }
    }
}

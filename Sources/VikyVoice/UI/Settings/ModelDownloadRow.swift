import SwiftUI

struct ModelDownloadRow<Details: View, Trailing: View>: View {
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
    let details: Details
    let trailing: Trailing

    init(
        title: String, badge: Badge? = nil, selection: Selection? = nil, progress: Double?,
        errorMessage: String?, @ViewBuilder details: () -> Details, @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.badge = badge
        self.selection = selection
        self.progress = progress
        self.errorMessage = errorMessage
        self.details = details()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let selection {
                SelectionRadio(
                    isSelected: selection.isSelected, isEnabled: selection.isEnabled, action: selection.action)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                    if let badge {
                        Text(badge.text)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.csLabel)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.csWell))
                            .help(badge.help)
                    }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csRed)
                } else {
                    details
                }
                if let progress { DownloadProgressLine(progress: progress) }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }
}

extension ModelDownloadRow where Trailing == DownloadStateControl {
    init(
        title: String, isDownloaded: Bool, progress: Double?, errorMessage: String?,
        onDownload: @escaping () -> Void, onDelete: @escaping () -> Void, onCancel: (() -> Void)? = nil,
        deleteBlockedReason: String? = nil, @ViewBuilder details: () -> Details
    ) {
        self.init(title: title, progress: progress, errorMessage: errorMessage, details: details) {
            DownloadStateControl(
                progress: progress, isDownloaded: isDownloaded, onDownload: onDownload,
                onDelete: onDelete, onCancel: onCancel, deleteBlockedReason: deleteBlockedReason)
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
        .font(.system(size: 10.5))
        .foregroundStyle(Color.csFaint)
    }
}

extension EnvironmentValues {
    @Entry var localTextModelStore: LocalTextModelStore?
}

struct LocalTextModelRow: View {
    let modelID: String
    @Environment(\.localTextModelStore) private var injectedStore

    private var store: LocalTextModelStore { injectedStore ?? .shared }

    var body: some View {
        if let model = LocalTextModelCatalog.model(id: modelID) {
            ModelDownloadRow(
                title: model.displayName,
                isDownloaded: store.isInstalled(model.id),
                progress: store.progress(model.id),
                errorMessage: store.error(model.id),
                onDownload: { Task { await store.download(model.id) } },
                onDelete: { Task { await store.delete(model.id) } },
                onCancel: { store.cancelDownload(model.id) },
                deleteBlockedReason: store.isClaimed(model.id) ? LocalTextModelStore.inUseReason : nil,
                details: {
                    Text(DiskSpace.format(model.byteCount))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csFaint)
                })
        }
    }
}

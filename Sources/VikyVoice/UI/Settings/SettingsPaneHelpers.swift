import SwiftUI

@MainActor @ViewBuilder
func modelPickerRow(options: [STTModelOption], selection: Binding<String>) -> some View {
    RowDivider()
    SettingRow("Model", subtitle: options.first { $0.id == selection.wrappedValue }?.note) {
        SelectControl(options: options.map { ($0.displayName, $0.id) }, selection: selection)
    }
}

@MainActor @ViewBuilder
func customCapableModelRow(
    options: [STTModelOption],
    selection: Binding<String>,
    customHint: String
) -> some View {
    let sentinel = TranscriptionCatalog.customModelSentinel
    let isCustom = !options.contains { $0.id == selection.wrappedValue }
    let picker = CustomSentinelPicker(value: selection, isCustom: isCustom, sentinel: sentinel, storage: .shared)
    RowDivider()
    SettingRow("Model", subtitle: options.first { $0.id == selection.wrappedValue }?.note) {
        SelectControl(
            options: options.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)],
            selection: picker.popup
        )
    }
    if isCustom {
        RowDivider()
        SettingRow("Custom model id", subtitle: customHint) {
            EntryField(placeholder: "provider/model", text: picker.field, width: 220)
        }
    }
}

struct HintedTextArea: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var label: String?
    let hint: String
    var placeholder: String?
    @Binding var text: String
    @State private var isFocused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: theme.metrics.contentGap) {
            VStack(alignment: .leading, spacing: 4) {
                if let label { SectionHeading(text: label) }
                HelperText(hint)
                    .padding(.leading, label == nil ? 0 : 4)
            }
            PlainTextEditor(text: $text, onFocusChange: { isFocused = $0 })
                .padding(10)
                .frame(minHeight: 96)
                .background { Surface(kind: .card) }
                .clipShape(shape)
                .overlay {
                    if isFocused {
                        shape.strokeBorder(.fill(.focusRing), lineWidth: 2)
                    }
                }
                .overlay(alignment: .topLeading) {
                    textEditorPlaceholder(placeholder, isEmpty: text.isEmpty, padding: 10)
                }
                .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isFocused)
        }
    }
}

@MainActor
@ViewBuilder
func textEditorPlaceholder(_ placeholder: String?, isEmpty: Bool, padding: CGFloat = 8) -> some View {
    if let placeholder, isEmpty {
        Text(placeholder)
            .textRole(.detail)
            .foregroundStyle(.ink(.faint))
            .padding(.leading, padding + 5)
            .padding(.top, padding)
            .allowsHitTesting(false)
    }
}

struct DownloadStateControl: View {
    let progress: Double?
    let isDownloaded: Bool
    let onDownload: () -> Void
    let onDelete: () -> Void
    var onCancel: (() -> Void)?
    var deleteBlockedReason: String?
    var isRemoving = false
    var isScanning = false

    var body: some View {
        if isRemoving {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Removing…")
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Removing download")
        } else if progress != nil {
            if let onCancel {
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Cancel download",
                    hoverTint: .danger,
                    action: onCancel
                )
                .help("Cancel the download")
            }
        } else if isDownloaded {
            IconButton(
                systemName: "trash",
                accessibilityLabel: "Delete download",
                hoverTint: .danger,
                action: onDelete
            )
            .disabled(deleteBlockedReason != nil)
            .help(deleteBlockedReason ?? "Delete the download")
        } else if isScanning {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Checking model")
        } else {
            ActionButton("Download", action: onDownload)
        }
    }
}

struct DownloadProgressLine: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: Double

    private var clamped: Double { min(1, max(0, progress)) }

    private var statusLabel: String {
        if clamped <= 0.001 { return "Preparing…" }
        if clamped >= 0.999 { return "Verifying…" }
        return "\(Int(clamped * 100))%"
    }

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill(.well))
                    Capsule().fill(.fill(.accentFill))
                        .frame(width: max(4, geo.size.width * clamped))
                }
            }
            .frame(height: 5)
            Text(statusLabel)
                .textRole(.mono)
                .foregroundStyle(.ink(.label))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 38, alignment: .trailing)
        }
        .padding(.top, 3)
        .animation(theme.motion.animation(.reveal, reduceMotion: reduceMotion), value: clamped)
    }
}

func isPlaintextRemoteEndpoint(_ raw: String) -> Bool {
    guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
        url.scheme?.lowercased() == "http",
        let host = url.host
    else { return false }
    return !["127.0.0.1", "::1", "localhost"].contains(host.lowercased())
}

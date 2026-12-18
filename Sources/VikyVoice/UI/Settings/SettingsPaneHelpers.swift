import SwiftUI

// Cross-pane building blocks for the settings panes (see `Pane`). Each pane is a standalone detail
// view selected from the unified window's sidebar; these are the helpers more than one pane shares.
// Composed from GlassKit's `SettingsGroup`/`SettingsRow`/`SettingsToggle`/`PopupControl`/
// `GlassTextField` grouped cards.

/// The root of every settings pane: the standard inter-section gap. Horizontal/scroll padding is
/// owned by the host (MainWindowView), so this adds NONE — do not nest it or add scrolling.
struct SettingsPane<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionGap) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Groups multiple views that form ONE logical section (e.g. a card + its footnote, or a group +
/// an editor) at the tighter `contentGap`, so they read as one block within the pane's section gap.
struct SettingsSection<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.contentGap) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor @ViewBuilder
func permissionControl(
    granted: Bool, grant: @escaping @MainActor () -> Void, openSettings: @escaping @MainActor () -> Void
) -> some View {
    if granted {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 14))
            .foregroundStyle(Color.csAccent)
    } else {
        HStack(spacing: 5) {
            GlassButton("Grant…", action: grant)
            GhostIconButton(systemName: "gearshape", action: openSettings)
                .help("Open System Settings")
        }
    }
}

/// The divider + "Model" row shared by any provider whose picklist is a plain `STTModelOption`
/// catalog (`TranscriptionCatalog`/`TTSCatalog`) — the option's `note` becomes the row's subtitle,
/// its `id` drives `selection`.
@MainActor @ViewBuilder
func modelPickerRow(options: [STTModelOption], selection: Binding<String>) -> some View {
    GlassDivider()
    SettingsRow("Model", subtitle: options.first { $0.id == selection.wrappedValue }?.note) {
        PopupControl(options: options.map { ($0.displayName, $0.id) }, selection: selection)
    }
}

/// A model picker with a free-text "Custom…" escape hatch, for providers whose roster drifts
/// (OpenRouter). Mirrors the transformation editor: `selection` holds the actual id — a value
/// outside `options` is treated as custom, showing a text field bound straight to `selection`.
@MainActor @ViewBuilder
func customCapableModelRow(
    options: [STTModelOption], selection: Binding<String>, customHint: String
) -> some View {
    let sentinel = TranscriptionCatalog.customModelSentinel
    let isCustom = !options.contains { $0.id == selection.wrappedValue }
    let picker = CustomSentinelPicker(value: selection, isCustom: isCustom, sentinel: sentinel, storage: .shared)
    GlassDivider()
    SettingsRow("Model", subtitle: options.first { $0.id == selection.wrappedValue }?.note) {
        PopupControl(
            options: options.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)], selection: picker.popup)
    }
    if isCustom {
        GlassDivider()
        SettingsRow("Custom model id", subtitle: customHint) {
            GlassTextField(placeholder: "provider/model", text: picker.field)
        }
    }
}

/// Eyebrow label → hint → multi-line editor: the shared layout of the Context and Vocabulary
/// fields. Caption-to-content spacing mirrors `SettingsGroup`; the hint hugs its label.
struct HintedTextArea: View {
    /// Omit under a section that already names the field (e.g. inside a `SettingsGroup("Context")`),
    /// so the block shows just its hint and editor without a redundant eyebrow.
    var label: String? = nil
    let hint: String
    /// Greyed example shown inside the empty editor to model what to type. Optional — `PlainTextEditor`
    /// has no native placeholder, so it's an overlay that clears the moment the field has content.
    var placeholder: String? = nil
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.contentGap) {
            VStack(alignment: .leading, spacing: SettingsMetrics.labelHintGap) {
                if let label { EyebrowCaption(text: label) }
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PlainTextEditor(text: $text)
                .padding(8)
                .frame(minHeight: 90)
                .cardBackground()
                .overlay(alignment: .topLeading) { textEditorPlaceholder(placeholder, isEmpty: text.isEmpty) }
        }
    }
}

/// The shared empty-state overlay for a padded `PlainTextEditor` (matches the `.padding(8)` + the
/// text view's 5 pt line-fragment padding and zero container inset, so the example sits on the
/// first line where typing begins).
@ViewBuilder
func textEditorPlaceholder(_ placeholder: String?, isEmpty: Bool) -> some View {
    if let placeholder, isEmpty {
        Text(placeholder)
            .font(.system(size: 12.5))
            .foregroundStyle(Color.csFaint)
            .padding(.leading, 13)
            .padding(.top, 8)
            .allowsHitTesting(false)
    }
}

/// The trailing control shared by every downloadable-model row: a cancel button while a download
/// runs, a delete button once downloaded, a Download button otherwise. Progress itself is a
/// full-width `DownloadProgressLine` under the row's text, so the counting-up percentage never
/// squeezes the row's right edge. Rows that need an extra affordance (a custom Hugging Face model,
/// deletable before download) layer it at the call site.
///
/// `onCancel` is optional only so a caller with nothing to cancel can omit it; every real download
/// site passes one. Both vendors propagate Swift task cancellation to the underlying
/// `URLSessionDownloadTask`, so stopping a 2 GB fetch genuinely stops it.
struct DownloadStateControl: View {
    let progress: Double?
    let isDownloaded: Bool
    let onDownload: () -> Void
    let onDelete: () -> Void
    var onCancel: (() -> Void)?
    var deleteBlockedReason: String?

    var body: some View {
        if progress != nil {
            if let onCancel {
                GhostIconButton(systemName: "xmark", hoverTint: .csRed, action: onCancel)
                    .help("Cancel the download")
                    .accessibilityLabel("Cancel download")
            }
        } else if isDownloaded {
            GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
                .disabled(deleteBlockedReason != nil)
                .opacity(deleteBlockedReason == nil ? 1 : 0.35)
                .help(deleteBlockedReason ?? "Delete the download")
                .accessibilityLabel("Delete download")
        } else {
            GlassButton("Download", action: onDownload)
        }
    }
}

/// The download readout: a full-width violet fill with the percentage inline at its right end.
/// Belongs at the foot of a row's text column, so the bar spans the same width as the title and
/// blurb above it rather than competing for the trailing slot.
///
/// The capsule pair is deliberately the same 4 pt geometry as the Recordings pane's playback bar —
/// "something is running along this line" should read identically wherever it appears. The
/// percentage reserves a fixed width so the bar doesn't re-measure on every tick, and the fill
/// keeps a minimum sliver so a download that has only just started still looks started.
struct DownloadProgressLine: View {
    let progress: Double

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.csWell)
                    Capsule().fill(Color.csVoice)
                        .frame(width: max(3, geo.size.width * min(1, max(0, progress))))
                }
            }
            .frame(height: 4)
            Text("\(Int(progress * 100))%")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.csLabel)
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.top, 3)
        .animation(.linear(duration: 0.2), value: progress)
    }
}

/// True when `url` rides plaintext http to a non-loopback host — audio and the bearer key
/// leave this machine unencrypted. Loopback and https are exempt.
func isPlaintextRemoteEndpoint(_ raw: String) -> Bool {
    guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
        url.scheme?.lowercased() == "http",
        let host = url.host
    else { return false }
    return !["127.0.0.1", "::1", "localhost"].contains(host.lowercased())
}

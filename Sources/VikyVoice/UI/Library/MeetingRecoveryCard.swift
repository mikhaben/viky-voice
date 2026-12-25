import AppKit
import SwiftUI
import VikyEngineCore

struct MeetingGlassIconButton: View {
    let systemImage: String
    let label: String
    var foreground: InkRole?
    var hoverTint: InkRole?
    let action: () -> Void

    var body: some View {
        IconButton(
            systemName: systemImage,
            accessibilityLabel: label,
            filled: true,
            size: 32,
            iconSize: 12,
            tint: foreground,
            hoverTint: hoverTint,
            action: action
        )
        .help(label)
    }
}

struct MeetingCopyErrorButton: View {
    let details: [String]
    @State private var copiedCount = 0

    var body: some View {
        MeetingGlassIconButton(
            systemImage: copiedCount > 0 ? "checkmark" : "doc.on.doc",
            label: copiedCount > 0 ? "Copied error" : "Copy error",
            foreground: copiedCount > 0 ? .success : nil
        ) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.setString(details.joined(separator: "\n"), forType: .string) {
                copiedCount += 1
            }
        }
        .pageTask(id: copiedCount) {
            guard copiedCount > 0 else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            copiedCount = 0
        }
        .onPageHidden {
            if copiedCount > 0 { copiedCount = 0 }
        }
        .onDisappear {
            if copiedCount > 0 { copiedCount = 0 }
        }
    }
}

struct MeetingRecoveryCard<Actions: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let entry: MeetingEntry
    let title: String
    let message: String?
    let details: [String]
    @ViewBuilder let actions: () -> Actions

    private var cornerRadius: CGFloat { theme.metrics.compactCardRadius }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .iconRole(.row)
                        .foregroundStyle(.ink(.danger))
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(title)
                        .textRole(.row)
                        .fontWeight(.semibold)
                        .foregroundStyle(.ink(.title))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions()
                if !details.isEmpty { MeetingCopyErrorButton(details: details) }
            }
            if let message {
                Text(message)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 24)
            }
            if !details.isEmpty { MeetingErrorDetails(details: details).padding(.leading, 24) }
            if entry.hasRecoveryAudio, entry.hasMicrophoneAudio || entry.hasSystemAudio {
                RowDivider().padding(.top, 4)
                if entry.hasMicrophoneAudio {
                    track(.microphone, "Microphone", icon: "mic", tint: theme.color(.accent, for: colorScheme))
                }
                if entry.hasSystemAudio {
                    track(
                        .system,
                        "Mac audio",
                        icon: "desktopcomputer",
                        tint: MeetingSpeakerPalette.systemSourceColor(theme: theme, scheme: colorScheme)
                    )
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Surface(kind: .card, cornerRadius: cornerRadius) }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
    }

    private func track(_ source: MeetingAudioSource, _ name: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .iconRole(.control)
                .foregroundStyle(tint)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(name).fontWeight(.semibold)
            Spacer()
            Text(entry.segments.contains { $0.source == source } ? "Audio saved · Some text" : "Audio saved · No text")
        }
        .textRole(.caption)
        .foregroundStyle(.ink(.faint))
        .accessibilityElement(children: .combine)
    }
}

struct MeetingRetryButton: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?
    let onRetry: () -> Void
    let onRetryOnDevice: (MeetingProviderSnapshot) -> Void
    @AppStorage(SettingsKeys.meetingPreferLocalRetry) private var preferLocalRetry =
        SettingsDefaults.meetingPreferLocalRetry
    @State private var showConfirmation = false
    @State private var offeredProvider: MeetingProviderSnapshot?

    private var canRetry: Bool { coordinator?.canRetry(entry: entry) ?? true }
    private var blockedByPass: Bool { coordinator?.enhancementProgress[entry.id] != nil }

    var body: some View {
        ActionButton("Retry retained audio", systemImage: "arrow.clockwise") {
            offeredProvider = coordinator?.onDeviceRetryProvider(for: entry)
            showConfirmation = true
        }
        .fixedSize()
        .disabled(!canRetry)
        .help(blockedByPass ? "Wait for processing to finish before retrying." : "Retry retained audio")
        .confirmationDialog("Retry retained audio?", isPresented: $showConfirmation, titleVisibility: .visible) {
            if preferLocalRetry, let offeredProvider {
                onDeviceButton(offeredProvider).keyboardShortcut(.defaultAction)
                originalButton
            } else {
                originalButton.keyboardShortcut(.defaultAction)
                if let offeredProvider { onDeviceButton(offeredProvider) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(entry.retryConfirmationMessage(onDeviceProvider: offeredProvider))
        }
        .onPageHidden {
            if showConfirmation { showConfirmation = false }
        }
    }

    private var originalButton: some View {
        let name = entry.provider.processesAudioLocally ? entry.provider.modelLabel : entry.provider.providerLabel
        return Button("Retry with \(name)", action: onRetry)
    }

    private func onDeviceButton(_ provider: MeetingProviderSnapshot) -> some View {
        Button("Transcribe on this Mac") {
            onRetryOnDevice(provider)
        }
    }
}

import AppKit
import SwiftUI
import VikyEngineCore

struct MeetingGlassIconButton: View {
    let systemImage: String
    let label: String
    var foreground: Color = .csTitle
    var hoverTint: Color?
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovering ? hoverTint ?? foreground : foreground)
                .frame(width: 24, height: 24)
                .glassHoverHighlight(cornerRadius: 7)
                .chipBackground()
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct MeetingCopyErrorButton: View {
    let details: [String]

    var body: some View {
        CopyConfirmingButton { confirming, confirm in
            MeetingGlassIconButton(
                systemImage: confirming ? "checkmark" : "doc.on.doc",
                label: "Copy error", foreground: confirming ? .csOk : .csTitle
            ) {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if pasteboard.setString(details.joined(separator: "\n"), forType: .string) { confirm() }
            }
        }
    }
}

struct MeetingRecoveryCard<Actions: View>: View {
    let entry: MeetingEntry
    let title: String
    let message: String?
    let details: [String]
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(Color.meetingDanger)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(title)
                        .foregroundStyle(Color.csTitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .font(.system(size: 13.5, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                actions()
                if !details.isEmpty { MeetingCopyErrorButton(details: details) }
            }
            if let message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.meetingSub)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 22)
            }
            if !details.isEmpty { MeetingErrorDetails(details: details).padding(.leading, 22) }
            if entry.hasRecoveryAudio, entry.hasMicrophoneAudio || entry.hasSystemAudio {
                GlassDivider().padding(.top, 4)
                if entry.hasMicrophoneAudio { track(.microphone, "Microphone", icon: "mic", tint: .meetingVoice) }
                if entry.hasSystemAudio { track(.system, "Mac audio", icon: "desktopcomputer", tint: .meetingBlue) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(radius: 12)
        .accessibilityElement(children: .contain)
    }

    private func track(_ source: MeetingAudioSource, _ name: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(name).fontWeight(.semibold)
            Spacer()
            Text(entry.segments.contains { $0.source == source } ? "Audio saved · Some text" : "Audio saved · No text")
        }
        .foregroundStyle(Color.meetingSub)
        .font(.system(size: 11.5))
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

    var body: some View {
        GlassButton("Retry retained audio", systemImage: "arrow.clockwise") {
            offeredProvider = coordinator?.onDeviceRetryProvider(for: entry)
            showConfirmation = true
        }
        .fixedSize()
        .disabled(coordinator?.canStartMeeting == false)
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

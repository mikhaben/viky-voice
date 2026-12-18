import AppKit
import SwiftUI

struct AboutView: View {
    @Bindable private var updates = UpdateChecker.shared

    private static let releaseNotesURL = URL(string: "https://github.com/mikhaben/viky-voice-releases/releases")!

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            IdentityStrip()
            updatesBlock
        }
    }

    @ViewBuilder private var updatesBlock: some View {
        SettingsGroup("Software update") {
            SettingsRow("Automatic updates", subtitle: "Check for new versions daily.") {
                SettingsToggle(isOn: $updates.automaticUpdatesEnabled)
            }
            GlassDivider()
            if updates.updateAvailable {
                SettingsRow(
                    "Update available",
                    subtitle: "A newer version of Viky Voice is ready to install."
                ) {
                    HStack(spacing: 8) {
                        GlassButton("Release Notes") { NSWorkspace.shared.open(Self.releaseNotesURL) }
                        GlassButton("Install Update") { updates.installUpdate() }
                    }
                }
            } else {
                SettingsRow("Viky Voice is up to date", subtitle: lastCheckedLine) {
                    GlassButton("Check Now") { updates.checkNow() }
                }
            }
        }
    }

    private var lastCheckedLine: String {
        guard let checked = updates.lastChecked else { return "Not checked yet." }
        return "Last checked \(checked.formatted(.relative(presentation: .named)))."
    }
}

private struct IdentityStrip: View {
    var body: some View {
        HStack(spacing: 15) {
            Image(nsImage: BrandAssets.aboutIcon)
                .resizable()
                .frame(width: 58, height: 58)
                .clipShape(.rect(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Viky Voice")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color.csTitle)
                Text(Self.versionLine)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.csFaint)
                Text("Native dictation for macOS")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csLabel)
            }
            Spacer(minLength: 0)
        }
    }

    private static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = AppVersion.current
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }
}

enum UpdateStatus: Equatable {
    case upToDate
    case updateAvailable

    init(updateAvailable: Bool) {
        self = updateAvailable ? .updateAvailable : .upToDate
    }

    var label: String {
        switch self {
        case .upToDate: "Up to date"
        case .updateAvailable: "Update available"
        }
    }

    var tint: Color {
        switch self {
        case .upToDate: .csOk
        case .updateAvailable: .csVoice
        }
    }
}

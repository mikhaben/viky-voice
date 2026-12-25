import AppKit
import SwiftUI

struct AboutView: MainWindowPage {
    static var pane: Pane { .about }

    private struct PageLive: Equatable {
        let updateAvailable: Bool
        let lastError: String?
        let checkState: UpdateCheckState
        let lastChecked: Date?
    }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility
    @Bindable private var updates: UpdateChecker
    @State private var feedHolder = PageDataFeedHolder<PageLive>()

    private static let releaseNotesURL = URL(string: "https://github.com/mikhaben/viky-voice-releases/releases")
    private static let coffeeURL = URL(string: "https://buymeacoffee.com/justluther")

    init(updates: UpdateChecker = .shared) {
        self.updates = updates
    }

    func handlePageShown() {}

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            read: {
                PageLive(
                    updateAvailable: updates.updateAvailable,
                    lastError: updates.lastError,
                    checkState: updates.checkState,
                    lastChecked: updates.lastChecked
                )
            }
        )
        SettingsPane {
            IdentityStrip()
            updatesBlock(feed.value)
                .settingFocus(.softwareUpdate)
            SettingsCard {
                SettingRow("Support Viky Voice") {
                    ActionButton("Buy me a coffee") {
                        if let url = Self.coffeeURL { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        .onDisappear { feedHolder.stop() }
    }

    @ViewBuilder
    private func updatesBlock(_ live: PageLive) -> some View {
        SettingsCard("Software update") {
            SettingRow("Automatic updates", subtitle: "Check for new versions daily.") {
                ThemeToggle(isOn: $updates.automaticUpdatesEnabled)
            }
            RowDivider()
            if live.updateAvailable {
                SettingRow(
                    "Update available",
                    subtitle: "A newer version of Viky Voice is ready to install."
                ) {
                    HStack(spacing: 8) {
                        ActionButton("Release Notes") {
                            if let url = Self.releaseNotesURL {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        ActionButton("Install Update", role: .primary) { updates.installUpdate() }
                    }
                }
            } else if let error = live.lastError {
                SettingRow(
                    statusRowTitle(live.checkState),
                    subtitle: checkedTimestampLine(live.lastChecked),
                    compactBottom: true
                ) {
                    EmptyView()
                }
                InlineStatus(.error, error, actionTitle: "Retry") {
                    updates.checkNow()
                }
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
            } else {
                SettingRow(statusRowTitle(live.checkState), subtitle: lastCheckedLine(live)) {
                    if live.checkState == .checking {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Checking for updates")
                    } else {
                        ActionButton("Check Now") { updates.checkNow() }
                    }
                }
            }
        }
    }

    private func statusRowTitle(_ checkState: UpdateCheckState) -> String {
        switch checkState {
        case .unknown: "Check for updates"
        case .checking: "Checking for updates…"
        case .upToDate: "Viky Voice is up to date"
        case .updateAvailable: "Update available"
        case .failed: "Update check failed"
        }
    }

    private func checkedTimestampLine(_ lastChecked: Date?) -> String? {
        guard let checked = lastChecked else { return nil }
        return "Last checked \(checked.formatted(.relative(presentation: .named)))."
    }

    private func lastCheckedLine(_ live: PageLive) -> String {
        if live.checkState == .checking { return "Contacting the update feed…" }
        return checkedTimestampLine(live.lastChecked) ?? "Not checked yet."
    }

}

private struct IdentityStrip: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 16) {
            Image(nsImage: BrandAssets.aboutIcon(for: theme, scheme: colorScheme))
                .resizable()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: theme.metrics.appIconRadius, style: .continuous))
                .shadow(
                    color: theme.id == .folio ? theme.color(.shadow, for: colorScheme).opacity(0.75) : .clear,
                    radius: 5,
                    x: 0,
                    y: 2
                )
            VStack(alignment: .leading, spacing: 3) {
                Text("Viky Voice")
                    .textRole(theme.id == .folio ? .sectionTitle : .windowTitle)
                    .foregroundStyle(.ink(.heading))
                Text("Native dictation for macOS")
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
                Text(Self.versionLine)
                    .textRole(.caption)
                    .foregroundStyle(.ink(.faint))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = AppVersion.current
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }
}

enum UpdateStatus: Equatable {
    case unknown
    case checking
    case upToDate
    case updateAvailable
    case failed(String)

    init(updateAvailable: Bool) {
        self = updateAvailable ? .updateAvailable : .upToDate
    }

    init(state: UpdateCheckState) {
        switch state {
        case .unknown: self = .unknown
        case .checking: self = .checking
        case .upToDate: self = .upToDate
        case .updateAvailable: self = .updateAvailable
        case .failed(let message): self = .failed(message)
        }
    }

    var label: String {
        switch self {
        case .unknown: "Version \(AppVersion.current)"
        case .checking: "Checking…"
        case .upToDate: "Up to date"
        case .updateAvailable: "Update available"
        case .failed: "Check failed"
        }
    }

    var inkRole: InkRole {
        switch self {
        case .unknown, .checking: .faint
        case .upToDate: .success
        case .updateAvailable: .accent
        case .failed: .danger
        }
    }
}

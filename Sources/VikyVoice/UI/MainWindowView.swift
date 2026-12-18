import AppKit
import SwiftUI

/// The single unified window: mac-utils' glass-chrome template — a `GlassHeader` (current pane's
/// title + the Update Ready chip when one is pending + close), a sidebar of panes (Library + Settings
/// sections, with the account card pinned at the bottom) and a scrollable content pane of grouped
/// setting cards, all inside `glassChrome()`.
struct MainWindowView: View {
    @Bindable var store: Store
    let appState: AppState
    @State private var selection: Pane = .recordings
    private let permissions = PermissionsMonitor.shared
    private let license = LicenseManager.shared
    private let updates = UpdateChecker.shared

    init(appState: AppState) {
        self.store = appState.store
        self.appState = appState
    }

    var body: some View {
        VStack(spacing: 0) {
            GlassHeader(title: selection.title) {
                if !permissions.allGranted {
                    Button {
                        selection = .general
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.csRed)
                    }
                    .buttonStyle(.plain)
                    .pointerOnHover()
                    .help("Permissions missing — click to review in General")
                }
            } trailing: {
                updateReadyChip
                GhostIconButton(systemName: "xmark", hoverTint: .csRed) { WindowManager.shared.close() }
            }
            HStack(spacing: 0) {
                sidebar
                contentPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 610)
        .glassChrome()
        // The license phase is time-derived: re-resolve when the window appears and hourly while
        // it stays open, so a trial can tick down (or lapse) without relaunching the app.
        .task {
            if let pane = WindowManager.shared.consumeRequestedPane() { selection = pane }
            while !Task.isCancelled {
                license.refresh()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
        // Covers a deep-link request while the window is already open — `.task` only fires once
        // per appearance, so a second "Fix in Settings" click needs its own hook.
        .onChange(of: WindowManager.shared.requestedPane) {
            if let pane = WindowManager.shared.consumeRequestedPane() { selection = pane }
        }
    }

    // A pending update surfaces beside the close button on every pane. It glows only when the
    // one-glow budget lands here (an active license with an update); otherwise it's a neutral chip so
    // a trial's Unlock CTA keeps the glow. Either way it opens the About pane, where the install
    // controls live.
    @ViewBuilder private var updateReadyChip: some View {
        if updates.updateAvailable {
            if GlowTarget.resolve(phase: license.phase, updateAvailable: true) == .header {
                GlowButton("Update Ready", systemImage: "arrow.down.circle") { selection = .about }
            } else {
                GlassButton("Update Ready", systemImage: "arrow.down.circle") { selection = .about }
            }
        }
    }

    // MARK: sidebar

    private var sidebar: some View {
        VStack(spacing: 2) {
            sidebarSection("Library", panes: Pane.library)
            sidebarSection("Settings", panes: Pane.settings)
            Spacer(minLength: 8)
            footerAccountCard
        }
        .padding(9)
        .frame(width: 190)
        .frame(maxHeight: .infinity)  // fill height so the Spacer pins Quit to the bottom
        .background(Color.csSidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.csDivider).frame(width: 1)
        }
    }

    private func sidebarSection(_ title: String, panes: [Pane]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            EyebrowCaption(text: title)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
            ForEach(panes) { sidebarRow($0) }
        }
    }

    private func sidebarRow(_ item: Pane) -> some View {
        let selected = item == selection
        return Button {
            selection = item
        } label: {
            HStack(spacing: 8) {
                iconTile(item, selected: selected)
                Text(item.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.csTitle : Color.csLabel)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .glassHoverHighlight(cornerRadius: 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.csSidebarSel : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func iconTile(_ item: Pane, selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            // The selected tile wears the violet highlight (white glyph works on it in both
            // appearances), matching the toggles and the onboarding selection language.
            .fill(selected ? Color.csVoice : Color.csTile)
            .frame(width: 23, height: 23)
            .overlay {
                Image(systemName: item.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.csLabel)
            }
    }

    // The account-style card that replaces the Quit button (quitting lives in the menu-bar dropdown /
    // ⌘Q): app icon + name + a license chip coloured by phase. The whole tile opens the About pane and
    // shows as selected while it's open. No update dot — the header's Update Ready chip owns that.
    private var footerAccountCard: some View {
        let selected = selection == .about
        return Button {
            selection = .about
        } label: {
            HStack(spacing: 10) {
                // Full-bleed square art — the view rounds the corners.
                Image(nsImage: BrandAssets.sidebarIcon)
                    .resizable()
                    .frame(width: 30, height: 30)
                    .clipShape(.rect(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Viky Voice")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.csTitle)
                    HStack(spacing: 6) {
                        Circle().fill(license.phase.tint).frame(width: 7, height: 7)
                        Text(license.phase.chipLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(license.phase.tint)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .glassHoverHighlight(cornerRadius: 11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? Color.csSidebarSel : Color.csCard)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.csBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: content

    private var contentPane: some View {
        ScrollViewReader { proxy in
            paneScroll
                .task(id: WindowManager.shared.highlightedSetting) {
                    guard let setting = WindowManager.shared.highlightedSetting else { return }
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(setting, anchor: .center)
                }
        }
    }

    private var paneScroll: some View {
        ScrollView {
            Group {
                switch selection {
                case .recordings: RecordingsListView(store: store, appState: appState)
                case .meetings: MeetingsPane(appState: appState)
                case .transformations: TransformationsListView(store: store)
                case .snippets: SnippetsListView(store: store)
                case .general: GeneralSettingsView(appState: appState)
                case .recording: RecordingSettingsView(appState: appState)
                case .meetingSettings: MeetingsSettingsView(appState: appState)
                case .transcription: TranscriptionSettingsView(appState: appState)
                case .personalization: PersonalizationSettingsView()
                case .voice: VoiceSettingsView(appState: appState)
                case .apiKeys: APIKeysSettingsView()
                case .mcp: MCPSettingsView()
                case .shortcuts: ShortcutsSettingsView()
                case .about: AboutLicenseView()
                }
            }
            .padding(.top, 15)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

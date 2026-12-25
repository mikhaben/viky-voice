import AppKit
import SwiftUI

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

enum MCPPortValidator {
    static let range = 1024...65535

    enum Outcome: Equatable, Sendable {
        case valid(Int)
        case invalid(String)
    }

    static func parse(_ raw: String) -> Outcome {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), range.contains(value) else {
            return .invalid("Enter a port between 1024 and 65535.")
        }
        return .valid(value)
    }
}

struct MCPSettingsView: MainWindowPage {
    static var pane: Pane { .mcp }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility

    @AppStorage private var enabled: Bool
    @AppStorage private var port: Int
    @AppStorage private var requireAuth: Bool
    @AppStorage private var responseInstructions: String
    @AppStorage private var toolsSettings: Bool
    @AppStorage private var toolsTransformations: Bool
    @AppStorage private var toolsRecordings: Bool
    @AppStorage private var toolsMeetings: Bool
    @AppStorage private var toolsSnippets: Bool
    @AppStorage private var toolsDictation: Bool

    private let controller: MCPServerController
    private let statusOverride: MCPServerController.Status?
    private let tokenOverride: String?
    private let keychainBackend: (any KeychainBackend)?

    private struct LiveState: Equatable {
        let status: MCPServerController.Status
        let tokenSnapshot: MCPServerController.TokenSnapshot
    }

    @State private var portText: String
    @State private var portError: String?
    @State private var portDirty = false
    @State private var portResetNonce = 0
    @State private var feedHolder = PageDataFeedHolder<LiveState>()
    @State private var taskRunner = PageTaskRunner()

    init(
        controller: MCPServerController = .shared,
        defaults: UserDefaults? = nil,
        statusOverride: MCPServerController.Status? = nil,
        tokenOverride: String? = nil,
        keychainBackend: (any KeychainBackend)? = nil
    ) {
        self.controller = controller
        self.statusOverride = statusOverride
        self.tokenOverride = tokenOverride
        self.keychainBackend = keychainBackend
        let resolvedDefaults = defaults ?? SettingsPreferences.defaults
        let initialPort = resolvedDefaults.setting(
            SettingsKeys.mcpServerPort, default: SettingsDefaults.mcpServerPort)
        _portText = State(initialValue: String(initialPort))
        _enabled = AppStorage(
            wrappedValue: SettingsDefaults.mcpServerEnabled, SettingsKeys.mcpServerEnabled, store: defaults)
        _port = AppStorage(wrappedValue: SettingsDefaults.mcpServerPort, SettingsKeys.mcpServerPort, store: defaults)
        _requireAuth = AppStorage(
            wrappedValue: SettingsDefaults.mcpRequireAuth, SettingsKeys.mcpRequireAuth, store: defaults)
        _responseInstructions = AppStorage(
            wrappedValue: SettingsDefaults.mcpResponseInstructions,
            SettingsKeys.mcpResponseInstructions,
            store: defaults
        )
        _toolsSettings = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsSettings, SettingsKeys.mcpToolsSettings, store: defaults)
        _toolsTransformations = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsTransformations,
            SettingsKeys.mcpToolsTransformations,
            store: defaults
        )
        _toolsRecordings = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsRecordings,
            SettingsKeys.mcpToolsRecordings,
            store: defaults
        )
        _toolsMeetings = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsMeetings,
            SettingsKeys.mcpToolsMeetings,
            store: defaults
        )
        _toolsSnippets = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsSnippets, SettingsKeys.mcpToolsSnippets, store: defaults)
        _toolsDictation = AppStorage(
            wrappedValue: SettingsDefaults.mcpToolsDictation, SettingsKeys.mcpToolsDictation, store: defaults)
    }

    private func effectiveTokenSnapshot(from live: MCPServerController.TokenSnapshot)
        -> MCPServerController.TokenSnapshot
    {
        if let tokenOverride {
            return MCPServerController.TokenSnapshot(
                value: tokenOverride,
                isLoaded: true,
                isRefreshing: false,
                canCopy: !tokenOverride.isEmpty,
                error: nil
            )
        }
        return live
    }

    func handlePageShown() {}

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            read: {
                LiveState(
                    status: statusOverride ?? controller.status,
                    tokenSnapshot: controller.tokenSnapshot
                )
            }
        )
        let tokenState = effectiveTokenSnapshot(from: feed.value.tokenSnapshot)
        SettingsPane {
            serverGroup(effectiveStatus: feed.value.status)
            connectionGroup(tokenState: tokenState)
            toolsGroup
            HintedTextArea(
                label: "Reply Instructions",
                hint:
                    "How the connected agent should reply when it speaks to you — content and language, not the sound. Applies to new tool listings; some clients pick it up on reconnect.",
                placeholder: "e.g. Reply in the language I spoke; lead with the answer in a sentence or two.",
                text: $responseInstructions
            )
        }
        .onPageAppear {
            let expectedPort = String(port)
            if portText != expectedPort { portText = expectedPort }
            if portError != nil { portError = nil }
        }
        .pageTask {
            guard tokenOverride == nil else { return }
            _ = await controller.loadCurrentToken(keychainBackend: keychainBackend)
        }
        .onChange(of: portText) { _, newValue in
            portDirty = newValue != String(port)
        }
        .onPageHidden {
            commitPortIfChanged()
            let expectedPort = String(port)
            if portDirty || portText != expectedPort || portError != nil {
                portText = expectedPort
                portError = nil
                portDirty = false
                portResetNonce += 1
            }
            if tokenOverride == nil {
                controller.clearTransientTokenError()
            }
            taskRunner.cancelAll()
        }
        .onDisappear {
            if pageVisibility?.wasEverShown ?? true {
                commitPortIfChanged()
            }
            taskRunner.cancelAll()
            feedHolder.stop()
        }
    }

    @ViewBuilder
    private func serverGroup(effectiveStatus: MCPServerController.Status) -> some View {
        SettingsCard("Server") {
            let banner = statusBanner(for: effectiveStatus)
            SettingRow(
                "Enable MCP server", subtitle: statusSubtitle(for: effectiveStatus), compactBottom: banner != nil
            ) {
                ThemeToggle(isOn: $enabled)
            }
            .onChange(of: enabled) { _, newValue in
                controller.setEnabled(newValue)
            }
            if let banner {
                InlineStatus(banner.kind, banner.message, actionTitle: banner.actionTitle, action: banner.action)
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
        }
    }

    private func statusSubtitle(for effectiveStatus: MCPServerController.Status) -> String {
        switch effectiveStatus {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running(let port): "Running on 127.0.0.1:\(port)"
        case .stopping: "Stopping…"
        case .error: "Could not start"
        }
    }

    private func statusBanner(
        for effectiveStatus: MCPServerController.Status
    ) -> (kind: InlineStatusKind, message: String, actionTitle: String?, action: (() -> Void)?)? {
        switch effectiveStatus {
        case .stopped, .running:
            return nil
        case .starting:
            return (.working, "Starting MCP server…", nil, nil)
        case .stopping:
            return (.working, "Stopping MCP server…", nil, nil)
        case .error(let message):
            return (.error, message, "Retry", { controller.restart(keychainBackend: keychainBackend) })
        }
    }

    @ViewBuilder
    private var toolsGroup: some View {
        SettingsSection {
            SettingsCard("Allowed Tools") {
                SettingRow(
                    "Settings",
                    subtitle: "Read and change transcription, voice, appearance, and vocabulary; list models and voices"
                ) {
                    ThemeToggle(isOn: $toolsSettings)
                }
                RowDivider()
                SettingRow("Transformations", subtitle: "List, create, activate, and run transformation presets") {
                    ThemeToggle(isOn: $toolsTransformations)
                }
                RowDivider()
                SettingRow(
                    "Recordings",
                    subtitle: "List, read, and retranscribe recordings — deleting always asks you first"
                ) {
                    ThemeToggle(isOn: $toolsRecordings)
                }
                RowDivider()
                SettingRow(
                    "Meetings",
                    subtitle: "List, read, record, and summarize meetings — starting and deleting ask first"
                ) {
                    ThemeToggle(isOn: $toolsMeetings)
                }
                RowDivider()
                SettingRow(
                    "Snippets",
                    subtitle: "List, create, and edit snippets — deleting always asks you first"
                ) {
                    ThemeToggle(isOn: $toolsSnippets)
                }
                RowDivider()
                SettingRow(
                    "Dictation",
                    subtitle: "Let a connected agent receive your dictation instead of pasting it"
                ) {
                    ThemeToggle(isOn: $toolsDictation)
                }
                .onChange(of: toolsDictation) { _, on in
                    if !on { controller.releaseDictationRoute() }
                }
            }
            HelperText("Tool changes take effect per request — no restart needed.")
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func connectionGroup(tokenState: MCPServerController.TokenSnapshot) -> some View {
        SettingsSection {
            SettingsCard("Connection") {
                SettingRow("Port", subtitle: "1024–65535", compactBottom: portError != nil) {
                    EntryField(
                        placeholder: String(SettingsDefaults.mcpServerPort),
                        text: $portText,
                        width: 100,
                        onFocusChange: { focused in
                            if !focused { commitPortIfChanged() }
                        },
                        onCommit: { commitPort() }
                    )
                    .id(portResetNonce)
                }
                if let portError {
                    InlineStatus(.error, portError)
                        .padding(.top, 2)
                        .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
                RowDivider()
                SettingRow("Endpoint", subtitle: "Point your MCP client at this URL") {
                    HStack(spacing: 6) {
                        Text(endpointURL)
                            .textRole(.mono)
                            .foregroundStyle(.ink(.title))
                            .textSelection(.enabled)
                        CopyActionButton(accessibilityLabel: "Copy endpoint URL") {
                            copyToPasteboard(endpointURL)
                        }
                        .help("Copy endpoint URL")
                    }
                }
                RowDivider()
                SettingRow(
                    "Require token",
                    subtitle: requireAuth ? "Clients must present the bearer token below" : nil,
                    compactBottom: !requireAuth
                ) {
                    ThemeToggle(isOn: $requireAuth)
                }
                .onChange(of: requireAuth) { _, _ in
                    controller.restartIfEnabled(keychainBackend: keychainBackend)
                }
                if !requireAuth {
                    InlineStatus(
                        .warning,
                        "Off — any local process that reaches the port can drive the server without a token."
                    )
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
                if requireAuth {
                    RowDivider()
                    tokenRow(tokenState: tokenState)
                }
            }
            HelperText(
                "Concurrent clients aren't isolated: a second client's initialize resets the session for the first, and using two clients at once may interleave their requests. Connect one client at a time."
            )
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func tokenRow(tokenState: MCPServerController.TokenSnapshot) -> some View {
        let effectiveToken = tokenState.value
        let missingToken = tokenState.isLoaded && !tokenState.isRefreshing && effectiveToken.isEmpty
        let hasErrorBanner = missingToken || tokenState.error != nil
        SettingRow("Token", compactBottom: hasErrorBanner) {
            HStack(spacing: 6) {
                if !effectiveToken.isEmpty && tokenState.canCopy {
                    Text(maskedToken(effectiveToken))
                        .textRole(.mono)
                        .foregroundStyle(.ink(.title))
                    CopyActionButton(accessibilityLabel: "Copy token") {
                        copyToPasteboard(effectiveToken)
                    }
                    .help("Copy token")
                }
                IconButton(
                    systemName: "arrow.clockwise",
                    accessibilityLabel: "Regenerate token",
                    hoverTint: .accent
                ) {
                    regenerateToken()
                }
                .disabled(tokenState.isRefreshing)
                .help("Generate a new token")
            }
        }
        if let tokenError = tokenState.error {
            if tokenState.isRefreshing {
                InlineStatus(.working, tokenError)
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
            } else {
                InlineStatus(.error, tokenError, actionTitle: "Retry") {
                    regenerateToken()
                }
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
        } else if missingToken {
            InlineStatus(.error, "Token unavailable — Keychain write failed.", actionTitle: "Retry") {
                regenerateToken()
            }
            .padding(.top, 2)
            .padding(.bottom, theme.metrics.rowVerticalPadding)
        }
    }

    private var endpointURL: String { "http://127.0.0.1:\(port)/mcp" }

    private func commitPortIfChanged() {
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        if trimmed == String(port) {
            portError = nil
            return
        }
        commitPort()
    }

    private func commitPort() {
        switch MCPPortValidator.parse(portText) {
        case .valid(let value):
            portError = nil
            let changed = value != port
            port = value
            portText = String(value)
            if changed {
                controller.restartIfEnabled(keychainBackend: keychainBackend)
            }
        case .invalid(let message):
            portError = message
        }
    }

    private func maskedToken(_ value: String) -> String {
        guard value.count > 4 else { return String(repeating: "\u{2022}", count: 8) }
        return String(repeating: "\u{2022}", count: 8) + value.suffix(4)
    }

    private func regenerateToken() {
        taskRunner.start {
            _ = try? await controller.regenerateTokenAsync(keychainBackend: keychainBackend)
        }
    }
}

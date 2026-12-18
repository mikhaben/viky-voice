import AppKit
import SwiftUI

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct MCPSettingsView: View {
    @AppStorage(SettingsKeys.mcpServerEnabled) private var enabled = SettingsDefaults.mcpServerEnabled
    @AppStorage(SettingsKeys.mcpServerPort) private var port = SettingsDefaults.mcpServerPort
    @AppStorage(SettingsKeys.mcpRequireAuth) private var requireAuth = SettingsDefaults.mcpRequireAuth
    @AppStorage(SettingsKeys.mcpResponseInstructions) private var responseInstructions = SettingsDefaults
        .mcpResponseInstructions
    @AppStorage(SettingsKeys.mcpToolsSettings) private var toolsSettings = SettingsDefaults.mcpToolsSettings
    @AppStorage(SettingsKeys.mcpToolsTransformations) private var toolsTransformations = SettingsDefaults
        .mcpToolsTransformations
    @AppStorage(SettingsKeys.mcpToolsRecordings) private var toolsRecordings = SettingsDefaults.mcpToolsRecordings
    @AppStorage(SettingsKeys.mcpToolsSnippets) private var toolsSnippets = SettingsDefaults.mcpToolsSnippets
    @AppStorage(SettingsKeys.mcpToolsDictation) private var toolsDictation = SettingsDefaults.mcpToolsDictation

    // The MCP lifecycle owner (`@Observable`), so reading `.status` in `body` re-renders the status
    // subtitle live as the server starts, stops, or errors. The sanctioned Keychain site for the
    // bearer token too — this pane never touches `Keychain` directly.
    private let controller = MCPServerController.shared

    /// Edited locally and committed on Return so an in-progress port edit never rebinds the listener
    /// mid-keystroke; seeded from the stored `port` on appear.
    @State private var portText = ""
    @State private var portError: String?
    /// The current token, read from the controller on appear and after a rotation. Shown masked,
    /// never in an editable field.
    @State private var token = ""
    @State private var tokenError: String?

    var body: some View {
        SettingsPane {
            serverGroup
            connectionGroup
            toolsGroup
            HintedTextArea(
                label: "Reply Instructions",
                hint:
                    "How the connected agent should reply when it speaks to you — content and language, not the sound. Applies to new tool listings; some clients pick it up on reconnect.",
                placeholder: "e.g. Reply in the language I spoke; lead with the answer in a sentence or two.",
                text: $responseInstructions)
        }
        .onAppear {
            portText = String(port)
            token = controller.currentToken()
        }
    }

    // MARK: Server

    @ViewBuilder
    private var serverGroup: some View {
        let status = statusSubtitle
        SettingsGroup("Server") {
            SettingsRow("Enable MCP server", subtitle: status.text, alert: status.alert) {
                SettingsToggle(isOn: $enabled)
            }
            .onChange(of: enabled) { _, newValue in controller.setEnabled(newValue) }
        }
    }

    private var statusSubtitle: (text: String, alert: Bool) {
        switch controller.status {
        case .stopped: ("Stopped", false)
        case .running(let port): ("Running on 127.0.0.1:\(port)", false)
        case .error(let message): (message, true)
        }
    }

    // MARK: Allowed Tools

    @ViewBuilder
    private var toolsGroup: some View {
        SettingsSection {
            SettingsGroup("Allowed Tools") {
                SettingsRow("Settings", subtitle: "Read and change transcription settings") {
                    SettingsToggle(isOn: $toolsSettings)
                }
                GlassDivider()
                SettingsRow("Transformations", subtitle: "List, create, and activate transformation presets") {
                    SettingsToggle(isOn: $toolsTransformations)
                }
                GlassDivider()
                SettingsRow(
                    "Recordings",
                    subtitle: "List, read, and retranscribe recordings — deleting always asks you first"
                ) {
                    SettingsToggle(isOn: $toolsRecordings)
                }
                GlassDivider()
                SettingsRow(
                    "Snippets",
                    subtitle: "List, create, and edit snippets — deleting always asks you first"
                ) {
                    SettingsToggle(isOn: $toolsSnippets)
                }
                GlassDivider()
                SettingsRow(
                    "Dictation",
                    subtitle: "Let a connected agent receive your dictation instead of pasting it"
                ) {
                    SettingsToggle(isOn: $toolsDictation)
                }
                // Switching the group off has to end the route, like the Enable-server row tears the
                // server down: with the group disabled the registry rejects `release_dictation` and
                // `next_dictation`, so the lease stops renewing but the holder would survive up to
                // its full term with every take queued into a router nobody can read.
                .onChange(of: toolsDictation) { _, on in
                    if !on { controller.releaseDictationRoute() }
                }
            }
            Footnote("Tool changes take effect per request — no restart needed.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
        }
    }

    // MARK: Connection

    @ViewBuilder
    private var connectionGroup: some View {
        SettingsSection {
            SettingsGroup("Connection") {
                SettingsRow(
                    "Port",
                    subtitle: portError ?? "1024–65535 — press Return to apply",
                    alert: portError != nil
                ) {
                    GlassTextField(placeholder: String(SettingsDefaults.mcpServerPort), text: $portText, width: 96)
                        .onSubmit { commitPort() }
                }
                GlassDivider()
                SettingsRow("Endpoint", subtitle: "Point your MCP client at this URL") {
                    HStack(spacing: 6) {
                        Text(endpointURL)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.csTitle)
                            .textSelection(.enabled)
                        CopyIconButton(systemName: "doc.on.doc") { copyToPasteboard(endpointURL) }
                            .help("Copy endpoint URL")
                    }
                }
                GlassDivider()
                SettingsRow(
                    "Require token",
                    subtitle: requireAuth
                        ? "Clients must present the bearer token below"
                        : "Off — any local process that reaches the port can drive the server, no token needed",
                    alert: !requireAuth
                ) {
                    SettingsToggle(isOn: $requireAuth)
                }
                .onChange(of: requireAuth) { _, _ in
                    controller.restartIfEnabled()
                }
                // The token row exists only while a token is actually required — showing a token that
                // nothing checks would just invite copying it into configs for no reason.
                if requireAuth {
                    GlassDivider()
                    tokenRow
                }
            }
            Footnote(
                "Concurrent clients aren't isolated: a second client's initialize resets the session for the first, and using two clients at once may interleave their requests. Connect one client at a time."
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
        }
    }

    private var tokenRow: some View {
        SettingsRow("Token", subtitle: tokenError, alert: tokenError != nil) {
            HStack(spacing: 6) {
                if token.isEmpty {
                    // No usable token to mask or copy — a Keychain write must have failed. Show
                    // the real state (not eight fake bullets that Copy would silently copy blank)
                    // and leave only Regenerate, so the user can retry.
                    Text("Token unavailable — Keychain write failed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.csRed)
                } else {
                    Text(maskedToken)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.csTitle)
                    CopyIconButton(systemName: "doc.on.doc") { copyToPasteboard(token) }
                        .help("Copy token")
                }
                GhostIconButton(systemName: "arrow.clockwise") { regenerateToken() }
                    .help("Generate a new token")
            }
        }
    }

    private var endpointURL: String { "http://127.0.0.1:\(port)/mcp" }

    private func commitPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), (1024...65535).contains(value) else {
            portError = "Enter a port between 1024 and 65535."
            return
        }
        portError = nil
        port = value
        portText = String(value)
        controller.restartIfEnabled()
    }

    private var maskedToken: String {
        guard token.count > 4 else { return String(repeating: "\u{2022}", count: 8) }
        return String(repeating: "\u{2022}", count: 8) + token.suffix(4)
    }

    private func regenerateToken() {
        do {
            try controller.regenerateToken()
            token = controller.currentToken()
            tokenError = nil
        } catch {
            tokenError = error.localizedDescription
        }
    }
}

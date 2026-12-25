# MCP

Expose approved local voice and dictation operations to an MCP client over loopback HTTP.

## Sub-features

- `tools` lists enabled groups (Settings, Transformations, Recordings, Meetings, Snippets, Dictation, plus always-on `speak`), validates arguments, and applies authentication and per-operation approvals.
- `reply` speaks responses asynchronously. `route` can hand approved dictation to a client.

## How a user gets there

Open Settings → MCP for the server toggle, port (`1024...65535`, validated inline), bearer token
and optional groups. Server startup and shutdown surface `starting` and `stopping` states inline
before settling on `running`, `stopped` or `error`.
A client connects to the configured loopback server. Accept or reject protected calls from
the widget or menu bar. Stop an active dictation route in either context menu.
Turning off the Dictation tool group also ends the route.

## Where it lives

[MCPServerController](../../Sources/VikyVoice/MCP/MCPServerController.swift),
[MCPHTTPListener](../../Sources/VikyVoice/MCP/MCPHTTPListener.swift),
[MCPToolRegistry](../../Sources/VikyVoice/MCP/MCPToolRegistry.swift),
[MCPToolCatalog](../../Sources/VikyVoice/MCP/MCPToolCatalog.swift),
[MeetingTools](../../Sources/VikyVoice/MCP/Tools/MeetingTools.swift),
[MeetingActionTools](../../Sources/VikyVoice/MCP/Tools/MeetingActionTools.swift),
[ModelCatalogTools](../../Sources/VikyVoice/MCP/Tools/ModelCatalogTools.swift),
[SettingsExtraTools](../../Sources/VikyVoice/MCP/Tools/SettingsExtraTools.swift),
[DictationRouter](../../Sources/VikyVoice/MCP/DictationRouter.swift) and
[SpeechCoordinator](../../Sources/VikyVoice/Engine/SpeechCoordinator.swift).
`AppState.dictationRouter` receives finished takes and serves the MCP dictation tools, server
lifecycle, widget route label and both context menus. The app uses the shared router by default.
`AppState.speech` is the only coordinator in the app. Replies, voice previews, recording holds, the
widget, the menu bar, server shutdown and quit all use it. The app uses
[RustSpeechRoute](../../Sources/VikyVoice/Engine/RustSpeechRoute.swift) through the launched assembly.
The MCP listener, approvals and settled dictation routing stay in Swift.

## How to prove it

[MCPServerIntegrationTests](../../Tests/VikyVoiceTests/MCPServerIntegrationTests.swift) drives
HTTP initialization, auth, Origin checks, and real-port `list_meetings` / `get_meeting` calls on a
test-owned port. Registry tests cover approval and settings visibility.
[MCPMeetingToolsTests](../../Tests/VikyVoiceTests/MCPMeetingToolsTests.swift) covers meeting listing,
paged transcripts, live transcript polling across meeting end, consent-gated starts, pause/resume,
stop, summary regeneration, speaker renaming, and race-hardened batch deletion.
[MCPSettingsAndTransformToolsTests](../../Tests/VikyVoiceTests/MCPSettingsAndTransformToolsTests.swift)
covers `list_models`, `list_voices`, `set_voice`, `set_appearance`, single-term vocabulary edits,
expanded `get_settings`, and `transform_text`. [DictationRouteDeliveryTests](../../Tests/VikyVoiceTests/DictationRouteDeliveryTests.swift)
covers take persistence, approved claim and polling from synthetic Rust capture, release, and server
shutdown. [WidgetInteractionTests](../../Tests/VikyVoiceTests/WidgetInteractionTests.swift) covers the
injected route label and widget menu release.
[MCPApprovalBindingTests](../../Tests/VikyVoiceTests/MCPApprovalBindingTests.swift) verifies that
actions for an expired request cannot approve or reject its replacement.
[MCPApprovalSnapshotTests](../../Tests/VikyVoiceTests/MCPApprovalSnapshotTests.swift) verifies that
gated tools freeze their resolved target and direction before asking for approval and refuse if the
target changes while the approval prompt is open. The registry and route
delivery suites cover claims whose group or server admission closes before approval takes effect.
[RustSpeechTests](../../Tests/VikyVoiceTests/RustSpeechTests.swift) covers queue limits, provider
selection and the `speak` tool on the Rust engine.
[SpeechCoordinatorTests](../../Tests/VikyVoiceTests/SpeechCoordinatorTests.swift) runs the shared
request and failure cases on both engines.
[SpeechOwnershipTests](../../Tests/VikyVoiceTests/SpeechOwnershipTests.swift) sends replies through the
`speak` tool of an app built by the Rust assembly. A take holds, releases and cancels them, and the
widget menu and server shutdown stop them.

## Gotchas

- Only a fixed non-sensitive settings view leaves the app. `list_models` reports whether a provider
  has a saved key (`hasKey`) through `MCPServerController.hasProviderKey` off the main thread via
  `KeyPresenceStore` and never reads or returns key values. A bearer-token change rebuilds the
  listener because the synchronous validator captures credentials by value.
- Every approval-gated tool prepares one `MCPPreparedAction` before asking the user, gathers any
  async prerequisites before a final synchronous group and target check, and commits with no
  suspension between that check and the first write or outbound request.
  `retranscribe_recording` freezes the provider, model and custom endpoint and passes that exact
  `DictationConfig` into `AppState.retranscribe(_:using:)`.
- `list_models` and `set_voice` check Keychain presence, voice rosters and local model files off
  the main thread, and reuse already-loaded rosters when building their JSON answers. Voice
  previews cancel only their own `TTSRequestID` on hide so queued MCP replies keep playing.
- `set_transcription` refuses a model for the Custom and Local providers, whose models change only in
  Settings. Language, context and vocabulary still apply to them.
- Meeting text leaves the app only through the Meetings group while its toggle is on and is never
  logged. Long transcripts page via `offset` and `nextOffset` rather than truncating. `start_meeting`
  always asks for approval and runs through `MeetingCoordinator.start()` and `MeetingStartConsent`;
  it can never bypass or pre-accept consent. `delete_meetings` freezes the approved batch before
  waiting for approval so a meeting added while the prompt is open is never swept in.
- Dictation routing is opt-in and lease-bound. Release, expiration, and server shutdown clear
  pending results and wake outstanding polls. A reconnect rebuild wakes the poll and preserves the
  lease and queue. An approved claim requires an enabled Dictation group and the registry that
  admitted it to remain active. Only the settled delivery text crosses the wire.
- The tag above the widget identifies the current route. An approval takes priority over other
  cards. The client supplies its own display name. Each button acts only on the displayed request.
- A speech request returns before synthesis, so later failures need their own UI path. A voice preview
  waits for its audio output to open. A failure before that goes to the preview, and one after it shows
  an error card.
- The Rust queue limit counts waiting replies, not the one playing. Voice sets it to 15 to keep 16
  replies in total.
- A fatal speech failure closes the Rust session. Later requests ask the user to reopen Viky Voice.

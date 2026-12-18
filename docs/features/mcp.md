# MCP

Expose approved local voice and dictation operations to an MCP client over loopback HTTP.

## Sub-features

- `tools` lists enabled groups and applies authentication and per-operation approvals.
- `reply` speaks responses asynchronously. `route` can hand approved dictation to a client.

## How a user gets there

Open Settings → MCP for the server toggle, bearer token and optional groups.
A client connects to the configured loopback server. Accept or reject protected calls from
the widget or menu bar. Stop an active dictation route in either context menu.
Turning off the Dictation tool group also ends the route.

## Where it lives

[MCPServerController](../../Sources/VikyVoice/MCP/MCPServerController.swift),
[MCPHTTPListener](../../Sources/VikyVoice/MCP/MCPHTTPListener.swift),
[MCPToolRegistry](../../Sources/VikyVoice/MCP/MCPToolRegistry.swift),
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
HTTP initialization, auth and Origin checks on a test-owned port. Registry tests cover approval
and settings visibility. [DictationRouteDeliveryTests](../../Tests/VikyVoiceTests/DictationRouteDeliveryTests.swift)
covers take persistence, approved claim and polling from synthetic Rust capture, release, and server
shutdown. [WidgetInteractionTests](../../Tests/VikyVoiceTests/WidgetInteractionTests.swift) covers the
injected route label and widget menu release.
[MCPApprovalBindingTests](../../Tests/VikyVoiceTests/MCPApprovalBindingTests.swift) verifies that
actions for an expired request cannot approve or reject its replacement. The registry and route
delivery suites cover claims whose group or server admission closes before approval takes effect.
[RustSpeechTests](../../Tests/VikyVoiceTests/RustSpeechTests.swift) covers queue limits, provider
selection and the `speak` tool on the Rust engine.
[SpeechCoordinatorTests](../../Tests/VikyVoiceTests/SpeechCoordinatorTests.swift) runs the shared
request and failure cases on both engines.
[SpeechOwnershipTests](../../Tests/VikyVoiceTests/SpeechOwnershipTests.swift) sends replies through the
`speak` tool of an app built by the Rust assembly. A take holds, releases and cancels them, and the
widget menu and server shutdown stop them.

## Gotchas

- Only a fixed non-sensitive settings view leaves the app. A bearer-token change rebuilds the
  listener because the synchronous validator captures credentials by value.
- `set_transcription` refuses a model for the Custom and Local providers, whose models change only in
  Settings. Language, context and vocabulary still apply to them.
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

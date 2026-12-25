import AVFoundation
import Foundation
import KeyboardShortcuts
import Testing

@testable import VikyVoice

@MainActor
@Suite("Theme P2a state gaps", IsolatedSettings())
struct ThemeP2aTests {
    @Test("S15: MCPServerController.Status distinguishes starting and stopping states")
    func mcpControllerStatusIncludesStartingAndStopping() {
        let statuses: [MCPServerController.Status] = [
            .stopped,
            .starting,
            .running(port: 52737),
            .stopping,
            .error("Port in use"),
        ]
        #expect(Set(statuses.map { String(describing: $0) }).count == 5)
    }

    @Test("S16: MCPPortValidator validates 1024...65535 and rejects invalid values")
    func mcpPortValidation() {
        #expect(MCPPortValidator.parse("52737") == .valid(52737))
        #expect(MCPPortValidator.parse(" 1024 ") == .valid(1024))
        #expect(MCPPortValidator.parse("65535") == .valid(65535))
        #expect(MCPPortValidator.parse("80") == .invalid("Enter a port between 1024 and 65535."))
        #expect(MCPPortValidator.parse("70000") == .invalid("Enter a port between 1024 and 65535."))
        #expect(MCPPortValidator.parse("abc") == .invalid("Enter a port between 1024 and 65535."))
    }

    @Test("S20: VoiceCloneValidation blocks samples shorter than one second and flags trimmed samples")
    func voiceCloneValidationRules() {
        #expect(VoiceCloneValidation.canSave(sampleDuration: nil, isCloning: false, isBusy: false) == false)
        #expect(VoiceCloneValidation.canSave(sampleDuration: 0.4, isCloning: false, isBusy: false) == false)
        #expect(VoiceCloneValidation.canSave(sampleDuration: 2.5, isCloning: false, isBusy: false) == true)
        #expect(VoiceCloneValidation.canSave(sampleDuration: 2.5, isCloning: true, isBusy: false) == false)
        #expect(VoiceCloneValidation.canSave(sampleDuration: 2.5, isCloning: false, isBusy: true) == false)

        let shortStatus = VoiceCloneValidation.durationStatus(for: 0.6)
        #expect(shortStatus?.kind == .warning)
        let longStatus = VoiceCloneValidation.durationStatus(for: 14.0)
        #expect(longStatus?.kind == .info)
        #expect(VoiceCloneValidation.durationStatus(for: 4.0) == nil)
    }

    @Test("S26: MicrophoneSelectionState distinguishes connected, rebound, and disconnected pins")
    func microphoneSelectionResolution() {
        let builtIn = MicrophoneDevice(id: "uid-built-in", name: "MacBook Pro Microphone", modelID: "model-builtin")
        let usb = MicrophoneDevice(id: "uid-usb-new", name: "Shure MV7", modelID: "model-mv7")

        #expect(
            MicrophoneSelectionState.resolve(pinnedID: "", pinnedModelID: "", devices: [builtIn, usb])
                == .systemDefault
        )
        #expect(
            MicrophoneSelectionState.resolve(
                pinnedID: "uid-built-in", pinnedModelID: "model-builtin", devices: [builtIn])
                == .connected(builtIn)
        )
        #expect(
            MicrophoneSelectionState.resolve(
                pinnedID: "uid-usb-old", pinnedModelID: "model-mv7", devices: [builtIn, usb])
                == .rebound(usb)
        )
        #expect(
            MicrophoneSelectionState.resolve(pinnedID: "uid-missing", pinnedModelID: "model-gone", devices: [builtIn])
                == .disconnected(pinnedID: "uid-missing")
        )
    }

    @Test("S29: ShortcutsSettingsView separates warning hints from error conflicts")
    func shortcutsStatusKindDistinguishesWarningsFromErrors() {
        #expect(ShortcutsSettingsView.statusKind(for: ShortcutCaptureSession.systemHint) == .warning)
        #expect(ShortcutsSettingsView.statusKind(for: "Bare key: A now triggers this shortcut everywhere.") == .warning)
        #expect(ShortcutsSettingsView.statusKind(for: ShortcutCaptureSession.conflictHint) == .error)
    }

    @Test("Suspicion H: restConflictHint surfaces unregistered shortcuts at rest only when configured")
    func restConflictHintReportsLaunchFailureWhenConfigured() {
        let shortcut = KeyboardShortcuts.Shortcut(.space, modifiers: [.control, .option])

        let unconfigured = ShortcutCaptureSession(
            name: .dictate,
            suspend: { _ in },
            resume: { _ in },
            isRegistered: { _ in false },
            isConfigured: { false }
        )
        #expect(unconfigured.restConflictHint(for: shortcut) == nil)

        let failedAtLaunch = ShortcutCaptureSession(
            name: .dictate,
            suspend: { _ in },
            resume: { _ in },
            isRegistered: { _ in false },
            isConfigured: { true }
        )
        #expect(failedAtLaunch.restConflictHint(for: shortcut) == ShortcutCaptureSession.conflictHint)
        #expect(failedAtLaunch.restConflictHint(for: nil) == nil)

        let registered = ShortcutCaptureSession(
            name: .dictate,
            suspend: { _ in },
            resume: { _ in },
            isRegistered: { _ in true },
            isConfigured: { true }
        )
        #expect(registered.restConflictHint(for: shortcut) == nil)
    }

    @Test("WidgetStylePreviewCache renders once per style and finish and distinguishes Folio ink from Prism glow")
    func widgetStylePreviewCacheDrawsOnceAndSeparatesFinishes() throws {
        for style in WidgetStyle.allCases {
            let inkFirst = WidgetStylePreviewCache.shared.image(for: style, finish: .ink)
            let inkSecond = WidgetStylePreviewCache.shared.image(for: style, finish: .ink)
            let glowFirst = WidgetStylePreviewCache.shared.image(for: style, finish: .glow)
            let glowSecond = WidgetStylePreviewCache.shared.image(for: style, finish: .glow)

            #expect(inkFirst === inkSecond)
            #expect(glowFirst === glowSecond)
            #expect(inkFirst.size.width > 0 && inkFirst.size.height > 0)
            #expect(glowFirst.size.width > 0 && glowFirst.size.height > 0)

            let inkPNG = try #require(inkFirst.tiffRepresentation)
            let glowPNG = try #require(glowFirst.tiffRepresentation)
            #expect(inkPNG != glowPNG)
        }
    }
}

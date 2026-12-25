import AVFoundation
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
enum WelcomeFixtures {
    static func allow(microphone: AVAuthorizationStatus, typing: Bool) async {
        PermissionsMonitor.setProbeForTesting { (mic: microphone, paste: typing) }
        await PermissionsMonitor.shared.refreshNow()
    }

    static func model(
        _ appState: AppState, at step: WelcomeStep = .hello,
        speech: WelcomeModel.SpeechReadiness = .ready, download: @escaping @MainActor () -> Void = {},
        onClose: @escaping @MainActor (_ opensApp: Bool) -> Void = { _ in }
    ) -> WelcomeModel {
        WelcomeModel(
            appState: appState, step: step, script: WelcomeScript(fullName: "Sam Rivers"),
            localSpeech: WelcomeModel.LocalSpeech(readiness: { _ in speech }, download: { _ in download() }),
            onClose: onClose)
    }
}

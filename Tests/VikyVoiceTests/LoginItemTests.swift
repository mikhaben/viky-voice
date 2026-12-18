import Foundation
import ServiceManagement
import Testing

@testable import VikyVoice

/// `LoginItem.installed` decides whether `SMAppService.mainApp.register()` may run, and that call
/// records whatever `Bundle.main` is into the user's login items — permanently, with no validation
/// by macOS. A location test alone is not enough to identify our own app.
struct LoginItemTests {
    @Test("an .app under /Applications or ~/Applications counts as installed")
    func realInstallLocationsAreAccepted() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(LoginItem.installed(bundlePath: "/Applications/Viky-voice.app"))
        #expect(LoginItem.installed(bundlePath: "/Applications/Utilities/Viky-voice.app"))
        #expect(LoginItem.installed(bundlePath: "\(home)/Applications/Viky-voice.app"))
    }

    @Test("dev build paths and Applications lookalikes are rejected")
    func devPathsAreRejected() {
        #expect(!LoginItem.installed(bundlePath: "/Users/x/Projects/viky-voice/build/Viky-voice.app"))
        #expect(!LoginItem.installed(bundlePath: "/Users/x/Projects/viky-voice/.build/arm64-apple-macosx/debug"))
        #expect(!LoginItem.installed(bundlePath: "/Users/x/Desktop/Applications/Viky-voice.app"))
    }

    /// `Bundle.main.bundlePath` for a non-bundled executable is merely its enclosing directory, so
    /// the SwiftPM test host reports a path inside Xcode — under /Applications, but not an app.
    @Test("the SwiftPM test host inside Xcode is rejected")
    func toolchainHelperIsRejected() {
        #expect(
            !LoginItem.installed(
                bundlePath:
                    "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm"
            ))
    }
}

/// The toggle is written blind: `setEnabled` swallows every error, a build outside /Applications
/// unregisters instead of registering, and System Settings can remove the item behind the app's
/// back. `reconciled` is what makes the displayed value catch up at launch.
@Suite("Launch-at-login reconciliation")
struct LoginItemReconcileTests {
    @Test("a registered login item reports on, whatever was persisted")
    func registeredWins() {
        #expect(LoginItem.reconciled(persisted: false, status: .enabled))
        #expect(LoginItem.reconciled(persisted: true, status: .enabled))
    }

    /// The item exists and is waiting on the user in System Settings — reporting "off" would
    /// invite a re-register that changes nothing.
    @Test("an item awaiting approval reports on")
    func approvalPendingReportsOn() {
        #expect(LoginItem.reconciled(persisted: false, status: .requiresApproval))
        #expect(LoginItem.reconciled(persisted: true, status: .requiresApproval))
    }

    /// The dev-build case that made the toggle lie: nothing is registered, so the toggle must
    /// stop claiming otherwise.
    @Test("no registered item reports off, even when the setting said on")
    func unregisteredCorrectsThePersistedValue() {
        #expect(LoginItem.reconciled(persisted: true, status: .notRegistered) == false)
        #expect(LoginItem.reconciled(persisted: true, status: .notFound) == false)
        #expect(LoginItem.reconciled(persisted: false, status: .notFound) == false)
    }

    @Test("a build that can't register says so")
    func hintExplainsAnUnregisterableBuild() {
        #expect((LoginItem.installHint != nil) == (LoginItem.isInstalled == false))
    }
}

import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import Testing

@testable import VikyVoice

@Suite("Theme boundary and settings", IsolatedSettings())
struct ThemeBoundaryTests {
    @Test("appTheme defaults to Folio and persists Prism in isolated settings")
    func themeDefaultsAndPersistence() {
        #expect(SettingsKeys.appTheme == "appTheme")
        #expect(SettingsDefaults.appTheme == .folio)
        #expect(SettingsPreferences.theme == .folio)

        SettingsPreferences.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        #expect(SettingsPreferences.theme == .prism)

        SettingsPreferences.defaults.set("unknown-theme", forKey: SettingsKeys.appTheme)
        #expect(SettingsPreferences.theme == .folio)
    }

    @Test("Theme compares equal by color set and exposes distinct light and dark palettes for all sets")
    func themeEqualityAndPalettes() {
        #expect(Theme.named(.folio) == .folio)
        #expect(Theme.named(.prism) == .prism)
        #expect(Theme.folio != Theme.prism)
        #expect(Theme.named(.lilac) != Theme.named(.carbon))
        #expect(Theme.named(.dusk) != Theme.named(.lagoon))

        for colors in ThemeColors.allCases {
            let theme = Theme.named(colors)
            #expect(theme.palette.ink(.title, for: .light) != theme.palette.ink(.title, for: .dark))
            #expect(theme.palette.fill(.page, for: .light) != theme.palette.fill(.page, for: .dark))
            #expect(theme.palette.fill(.card, for: .light) != theme.palette.fill(.card, for: .dark))
        }
    }

    @Test("AppearanceMode orders Dark, Light, Auto and defaults to system")
    func appearanceModeOrderAndDefault() {
        #expect(AppearanceMode.allCases == [.dark, .light, .system])
        #expect(AppearanceMode.allCases.map(\.label) == ["Dark", "Light", "Auto"])
        #expect(SettingsDefaults.appearanceMode == .system)
        #expect(SettingsPreferences.appearanceMode == .system)

        SettingsPreferences.defaults.set("unknown-mode", forKey: SettingsKeys.appearanceMode)
        #expect(SettingsPreferences.appearanceMode == .system)
    }

    @Test("themeColors rejects cross-theme or unknown stored values and remembers each theme independently")
    func themeColorsValidationAndPerThemeMemory() {
        let defaults = SettingsPreferences.defaults

        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(ThemeColors.lagoon.rawValue, forKey: SettingsKeys.folioColors)
        #expect(SettingsPreferences.themeColors == .lilac)

        defaults.set("nonexistent-colors", forKey: SettingsKeys.folioColors)
        #expect(SettingsPreferences.themeColors == .lilac)

        defaults.set(ThemeColors.carbon.rawValue, forKey: SettingsKeys.folioColors)
        #expect(SettingsPreferences.themeColors == .carbon)

        defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(ThemeColors.quince.rawValue, forKey: SettingsKeys.prismColors)
        #expect(SettingsPreferences.themeColors == .dusk)

        defaults.set("nonexistent-colors", forKey: SettingsKeys.prismColors)
        #expect(SettingsPreferences.themeColors == .dusk)

        defaults.set(ThemeColors.laser.rawValue, forKey: SettingsKeys.prismColors)
        #expect(SettingsPreferences.themeColors == .laser)

        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        #expect(SettingsPreferences.themeColors == .carbon)

        defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        #expect(SettingsPreferences.themeColors == .laser)
    }

    @Test("Appearance pane sits directly after General with expected title and icon")
    func appearancePanePlacement() {
        #expect(Pane.settings.count >= 2)
        #expect(Pane.settings[0] == .general)
        #expect(Pane.settings[1] == .appearance)
        #expect(Pane.appearance.title == "Appearance")
        #expect(Pane.appearance.icon == "paintpalette")
    }

    @Test("ThemeMotion returns nil for every curve when Reduce Motion is enabled")
    func themeMotionHonorsReduceMotion() {
        for theme in [Theme.folio, Theme.prism] {
            for curve in [ThemeMotion.Curve.quick, .toggle, .reveal] {
                #expect(theme.motion.animation(curve, reduceMotion: true) == nil)
                #expect(theme.motion.animation(curve, reduceMotion: false) != nil)
            }
        }
    }

    @Test("baked Folio light and dark paper grain assets load from the module resource bundle")
    func folioGrainLoads() {
        #expect(ThemeGrain.cgImage != nil)
        #expect(ThemeGrain.tileImage != nil)
        #expect(ThemeGrain.darkCGImage != nil)
        #expect(ThemeGrain.darkTileImage != nil)
    }

    @Test("all 16 theme looks preserve 4.5:1 text contrast and 3:1 icon and control-edge contrast")
    func allSixteenLooksPreserveContrast() {
        for colors in ThemeColors.allCases {
            let theme = Theme.named(colors)
            let palette = theme.palette
            for scheme in [ColorScheme.light, .dark] {
                if colors.theme == .prism {
                    #expect(
                        palette.fill(.errorFill, for: scheme) != palette.fill(.dangerFill, for: scheme),
                        "Prism \(colors.rawValue).\(scheme) must separate errorFill from neutral dangerFill"
                    )
                } else {
                    #expect(
                        palette.fill(.errorFill, for: scheme) == palette.fill(.dangerFill, for: scheme),
                        "Folio \(colors.rawValue).\(scheme) shares errorFill and dangerFill"
                    )
                }

                let window = palette.fill(.window, for: scheme).opaque
                let page = Self.composite(palette.fill(.page, for: scheme), over: window)
                let card = Self.composite(palette.fill(.card, for: scheme), over: page)
                let sheet = palette.fill(.sheet, for: scheme).opaque
                let menu = palette.fill(.menu, for: scheme).opaque
                let well = Self.composite(palette.fill(.well, for: scheme), over: card)
                let control = Self.composite(palette.fill(.control, for: scheme), over: card)
                let controlHover = Self.composite(palette.fill(.controlHover, for: scheme), over: card)
                let badge = Self.composite(palette.fill(.badgeFill, for: scheme), over: card)
                let selected = Self.composite(palette.fill(.selected, for: scheme), over: card)
                let sidebarSelected = Self.composite(palette.fill(.sidebarSelected, for: scheme), over: window)
                let sidebarHover = Self.composite(palette.fill(.sidebarHover, for: scheme), over: window)
                let accentFill = palette.fill(.accentFill, for: scheme).opaque
                let selectedHover = palette.fill(.selectedHover, for: scheme).opaque
                let dangerButton = Self.composite(palette.fill(.dangerFill, for: scheme), over: card)
                let closeButton = Self.composite(palette.fill(.closeFill, for: scheme), over: page)

                let heading = palette.ink(.heading, for: scheme)
                let title = palette.ink(.title, for: scheme)
                let label = palette.ink(.label, for: scheme)
                let faint = palette.ink(.faint, for: scheme)
                let accent = palette.ink(.accent, for: scheme)
                let onAccent = palette.ink(.onAccent, for: scheme)
                let sidebarLabel = palette.ink(.sidebarLabel, for: scheme)
                let sidebarBrand = palette.ink(.sidebarBrand, for: scheme)
                let onSidebarSelected = palette.ink(.onSidebarSelected, for: scheme)
                let danger = palette.ink(.danger, for: scheme)
                let warning = palette.ink(.warning, for: scheme)
                let success = palette.ink(.success, for: scheme)

                let errorFill = palette.fill(.errorFill, for: scheme)
                let warningFill = palette.fill(.warningFill, for: scheme)
                let successFill = palette.fill(.successFill, for: scheme)
                let focusRing = palette.fill(.focusRing, for: scheme).opaque
                let trackOn = palette.fill(.trackOn, for: scheme).opaque
                let thumbOn = palette.fill(.thumbOn, for: scheme).opaque

                let tag = "\(colors.rawValue).\(scheme)"

                for (name, backdrop) in [("page", page), ("card", card), ("sheet", sheet)] {
                    #expect(Self.contrastRatio(heading, backdrop) >= 4.5, "\(tag) heading on \(name)")
                }

                for (name, backdrop) in [
                    ("page", page), ("card", card), ("sheet", sheet), ("menu", menu), ("well", well),
                ] {
                    #expect(Self.contrastRatio(title, backdrop) >= 4.5, "\(tag) title on \(name)")
                    #expect(Self.contrastRatio(label, backdrop) >= 4.5, "\(tag) label on \(name)")
                    #expect(Self.contrastRatio(faint, backdrop) >= 4.5, "\(tag) faint on \(name)")
                }

                for (name, backdrop) in [("page", page), ("card", card), ("sheet", sheet), ("menu", menu)] {
                    #expect(Self.contrastRatio(accent, backdrop) >= 4.5, "\(tag) accent on \(name)")
                    let errorSurface = Self.composite(errorFill, over: backdrop)
                    #expect(Self.contrastRatio(danger, errorSurface) >= 4.5, "\(tag) danger on errorFill/\(name)")
                    let warningSurface = Self.composite(warningFill, over: backdrop)
                    #expect(Self.contrastRatio(warning, warningSurface) >= 4.5, "\(tag) warning on warningFill/\(name)")
                    let successSurface = Self.composite(successFill, over: backdrop)
                    #expect(Self.contrastRatio(success, successSurface) >= 4.5, "\(tag) success on successFill/\(name)")
                }

                #expect(Self.contrastRatio(danger, dangerButton) >= 4.5, "\(tag) danger on dangerFill")
                #expect(Self.contrastRatio(onAccent, accentFill) >= 4.5, "\(tag) onAccent on accentFill")
                #expect(Self.contrastRatio(onAccent, selectedHover) >= 4.5, "\(tag) onAccent on selectedHover")
                #expect(Self.contrastRatio(sidebarBrand, window) >= 4.5, "\(tag) sidebarBrand on window")
                #expect(Self.contrastRatio(sidebarLabel, window) >= 4.5, "\(tag) sidebarLabel on window")
                #expect(
                    Self.contrastRatio(onSidebarSelected, sidebarSelected) >= 4.5,
                    "\(tag) onSidebarSelected on sidebarSelected"
                )

                if colors.theme == .folio {
                    #expect(Self.contrastRatio(accent, control) >= 4.5, "\(tag) accent on control")
                    #expect(Self.contrastRatio(accent, controlHover) >= 4.5, "\(tag) accent on controlHover")
                    #expect(Self.contrastRatio(onAccent, selected) >= 4.5, "\(tag) onAccent on selected")
                    #expect(
                        Self.contrastRatio(sidebarBrand, sidebarHover) >= 4.5, "\(tag) sidebarBrand on sidebarHover")
                } else {
                    #expect(Self.contrastRatio(title, control) >= 4.5, "\(tag) title on control")
                    #expect(Self.contrastRatio(title, controlHover) >= 4.5, "\(tag) title on controlHover")
                    #expect(Self.contrastRatio(title, selected) >= 4.5, "\(tag) title on selected")
                    #expect(Self.contrastRatio(title, sidebarHover) >= 4.5, "\(tag) title on sidebarHover")
                }

                #expect(Self.contrastRatio(focusRing, page) >= 3.0, "\(tag) focusRing on page")
                #expect(Self.contrastRatio(focusRing, card) >= 3.0, "\(tag) focusRing on card")
                #expect(Self.contrastRatio(thumbOn, trackOn) >= 3.0, "\(tag) thumbOn on trackOn")
                #expect(Self.contrastRatio(accent, badge) >= 3.0, "\(tag) badge icon")
                #expect(Self.contrastRatio(label, closeButton) >= 3.0, "\(tag) close icon")
                #expect(Self.contrastRatio(label, card) >= 3.0, "\(tag) radio ring on card")
                if colors.theme == .prism {
                    #expect(Self.contrastRatio(accent, sidebarSelected) >= 3.0, "\(tag) sidebar selected icon")
                }

                let speakerPairs =
                    colors.theme == .folio ? MeetingSpeakerPalette.folioPairs : MeetingSpeakerPalette.prismPairs
                for (index, pair) in speakerPairs.enumerated() {
                    let speaker = pair.resolved(for: scheme)
                    #expect(Self.contrastRatio(speaker, page) >= 4.5, "\(tag) speaker[\(index)] on page")
                    #expect(Self.contrastRatio(speaker, card) >= 4.5, "\(tag) speaker[\(index)] on card")
                }
            }
        }
    }

    private static func composite(_ fg: Color.Resolved, over bg: Color.Resolved) -> Color.Resolved {
        let a = fg.opacity
        return Color.Resolved(
            colorSpace: .sRGB,
            red: fg.red * a + bg.red * (1 - a),
            green: fg.green * a + bg.green * (1 - a),
            blue: fg.blue * a + bg.blue * (1 - a),
            opacity: 1
        )
    }

    private static func contrastRatio(_ first: Color.Resolved, _ second: Color.Resolved) -> Double {
        let l1 = relativeLuminance(first)
        let l2 = relativeLuminance(second)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private static func relativeLuminance(_ color: Color.Resolved) -> Double {
        func linear(_ channel: Float) -> Double {
            let value = Double(min(max(channel, 0), 1))
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }
}

extension Color.Resolved {
    fileprivate var opaque: Color.Resolved {
        Color.Resolved(colorSpace: .sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

@MainActor
@Suite("Data removal honesty", IsolatedSettings())
struct DataRemovalHonestyTests {
    private struct SimulatedTrashError: Error {}

    @Test("partial file and Keychain failures report honestly and re-apply appearance after clearing defaults")
    func partialRemovalReportsFilesAndKeychain() throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "removal-\(UUID().uuidString)")
        let modelsURL = root.appending(path: "Models")
        let dataURL = root.appending(path: "AppData")
        try FileManager.default.createDirectory(at: modelsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        SettingsPreferences.defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        var appearanceApplied = 0

        let locations = [
            AppDataLocations.Location(
                id: "models", name: "Downloaded Models", detail: "Models", url: modelsURL, isOwned: true),
            AppDataLocations.Location(
                id: "appsupport", name: "App Data", detail: "Data", url: dataURL, isOwned: true),
        ]

        let result = AppDataLocations.removeAllDataDetailed(
            locations: locations,
            trashItem: { url in
                if url == modelsURL { throw SimulatedTrashError() }
                try FileManager.default.removeItem(at: url)
            },
            removeHousekeeping: { _ in },
            removeKeychain: { false },
            unregisterLoginItem: {},
            applyAppearance: { appearanceApplied += 1 }
        )

        #expect(!result.isComplete)
        #expect(result.failedFiles == ["Downloaded Models"])
        #expect(result.keychainFailed)
        #expect(result.allFailures == ["Downloaded Models", "Keychain items"])
        #expect(appearanceApplied == 1)
        #expect(SettingsPreferences.theme == .folio)
    }

    @Test("complete removal reports complete when files and Keychain succeed")
    func completeRemovalSucceeds() throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "removal-ok-\(UUID().uuidString)")
        let dataURL = root.appending(path: "AppData")
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let locations = [
            AppDataLocations.Location(
                id: "appsupport", name: "App Data", detail: "Data", url: dataURL, isOwned: true)
        ]

        let result = AppDataLocations.removeAllDataDetailed(
            locations: locations,
            trashItem: { try FileManager.default.removeItem(at: $0) },
            removeHousekeeping: { _ in },
            removeKeychain: { true },
            unregisterLoginItem: {},
            applyAppearance: {}
        )

        #expect(result.isComplete)
        #expect(result.allFailures.isEmpty)
    }

    @Test("a child folder trashed along with its parent is not reported as a failure")
    func childFolderTrashedWithParentIsNotReportedAsFailure() throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "removal-nested-\(UUID().uuidString)")
        let appDataURL = root.appending(path: "AppData")
        let modelsURL = appDataURL.appending(path: "Models")
        try FileManager.default.createDirectory(at: modelsURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let locations = [
            AppDataLocations.Location(
                id: "models", name: "Downloaded Models", detail: "Models", url: modelsURL, isOwned: true),
            AppDataLocations.Location(
                id: "appsupport", name: "App Data", detail: "Data", url: appDataURL, isOwned: true,
                excluding: [modelsURL]),
        ]

        let result = AppDataLocations.removeAllDataDetailed(
            locations: locations,
            trashItem: { url in
                if url == modelsURL { throw SimulatedTrashError() }
                try FileManager.default.removeItem(at: url)
            },
            removeHousekeeping: { _ in },
            removeKeychain: { true },
            unregisterLoginItem: {},
            applyAppearance: {}
        )

        #expect(result.isComplete)
        #expect(result.failedFiles.isEmpty)
        #expect(result.allFailures.isEmpty)

        try FileManager.default.createDirectory(at: modelsURL, withIntermediateDirectories: true)
        let bothFailed = AppDataLocations.removeAllDataDetailed(
            locations: locations,
            trashItem: { _ in throw SimulatedTrashError() },
            removeHousekeeping: { _ in },
            removeKeychain: { true },
            unregisterLoginItem: {},
            applyAppearance: {}
        )
        #expect(!bothFailed.isComplete)
        #expect(bothFailed.failedFiles == ["Downloaded Models", "App Data"])
    }
}

@MainActor
@Suite("Update check honesty")
struct UpdateCheckHonestyTests {
    private struct FakeUpdateError: LocalizedError {
        var errorDescription: String? { "Network connection lost." }
    }

    @Test("unknown, checking, failed and up-to-date states stay distinct")
    func honestUpdateStates() throws {
        let suite = "UpdateCheckHonestyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        #expect(checker.checkState == .unknown)
        #expect(UpdateStatus(state: checker.checkState).label == "Version \(AppVersion.current)")

        checker.noteCheckStarted()
        #expect(checker.checkState == .checking)
        #expect(UpdateStatus(state: checker.checkState).label == "Checking…")

        checker.noteCycleFinished(error: FakeUpdateError())
        #expect(checker.checkState == .failed("Network connection lost."))
        #expect(checker.lastChecked == nil)
        #expect(UpdateStatus(state: checker.checkState).label == "Check failed")

        checker.noteCheckStarted()
        checker.noteNoUpdate()
        checker.noteCycleFinished(error: nil)
        #expect(checker.checkState == .upToDate)
        #expect(checker.lastChecked != nil)
        #expect(UpdateStatus(state: checker.checkState).label == "Up to date")

        checker.noteUpdateFound()
        #expect(checker.checkState == .updateAvailable)
        #expect(UpdateStatus(state: checker.checkState).label == "Update available")
    }

    @Test("a relaunch keeps the time of the last check without claiming its result")
    func relaunchRemembersLastCheck() throws {
        let suite = "UpdateCheckHonestyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let earlier = Date(timeIntervalSince1970: 1_800_000_000)

        let checker = UpdateChecker(defaults: defaults)
        checker.noteLaunched(lastCheck: earlier)
        #expect(checker.lastChecked == earlier)
        #expect(checker.checkState == .unknown)

        checker.noteCheckStarted()
        checker.noteNoUpdate()
        checker.noteCycleFinished(error: nil)
        let fresh = try #require(checker.lastChecked)
        checker.noteLaunched(lastCheck: earlier)
        #expect(checker.lastChecked == fresh)
    }

    @Test("dismissing or cancelling an available update never reports up to date")
    func dismissingOrCancellingAvailableUpdateNeverReportsUpToDate() throws {
        let suite = "UpdateCheckHonestyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        checker.noteCheckStarted()
        checker.noteNoUpdate()
        checker.noteCycleFinished(error: nil)
        #expect(checker.checkState == .upToDate)
        #expect(checker.lastChecked != nil)

        checker.noteCheckStarted()
        checker.noteUpdateFound()
        #expect(checker.updateAvailable)
        #expect(checker.checkState == .updateAvailable)

        checker.noteSessionFinished()
        #expect(!checker.updateAvailable)
        #expect(checker.checkState != .upToDate)
        #expect(checker.checkState == .updateAvailable)
        checker.noteCycleFinished(error: nil)
        #expect(checker.checkState != .upToDate)
        #expect(checker.checkState == .updateAvailable)

        checker.noteCheckStarted()
        checker.noteUpdateFound()
        checker.noteSessionFinished()
        let cancelled = NSError(domain: UpdateChecker.errorDomain, code: 4007)
        checker.noteCycleFinished(error: cancelled)
        #expect(!checker.updateAvailable)
        #expect(checker.checkState != .upToDate)
        #expect(checker.checkState == .updateAvailable)

        let fresh = UpdateChecker(defaults: defaults)
        fresh.noteCheckStarted()
        fresh.noteCycleFinished(error: nil)
        #expect(fresh.checkState != .upToDate)
    }
}

@Suite("Login item state honesty")
struct LoginItemStateTests {
    @Test("uninstalled builds report unavailable and never report toggle on")
    func uninstalledReportsUnavailable() {
        let state = LoginItem.state(isInstalled: false, status: .notRegistered)
        if case .unavailable(let hint) = state {
            #expect(hint.contains("Applications"))
        } else {
            Issue.record("Expected unavailable state, got \(state)")
        }
        #expect(!state.isToggleOn)
    }

    @Test("installed builds distinguish enabled, requiresApproval and disabled")
    func installedStates() {
        #expect(LoginItem.state(isInstalled: true, status: .enabled) == .enabled)
        #expect(LoginItem.state(isInstalled: true, status: .requiresApproval) == .requiresApproval)
        #expect(LoginItem.state(isInstalled: true, status: .notRegistered) == .disabled)
        #expect(LoginItem.state(isInstalled: true, status: .requiresApproval).isToggleOn)
        #expect(!LoginItem.state(isInstalled: true, status: .notRegistered).isToggleOn)
    }

    @Test("a failed change keeps its error and puts the toggle back to what macOS has registered")
    @MainActor
    func failedChangeKeepsErrorAndRealState() {
        let enabling = LoginItem.request(true, update: { _ in .failed("denied") }, actual: { .disabled })
        #expect(enabling.state == .failed("denied"))
        #expect(!enabling.isOn)

        let disabling = LoginItem.request(false, update: { _ in .failed("denied") }, actual: { .enabled })
        #expect(disabling.state == .failed("denied"))
        #expect(disabling.isOn)

        let approved = LoginItem.request(true, update: { _ in .requiresApproval }, actual: { .disabled })
        #expect(approved.state == .requiresApproval)
        #expect(approved.isOn)
    }
}

@MainActor
@Suite("Toast center priority and auto-dismiss")
struct ToastCenterTests {
    @Test("confirmations announce to VoiceOver and auto-dismiss after delay")
    func confirmationAutoDismisses() async {
        var announcements: [String] = []
        let center = ToastCenter(autoDismissDelay: .milliseconds(60)) { announcements.append($0) }

        let toast = center.show(.confirmation, "Copied to clipboard")
        #expect(toast != nil)
        #expect(center.current?.message == "Copied to clipboard")
        #expect(announcements == ["Copied to clipboard"])

        let cleared = await waitForObserved(within: .seconds(1)) { center.current == nil }
        #expect(cleared)
    }

    @Test("persistent error is never replaced by a confirmation and waits for dismissal")
    func errorOutranksConfirmation() async {
        var announcements: [String] = []
        let center = ToastCenter(autoDismissDelay: .milliseconds(40)) { announcements.append($0) }

        let errorToast = center.show(.error, "Could not save preset", actionTitle: "Retry") {}
        #expect(errorToast != nil)

        let ignored = center.show(.confirmation, "Copied")
        #expect(ignored == nil)
        #expect(center.current == errorToast)
        #expect(announcements == ["Could not save preset"])

        let staleID = UUID()
        center.dismiss(id: staleID)
        #expect(center.current == errorToast)

        center.dismiss(id: errorToast?.id)
        #expect(center.current == nil)
    }
}

@MainActor
@Suite("Theme appearance switching", .serialized, IsolatedSettings())
struct ThemeAppearanceSwitchTests {
    @Test("ThemeAppearance maps dark, light and system modes onto NSApp.appearance")
    func appearanceTracksMode() {
        _ = NSApplication.shared
        let original = NSApp.appearance
        defer { NSApp.appearance = original }

        ThemeAppearance.apply(.dark)
        #expect(NSApp.appearance?.name == .darkAqua)

        ThemeAppearance.apply(.light)
        #expect(NSApp.appearance?.name == .aqua)

        ThemeAppearance.apply(.system)
        #expect(NSApp.appearance == nil)
    }

    @Test("MainWindowView propagates AppearanceMode and color-set changes to an open window for both themes")
    func mainWindowSwitchesModeAndColorsLive() {
        _ = NSApplication.shared
        let original = NSApp.appearance
        defer { NSApp.appearance = original }

        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(AppearanceMode.system.rawValue, forKey: SettingsKeys.appearanceMode)

        let appState = AppState(store: isolated.store)
        let keychain = InMemoryKeychain()
        let hosting = NSHostingView(
            rootView: MainWindowView(appState: appState, initialPane: .appearance, keychainBackend: keychain)
                .defaultAppStorage(defaults)
        )
        hosting.sizingOptions = []
        let window = GlassWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 750),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer { window.close() }

        hosting.frame = NSRect(x: 0, y: 0, width: 940, height: 750)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(NSApp.appearance == nil)

        defaults.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(NSApp.appearance?.name == .darkAqua)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)

        defaults.set(ThemeColors.carbon.rawValue, forKey: SettingsKeys.folioColors)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(SettingsPreferences.themeColors == .carbon)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)

        defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(NSApp.appearance?.name == .aqua)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)

        defaults.set(AppTheme.prism.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(ThemeColors.lagoon.rawValue, forKey: SettingsKeys.prismColors)
        defaults.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(SettingsPreferences.theme == .prism)
        #expect(SettingsPreferences.themeColors == .lagoon)
        #expect(NSApp.appearance?.name == .darkAqua)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)

        defaults.set(AppearanceMode.system.rawValue, forKey: SettingsKeys.appearanceMode)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(NSApp.appearance == nil)
    }
}

import Foundation
import Observation

/// The trial → subscription lifecycle, as a phase. `daysLeft` is carried on `.trial` so the UI can
/// render the countdown without re-deriving it. Pure value type — no SwiftUI, no network — so it's
/// trivially unit-testable.
enum LicensePhase: Equatable, Sendable {
    case trial(daysLeft: Int)
    case active
    case lapsed
}

/// Pure license resolution: given the persisted trial start, whether a key is stored, and (stubbed)
/// subscription validity, decide the phase. No I/O — the `LicenseManager` below owns persistence and
/// feeds these inputs in, so this stays a deterministic function the tests can pin down.
enum LicenseState {
    /// Free-trial length (7-day trial → monthly subscription).
    static let trialDays = 7

    /// A stored, valid key is `.active` regardless of the clock; otherwise the phase follows the
    /// trial's calendar-day countdown from `trialStart`, `.lapsed` once it's spent. `daysLeft` is
    /// the full days remaining after today (0 = last day). A clock rolled back before `trialStart`
    /// clamps to Day 1 rather than granting extra days.
    static func resolve(
        now: Date, trialStart: Date, hasLicenseKey: Bool, subscriptionValid: Bool,
        trialDays: Int = LicenseState.trialDays, calendar: Calendar = .current
    ) -> LicensePhase {
        if hasLicenseKey && subscriptionValid { return .active }
        let day = dayNumber(now: now, trialStart: trialStart, calendar: calendar)
        return day <= trialDays ? .trial(daysLeft: trialDays - day) : .lapsed
    }

    /// 1-based calendar day of the trial: Day 1 = the install day, regardless of the
    /// install time-of-day. A clock rolled back before the install day clamps to Day 1
    /// rather than granting extra days.
    static func dayNumber(now: Date, trialStart: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: trialStart)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        return max(0, days) + 1
    }

    /// Masks a dash-grouped key for display, keeping the first two and last group and hiding the
    /// middle (e.g. `VIKY-3F8A-••••-••••-4T9K`). Keys too short to mask are returned unchanged.
    static func mask(_ key: String) -> String {
        let groups = key.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.count >= 4 else { return key }
        return groups.enumerated()
            .map { index, group in (index >= 2 && index < groups.count - 1) ? "••••" : String(group) }
            .joined(separator: "-")
    }

    #if DEBUG
        /// Maps the `licenseDebugPhase` QA override string to a phase (`trial`/`active`/`lapsed`), so all
        /// three states are reachable in a debug build without touching the clock or the Keychain.
        static func debugOverride(_ raw: String?) -> LicensePhase? {
            switch raw {
            case "trial": .trial(daysLeft: trialDays - 1)
            case "active": .active
            case "lapsed": .lapsed
            default: nil
            }
        }
    #endif
}

/// Owns license persistence and the resolved `phase` for the UI. A **local stub** for now: no Lemon
/// Squeezy calls — `activate`/`deactivate` just persist a key locally and re-resolve. The API is
/// shaped so a real client slots in behind it later: `activate` becomes the activate
/// endpoint, `resolvedPhase` gains an offline-grace validation step, and the trial stamp + key move
/// to the Keychain.
@MainActor
@Observable
final class LicenseManager {
    static let shared = LicenseManager()

    /// The resolved lifecycle phase. Recomputed on `activate`/`deactivate`/`refresh`.
    private(set) var phase: LicensePhase

    /// The raw stored key, or `nil` when none is stored. Drives `maskedKey` and the copy affordance.
    private(set) var licenseKey: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let trialStart: Date

    // License bookkeeping keys are local to this module — they're app state, not a user-facing
    // setting bound in a settings pane. The plan moves the trial stamp and the key into the Keychain
    // (so they survive a `defaults` reset); UserDefaults is the interim home.
    private enum Keys {
        static let trialStart = "licenseTrialStart"
        static let licenseKey = "licenseKey"
        #if DEBUG
            static let debugPhase = "licenseDebugPhase"
        #endif
    }

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        if let stored = defaults.object(forKey: Keys.trialStart) as? Date {
            trialStart = stored
        } else {
            // First-seen stamp: written once, on first read. Moves to the Keychain later.
            trialStart = now
            defaults.set(now, forKey: Keys.trialStart)
        }
        let storedKey = defaults.string(forKey: Keys.licenseKey)
        let resolvedKey = (storedKey?.isEmpty == false) ? storedKey : nil
        licenseKey = resolvedKey
        phase = Self.resolvedPhase(defaults: defaults, trialStart: trialStart, licenseKey: resolvedKey, now: now)
    }

    /// The last calendar day the trial covers (Day 7) — banner copy and the progress bar read this.
    var lastTrialDay: Date {
        let start = Calendar.current.startOfDay(for: trialStart)
        return Calendar.current.date(byAdding: .day, value: LicenseState.trialDays - 1, to: start) ?? trialStart
    }

    /// The stored key masked for display, or `nil` when no key is stored.
    var maskedKey: String? {
        guard let licenseKey, !licenseKey.isEmpty else { return nil }
        return LicenseState.mask(licenseKey)
    }

    /// Stub activation: persist the key locally and re-resolve. The real client calls Lemon Squeezy's
    /// activate endpoint and stores the key in the Keychain.
    func activate(key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        licenseKey = trimmed
        defaults.set(trimmed, forKey: Keys.licenseKey)
        refresh()
    }

    /// Frees this Mac's seat: drop the stored key and fall back to the trial timeline.
    func deactivate() {
        licenseKey = nil
        defaults.removeObject(forKey: Keys.licenseKey)
        refresh()
    }

    func refresh() {
        phase = Self.resolvedPhase(defaults: defaults, trialStart: trialStart, licenseKey: licenseKey)
    }

    private static func resolvedPhase(
        defaults: UserDefaults, trialStart: Date, licenseKey: String?, now: Date = Date()
    ) -> LicensePhase {
        #if DEBUG
            if let override = LicenseState.debugOverride(defaults.string(forKey: Keys.debugPhase)) {
                return override
            }
        #endif
        let hasKey = !(licenseKey ?? "").isEmpty
        // Stub: a locally-stored key is treated as a valid subscription. The real client validates
        // against Lemon Squeezy (activate/validate) with an offline grace window.
        return LicenseState.resolve(
            now: now, trialStart: trialStart, hasLicenseKey: hasKey, subscriptionValid: hasKey)
    }
}

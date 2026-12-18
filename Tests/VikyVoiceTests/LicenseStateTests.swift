import Foundation
import Testing

@testable import VikyVoice

/// Pure license-phase resolution plus the manager's persistence behaviour. The resolver tests pin a
/// fixed Gregorian calendar in `America/Los_Angeles` and build every date through `DateComponents`, so
/// they're deterministic regardless of the host machine's calendar/timezone — `resolve` counts calendar
/// days, not fixed-length 86,400-second days, and the DST case only means something under that
/// distinction. The manager tests run on an ephemeral `UserDefaults` suite so they leave no shared
/// on-disk state behind.
@Suite("License state")
struct LicenseStateTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return try #require(calendar.date(from: components))
    }

    // MARK: Phase resolution

    @Test("a fresh install lands on day 1 with a full trial ahead")
    func freshInstall() throws {
        let now = try Self.date(2026, 1, 1, 14, 30)
        #expect(LicenseState.dayNumber(now: now, trialStart: now, calendar: Self.calendar) == 1)
        #expect(
            LicenseState.resolve(
                now: now, trialStart: now, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 6))
    }

    @Test("2 days + 6 hours after a morning install lands on calendar day 3")
    func partialDayAfterMorningInstall() throws {
        let start = try Self.date(2026, 1, 1, 8, 0)
        let now = try Self.date(2026, 1, 3, 14, 0)
        #expect(LicenseState.dayNumber(now: now, trialStart: start, calendar: Self.calendar) == 3)
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 4))
    }

    @Test("an install at 23:30 crosses to day 2 after 1 hour — calendar midnight, not +24 h")
    func lateNightInstallCrossesMidnight() throws {
        let start = try Self.date(2026, 1, 1, 23, 30)
        let now = try Self.date(2026, 1, 2, 0, 30)
        #expect(LicenseState.dayNumber(now: now, trialStart: start, calendar: Self.calendar) == 2)
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 5))
    }

    @Test("day 7 is the last trial day; day 8 lapses, and stays lapsed after")
    func lastDayThenLapses() throws {
        let start = try Self.date(2026, 1, 1, 9, 0)

        let day7Morning = try Self.date(2026, 1, 7, 9, 0)
        #expect(
            LicenseState.resolve(
                now: day7Morning, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 0))

        let day8Start = try #require(
            Self.calendar.date(byAdding: .day, value: 7, to: Self.calendar.startOfDay(for: start)))
        #expect(
            LicenseState.resolve(
                now: day8Start, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .lapsed)

        let farFuture = try #require(Self.calendar.date(byAdding: .day, value: 30, to: start))
        #expect(
            LicenseState.resolve(
                now: farFuture, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .lapsed)
    }

    @Test("a clock rolled back before the trial start clamps to day 1, never granting extra days")
    func clockRolledBack() throws {
        let start = try Self.date(2026, 2, 10, 9, 0)
        let now = try #require(Self.calendar.date(byAdding: .day, value: -5, to: start))
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 6))
    }

    @Test("spring-forward DST: a 23-hour calendar day still counts as one day")
    func springForwardDST() throws {
        let start = try Self.date(2026, 3, 6, 10, 0)
        let now = try Self.date(2026, 3, 9, 9, 0)
        #expect(LicenseState.dayNumber(now: now, trialStart: start, calendar: Self.calendar) == 4)
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: false, subscriptionValid: false,
                calendar: Self.calendar) == .trial(daysLeft: 3))
    }

    @Test("a valid key is active regardless of where the trial clock sits")
    func activeKey() throws {
        let start = try Self.date(2026, 1, 1, 9, 0)
        let now = try #require(Self.calendar.date(byAdding: .day, value: 100, to: start))
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: true, subscriptionValid: true,
                calendar: Self.calendar) == .active)
    }

    @Test("a stored key with an invalid subscription falls back to the trial/lapsed timeline")
    func invalidSubscription() throws {
        let start = try Self.date(2026, 1, 1, 9, 0)
        let now = try #require(Self.calendar.date(byAdding: .day, value: 100, to: start))
        #expect(
            LicenseState.resolve(
                now: now, trialStart: start, hasLicenseKey: true, subscriptionValid: false,
                calendar: Self.calendar) == .lapsed)
    }

    @Test("masking keeps the first two and last group, hides the middle")
    func masking() {
        #expect(LicenseState.mask("VIKY-3F8A-1B2C-9D0E-4T9K") == "VIKY-3F8A-••••-••••-4T9K")
        #expect(LicenseState.mask("SHORT") == "SHORT")  // too short to mask meaningfully
    }

    // MARK: Manager persistence

    @MainActor
    @Test("the manager stamps the trial start once, and activation flips to active")
    func managerLifecycle() throws {
        let suite = "LicenseStateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = 12
        let now = try #require(Calendar.current.date(from: components))

        let manager = LicenseManager(defaults: defaults, now: now)
        #expect(manager.phase == .trial(daysLeft: 6))

        manager.activate(key: "VIKY-3F8A-1B2C-9D0E-4T9K")
        #expect(manager.phase == .active)
        #expect(manager.maskedKey == "VIKY-3F8A-••••-••••-4T9K")

        manager.deactivate()
        #expect(manager.phase == .trial(daysLeft: 6))  // back to the trial, stamp unchanged

        // A second manager on the same suite reuses the original stamp rather than re-stamping.
        let laterNow = try #require(Calendar.current.date(byAdding: .day, value: 3, to: now))
        let later = LicenseManager(defaults: defaults, now: laterNow)
        #expect(later.phase == .trial(daysLeft: 3))
    }

    #if DEBUG
        @Test("the DEBUG override maps each QA string to a phase")
        func debugOverride() {
            #expect(LicenseState.debugOverride("trial") == .trial(daysLeft: 6))
            #expect(LicenseState.debugOverride("active") == .active)
            #expect(LicenseState.debugOverride("lapsed") == .lapsed)
            #expect(LicenseState.debugOverride("bogus") == nil)
            #expect(LicenseState.debugOverride(nil) == nil)
        }

        @MainActor
        @Test("the manager honours the DEBUG phase override from defaults")
        func managerDebugOverride() throws {
            let suite = "LicenseStateTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("lapsed", forKey: "licenseDebugPhase")

            let manager = LicenseManager(defaults: defaults, now: Date())
            #expect(manager.phase == .lapsed)  // override wins over the fresh trial
        }
    #endif
}

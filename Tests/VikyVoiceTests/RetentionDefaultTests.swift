import Foundation
import Testing

@testable import VikyVoice

/// Guards the retention-limit read that `Store.trimToRetentionLimit` uses. `integer(forKey:)`
/// returns 0 for an absent key, and 0 means "unlimited" to the trim, so the documented
/// "Keep last 100" default silently never applied on a fresh profile. Reading through
/// `setting(_:default:)` resolves the absent key to `SettingsDefaults.maxRecordings` instead.
/// Runs on an ephemeral `UserDefaults` suite so it leaves no shared state.
@Suite("Retention-limit default read")
struct RetentionDefaultTests {
    @Test("an absent maxRecordings key resolves to the nonzero SettingsDefaults default, not 0")
    func absentKeyResolvesToDefault() throws {
        let suite = "retention-default-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // The trap the fix closes: the raw integer getter reads 0 (which the trim treats as
        // unlimited) for a key that was never written.
        #expect(defaults.integer(forKey: SettingsKeys.maxRecordings) == 0)
        // The fixed read yields the real default, which the trim then enforces.
        #expect(SettingsDefaults.maxRecordings > 0)
        #expect(
            defaults.setting(SettingsKeys.maxRecordings, default: SettingsDefaults.maxRecordings)
                == SettingsDefaults.maxRecordings)
    }

    @Test("an explicit 0 is preserved as unlimited")
    func explicitZeroIsPreserved() throws {
        let suite = "retention-default-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(0, forKey: SettingsKeys.maxRecordings)
        #expect(defaults.setting(SettingsKeys.maxRecordings, default: SettingsDefaults.maxRecordings) == 0)
    }
}

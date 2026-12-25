import Foundation
import Synchronization

enum SharedVocabulary {
    private static let lock = Mutex(())

    static func read(in defaults: UserDefaults = SettingsPreferences.defaults) -> String {
        lock.withLock { _ in
            migrate(in: defaults)
            return defaults.string(forKey: SettingsKeys.personalizationVocabulary)
                ?? SettingsDefaults.personalizationVocabulary
        }
    }

    static func write(_ value: String, in defaults: UserDefaults = SettingsPreferences.defaults) {
        lock.withLock { _ in
            migrate(in: defaults)
            defaults.set(value, forKey: SettingsKeys.personalizationVocabulary)
        }
    }

    private static func migrate(in defaults: UserDefaults) {
        guard !defaults.bool(forKey: SettingsKeys.personalizationVocabularyMigrated) else { return }
        if defaults.object(forKey: SettingsKeys.personalizationVocabulary) == nil {
            let legacy = [SettingsKeys.sttVocabulary, SettingsKeys.meetingVocabulary]
                .flatMap { VocabularyTerms.parse(defaults.string(forKey: $0) ?? "") }
            var seen: Set<String> = []
            let terms = legacy.filter { seen.insert($0).inserted }
            defaults.set(terms.joined(separator: "\n"), forKey: SettingsKeys.personalizationVocabulary)
        }
        defaults.set(true, forKey: SettingsKeys.personalizationVocabularyMigrated)
    }
}

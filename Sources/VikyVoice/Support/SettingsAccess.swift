import Foundation

extension UserDefaults {
    /// Typed read of a settings key, falling back to the caller's `SettingsDefaults` value when unset.
    /// Goes through `object(forKey:)` rather than the typed getters so an absent key yields the real
    /// default instead of `0`/`false`/`""`.
    func setting<T>(_ key: String, default fallback: T) -> T {
        object(forKey: key) as? T ?? fallback
    }
}

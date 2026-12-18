import Foundation

/// UI-free audio level and envelope math shared by capture, speech, and widget renderers.
enum AudioLevelMath {
    /// Sentinel for a source that has not produced a meter sample yet.
    static let unmeteredPeakLevel: Float = -160
    static let floorDB: Float = -50
    static let ceilingDB: Float = -6

    /// Maps a dBFS reading into perceptual 0...1 energy with a caller-selected curve.
    static func normalize(_ db: Float, floorDB: Float, ceilingDB: Float, curve: Float) -> Float {
        guard db.isFinite else { return 0 }
        let clamped = min(ceilingDB, max(floorDB, db))
        let linear = (clamped - floorDB) / (ceilingDB - floorDB)
        return pow(linear, curve)
    }

    /// The shared meter curve used for normalized speech playback levels.
    static func normalizeLevel(_ db: Float) -> Float {
        normalize(db, floorDB: floorDB, ceilingDB: ceilingDB, curve: 0.6)
    }

    /// A one-pole follower with fast speech onset and a slower release.
    static func follow(
        current: Float, target: Float, deltaTime: Float, attack: Float, release: Float
    ) -> Float {
        let current = min(1, max(0, current))
        let target = min(1, max(0, target))
        let dt = max(0, deltaTime)
        let tau = target > current ? attack : release
        let response = 1 - exp(-dt / max(0.0001, tau))
        return min(1, max(0, current + (target - current) * response))
    }
}

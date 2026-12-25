import AppKit
import Synchronization

// macOS system sounds: the available names (for a Settings picker) + name-based playback.
// The set is filesystem-derived (it has shifted across OS versions and user-installed
// sounds live in ~/Library/Sounds), so this is read live, not hardcoded.
enum SystemSounds {
    private static let directories = [
        URL(fileURLWithPath: "/System/Library/Sounds"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Sounds"),
    ]

    private struct CacheState {
        var cached: [String]?
        var enumeratorOverride: (@Sendable () -> [String])?
    }

    private static let cacheState = Mutex(CacheState())

    static func cachedAvailable() -> [String]? {
        cacheState.withLock { $0.cached }
    }

    static func warm() {
        let needsLoad = cacheState.withLock { $0.cached == nil }
        guard needsLoad else { return }
        Task.detached(priority: .utility) {
            _ = await loadAvailable(forceRefresh: false)
        }
    }

    static func loadAvailable(forceRefresh: Bool = false) async -> [String] {
        if !forceRefresh, let cached = cacheState.withLock({ $0.cached }) {
            return cached
        }
        return await Task.detached(priority: .utility) {
            let override = cacheState.withLock { $0.enumeratorOverride }
            let names = override?() ?? available()
            cacheState.withLock { $0.cached = names }
            return names
        }.value
    }

    static func setEnumeratorForTesting(_ enumerator: (@Sendable () -> [String])?) {
        cacheState.withLock {
            $0.enumeratorOverride = enumerator
            $0.cached = nil
        }
    }

    static func available() -> [String] {
        var seen = Set<String>()
        return
            directories
            .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "aiff" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { seen.insert($0).inserted }
            .sorted()
    }

    @MainActor private static var preview: NSSound?  // retained during playback so it isn't freed mid-sound

    @MainActor static func play(_ name: String, outputDeviceUID: String? = nil) {
        guard !name.isEmpty, let named = NSSound(named: NSSound.Name(name)) else { return }
        let sound: NSSound
        if let outputDeviceUID {
            guard let copy = named.copy() as? NSSound, copy !== named else { return }
            copy.playbackDeviceIdentifier = outputDeviceUID
            sound = copy
        } else {
            sound = named
        }
        preview?.stop()
        preview = sound
        sound.play()
    }
}

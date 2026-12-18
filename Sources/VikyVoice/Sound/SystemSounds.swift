import AppKit

// macOS system sounds: the available names (for a Settings picker) + name-based playback.
// The set is filesystem-derived (it has shifted across OS versions and user-installed
// sounds live in ~/Library/Sounds), so this is read live, not hardcoded.
enum SystemSounds {
    private static let directories = [
        URL(fileURLWithPath: "/System/Library/Sounds"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Sounds"),
    ]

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

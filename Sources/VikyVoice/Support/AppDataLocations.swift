import AppKit
import FluidAudio
import Foundation
import ServiceManagement

/// Every place the app writes outside its own bundle — the one list both Settings → Storage and
/// `scripts/uninstall.sh` work from, so a new cache can't be added in one place and forgotten in
/// the other.
///
/// This exists because dragging the app to the Trash removes the bundle and nothing else: models
/// alone can run to several gigabytes and would sit there indefinitely with no hint of where.
enum AppDataLocations {

    struct Location: Identifiable, Sendable {
        let id: String
        let name: String
        /// What lives here, in the user's terms — not a path restatement.
        let detail: String
        let url: URL
        /// Removed by "Remove All Data". False for a directory shared with other software, which
        /// this app doesn't own and must not delete out from under it.
        let isOwned: Bool
        /// Subtrees listed as rows of their own, so their bytes aren't counted twice. Models now
        /// sit *inside* Application Support, which is right for uninstalling — one folder holds
        /// everything — but means "App Data" contains the models row unless it says otherwise.
        var excluding: [URL] = []
    }

    /// Everything downloadable lives under one directory inside the app's own Application Support
    /// folder, which is where Apple says app data belongs and — more to the point — means removing
    /// the app's data is removing one folder.
    ///
    /// The two engines get their own subdirectory rather than sharing one: each hands its base to a
    /// different downloader (`HubApi` for WhisperKit, `ModelHub` for FluidAudio) that lays out repo
    /// subdirectories its own way, and letting those interleave would make the split unpickable
    /// later.
    nonisolated static var modelsDirectory: URL {
        Store.appSupportDirectory.appending(path: "Models")
    }

    /// `downloadBase` handed to WhisperKit. Left unset it defaults to `~/Documents/huggingface` —
    /// inside *Documents*, where iCloud Drive's Documents syncing can pick up a gigabyte of model
    /// weights and where nobody would think to look for one.
    nonisolated static var whisperModelsDirectory: URL {
        modelsDirectory.appending(path: "whisperkit")
    }

    /// FluidAudio's root — the analogue of the `FluidAudio/` folder it used to make in Application
    /// Support. Its downloaders disagree about which level they take: PocketTTS wants this and
    /// appends `Models/<repo>` itself, while Kokoro, Supertonic and `ModelHub` take the `Models`
    /// directory directly. Keeping both levels preserves the layout underneath, which is what makes
    /// migrating a plain directory move.
    nonisolated static var fluidAudioRoot: URL {
        modelsDirectory.appending(path: "fluidaudio")
    }

    /// Base handed to FluidAudio's `ModelHub`, which appends each repo's own folder name.
    nonisolated static var fluidAudioModelsDirectory: URL {
        fluidAudioRoot.appending(path: PocketTtsConstants.defaultModelsSubdirectory)
    }

    nonisolated static var textModelsDirectory: URL {
        modelsDirectory.appending(path: "text")
    }

    nonisolated static var parakeetModelDirectory: URL {
        guard Store.appSupportDirectoryOverride != nil else { return AsrModels.defaultCacheDirectory(for: .v3) }
        return fluidAudioModelsDirectory.appending(path: Repo.parakeetV3.folderName)
    }

    nonisolated static var cohereModelDirectory: URL {
        fluidAudioModelsDirectory.appending(path: Repo.cohereTranscribeCoreml.folderName)
    }

    /// Exact directory passed to FluidAudio's diarizer loader, derived from its own folder name.
    nonisolated static var diarizerModelDirectory: URL {
        fluidAudioModelsDirectory.appending(path: Repo.diarizer.folderName)
    }

    /// Root handed to the Nemotron diarizer provisioner and loader, which append the repo folder.
    nonisolated static var nemotronDiarizerRootDirectory: URL {
        fluidAudioModelsDirectory
    }

    /// Keeps the models directory out of Time Machine and iCloud. Model weights are large and
    /// re-downloadable, so backing them up wastes the user's backup budget on bytes Hugging Face
    /// already holds. `~/Library/Caches` would achieve the same and is where Apple files
    /// "regenerable", but the system may purge it at will — silently deleting a 2 GB model someone
    /// deliberately downloaded, mid-flight, is not a trade worth making.
    ///
    /// Called at launch, and creates the directory to do it: the flag can only be set on something
    /// that exists, and waiting for the first download would mean the first model is written before
    /// the exclusion is in place.
    nonisolated static func excludeModelsFromBackup() {
        var directory = modelsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    /// Ordered biggest-surprise-first: models are what actually consume space.
    nonisolated static func all() -> [Location] {
        var locations: [Location] = [
            Location(
                id: "models", name: "Downloaded Models",
                detail: "Speech and text models and the on-device voices",
                url: modelsDirectory, isOwned: true),
            Location(
                id: "appsupport", name: "App Data",
                detail: "History, transformations, snippets, cloned voices, debug logs",
                url: Store.appSupportDirectory, isOwned: true, excluding: [modelsDirectory]),
        ]
        // Only listed separately when the user has pointed recordings somewhere else; by default
        // they sit inside App Data and would otherwise appear twice — and be deleted twice.
        let recordings = Store.recordingsDirectory
        if !recordings.path.hasPrefix(Store.appSupportDirectory.path) {
            locations.append(
                Location(
                    id: "recordings", name: "Recordings",
                    detail: "Your audio, in the folder you chose",
                    // Not owned: the user pointed at this folder, so it may hold their own files.
                    // Reveal it, never delete it.
                    url: recordings, isOwned: false))
        }
        return locations
    }

    /// Housekeeping directories removed alongside the listed ones but deliberately not shown: the
    /// system's own per-app cache and window-state store. Real bytes, but nothing the user chose to
    /// put there and nothing they'd act on — listing them would pad the pane without informing it.
    /// `scripts/uninstall.sh` removes the same set.
    nonisolated static func housekeepingPaths() -> [URL] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let library = URL.libraryDirectory
        return [
            library.appending(path: "Caches/\(bundleID)"),
            library.appending(path: "Saved Application State/\(bundleID).savedState"),
        ]
    }

    // MARK: - Inspection

    /// Bytes on disk for `location`, or `nil` if it isn't there. Walks the tree, so callers run it
    /// off the main actor — a model directory holds thousands of files.
    nonisolated static func size(of location: Location) -> Int64? {
        size(of: location.url, excluding: location.excluding)
    }

    nonisolated static func size(of url: URL, excluding: [URL] = []) -> Int64? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return nil }

        let excludedPaths = excluding.map(\.path)
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            // Skip an excluded subtree wholesale rather than filtering file by file — this is the
            // difference between one `stat` and thousands for a model directory.
            if excludedPaths.contains(where: { fileURL.path == $0 || fileURL.path.hasPrefix($0 + "/") }) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    @MainActor
    static func reveal(_ url: URL) {
        // `selectFile: nil` opens the directory itself rather than selecting it in its parent.
        // Falls back to the nearest existing ancestor so the button still does something useful
        // for a models folder that hasn't been created yet.
        var target = url
        while !FileManager.default.fileExists(atPath: target.path) {
            let parent = target.deletingLastPathComponent()
            guard parent.path != target.path else { return }
            target = parent
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: target.path)
    }

    // MARK: - Removal

    /// Everything "Remove All Data" takes: owned directories, the Keychain items, the login item,
    /// and the preferences domain. Deliberately does not touch the `.app` — a running process
    /// deleting its own bundle is a trick, not a feature; `scripts/uninstall.sh` does that part.
    ///
    /// Files go to the **Trash**, not `unlink`. This is one irreversible-looking button operating on
    /// a user's dictation history and voices; putting them somewhere recoverable costs nothing and
    /// buys back a misclick. The trade is that the space isn't reclaimed until the Trash is emptied,
    /// which the confirmation says outright. Keychain items and preferences have no Trash and are
    /// simply deleted.
    ///
    /// Returns the directories it couldn't remove, so the caller can say which rather than
    /// claiming a clean sweep it didn't manage.
    @MainActor
    static func removeAllData() -> [String] {
        var failed: [String] = []
        for location in all() where location.isOwned {
            guard FileManager.default.fileExists(atPath: location.url.path) else { continue }
            do {
                try FileManager.default.trashItem(at: location.url, resultingItemURL: nil)
            } catch {
                failed.append(location.name)
                Log.event(
                    .app, .error,
                    "uninstall.remove outcome=failed location=\(location.id) error=\(LogRedact.message(error.localizedDescription))"
                )
            }
        }
        for path in housekeepingPaths() {
            // Caches and window state are the system's to regenerate, so these are deleted rather
            // than parked in the Trash for the user to wonder about.
            try? FileManager.default.removeItem(at: path)
        }
        Keychain.removeAll()
        // Best-effort: unregistering a login item that was never registered throws, and that is
        // not a failure worth reporting.
        try? SMAppService.mainApp.unregister()
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        Log.event(.app, .notice, "uninstall.remove outcome=done failedCount=\(failed.count)")
        return failed
    }
}

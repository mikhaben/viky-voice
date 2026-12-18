import Foundation

/// The one place a file is removed on the app's behalf, honoring the `deleteToTrash` preference the
/// caller resolves (this helper reads no live state so it is callable from the `PersistenceWriter`
/// actor, `@concurrent TakeFileIO`, and the `DebugFileSink` actor's rotation alike). Routes to the
/// Trash when `toTrash`, else a permanent unlink; a `trashItem` failure — a custom folder on a volume
/// with no `.Trashes` — falls back to a permanent unlink and logs a `.fault` so the "entry gone ⇒
/// file gone" invariant callers rely on always holds.
///
/// `logSuccess` gates only the per-file success notices: `Store`'s bulk disposal keeps them
/// (default `true`), while per-take disposal passes `false` to stay silent on success. The
/// trash-failure `.fault` is logged regardless.
enum FileDisposal {
    static func dispose(_ urls: [URL], toTrash: Bool, logSuccess: Bool = true) {
        for url in urls {
            if toTrash {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    if logSuccess {
                        Log.event(.disposal, .notice, "disposed \(url.lastPathComponent) → trash")
                    }
                    continue
                } catch {
                    Log.event(
                        .disposal, .fault,
                        "trashItem failed (\(error.localizedDescription)) — deleting \(url.lastPathComponent) permanently"
                    )
                }
            }
            try? FileManager.default.removeItem(at: url)
            if logSuccess {
                Log.event(.disposal, .notice, "disposed \(url.lastPathComponent) → permanent")
            }
        }
    }
}

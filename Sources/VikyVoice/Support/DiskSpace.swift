import Foundation

/// Refused a download that wouldn't fit. Carries both numbers rather than a bare "no space", so the
/// message can name the ask and the actual — the difference between something the user can act on
/// and a failure they have to go measure themselves.
struct InsufficientDiskSpaceError: LocalizedError {
    let modelName: String
    let requiredBytes: Int64
    let availableBytes: Int64

    var errorDescription: String? {
        "\(modelName) needs \(DiskSpace.format(requiredBytes)) but only \(DiskSpace.format(availableBytes)) is free."
    }
}

/// Free-space preflight for on-device model downloads. Without it, a model that doesn't fit fails
/// partway through with whatever error the transport happens to raise — after the user has already
/// waited through most of a multi-hundred-megabyte transfer.
enum DiskSpace {
    /// Space the system will make available for a deliberate, user-initiated download. This is
    /// `volumeAvailableCapacityForImportantUsage`, which counts purgeable space (caches macOS will
    /// evict on demand) — the same figure Finder reports, and larger than the raw free-blocks count.
    /// Using the raw count would refuse downloads that would actually succeed.
    ///
    /// `nil` when the volume can't be queried; callers treat that as "don't block", since refusing
    /// on a failed *measurement* would be worse than letting the download try.
    static func availableBytes(at url: URL) -> Int64? {
        // The destination usually doesn't exist yet — walk up to the nearest ancestor that does,
        // since the volume is what's actually being measured.
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            guard parent.path != probe.path else { return nil }
            probe = parent
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Throws `InsufficientDiskSpaceError` when `required` won't fit at `url`. A `required` of zero
    /// or an unqueryable volume passes: this exists to catch the clearly-doomed case, not to be a
    /// gatekeeper on every byte.
    static func check(required: Int64, at url: URL, modelName: String) throws {
        guard required > 0, let available = availableBytes(at: url), available < required else { return }
        throw InsufficientDiskSpaceError(
            modelName: modelName, requiredBytes: required, availableBytes: available)
    }

    static func format(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }
}

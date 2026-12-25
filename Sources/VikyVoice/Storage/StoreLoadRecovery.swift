import Foundation

struct StoreFileRecovery: Identifiable, Equatable, Sendable {
    let id: String
    let file: String
    let backupName: String
    let reason: String
}

struct StoreArrayLoadResult<T: Sendable>: Sendable {
    let items: [T]
    let recovery: StoreFileRecovery?
}

extension Store {
    private nonisolated static func uniqueBackupURL(for url: URL, tag: String) -> URL {
        let base = url.appendingPathExtension("\(tag)-\(Int(Date().timeIntervalSince1970))")
        if !FileManager.default.fileExists(atPath: base.path) { return base }
        return url.appendingPathExtension("\(tag)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))")
    }

    nonisolated static func loadArrayDetailed<T: Decodable & Sendable>(
        _ type: T.Type,
        from url: URL
    ) throws -> StoreArrayLoadResult<T> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return StoreArrayLoadResult(items: [], recovery: nil)
            }
            let backup = uniqueBackupURL(for: url, tag: "unreadable")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=unreadable backupCreated=true backup=\(backup.lastPathComponent) error=\(LogRedact.message(error.localizedDescription))"
                )
            } catch {
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=unreadable backupCreated=false error=\(LogRedact.message(error.localizedDescription))"
                )
                throw StoreLoadFailure.backupFailed(file: url.lastPathComponent)
            }
            return StoreArrayLoadResult(
                items: [],
                recovery: StoreFileRecovery(
                    id: url.lastPathComponent,
                    file: url.lastPathComponent,
                    backupName: backup.lastPathComponent,
                    reason: "unreadable"
                )
            )
        }
        do {
            let wrapped = try JSONDecoder().decode([FailableDecodable<T>].self, from: data)
            let decoded = wrapped.compactMap(\.value)
            let dropped = wrapped.count - decoded.count
            Log.event(
                .storage, dropped > 0 ? .notice : .info,
                "storage.load file=\(url.lastPathComponent) decoded=\(decoded.count) dropped=\(dropped)")
            if dropped > 0 {
                let backup = uniqueBackupURL(for: url, tag: "partial")
                do {
                    try FileManager.default.copyItem(at: url, to: backup)
                    Log.event(
                        .storage, .fault,
                        "storage.load file=\(url.lastPathComponent) outcome=partial backupCreated=true backup=\(backup.lastPathComponent) dropped=\(dropped)"
                    )
                } catch {
                    Log.event(
                        .storage, .fault,
                        "storage.load file=\(url.lastPathComponent) outcome=partial backupCreated=false dropped=\(dropped) error=\(LogRedact.message(error.localizedDescription))"
                    )
                    throw StoreLoadFailure.backupFailed(file: url.lastPathComponent)
                }
                return StoreArrayLoadResult(
                    items: decoded,
                    recovery: StoreFileRecovery(
                        id: url.lastPathComponent,
                        file: url.lastPathComponent,
                        backupName: backup.lastPathComponent,
                        reason: "partially damaged"
                    )
                )
            }
            return StoreArrayLoadResult(items: decoded, recovery: nil)
        } catch let failure as StoreLoadFailure {
            throw failure
        } catch {
            let backup = uniqueBackupURL(for: url, tag: "corrupt")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=corrupt backupCreated=true backup=\(backup.lastPathComponent) error=\(LogRedact.message(error.localizedDescription))"
                )
            } catch {
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=corrupt backupCreated=false error=\(LogRedact.message(error.localizedDescription))"
                )
                throw StoreLoadFailure.backupFailed(file: url.lastPathComponent)
            }
            return StoreArrayLoadResult(
                items: [],
                recovery: StoreFileRecovery(
                    id: url.lastPathComponent,
                    file: url.lastPathComponent,
                    backupName: backup.lastPathComponent,
                    reason: "damaged"
                )
            )
        }
    }
}

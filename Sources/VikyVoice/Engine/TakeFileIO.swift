import Foundation

enum TakeFileIOError: LocalizedError {
    case missingFile(String)
    case destinationExists(String)
    case moveFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .missingFile(let name): return "Recording file \(name) is missing"
        case .destinationExists(let name): return "Recording destination \(name) already exists"
        case .moveFailed(let name, let detail): return "Couldn't move recording \(name): \(detail)"
        }
    }
}

enum TakeFileIO {
    @concurrent
    static func relocate(_ source: URL, into directory: URL) async throws {
        let destination = directory.appending(path: source.lastPathComponent)
        let sourcePath = source.resolvingSymlinksInPath().path
        let destinationPath = destination.resolvingSymlinksInPath().path
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw TakeFileIOError.missingFile(source.lastPathComponent)
        }
        guard sourcePath != destinationPath else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw TakeFileIOError.destinationExists(destination.lastPathComponent)
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            throw TakeFileIOError.moveFailed(source.lastPathComponent, error.localizedDescription)
        }
    }

    @concurrent
    static func dispose(_ url: URL, toTrash: Bool) async {
        FileDisposal.dispose([url], toTrash: toTrash, logSuccess: false)
    }

    @concurrent
    static func size(_ url: URL) async -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }
}

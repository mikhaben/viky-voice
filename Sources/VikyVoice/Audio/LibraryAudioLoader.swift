import AVFoundation
import Foundation

struct LoadedAudioPlayers: @unchecked Sendable {
    let existingCount: Int
    let players: [any LibraryAudioPlayer]
}

struct PreparedAudioPlayerBox: @unchecked Sendable {
    let player: AVAudioPlayer?
}

enum LibraryAudioLoader {
    static func existingURLs(_ urls: [URL]) -> [URL] {
        urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func loadPlayers(urls: [URL], startingAt start: TimeInterval) async -> LoadedAudioPlayers {
        await Task.detached(priority: .userInitiated) {
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !existing.isEmpty else {
                return LoadedAudioPlayers(existingCount: 0, players: [])
            }
            var loaded: [any LibraryAudioPlayer] = []
            loaded.reserveCapacity(existing.count)
            for url in existing {
                guard let player = try? AVAudioPlayer(contentsOf: url) else { continue }
                if start == 0 || start < player.duration {
                    player.currentTime = start
                    player.prepareToPlay()
                    loaded.append(player)
                }
            }
            return LoadedAudioPlayers(existingCount: existing.count, players: loaded)
        }.value
    }

    static func loadSinglePlayer(url: URL) async -> PreparedAudioPlayerBox {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: url.path),
                let player = try? AVAudioPlayer(contentsOf: url)
            else {
                return PreparedAudioPlayerBox(player: nil)
            }
            player.prepareToPlay()
            return PreparedAudioPlayerBox(player: player)
        }.value
    }

    static func audioDuration(of url: URL) async -> TimeInterval {
        await Task.detached(priority: .userInitiated) {
            guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return 0 }
            return Double(file.length) / file.fileFormat.sampleRate
        }.value
    }
}

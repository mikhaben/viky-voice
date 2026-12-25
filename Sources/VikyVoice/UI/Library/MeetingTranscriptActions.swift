import AppKit
import SwiftUI

struct MeetingTranscriptActions: View {
    let entry: MeetingEntry
    let names: [String: String]
    var downloadDirectory: URL? = nil
    var toasts: ToastCenter = .shared

    @State private var copiedCount = 0
    @State private var downloadedCount = 0

    var body: some View {
        if !entry.segments.isEmpty {
            HStack(spacing: 7) {
                ActionButton(
                    copiedCount > 0 ? "Copied" : "Copy",
                    systemImage: copiedCount > 0 ? "checkmark" : "doc.on.doc",
                    role: .standard
                ) {
                    MeetingUIProjection.copy(entry.segments, names: names)
                    copiedCount += 1
                }
                .accessibilityLabel(copiedCount > 0 ? "Copied" : "Copy")
                .pageTask(id: copiedCount) {
                    guard copiedCount > 0 else { return }
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    copiedCount = 0
                }

                ActionButton(
                    downloadedCount > 0 ? "Saved" : "Download",
                    systemImage: downloadedCount > 0 ? "checkmark" : "arrow.down.to.line",
                    role: .standard
                ) {
                    if downloadTranscript() != nil {
                        downloadedCount += 1
                    }
                }
                .accessibilityLabel(downloadedCount > 0 ? "Saved" : "Download")
                .pageTask(id: downloadedCount) {
                    guard downloadedCount > 0 else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    downloadedCount = 0
                }
            }
            .fixedSize()
            .onPageHidden {
                if copiedCount > 0 { copiedCount = 0 }
                if downloadedCount > 0 { downloadedCount = 0 }
            }
            .onDisappear {
                if copiedCount > 0 { copiedCount = 0 }
                if downloadedCount > 0 { downloadedCount = 0 }
            }
        }
    }

    @discardableResult
    func downloadTranscript() -> URL? {
        do {
            let url = try MeetingTranscriptDownload.save(entry, names: names, directory: downloadDirectory)
            toasts.show(.confirmation, "Saved \(url.lastPathComponent)", actionTitle: "Reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            return url
        } catch {
            toasts.show(.error, error.localizedDescription)
            return nil
        }
    }
}

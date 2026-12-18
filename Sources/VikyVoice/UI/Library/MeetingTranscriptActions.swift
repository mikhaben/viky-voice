import AppKit
import SwiftUI

struct MeetingTranscriptActions: View {
    let entry: MeetingEntry
    let names: [String: String]
    var downloadDirectory: URL? = nil

    var body: some View {
        if !entry.segments.isEmpty {
            HStack(spacing: 7) {
                CopyConfirmingButton { isConfirming, trigger in
                    GlassButton(
                        "Copy", systemImage: isConfirming ? "checkmark" : "doc.on.doc",
                        foreground: isConfirming ? .csOk : .csTitle
                    ) {
                        MeetingUIProjection.copy(entry.segments, names: names)
                        trigger()
                    }
                }
                .accessibilityLabel("Copy")
                GlassButton("Download", systemImage: "arrow.down.to.line", action: downloadTranscript)
                    .accessibilityLabel("Download")
            }
            .fixedSize()
        }
    }

    func downloadTranscript() {
        do {
            _ = try MeetingTranscriptDownload.save(entry, names: names, directory: downloadDirectory)
        } catch {
            WidgetCardCenter.shared.postError(error)
        }
    }
}

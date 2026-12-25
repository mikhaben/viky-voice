import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
struct ModelDownloadRowTests {
    final class CallLog {
        var calls: [String] = []
    }

    private func row(
        isDownloaded: Bool, progress: Double?, withCancel: Bool, log: CallLog
    ) -> ModelDownloadRow<Text, DownloadStateControl> {
        ModelDownloadRow(
            title: "Parakeet TDT v3", isDownloaded: isDownloaded, progress: progress, errorMessage: nil,
            onDownload: { log.calls.append("download") },
            onDelete: { log.calls.append("delete") },
            onCancel: withCancel ? { log.calls.append("cancel") } : nil,
            details: {
                Text("~483 MB · Fastest")
            })
    }

    @Test(arguments: [(false, nil), (true, nil), (false, 0.4)] as [(Bool, Double?)])
    func downloadControlReceivesRowState(isDownloaded: Bool, progress: Double?) {
        let control = row(isDownloaded: isDownloaded, progress: progress, withCancel: true, log: CallLog()).trailing
        #expect(control.isDownloaded == isDownloaded)
        #expect(control.progress == progress)
    }

    @Test func downloadControlRoutesEachActionToItsHandler() throws {
        let log = CallLog()
        let control = row(isDownloaded: false, progress: nil, withCancel: true, log: log).trailing
        control.onDownload()
        control.onDelete()
        let cancel = try #require(control.onCancel)
        cancel()
        #expect(log.calls == ["download", "delete", "cancel"])
    }

    @Test func deleteBlockedReasonReachesTheControl() {
        let control = ModelDownloadRow(
            title: "Parakeet TDT v3", isDownloaded: true, progress: nil, errorMessage: nil,
            onDownload: {}, onDelete: {}, deleteBlockedReason: "In use by the current meeting",
            details: {
                Text("~483 MB · Fastest")
            }
        ).trailing
        #expect(control.deleteBlockedReason == "In use by the current meeting")
    }

    @Test func rowWithoutCancelOffersNoCancel() {
        let control = row(isDownloaded: false, progress: 0.2, withCancel: false, log: CallLog()).trailing
        #expect(control.onCancel == nil)
    }
}

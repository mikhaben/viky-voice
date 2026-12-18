import SwiftUI

enum MeetingSummaryDisplay: Equatable {
    case waitingForTranscript
    case running
    case pending
    case awaitingModel(modelID: String)
    case failed(message: String)
    case ready(text: String)
    case stale
    case unreadable

    static func resolve(
        entry: MeetingEntry, load: MeetingSummaryLoad?, currentSourceHash: String, isRunning: Bool,
        saveFailure: String?
    ) -> Self? {
        guard entry.processing?.summaryModelID != nil else { return nil }
        if isRunning { return .running }
        if let saveFailure { return .failed(message: "The summary could not be saved: \(saveFailure)") }
        guard MeetingSummaryScheduler.transcriptSettled(entry) else { return .waitingForTranscript }
        switch load {
        case nil: return .pending
        case .unreadable: return .unreadable
        case .record(let record):
            if record.sourceHash != currentSourceHash { return .stale }
            switch record.phase {
            case .pending: return .pending
            case .awaitingModel: return .awaitingModel(modelID: record.modelID)
            case .failed(let message):
                return .failed(message: MeetingDiagnostics.texts(in: message).joined(separator: " "))
            case .ready(let text, _): return record.sourceHash == currentSourceHash ? .ready(text: text) : .stale
            }
        }
    }

    var allowsRetry: Bool {
        switch self {
        case .failed, .stale, .unreadable: true
        case .waitingForTranscript, .running, .pending, .awaitingModel, .ready: false
        }
    }
}

struct MeetingSummaryView: View {
    let display: MeetingSummaryDisplay
    let onRetry: () -> Void
    var provider: TransformProviderKind = .local
    var waitsForCleanup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Summary")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.csTitle)
            content
            if display.allowsRetry {
                GlassButton(
                    display == .stale ? "Regenerate" : "Retry", systemImage: "arrow.clockwise", action: onRetry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch display {
        case .waitingForTranscript:
            status(waitsForCleanup ? "Waiting for cleanup." : "Waiting for a complete transcript.")
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                status(provider == .local ? "Summarizing on this Mac" : "Summarizing with \(provider.label)")
            }
        case .pending:
            status("Waiting to summarize")
        case .awaitingModel(let modelID):
            status(
                "Download \(LocalTextModelCatalog.model(id: modelID)?.displayName ?? modelID) to summarize this meeting."
            )
            LocalTextModelRow(modelID: modelID)
                .padding(.horizontal, -14)
        case .failed(let message):
            problem(message)
        case .ready(let text):
            ForEach(MeetingSummarySection.sections(of: text)) { section in
                VStack(alignment: .leading, spacing: 5) {
                    if let title = section.title {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.csTitle)
                    }
                    Text(section.text)
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(Color.csTitle.opacity(0.88))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(
                (provider == .local ? "Generated on this Mac. " : "Generated with \(provider.label). ")
                    + MeetingSummaryPrompt.accuracyWarning
            )
            .font(.system(size: 11.5))
            .lineSpacing(3)
            .foregroundStyle(Color.meetingSub)
            .fixedSize(horizontal: false, vertical: true)
        case .stale:
            problem("The transcript changed after this summary was made.")
        case .unreadable:
            problem("The saved summary could not be read.")
        }
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.meetingSub)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.meetingDanger)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct MeetingSummarySection: Identifiable, Equatable {
    private static let overview = "Summary"
    private static let headings = [overview, "Decisions", "Open questions", "Action items"]

    let id: Int
    let title: String?
    let text: String

    static func sections(of summary: String) -> [Self] {
        var parts: [(title: String?, lines: [String])] = [(nil, [])]
        for line in summary.components(separatedBy: .newlines) {
            if let heading = headings.first(where: { line.hasPrefix("\($0):") }) {
                parts.append((heading == overview ? nil : heading, [String(line.dropFirst(heading.count + 1))]))
            } else {
                parts[parts.count - 1].lines.append(line)
            }
        }
        return parts.enumerated().compactMap { index, part in
            let text = part.lines.map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Self(id: index, title: part.title, text: text)
        }
    }
}

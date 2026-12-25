import SwiftUI

enum MeetingStudioWidth {
    case compact, roomy

    var inset: CGFloat { self == .compact ? 17 : 24 }
}

struct MeetingStudioFrame<Content: View>: View {
    static var compactBelow: CGFloat { 640 }
    @Environment(\.panePadding) private var panePadding
    @ViewBuilder let content: (MeetingStudioWidth) -> Content

    var body: some View {
        GeometryReader { geometry in
            content(geometry.size.width < Self.compactBelow ? .compact : .roomy)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .containerRelativeFrame(.vertical)
        .padding(.top, -panePadding.top)
        .padding(.leading, -panePadding.leading)
        .padding(.trailing, -panePadding.trailing)
        .padding(.bottom, -panePadding.bottom)
    }
}

enum MeetingNoticeTone: Equatable {
    case problem
    case warning
    case information
    case progress(Double?)
}

struct MeetingNoticeRow<Actions: View>: View {
    let text: String
    var tone = MeetingNoticeTone.problem
    var details: [String] = []
    var inset: CGFloat = MeetingStudioWidth.roomy.inset
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        let isDiagnostic = details.contains(text)
        let additionalDetails = isDiagnostic ? details.filter { $0 != text } : details
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                icon
                Group {
                    if isDiagnostic {
                        MeetingErrorDetails(details: [text])
                    } else {
                        Text(text)
                            .textRole(.detail)
                            .foregroundStyle(textInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                actions()
                if !details.isEmpty { MeetingCopyErrorButton(details: details) }
            }
            if !additionalDetails.isEmpty {
                MeetingErrorDetails(details: additionalDetails).padding(.leading, 24)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundFill)
        .overlay(alignment: .bottom) { RowDivider() }
        .accessibilityElement(children: .contain)
    }

    private var textInk: ThemeInk {
        switch tone {
        case .problem: .ink(.danger)
        case .warning: .ink(.warning)
        case .information, .progress: .ink(.title)
        }
    }

    private var backgroundFill: ThemeFill {
        switch tone {
        case .problem: .fill(.errorFill)
        case .warning: .fill(.warningFill)
        case .information, .progress: .fill(.well)
        }
    }

    @ViewBuilder private var icon: some View {
        switch tone {
        case .problem:
            Image(systemName: "xmark.octagon.fill")
                .iconRole(.notice)
                .foregroundStyle(.ink(.danger))
                .frame(width: 16)
                .accessibilityLabel("Error")
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .iconRole(.notice)
                .foregroundStyle(.ink(.warning))
                .frame(width: 16)
                .accessibilityLabel("Warning")
        case .information:
            Image(systemName: "info.circle.fill")
                .iconRole(.notice)
                .foregroundStyle(.ink(.accent))
                .frame(width: 16)
                .accessibilityLabel("Information")
        case .progress(let fraction):
            if let fraction, fraction > 0 {
                ProgressView(value: fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .frame(width: 16)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16)
            }
        }
    }
}

struct MeetingErrorDetails: View {
    let details: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(details, id: \.self) { Text($0) }
        }
        .textRole(.mono)
        .foregroundStyle(.ink(.faint))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MeetingPlaceholder: View {
    let text: String
    var systemImage: String?

    var body: some View {
        VStack(spacing: 10) {
            if let systemImage {
                Image(systemName: systemImage)
                    .iconRole(.placeholder)
                    .foregroundStyle(.ink(.faint))
                    .accessibilityHidden(true)
            }
            Text(text)
                .textRole(.row)
                .foregroundStyle(.ink(.faint))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MeetingSpeakerModelsNotice: View {
    let models: MeetingSpeakerModelStore
    let inset: CGFloat

    var body: some View {
        MeetingNoticeRow(
            text: models.error
                ?? models.requiredBytes.map { "Speaker labels need the speaker models (\(DiskSpace.format($0)))." }
                ?? "Speaker labels need the speaker models.",
            tone: models.error == nil ? .information : .problem,
            inset: inset
        ) {
            if let progress = models.progress {
                HStack(spacing: 6) {
                    ProgressLine(progress: progress)
                        .frame(width: 132)
                    IconButton(
                        systemName: "xmark",
                        accessibilityLabel: "Cancel speaker model download",
                        size: 26,
                        iconSize: 11,
                        hoverTint: .danger
                    ) {
                        models.cancelDownloads()
                    }
                    .help("Cancel download")
                }
            } else {
                ActionButton("Download", systemImage: "arrow.down.circle") {
                    Task { await models.download() }
                }
            }
        }
    }
}

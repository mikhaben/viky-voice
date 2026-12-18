import AppKit
import SwiftUI
import VikyEngineCore

extension NSColor {
    static let meetingVoice = meetingDynamic(light: 0x6A_3FF0, dark: 0xBC_A9FF)
    static let meetingBlue = meetingDynamic(light: 0x12_6C8D, dark: 0x85_D9FF)
    static let meetingRose = meetingDynamic(light: 0xAD_455D, dark: 0xFF_A7BE)
    static let meetingGreen = meetingDynamic(light: 0x1A_7851, dark: 0x89_DFBC)
    static let meetingAmber = meetingDynamic(light: 0x8A_5A00, dark: 0xF0_C06E)
    static let meetingTeal = meetingDynamic(light: 0x0B_6E75, dark: 0x6F_D6DB)
    static let meetingOrange = meetingDynamic(light: 0xA0_481C, dark: 0xF0_A57A)
    static let meetingDanger = meetingDynamic(light: 0xBF_3836, dark: 0xFF_918D)
    static let meetingSub = meetingDynamic(light: 0x68_6872, dark: 0xBC_BAC9)

    private static func meetingDynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255, alpha: 1)
        }
    }
}

extension Color {
    static let meetingVoice = Color(nsColor: .meetingVoice)
    static let meetingBlue = Color(nsColor: .meetingBlue)
    static let meetingGreen = Color(nsColor: .meetingGreen)
    static let meetingDanger = Color(nsColor: .meetingDanger)
    static let meetingSub = Color(nsColor: .meetingSub)
    static let meetingStop = Color(red: 0.749, green: 0.22, blue: 0.212)
    static let meetingSpeakers = [
        NSColor.meetingBlue, .meetingRose, .meetingGreen, .meetingAmber, .meetingTeal, .meetingOrange,
    ].map { Color(nsColor: $0) }

    static func meetingSpeaker(for row: MeetingLiveTranscript.Row, showsSpeakerLabels: Bool) -> Color {
        if row.source == .microphone || row.speakerID == MeetingSpeakerProfile.selfID { return .meetingVoice }
        guard showsSpeakerLabels, row.kind == .labelled, let speakerID = row.speakerID else { return .meetingBlue }
        return meetingSpeakers[
            MeetingUIProjection.speakerTintIndex(for: speakerID, paletteCount: meetingSpeakers.count)]
    }
}

enum MeetingStudioWidth {
    case compact, roomy

    var inset: CGFloat { self == .compact ? 17 : 24 }
}

struct MeetingStudioFrame<Content: View>: View {
    static var compactBelow: CGFloat { 640 }
    @ViewBuilder let content: (MeetingStudioWidth) -> Content

    var body: some View {
        GeometryReader { geometry in
            content(geometry.size.width < Self.compactBelow ? .compact : .roomy)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .containerRelativeFrame(.vertical)
        .padding(.top, -15)
        .padding(.horizontal, -16)
        .padding(.bottom, -16)
    }
}

enum MeetingNoticeTone {
    case problem, information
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
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.csTitle)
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
        .overlay(alignment: .bottom) { GlassDivider() }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var icon: some View {
        switch tone {
        case .problem:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.meetingDanger)
                .frame(width: 15)
        case .information:
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.meetingSub)
                .frame(width: 15)
        case .progress(let fraction):
            if let fraction {
                ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small).frame(width: 15)
            } else {
                ProgressView().controlSize(.small).frame(width: 15)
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
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(Color.meetingSub)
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
                Image(systemName: systemImage).font(.system(size: 24, weight: .light))
            }
            Text(text).font(.system(size: 14))
        }
        .foregroundStyle(Color.meetingSub)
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
            tone: models.error == nil ? .information : .problem, inset: inset
        ) {
            if let progress = models.progress {
                ProgressView(value: progress).frame(width: 72)
            } else {
                GlassButton("Download", systemImage: "arrow.down.circle") {
                    Task { await models.download() }
                }
            }
        }
    }
}

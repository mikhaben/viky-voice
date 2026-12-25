import CoreText
import SwiftUI

enum StageTextRole: Hashable, Sendable {
    case hero
    case title
    case leftTitle
    case quote
    case leftQuote
    case rewrite
    case tells
    case lead
    case button
    case link
    case answerLink
    case chip
    case swatch
    case segment
    case status
    case chat
    case chatHeader
    case call
    case callName
    case draft
    case keycap
    case spaceKey

    fileprivate var spec: Spec {
        switch self {
        case .hero: Spec(.display, 124, 800, tracking: -0.045, leading: 0.92)
        case .title: Spec(.display, 54, 750, tracking: -0.035, leading: 1.02)
        case .leftTitle: Spec(.display, 46, 750, tracking: -0.035, leading: 1.02)
        case .quote: Spec(.display, 68, 700, tracking: -0.035, leading: 1.1)
        case .leftQuote: Spec(.body, 24, 400, leading: 1.35)
        case .rewrite: Spec(.display, 33, 600, tracking: -0.018, leading: 1.28)
        case .tells: Spec(.display, 42, 750, tracking: -0.032, leading: 1.3)
        case .lead: Spec(.body, 20, 400, leading: 1.45)
        case .button: Spec(.body, 18, 650, tracking: -0.012)
        case .link: Spec(.body, 14.5, 550)
        case .answerLink: Spec(.body, 16, 550)
        case .chip: Spec(.body, 17, 600)
        case .swatch: Spec(.body, 17, 600)
        case .segment: Spec(.body, 15, 600)
        case .status: Spec(.body, 14.5, 550, leading: 1.4)
        case .chat: Spec(.body, 18, 400, leading: 1.45)
        case .chatHeader: Spec(.body, 18, 600)
        case .call: Spec(.body, 15.5, 400, leading: 1.42)
        case .callName: Spec(.body, 15.5, 650)
        case .draft: Spec(.body, 20, 400, leading: 1.4)
        case .keycap: Spec(.system, 27, 600)
        case .spaceKey: Spec(.system, 21, 600)
        }
    }

    private static let smallestReadable: CGFloat = 12

    fileprivate func size(scale: CGFloat) -> CGFloat {
        max(spec.size * scale, min(spec.size, Self.smallestReadable))
    }

    fileprivate struct Spec {
        let face: StageFace
        let size: CGFloat
        let weight: CGFloat
        let tracking: CGFloat
        let leading: CGFloat?

        init(
            _ face: StageFace, _ size: CGFloat, _ weight: CGFloat, tracking: CGFloat = 0, leading: CGFloat? = nil
        ) {
            self.face = face
            self.size = size
            self.weight = weight
            self.tracking = tracking
            self.leading = leading
        }
    }

    @MainActor func font(scale: CGFloat) -> Font {
        spec.face.font(size: size(scale: scale), weight: spec.weight)
    }
}

enum StageFace: Sendable {
    case display
    case body
    case system

    @MainActor private static let displayDescriptor = descriptor(of: "Gabarito-wght")
    @MainActor private static let bodyDescriptor = descriptor(of: "Onest-wght")

    @MainActor var isBundled: Bool {
        switch self {
        case .display: Self.displayDescriptor != nil
        case .body: Self.bodyDescriptor != nil
        case .system: true
        }
    }

    @MainActor fileprivate func font(size: CGFloat, weight: CGFloat) -> Font {
        let descriptor: CTFontDescriptor? =
            switch self {
            case .display: Self.displayDescriptor
            case .body: Self.bodyDescriptor
            case .system: nil
            }
        guard let descriptor else {
            return .system(size: size, weight: weight >= 700 ? .bold : weight >= 550 ? .semibold : .regular)
        }
        let axis = NSNumber(value: Self.weightAxis)
        let varied = CTFontDescriptorCreateCopyWithAttributes(
            descriptor, [kCTFontVariationAttribute: [axis: NSNumber(value: Double(weight))]] as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(varied, size, nil))
    }

    private static let weightAxis: UInt32 = 0x7767_6874

    private static func descriptor(of name: String) -> CTFontDescriptor? {
        guard let url = ThemeGrain.resourceBundle?.url(forResource: name, withExtension: "ttf") else { return nil }
        let found = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        return found?.first
    }
}

private struct StageTextModifier: ViewModifier {
    @Environment(\.stageUnit) private var unit
    let role: StageTextRole

    func body(content: Content) -> some View {
        let spec = role.spec
        let size = role.size(scale: unit)
        content
            .font(role.font(scale: unit))
            .tracking(spec.tracking * size)
            .modifier(StageLeading(multiple: spec.leading, size: size))
    }
}

private struct StageLeading: ViewModifier {
    let multiple: CGFloat?
    let size: CGFloat

    func body(content: Content) -> some View {
        if let multiple {
            if #available(macOS 26, *) {
                content.lineHeight(.multiple(factor: multiple))
            } else {
                content.lineSpacing(max(0, multiple - 1.2) * size)
            }
        } else {
            content
        }
    }
}

extension View {
    func stageText(_ role: StageTextRole) -> some View {
        modifier(StageTextModifier(role: role))
    }
}

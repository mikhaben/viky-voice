import AppKit
import SwiftUI

// The combined "About & License" pane for the Ledger settings layout (redesign study variant A):
// identity strip → software-update block → license block for the current phase. Built from GlassKit
// atoms; the one-glow budget (`GlowTarget`, ported from the study's `glowTarget`) keeps a single glow
// CTA on screen at a time.

/// Where the window's single glow CTA lands. Trial/lapsed spend it on the pane's Unlock/Renew CTA; an
/// active license with a pending update escalates it to the header's Update Ready chip; an active,
/// up-to-date license glows nothing. Read by both this pane and the window header so they can't glow
/// at once.
enum GlowTarget: Equatable {
    case license
    case header
    case none

    static func resolve(phase: LicensePhase, updateAvailable: Bool) -> GlowTarget {
        if case .active = phase {
            return updateAvailable ? .header : .none
        }
        return .license
    }
}

struct AboutLicenseView: View {
    private let license = LicenseManager.shared
    @Bindable private var updates = UpdateChecker.shared

    @State private var keyDraft = ""

    // Checkout/account are placeholder destinations — the licensing provider wires in later (spec 2).
    // Literal URLs, statically known valid, so the force-unwrap can't fail.
    private static let checkoutURL = URL(string: "https://vikyvoice.app/checkout")!
    private static let accountURL = URL(string: "https://vikyvoice.app/account")!
    private static let releaseNotesURL = URL(string: "https://github.com/mikhaben/viky-voice-releases/releases")!

    private var glow: GlowTarget {
        GlowTarget.resolve(phase: license.phase, updateAvailable: updates.updateAvailable)
    }

    var body: some View {
        // The header already carries the pane title, so lead straight into the identity strip.
        VStack(alignment: .leading, spacing: 16) {
            IdentityStrip()
            updatesBlock
            licenseBlock
        }
    }

    // MARK: Software update

    @ViewBuilder private var updatesBlock: some View {
        SettingsGroup("Software update") {
            SettingsRow("Automatic updates", subtitle: "Check for new versions daily.") {
                SettingsToggle(isOn: $updates.automaticUpdatesEnabled)
            }
            GlassDivider()
            if updates.updateAvailable {
                SettingsRow(
                    "Update available",
                    subtitle: "A newer version of Viky Voice is ready to install."
                ) {
                    HStack(spacing: 8) {
                        GlassButton("Release Notes") { open(Self.releaseNotesURL) }
                        // Variant A never glows this button — an active-license update escalates to the
                        // header chip instead (see GlowTarget).
                        GlassButton("Install Update") { installUpdate() }
                    }
                }
            } else {
                SettingsRow("Viky Voice is up to date", subtitle: lastCheckedLine) {
                    GlassButton("Check Now") { updates.checkNow() }
                }
            }
        }
    }

    private var lastCheckedLine: String {
        guard let checked = updates.lastChecked else { return "Not checked yet." }
        return "Last checked \(checked.formatted(.relative(presentation: .named)))."
    }

    private func installUpdate() {
        updates.installUpdate()
    }

    // MARK: License

    @ViewBuilder private var licenseBlock: some View {
        switch license.phase {
        case .trial(let daysLeft): trialLicense(daysLeft: daysLeft)
        case .active: activeLicense
        case .lapsed: lapsedLicense
        }
    }

    private func trialLicense(daysLeft: Int) -> some View {
        SettingsGroup("License") {
            VStack(alignment: .leading, spacing: 11) {
                LicenseBanner(
                    tint: LicensePhase.trialAmber,
                    icon: "clock",
                    title: "Free trial",
                    message: daysLeft == 0
                        ? "Last day — your trial ends today."
                        : "\(daysLeft) of \(LicenseState.trialDays) days left — your trial ends "
                            + license.lastTrialDay.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
                            + ".")
                TrialProgress(daysLeft: daysLeft, endDate: license.lastTrialDay)
                HStack(spacing: 10) {
                    unlockButton(title: "Unlock Viky Voice")
                    Spacer(minLength: 8)
                    Text("Everything keeps working during your trial.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.csFaint)
                }
            }
            .padding(14)
            GlassDivider()
            keyEntryRow(title: "Already have a license?", subtitle: "Paste your key to activate this Mac.")
        }
    }

    private var activeLicense: some View {
        SettingsGroup("License") {
            VStack(alignment: .leading, spacing: 13) {
                LicenseBanner(
                    tint: .csOk,
                    icon: "checkmark.seal.fill",
                    title: "Subscription active",
                    message: "Your license is active on this Mac.")
                if let masked = license.maskedKey {
                    HStack(spacing: 8) {
                        Text(masked)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Color.csTitle)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .chipBackground()
                        copyKeyButton
                    }
                }
                HStack(spacing: 10) {
                    GlassButton("Manage Subscription", systemImage: "arrow.up.right") { open(Self.accountURL) }
                    Spacer(minLength: 8)
                    GlassButton("Deactivate this Mac") { license.deactivate() }
                }
                AboutNote(
                    text:
                        "\u{201C}Manage Subscription\u{201D} opens your account. \u{201C}Deactivate\u{201D} "
                        + "frees the seat for another Mac.")
            }
            .padding(14)
        }
    }

    private var lapsedLicense: some View {
        SettingsGroup("License") {
            VStack(alignment: .leading, spacing: 14) {
                LicenseBanner(
                    tint: .csRed,
                    icon: "lock.fill",
                    title: "Your trial has ended",
                    message:
                        "Renew any time to keep Viky Voice supported and updated — your recordings "
                        + "and settings are untouched.")
                HStack {
                    unlockButton(title: "Renew Viky Voice")
                    Spacer(minLength: 8)
                }
            }
            .padding(14)
            GlassDivider()
            keyEntryRow(title: "Have a license key?", subtitle: "Paste it to reactivate this Mac.")
        }
    }

    // The trial/lapsed primary CTA — glows only when the window's one-glow budget lands on the pane.
    @ViewBuilder private func unlockButton(title: String) -> some View {
        if glow == .license {
            GlowButton(title, systemImage: "sparkles") { open(Self.checkoutURL) }
        } else {
            GlassButton(title) { open(Self.checkoutURL) }
        }
    }

    private func keyEntryRow(title: String, subtitle: String) -> some View {
        SettingsRow(title, subtitle: subtitle) {
            HStack(spacing: 8) {
                GlassTextField(placeholder: "VIKY-XXXX-XXXX-XXXX-XXXX", text: $keyDraft, width: 200)
                GlassButton("Activate") {
                    license.activate(key: keyDraft)
                    keyDraft = ""
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var copyKeyButton: some View {
        CopyConfirmingButton { isConfirming, trigger in
            GhostIconButton(
                systemName: isConfirming ? "checkmark" : "doc.on.doc",
                tint: isConfirming ? .csOk : nil
            ) {
                if let key = license.licenseKey {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(key, forType: .string)
                }
                trigger()
            }
            .help("Copy license key")
        }
    }

    private func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

// MARK: - Building blocks

/// The app icon + name / version / tagline, ported from the study's `identity`.
private struct IdentityStrip: View {
    var body: some View {
        HStack(spacing: 15) {
            // Full-bleed square art — the view rounds the corners.
            Image(nsImage: BrandAssets.aboutIcon)
                .resizable()
                .frame(width: 58, height: 58)
                .clipShape(.rect(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Viky Voice")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color.csTitle)
                Text(Self.versionLine)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.csFaint)
                Text("Native dictation for macOS")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csLabel)
            }
            Spacer(minLength: 0)
        }
    }

    private static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = AppVersion.current
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }
}

/// The tinted status banner at the top of the license block (trial/active/lapsed share this shape).
private struct LicenseBanner: View {
    let tint: Color
    let icon: String
    let title: String
    let message: String

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.20))
                .frame(width: 38, height: 38)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(tint)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.11)))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.30), lineWidth: 1)
        }
    }
}

/// The trial countdown bar + "Day N of 7" / "Ends …" labels, ported from the study's `tprog`.
private struct TrialProgress: View {
    let daysLeft: Int
    let endDate: Date

    private var dayNumber: Int { LicenseState.trialDays - daysLeft }
    private var fraction: Double { Double(dayNumber) / Double(LicenseState.trialDays) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.csWell)
                    Capsule().fill(LicensePhase.trialAmber)
                        .frame(width: max(0, geo.size.width * fraction))
                }
            }
            .frame(height: 6)
            HStack {
                Text("Day \(dayNumber) of \(LicenseState.trialDays)")
                Spacer()
                Text("Ends \(endDate.formatted(.dateTime.month(.abbreviated).day()))")
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(Color.csFaint)
        }
    }
}

/// The muted info line under the active-license actions, ported from the study's `about-note`.
private struct AboutNote: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(Color.csFaint)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Color.csFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Phase presentation

extension LicensePhase {
    /// Sidebar-chip / banner tint. Active → green, lapsed → red (both from GlassKit's `cs*`); trial →
    /// the study's amber, the one lifecycle hue the shared palette doesn't carry.
    var tint: Color {
        switch self {
        case .active: .csOk
        case .lapsed: .csRed
        case .trial: Self.trialAmber
        }
    }

    /// The sidebar account-card chip label.
    var chipLabel: String {
        switch self {
        case .trial(let daysLeft):
            switch daysLeft {
            case 0: "Trial · ends today"
            case 1: "Trial · 1 day left"
            default: "Trial · \(daysLeft) days left"
            }
        case .active: "Licensed"
        case .lapsed: "Trial ended"
        }
    }

    /// Adaptive trial amber (dark/light values from the study's `--trial` token). Kept off the `cs*`
    /// namespace so it can't collide with GlassKit's palette (owned elsewhere).
    static let trialAmber = Color(
        nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0xE5 / 255, green: 0xA9 / 255, blue: 0x3B / 255, alpha: 1)
                : NSColor(srgbRed: 0xC6 / 255, green: 0x7C / 255, blue: 0x15 / 255, alpha: 1)
        })
}

import AppKit
import Observation
import VikyEngineCore
import os

enum Log {
    enum Category: String { case app }

    enum Level {
        case notice, error

        var osType: OSLogType { self == .error ? .error : .default }
    }

    private static let logger = Logger(subsystem: StudioIdentity.bundleID, category: "widget")

    static func event(_ category: Category, _ level: Level, _ message: String) {
        logger.log(level: level.osType, "\(message, privacy: .public)")
    }
}

enum StudioIdentity {
    static let bundleID = "com.mikeben.viky-widget-studio"
}

enum SettingsKeys {
    static let folioColors = "folioColors"
    static let prismColors = "prismColors"
}

enum SettingsDefaults {
    static let folioColors = ThemeColors.lilac
    static let prismColors = ThemeColors.dusk
}

enum AppState {
    static let maximumTakeWarningLead: Duration = .seconds(600)
}

@MainActor
enum StatusWidgetController {}

enum SettingFocus: Hashable {
    case localModel(String)
}

enum ErrorFix: Equatable {
    case settings(Pane, focus: SettingFocus?)
    case microphoneAccess
}

struct ErrorCardState: Equatable {
    var id = UUID()
    let title: String
    let detail: String?
    let raw: String
    let fix: ErrorFix?
    var isExpanded = true
}

@MainActor
final class WidgetCardCenter {
    static let shared = WidgetCardCenter()
    func setExpanded(_ expanded: Bool, for id: UUID) {}
    func dismissError(_ id: UUID) {}
}

enum MeetingCoordinatorState: Equatable {
    case idle, preparing, recording, stopping, transcribing, completed, partial, failed, cancelled
}

extension MeetingSourceState {
    var lostCapture: Bool {
        guard case .failed(let failure) = self else { return false }
        return failure.module != .stt
    }
}

protocol KeychainBackend: Sendable {}

enum Keychain {
    @TaskLocal static var backend: (any KeychainBackend)?
    static func get(account: String) -> String { "" }
}

struct MCPApprovalRequest: Identifiable, Equatable, Sendable {
    static let claimPrefix = "A client identifying itself as "

    let id: UUID
    let clientLabel: String
    let summary: String
    var isDestructive = false
}

@MainActor
final class MCPServerController {
    static let shared = MCPServerController()
    func approve(_ id: UUID) {}
    func deny(_ id: UUID) {}
}

@MainActor
final class WindowManager {
    static let shared = WindowManager()
    func show(pane: Pane, focus: SettingFocus?) {}
}

@MainActor
final class PermissionsMonitor {
    static let shared = PermissionsMonitor()
    func openMicSettings() {}
}

@MainActor
@Observable
final class LocalModelStore {
    static let shared = LocalModelStore()
    var downloadProgress: [String: Double] = [:]
    var downloadErrors: [String: String] = [:]
}

@MainActor
final class NSPasteboard {
    enum PasteboardType { case string }

    static let general = NSPasteboard()
    private(set) var writes = 0
    func clearContents() {}
    func setString(_ string: String, forType type: PasteboardType) { writes += 1 }
}

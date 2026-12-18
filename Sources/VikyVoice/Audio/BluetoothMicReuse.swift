import Foundation
import Observation
import VikyEngineCore

@MainActor
protocol BluetoothMicHoldDriver: AnyObject {
    var isHolding: Bool { get }
    var onChange: (@MainActor (Bool) -> Void)? { get set }
    func arm(deviceUID: String, requiresSystemDefault: Bool)
    func beginIdle()
    func cancel()
}

extension BluetoothMicHold: BluetoothMicHoldDriver {}

@MainActor
@Observable
final class BluetoothMicReuse {
    static let playbackStarting = Notification.Name("VikyVoice.playbackStarting")

    private struct Preferences: Equatable {
        let enabled: Bool
        let inputID: String
        let inputModelID: String

        init(_ defaults: UserDefaults) {
            enabled = defaults.setting(
                SettingsKeys.keepBluetoothMicWarm, default: SettingsDefaults.keepBluetoothMicWarm)
            inputID = defaults.setting(SettingsKeys.inputDeviceID, default: SettingsDefaults.inputDeviceID)
            inputModelID = defaults.setting(
                SettingsKeys.inputDeviceModelID, default: SettingsDefaults.inputDeviceModelID)
        }
    }

    private struct OpeningTake {
        let id: UUID
        var boundUID: String?
    }

    @ObservationIgnored private var driver: (any BluetoothMicHoldDriver)?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var defaultsObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var playbackObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var preferences: Preferences?
    @ObservationIgnored private var openingTake: OpeningTake?
    @ObservationIgnored private var armedTake: (id: UUID, uid: String)?
    @ObservationIgnored private var admissionSuspended = false
    private(set) var isHolding = false

    func install(_ driver: any BluetoothMicHoldDriver, defaults: UserDefaults = SettingsPreferences.defaults) {
        precondition(self.driver == nil, "Bluetooth microphone reuse already has a hold driver")
        self.driver = driver
        self.defaults = defaults
        preferences = Preferences(defaults)
        isHolding = driver.isHolding
        driver.onChange = { [weak self] in self?.isHolding = $0 }
        playbackObserver = NotificationCenter.default.addObserver(
            forName: Self.playbackStarting, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPreferences() }
        }
    }

    isolated deinit {
        if let playbackObserver { NotificationCenter.default.removeObserver(playbackObserver) }
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        driver?.cancel()
    }

    func startManualTake(_ id: UUID) {
        refreshPreferences()
        guard !admissionSuspended, preferences?.enabled == true else { return }
        openingTake = OpeningTake(id: id)
    }

    func didBind(_ uid: String?, for takeID: UUID) {
        refreshPreferences()
        guard openingTake?.id == takeID else { return }
        if let armedTake, armedTake.uid != uid { releaseHold() }
        openingTake?.boundUID = uid
    }

    func needsConfirmedAudio(for takeID: UUID) -> Bool {
        openingTake?.id == takeID && openingTake?.boundUID != nil
    }

    func confirmAudio(boundUID: String?, for takeID: UUID, selection: AudioDeviceSelection) {
        guard openingTake?.id == takeID else { return }
        refreshPreferences()
        guard let openingTake, openingTake.id == takeID else { return }
        guard let uid = boundUID, !uid.isEmpty, uid == openingTake.boundUID else {
            cancel()
            return
        }
        if case .device(let selectedUID, _) = selection, selectedUID != uid {
            cancel()
            return
        }
        self.openingTake = nil
        armedTake = (takeID, uid)
        driver?.arm(deviceUID: uid, requiresSystemDefault: selection == .systemDefault)
    }

    func stop(for takeID: UUID) {
        refreshPreferences()
        if openingTake?.id == takeID { openingTake = nil }
        if armedTake?.id == takeID { driver?.beginIdle() }
    }

    func invalidate(takeID: UUID) {
        if openingTake?.id == takeID { cancel() }
        if armedTake?.id == takeID { releaseHold() }
    }

    func deviceLost(_ uid: String, for takeID: UUID) {
        if openingTake?.id == takeID, openingTake?.boundUID == uid { cancel() }
        if armedTake?.id == takeID, armedTake?.uid == uid { releaseHold() }
    }

    func cancel() {
        openingTake = nil
        releaseHold()
    }

    func suspendAdmission() {
        admissionSuspended = true
        cancel()
    }

    func resumeAdmission() { admissionSuspended = false }

    private func refreshPreferences() {
        guard let defaults else { return }
        let next = Preferences(defaults)
        guard next != preferences else { return }
        preferences = next
        cancel()
    }

    private func releaseHold() {
        guard armedTake != nil else { return }
        armedTake = nil
        driver?.cancel()
    }
}

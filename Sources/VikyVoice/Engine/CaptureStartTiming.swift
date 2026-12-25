import CoreAudio
import Foundation

enum CaptureHearing: Int, Comparable {
    case nothing, digitalSilence, settlingNoise, sound

    private static let bluetoothSettlingFloorDBFS: Float = -70

    init(rms: Float, checkingForSettlingNoise: Bool = false) {
        guard rms.isFinite, rms >= 0 else {
            self = .nothing
            return
        }
        if rms == 0 {
            self = .digitalSilence
        } else if checkingForSettlingNoise, 20 * log10(rms) < Self.bluetoothSettlingFloorDBFS {
            self = .settlingNoise
        } else {
            self = .sound
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct CaptureStartTiming {
    private static let startCueWindow: Duration = .milliseconds(2_500)

    private let pressedAt: ContinuousClock.Instant
    private var micRequested: Duration?
    private var micOpened: Duration?
    private(set) var heard = CaptureHearing.nothing
    private var startCuePending = true

    init(pressedAt: ContinuousClock.Instant) {
        self.pressedAt = pressedAt
    }

    mutating func requestMic(at now: ContinuousClock.Instant = .now) {
        micRequested = micRequested ?? pressedAt.duration(to: now)
    }

    mutating func openMic(at now: ContinuousClock.Instant = .now) {
        micOpened = micOpened ?? pressedAt.duration(to: now)
    }

    mutating func hear(
        _ hearing: CaptureHearing, levelDB: Float, at now: ContinuousClock.Instant = .now
    ) -> String? {
        guard hearing > heard else { return nil }
        let isFirstAudio = heard == .nothing
        heard = hearing
        let elapsed = Self.milliseconds(pressedAt.duration(to: now))
        let level = "levelDBFS=\(Int(exactly: levelDB.rounded()).map(String.init) ?? "unavailable")"
        guard isFirstAudio else {
            return hearing == .sound ? "capture.firstSignal firstSignalMs=\(elapsed) \(level)" : nil
        }
        return "capture.firstAudio micRequestedMs=\(Self.milliseconds(micRequested)) "
            + "micOpenMs=\(Self.milliseconds(micOpened)) firstAudioMs=\(elapsed) "
            + "silent=\(hearing == .digitalSilence) \(level)"
    }

    mutating func suppressStartCue() {
        startCuePending = false
    }

    mutating func consumeStartCue(at now: ContinuousClock.Instant = .now) -> Bool {
        guard startCuePending else { return false }
        suppressStartCue()
        return pressedAt.duration(to: now) <= Self.startCueWindow
    }

    private static func milliseconds(_ duration: Duration?) -> String {
        duration.map { String(Int(($0 / .milliseconds(1)).rounded())) } ?? "none"
    }
}

enum CaptureCueRoute: Equatable {
    case ordinary
    case bluetooth
    case unverified

    init(inputUID: String?) {
        guard let inputUID else {
            self = .unverified
            return
        }
        var uid = inputUID as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = Self.address(kAudioHardwarePropertyTranslateUIDToDevice)
        let result = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(Self.system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        guard result == noErr, device != kAudioObjectUnknown,
            let transport = Self.property(kAudioDevicePropertyTransportType, of: device),
            transport != kAudioDeviceTransportTypeUnknown
        else {
            self = .unverified
            return
        }
        self = Self.isBluetooth(transport) ? .bluetooth : .ordinary
    }

    static func bluetoothHeadphonesOutputUID() -> String? {
        guard let device = property(kAudioHardwarePropertyDefaultOutputDevice, of: system),
            device != kAudioObjectUnknown, isBluetooth(property(kAudioDevicePropertyTransportType, of: device))
        else { return nil }
        var address = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
            size > 0, size.isMultiple(of: UInt32(MemoryLayout<AudioStreamID>.stride))
        else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.stride)
        let result = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams)
        guard result == noErr, streams.allSatisfy(isHeadphoneStream) else { return nil }
        address = Self.address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        let identifier = uid.takeRetainedValue() as String
        guard !identifier.isEmpty, property(kAudioHardwarePropertyDefaultOutputDevice, of: system) == device
        else { return nil }
        return identifier
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func isBluetooth(_ transport: UInt32?) -> Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func isHeadphoneStream(_ stream: AudioStreamID) -> Bool {
        property(kAudioStreamPropertyTerminalType, of: stream) == kAudioStreamTerminalTypeHeadphones
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func property(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> UInt32? {
        var address = Self.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

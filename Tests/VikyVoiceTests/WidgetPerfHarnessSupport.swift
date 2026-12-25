import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOSurface
import Metal
import QuartzCore

@testable import VikyVoice

struct PerfResourceSample {
    let wallNs: UInt64
    let userNs: UInt64
    let systemNs: UInt64
    let instructions: UInt64
    let pkgIdleWakeups: UInt64
    let interruptWakeups: UInt64
    let physFootprint: UInt64
    let peakFootprint: UInt64
    let csw: Int32
    let machSyscalls: Int32

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(max(1, timebase.denom))
        return (ticks / denom) * numer + ((ticks % denom) * numer) / denom
    }

    static func capture() -> PerfResourceSample {
        let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var ru = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &ru) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        var events = task_events_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_events_info>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &events) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), $0, &count)
            }
        }
        return PerfResourceSample(
            wallNs: wall,
            userNs: ticksToNs(ru.ri_user_time),
            systemNs: ticksToNs(ru.ri_system_time),
            instructions: ru.ri_instructions,
            pkgIdleWakeups: ru.ri_pkg_idle_wkups,
            interruptWakeups: ru.ri_interrupt_wkups,
            physFootprint: ru.ri_phys_footprint,
            peakFootprint: ru.ri_lifetime_max_phys_footprint,
            csw: events.csw,
            machSyscalls: events.syscalls_mach
        )
    }

    func delta(since earlier: PerfResourceSample) -> PerfResourceDelta {
        let wallSec = Double(wallNs &- earlier.wallNs) / 1e9
        let cpuNs = (userNs &- earlier.userNs) &+ (systemNs &- earlier.systemNs)
        return PerfResourceDelta(
            wallSec: wallSec,
            cpuMs: Double(cpuNs) / 1e6,
            cpuPct: wallSec > 0 ? (Double(cpuNs) / 1e9 / wallSec) * 100 : 0,
            instructions: instructions &- earlier.instructions,
            pkgIdleWakeups: pkgIdleWakeups &- earlier.pkgIdleWakeups,
            interruptWakeups: interruptWakeups &- earlier.interruptWakeups,
            csw: Int64(csw) - Int64(earlier.csw),
            machSyscalls: Int64(machSyscalls) - Int64(earlier.machSyscalls),
            footprintMB: Double(physFootprint) / (1024 * 1024),
            footprintDeltaMB: Double(Int64(physFootprint) - Int64(earlier.physFootprint)) / (1024 * 1024),
            peakMB: Double(peakFootprint) / (1024 * 1024)
        )
    }
}

struct PerfResourceDelta {
    let wallSec: Double
    let cpuMs: Double
    let cpuPct: Double
    let instructions: UInt64
    let pkgIdleWakeups: UInt64
    let interruptWakeups: UInt64
    let csw: Int64
    let machSyscalls: Int64
    let footprintMB: Double
    let footprintDeltaMB: Double
    let peakMB: Double

    var pkgWakeupsPerSec: Double { wallSec > 0 ? Double(pkgIdleWakeups) / wallSec : 0 }
    var intWakeupsPerSec: Double { wallSec > 0 ? Double(interruptWakeups) / wallSec : 0 }
    var cswPerSec: Double { wallSec > 0 ? Double(csw) / wallSec : 0 }
    var machPerSec: Double { wallSec > 0 ? Double(machSyscalls) / wallSec : 0 }
    var mInstrPerSec: Double { wallSec > 0 ? Double(instructions) / 1e6 / wallSec : 0 }
}

enum PerfCGSBridge {
    typealias MainConnectionID = @convention(c) () -> Int32
    typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> CFArray?
    typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus
    typealias GetConnectionIDForPSN = @convention(c) (Int32, UnsafeRawPointer, UnsafeMutablePointer<Int32>) -> Int32
    typealias GetOnScreenWindowCount = @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>) -> Int32
    typealias GetOnScreenWindowList =
        @convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias GetWindowLevel = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> Int32
    typealias GetWindowBounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
    typealias WindowListCreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> CGImage?

    static let mainConnectionID: MainConnectionID? = load("CGSMainConnectionID")
    static let copyManagedDisplaySpaces: CopyManagedDisplaySpaces? = load("CGSCopyManagedDisplaySpaces")
    static let getProcessForPID: GetProcessForPIDFn? = load("GetProcessForPID")
    static let getConnectionIDForPSN: GetConnectionIDForPSN? = load("CGSGetConnectionIDForPSN")
    static let getOnScreenWindowCount: GetOnScreenWindowCount? = load("CGSGetOnScreenWindowCount")
    static let getOnScreenWindowList: GetOnScreenWindowList? = load("CGSGetOnScreenWindowList")
    static let getWindowLevel: GetWindowLevel? = load("CGSGetWindowLevel")
    static let getWindowBounds: GetWindowBounds? = load("CGSGetWindowBounds")
    static let windowListCreateImage: WindowListCreateImage? = load("CGWindowListCreateImage")

    private static func load<T>(_ symbol: String) -> T? {
        guard let handle = dlopen(nil, RTLD_LAZY), let ptr = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(ptr, to: T.self)
    }
}

func perfMedian(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
}

func perfPercentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
    return sorted[idx]
}

func perfCountLayers(in layer: CALayer?) -> Int {
    guard let layer else { return 0 }
    return 1 + (layer.sublayers ?? []).reduce(0) { $0 + perfCountLayers(in: $1) }
}

@MainActor
func perfMakeMotion(for style: WidgetStyle) -> any WidgetMotion {
    switch style {
    case .fluid: FluidMotion()
    case .matrix: MatrixMotion()
    case .voiceBars: VoiceBarsMotion()
    case .voiceWave: VoiceWaveMotion()
    case .ember: EmberMotion()
    }
}

func perfCommitAndWait(_ commands: any MTLCommandBuffer) -> (commitUs: Double, gpuUs: Double) {
    let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    commands.commit()
    let t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    commands.waitUntilCompleted()
    let gpu = commands.gpuEndTime > commands.gpuStartTime ? (commands.gpuEndTime - commands.gpuStartTime) * 1e6 : 0
    return (Double(t1 &- t0) / 1000.0, gpu)
}

func perfPixelDiff(_ a: [UInt8], _ b: [UInt8]) -> (maxCh: Int, meanVis: Double, pctGe8: Double) {
    var maxD = 0
    var sumD = 0
    var vis = 0
    var ge8 = 0
    for p in stride(from: 0, to: min(a.count, b.count), by: 4) {
        if a[p + 3] == 0 && b[p + 3] == 0 { continue }
        vis += 1
        let d0 = abs(Int(a[p]) - Int(b[p]))
        let d1 = abs(Int(a[p + 1]) - Int(b[p + 1]))
        let d2 = abs(Int(a[p + 2]) - Int(b[p + 2]))
        let d3 = abs(Int(a[p + 3]) - Int(b[p + 3]))
        let md = max(max(d0, d1), max(d2, d3))
        if md > maxD { maxD = md }
        sumD += d0 + d1 + d2 + d3
        if md >= 8 { ge8 += 1 }
    }
    return (maxD, Double(sumD) / Double(max(1, vis * 4)), Double(ge8) * 100 / Double(max(1, vis)))
}

func perfMakeCGImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let provider = CGDataProvider(data: Data(pixels) as CFData)
    else { return nil }
    let info = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
    )
}

func perfCGImageBytes(_ image: CGImage) -> [UInt8] {
    let w = image.width
    let h = image.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return buf }
    let info = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    buf.withUnsafeMutableBytes { ptr in
        guard
            let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: info.rawValue)
        else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return buf
}

@MainActor
func perfLegacyFullscreenDisplayIDs() -> Set<String> {
    var bounds: [String: CGRect] = [:]
    for screen in NSScreen.screens {
        guard
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let id = FullScreenSpaces.displayID(number.uint32Value)
        else { continue }
        bounds[id] = CGDisplayBounds(number.uint32Value)
    }
    let spaceIDs = FullScreenSpaces.spaceFullscreenDisplayIDs()
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return spaceIDs }
    let windows = FullScreenSpaces.completeFrontmostWindows(for: pid)
    return spaceIDs.union(FullScreenSpaces.borderlessDisplayIDs(for: windows, displayBounds: bounds))
}

@MainActor
func perfEnsureAppLoop() async {
    let app = NSApplication.shared
    guard !app.isRunning else { return }
    app.setActivationPolicy(.accessory)
    RunLoop.main.perform { MainActor.assumeIsolated { NSApplication.shared.run() } }
    for _ in 0..<50 where !app.isRunning {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

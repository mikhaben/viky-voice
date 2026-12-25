import AppKit
import Darwin
import IOKit
import QuartzCore

enum PerformanceMeters {
    static func instructions() -> UInt64 { usage().ri_instructions }
    static func footprintMegabytes() -> Double { Double(usage().ri_phys_footprint) / 1_048_576 }

    private static func usage() -> rusage_info_v4 {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(status == 0, "proc_pid_rusage failed with \(errno)")
        return usage
    }

    private static let threadCounts: (@convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32).self)
    }()

    static func mainThreadCounts() -> (instructions: UInt64, cycles: UInt64) {
        dispatchPrecondition(condition: .onQueue(.main))
        var counts: (UInt64, UInt64) = (0, 0)
        guard let threadCounts, threadCounts(1, &counts, 16) == 0 else { return (0, 0) }
        return (counts.0, counts.1)
    }

    static func mainThreadMilliseconds() -> Double {
        dispatchPrecondition(condition: .onQueue(.main))
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
    }

    static func processMilliseconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6
    }

    static func afterNextCommit(_ handler: @escaping @convention(block) () -> Void) {
        typealias AddHandler = @convention(c) (AnyClass, Selector, @convention(block) () -> Void, Int32) -> Void
        let postCommit: Int32 = 2
        let selector = NSSelectorFromString("addCommitHandler:forPhase:")
        guard let method = class_getClassMethod(CATransaction.self, selector) else {
            preconditionFailure("CATransaction has no commit handlers on this system")
        }
        unsafeBitCast(method_getImplementation(method), to: AddHandler.self)(
            CATransaction.self, selector, handler, postCommit)
    }

    static func now() -> Double { CACurrentMediaTime() * 1000 }

    static func gpuMilliseconds(creatorSuffix: String) -> Double {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
                == KERN_SUCCESS
        else { return .nan }
        defer { IOObjectRelease(iterator) }
        var total = 0.0
        while case let accelerator = IOIteratorNext(iterator), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(children) }
            while case let client = IOIteratorNext(children), client != 0 {
                defer { IOObjectRelease(client) }
                guard
                    let creator = IORegistryEntryCreateCFProperty(
                        client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                        as? String, creator.hasSuffix(creatorSuffix) || creator.hasPrefix(creatorSuffix),
                    let usage = IORegistryEntryCreateCFProperty(
                        client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                        as? [[String: Any]]
                else { continue }
                for queue in usage {
                    total += ((queue["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) / 1e6
                }
            }
        }
        return total
    }

    static func windowServerGPU() -> Double { gpuMilliseconds(creatorSuffix: ", WindowServer") }
    static func ownGPU() -> Double { gpuMilliseconds(creatorSuffix: "pid \(getpid()),") }
}

struct RunLoopPass {
    let start: Double
    let end: Double
    let cpu: Double
}

struct CommittedFrame {
    let end: Double
    let counts: (instructions: UInt64, cycles: UInt64)
}

@MainActor
final class RunLoopRecorder {
    private(set) var passes: [RunLoopPass] = []
    private(set) var firstFrame: CommittedFrame?
    private var observers: [CFRunLoopObserver] = []
    private var woke = PerformanceMeters.now()
    private var cpuAtWake = PerformanceMeters.mainThreadMilliseconds()
    static let quietPass = 0.3

    init() {
        add(.afterWaiting, order: -2_147_000_000) { recorder in
            recorder.woke = PerformanceMeters.now()
            recorder.cpuAtWake = PerformanceMeters.mainThreadMilliseconds()
        }
        add([.beforeWaiting, .exit], order: 2_000_010) { recorder in
            let end = PerformanceMeters.now()
            let cpu = PerformanceMeters.mainThreadMilliseconds()
            if cpu - recorder.cpuAtWake > Self.quietPass {
                recorder.passes.append(RunLoopPass(start: recorder.woke, end: end, cpu: cpu - recorder.cpuAtWake))
            }
            recorder.woke = end
            recorder.cpuAtWake = cpu
        }
    }

    func reset() { passes.removeAll(keepingCapacity: true) }

    func recordNextCommit() {
        firstFrame = nil
        PerformanceMeters.afterNextCommit { [weak self] in
            let end = PerformanceMeters.now()
            let counts = PerformanceMeters.mainThreadCounts()
            MainActor.assumeIsolated { self?.firstFrame = CommittedFrame(end: end, counts: counts) }
        }
    }

    func invalidate() {
        for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observers.removeAll()
    }

    private func add(
        _ activity: CFRunLoopActivity, order: CFIndex, _ action: @escaping @MainActor (RunLoopRecorder) -> Void
    ) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        guard let observer else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }
}

struct LayerCensus: Encodable {
    var layers = 0
    var hidden = 0
    var shadows = 0
    var shadowsWithoutPath = 0
    var masks = 0
    var roundedClips = 0
    var plainClips = 0
    var blendFilters = 0
    var filters = 0
    var backdrops = 0
    var groupOpacity = 0
    var contents = 0
    var contentsMegabytes = 0.0
    var classes: [String: Int] = [:]
    var viewClasses: [String: Int] = [:]

    @MainActor
    init(_ root: NSView?) {
        guard let root else { return }
        if let layer = root.layer { visit(layer) }
        var stack = [root]
        while let view = stack.popLast() {
            viewClasses[String(describing: type(of: view)), default: 0] += 1
            stack.append(contentsOf: view.subviews)
        }
    }

    @MainActor
    private mutating func visit(_ layer: CALayer) {
        layers += 1
        classes[String(describing: type(of: layer)), default: 0] += 1
        if layer.isHidden || layer.opacity == 0 { hidden += 1 }
        if layer.shadowOpacity > 0 {
            shadows += 1
            if layer.shadowPath == nil { shadowsWithoutPath += 1 }
        }
        if let mask = layer.mask {
            masks += 1
            visit(mask)
        }
        if layer.masksToBounds {
            if layer.cornerRadius > 0 { roundedClips += 1 } else { plainClips += 1 }
        }
        if layer.compositingFilter != nil { blendFilters += 1 }
        if layer.filters?.isEmpty == false { filters += 1 }
        if layer.backgroundFilters?.isEmpty == false || String(describing: type(of: layer)).contains("Backdrop") {
            backdrops += 1
        }
        if layer.opacity < 1, layer.opacity > 0, layer.sublayers?.isEmpty == false { groupOpacity += 1 }
        if layer.contents != nil {
            contents += 1
            let scale = layer.contentsScale
            contentsMegabytes += layer.bounds.width * layer.bounds.height * scale * scale * 4 / 1_048_576
        }
        for child in layer.sublayers ?? [] { visit(child) }
    }
}

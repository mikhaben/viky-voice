import AppKit

struct FullScreenWindowBox: Equatable, Hashable, Sendable {
    let id: UInt32
    let bounds: CGRect
}

enum FullScreenCheapWindows: Equatable, Sendable {
    case available([FullScreenWindowBox])
    case unavailable
}

enum FullScreenCheckReason: Equatable, Sendable {
    case timer
    case notification
}

struct FullScreenCheckPolicy: Sendable {
    static let safetyNetTickInterval = 20

    private(set) var lastFrontmostPID: pid_t?
    private(set) var pinnedCompletePID: pid_t?
    private(set) var ticksSinceComplete = 0

    mutating func resolve(
        frontmostPID: pid_t?,
        reason: FullScreenCheckReason,
        displayBounds: [String: CGRect],
        spaceIDs: Set<String>,
        fetchCheap: (pid_t) -> FullScreenCheapWindows,
        fetchComplete: (pid_t) -> [FullScreenWindowBox]
    ) -> Set<String> {
        if frontmostPID != lastFrontmostPID {
            lastFrontmostPID = frontmostPID
            pinnedCompletePID = nil
        }
        guard let pid = frontmostPID else { return spaceIDs }

        let mustRunComplete =
            reason == .notification
            || pinnedCompletePID == pid
            || ticksSinceComplete >= Self.safetyNetTickInterval - 1

        if mustRunComplete {
            ticksSinceComplete = 0
            let completeWindows = fetchComplete(pid)
            let completeIDs = FullScreenSpaces.borderlessDisplayIDs(
                for: completeWindows, displayBounds: displayBounds)
            if pinnedCompletePID != pid {
                let cheap = fetchCheap(pid)
                switch cheap {
                case .unavailable:
                    pinnedCompletePID = pid
                case .available(let cheapWindows):
                    let cheapWindowIDs = Set(cheapWindows.map(\.id))
                    let completeWindowIDs = Set(completeWindows.map(\.id))
                    let cheapDisplayIDs = FullScreenSpaces.borderlessDisplayIDs(
                        for: cheapWindows, displayBounds: displayBounds)
                    if cheapWindowIDs != completeWindowIDs || cheapDisplayIDs != completeIDs {
                        pinnedCompletePID = pid
                    }
                }
            }
            return spaceIDs.union(completeIDs)
        }

        ticksSinceComplete += 1
        switch fetchCheap(pid) {
        case .available(let cheapWindows):
            return spaceIDs.union(
                FullScreenSpaces.borderlessDisplayIDs(for: cheapWindows, displayBounds: displayBounds))
        case .unavailable:
            pinnedCompletePID = pid
            ticksSinceComplete = 0
            let completeWindows = fetchComplete(pid)
            return spaceIDs.union(
                FullScreenSpaces.borderlessDisplayIDs(for: completeWindows, displayBounds: displayBounds))
        }
    }
}

enum FullScreenSpaces {
    private typealias CGSMainConnectionID = @convention(c) () -> Int32
    private typealias CGSCopyManagedDisplaySpaces = @convention(c) (Int32) -> CFArray?
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus
    private typealias CGSGetConnectionIDForPSN =
        @convention(c) (Int32, UnsafeRawPointer, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CGSGetOnScreenWindowCount =
        @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CGSGetOnScreenWindowList =
        @convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CGSGetWindowLevel = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CGSGetWindowBounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32

    private struct WindowSymbols {
        let getPSN: GetProcessForPIDFn
        let getConnection: CGSGetConnectionIDForPSN
        let getCount: CGSGetOnScreenWindowCount
        let getList: CGSGetOnScreenWindowList
        let getLevel: CGSGetWindowLevel
        let getBounds: CGSGetWindowBounds
    }

    private static let fullscreenSpaceType = 4

    private static let resolved: (main: CGSMainConnectionID, copy: CGSCopyManagedDisplaySpaces)? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
            let mainID = dlsym(handle, "CGSMainConnectionID"),
            let copySpaces = dlsym(handle, "CGSCopyManagedDisplaySpaces")
        else {
            Log.event(
                .app, .error, "widget.fullscreen.spacesUnavailable outcome=window-detection-only")
            return nil
        }
        return (
            unsafeBitCast(mainID, to: CGSMainConnectionID.self),
            unsafeBitCast(copySpaces, to: CGSCopyManagedDisplaySpaces.self)
        )
    }()

    private static let windowSymbols: WindowSymbols? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
            let getPSN = dlsym(handle, "GetProcessForPID"),
            let getConn = dlsym(handle, "CGSGetConnectionIDForPSN"),
            let getCount = dlsym(handle, "CGSGetOnScreenWindowCount"),
            let getList = dlsym(handle, "CGSGetOnScreenWindowList"),
            let getLevel = dlsym(handle, "CGSGetWindowLevel"),
            let getBounds = dlsym(handle, "CGSGetWindowBounds")
        else { return nil }
        return WindowSymbols(
            getPSN: unsafeBitCast(getPSN, to: GetProcessForPIDFn.self),
            getConnection: unsafeBitCast(getConn, to: CGSGetConnectionIDForPSN.self),
            getCount: unsafeBitCast(getCount, to: CGSGetOnScreenWindowCount.self),
            getList: unsafeBitCast(getList, to: CGSGetOnScreenWindowList.self),
            getLevel: unsafeBitCast(getLevel, to: CGSGetWindowLevel.self),
            getBounds: unsafeBitCast(getBounds, to: CGSGetWindowBounds.self)
        )
    }()

    @MainActor
    final class Monitor {
        private var cachedPID: pid_t = -1
        private var cachedTargetCID: Int32 = 0
        private(set) var policy = FullScreenCheckPolicy()

        func fullscreenDisplayIDs(
            reason: FullScreenCheckReason,
            displayBounds: [String: CGRect],
            frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier
        ) -> Set<String> {
            let spaceIDs = FullScreenSpaces.spaceFullscreenDisplayIDs()
            return policy.resolve(
                frontmostPID: frontmostPID,
                reason: reason,
                displayBounds: displayBounds,
                spaceIDs: spaceIDs,
                fetchCheap: { pid in self.cheapFrontmostWindows(for: pid) },
                fetchComplete: { pid in FullScreenSpaces.completeFrontmostWindows(for: pid) }
            )
        }

        private func cheapFrontmostWindows(for pid: pid_t) -> FullScreenCheapWindows {
            guard let resolved = FullScreenSpaces.resolved,
                let symbols = FullScreenSpaces.windowSymbols
            else { return .unavailable }
            let mainCID = resolved.main()
            if pid != cachedPID {
                var psn: (UInt32, UInt32) = (0, 0)
                let gotPSN =
                    withUnsafeMutableBytes(of: &psn) { ptr in
                        guard let base = ptr.baseAddress else { return OSStatus(-1) }
                        return symbols.getPSN(pid, base)
                    } == noErr
                var targetCID: Int32 = 0
                let gotConn =
                    gotPSN
                    && withUnsafeBytes(of: &psn) { ptr in
                        guard let base = ptr.baseAddress else { return Int32(-1) }
                        return symbols.getConnection(mainCID, base, &targetCID)
                    } == 0
                cachedPID = pid
                cachedTargetCID = gotConn ? targetCID : 0
            }
            guard cachedTargetCID != 0 else { return .unavailable }

            var count: Int32 = 0
            guard symbols.getCount(mainCID, cachedTargetCID, &count) == 0 else { return .unavailable }
            guard count > 0 else { return .available([]) }

            var list = [UInt32](repeating: 0, count: Int(count))
            var outCount: Int32 = 0
            guard symbols.getList(mainCID, cachedTargetCID, count, &list, &outCount) == 0 else {
                return .unavailable
            }
            var boxes: [FullScreenWindowBox] = []
            boxes.reserveCapacity(Int(min(outCount, count)))
            for idx in 0..<Int(min(outCount, count)) {
                let wid = list[idx]
                var level: Int32 = -1
                guard symbols.getLevel(mainCID, wid, &level) == 0 else { return .unavailable }
                guard level == 0 else { continue }
                var rect = CGRect.zero
                guard symbols.getBounds(mainCID, wid, &rect) == 0 else { return .unavailable }
                boxes.append(FullScreenWindowBox(id: wid, bounds: rect))
            }
            return .available(boxes)
        }
    }

    static func spaceFullscreenDisplayIDs() -> Set<String> {
        let displays = resolved.flatMap { $0.copy($0.main()) as? [[String: Any]] } ?? []
        return fullscreenIDs(from: displays)
    }

    static func completeFrontmostWindows(for frontmostPID: pid_t) -> [FullScreenWindowBox] {
        let windows =
            CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]] ?? []
        return frontmostWindows(from: windows, frontmostPID: frontmostPID)
    }

    static func frontmostWindows(
        from onScreenWindows: [[String: Any]], frontmostPID: pid_t
    ) -> [FullScreenWindowBox] {
        onScreenWindows.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? Int == Int(frontmostPID),
                window[kCGWindowLayer as String] as? Int == 0,
                let number = window[kCGWindowNumber as String] as? Int,
                let rawBounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: rawBounds)
            else { return nil }
            return FullScreenWindowBox(id: UInt32(truncatingIfNeeded: number), bounds: frame)
        }
    }

    static func borderlessDisplayIDs(
        for windows: [FullScreenWindowBox], displayBounds: [String: CGRect]
    ) -> Set<String> {
        var out: Set<String> = []
        for window in windows {
            for (id, bounds) in displayBounds where window.bounds.contains(bounds) {
                out.insert(id)
            }
        }
        return out
    }

    static func displayID(_ number: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func fullscreenIDs(from displays: [[String: Any]]) -> Set<String> {
        var out: Set<String> = []
        for display in displays {
            guard let id = display["Display Identifier"] as? String,
                let current = display["Current Space"] as? [String: Any],
                let type = current["type"] as? Int
            else { continue }
            if type == fullscreenSpaceType { out.insert(id) }
        }
        return out
    }
}

import AppKit

enum FullScreenSpaces {
    private typealias CGSMainConnectionID = @convention(c) () -> Int32
    private typealias CGSCopyManagedDisplaySpaces = @convention(c) (Int32) -> CFArray?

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

    @MainActor
    static func fullscreenDisplayIDs() -> Set<String> {
        let displays = resolved.flatMap { $0.copy($0.main()) as? [[String: Any]] } ?? []
        let windows =
            CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]] ?? []
        var bounds: [String: CGRect] = [:]
        for screen in NSScreen.screens {
            guard
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? NSNumber,
                let id = displayID(number.uint32Value)
            else { continue }
            bounds[id] = CGDisplayBounds(number.uint32Value)
        }
        return fullscreenIDs(
            from: displays, onScreenWindows: windows,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            displayBounds: bounds)
    }

    static func displayID(_ number: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func fullscreenIDs(
        from displays: [[String: Any]],
        onScreenWindows: [[String: Any]] = [],
        frontmostPID: pid_t? = nil,
        displayBounds: [String: CGRect] = [:]
    ) -> Set<String> {
        var out: Set<String> = []
        for display in displays {
            guard let id = display["Display Identifier"] as? String,
                let current = display["Current Space"] as? [String: Any],
                let type = current["type"] as? Int
            else { continue }
            if type == fullscreenSpaceType { out.insert(id) }
        }
        if let frontmostPID {
            for window in onScreenWindows {
                guard window[kCGWindowOwnerPID as String] as? Int == Int(frontmostPID),
                    window[kCGWindowLayer as String] as? Int == 0,
                    let rawBounds = window[kCGWindowBounds as String] as? NSDictionary,
                    let frame = CGRect(dictionaryRepresentation: rawBounds)
                else { continue }
                for (id, bounds) in displayBounds where frame.contains(bounds) {
                    out.insert(id)
                }
            }
        }
        return out
    }
}

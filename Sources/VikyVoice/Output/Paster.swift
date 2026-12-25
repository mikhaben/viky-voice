import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Delivers transcribed/transformed text to the frontmost app — or, when the take carries a
/// `DeliveryOrigin`, to the app it started in, brought back to the front first. Never activates our
/// own windows: the text must land where the user was focused, not here.
///
/// `@MainActor`, not a standalone actor: `NSPasteboard` has no documented thread-safety
/// guarantee and AppKit convention treats it as main-thread-only, so the serialization below has
/// to happen on the same actor that already owns the rest of AppKit rather than a background one.
@MainActor
enum Paster {
    enum DeliveryError: LocalizedError {
        case postEventAccessDenied
        case pasteFailed

        var errorDescription: String? {
            switch self {
            case .postEventAccessDenied:
                "Paste permission not granted (System Settings → Privacy & Security → Accessibility)."
            case .pasteFailed:
                "Paste failed — the text was copied to the clipboard instead."
            }
        }
    }

    /// Chains deliveries end-to-end (snapshot → write → paste → restore) so a second, fast
    /// back-to-back dictation can never write over — or restore into the middle of — the first
    /// one's clipboard round trip. Being `@MainActor` doesn't by itself guarantee that: every
    /// `await` in `performDelivery` (the origin activation wait, up to ~1.3 s, and the ⌘V settle
    /// delay) is a suspension point where a second `deliver` call could otherwise interleave its
    /// own snapshot/write. Reading
    /// `lastDelivery` and replacing it with the new chain tail happen back-to-back with no `await`
    /// in between, so two overlapping calls can't race that handoff itself.
    private static var lastDelivery: Task<Void, Never>?

    /// How long the transcript stays on the pasteboard before the previous contents go back. The
    /// synthetic ⌘V is posted asynchronously: a slow target app that reads the pasteboard after the
    /// restore pastes whatever was there before — which can be a password. 400 ms and 1.5 s both
    /// failed in the field, so the wait is generous and, since it no longer blocks the delivery
    /// step, costs the take nothing.
    static let clipboardRestoreDelay: Duration = .seconds(4)

    /// A restore that is waiting out `clipboardRestoreDelay`. Held statically so a later delivery —
    /// or quit — can flush it early instead of snapshotting the transient transcript.
    private struct PendingRestore {
        let marker: UUID
        let snapshot: PasteboardSnapshot
        var task: Task<Void, Never>?
    }

    private static var pendingRestore: PendingRestore?

    /// Runs the deferred restore now: cancels its timer, puts the previous clipboard back if the
    /// marker we wrote is still there, and clears the slot. Idempotent — a second call is a no-op.
    static func flushPendingRestore() {
        guard let pending = pendingRestore else { return }
        pendingRestore = nil
        pending.task?.cancel()
        // Marker check: if the pasteboard no longer carries the UUID we wrote — the user copied
        // something new, or another delivery already ran its own restore — the clipboard isn't ours
        // to touch anymore, so leave it alone rather than clobbering it.
        guard currentMarker() == pending.marker else {
            Log.event(.delivery, .info, "clipboard.restore restored=false reason=markerLost")
            return
        }
        pending.snapshot.restore()
        Log.event(.delivery, .info, "clipboard.restore restored=true")
    }

    static func deliver(
        text: String, copyToClipboard: Bool, pasteAtCursor: Bool, pressEnterAfterPaste: Bool,
        restoreClipboard: Bool, origin: DeliveryOrigin? = nil,
        isRecording: @escaping @MainActor () -> Bool = { false }
    ) async throws {
        let previous = lastDelivery
        let current = Task<Void, Error> {
            await previous?.value
            // Back-to-back dictation: restore the user's clipboard before this delivery snapshots
            // it, or the snapshot would capture the previous take's transcript. Inside the chain,
            // so the flush is serialized with the delivery it precedes — flushing at call time
            // would let one caller's flush land in the middle of another's round trip.
            flushPendingRestore()
            try await performDelivery(
                text: text, copyToClipboard: copyToClipboard, pasteAtCursor: pasteAtCursor,
                pressEnterAfterPaste: pressEnterAfterPaste, restoreClipboard: restoreClipboard,
                origin: origin, isRecording: isRecording)
        }
        lastDelivery = Task { _ = try? await current.value }
        try await current.value
    }

    private static func performDelivery(
        text: String, copyToClipboard: Bool, pasteAtCursor: Bool, pressEnterAfterPaste: Bool,
        restoreClipboard: Bool, origin: DeliveryOrigin?, isRecording: @MainActor () -> Bool
    ) async throws {
        guard copyToClipboard || pasteAtCursor else {
            Log.event(.delivery, .notice, "delivery.path path=noop")
            return
        }
        guard pasteAtCursor else {
            Log.event(.delivery, .info, "delivery.path path=copyOnly")
            writePlain(text)  // copy-to-clipboard-only path — nothing to paste, nothing to restore
            return
        }

        // Accessibility-trusted OR PostEvent-granted both permit posting the synthetic ⌘V.
        // AXIsProcessTrusted reflects a fresh grant; CGPreflightPostEventAccess can be stale
        // (cached for the process lifetime) — hence the OR, mirroring PermissionsMonitor. This
        // must be checked BEFORE any restore bookkeeping below: a denied synthetic ⌘V still
        // "succeeds" at the CGEvent level (nothing enforces it was actually delivered), so if we
        // can't legitimately post it, fall back to the plain clipboard write and surface the
        // permission error — restoring afterward would erase the one place the user can still
        // retrieve the transcript from.
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            Log.event(.delivery, .notice, "delivery.path path=permissionFallback")
            writePlain(text)
            throw DeliveryError.postEventAccessDenied
        }

        // After the permission guard, so a paste that can't be posted never switches the user's app
        // for nothing.
        if let origin { await activateOrigin(origin, isRecording: isRecording) }

        // No Secure Input check here. That flag stops other processes from reading keystrokes, not
        // from posting them (Apple TN2150): a posted ⌘V reaches the frontmost app whether a
        // background app holds the flag or the focused field does. It is also system-wide and an
        // app can leave it set, so a check would fail every paste in every app until that app let go.

        // Resolve the key that actually produces "v" under ⌘ on the active layout before anything is
        // written: on Dvorak the QWERTY code 9 is "k", so posting it would fire ⌘K in the target app
        // while we report a successful paste.
        let pasteKeyCode: CGKeyCode
        switch PasteKeyResolver.pasteKeyCode() {
        case .key(let code):
            pasteKeyCode = code
        case .noLayoutData:
            Log.event(.delivery, .notice, "delivery.path path=fallbackKey")
            pasteKeyCode = PasteKeyResolver.fallbackKeyCode
        case .unresolvable:
            Log.event(.delivery, .notice, "delivery.path path=noLayoutKey")
            writePlain(text)
            throw DeliveryError.pasteFailed
        }

        Log.event(.delivery, .info, "delivery.path path=paste")
        // Only worth snapshotting when a restore is actually going to be attempted: copyToClipboard
        // means the user explicitly wants the transcript left on the clipboard, and restoreClipboard
        // off means they don't want the previous contents back either.
        let willRestore = restoreClipboard && !copyToClipboard
        let marker = UUID()
        let snapshot = willRestore ? PasteboardSnapshot.capture() : nil
        // A failed write leaves the transcript on the clipboard (below) so a silent no-paste surfaces
        // as a typed error instead of ringing the completion chime over nothing.
        guard writeForPaste(text, marker: willRestore ? marker : nil) else {
            Log.event(.delivery, .error, "delivery.writeOutcome outcome=failed")
            writePlain(text)
            throw DeliveryError.pasteFailed
        }

        try await Task.sleep(for: .milliseconds(50))
        await waitForModifierRelease()
        guard postKeystroke(keyCode: pasteKeyCode, flags: .maskCommand) else {
            Log.event(.delivery, .error, "delivery.keystroke outcome=failed")
            throw DeliveryError.pasteFailed
        }

        if pressEnterAfterPaste {
            try await Task.sleep(for: .milliseconds(80))
            guard postKeystroke(keyCode: 36, flags: []) else {
                Log.event(.delivery, .error, "delivery.keystroke outcome=failed")
                throw DeliveryError.pasteFailed
            }
        }

        guard let snapshot else { return }
        // The target app needs time to actually read the pasteboard (and, if pressEnterAfterPaste
        // fired, to act on the submit) before the restore goes underneath it — but the take must not
        // wait for that: the chime, the history write, and quit all sit behind this step. Hand the
        // restore to a deferred task and return.
        pendingRestore = PendingRestore(marker: marker, snapshot: snapshot, task: nil)
        pendingRestore?.task = Task { @MainActor in
            try? await Task.sleep(for: clipboardRestoreDelay)
            guard !Task.isCancelled else { return }
            flushPendingRestore()
        }
    }

    // MARK: - Pasteboard

    static let markerType = NSPasteboard.PasteboardType("com.mikeben.vikyvoice.pasteMarker")
    // Presence-only signal (empty payload) telling clipboard managers — Paste, Maccy, and the
    // like — to skip recording this write in their history, per the convention at nspasteboard.org.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    @MainActor
    static var hasTransientWrite: Bool {
        let types = NSPasteboard.general.types ?? []
        return types.contains(markerType) || types.contains(transientType)
    }

    private static func writePlain(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func writeForPaste(_ text: String, marker: UUID?) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let marker {
            item.setData(Data(marker.uuidString.utf8), forType: markerType)
            item.setData(Data(), forType: transientType)
        }
        return pasteboard.writeObjects([item])
    }

    private static func currentMarker() -> UUID? {
        NSPasteboard.general.data(forType: markerType)
            .flatMap { String(data: $0, encoding: .utf8) }
            .flatMap { UUID(uuidString: $0) }
    }

    /// Modifier bits that would corrupt a synthetic ⌘V. Events posted to `.cghidEventTap` are
    /// combined with the live hardware modifier state, so a toggle-mode hotkey whose modifiers are
    /// still physically down (⌃⇧D, say) turns the paste into ⌃⇧⌘V — which is not paste in many
    /// apps, and nothing downstream verifies the keystroke landed.
    static let interferingModifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]

    static func shouldWaitForModifiers(flags: CGEventFlags) -> Bool {
        flags.intersection(interferingModifiers) != []
    }

    private static let modifierReleaseTimeout = Duration.milliseconds(200)
    private static let modifierPollInterval = Duration.milliseconds(10)

    /// Polls until the user has physically let go of the modifiers, giving up after
    /// `modifierReleaseTimeout` — a user holding a modifier down for their own reasons must not
    /// stall delivery indefinitely, so the bounded wait logs and pastes anyway.
    private static func waitForModifierRelease() async {
        let deadline = ContinuousClock.now + modifierReleaseTimeout
        while shouldWaitForModifiers(flags: CGEventSource.flagsState(.combinedSessionState)) {
            guard ContinuousClock.now < deadline else {
                Log.event(.delivery, .notice, "delivery.path path=modifiersHeld")
                return
            }
            try? await Task.sleep(for: modifierPollInterval)
        }
    }

    // MARK: - Origin app

    /// How long delivery waits for the origin app to actually become frontmost after `activate()`.
    /// An activation probe on this machine saw a same-Space switch land 22 ms after the call, but
    /// `activate()` also changes Space when the origin has no window on the visible one, and that
    /// transition is an animation of roughly half a second. The only bound anyone has for that
    /// class is mac-utils' `SpaceHop.arrivalTimeout` of 1.2 s, which that project itself records as
    /// reference-derived and never measured locally. The extra time is only ever spent when the
    /// switch fails; a shorter bound reports `timedOut` on a healthy cross-Space return and pastes
    /// into the wrong app.
    private static let originActivationTimeout = Duration.milliseconds(1_200)

    /// Breathing room between the origin becoming frontmost and the synthetic ⌘V: a changed
    /// frontmost app does not prove its key window has taken keyboard focus yet. Receipt: Daisy
    /// sleeps 80 ms before its own ⌘V against a measured symptom — Electron-based editors re-render
    /// their input field on focus-acquired, so a paste that arrives too early lands in the wrong
    /// window or nowhere — and VoiceInk's real activate-to-⌘V gap is 220 ms. This 100 ms plus the
    /// existing 50 ms pre-keystroke sleep sits between the two.
    private static let originSettleDelay = Duration.milliseconds(100)

    /// Brings the app the take started in back to the front, so a user who switched away while
    /// speaking still gets the transcript where they began. Every degradation — a live take, the
    /// app quit, `activate()` refused, the switch never landed — logs its outcome and falls through
    /// to pasting into whatever is frontmost, which is what a take with no origin does.
    private static func activateOrigin(
        _ origin: DeliveryOrigin, isRecording: @MainActor () -> Bool
    ) async {
        // A live take means the user is speaking right now, and a queued delivery must not yank
        // windows around under them.
        guard !isRecording() else {
            Log.event(
                .delivery, .notice,
                "delivery.origin outcome=skipped reason=recording app=\(origin.name) pid=\(origin.pid)")
            return
        }
        let app = NSRunningApplication(processIdentifier: origin.pid)
        let plan = DeliveryOrigin.plan(
            for: origin,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            isRunning: app.map { !$0.isTerminated } ?? false,
            isHidden: app?.isHidden ?? false)
        switch plan {
        case .gone:
            Log.event(.delivery, .notice, "delivery.origin outcome=gone app=\(origin.name) pid=\(origin.pid)")
        case .alreadyFront:
            Log.event(.delivery, .info, "delivery.origin outcome=alreadyFront app=\(origin.name) pid=\(origin.pid)")
        case .activate(let unhideFirst):
            // A hidden app (⌘H) has no window for `activate()` to bring forward, so the poll below
            // would confirm a switch into an app with nothing on screen and the ⌘V would vanish.
            if unhideFirst { _ = app?.unhide() }
            // Do not add `.activateAllWindows`: it raises every window of the app across every
            // Space, while plain `activate()` raises the key window — the one the user typed in.
            guard let app else {
                Log.event(.delivery, .notice, "delivery.origin outcome=refused app=\(origin.name) pid=\(origin.pid)")
                return
            }
            if !app.activate() {
                // The plain request was declined once in the field, in a freshly installed process;
                // the cooperative form (macOS 14+) names the requesting app explicitly and is what
                // mac-utils relies on. Both refused means the switch cannot happen.
                guard app.activate(from: .current, options: []) else {
                    Log.event(
                        .delivery, .notice,
                        "delivery.origin outcome=refused app=\(origin.name) pid=\(origin.pid) ourActive=\(NSApp.isActive) secureInput=\(IsSecureEventInputEnabled())"
                    )
                    return
                }
                Log.event(
                    .delivery, .notice, "delivery.origin outcome=cooperativeRetry app=\(origin.name) pid=\(origin.pid)")
            }
            let started = Date()
            let deadline = ContinuousClock.now + originActivationTimeout
            while NSWorkspace.shared.frontmostApplication?.processIdentifier != origin.pid {
                // An origin that quits mid-wait can never come frontmost: without this the wait
                // burns the whole bound and reports `timedOut` for what is really `gone`.
                guard !app.isTerminated else {
                    Log.event(.delivery, .notice, "delivery.origin outcome=gone app=\(origin.name) pid=\(origin.pid)")
                    return
                }
                guard ContinuousClock.now < deadline else {
                    Log.event(
                        .delivery, .notice,
                        "delivery.origin outcome=timedOut app=\(origin.name) pid=\(origin.pid) latencyMs=\(Log.elapsedMs(since: started))"
                    )
                    return
                }
                try? await Task.sleep(for: modifierPollInterval)
            }
            try? await Task.sleep(for: originSettleDelay)
            Log.event(
                .delivery, .info,
                "delivery.origin outcome=activated app=\(origin.name) pid=\(origin.pid) windows=\(onScreenWindowCount(pid: origin.pid)) latencyMs=\(Log.elapsedMs(since: started))"
            )
        }
    }

    /// How many windows the app owns on screen right now, for the `activated` log line: a minimized,
    /// windowless, or Stage-Manager-shelved origin comes frontmost like any other, and the paste
    /// then goes nowhere the user can see — indistinguishable from a healthy switch without this.
    /// Layer 0 and a non-zero alpha keep the count to real windows, excluding the menu bar,
    /// shadows, and the other server-owned surfaces that share the app's pid.
    private static func onScreenWindowCount(pid: pid_t) -> Int {
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.count { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
            else { return false }
            return (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0
        }
    }

    static var postKeystrokeHandler: @MainActor (CGKeyCode, CGEventFlags) -> Bool = defaultPostKeystroke

    private static func postKeystroke(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        postKeystrokeHandler(keyCode, flags)
    }

    private static func defaultPostKeystroke(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

/// A round-trip copy of every item on the general pasteboard, keyed by type, taken just before a
/// throwaway write so it can be put back afterward — covers images, file references, rich text,
/// anything with more than one representation, not just the plain-string case.
@MainActor
private struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    /// Snapshots are only needed for the short paste round trip. Transcripts are KB-scale; an
    /// image-heavy clipboard above this cap is safer left unrecovered than partially copied and
    /// restored on the delivery path. D18 records the cap's low-confidence tradeoff.
    private static let maximumMaterializedBytes = 8 * 1024 * 1024

    static func capture() -> PasteboardSnapshot? {
        var totalBytes = 0
        var items: [[NSPasteboard.PasteboardType: Data]] = []
        items.reserveCapacity(NSPasteboard.general.pasteboardItems?.count ?? 0)
        for item in NSPasteboard.general.pasteboardItems ?? [] {
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                totalBytes += data.count
                guard totalBytes <= maximumMaterializedBytes else { return nil }
                representations[type] = data
            }
            items.append(representations)
        }
        return PasteboardSnapshot(items: items)
    }

    func restore() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let restored = items.map { typeMap -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in typeMap { item.setData(data, forType: type) }
            return item
        }
        _ = pasteboard.writeObjects(restored)
    }
}

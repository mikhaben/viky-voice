import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Resolves the virtual key code that produces a given character under ⌘ on the *active* keyboard
/// layout. The hardcoded QWERTY code 9 ("v") is wrong on any layout that moves the letter: on
/// Dvorak code 9 produces "k", so a synthetic ⌘V becomes ⌘K in the target app while the delivery
/// path still reports success.
///
/// Pure and nonisolated apart from `pasteKeyCode()`, which reads the current input source.
enum PasteKeyResolver {
    /// What the ⌘-modifier state looks like to `UCKeyTranslate`: the Carbon modifier bits shifted
    /// into the low byte the API expects.
    static let commandModifierState = UInt32((cmdKey >> 8) & 0xFF)

    /// The QWERTY "v" code, posted when no layout data could be read at all (an IME with no `uchr`
    /// table, or a TIS failure) — the historical behavior, which is right for the common case.
    static let fallbackKeyCode: CGKeyCode = 9

    enum Resolution: Equatable {
        case key(CGKeyCode)
        /// No input source exposed a Unicode key layout — post the QWERTY code and log it.
        case noLayoutData
        /// Layout data was readable and no key produces the character — do not post anything.
        case unresolvable
    }

    /// The first key code in 0..<128 whose output under `modifierState` is exactly `character`.
    static func keyCode(
        producing character: Character, layoutData: Data, modifierState: UInt32,
        keyboardType: UInt32
    ) -> CGKeyCode? {
        layoutData.withUnsafeBytes { raw -> CGKeyCode? in
            guard let base = raw.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            for code in 0..<128 as Range<UInt16> {
                // A fresh dead-key state per call: a stateful layout must not carry a pending dead
                // key from one probe into the next.
                var deadKeyState: UInt32 = 0
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifierState, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, buffer.count,
                    &length, &buffer)
                guard status == noErr, length > 0 else { continue }
                let produced = String(utf16CodeUnits: buffer, count: length)
                if produced.count == 1, produced.first == character { return CGKeyCode(code) }
            }
            return nil
        }
    }

    /// The layouts to probe, most specific first: the current layout, then the current
    /// ASCII-capable one (what macOS itself falls back to for ⌘-shortcuts under a non-Latin
    /// layout). Sources with no `uchr` data are skipped; duplicates are collapsed.
    static func candidateLayoutData() -> [Data] {
        var seen: [Data] = []
        for source in [
            TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
        ] {
            guard let source, let data = layoutData(of: source) else { continue }
            if !seen.contains(data) { seen.append(data) }
        }
        return seen
    }

    private static func layoutData(of source: TISInputSource) -> Data? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }

    /// The key code the paste keystroke should use on the current layout.
    @MainActor
    static func pasteKeyCode() -> Resolution {
        let candidates = candidateLayoutData()
        guard !candidates.isEmpty else { return .noLayoutData }
        let keyboardType = UInt32(LMGetKbdType())
        for data in candidates {
            if let code = keyCode(
                producing: "v", layoutData: data, modifierState: commandModifierState,
                keyboardType: keyboardType)
            {
                return .key(code)
            }
        }
        return .unresolvable
    }
}

import Carbon.HIToolbox
import Foundation
import Testing

@testable import VikyVoice

/// The synthetic paste posts a virtual key code, and a virtual key code means different letters on
/// different layouts. These tests pin the resolution to real installed layout data: a resolver that
/// ignores the layout would answer 9 ("v" on QWERTY) for Dvorak too, where 9 is "k".
@MainActor
@Suite("Paste key resolution")
struct PasteKeyResolverTests {
    /// The `uchr` table of an installed layout, by input-source id. `includeAllInstalled: true` so a
    /// layout the user has not enabled in System Settings is still readable.
    private func layoutData(for inputSourceID: String) -> Data? {
        let filter = [kTISPropertyInputSourceID as String: inputSourceID] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
            let source = list.first,
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }

    private var keyboardType: UInt32 { UInt32(LMGetKbdType()) }

    @Test("keyCode(producing:) finds v on the US layout")
    func usLayoutResolvesV() throws {
        let data = try #require(layoutData(for: "com.apple.keylayout.US"))
        let code = PasteKeyResolver.keyCode(
            producing: "v", layoutData: data,
            modifierState: PasteKeyResolver.commandModifierState, keyboardType: keyboardType)
        print("PasteKeyResolverTests: US v -> \(String(describing: code))")
        #expect(code == 9)
    }

    @Test("keyCode(producing:) finds v where Dvorak puts it, not where QWERTY does")
    func dvorakLayoutResolvesV() throws {
        let data = try #require(layoutData(for: "com.apple.keylayout.Dvorak"))
        let code = PasteKeyResolver.keyCode(
            producing: "v", layoutData: data,
            modifierState: PasteKeyResolver.commandModifierState, keyboardType: keyboardType)
        print("PasteKeyResolverTests: Dvorak v -> \(String(describing: code))")
        #expect(code == CGKeyCode(kVK_ANSI_Period))
    }

    @Test("keyCode(producing:) returns nil for a character the layout cannot produce")
    func unproducibleCharacterIsNil() throws {
        let data = try #require(layoutData(for: "com.apple.keylayout.US"))
        let code = PasteKeyResolver.keyCode(
            producing: "€", layoutData: data,
            modifierState: PasteKeyResolver.commandModifierState, keyboardType: keyboardType)
        #expect(code == nil)
    }

    /// A non-Latin layout is why the candidate chain exists: whether Apple's Russian layout maps ⌘V
    /// to a Latin "v" is not a contract we control, so the outcome is recorded rather than asserted
    /// — what must hold is that the chain keeps going and the ASCII-capable layout answers.
    @Test("the candidate chain falls through a non-Latin layout to an ASCII-capable one")
    func russianFallsThroughToASCIICapable() throws {
        let russian = try #require(layoutData(for: "com.apple.keylayout.Russian"))
        let us = try #require(layoutData(for: "com.apple.keylayout.US"))
        let raw = PasteKeyResolver.keyCode(
            producing: "v", layoutData: russian,
            modifierState: PasteKeyResolver.commandModifierState, keyboardType: keyboardType)
        print("PasteKeyResolverTests: Russian (raw) v -> \(String(describing: raw))")

        #expect(PasteKeyResolver.candidateLayoutData().isEmpty == false)

        let resolved = [russian, us].lazy.compactMap {
            PasteKeyResolver.keyCode(
                producing: "v", layoutData: $0,
                modifierState: PasteKeyResolver.commandModifierState, keyboardType: keyboardType)
        }.first
        #expect(resolved == 9)
    }
}

@Suite("Synthetic paste modifier gate")
struct PasterModifierGateTests {
    /// Events posted to the HID tap inherit the live hardware modifier state — a toggle-mode
    /// hotkey still physically held turns the ⌘V into ⌃⇧⌘V at the target app.
    @MainActor
    @Test("control, option, and shift each hold the paste back")
    func interferingModifiersWait() {
        #expect(Paster.shouldWaitForModifiers(flags: .maskControl))
        #expect(Paster.shouldWaitForModifiers(flags: .maskAlternate))
        #expect(Paster.shouldWaitForModifiers(flags: .maskShift))
        #expect(Paster.shouldWaitForModifiers(flags: [.maskControl, .maskAlternate, .maskShift]))
        #expect(Paster.shouldWaitForModifiers(flags: [.maskCommand, .maskShift]))
    }

    /// Command is the paste's own modifier, and the lock/fn/numeric-pad bits ride along on plenty
    /// of ordinary states — waiting on those would stall every delivery.
    @MainActor
    @Test("no interfering modifier means paste immediately")
    func harmlessFlagsDontWait() {
        #expect(Paster.shouldWaitForModifiers(flags: []) == false)
        #expect(Paster.shouldWaitForModifiers(flags: .maskCommand) == false)
        #expect(Paster.shouldWaitForModifiers(flags: .maskAlphaShift) == false)
        #expect(Paster.shouldWaitForModifiers(flags: [.maskSecondaryFn, .maskNumericPad]) == false)
    }
}

import AppKit
import Testing

@testable import VikyVoice

@Suite("Delivery origin rules")
struct DeliveryOriginTests {
    @Test("a regular foreign app becomes an origin carrying its name")
    func regularForeignAppBecomesAnOrigin() {
        let origin = DeliveryOrigin.make(
            pid: 4242, activationPolicy: .regular, ownPID: 7, name: "iTerm2",
            bundleIdentifier: "com.googlecode.iterm2")

        #expect(origin == DeliveryOrigin(pid: 4242, name: "iTerm2"))
    }

    @Test("an accessory app is not an origin")
    func accessoryAppIsNotAnOrigin() {
        // A menu-bar utility with its popover up is frontmost but is not where the user was typing;
        // activating it at delivery would paste into a popover instead of their document.
        let origin = DeliveryOrigin.make(
            pid: 4242, activationPolicy: .accessory, ownPID: 7, name: "Some Utility",
            bundleIdentifier: "com.example.utility")

        #expect(origin == nil)
    }

    @Test("our own process is not an origin even as a regular app")
    func ownProcessIsNotAnOrigin() {
        let origin = DeliveryOrigin.make(
            pid: 7, activationPolicy: .regular, ownPID: 7, name: "VikyVoice",
            bundleIdentifier: "com.mikeben.vikyvoice")

        #expect(origin == nil)
    }

    @Test("a nameless app falls back to its bundle identifier, then to the pid")
    func nameFallsBackToBundleIdentifierThenPID() {
        let byBundle = DeliveryOrigin.make(
            pid: 4242, activationPolicy: .regular, ownPID: 7, name: nil,
            bundleIdentifier: "com.example.app")
        let byPID = DeliveryOrigin.make(
            pid: 4242, activationPolicy: .regular, ownPID: 7, name: nil, bundleIdentifier: nil)

        #expect(byBundle?.name == "com.example.app")
        #expect(byPID?.name == "pid 4242")
    }

    @Test("an origin that is no longer running is gone")
    func terminatedOriginIsGone() {
        // Without this, delivery would wait out the whole activation bound for an app that can
        // never come frontmost.
        let plan = DeliveryOrigin.plan(
            for: DeliveryOrigin(pid: 4242, name: "Origin"), frontmostPID: 99, isRunning: false,
            isHidden: false)

        #expect(plan == .gone)
    }

    @Test("an origin that is already frontmost needs no activation")
    func frontmostOriginIsAlreadyFront() {
        let plan = DeliveryOrigin.plan(
            for: DeliveryOrigin(pid: 4242, name: "Origin"), frontmostPID: 4242, isRunning: true,
            isHidden: false)

        #expect(plan == .alreadyFront)
    }

    @Test("a running origin behind another app is activated as it stands")
    func backgroundedOriginIsActivated() {
        let plan = DeliveryOrigin.plan(
            for: DeliveryOrigin(pid: 4242, name: "Origin"), frontmostPID: 99, isRunning: true,
            isHidden: false)

        #expect(plan == .activate(unhideFirst: false))
    }

    @Test("a hidden origin is unhidden before it is activated")
    func hiddenOriginIsUnhiddenFirst() {
        // `activate()` raises only the main and key windows, and an app hidden with ⌘H has neither
        // on screen: the poll would confirm the switch and the ⌘V would go into nothing visible.
        let plan = DeliveryOrigin.plan(
            for: DeliveryOrigin(pid: 4242, name: "Origin"), frontmostPID: 99, isRunning: true,
            isHidden: true)

        #expect(plan == .activate(unhideFirst: true))
    }

    @Test("an unknown frontmost app still activates the origin")
    func unknownFrontmostActivatesTheOrigin() {
        let plan = DeliveryOrigin.plan(
            for: DeliveryOrigin(pid: 4242, name: "Origin"), frontmostPID: nil, isRunning: true,
            isHidden: false)

        #expect(plan == .activate(unhideFirst: false))
    }
}

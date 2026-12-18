import AppKit

extension NSWindow {
    func orderFrontImperceptibly() {
        alphaValue = 0.01
        orderFrontRegardless()
    }
}

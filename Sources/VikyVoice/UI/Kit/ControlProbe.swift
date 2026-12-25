import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var settingRowLabel: String = ""
}

enum ControlProbePolicy {
    #if DEBUG
        @TaskLocal static var isEnabledOverride: Bool?
        static var isEnabled: Bool { isEnabledOverride ?? (Store.testProcessDataRoot != nil) }
    #else
        static var isEnabled: Bool { false }
    #endif
}

extension View {
    @ViewBuilder
    func controlProbe(
        identifier: String? = nil,
        label: String,
        role: NSAccessibility.Role,
        value: String? = nil
    ) -> some View {
        #if DEBUG
            if ControlProbePolicy.isEnabled {
                overlay {
                    ControlProbe(identifier: identifier, label: label, role: role, value: value)
                        .allowsHitTesting(false)
                }
            } else {
                self
            }
        #else
            self
        #endif
    }
}

struct ControlProbe: NSViewRepresentable {
    let identifier: String?
    let label: String
    let role: NSAccessibility.Role
    let value: String?

    init(
        identifier: String? = nil,
        label: String,
        role: NSAccessibility.Role,
        value: String? = nil
    ) {
        self.identifier = identifier
        self.label = label
        self.role = role
        self.value = value
    }

    func makeNSView(context: Context) -> ControlProbeView {
        let view = ControlProbeView()
        update(view)
        return view
    }

    func updateNSView(_ view: ControlProbeView, context: Context) {
        update(view)
    }

    private func update(_ view: ControlProbeView) {
        view.probeIdentifier = identifier
        view.probeLabel = label
        view.probeRole = role
        view.probeValue = value
    }
}

final class ControlProbeView: NSView {
    var probeIdentifier: String?
    var probeLabel: String = ""
    var probeRole: NSAccessibility.Role = .button
    var probeValue: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

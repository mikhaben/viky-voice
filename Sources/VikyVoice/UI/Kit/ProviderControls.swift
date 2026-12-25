import SwiftUI

private struct ProviderKeyProbeID: Equatable {
    let account: String?
    let revision: Int
}

private struct ProviderKeyProbeModifier: ViewModifier {
    @Environment(\.pageVisibility) private var pageVisibility
    let account: String?
    @Binding var missing: Bool
    let revision: Int
    let backend: (any KeychainBackend)?
    @State private var feedHolder = PageDataFeedHolder<KeyPresenceState>()

    private var probeID: ProviderKeyProbeID {
        ProviderKeyProbeID(account: account, revision: revision)
    }

    private func currentPresence() -> KeyAccountPresence? {
        guard let account, !account.isEmpty else { return nil }
        return KeyPresenceStore.store(for: backend).presence(for: account)
    }

    private func syncMissing(from state: KeyPresenceState) {
        let isMissing = state == .missing
        if missing != isMissing {
            missing = isMissing
        }
    }

    private func triggerRefresh() {
        guard let account, !account.isEmpty else {
            if missing { missing = false }
            return
        }
        KeyPresenceStore.store(for: backend).refresh(account: account)
    }

    func body(content: Content) -> some View {
        let store = KeyPresenceStore.store(for: backend)
        let resolvedAccount = account
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            read: {
                guard let resolvedAccount, !resolvedAccount.isEmpty else { return .present }
                return store.presence(for: resolvedAccount).state
            }
        )
        let state = feed.value
        content
            .onChange(of: state, initial: true) { _, updated in
                syncMissing(from: updated)
            }
            .onPageAppear {
                if let presence = currentPresence() {
                    syncMissing(from: presence.state)
                } else if missing {
                    missing = false
                }
                triggerRefresh()
            }
            .onChange(of: probeID) { _, _ in
                feedHolder.stop()
                guard pageVisibility?.isShown ?? true else { return }
                if let presence = currentPresence() {
                    syncMissing(from: presence.state)
                } else if missing {
                    missing = false
                }
                triggerRefresh()
            }
            .onDisappear {
                feedHolder.stop()
            }
    }
}

extension View {
    func providerKeyProbe(
        account: String?,
        missing: Binding<Bool>,
        revision: Int = 0,
        backend: (any KeychainBackend)? = nil
    ) -> some View {
        modifier(
            ProviderKeyProbeModifier(
                account: account,
                missing: missing,
                revision: revision,
                backend: backend
            )
        )
    }
}

struct CustomSentinelPicker {
    enum Storage {
        case shared
        case separate(Binding<String>)
    }

    let popup: Binding<String>
    let field: Binding<String>

    init(value: Binding<String>, isCustom: Bool, sentinel: String, storage: Storage) {
        popup = Binding(
            get: { isCustom ? sentinel : value.wrappedValue },
            set: { newValue in
                if newValue == sentinel {
                    switch storage {
                    case .shared:
                        if !isCustom { value.wrappedValue = "" }
                    case .separate:
                        value.wrappedValue = sentinel
                    }
                } else {
                    value.wrappedValue = newValue
                }
            }
        )
        switch storage {
        case .shared:
            field = value
        case .separate(let customText):
            field = Binding(
                get: { customText.wrappedValue },
                set: { newValue in
                    customText.wrappedValue = newValue
                    if value.wrappedValue != sentinel { value.wrappedValue = sentinel }
                }
            )
        }
    }
}

import SwiftUI

struct APIKeysSettingsView: MainWindowPage {
    static var pane: Pane { .apiKeys }

    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager
    var verifier: APIKeyVerifier.VerifyClosure = { await APIKeyVerifier.verify(account: $0, key: $1) }
    var keychainBackend: (any KeychainBackend)? = nil
    var draftStore: APIKeyDraftStore = .shared
    var toastCenter: ToastCenter = .shared
    var onReviewAccount: (@MainActor (String) -> Void)? = nil

    func handlePageShown() {}

    var pageContent: some View {
        let manager = injectedWindowManager ?? .shared
        SettingsPane {
            SettingsCard {
                ForEach(Array(APIKeyAccountInfo.all.enumerated()), id: \.element.account) { index, info in
                    if index > 0 { RowDivider() }
                    APIKeyRepairRow(
                        account: info.account,
                        showCapabilities: true,
                        verifier: verifier,
                        keychainBackend: keychainBackend,
                        draftStore: draftStore,
                        onFailedDisappear: { account, label in
                            let review =
                                onReviewAccount
                                ?? { target in
                                    manager.show(pane: .apiKeys, focus: .apiKey(target))
                                }
                            return toastCenter.show(
                                .error,
                                "\(label) API key wasn’t saved to Keychain.",
                                actionTitle: "Review"
                            ) {
                                review(account)
                            }?.id
                        },
                        onClearToast: { id in
                            toastCenter.dismiss(id: id)
                        }
                    )
                }
            }
        }
    }
}

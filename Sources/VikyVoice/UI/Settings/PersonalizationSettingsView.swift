import SwiftUI

struct PersonalizationSettingsView: MainWindowPage {
    static var pane: Pane { .personalization }

    @Environment(\.pageVisibility) var pageVisibility
    @AppStorage private var vocabulary: String
    @AppStorage private var aboutYou: String

    init(defaults: UserDefaults = SettingsPreferences.defaults) {
        _vocabulary = AppStorage(
            wrappedValue: SharedVocabulary.read(in: defaults),
            SettingsKeys.personalizationVocabulary,
            store: defaults
        )
        _aboutYou = AppStorage(
            wrappedValue: SettingsDefaults.sttContextPrompt,
            SettingsKeys.sttContextPrompt,
            store: defaults
        )
    }

    func handlePageShown() {}

    var pageContent: some View {
        SettingsPane {
            HintedTextArea(
                label: "Vocabulary",
                hint:
                    "Names, acronyms and jargon, separated by commas or new lines. Used by dictation and meetings where the selected model supports terms.",
                placeholder: "e.g. Kubernetes, Figma, gRPC, Postgres",
                text: $vocabulary
            )
            HintedTextArea(
                label: "About you",
                hint:
                    "Background for dictation and its transformations. Sent with dictation audio only when the provider accepts context; not sent to meetings.",
                placeholder: "e.g. I'm a software engineer working on iOS and web apps.",
                text: $aboutYou
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

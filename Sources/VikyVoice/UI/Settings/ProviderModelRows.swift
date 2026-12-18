import SwiftUI

extension STTProviderKind {
    static var pickerOrder: [Self] { [.local] + allCases.filter { $0 != .local } }
}

extension TransformProviderKind {
    static var pickerOrder: [Self] { [.local] + allCases.filter { $0 != .local } }
}

struct ProviderModelRows<Provider: Hashable>: View {
    let providers: [(String, Provider)]
    @Binding var provider: Provider
    let models: [STTModelOption]
    @Binding var model: String
    var subtitle: String? = nil
    var showsModel = true
    var customHint: String? = nil

    var body: some View {
        SettingsRow("Provider", subtitle: subtitle) {
            PopupControl(options: providers, selection: $provider)
        }
        if showsModel {
            if let customHint {
                customCapableModelRow(options: models, selection: $model, customHint: customHint)
            } else {
                modelPickerRow(options: models, selection: $model)
            }
        }
    }
}

struct TextModelSettingsRows: View {
    @Binding var provider: TransformProviderKind
    @Binding var model: String
    var localOnly = false

    var body: some View {
        ProviderModelRows(
            providers: (localOnly ? [.local] : TransformProviderKind.pickerOrder).map { ($0.label, $0) },
            provider: $provider,
            models: TranscriptionCatalog.transformModels(for: provider), model: $model,
            customHint: provider == .local ? nil : "Any model id supported by the selected provider")
        if provider == .local {
            GlassDivider()
            LocalTextModelRow(modelID: model)
        }
    }
}

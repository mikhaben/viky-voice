import Foundation
import MCP

// The `transformations` group: list/create/set-active/update/delete of the LLM transformation
// presets. The preset-lookup helpers (id-preferred, name-fallback, ambiguity-aware) stay private
// here — they resolve references the same way for the approval summaries and the run bodies.

extension MCPToolCatalog {
    static func listTransformationsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "list_transformations",
            group: .transformations,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in "List the saved transformation presets, marking which one is active." },
            run: { [weak appState] _ in
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return json([TransformationInfo]()) }
                let activeID = store.activeTransformationID
                let infos = store.transformations.map { preset in
                    TransformationInfo(
                        id: preset.id.uuidString, name: preset.name,
                        provider: preset.unsupportedProviderID ?? preset.provider.rawValue,
                        model: preset.model, systemPrompt: preset.systemPrompt, isActive: preset.id == activeID)
                }
                return json(infos)
            }
        )
    }

    static func createTransformationTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let name = stringArg(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let summary = name.isEmpty ? "create a transformation" : "create the transformation \"\(name)\""
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                guard let name = stringArg(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !name.isEmpty
                else {
                    return failure("'name' must be a non-empty string.")
                }
                guard
                    let prompt = stringArg(args, "system_prompt")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !prompt.isEmpty
                else {
                    return failure("'system_prompt' must be a non-empty string.")
                }
                let provider: TransformProviderKind
                if let providerRaw = stringArg(args, "provider") {
                    guard let parsed = parseTransformProvider(providerRaw) else {
                        let valid = TransformProviderKind.allCases.map(\.rawValue).joined(separator: ", ")
                        return failure("Unknown provider '\(providerRaw)'. Valid providers: \(valid).")
                    }
                    provider = parsed
                } else {
                    provider = .groq
                }
                let model: String
                if let modelArg = stringArg(args, "model")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !modelArg.isEmpty
                {
                    if let failure = localModelFailure(provider: provider, model: modelArg) { return failure }
                    // The editor's own "Custom…" escape hatch accepts any id, so the catalog is advisory here.
                    model = modelArg
                } else {
                    model = TranscriptionCatalog.defaultTransformModel(for: provider)
                }

                guard let store = appState?.store else { return failure("App state is unavailable.") }
                let preset = TransformationPreset(
                    id: UUID(), name: name, provider: provider, model: model, systemPrompt: prompt)
                store.addTransformation(preset)
                return json(["id": preset.id.uuidString])
            }
        }
        return MCPTool(
            name: "create_transformation",
            group: .transformations,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Display name for the preset."],
                    "system_prompt": ["type": "string", "description": "The system prompt applied to transcripts."],
                    "provider": ["type": "string", "description": "Transformation provider; defaults to groq."],
                    "model": ["type": "string", "description": "Model id; defaults to the provider's default."],
                ],
                "required": ["name", "system_prompt"],
            ],
            describe: { _ in "Create a new transformation preset and return its id." },
            prepare: prepare
        )
    }

    static func setActiveTransformationTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "set_active_transformation",
            group: .transformations,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id_or_name": [
                        "type": "string",
                        "description": "A preset id (preferred) or name. Omit or send null to clear the active preset.",
                    ]
                ],
            ],
            describe: { _ in
                "Set the active transformation preset by id (preferred) or name; omit the argument to clear it."
            },
            prepare: { [weak appState] args in
                await appState?.store.whenLoaded()
                let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if raw.isEmpty {
                    return MCPPreparedAction.staged(
                        summary: "clear the active transformation",
                        gather: { [weak appState] in await appState?.store.whenLoaded() }
                    ) { [weak appState] _ in
                        guard let store = appState?.store else { return failure("App state is unavailable.") }
                        store.activeTransformationID = nil
                        return json(["status": "cleared"])
                    }
                }
                var frozenPreset: TransformationPreset?
                var lookupFailure: String?
                if let store = appState?.store {
                    switch locateTransformation(raw, in: store) {
                    case .found(let preset): frozenPreset = preset
                    case .failure(let message): lookupFailure = message
                    case .notFound: break
                    }
                }
                let displayName = frozenPreset?.name ?? raw
                return MCPPreparedAction.staged(
                    summary: "set the active transformation to \"\(displayName)\"",
                    gather: { [weak appState] in await appState?.store.whenLoaded() }
                ) { [weak appState] _ in
                    guard let store = appState?.store else { return failure("App state is unavailable.") }
                    if let lookupFailure { return failure(lookupFailure) }
                    guard let frozenPreset else {
                        if UUID(uuidString: raw) != nil {
                            return failure("No transformation with id \(raw).")
                        }
                        return failure("No transformation named '\(raw)'.")
                    }
                    guard let current = store.transformations.first(where: { $0.id == frozenPreset.id }),
                        transformationMatches(current, frozenPreset)
                    else {
                        return failure(
                            "The transformation \"\(frozenPreset.name)\" changed while approval was pending. Retry the request."
                        )
                    }
                    store.activeTransformationID = current.id
                    return json(["id": current.id.uuidString, "name": current.name])
                }
            }
        )
    }

    static func updateTransformationTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await appState?.store.whenLoaded()
            var frozenPreset: TransformationPreset?
            var lookupFailure: String?
            if !raw.isEmpty, let store = appState?.store {
                switch locateTransformation(raw, in: store) {
                case .found(let preset): frozenPreset = preset
                case .failure(let message): lookupFailure = message
                case .notFound: break
                }
            }
            let displayName = frozenPreset?.name ?? raw
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(
                summary: "edit the transformation \"\(displayName)\"", gather: gather
            ) { [weak appState] _ in
                guard !raw.isEmpty else {
                    return failure("'id_or_name' must be a non-empty preset id or name.")
                }
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-validate after the registry's approval await: the preset may have been renamed or
                // removed while the user was deciding (reentrancy — the store isn't frozen).
                if let lookupFailure { return failure(lookupFailure) }
                guard let frozenPreset else {
                    return failure("No transformation matches '\(raw)'.")
                }
                guard var preset = store.transformations.first(where: { $0.id == frozenPreset.id }),
                    transformationMatches(preset, frozenPreset)
                else {
                    return failure(
                        "The transformation \"\(frozenPreset.name)\" changed while approval was pending. Retry the request."
                    )
                }

                if let nameArg = stringArg(args, "name") {
                    let trimmed = nameArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return failure("'name' must be non-empty when provided.") }
                    preset.name = trimmed
                }
                if let promptArg = stringArg(args, "system_prompt") {
                    let trimmed = promptArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        return failure("'system_prompt' must be non-empty when provided.")
                    }
                    preset.systemPrompt = trimmed
                }
                let trimmedModelArg = stringArg(args, "model")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasModelArg = !(trimmedModelArg ?? "").isEmpty
                if let providerRaw = stringArg(args, "provider") {
                    guard let parsed = parseTransformProvider(providerRaw) else {
                        let valid = TransformProviderKind.allCases.map(\.rawValue).joined(separator: ", ")
                        return failure("Unknown provider '\(providerRaw)'. Valid providers: \(valid).")
                    }
                    preset.provider = parsed
                    // Switching provider with no model of its own: keep the current model only if it's
                    // valid for the new provider, else reset to that provider's default — matching
                    // create_transformation and the UI editor, which never leave a preset pointing at
                    // another provider's model.
                    if !hasModelArg,
                        !TranscriptionCatalog.transformPickerModels(for: parsed, selected: preset.model)
                            .map(\.id).contains(preset.model)
                    {
                        preset.model = TranscriptionCatalog.defaultTransformModel(for: parsed)
                    }
                }
                if let modelArg = trimmedModelArg, !modelArg.isEmpty {
                    if let failure = localModelFailure(provider: preset.provider, model: modelArg) {
                        return failure
                    }
                    // The editor's own "Custom…" escape hatch accepts any id, so the catalog is advisory here.
                    preset.model = modelArg
                }

                store.updateTransformation(preset)
                return json(
                    TransformationInfo(
                        id: preset.id.uuidString, name: preset.name,
                        provider: preset.unsupportedProviderID ?? preset.provider.rawValue,
                        model: preset.model, systemPrompt: preset.systemPrompt,
                        isActive: preset.id == store.activeTransformationID))
            }
        }
        return MCPTool(
            name: "update_transformation",
            group: .transformations,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id_or_name": ["type": "string", "description": "The preset's id (preferred) or name."],
                    "name": ["type": "string", "description": "New display name; omit to leave unchanged."],
                    "system_prompt": ["type": "string", "description": "New system prompt; omit to leave unchanged."],
                    "provider": [
                        "type": "string", "description": "New transformation provider; omit to leave unchanged.",
                    ],
                    "model": ["type": "string", "description": "New model id; omit to leave unchanged."],
                ],
                "required": ["id_or_name"],
            ],
            describe: { _ in
                "Edit an existing transformation preset's fields, located by id (preferred) or name. Only the fields you pass change. Returns the updated preset."
            },
            prepare: prepare
        )
    }

    static func deleteTransformationTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await appState?.store.whenLoaded()
            var frozenPreset: TransformationPreset?
            var lookupFailure: String?
            if !raw.isEmpty, let store = appState?.store {
                switch locateTransformation(raw, in: store) {
                case .found(let preset): frozenPreset = preset
                case .failure(let message): lookupFailure = message
                case .notFound: break
                }
            }
            let displayName = frozenPreset?.name ?? raw
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(
                summary: "delete the transformation \"\(displayName)\"", gather: gather
            ) { [weak appState] _ in
                guard !raw.isEmpty else {
                    return failure("'id_or_name' must be a non-empty preset id or name.")
                }
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-read after the registry's approval await (reentrancy).
                if let lookupFailure { return failure(lookupFailure) }
                guard let frozenPreset else {
                    return failure("No transformation matches '\(raw)'.")
                }
                guard let current = store.transformations.first(where: { $0.id == frozenPreset.id }),
                    transformationMatches(current, frozenPreset)
                else {
                    return failure(
                        "The transformation \"\(frozenPreset.name)\" changed while approval was pending. Retry the request."
                    )
                }
                // `deleteTransformation` also clears `activeTransformationID` when the deleted preset was active.
                store.deleteTransformation(current)
                return json(["status": "deleted", "id": current.id.uuidString])
            }
        }
        return MCPTool(
            name: "delete_transformation",
            group: .transformations,
            tier: .destructive,
            annotations: annotations(for: .destructive),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id_or_name": ["type": "string", "description": "The preset's id (preferred) or name."]
                ],
                "required": ["id_or_name"],
            ],
            describe: { _ in
                "Permanently delete a transformation preset, located by id (preferred) or name. Requires the user to approve the deletion in the app."
            },
            prepare: prepare
        )
    }

    static func transformTextTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "transform_text",
            group: .transformations,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": [
                        "type": "string",
                        "description": "The text to transform.",
                    ],
                    "id_or_name": [
                        "type": "string",
                        "description":
                            "Optional preset id (preferred) or name. Omit to use the currently active transformation preset.",
                    ],
                ],
                "required": ["text"],
            ],
            describe: { _ in
                "Run a chosen transformation preset (or the currently active one) on the given text and return the transformed result. Nothing is saved or pasted."
            },
            prepare: { [weak appState] args in
                await appState?.store.whenLoaded()
                let hasReferenceArg = args["id_or_name"] != nil
                let presetReference: String?
                let referenceError: String?
                if let rawValue = args["id_or_name"] {
                    if let raw = rawValue.stringValue {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            presetReference = nil
                            referenceError =
                                "'id_or_name' must be non-empty when provided; omit it to use the active preset."
                        } else {
                            presetReference = trimmed
                            referenceError = nil
                        }
                    } else {
                        presetReference = nil
                        referenceError = "'id_or_name' must be a string preset id or name when provided."
                    }
                } else {
                    presetReference = nil
                    referenceError = nil
                }

                var frozenPreset: TransformationPreset?
                var lookupFailure: String?
                let wasActiveLookup = !hasReferenceArg
                if referenceError == nil, let store = appState?.store {
                    if let presetReference {
                        switch locateTransformation(presetReference, in: store) {
                        case .found(let found): frozenPreset = found
                        case .failure(let message): lookupFailure = message
                        case .notFound: break
                        }
                    } else {
                        frozenPreset = store.activeTransformation
                    }
                }

                let summary: String
                if let frozenPreset {
                    summary = "transform text with \"\(frozenPreset.name)\""
                } else if let presetReference {
                    summary = "transform text with \"\(presetReference)\""
                } else {
                    summary = "transform text with the active transformation"
                }

                return MCPPreparedAction.staged(
                    summary: summary,
                    gather: { [weak appState] in await appState?.store.whenLoaded() }
                ) { [weak appState] _ in
                    guard let text = stringArg(args, "text"),
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else {
                        return failure("'text' must be a non-empty string.")
                    }
                    if let referenceError { return failure(referenceError) }

                    guard let appState else { return failure("App state is unavailable.") }
                    if let lookupFailure { return failure(lookupFailure) }

                    guard let frozenPreset else {
                        if let presetReference {
                            return failure("No transformation matches '\(presetReference)'.")
                        }
                        return failure(
                            "No active transformation preset is set. Pass 'id_or_name' or activate a preset first.")
                    }
                    if wasActiveLookup, appState.store.activeTransformationID != frozenPreset.id {
                        return failure(
                            "The active transformation changed while approval was pending. Retry the request.")
                    }
                    guard let preset = appState.store.transformations.first(where: { $0.id == frozenPreset.id }),
                        transformationMatches(preset, frozenPreset)
                    else {
                        return failure(
                            "The transformation \"\(frozenPreset.name)\" changed while approval was pending. Retry the request."
                        )
                    }

                    if let unsupported = preset.unsupportedProviderID {
                        return failure(LLMError.unsupportedProvider(unsupported).localizedDescription)
                    }

                    do {
                        let output = try await appState.runTransformation(
                            preset.provider, preset.model, preset.systemPrompt, text)
                        return json(
                            TransformTextResult(
                                presetId: preset.id.uuidString,
                                presetName: preset.name,
                                provider: preset.provider.rawValue,
                                model: preset.model,
                                text: output))
                    } catch {
                        let mapped = TransformationTestFailure.map(
                            error, provider: preset.provider, model: preset.model)
                        return failure(mapped.message)
                    }
                }
            }
        )
    }

    // MARK: - Preset lookup

    private static func localModelFailure(provider: TransformProviderKind, model: String) -> CallTool.Result? {
        guard provider == .local, LocalTextModelCatalog.model(id: model) == nil else { return nil }
        let valid = LocalTextModelCatalog.models.map(\.id).joined(separator: ", ")
        return failure("'\(model)' is not an on-device text model. Valid models for local: \(valid).")
    }

    private static func parseTransformProvider(_ raw: String) -> TransformProviderKind? {
        let lower = raw.lowercased()
        return TransformProviderKind.allCases.first { $0.rawValue.lowercased() == lower }
    }

    /// Resolving a preset reference (id preferred, else name) to a single preset. `.notFound` and
    /// `.failure` are distinct so a caller can turn an ambiguous name into a precise error while
    /// treating a plain miss generically.
    private enum TransformationLookup {
        case found(TransformationPreset)
        case failure(String)
        case notFound
    }

    @MainActor
    private static func locateTransformation(_ raw: String, in store: Store) -> TransformationLookup {
        if let uuid = UUID(uuidString: raw) {
            guard let preset = store.transformations.first(where: { $0.id == uuid }) else { return .notFound }
            return .found(preset)
        }
        let matches = store.transformations.filter { $0.name == raw }
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0])
        default:
            let ids = matches.map(\.id.uuidString).joined(separator: ", ")
            return .failure("Multiple transformations are named '\(raw)'. Use one of these ids: \(ids).")
        }
    }

    private static func transformationMatches(_ lhs: TransformationPreset, _ rhs: TransformationPreset) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.provider == rhs.provider
            && lhs.model == rhs.model
            && lhs.systemPrompt == rhs.systemPrompt
            && lhs.unsupportedProviderID == rhs.unsupportedProviderID
    }
}

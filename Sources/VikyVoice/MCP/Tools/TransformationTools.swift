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
        MCPTool(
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
            approvalSummary: { args in
                let name = stringArg(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return name.isEmpty ? "create a transformation" : "create the transformation \"\(name)\""
            },
            run: { [weak appState] args in
                guard let name = stringArg(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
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

                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                let preset = TransformationPreset(
                    id: UUID(), name: name, provider: provider, model: model, systemPrompt: prompt)
                store.addTransformation(preset)
                return json(["id": preset.id.uuidString])
            }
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
            approvalSummary: { [weak appState] args in
                guard let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !raw.isEmpty
                else {
                    return "clear the active transformation"
                }
                return
                    "set the active transformation to \"\(await transformationDisplayName(appState: appState, idOrName: raw))\""
            },
            run: { [weak appState] args in
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return failure("App state is unavailable.") }

                guard let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !raw.isEmpty
                else {
                    store.activeTransformationID = nil
                    return json(["status": "cleared"])
                }

                if let uuid = UUID(uuidString: raw) {
                    guard store.transformations.contains(where: { $0.id == uuid }) else {
                        return failure("No transformation with id \(raw).")
                    }
                    store.activeTransformationID = uuid
                    return json(["id": uuid.uuidString, "name": store.activeTransformation?.name ?? ""])
                }

                let matches = store.transformations.filter { $0.name == raw }
                if matches.isEmpty {
                    return failure("No transformation named '\(raw)'.")
                }
                if matches.count > 1 {
                    let ids = matches.map(\.id.uuidString).joined(separator: ", ")
                    return failure("Multiple transformations are named '\(raw)'. Use one of these ids: \(ids).")
                }
                store.activeTransformationID = matches[0].id
                return json(["id": matches[0].id.uuidString, "name": matches[0].name])
            }
        )
    }

    static func updateTransformationTool(appState: AppState?) -> MCPTool {
        MCPTool(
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
            approvalSummary: { [weak appState] args in
                let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return
                    "edit the transformation \"\(await transformationDisplayName(appState: appState, idOrName: raw))\""
            },
            run: { [weak appState] args in
                guard let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !raw.isEmpty
                else {
                    return failure("'id_or_name' must be a non-empty preset id or name.")
                }
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-validate after the registry's approval await: the preset may have been renamed or
                // removed while the user was deciding (reentrancy — the store isn't frozen).
                let located = locateTransformation(raw, in: store)
                guard case .found(var preset) = located else {
                    if case .failure(let message) = located { return failure(message) }
                    return failure("No transformation matches '\(raw)'.")
                }

                if let nameArg = stringArg(args, "name") {
                    let trimmed = nameArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return failure("'name' must be non-empty when provided.") }
                    preset.name = trimmed
                }
                if let promptArg = stringArg(args, "system_prompt") {
                    let trimmed = promptArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return failure("'system_prompt' must be non-empty when provided.") }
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
                    if !hasModelArg, !TranscriptionCatalog.transformModels(for: parsed).map(\.id).contains(preset.model)
                    {
                        preset.model = TranscriptionCatalog.defaultTransformModel(for: parsed)
                    }
                }
                if let modelArg = trimmedModelArg, !modelArg.isEmpty {
                    if let failure = localModelFailure(provider: preset.provider, model: modelArg) { return failure }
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
        )
    }

    static func deleteTransformationTool(appState: AppState?) -> MCPTool {
        MCPTool(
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
            approvalSummary: { [weak appState] args in
                let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return
                    "delete the transformation \"\(await transformationDisplayName(appState: appState, idOrName: raw))\""
            },
            run: { [weak appState] args in
                guard let raw = stringArg(args, "id_or_name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !raw.isEmpty
                else {
                    return failure("'id_or_name' must be a non-empty preset id or name.")
                }
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-read after the registry's approval await (reentrancy).
                let located = locateTransformation(raw, in: store)
                guard case .found(let preset) = located else {
                    if case .failure(let message) = located { return failure(message) }
                    return failure("No transformation matches '\(raw)'.")
                }
                // `deleteTransformation` also clears `activeTransformationID` when the deleted preset was active.
                store.deleteTransformation(preset)
                return json(["status": "deleted", "id": preset.id.uuidString])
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

    /// A preset's display name for an approval summary, resolved from an id or name — falls back to
    /// the raw reference when it can't be resolved (the summary is human hint text, never load-bearing).
    @MainActor
    private static func transformationDisplayName(appState: AppState?, idOrName raw: String) async -> String {
        await appState?.store.whenLoaded()
        guard !raw.isEmpty, let store = appState?.store else { return raw }
        if case .found(let preset) = locateTransformation(raw, in: store) { return preset.name }
        return raw
    }
}

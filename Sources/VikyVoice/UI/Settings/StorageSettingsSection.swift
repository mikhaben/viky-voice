import SwiftUI

/// Settings → General → Storage: what the app has written outside its bundle, how big it is, a way
/// to go look at it, and a way to remove it.
///
/// Dragging the app to the Trash takes the bundle and nothing else — models can run to several
/// gigabytes and would otherwise sit there with no hint of where. This is the honest accounting of
/// that, and the only in-app way to undo it.
struct StorageSettingsSection: View {
    let store: Store
    @State private var sizes: [String: Int64] = [:]
    @State private var isMeasuring = true
    @State private var isConfirmingRemoval = false
    @State private var removalFailures: [String] = []
    @State private var didRemove = false

    private let locations = AppDataLocations.all()

    /// Set apart from the Storage card, in red, and spelling out exactly what goes and what comes
    /// back. An irreversible-looking action sitting as one more row among "Reveal" buttons invites
    /// exactly the misclick it can't undo.
    @ViewBuilder
    private var dangerZone: some View {
        VStack(alignment: .leading, spacing: 10) {
            EyebrowCaption(text: "Danger Zone")
                .foregroundStyle(Color.csRed)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.csRed)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(didRemove ? "Data removed" : "Remove all data")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.csTitle)
                        if didRemove {
                            Text(
                                "Your files are in the Trash — empty it to reclaim the space, or put them back if this was a mistake. Settings and API keys are gone. Quit the app and drag it to the Trash to finish uninstalling."
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(Color.csLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            recoverableList
                        }
                    }
                    Spacer(minLength: 8)
                }
                if !didRemove {
                    HStack {
                        Spacer()
                        GlassButton("Remove All Data…") { isConfirmingRemoval = true }
                            .foregroundStyle(Color.csRed)
                    }
                }
            }
            .padding(14)
            .background(Color.csRed.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.csRed.opacity(0.35), lineWidth: 1)
            }
        }
    }

    /// The split that actually matters: two of these can be undone from the Trash and two cannot.
    @ViewBuilder
    private var recoverableList: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Moved to the Trash — recoverable until you empty it:")
                .font(.system(size: 11)).foregroundStyle(Color.csLabel)
            Text("• Downloaded models\n• Dictation history, transformations, snippets and cloned voices")
                .font(.system(size: 11)).foregroundStyle(Color.csFaint)
            Text("Deleted outright — not recoverable:")
                .font(.system(size: 11)).foregroundStyle(Color.csLabel)
                .padding(.top, 3)
            Text("• Every setting, back to first-run defaults\n• API keys and the MCP token in your Keychain")
                .font(.system(size: 11)).foregroundStyle(Color.csFaint)
            Text("The app itself is left in place.")
                .font(.system(size: 11)).foregroundStyle(Color.csFaint)
                .padding(.top, 3)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        SettingsGroup("Storage") {
            ForEach(Array(locations.enumerated()), id: \.element.id) { index, location in
                if index > 0 { GlassDivider() }
                LocationRow(
                    location: location, size: sizes[location.id], isMeasuring: isMeasuring,
                    onReveal: { AppDataLocations.reveal(location.url) })
            }
        }
        // Walking a model directory is thousands of `stat` calls, so it runs off the main actor and
        // the rows show a placeholder until it lands. Attached to the card rather than to a `Group`
        // wrapping both: SwiftUI applies a modifier on a `Group` to each child, which would run
        // this twice.
        .task {
            let measured = await Task.detached {
                var result: [String: Int64] = [:]
                for location in AppDataLocations.all() {
                    result[location.id] = AppDataLocations.size(of: location) ?? 0
                }
                return result
            }.value
            sizes = measured
            isMeasuring = false
        }
        .alert("Remove all Viky Voice data?", isPresented: $isConfirmingRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                removalFailures = AppDataLocations.removeAllData()
                store.removeAllInMemory()
                didRemove = true
                sizes = [:]
            }
        } message: {
            Text(
                "Your models, dictation history and cloned voices go to the Trash, so you can put them back if this was a mistake — but the space isn't reclaimed until you empty it.\n\nSettings and the API keys in your Keychain are deleted outright; those can't be recovered.\n\nThe app itself stays — quit it and drag it to the Trash afterwards."
            )
        }
        .alert(
            "Some files could not be removed",
            isPresented: Binding(
                get: { !removalFailures.isEmpty },
                set: { if !$0 { removalFailures = [] } }
            )
        ) {
            Button("OK") { removalFailures = [] }
        } message: {
            Text(
                "\(removalFailures.joined(separator: ", ")) could not be deleted — something may still be using them. Use Reveal to remove them by hand."
            )
        }
        dangerZone
    }
}

private struct LocationRow: View {
    let location: AppDataLocations.Location
    let size: Int64?
    let isMeasuring: Bool
    let onReveal: () -> Void

    private var sizeText: String {
        guard let size else { return isMeasuring ? "…" : "—" }
        return size == 0 ? "Empty" : size.formatted(.byteCount(style: .file))
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(location.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                Text(location.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(sizeText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color.csLabel)
                // The path is the tooltip rather than a fourth line — useful when you need it,
                // noise the rest of the time.
                .help(location.url.path)
            GlassButton("Reveal", action: onReveal)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }
}

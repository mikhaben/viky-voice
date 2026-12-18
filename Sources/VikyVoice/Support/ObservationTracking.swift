import Observation

/// Holds `Owner` weakly across the `onChange` closure's `@Sendable` boundary; `@unchecked` is
/// sound because every access happens after hopping back onto `@MainActor` below.
private final class WeakOwnerBox<Owner: AnyObject>: @unchecked Sendable {
    weak var value: Owner?
    init(_ value: Owner) { self.value = value }
}

/// `withObservationTracking` is one-shot — fires once, then goes inert. This re-arms it after
/// every fire so `track`'s reads keep driving future `onChange` calls, holding `owner` weakly
/// across the re-arm hop so the chain terminates once `owner` deallocates.
@MainActor
func observeRecurring<Owner: AnyObject>(
    owner: Owner, track: @escaping @MainActor (Owner) -> Void, onChange: @escaping @MainActor (Owner) -> Void
) {
    let box = WeakOwnerBox(owner)
    withObservationTracking {
        track(owner)
    } onChange: {
        Task { @MainActor in
            guard let owner = box.value else { return }
            onChange(owner)
            observeRecurring(owner: owner, track: track, onChange: onChange)
        }
    }
}

@MainActor
final class ModelStores {
    let lifecycle: ModelLifecycle
    private let cloneVoice: PocketTTSCloner.SharedClone
    private(set) lazy var speech = LocalModelStore(lifecycle: lifecycle)
    private(set) lazy var voices = LocalTTSStore(lifecycle: lifecycle)
    private(set) lazy var text = LocalTextModelStore(lifecycle: lifecycle)
    private(set) lazy var speakers = MeetingSpeakerModelStore(lifecycle: lifecycle)
    private(set) lazy var clonedVoices = ClonedVoiceStore(
        cloner: PocketTTSCloner(lifecycle: lifecycle, sharedClone: cloneVoice))

    private static var appStores: ModelStores?

    static var app: ModelStores {
        if let appStores { return appStores }
        let stores = ModelStores(lifecycle: .production)
        appStores = stores
        return stores
    }

    init(
        lifecycle: ModelLifecycle,
        cloneVoice: @escaping PocketTTSCloner.SharedClone = PocketTTSCloner.cloneWithSharedModel
    ) {
        self.lifecycle = lifecycle
        self.cloneVoice = cloneVoice
    }

    func becomeAppStores() {
        precondition(
            Self.appStores == nil || Self.appStores === self,
            "the app already uses other model stores; choose the assembly before anything reads a shared store")
        Self.appStores = self
    }
}

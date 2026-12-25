import Foundation
import Synchronization
import llama

enum LocalTextError: LocalizedError, Equatable {
    case unknownModel(String)
    case notInstalled(String)
    case beingRemoved(String)
    case loadFailed(String)
    case vocabularyMismatch(model: String, detail: String)
    case promptTooLong(promptTokens: Int, outputTokens: Int, contextLimit: Int)
    case outputLimit(tokens: Int)
    case unexpectedControlToken(String)
    case invalidText
    case nativeFailure(stage: String, code: Int32)
    case deadlineExceeded(seconds: Int)
    case quitting

    var errorDescription: String? {
        switch self {
        case .unknownModel(let id): "“\(id)” is not an on-device text model."
        case .notInstalled(let name): "\(name) is not downloaded. Download it in Transformations."
        case .beingRemoved(let name): "\(name) is being removed."
        case .loadFailed(let name): "\(name) could not be loaded."
        case .vocabularyMismatch(let name, let detail): "\(name) does not match its prompt format: \(detail)."
        case .promptTooLong(let prompt, let output, let limit):
            "The prompt needs \(prompt) tokens plus \(output) for the reply, over the model's \(limit)-token context."
        case .outputLimit(let tokens):
            "The model stopped at its \(tokens)-token output limit — shorten the transformation or transcript and try again."
        case .unexpectedControlToken(let token): "The model emitted the control token \(token) instead of text."
        case .invalidText: "The model's reply was not valid text."
        case .nativeFailure(let stage, let code): "The local model failed during \(stage) (code \(code))."
        case .deadlineExceeded(let seconds): "The local model did not finish within \(seconds) s."
        case .quitting: "Viky Voice is quitting, so the on-device text model is closed."
        }
    }
}

struct LocalTextGeneration: Sendable, Equatable {
    let text: String
    let promptTokens: Int
    let outputTokens: Int
    let contextTokens: Int
}

final class LocalTextInterrupt: Sendable {
    let deadlineNanoseconds: UInt64
    let timeoutSeconds: Int
    private let cancelled = Atomic<Bool>(false)

    init(timeout: Duration) {
        timeoutSeconds = Int(timeout.components.seconds)
        let (seconds, attoseconds) = timeout.components
        let nanoseconds = UInt64(max(0, seconds)) * 1_000_000_000 + UInt64(max(0, attoseconds) / 1_000_000_000)
        deadlineNanoseconds = Self.now() + nanoseconds
    }

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) }

    func cancel() { cancelled.store(true, ordering: .relaxed) }
    var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    var isExpired: Bool { Self.now() >= deadlineNanoseconds }
    var shouldStop: Bool { isCancelled || isExpired }

    func checkpoint() throws {
        if isCancelled { throw CancellationError() }
        if isExpired { throw LocalTextError.deadlineExceeded(seconds: timeoutSeconds) }
    }
}

struct LocalTextVocabulary {
    let model: LocalTextModel
    let handle: OpaquePointer
    let stopToken: llama_token
    let controlTokens: [String: llama_token]
    let trainedContext: Int

    var vocab: OpaquePointer { llama_model_get_vocab(handle)! }

    func promptTokens(systemPrompt: String, userMessage: String) throws -> [llama_token] {
        var result: [llama_token] = []
        for part in LocalTextPrompt.parts(systemPrompt: systemPrompt, userMessage: userMessage) {
            switch part {
            case .control(let text):
                guard let token = controlTokens[text] else {
                    throw LocalTextError.vocabularyMismatch(model: model.displayName, detail: "no \(text)")
                }
                result.append(token)
            case .content(let text):
                result += try Self.tokenize(text, vocab: vocab, parseSpecial: false)
            }
        }
        return result
    }

    static func tokenize(_ text: String, vocab: OpaquePointer, parseSpecial: Bool, addSpecial: Bool = false) throws
        -> [llama_token]
    {
        let utf8 = Array(text.utf8CString.dropLast())
        let needed = -llama_tokenize(vocab, utf8, Int32(utf8.count), nil, 0, addSpecial, parseSpecial)
        guard needed >= 0 else { throw LocalTextError.invalidText }
        var tokens = [llama_token](repeating: 0, count: Int(needed))
        let written = llama_tokenize(vocab, utf8, Int32(utf8.count), &tokens, needed, addSpecial, parseSpecial)
        guard written == needed else { throw LocalTextError.invalidText }
        return tokens
    }

    static func validated(_ model: LocalTextModel, handle: OpaquePointer) throws -> LocalTextVocabulary {
        let vocab = llama_model_get_vocab(handle)!
        let mismatch = { (detail: String) in
            LocalTextError.vocabularyMismatch(model: model.displayName, detail: detail)
        }
        guard !llama_vocab_get_add_bos(vocab) else {
            throw mismatch("the vocabulary adds a beginning-of-sequence token")
        }
        var controlTokens: [String: llama_token] = [:]
        for text in LocalTextPrompt.controls {
            let tokens = try tokenize(text, vocab: vocab, parseSpecial: true)
            guard tokens.count == 1,
                llama_vocab_get_attr(vocab, tokens[0]).rawValue
                    & LLAMA_TOKEN_ATTR_CONTROL.rawValue != 0
            else { throw mismatch("\(text) is not one control token") }
            controlTokens[text] = tokens[0]
        }
        guard let stopToken = controlTokens[LocalTextPrompt.stopControl], Int(stopToken) == LocalTextPrompt.stopTokenID
        else {
            throw mismatch("stop token \(controlTokens[LocalTextPrompt.stopControl].map(String.init) ?? "missing")")
        }
        return LocalTextVocabulary(
            model: model, handle: handle, stopToken: stopToken, controlTokens: controlTokens,
            trainedContext: Int(llama_model_n_ctx_train(handle)))
    }
}

actor LocalTextRuntime {
    private typealias Resident = LocalTextVocabulary

    private let queue = DispatchSerialQueue(label: "com.mikeben.vikyvoice.local-text")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var resident: Resident? {
        didSet { observed.withLock { $0.residentModelID = resident?.model.id } }
    }
    private let observed = Mutex<(nativeEntries: Int, residentModelID: String?)>((0, nil))
    nonisolated var nativeEntries: Int { observed.withLock { $0.nativeEntries } }
    nonisolated var residentModelID: String? { observed.withLock { $0.residentModelID } }

    private static let backendObservation = Mutex<(count: Int, onMainThread: Bool)>((0, false))
    nonisolated static var backendInitializationCount: Int { backendObservation.withLock { $0.count } }
    nonisolated static var backendInitializedOnMainThread: Bool { backendObservation.withLock { $0.onMainThread } }

    func prepareBackend() {
        Self.initializeBackend
    }

    private static let initializeBackend: Void = {
        llama_log_set(
            { level, text, _ in
                guard level == GGML_LOG_LEVEL_ERROR, let text else { return }
                Log.event(.transform, .error, "local-text.native \(String(cString: text))")
            }, nil)
        backendObservation.withLock {
            $0.count += 1
            $0.onMainThread = Thread.isMainThread
        }
        llama_backend_init()
    }()

    nonisolated func generate(
        model: LocalTextModel, fileURL: URL, systemPrompt: String, userMessage: String, maximumOutputTokens: Int,
        interrupt: LocalTextInterrupt
    ) async throws -> LocalTextGeneration {
        try await withTaskCancellationHandler {
            try await run(
                model: model, fileURL: fileURL, systemPrompt: systemPrompt, userMessage: userMessage,
                maximumOutputTokens: maximumOutputTokens, interrupt: interrupt)
        } onCancel: {
            interrupt.cancel()
        }
    }

    func unload(modelID: String) {
        guard resident?.model.id == modelID else { return }
        unloadResident()
    }

    func unloadAll() {
        unloadResident()
    }

    private func unloadResident() {
        guard let resident else { return }
        llama_model_free(resident.handle)
        self.resident = nil
    }

    private func run(
        model: LocalTextModel, fileURL: URL, systemPrompt: String, userMessage: String, maximumOutputTokens: Int,
        interrupt: LocalTextInterrupt
    ) throws -> LocalTextGeneration {
        try interrupt.checkpoint()
        observed.withLock { $0.nativeEntries += 1 }
        let resident = try load(model, fileURL: fileURL, interrupt: interrupt)
        let vocab = resident.vocab
        let prompt = try resident.promptTokens(systemPrompt: systemPrompt, userMessage: userMessage)
        let contextTokens = prompt.count + maximumOutputTokens
        guard contextTokens <= resident.trainedContext else {
            throw LocalTextError.promptTooLong(
                promptTokens: prompt.count, outputTokens: maximumOutputTokens, contextLimit: resident.trainedContext)
        }
        try interrupt.checkpoint()

        var params = llama_context_default_params()
        params.n_ctx = UInt32(contextTokens)
        params.n_batch = UInt32(min(prompt.count, Self.batchTokens))
        params.n_ubatch = params.n_batch
        params.n_seq_max = 1
        params.no_perf = true
        params.abort_callback = { data in
            Unmanaged<LocalTextInterrupt>.fromOpaque(data!).takeUnretainedValue().shouldStop
        }
        params.abort_callback_data = Unmanaged.passUnretained(interrupt).toOpaque()

        return try withExtendedLifetime(interrupt) {
            guard let context = llama_init_from_model(resident.handle, params) else {
                throw LocalTextError.nativeFailure(stage: "context setup", code: -1)
            }
            let sampler = llama_sampler_init_greedy()!
            defer {
                llama_synchronize(context)
                llama_sampler_free(sampler)
                llama_free(context)
            }
            var prompt = prompt
            var offset = 0
            while offset < prompt.count {
                let count = min(Self.batchTokens, prompt.count - offset)
                let code = prompt.withUnsafeMutableBufferPointer { buffer in
                    llama_decode(context, llama_batch_get_one(buffer.baseAddress! + offset, Int32(count)))
                }
                try check(code, stage: "prompt processing", interrupt: interrupt)
                offset += count
            }

            var bytes: [UInt8] = []
            var produced = 0
            while true {
                try interrupt.checkpoint()
                var token = llama_sampler_sample(sampler, context, -1)
                if token == resident.stopToken { break }
                guard produced < maximumOutputTokens else {
                    throw LocalTextError.outputLimit(tokens: maximumOutputTokens)
                }
                try append(token, to: &bytes, vocab: vocab)
                produced += 1
                let code = llama_decode(context, llama_batch_get_one(&token, 1))
                try check(code, stage: "generation", interrupt: interrupt)
            }
            guard let text = String(validating: bytes, as: UTF8.self) else { throw LocalTextError.invalidText }
            return LocalTextGeneration(
                text: text, promptTokens: prompt.count, outputTokens: produced, contextTokens: contextTokens)
        }
    }

    private static let batchTokens = 512
    private static let nonTextAttributes =
        LLAMA_TOKEN_ATTR_CONTROL.rawValue | LLAMA_TOKEN_ATTR_USER_DEFINED.rawValue
        | LLAMA_TOKEN_ATTR_UNKNOWN.rawValue | LLAMA_TOKEN_ATTR_UNUSED.rawValue

    private func check(_ code: Int32, stage: String, interrupt: LocalTextInterrupt) throws {
        try interrupt.checkpoint()
        guard code == 0 else { throw LocalTextError.nativeFailure(stage: stage, code: code) }
    }

    private func append(_ token: llama_token, to bytes: inout [UInt8], vocab: OpaquePointer) throws {
        let attributes = llama_vocab_get_attr(vocab, token).rawValue
        if attributes & Self.nonTextAttributes != 0 || llama_vocab_is_eog(vocab, token) {
            throw LocalTextError.unexpectedControlToken(String(cString: llama_vocab_get_text(vocab, token)))
        }
        var buffer = [CChar](repeating: 0, count: 256)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        guard count >= 0 else { throw LocalTextError.invalidText }
        bytes.append(contentsOf: buffer[0..<Int(count)].map { UInt8(bitPattern: $0) })
    }

    private func load(_ model: LocalTextModel, fileURL url: URL, interrupt: LocalTextInterrupt) throws -> Resident {
        if let resident, resident.model == model { return resident }
        unloadResident()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalTextError.notInstalled(model.displayName)
        }
        prepareBackend()
        try interrupt.checkpoint()
        var params = llama_model_default_params()
        params.n_gpu_layers = -1
        params.progress_callback = { _, data in
            !Unmanaged<LocalTextInterrupt>.fromOpaque(data!).takeUnretainedValue().shouldStop
        }
        params.progress_callback_user_data = Unmanaged.passUnretained(interrupt).toOpaque()
        let handle = withExtendedLifetime(interrupt) { llama_model_load_from_file(url.path, params) }
        guard let handle else {
            try interrupt.checkpoint()
            throw LocalTextError.loadFailed(model.displayName)
        }
        do {
            let loaded = try LocalTextVocabulary.validated(model, handle: handle)
            resident = loaded
            return loaded
        } catch {
            llama_model_free(handle)
            throw error
        }
    }
}

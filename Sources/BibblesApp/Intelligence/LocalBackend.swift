#if BIBBLES_DEVELOPER
import Foundation

/// Developer toggle "Local mode (use my keys, skip the server)", default OFF.
/// ON: every AI feature calls the providers directly with the developer's
/// Keychain keys, and the app makes ZERO requests to the Bibbles server
/// (no `/v1/*` at all, not even `/v1/me`). Sign-in state is untouched.
enum LocalMode {
    static let defaultsKey = "bibbles.dev.localMode"
    /// Tests only.
    static var testOverride: Bool?

    static var isOn: Bool {
        get { testOverride ?? UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

enum LocalBackendError: LocalizedError, Equatable {
    /// A key the request needs is not saved.
    case missingKey(DeveloperKeySlot)
    /// The provider refused the request.
    case provider(name: String, status: Int, problem: String)
    /// Something that only the Bibbles server can do (billing, account deletion).
    case serverOff
    case tooManyImages
    case payloadTooLarge
    case audioTooLarge
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey(let slot):
            let name = slot.title.replacingOccurrences(of: " (optional)", with: "")
            return "Add your \(name) key in Settings → Developer."
        case .provider(let name, let status, let problem):
            // A 200 reply without an answer wasn't refused: just what went wrong.
            if status == 200 { return "\(name): \(problem)." }
            return "\(name) refused the request (\(problem), http \(status))."
        case .serverOff:
            return "Local mode is on, so Bibbles doesn't contact its server. Turn Local mode off in Settings → Developer to do this."
        case .tooManyImages: return "Local mode sends at most \(LocalBackend.maxImages) images per request."
        case .payloadTooLarge: return "This request is over \(LocalBackend.maxVisionBytes / 1_000_000) MB."
        case .audioTooLarge: return "This recording is over \(LocalBackend.maxAudioBytes / 1_000_000) MB."
        case .invalidResponse(let name): return "\(name) sent an unreadable reply."
        }
    }

    /// The exact problem for a provider's HTTP error (same words as the key Test).
    /// The provider was busy or failed on its side (429, 5xx): worth one more try.
    var providerBusy: Bool {
        if case .provider(_, let status, _) = self { return status == 429 || (500...599).contains(status) }
        return false
    }

    /// The model thought, then wrote no answer (Gemini 4 now and then, 21 Dec).
    static let onlyThought = "only thought, and sent no plan"

    /// The model answered with a call to a function (none are offered) instead of writing its plan: Gemini 4
    /// Hydrogen in Figma, 21 Dec ("malformed_function_call"). Asked once more, told to write the plan as text.
    static let calledAFunction = "tried to call a function instead of writing its plan"

    var calledAFunction: Bool {
        if case .provider(_, let status, let problem) = self { return status == 200 && problem == Self.calledAFunction }
        return false
    }

    /// Worth one more try: the provider was busy, or the model only thought or called a function (a fresh try
    /// usually answers).
    var worthOneMoreTry: Bool {
        if case .provider(_, let status, let problem) = self, status == 200, problem == Self.onlyThought { return true }
        return calledAFunction || providerBusy
    }

    static func from(provider name: String, slot: DeveloperKeySlot, status: Int, body: Data) -> LocalBackendError {
        let problem = DeveloperKeyTester.classify(slot: slot, status: status, body: body)
        return .provider(name: name, status: status, problem: problem.isOK ? "http \(status)" : problem.text)
    }
}

/// Calls the providers directly, matching the live Worker's models, limits and
/// privacy settings. Developer builds only; keys come only from `DeveloperKeychain`.
struct LocalBackend: Backend {
    static let openRouterBase = URL(string: "https://openrouter.ai/api/v1/")!
    static let anthropicMessagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
    static let deepgramListenURL = URL(string: "https://api.deepgram.com/v1/listen")!

    static let lightMaxTokens = 4_096
    static let deepMaxTokens = 8_192
    /// How hard deep tasks think (all deep requests: chat, streamed chat, screen questions):
    /// the router's choice for this request, low or medium (medium when unsure). Both
    /// are below the models' "high" default, so faster and cheaper output.
    static var deepEffort: String { DeepEffort.current.rawValue }

    /// Anthropic deep request: the effort setting (Sonnet 5.5 keeps adaptive thinking).
    static func withDeepEffort(_ body: [String: Any]) -> [String: Any] {
        var body = body
        var config = body["output_config"] as? [String: Any] ?? [:]
        config["effort"] = deepEffort
        body["output_config"] = config
        return body
    }
    static let maxImages = 4
    static let maxVisionBytes = 10_000_000
    static let maxAudioBytes = 25_000_000
    static let timeout: TimeInterval = 90
    static let streamTimeout: TimeInterval = 180
    static let maxSpeechCharacters = 2_000

    /// Sent with every OpenRouter request: providers may not keep or train on the data.
    static let privacy: [String: Any] = ["data_collection": "deny"]

    /// Keys are checked per request, with a message naming the missing key.
    func ensureReady() async throws {}

    static func key(_ slot: DeveloperKeySlot) throws -> String {
        guard let key = DeveloperKeychain.read(slot), !key.isEmpty else { throw LocalBackendError.missingKey(slot) }
        return key
    }

    // MARK: Chat

    func chat(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?,
              session: URLSession) async throws -> String {
        let started = Date()
        if mode == .deep, ModelCatalog.selected(.deep).provider == .openrouter {
            // An OpenRouter deep model (GPT-6.1 Sol): the OpenRouter key, chat-completion format.
            let model = ModelCatalog.selected(.deep).id
            let request = try Self.openRouterChatRequest(model: model, messages: Self.chatMessages(messages),
                                                         maxTokens: Self.cap(maxTokens, Self.deepMaxTokens), stream: false,
                                                         search: false, key: Self.key(.openrouter), effort: Self.deepEffort)
            let data = try await Self.send(request, provider: "OpenRouter", slot: .openrouter, session: session)
            LocalCostLog.shared.record(feature: "chat deep (\(Self.deepEffort))", model: model, reply: data, started: started)
            return try WorkerAPI.parseChat(data, mode: mode)
        }
        if mode == .deep {
            let model = ModelCatalog.selected(.deep).id
            let body = Self.withDeepEffort(Self.anthropicBody(model: model, messages: messages,
                                                              maxTokens: Self.cap(maxTokens, Self.deepMaxTokens),
                                                              stream: false, search: false))
            let data = try await Self.send(Self.anthropicRequest(body: body, key: Self.key(.anthropic)),
                                           provider: "Anthropic", slot: .anthropic, session: session)
            LocalCostLog.shared.record(feature: "chat deep (\(Self.deepEffort))", model: model, reply: data, started: started)
            return try WorkerAPI.parseChat(data, mode: mode)
        }
        let search = mode == .search
        let limit = Self.cap(maxTokens, Self.lightMaxTokens)
        return try await Self.withLightBackup(primary: {
            let model = ModelCatalog.selected(.light).id
            let request = try Self.openRouterChatRequest(model: model, messages: Self.chatMessages(messages),
                                                         maxTokens: limit, stream: false, search: search,
                                                         key: Self.key(.openrouter))
            let data = try await Self.send(request, provider: "OpenRouter", slot: .openrouter, session: session)
            LocalCostLog.shared.record(feature: search ? "search" : "chat light", model: model, reply: data, started: started)
            return try WorkerAPI.parseChat(data, mode: mode)
        }, backup: {
            let model = ModelCatalog.haiku45.id
            let body = Self.anthropicBody(model: model, messages: messages, maxTokens: limit, stream: false, search: search)
            let data = try await Self.send(Self.anthropicRequest(body: body, key: Self.key(.anthropic)),
                                           provider: "Anthropic", slot: .anthropic, session: session)
            LocalCostLog.shared.record(feature: (search ? "search" : "chat light") + " (backup)", model: model, reply: data, started: started)
            return try WorkerAPI.parseChat(data, mode: mode)
        })
    }

    func chatStream(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?,
                    session: URLSession, onUpdate: @MainActor (String) -> Void) async throws -> ChatStreamResult {
        let started = Date()
        if mode == .deep, ModelCatalog.selected(.deep).provider == .openrouter {
            let model = ModelCatalog.selected(.deep).id
            let request = try Self.openRouterChatRequest(model: model, messages: Self.chatMessages(messages),
                                                         maxTokens: Self.cap(maxTokens, Self.deepMaxTokens), stream: true,
                                                         search: false, key: Self.key(.openrouter), effort: Self.deepEffort)
            let result = try await Self.stream(request, provider: "OpenRouter", slot: .openrouter, session: session,
                                               onUpdate: onUpdate)
            LocalCostLog.shared.recordLastUsage(feature: "chat deep (\(Self.deepEffort))", model: model, started: started)
            return result
        }
        if mode == .deep {
            let model = ModelCatalog.selected(.deep).id
            let body = Self.withDeepEffort(Self.anthropicBody(model: model, messages: messages,
                                                              maxTokens: Self.cap(maxTokens, Self.deepMaxTokens),
                                                              stream: true, search: false))
            let result = try await Self.stream(Self.anthropicRequest(body: body, key: Self.key(.anthropic), stream: true),
                                               provider: "Anthropic", slot: .anthropic, session: session, onUpdate: onUpdate)
            LocalCostLog.shared.recordLastUsage(feature: "chat deep (\(Self.deepEffort))", model: model, started: started)
            return result
        }
        let search = mode == .search
        let limit = Self.cap(maxTokens, Self.lightMaxTokens)
        // The backup runs only when nothing was shown yet.
        let shown = ShownFlag()
        return try await Self.withLightBackup(primary: {
            let model = ModelCatalog.selected(.light).id
            let request = try Self.openRouterChatRequest(model: model, messages: Self.chatMessages(messages),
                                                         maxTokens: limit, stream: true, search: search,
                                                         key: Self.key(.openrouter))
            let result = try await Self.stream(request, provider: "OpenRouter", slot: .openrouter, session: session,
                                               onUpdate: { text in
                                                   shown.value = true
                                                   onUpdate(text)
                                               })
            LocalCostLog.shared.recordLastUsage(feature: search ? "search" : "chat light", model: model, started: started)
            return result
        }, backup: {
            let model = ModelCatalog.haiku45.id
            let body = Self.anthropicBody(model: model, messages: messages, maxTokens: limit, stream: true, search: search)
            let result = try await Self.stream(Self.anthropicRequest(body: body, key: Self.key(.anthropic), stream: true),
                                               provider: "Anthropic", slot: .anthropic, session: session, onUpdate: onUpdate)
            LocalCostLog.shared.recordLastUsage(feature: (search ? "search" : "chat light") + " (backup)", model: model, started: started)
            return result
        }, mayUseBackup: { !shown.value })
    }

    // MARK: Vision

    func vision(body: [String: Any], tier: WorkerAPI.VisionTier, session: URLSession) async throws -> Data {
        let started = Date()
        var request = body
        request.removeValue(forKey: "model")
        request.removeValue(forKey: "tier")
        try Self.checkVisionLimits(request)
        if tier == .deep, ModelCatalog.selected(.deep).provider == .openrouter {
            let model = ModelCatalog.selected(.deep).id
            var openRouter = Self.openRouterVisionBody(request, model: model, cap: Self.deepMaxTokens)
            openRouter["provider"] = Self.privacy
            openRouter["reasoning"] = ["effort": Self.deepEffort]
            let data = try await Self.send(Self.openRouterRequest(path: "chat/completions", json: openRouter,
                                                                  key: Self.key(.openrouter)),
                                           provider: "OpenRouter", slot: .openrouter, session: session)
            LocalCostLog.shared.record(feature: "vision deep (\(Self.deepEffort))", model: model, reply: data, started: started)
            return data
        }
        if tier == .deep {
            let model = ModelCatalog.selected(.deep).id
            let anthropic = Self.withDeepEffort(Self.anthropicVisionBody(request, model: model, cap: Self.deepMaxTokens))
            let data = try await Self.send(Self.anthropicRequest(body: anthropic, key: Self.key(.anthropic)),
                                           provider: "Anthropic", slot: .anthropic, session: session)
            LocalCostLog.shared.record(feature: "vision deep (\(Self.deepEffort))", model: model, reply: data, started: started)
            return data
        }
        return try await Self.withLightBackup(primary: {
            let model = ModelCatalog.selected(.light).id
            var openRouter = Self.openRouterVisionBody(request, model: model)
            openRouter["provider"] = Self.privacy
            let data = try await Self.send(Self.openRouterRequest(path: "chat/completions", json: openRouter,
                                                                  key: Self.key(.openrouter)),
                                           provider: "OpenRouter", slot: .openrouter, session: session)
            LocalCostLog.shared.record(feature: "vision light", model: model, reply: data, started: started)
            return data
        }, backup: {
            let model = ModelCatalog.haiku45.id
            let anthropic = Self.anthropicVisionBody(request, model: model, cap: Self.lightMaxTokens)
            let data = try await Self.send(Self.anthropicRequest(body: anthropic, key: Self.key(.anthropic)),
                                           provider: "Anthropic", slot: .anthropic, session: session)
            LocalCostLog.shared.record(feature: "vision light (backup)", model: model, reply: data, started: started)
            return data
        })
    }

    static func checkVisionLimits(_ body: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: body)
        guard data.count <= maxVisionBytes else { throw LocalBackendError.payloadTooLarge }
        let messages = body["messages"] as? [[String: Any]] ?? []
        let images = messages.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
            .filter { $0["type"] as? String == "image" }.count
        guard images <= maxImages else { throw LocalBackendError.tooManyImages }
    }

    /// The app's Anthropic-shaped vision body, for Anthropic itself.
    static func anthropicVisionBody(_ body: [String: Any], model: String, cap: Int) -> [String: Any] {
        var anthropic = body
        anthropic["model"] = model
        anthropic["max_tokens"] = self.cap(body["max_tokens"] as? Int, cap)
        if ModelCatalog.choice(id: model)?.acceptsTemperature == false { anthropic.removeValue(forKey: "temperature") }
        return anthropic
    }

    /// The same request in chat-completion form: image blocks become data URLs.
    static func openRouterVisionBody(_ body: [String: Any], model: String, cap limit: Int = lightMaxTokens) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let system = body["system"] as? String, !system.isEmpty {
            messages.append(["role": "system", "content": system])
        }
        for message in body["messages"] as? [[String: Any]] ?? [] {
            let role = message["role"] as? String ?? "user"
            if let text = message["content"] as? String {
                messages.append(["role": role, "content": text])
                continue
            }
            let parts: [[String: Any]] = ((message["content"] as? [[String: Any]]) ?? []).compactMap { block in
                switch block["type"] as? String {
                case "text":
                    return ["type": "text", "text": block["text"] as? String ?? ""]
                case "image":
                    guard let source = block["source"] as? [String: Any], let data = source["data"] as? String else { return nil }
                    let media = source["media_type"] as? String ?? "image/jpeg"
                    return ["type": "image_url", "image_url": ["url": "data:\(media);base64,\(data)"]]
                default:
                    return nil
                }
            }
            messages.append(["role": role, "content": parts])
        }
        var result: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": cap(body["max_tokens"] as? Int, limit)
        ]
        if let temperature = body["temperature"], ModelCatalog.choice(id: model)?.acceptsTemperature != false {
            result["temperature"] = temperature
        }
        return result
    }

    // MARK: Speech

    /// OpenRouter speech to text first; Deepgram nova-3 when that key is set.
    func transcribe(wav: Data, language: String?, session: URLSession) async throws -> String {
        guard wav.count <= Self.maxAudioBytes else { throw LocalBackendError.audioTooLarge }
        let started = Date()
        let seconds = Double(max(0, wav.count - 44)) / Double(PCMFrame.sampleRate * 2)
        let primary: () async throws -> String = {
            let request = try Self.transcriptionRequest(wav: wav, language: language, seconds: seconds,
                                                        key: Self.key(.openrouter))
            let data = try await Self.send(request, provider: "OpenRouter", slot: .openrouter, session: session)
            guard let text = WorkerAPI.transcript(from: data) else { throw LocalBackendError.invalidResponse("OpenRouter") }
            LocalCostLog.shared.record(feature: "speech to text", model: ModelCatalog.speechToText,
                                       cost: seconds * ModelCatalog.speechToTextPerSecond, started: started)
            return text
        }
        if DeveloperKeychain.has(.openrouter) {
            do { return try await primary() } catch {
                guard DeveloperKeychain.has(.deepgram), !(error is CancellationError) else { throw error }
            }
        } else if !DeveloperKeychain.has(.deepgram) {
            throw LocalBackendError.missingKey(.openrouter)
        }
        let data = try await Self.send(Self.deepgramRequest(wav: wav, language: language, key: Self.key(.deepgram)),
                                       provider: "Deepgram", slot: .deepgram, session: session)
        guard let text = WorkerAPI.transcript(from: data) else { throw LocalBackendError.invalidResponse("Deepgram") }
        LocalCostLog.shared.record(feature: "speech to text (backup)", model: ModelCatalog.deepgramModel, cost: nil, started: started)
        return text
    }

    /// The live Worker's wait: min(12 s, 5 s + 0.5 s × clip length).
    static func transcriptionTimeout(seconds: Double) -> TimeInterval {
        min(12, 5 + 0.5 * seconds)
    }

    static func transcriptionRequest(wav: Data, language: String?, seconds: Double, key: String) throws -> URLRequest {
        var body: [String: Any] = [
            "model": ModelCatalog.speechToText,
            "input_audio": ["data": wav.base64EncodedString(), "format": "wav"],
            "provider": privacy
        ]
        if let language { body["language"] = language }
        var request = try openRouterRequest(path: "audio/transcriptions", json: body, key: key)
        request.timeoutInterval = transcriptionTimeout(seconds: seconds)
        return request
    }

    static func deepgramRequest(wav: Data, language: String?, key: String) -> URLRequest {
        var components = URLComponents(url: deepgramListenURL, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "model", value: ModelCatalog.deepgramModel),
                     URLQueryItem(name: "smart_format", value: "true")]
        if let language { items.append(URLQueryItem(name: "language", value: language)) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        request.httpBody = wav
        return request
    }

    /// Raw 24 kHz, 16-bit mono PCM, the same as the Worker returns. The Gemini key first, straight from
    /// Google (the Gemini voice chosen in Settings); then OpenRouter (the same voice); then the OpenAI key.
    /// A provider that refuses (out of credit is http 402) or fails rests for speech a while when another
    /// can say it, so each line doesn't wait for a refusal first. A failure is written in the cost log and
    /// the diagnostics log (provider and status, never the words).
    func speechPCM(text: String, voice: String, session: URLSession) async throws -> Data {
        // Bibbles' voice on OpenRouter only (asked for, 20 Dec): the chosen Gemini voice through OpenRouter's speech
        // model, never the Gemini key or OpenAI. Gemini 3.8 Flash planning still uses the Gemini key.
        if SpeechRoute.openRouterOnly {
            do {
                return try await Self.openRouterSpeech(text: text, voice: voice, session: session)
            } catch {
                if !Self.isCancellation(error) { Self.logSpeechFailure(error, provider: "OpenRouter") }
                throw error
            }
        }
        // The Vertex key first when saved (Google Cloud credits), else the Gemini API key.
        let vertexKey = DeveloperKeychain.read(.vertex).flatMap { $0.isEmpty ? nil : $0 }
        let googleKey = vertexKey ?? DeveloperKeychain.read(.google).flatMap { $0.isEmpty ? nil : $0 }
        let openAIKey = DeveloperKeychain.read(.openai).flatMap { $0.isEmpty ? nil : $0 }
        let hasOpenRouter = DeveloperKeychain.has(.openrouter)
        var failure: Error?
        if let googleKey, !(SpeechRoute.isResting(.gemini) && (hasOpenRouter || openAIKey != nil)) {
            do {
                return try await Self.geminiSpeech(text: text, voice: voice, key: googleKey, vertex: vertexKey != nil, session: session)
            } catch {
                guard !Self.isCancellation(error) else { throw error }
                Self.logSpeechFailure(error, provider: "Gemini")
                guard hasOpenRouter || openAIKey != nil else { throw error }
                SpeechRoute.rest(.gemini)
                failure = error
            }
        }
        if hasOpenRouter, !(SpeechRoute.isResting(.openRouter) && openAIKey != nil) {
            do {
                return try await Self.openRouterSpeech(text: text, voice: voice, session: session)
            } catch {
                guard !Self.isCancellation(error) else { throw error }
                Self.logSpeechFailure(error, provider: "OpenRouter")
                guard openAIKey != nil else { throw error }
                SpeechRoute.rest(.openRouter)
                failure = error
            }
        }
        guard let openAIKey else { throw failure ?? LocalBackendError.missingKey(.openrouter) }
        do {
            return try await Self.openAISpeech(text: text, voice: voice, key: openAIKey, session: session)
        } catch {
            if !Self.isCancellation(error) { Self.logSpeechFailure(error, provider: "OpenAI") }
            throw error
        }
    }

    static func geminiSpeech(text: String, voice: String, key: String, vertex: Bool = false,
                             session: URLSession) async throws -> Data {
        let started = Date()
        // A Vertex key can't list Google's models: the speech model is named outright.
        let model = vertex ? GeminiSpeech.preferred : try await geminiSpeechModel(key: key, session: session)
        let spoken = String(text.prefix(maxSpeechCharacters))
        let reply: Data
        do {
            reply = try await send(GeminiSpeech.request(text: spoken, voice: voice.isEmpty ? OpenRouterSpeech.defaultEnglishVoice : voice,
                                                        model: model, key: key, vertex: vertex),
                                   provider: vertex ? "Vertex" : "Gemini", slot: vertex ? .vertex : .google, session: session)
        } catch {
            // The model is gone (renamed): look it up again next time.
            if case let .provider(_, status, _)? = error as? LocalBackendError, status == 404 { GeminiSpeech.remember(nil) }
            throw error
        }
        guard let pcm = GeminiSpeech.audio(in: reply), pcm.count > 64 else { throw LocalBackendError.invalidResponse("Gemini") }
        LocalCostLog.shared.record(feature: "spoken answer", model: model + (vertex ? " (Vertex)" : " (Gemini key)"),
                                   cost: GeminiSpeech.estimatedCost(characters: spoken.count), started: started)
        return pcm
    }

    /// Google's name for its speech model, from the models the key can use (once per launch).
    static func geminiSpeechModel(key: String, session: URLSession) async throws -> String {
        if let model = GeminiSpeech.model { return model }
        let reply = try await send(GeminiSpeech.modelsRequest(key: key), provider: "Gemini", slot: .google, session: session)
        guard let model = GeminiSpeech.pick(from: GeminiSpeech.names(in: reply)) else {
            throw LocalBackendError.invalidResponse("Gemini (no speech model for this key)")
        }
        GeminiSpeech.remember(model)
        return model
    }

    static func openRouterSpeech(text: String, voice: String, session: URLSession) async throws -> Data {
        let started = Date()
        let data = try await send(speechRequest(text: text, voice: voice, key: key(.openrouter)),
                                  provider: "OpenRouter", slot: .openrouter, session: session)
        guard data.count > 64 else { throw LocalBackendError.invalidResponse("OpenRouter") }
        let characters = min(text.count, maxSpeechCharacters)
        // About 4 characters per input token; output is billed as audio.
        LocalCostLog.shared.record(feature: "spoken answer", model: ModelCatalog.textToSpeech,
                                   cost: Double(characters) / 4 * ModelCatalog.textToSpeechInputPerMillion / 1_000_000,
                                   started: started)
        return data
    }

    static func openAISpeech(text: String, voice: String = "", key: String, session: URLSession) async throws -> Data {
        let started = Date()
        let data = try await send(openAISpeechRequest(text: text, voice: voice, key: key), provider: "OpenAI", slot: .openai,
                                  session: session)
        guard data.count > 64 else { throw LocalBackendError.invalidResponse("OpenAI") }
        let characters = min(text.count, maxSpeechCharacters)
        LocalCostLog.shared.record(feature: "spoken answer", model: OpenAISpeech.model + " (OpenAI key)",
                                   cost: Double(characters) / OpenAISpeech.charactersPerMinute * OpenAISpeech.perMinute,
                                   started: started)
        return data
    }

    /// OpenAI's speech endpoint: "pcm" is raw 24 kHz, 16-bit mono, the same as OpenRouter's.
    static func openAISpeechRequest(text: String, voice: String = "", key: String) throws -> URLRequest {
        var request = URLRequest(url: OpenAISpeech.url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": OpenAISpeech.model,
            "input": String(text.prefix(maxSpeechCharacters)),
            "voice": OpenAISpeech.voice(like: voice),
            "instructions": OpenAISpeech.instructions,
            "response_format": "pcm"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// "OpenRouter refused the request (out of credit, http 402)." in the cost log's Model column.
    static func logSpeechFailure(_ error: Error, provider: String) {
        let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: type(of: error))
        LocalCostLog.shared.record(feature: "spoken answer FAILED", model: String(reason.prefix(120)), cost: nil, started: Date())
        var fields: [String: Any] = ["provider": provider, "error": String(describing: type(of: error))]
        if case let .provider(_, status, _)? = error as? LocalBackendError { fields["status"] = status }
        if let url = error as? URLError { fields["url"] = url.code.rawValue }
        Diagnostics.log("speech_failed", fields)
    }

    static func speechRequest(text: String, voice: String, key: String) throws -> URLRequest {
        let body: [String: Any] = [
            "model": ModelCatalog.textToSpeech,
            "input": String(text.prefix(maxSpeechCharacters)),
            "voice": voice.isEmpty ? OpenRouterSpeech.defaultEnglishVoice : voice,
            "response_format": "pcm",
            "provider": privacy
        ]
        return try openRouterRequest(path: "audio/speech", json: body, key: key)
    }

    // MARK: Router, usage, account

    /// Haiku directly with the Anthropic key (same body as `HybridRouter.requestBody`).
    func routerClient() async -> RouterClient? {
        guard let key = DeveloperKeychain.read(.anthropic), !key.isEmpty else { return nil }
        return RouterClient(key: key)
    }

    /// The last usage synced in server mode; nothing is fetched.
    func me(session: URLSession) async throws -> [String: Any] {
        guard let cached = LocalUsageCache.load() else { throw LocalBackendError.serverOff }
        return cached.payload
    }

    func deleteAccount(session: URLSession) async throws {
        throw LocalBackendError.serverOff
    }

    // MARK: Request building

    static func cap(_ requested: Int?, _ limit: Int) -> Int {
        min(max(1, requested ?? limit), limit)
    }

    /// Worker-style messages ([role, content]) as chat-completion messages.
    static func chatMessages(_ messages: [[String: String]]) -> [[String: Any]] {
        messages.compactMap { message in
            guard let role = message["role"], let content = message["content"] else { return nil }
            return ["role": role, "content": content]
        }
    }

    static func anthropicBody(model: String, messages: [[String: String]], maxTokens: Int,
                              stream: Bool, search: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "messages": messages.filter { $0["role"] != "system" },
            "stream": stream
        ]
        let system = messages.filter({ $0["role"] == "system" }).compactMap({ $0["content"] }).joined(separator: "\n")
        if !system.isEmpty { body["system"] = system }
        if search { body["tools"] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 5]] }
        return body
    }

    static func openRouterChatRequest(model: String, messages: [[String: Any]], maxTokens: Int,
                                      stream: Bool, search: Bool, key: String, effort: String? = nil,
                                      quick: Bool = false) throws -> URLRequest {
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": maxTokens,
            "stream": stream,
            "provider": privacy,
            "usage": ["include": true]
        ]
        if search { body["plugins"] = [["id": "web", "max_results": 5]] }
        if let effort {
            body["reasoning"] = ["effort": effort]
        } else if search || quick, model.hasPrefix("deepseek/") {
            // A search only writes up what the web found (and a table's rows are written out, `quick`): DeepSeek
            // answers straight away, without thinking first (by default it thought for about a third of its
            // answer; tested 21 Dec with thinking off: a full answer).
            body["reasoning"] = ["enabled": false]
        }
        var request = try openRouterRequest(path: "chat/completions", json: body, key: key)
        if stream { request.timeoutInterval = streamTimeout }
        return request
    }

    static func openRouterRequest(path: String, json: [String: Any], key: String) throws -> URLRequest {
        var request = URLRequest(url: openRouterBase.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        return request
    }

    static func anthropicRequest(body: [String: Any], key: String, stream: Bool = false) throws -> URLRequest {
        var request = URLRequest(url: anthropicMessagesURL)
        request.httpMethod = "POST"
        request.timeoutInterval = stream ? streamTimeout : timeout
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// OpenAI's Responses API; the body is the caller's.
    static func openAIResponsesRequest(key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    // MARK: Transport

    static func send(_ request: URLRequest, provider: String, slot: DeveloperKeySlot,
                     session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LocalBackendError.invalidResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            throw LocalBackendError.from(provider: provider, slot: slot, status: http.statusCode, body: data)
        }
        return data
    }

    static func stream(_ request: URLRequest, provider: String, slot: DeveloperKeySlot, session: URLSession,
                       onUpdate: @MainActor (String) -> Void) async throws -> ChatStreamResult {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw LocalBackendError.invalidResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                if data.count >= 4_096 { break }
                data.append(byte)
            }
            throw LocalBackendError.from(provider: provider, slot: slot, status: http.statusCode, body: data)
        }
        WorkerAPI.lastUsage = nil
        return try await WorkerAPI.collectStream(bytes.lines, onUpdate: onUpdate)
    }

    /// Light tasks: OpenRouter first; the Anthropic backup when OpenRouter fails
    /// (or has no key) and an Anthropic key is saved.
    static func withLightBackup<T>(primary: () async throws -> T, backup: () async throws -> T,
                                   mayUseBackup: () -> Bool = { true }) async throws -> T {
        if DeveloperKeychain.has(.openrouter) {
            do { return try await primary() } catch {
                guard DeveloperKeychain.has(.anthropic), !(error is CancellationError), mayUseBackup() else { throw error }
            }
        } else if !DeveloperKeychain.has(.anthropic) {
            throw LocalBackendError.missingKey(.openrouter)
        }
        return try await backup()
    }
}

/// Whether a streamed answer already showed text (then no backup may run).
private final class ShownFlag: @unchecked Sendable {
    var value = false
}

// MARK: - Usage shown in Local mode

/// The last `/v1/me` usage numbers from server mode, so Local mode can show
/// (not enforce) the plan. Only plan, month, usage and limits are kept: no
/// tokens, emails or IDs.
struct LocalUsageCache {
    static let defaultsKey = "bibbles.dev.lastSyncedUsage"
    static let keptFields = ["plan", "month", "usage", "limits"]

    let payload: [String: Any]
    let syncedAt: Date

    var snapshot: WorkerUsageSnapshot? { WorkerUsageSnapshot(payload) }

    static func save(_ payload: [String: Any], at date: Date = Date(), defaults: UserDefaults = .standard) {
        var kept: [String: Any] = [:]
        for field in keptFields { if let value = payload[field] { kept[field] = value } }
        guard JSONSerialization.isValidJSONObject(kept),
              let data = try? JSONSerialization.data(withJSONObject: kept) else { return }
        defaults.set(["payload": data, "syncedAt": date.timeIntervalSince1970], forKey: defaultsKey)
    }

    static func load(defaults: UserDefaults = .standard) -> LocalUsageCache? {
        guard let stored = defaults.dictionary(forKey: defaultsKey),
              let data = stored["payload"] as? Data,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let seconds = stored["syncedAt"] as? Double else { return nil }
        return LocalUsageCache(payload: payload, syncedAt: Date(timeIntervalSince1970: seconds))
    }

    /// "Last synced 29 Oct, 14:05 (Local mode — not counting)".
    var label: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "Last synced \(formatter.string(from: syncedAt)) (Local mode — not counting)"
    }
}

// MARK: - Developer cost log

/// Estimated cost of each Local mode request (tokens × the ModelCatalog price
/// table). In memory only; never user text.
/// Spoken answers with the OpenAI key (when OpenRouter refuses). Pinned 20 Dec 2026: OpenAI's text to speech
/// guide calls gpt-4o-mini-tts its newest speech model; about $0.015 a minute of speech.
enum OpenAISpeech {
    static let url = URL(string: "https://api.openai.com/v1/audio/speech")!
    static let model = "gpt-4o-mini-tts"
    static let voice = "coral"
    /// OpenAI's nearest voice to the Gemini one chosen in Settings, so a line said by OpenAI (when Gemini
    /// is resting) doesn't switch between a man's and a woman's voice mid-task (20 Dec).
    static let likeGemini: [String: String] = ["Kore": "sage", "Puck": "ballad", "Zephyr": "shimmer", "Charon": "onyx",
                                               "Aoede": "nova", "Sulafat": "coral", "Achird": "ash"]
    static func voice(like gemini: String) -> String {
        likeGemini[gemini.isEmpty ? OpenRouterSpeech.defaultEnglishVoice : gemini] ?? voice
    }
    static let instructions = "Speak in a warm, friendly, upbeat tone, at a brisk natural pace."
    static let perMinute = 0.015
    /// About 15 characters a second of speech.
    static let charactersPerMinute = 900.0
}

/// After a provider refuses a spoken answer, speech skips it for 10 minutes (another one says it).
enum SpeechRoute {
    /// Spoken lines go to OpenRouter only (no Gemini key, no OpenAI fallback).
    /// (Tests of the older Gemini key → OpenRouter → OpenAI order turn it off for themselves.)
    static var openRouterOnly = true
    enum Provider { case gemini, openRouter }

    static let restTime: TimeInterval = 600
    private static let lock = NSLock()
    private static var restingUntil: [Provider: Date] = [:]

    static func isResting(_ provider: Provider) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (restingUntil[provider] ?? .distantPast) > Date()
    }

    static func rest(_ provider: Provider) {
        lock.lock()
        restingUntil[provider] = Date().addingTimeInterval(restTime)
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        restingUntil = [:]
        lock.unlock()
    }
}

/// Google's Vertex AI with an API key (express mode). It has its own row in Developer settings, and the row
/// decides where a key goes, never its prefix (AI Studio keys can start with "AQ." too). Task planning, the
/// voice and Gemini 3.8 Live go to Vertex when one is saved (asked for, 20 Dec: the $300 Google Cloud credit).
enum GoogleVertex {
    static let base = "https://aiplatform.googleapis.com/v1/publishers/google/models/"

    /// A Vertex key is saved (Settings → Developer → Google Vertex AI).
    static var isOn: Bool { !(DeveloperKeychain.read(.vertex) ?? "").isEmpty }

    static func request(model: String, body: [String: Any], key: String, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: URL(string: base + model + ":generateContent")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        // The key goes in a header, never in the address.
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// A planning call in Google's own format: the instructions, the request and the screenshot, JSON back,
    /// and how much to think ("low", "medium"…).
    static func planBody(system: String, user: String, image: Data?, maxTokens: Int, thinking: String) -> [String: Any] {
        var parts: [[String: Any]] = [["text": user]]
        if let image { parts.append(["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]]) }
        var config: [String: Any] = ["maxOutputTokens": maxTokens, "responseMimeType": "application/json"]
        if thinking != "none" { config["thinkingConfig"] = ["thinkingLevel": thinking] }
        return [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": config
        ]
    }

    /// The answer's text, without the model's thoughts.
    static func text(in reply: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let candidate = (object["candidates"] as? [[String: Any]])?.first else { return nil }
        let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        return text.isEmpty ? nil : text
    }

    /// Tokens in, and out (the answer and the thinking, both billed as output).
    static func usage(in reply: Data) -> (input: Int?, output: Int?) {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let usage = object["usageMetadata"] as? [String: Any] else { return (nil, nil) }
        func number(_ key: String) -> Int? { (usage[key] as? NSNumber)?.intValue }
        let output = (number("candidatesTokenCount") ?? 0) + (number("thoughtsTokenCount") ?? 0)
        return (number("promptTokenCount"), output > 0 ? output : nil)
    }

    /// The Test button: one tiny answer from the light-task model.
    static func testRequest(key: String) -> URLRequest? {
        let body: [String: Any] = ["contents": [["role": "user", "parts": [["text": "hi"]]]],
                                   "generationConfig": ["maxOutputTokens": 16]]
        return try? request(model: testModel, body: body, key: key, timeout: 15)
    }

    static let testModel = "gemini-3.5-flash-lite"
}

/// Spoken answers with the Gemini key, straight from Google: the same Gemini voices (Kore, Puck…) as
/// through OpenRouter, raw 24 kHz 16-bit mono PCM. Google's model name is looked up from the key's model
/// list rather than pinned: the one OpenRouter uses when Google lists it, else Google's newest speech model.
enum GeminiSpeech {
    static let base = "https://generativelanguage.googleapis.com/v1beta/"
    /// OpenRouter's speech model by Google's name ("gemini-3.8-flash-lite-tts").
    static let preferred = OpenRouterSpeech.model.replacingOccurrences(of: "google/", with: "")

    private static let lock = NSLock()
    private static var found: String?

    static var model: String? {
        lock.lock()
        defer { lock.unlock() }
        return found
    }

    static func remember(_ model: String?) {
        lock.lock()
        found = model
        lock.unlock()
    }

    static func modelsRequest(key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: base + "models?pageSize=1000")!)
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    /// The models that answer generateContent, without "models/".
    static func names(in reply: Data) -> [String] {
        let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        let models = object?["models"] as? [[String: Any]] ?? []
        return models.compactMap { model in
            guard let name = model["name"] as? String else { return nil }
            if let methods = model["supportedGenerationMethods"] as? [String], !methods.contains("generateContent") { return nil }
            return name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
        }
    }

    /// OpenRouter's model when listed (or a "-preview" of it), else the newest speech model, Flash Lite first.
    static func pick(from names: [String]) -> String? {
        let speech = names.map { $0.hasPrefix("models/") ? String($0.dropFirst("models/".count)) : $0 }
            .filter { $0.contains("tts") }
        if speech.contains(preferred) { return preferred }
        if let near = speech.filter({ $0.hasPrefix(preferred) }).sorted().last { return near }
        return speech.max { rank($0) < rank($1) }
    }

    /// Version first ("gemini-3.1-…" over "gemini-2.5-…"), then the quickest kind.
    static func rank(_ name: String) -> Double {
        let kind: Double = name.contains("flash-lite") ? 0.2 : name.contains("flash") ? 0.1 : 0
        return version(name) * 10 + kind
    }

    static func version(_ name: String) -> Double {
        guard let range = name.range(of: "gemini-") else { return 0 }
        return Double(name[range.upperBound...].prefix { $0.isNumber || $0 == "." }) ?? 0
    }

    static func request(text: String, voice: String, model: String, key: String, vertex: Bool = false) throws -> URLRequest {
        let url = vertex ? GoogleVertex.base + model + ":generateContent" : base + "models/" + model + ":generateContent"
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = LocalBackend.timeout
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Vertex wants the speaker's role on each turn.
        let turn: [String: Any] = vertex ? ["role": "user", "parts": [["text": text]]] : ["parts": [["text": text]]]
        let body: [String: Any] = [
            "contents": [turn],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The PCM in the reply's audio parts (base64 `inlineData`).
    static func audio(in reply: Data) -> Data? {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let candidates = object["candidates"] as? [[String: Any]] else { return nil }
        for candidate in candidates {
            let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            var pcm = Data()
            for part in parts {
                let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any]
                if let base64 = inline?["data"] as? String, let data = Data(base64Encoded: base64) { pcm.append(data) }
            }
            if !pcm.isEmpty { return pcm }
        }
        return nil
    }

    /// The text (about 4 characters a token) and the audio (about 15 characters a second, 25 audio
    /// tokens a second), at the speech model's prices in docs/MODELS.md.
    static func estimatedCost(characters: Int) -> Double {
        let input = Double(characters) / 4 * ModelCatalog.textToSpeechInputPerMillion
        let output = Double(characters) / 15 * 25 * ModelCatalog.textToSpeechOutputPerMillion
        return (input + output) / 1_000_000
    }
}

final class LocalCostLog {
    static let shared = LocalCostLog()

    struct Entry {
        let date: Date
        let feature: String
        let model: String
        let inputTokens: Int?
        let outputTokens: Int?
        let cost: Double?
        let milliseconds: Int
    }

    private let lock = NSLock()
    private var stored: [Entry] = []
    private let limit = 200

    var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    var totalCost: Double { entries.compactMap(\.cost).reduce(0, +) }

    func record(_ entry: Entry) {
        lock.lock()
        stored.append(entry)
        if stored.count > limit { stored.removeFirst(stored.count - limit) }
        lock.unlock()
    }

    /// From a non-streamed reply's `usage` (Anthropic or chat-completion).
    func record(feature: String, model: String, reply: Data, started: Date) {
        let usage = Self.usage(in: reply)
        // OpenRouter's own figure when the reply has one: it includes what tokens don't, like a web search
        // (21 Dec: a search logged $0.0006 and cost $0.007).
        let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        let reported = ((object?["usage"] as? [String: Any])?["cost"] as? NSNumber)?.doubleValue
        record(Entry(date: Date(), feature: feature, model: model, inputTokens: usage.input, outputTokens: usage.output,
                     cost: reported ?? ModelCatalog.estimatedCost(model: model, inputTokens: usage.input, outputTokens: usage.output),
                     milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
    }

    /// A router call through OpenRouter: the model that really answered and
    /// OpenRouter's own cost (usage.cost), since the router model's price varies.
    func recordRouter(model: String, reply: Data, milliseconds: Int, feature: String = "router") {
        let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
        let answered = object?["model"] as? String
        let usage = Self.usage(in: reply)
        let cost = ((object?["usage"] as? [String: Any])?["cost"] as? NSNumber)?.doubleValue
        // "typesafe/jev-1.14-20261014" is the dated snapshot of the same model, not another one.
        let label = answered.map { $0.hasPrefix(model) ? model : model + " → " + $0 } ?? model
        record(Entry(date: Date(), feature: feature, model: label, inputTokens: usage.input, outputTokens: usage.output,
                     cost: cost, milliseconds: milliseconds))
    }

    /// A Haiku router call (Anthropic): the router instructions are cached, so
    /// cached tokens are priced separately. "In" counts all input tokens.
    func recordAnthropicRouter(model: String, reply: Data, milliseconds: Int) {
        let usage = ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any])?["usage"] as? [String: Any] ?? [:]
        let tokens = Self.anthropicRouterTokens(usage)
        record(Entry(date: Date(), feature: "router", model: model, inputTokens: tokens.input, outputTokens: tokens.output,
                     cost: Self.anthropicRouterCost(usage, model: model), milliseconds: milliseconds))
    }

    static func anthropicRouterTokens(_ usage: [String: Any]) -> (input: Int?, output: Int?) {
        func number(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        guard usage["input_tokens"] != nil || usage["output_tokens"] != nil else { return (nil, nil) }
        return (number("input_tokens") + number("cache_creation_input_tokens") + number("cache_read_input_tokens"),
                number("output_tokens"))
    }

    /// Anthropic prices: cache writes 1.25×, cache reads 0.1× the input price.
    static func anthropicRouterCost(_ usage: [String: Any], model: String) -> Double? {
        guard let choice = ModelCatalog.choice(id: model), usage["input_tokens"] != nil || usage["output_tokens"] != nil else { return nil }
        func number(_ key: String) -> Double { (usage[key] as? NSNumber)?.doubleValue ?? 0 }
        let input = number("input_tokens") + 1.25 * number("cache_creation_input_tokens") + 0.1 * number("cache_read_input_tokens")
        return (input * choice.inputPerMillion + number("output_tokens") * choice.outputPerMillion) / 1_000_000
    }

    /// After a stream: the usage it reported.
    func recordLastUsage(feature: String, model: String, started: Date) {
        let usage = WorkerAPI.lastUsage
        record(Entry(date: Date(), feature: feature, model: model, inputTokens: usage?.input, outputTokens: usage?.output,
                     cost: ModelCatalog.estimatedCost(model: model, inputTokens: usage?.input, outputTokens: usage?.output),
                     milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
    }

    /// Audio and other non-token prices.
    func record(feature: String, model: String, cost: Double?, started: Date) {
        record(Entry(date: Date(), feature: feature, model: model, inputTokens: nil, outputTokens: nil, cost: cost,
                     milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
    }

    func clear() {
        lock.lock()
        stored = []
        lock.unlock()
    }

    static func usage(in reply: Data) -> (input: Int?, output: Int?) {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let usage = object["usage"] as? [String: Any] else { return (nil, nil) }
        func number(_ key: String) -> Int? { (usage[key] as? NSNumber)?.intValue }
        return (number("input_tokens") ?? number("prompt_tokens"), number("output_tokens") ?? number("completion_tokens"))
    }

    /// Input tokens the provider read from its cache: OpenRouter / OpenAI
    /// `prompt_tokens_details.cached_tokens`, or Anthropic `cache_read_input_tokens`.
    static func cachedTokens(in reply: Data) -> Int? {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              let usage = object["usage"] as? [String: Any] else { return nil }
        return ChatStreamParser.cachedTokens(inUsage: usage)
    }

    /// For the Feature column: " (9812 cached)" when part of the input came from the cache.
    static func cachedNote(_ tokens: Int?) -> String {
        guard let tokens, tokens > 0 else { return "" }
        return " (\(tokens) cached)"
    }

    /// The host OpenRouter sent a request to ("Google AI Studio", "Google Vertex"): a cache lives on one host, so a
    /// look sent to another reads nothing from it (22 Dec: 2 of 14 looks read the instructions from the cache).
    static func provider(in reply: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else { return nil }
        return providerName(object["provider"])
    }

    static func providerName(_ value: Any?) -> String? {
        guard let name = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return String(name.prefix(40))
    }

    /// For the Model column: " via Google AI Studio".
    static func providerNote(_ name: String?) -> String {
        name.map { " via " + $0 } ?? ""
    }

    /// A Markdown table for the clipboard.
    func table() -> String {
        var lines = ["| Time | Feature | Model | In | Out | Est. cost | ms |", "|---|---|---|---|---|---|---|"]
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        for entry in entries {
            lines.append("| \(formatter.string(from: entry.date)) | \(entry.feature) | \(entry.model) | "
                         + "\(entry.inputTokens.map(String.init) ?? "—") | \(entry.outputTokens.map(String.init) ?? "—") | "
                         + "\(ModelCatalog.formatted(entry.cost)) | \(entry.milliseconds) |")
        }
        lines.append("")
        lines.append("Total estimated: \(ModelCatalog.formatted(totalCost)) over \(entries.count) requests")
        // Live's voice and its tasks are other companies' bills: each model's own sum.
        let models = Dictionary(grouping: entries.filter { $0.cost != nil }, by: \.model).mapValues { $0.reduce(0) { $0 + ($1.cost ?? 0) } }
        if models.count > 1 {
            lines.append("")
            lines += models.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "- \($0.key): \(ModelCatalog.formatted($0.value))" }
        }
        return lines.joined(separator: "\n")
    }
}
#endif

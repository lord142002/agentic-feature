#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import CoreGraphics
import Foundation
import XCTest
@testable import BibblesApp

/// Answers every request locally and remembers what was sent. Nothing leaves the Mac.
final class StubURLProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var body = Data()
    }

    private static let lock = NSLock()
    private static var storedRequests: [URLRequest] = []
    /// Picks the reply for a request (by host, path…).
    static var reply: (URLRequest) -> Reply = { _ in Reply() }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    static func reset() {
        lock.lock()
        storedRequests = []
        lock.unlock()
        reply = { _ in Reply() }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// The body, also when URLSession moved it into a stream.
    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    static func json(of request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: body(of: request))) as? [String: Any] ?? [:]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        recorded.httpBody = Self.body(of: request)
        Self.lock.lock()
        Self.storedRequests.append(recorded)
        Self.lock.unlock()
        let reply = Self.reply(recorded)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class LocalBackendTests: XCTestCase {
    private let anthropicReply = Data(#"{"content":[{"type":"text","text":"hello"}],"usage":{"input_tokens":10,"output_tokens":5}}"#.utf8)
    private let openRouterReply = Data(#"{"choices":[{"message":{"content":"hello"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#.utf8)
    private let messages = [["role": "system", "content": "Be brief."], ["role": "user", "content": "hi"]]

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        DeveloperKeychain.testOverride = [:]
        LocalMode.testOverride = false
    }

    override func tearDown() {
        StubURLProtocol.reset()
        DeveloperKeychain.testOverride = nil
        LocalMode.testOverride = nil
        super.tearDown()
    }

    private func useKeys(_ slots: [DeveloperKeySlot]) {
        DeveloperKeychain.testOverride = Dictionary(uniqueKeysWithValues: slots.map { ($0, "test-\($0.rawValue)-key") })
    }

    func testLivePlannerStartsIndependentBackupOnRejectedPlan() async throws {
        LocalMode.testOverride = true
        useKeys([.google, .openrouter])
        StubURLProtocol.reply = { request in
            if request.url?.host == "generativelanguage.googleapis.com" {
                return .init(body: Data(#"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{}"}]}}]}"#.utf8))
            }
            return .init(body: Data(#"{"choices":[{"message":{"content":"{\"steps\":[]}"}}]}"#.utf8))
        }
        let (reply, _) = try await AgentPlanner.planned(system: "Return a plan.", user: "Fixture task",
            models: [ModelCatalog.gemini38FlashDirect, ModelCatalog.gpt61Terra], timeLimit: 1,
            image: Data([1, 2, 3]), session: StubURLProtocol.session(), retryProvider: false, backupDelay: .seconds(8)) {
                $0.contains("steps") ? $0 : nil
            }
        XCTAssertTrue(reply.usedBackup)
        XCTAssertEqual(reply.model, ModelCatalog.gpt61Terra)
        XCTAssertEqual(StubURLProtocol.requests.compactMap { $0.url?.host }, ["generativelanguage.googleapis.com", "openrouter.ai"])
        let google = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(google.value(forHTTPHeaderField: "x-goog-api-key"), "test-google-key")
        XCTAssertNil(google.url?.query)
        XCTAssertNotNil((StubURLProtocol.json(of: google)["contents"] as? [[String: Any]])?.first?["parts"])
    }

    func testAccessibilityBackupSendsTextAndUsesItsOwnValidator() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter])
        StubURLProtocol.reply = { request in
            if StubURLProtocol.json(of: request)["model"] as? String == ModelCatalog.sonnet55OpenRouter.id {
                return .init(status: 503)
            }
            return .init(body: Data(#"{"choices":[{"message":{"content":"coordinate click"}}]}"#.utf8))
        }
        do {
            _ = try await AgentPlanner.planned(system: "Return a plan.", user: "Fixture",
                models: [ModelCatalog.sonnet55OpenRouter, ModelCatalog.gpt61Terra], timeLimit: 1,
                image: Data([1]), session: StubURLProtocol.session(), retryProvider: false, backupDelay: .seconds(8),
                accessibilityBackup: { $0 == "named press" ? $0 : nil }, parse: { $0 })
            XCTFail("The normal parser must not authorize a text-only coordinate proposal.")
        } catch let error as AgentError {
            guard case let .planFailed(reason) = error else { return XCTFail("Unexpected planner error") }
            XCTAssertTrue(reason.contains("temporary network failure (HTTP 503)"))
        }
        let requests = StubURLProtocol.requests
        XCTAssertEqual(requests.count, 2)
        let backup = try XCTUnwrap(requests.last)
        let messages = try XCTUnwrap(StubURLProtocol.json(of: backup)["messages"] as? [[String: Any]])
        let user = try XCTUnwrap(messages.last?["content"] as? String)
        XCTAssertTrue(user.contains("exact button name"))
    }

    private var bibblesRequests: [URLRequest] {
        StubURLProtocol.requests.filter { $0.url?.host?.contains("bibbles") == true }
    }

    func testLocalModeIsOffByDefault() {
        LocalMode.testOverride = nil
        let saved = UserDefaults.standard.object(forKey: LocalMode.defaultsKey)
        defer { UserDefaults.standard.set(saved, forKey: LocalMode.defaultsKey) }
        UserDefaults.standard.removeObject(forKey: LocalMode.defaultsKey)
        XCTAssertFalse(LocalMode.isOn)
        XCTAssertFalse(Backends.isLocal)
    }

    func testLegacyChatAndVisionUseLocalProviderWithoutWorkerSignIn() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter])
        let session = StubURLProtocol.session()
        StubURLProtocol.reply = { _ in
            let answer = #"{"answer":"A local fixture.","confidence":0.95}"#
            return .init(body: try! JSONSerialization.data(withJSONObject:
                ["choices": [["message": ["content": answer]]]]))
        }
        var request = ClaudeAPI.request(apiKey: "fixture")
        request.httpBody = try JSONSerialization.data(withJSONObject:
            ["messages": [["role": "user", "content": "Describe the fixture."]]])
        let (reply, _) = try await ClaudeAPI.data(for: request, session: session)
        XCTAssertTrue(ClaudeAPI.responseText(from: reply)?.contains("A local fixture.") == true)

        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        let descriptor = CaptureDescriptor(displayID: 1, displayFrameInQuartzPoints: frame,
                                            capturePixelSize: frame.size, cropRectInCapturePixels: frame,
                                            cropRectInQuartzPoints: frame, backingScaleFactor: 1,
                                            rotationDegrees: 0, capturedAt: Date())
        let provider = MessagesVisionProvider(apiKey: nil, baseURL: ClaudeAPI.baseURL,
                                              model: ClaudeAPI.defaultModel, session: session)
        let answer = try await provider.ground(.init(question: "Describe the fixture.", image: image,
                                                     ocr: [], descriptor: descriptor))
        XCTAssertEqual(answer.answer, "A local fixture.")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertTrue(StubURLProtocol.requests.allSatisfy { $0.url?.host == "openrouter.ai" })
    }

    // MARK: Local mode ON = zero contact with the Bibbles server

    func testLocalModeOnNeverContactsTheBibblesServer() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter, .anthropic, .deepgram])
        let session = StubURLProtocol.session()
        StubURLProtocol.reply = { request in
            switch request.url?.path {
            case "/api/v1/audio/speech": return .init(body: Data(repeating: 1, count: 200))
            case "/api/v1/audio/transcriptions": return .init(body: Data(#"{"text":"hola"}"#.utf8))
            case "/v1/messages": return .init(body: self.anthropicReply)
            default: return .init(body: self.openRouterReply)
            }
        }
        XCTAssertTrue(Backends.current is LocalBackend)
        _ = try await WorkerAPI.chat(mode: .ask, messages: messages, session: session)
        _ = try await WorkerAPI.chat(mode: .search, messages: messages, session: session)
        _ = try await WorkerAPI.chat(mode: .deep, messages: messages, session: session)
        _ = try await WorkerAPI.speechPCM(text: "Hi", voice: "Kore", session: session)
        _ = try await WorkerAPI.transcribe(wav: Data(repeating: 0, count: 1_000), language: "es", session: session)
        _ = try await WorkerAPI.vision(body: ["max_tokens": 10, "messages": [["role": "user", "content": "x"]]],
                                       tier: .light, session: session)
        _ = try await WorkerAPI.vision(body: ["max_tokens": 10, "messages": [["role": "user", "content": "x"]]],
                                       tier: .deep, session: session)
        do {
            _ = try await WorkerAPI.me(session: session)
        } catch {}
        do {
            try await WorkerAPI.deleteAccount(session: session)
            XCTFail("account deletion needs the server")
        } catch {
            XCTAssertEqual(error as? LocalBackendError, .serverOff)
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 7)
        XCTAssertTrue(bibblesRequests.isEmpty, "Local mode sent \(bibblesRequests.map { $0.url!.absoluteString })")
        // Every OpenRouter request asks providers not to keep the data.
        for request in StubURLProtocol.requests where request.url?.host == "openrouter.ai" {
            XCTAssertEqual((StubURLProtocol.json(of: request)["provider"] as? [String: Any])?["data_collection"] as? String,
                           "deny", request.url!.path)
        }
        // No sign-in token goes to a provider.
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-token" })
    }

    func testLocalModeUsesTheLiveWorkerModelsAndLimits() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter, .anthropic])
        let session = StubURLProtocol.session()
        StubURLProtocol.reply = { request in
            .init(body: request.url?.host == "api.anthropic.com" ? self.anthropicReply : self.openRouterReply)
        }
        _ = try await WorkerAPI.chat(mode: .ask, messages: messages, maxTokens: 100_000, session: session)
        _ = try await WorkerAPI.chat(mode: .search, messages: messages, session: session)
        _ = try await WorkerAPI.chat(mode: .deep, messages: messages, maxTokens: 100_000, session: session)
        let light = StubURLProtocol.json(of: StubURLProtocol.requests[0])
        XCTAssertEqual(StubURLProtocol.requests[0].url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(light["model"] as? String, "deepseek/deepseek-v4.1-flash")
        XCTAssertEqual(light["max_tokens"] as? Int, 4_096)
        XCTAssertNil(light["plugins"])
        let search = StubURLProtocol.json(of: StubURLProtocol.requests[1])
        XCTAssertEqual((search["plugins"] as? [[String: Any]])?.first?["id"] as? String, "web")
        XCTAssertEqual((search["plugins"] as? [[String: Any]])?.first?["max_results"] as? Int, 5)
        let deep = StubURLProtocol.json(of: StubURLProtocol.requests[2])
        XCTAssertEqual(StubURLProtocol.requests[2].url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(deep["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(deep["max_tokens"] as? Int, 8_192)
        XCTAssertEqual(deep["system"] as? String, "Be brief.")
        XCTAssertEqual(StubURLProtocol.requests[2].value(forHTTPHeaderField: "x-api-key"), "test-anthropic-key")
        XCTAssertEqual(StubURLProtocol.requests[0].timeoutInterval, 90)
    }

    func testLightTasksFallBackToHaikuWhenOpenRouterFails() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter, .anthropic])
        StubURLProtocol.reply = { request in
            request.url?.host == "openrouter.ai" ? .init(status: 503, body: Data("{}".utf8)) : .init(body: self.anthropicReply)
        }
        let text = try await WorkerAPI.chat(mode: .ask, messages: messages, session: StubURLProtocol.session())
        XCTAssertEqual(text, "hello")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertEqual(StubURLProtocol.json(of: StubURLProtocol.requests[1])["model"] as? String, "claude-haiku-4-5-20251001")
    }

    func testMissingKeyNamesTheKeyToAdd() async {
        LocalMode.testOverride = true
        useKeys([])
        do {
            _ = try await WorkerAPI.chat(mode: .ask, messages: messages, session: StubURLProtocol.session())
            XCTFail("needs a key")
        } catch {
            XCTAssertEqual(error as? LocalBackendError, .missingKey(.openrouter))
            XCTAssertEqual(error.localizedDescription, "Add your OpenRouter key in Settings → Developer.")
        }
        do {
            _ = try await WorkerAPI.chat(mode: .deep, messages: messages, session: StubURLProtocol.session())
            XCTFail("needs a key")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Add your Anthropic key in Settings → Developer.")
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty, "nothing is sent without a key")
    }

    func testProviderErrorsNameTheProblem() async {
        LocalMode.testOverride = true
        useKeys([.anthropic])
        StubURLProtocol.reply = { _ in .init(status: 401, body: Data("{}".utf8)) }
        do {
            _ = try await WorkerAPI.chat(mode: .deep, messages: messages, session: StubURLProtocol.session())
            XCTFail("401")
        } catch {
            XCTAssertEqual(error as? LocalBackendError, .provider(name: "Anthropic", status: 401, problem: "invalid key"))
        }
    }

    // MARK: Speech, vision limits

    func testSpeechMatchesTheWorkerContract() throws {
        let request = try LocalBackend.speechRequest(text: String(repeating: "a", count: 3_000), voice: "", key: "k")
        let body = StubURLProtocol.json(of: request)
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/audio/speech")
        XCTAssertEqual(body["model"] as? String, "google/gemini-3.8-flash-lite-tts")
        XCTAssertEqual(body["voice"] as? String, "Kore")
        XCTAssertEqual(body["response_format"] as? String, "pcm")
        XCTAssertEqual((body["input"] as? String)?.count, 2_000)
    }

    func testTranscriptionMatchesTheWorkerContract() throws {
        let wav = Data(repeating: 7, count: 64)
        let request = try LocalBackend.transcriptionRequest(wav: wav, language: "hi", seconds: 4, key: "k")
        let body = StubURLProtocol.json(of: request)
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/audio/transcriptions")
        XCTAssertEqual(body["model"] as? String, "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b")
        XCTAssertEqual((body["input_audio"] as? [String: Any])?["data"] as? String, wav.base64EncodedString())
        XCTAssertEqual((body["input_audio"] as? [String: Any])?["format"] as? String, "wav")
        XCTAssertEqual(body["language"] as? String, "hi")
        XCTAssertEqual(request.timeoutInterval, 7, accuracy: 0.001)
        XCTAssertEqual(LocalBackend.transcriptionTimeout(seconds: 60), 12)
        let deepgram = LocalBackend.deepgramRequest(wav: wav, language: nil, key: "dg")
        XCTAssertEqual(deepgram.url?.absoluteString, "https://api.deepgram.com/v1/listen?model=nova-3&smart_format=true")
        XCTAssertEqual(deepgram.value(forHTTPHeaderField: "Authorization"), "Token dg")
    }

    func testTranscriptionFallsBackToDeepgram() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter, .deepgram])
        StubURLProtocol.reply = { request in
            request.url?.host == "openrouter.ai" ? .init(status: 500, body: Data())
                : .init(body: Data(#"{"results":{"channels":[{"alternatives":[{"transcript":"from deepgram"}]}]}}"#.utf8))
        }
        let text = try await WorkerAPI.transcribe(wav: Data(repeating: 0, count: 500), session: StubURLProtocol.session())
        XCTAssertEqual(text, "from deepgram")
    }

    func testVisionLimits() throws {
        let image: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "AAAA"]]
        let five: [String: Any] = ["messages": [["role": "user", "content": Array(repeating: image, count: 5)]]]
        XCTAssertThrowsError(try LocalBackend.checkVisionLimits(five)) { XCTAssertEqual($0 as? LocalBackendError, .tooManyImages) }
        let big: [String: Any] = ["messages": [["role": "user", "content": String(repeating: "x", count: 10_000_100)]]]
        XCTAssertThrowsError(try LocalBackend.checkVisionLimits(big)) { XCTAssertEqual($0 as? LocalBackendError, .payloadTooLarge) }
        let converted = LocalBackend.openRouterVisionBody(["system": "S", "max_tokens": 9_999,
                                                           "messages": [["role": "user", "content": [image, ["type": "text", "text": "what?"]]]]],
                                                          model: "deepseek/deepseek-v4.1-flash")
        let parts = ((converted["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]]) ?? []
        XCTAssertEqual((parts.first?["image_url"] as? [String: Any])?["url"] as? String, "data:image/jpeg;base64,AAAA")
        XCTAssertEqual(converted["max_tokens"] as? Int, 4_096)
        XCTAssertEqual((converted["messages"] as? [[String: Any]])?.first?["role"] as? String, "system")
    }

    func testDeepTasksThinkAtMediumEffort() throws {
        XCTAssertEqual(LocalBackend.deepEffort, "medium")
        let body = LocalBackend.withDeepEffort(LocalBackend.anthropicBody(
            model: "claude-sonnet-5-5", messages: [["role": "user", "content": "hi"]], maxTokens: 100, stream: false, search: false))
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertNil(body["thinking"], "adaptive thinking stays on (the model default)")
        let request = try LocalBackend.openRouterChatRequest(model: "openai/gpt-6.1-sol", messages: [["role": "user", "content": "hi"]],
                                                             maxTokens: 100, stream: false, search: false, key: "k", effort: "medium")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual((sent["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
        // Light requests carry no effort setting.
        let light = try LocalBackend.openRouterChatRequest(model: "deepseek/deepseek-v4.1-flash", messages: [["role": "user", "content": "hi"]],
                                                           maxTokens: 100, stream: false, search: false, key: "k")
        let lightSent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(light.httpBody)) as? [String: Any])
        XCTAssertNil(lightSent["reasoning"])
    }

    func testHaikuRouterCostCountsCachedTokens() {
        let usage: [String: Any] = ["input_tokens": 100, "cache_read_input_tokens": 3_000, "cache_creation_input_tokens": 0,
                                    "output_tokens": 12]
        XCTAssertEqual(LocalCostLog.anthropicRouterTokens(usage).input, 3_100)
        // (100 + 0.1 × 3,000) × $1 + 12 × $5, per million tokens.
        XCTAssertEqual(LocalCostLog.anthropicRouterCost(usage, model: "claude-haiku-4-5-20251001") ?? 0, 0.00046, accuracy: 0.0000001)
        XCTAssertNil(LocalCostLog.anthropicRouterCost([:], model: "claude-haiku-4-5-20251001"))
    }

    // MARK: Usage cache and badge

    func testUsageCacheKeepsOnlyUsageNumbers() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "bibbles.tests.usage.\(UUID().uuidString)"))
        LocalUsageCache.save(["plan": "sigma", "month": "2026-10", "usage": ["asks": 4], "limits": ["asks": 500],
                              "email": "someone@example.com", "token": "secret"], ownerID: "owner-a", defaults: defaults)
        let cached = try XCTUnwrap(LocalUsageCache.load(ownerID: "owner-a", defaults: defaults))
        XCTAssertNil(LocalUsageCache.load(ownerID: "owner-b", defaults: defaults))
        LocalUsageCache.clear(ownerID: "owner-a", defaults: defaults)
        XCTAssertNil(LocalUsageCache.load(ownerID: "owner-a", defaults: defaults))
        XCTAssertEqual(Set(cached.payload.keys), ["plan", "month", "usage", "limits"])
        XCTAssertEqual(cached.snapshot?.counters.first?.remaining, 496)
        XCTAssertTrue(cached.label.hasPrefix("Last synced "))
        XCTAssertTrue(cached.label.hasSuffix("(Local mode — not counting)"))
    }

    func testDirectSearchRequiresFinishReasonAndTerminatorToPublishSources() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter])
        let evidence = #"data: {"choices":[{"delta":{"content":"A sourced answer","annotations":[{"type":"url_citation","url_citation":{"url":"https://example.org/reference","title":"Reference"}}]}}]}"#
        let finish = #"data: {"choices":[{"finish_reason":"stop"}]}"#
        let session = StubURLProtocol.session()
        StubURLProtocol.reply = { _ in .init(body: Data([evidence, finish, ""].joined(separator: "\n").utf8)) }
        do {
            _ = try await WorkerAPI.chatStream(mode: .search, messages: messages, session: session) { _ in }
            XCTFail("An incomplete direct search cannot publish a result")
        } catch {
            XCTAssertEqual(error as? WorkerError, .incompleteResponse)
        }

        StubURLProtocol.reply = { _ in .init(body: Data([evidence, finish, "data: [DONE]", ""].joined(separator: "\n").utf8)) }
        let complete = try await WorkerAPI.chatStream(mode: .search, messages: messages, session: session) { _ in }
        XCTAssertEqual(complete.text, "A sourced answer")
        XCTAssertEqual(complete.stopReason, "stop")
        XCTAssertEqual(complete.sources.map { $0.url.absoluteString }, ["https://example.org/reference"])
        XCTAssertTrue(bibblesRequests.isEmpty)
    }

    func testOwnerMismatchCannotStartDirectResearch() async {
        LocalMode.testOverride = true
        useKeys([.openrouter])
        let session = StubURLProtocol.session()
        do {
            _ = try await WorkerAPI.chatStream(mode: .search, messages: messages, session: session,
                                               expectedUserID: "not-current-user") { _ in }
            XCTFail("Mismatched owner cannot send a request")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testLocalTranscriptionStreamReportsItsBackupAndSkipsTheWorker() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter, .deepgram])
        StubURLProtocol.reply = { request in
            request.url?.host == "openrouter.ai"
                ? .init(status: 503, body: Data("{}".utf8))
                : .init(body: Data(#"{"text":"sample transcription"}"#.utf8))
        }
        let stream = WorkerTranscriptionStream(session: StubURLProtocol.session())
        let completed = expectation(description: "transcript")
        stream.onUpdate = { update in
            XCTAssertEqual(update, TranscriptionUpdate(text: "sample transcription", isFinal: true, completesUtterance: true))
            XCTAssertEqual(SpeechToText.lastUsed, "Deepgram (Local mode)")
            completed.fulfill()
        }
        stream.onError = { error in XCTFail("Local transcription failed: \(error)") }
        try await stream.connect()
        try await stream.send(PCMFrame(sequence: 0, capturedAt: .now, linearPCM16: Data(repeating: 0, count: PCMFrame.byteCount)))
        try await stream.finalizeUtterance()
        await fulfillment(of: [completed], timeout: 3)
        await stream.disconnect()
        SpeechToText.lastUsed = nil
        XCTAssertEqual(StubURLProtocol.requests.compactMap { $0.url?.host }, ["openrouter.ai", "api.deepgram.com"])
    }

    func testChangingBackendDiscardsTheUnsentRecording() async throws {
        LocalMode.testOverride = true
        useKeys([.openrouter])
        let stream = WorkerTranscriptionStream(session: StubURLProtocol.session())
        try await stream.connect()
        try await stream.send(PCMFrame(sequence: 0, capturedAt: .now, linearPCM16: Data(repeating: 0, count: PCMFrame.byteCount)))
        LocalMode.testOverride = false
        do {
            try await stream.finalizeUtterance()
            XCTFail("A changed backend cannot send audio recorded in the previous mode")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        await stream.disconnect()
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testCostEstimatesUseThePriceTable() {
        XCTAssertEqual(ModelCatalog.estimatedCost(model: "claude-sonnet-5-5", inputTokens: 1_000_000, outputTokens: 1_000_000) ?? 0,
                       12, accuracy: 0.0001)
        XCTAssertNil(ModelCatalog.estimatedCost(model: "unknown", inputTokens: 1, outputTokens: 1))
        let usage = LocalCostLog.usage(in: openRouterReply)
        XCTAssertEqual(usage.input, 10)
        XCTAssertEqual(usage.output, 5)
    }
}
#endif

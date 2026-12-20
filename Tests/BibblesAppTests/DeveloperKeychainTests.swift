#if BIBBLES_DEVELOPER
import AppKit
import XCTest
@testable import BibblesApp

/// Uses its own Keychain service names: the developer's real keys are never touched.
final class DeveloperKeychainTests: XCTestCase {
    private let testService = "com.bibbles.dev.keys.tests"
    private let testLegacyService = "com.bibbles.dev.router.tests"

    override func setUp() {
        super.setUp()
        DeveloperKeychain.testOverride = nil
        DeveloperKeychain.service = testService
        DeveloperKeychain.legacyService = testLegacyService
        DeveloperKeychain.resetCache()
        clean()
    }

    override func tearDown() {
        clean()
        DeveloperKeychain.service = DeveloperKeychain.defaultService
        DeveloperKeychain.legacyService = "com.bibbles.dev.router"
        DeveloperKeychain.resetCache()
        super.tearDown()
    }

    private func clean() {
        for slot in DeveloperKeySlot.allCases { DeveloperKeychain.deleteItem(service: testService, account: slot.rawValue) }
        DeveloperKeychain.deleteItem(service: testLegacyService, account: DeveloperKeychain.legacyAccount)
        DeveloperKeychain.resetCache()
    }

    func testSaveReadRemove() {
        XCTAssertNil(DeveloperKeychain.read(.openrouter))
        XCTAssertEqual(DeveloperKeychain.status(.openrouter), "Not set")
        XCTAssertTrue(DeveloperKeychain.save("  sk-or-test-1234abcd \n", for: .openrouter))
        XCTAssertEqual(DeveloperKeychain.read(.openrouter), "sk-or-test-1234abcd")
        // Read straight from the Keychain, not the cache.
        DeveloperKeychain.resetCache()
        XCTAssertEqual(DeveloperKeychain.read(.openrouter), "sk-or-test-1234abcd")
        XCTAssertEqual(DeveloperKeychain.status(.openrouter), "Set ✓ ····abcd")
        XCTAssertNil(DeveloperKeychain.read(.anthropic), "one item per provider")
        DeveloperKeychain.remove(.openrouter)
        DeveloperKeychain.resetCache()
        XCTAssertNil(DeveloperKeychain.read(.openrouter))
    }

    func testEmptyKeyIsNotSaved() {
        XCTAssertFalse(DeveloperKeychain.save("   ", for: .deepgram))
        XCTAssertFalse(DeveloperKeychain.has(.deepgram))
    }

    func testStatusShowsOnlyTheLastFourCharacters() {
        DeveloperKeychain.save("sk-ant-secret-value-wxyz", for: .anthropic)
        let status = DeveloperKeychain.status(.anthropic)
        XCTAssertFalse(status.contains("secret"))
        XCTAssertTrue(status.hasSuffix("wxyz"))
    }

    func testMigratesTheOldRouterKeyIntoTheAnthropicSlot() {
        XCTAssertTrue(DeveloperKeychain.addItem("sk-ant-old-router-9876", service: testLegacyService,
                                                account: DeveloperKeychain.legacyAccount))
        DeveloperKeychain.migrateLegacyRouterKey()
        DeveloperKeychain.resetCache()
        XCTAssertEqual(DeveloperKeychain.read(.anthropic), "sk-ant-old-router-9876")
        XCTAssertNil(DeveloperKeychain.readItem(service: testLegacyService, account: DeveloperKeychain.legacyAccount),
                     "the old item is deleted")
    }

    func testMigrationKeepsANewerAnthropicKey() {
        DeveloperKeychain.save("sk-ant-new-1111", for: .anthropic)
        DeveloperKeychain.addItem("sk-ant-old-2222", service: testLegacyService, account: DeveloperKeychain.legacyAccount)
        DeveloperKeychain.migrateLegacyRouterKey()
        XCTAssertEqual(DeveloperKeychain.read(.anthropic), "sk-ant-new-1111")
    }

    func testKeysAreNeverWrittenToUserDefaults() {
        let secret = "sk-or-never-in-defaults-5555"
        DeveloperKeychain.save(secret, for: .openrouter)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("bibbles.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("sk-ant-pasted-6666", forType: .string)
        DeveloperKeychain.pasteAndSave(.anthropic, pasteboard: pasteboard)
        UserDefaults.standard.synchronize()
        let everything = UserDefaults.standard.dictionaryRepresentation().map { "\($0.key)=\($0.value)" }.joined()
        XCTAssertFalse(everything.contains(secret))
        XCTAssertFalse(everything.contains("sk-ant-pasted-6666"))
        if let domain = Bundle.main.bundleIdentifier, let persistent = UserDefaults.standard.persistentDomain(forName: domain) {
            XCTAssertFalse("\(persistent)".contains(secret))
        }
    }

    func testPasteAndSaveClearsTheClipboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("bibbles.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("  dg-test-key-7777\n", forType: .string)
        XCTAssertTrue(DeveloperKeychain.pasteAndSave(.deepgram, pasteboard: pasteboard))
        XCTAssertEqual(DeveloperKeychain.read(.deepgram), "dg-test-key-7777")
        XCTAssertNil(pasteboard.string(forType: .string))
    }

    func testPasteAndSaveWithAnEmptyClipboardSavesNothing() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("bibbles.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        XCTAssertFalse(DeveloperKeychain.pasteAndSave(.google, pasteboard: pasteboard))
        XCTAssertFalse(DeveloperKeychain.has(.google))
    }

    // MARK: Key tests

    func testKeysGoInHeadersNeverInURLs() {
        for slot in DeveloperKeySlot.allCases {
            let request = DeveloperKeyTester.request(for: slot, key: "SECRET-KEY")
            XCTAssertFalse(request.url?.absoluteString.contains("SECRET-KEY") ?? true, slot.rawValue)
            XCTAssertTrue((request.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("SECRET-KEY") }, slot.rawValue)
            XCTAssertFalse(request.url?.host?.contains("bibbles") ?? true, "never the Bibbles server")
        }
        XCTAssertEqual(DeveloperKeyTester.request(for: .google, key: "k").value(forHTTPHeaderField: "x-goog-api-key"), "k")
    }

    func testKeyTestResultsNameTheExactProblem() {
        let empty = Data()
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .anthropic, status: 200, body: empty), .ok(nil))
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .anthropic, status: 401, body: empty), .invalidKey)
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .openrouter, status: 402, body: empty), .noCredit)
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .deepgram, status: 429, body: empty), .rateLimited)
        let credit = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low"}}"#.utf8)
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .anthropic, status: 400, body: credit), .noCredit)
        let remaining = Data(#"{"data":{"label":"x","usage":1.5,"limit":10,"limit_remaining":8.5}}"#.utf8)
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .openrouter, status: 200, body: remaining), .ok("$8.50 credit left"))
        let spent = Data(#"{"data":{"limit":10,"limit_remaining":0}}"#.utf8)
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .openrouter, status: 200, body: spent), .noCredit)
        XCTAssertEqual(DeveloperKeyTestResult.network.text, "network")
    }

    func testTheVertexKeyHasItsOwnRowAndTest() throws {
        XCTAssertTrue(DeveloperKeySlot.allCases.contains(.vertex))
        XCTAssertEqual(DeveloperKeySlot.vertex.placeholder, "Vertex AI key")
        // The row decides, never the prefix: an AI Studio key that starts with AQ. is tested on the Gemini API.
        let studio = DeveloperKeyTester.request(for: .google, key: "AQ.studio")
        XCTAssertEqual(studio.url?.host, "generativelanguage.googleapis.com")
        let request = DeveloperKeyTester.request(for: .vertex, key: "AQ.test")
        XCTAssertEqual(request.url?.host, "aiplatform.googleapis.com")
        XCTAssertEqual(request.url?.lastPathComponent, GoogleVertex.testModel + ":generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AQ.test")
        XCTAssertEqual(DeveloperKeyTester.classifyVertex(status: 200, body: Data()), .ok("Vertex"))
        XCTAssertTrue(DeveloperKeyTester.classifyVertex(status: 404, body: Data()).text.contains("key works on Vertex"))
        // A Vertex refusal says what Vertex wants, never the Gemini API row's advice.
        let blocked = Data(#"{"error":{"code":403,"message":"Requests to this API aiplatform.googleapis.com method google.cloud.aiplatform.v1.PredictionService.GenerateContent are blocked.","status":"PERMISSION_DENIED","details":[{"reason":"API_KEY_SERVICE_BLOCKED"}]}}"#.utf8)
        let blockedText = DeveloperKeyTester.classifyVertex(status: 403, body: blocked).text
        XCTAssertTrue(blockedText.contains("Vertex AI API"))
        XCTAssertFalse(blockedText.contains("AI Studio"))
        let disabled = Data(#"{"error":{"code":403,"message":"Vertex AI API has not been used in project 1 before or it is disabled.","details":[{"reason":"SERVICE_DISABLED"}]}}"#.utf8)
        XCTAssertTrue(DeveloperKeyTester.classifyVertex(status: 403, body: disabled).text.contains("is off"))
        let other = Data(#"{"error":{"code":403,"message":"Permission denied on resource.","status":"PERMISSION_DENIED"}}"#.utf8)
        XCTAssertEqual(DeveloperKeyTester.classifyVertex(status: 403, body: other).text, "Vertex (http 403): Permission denied on resource.")
    }

    func testVertexPlansAreAskedAndReadInGooglesFormat() throws {
        let body = GoogleVertex.planBody(system: "S", user: "U", image: Data([1, 2]), maxTokens: 7_000, thinking: "medium")
        let parts = ((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]) ?? []
        XCTAssertEqual(parts.first?["text"] as? String, "U")
        XCTAssertEqual((parts.last?["inlineData"] as? [String: Any])?["mimeType"] as? String, "image/jpeg")
        let config = body["generationConfig"] as? [String: Any]
        XCTAssertEqual((config?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String, "medium")
        XCTAssertEqual(config?["responseMimeType"] as? String, "application/json")
        let reply = Data(#"{"candidates":[{"content":{"parts":[{"text":"thinking…","thought":true},{"text":"{\"summary\":\"s\"}"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":1200,"candidatesTokenCount":80,"thoughtsTokenCount":300}}"#.utf8)
        XCTAssertEqual(GoogleVertex.text(in: reply), #"{"summary":"s"}"#)
        XCTAssertEqual(GoogleVertex.usage(in: reply).input, 1200)
        XCTAssertEqual(GoogleVertex.usage(in: reply).output, 380)
        // The voice on Vertex: Vertex's address, the speaker's role.
        let speech = try GeminiSpeech.request(text: "Hi", voice: "Kore", model: "gemini-3.8-flash-lite-tts", key: "AQ.k", vertex: true)
        XCTAssertEqual(speech.url?.host, "aiplatform.googleapis.com")
        let turn = (StubURLProtocol.json(of: speech)["contents"] as? [[String: Any]])?.first
        XCTAssertEqual(turn?["role"] as? String, "user")
    }

    func testAGoogleKeyNotAllowedForTheGeminiAPIIsNotCalledInvalid() {
        let blocked = Data(#"{"error":{"code":403,"message":"Requests to this API generativelanguage.googleapis.com method google.ai.generativelanguage.v1beta.ModelService.ListModels are blocked.","status":"PERMISSION_DENIED"}}"#.utf8)
        let result = DeveloperKeyTester.classify(slot: .google, status: 403, body: blocked)
        XCTAssertNotEqual(result, .invalidKey)
        XCTAssertTrue(result.text.contains("Gemini API (AI Studio)"))
        XCTAssertEqual(DeveloperKeyTester.classify(slot: .google, status: 401, body: Data()), .invalidKey)
    }
}
#endif

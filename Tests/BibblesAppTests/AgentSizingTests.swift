#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class AgentSizingTests: XCTestCase {
    private func reply(_ choice: String, _ probability: Double) -> Data {
        try! JSONSerialization.data(withJSONObject: ["answers": ["size": ["choice": choice,
                                                                          "probabilities": [choice: probability]]]])
    }

    /// Runs `body` with these picks saved, then puts the Mac's own back.
    private func withPicks(light: ModelChoice? = nil, medium: ModelChoice? = nil, hard: ModelChoice? = nil,
                           hardOn: Bool = false, _ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let keys = AgentSize.allCases.map(\.modelKey) + [AgentSize.hardKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        for (size, model) in [(AgentSize.small, light), (.medium, medium), (.hard, hard)] {
            if let model { defaults.set(model.id, forKey: size.modelKey) } else { defaults.removeObject(forKey: size.modelKey) }
        }
        defaults.set(hardOn, forKey: AgentSize.hardKey)
        try body()
    }

    func testEachSizeHasItsModelAndStepsUp() {
        withPicks {
            // The defaults: Gemini only on the Gemini key, no backup, and hard runs as medium.
            XCTAssertEqual(AgentSize.small.model.id, ModelCatalog.gemini35FlashLite.id)
            XCTAssertTrue(AgentSize.geminiOnly)
            XCTAssertFalse(AgentSize.hardIsOn)
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gemini38Flash.id])
            XCTAssertEqual(AgentSize.small.models.map(\.id), [ModelCatalog.gemini35FlashLite.id])
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.gemini38Flash.id])
            XCTAssertEqual(AgentSize.medium.larger, .medium)
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini38Flash), "medium")
            XCTAssertEqual(AgentSize.allCases.map(\.thinking), ["none", "none", "none"])
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt61Sol), "low", "Sol can't turn thinking off")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt62Sol), "low", "nor can 6.2 Sol")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt61Terra), "none")
        }
    }

    func testEachSizeTakesTheModelPickedForIt() {
        withPicks(light: ModelCatalog.haiku55, medium: ModelCatalog.gpt6Luna, hard: ModelCatalog.sonnet55) {
            XCTAssertEqual(AgentSize.small.models.map(\.id), [ModelCatalog.haiku55.id])
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt6Luna.id])
            XCTAssertFalse(AgentSize.geminiOnly)
            // Hard tasks off: hard runs on the medium model, whatever is picked for hard.
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.gpt6Luna.id])
            XCTAssertEqual(AgentSize.medium.larger, .medium)
            // Luna on medium tasks thinks at medium.
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt6Luna), "medium")
        }
        withPicks(light: ModelCatalog.gemini35FlashLite, medium: ModelCatalog.gemini38Flash, hard: ModelCatalog.sonnet55, hardOn: true) {
            XCTAssertTrue(AgentSize.hardIsOn)
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.sonnet55.id])
            XCTAssertEqual(AgentSize.medium.larger, .hard)
            XCTAssertFalse(AgentSize.geminiOnly, "Sonnet for hard tasks: not every planner is Gemini")
        }
        withPicks(medium: ModelCatalog.gpt62Sol) {
            // Luna and Terra think only when they plan medium or hard tasks.
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt6Luna), "none")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt61Terra), "none")
        }
    }

    func testAnUnknownSavedModelFallsBackToTheDefault() {
        UserDefaults.standard.set("gone/model", forKey: AgentSize.medium.modelKey)
        defer { UserDefaults.standard.removeObject(forKey: AgentSize.medium.modelKey) }
        XCTAssertEqual(AgentSize.medium.model.id, ModelCatalog.gemini38Flash.id)
    }

    func testTerraOnMediumTasksThinksAtMedium() throws {
        try withPicks(medium: ModelCatalog.gpt61Terra) {
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt61Terra.id])
            XCTAssertEqual(AgentSize.medium.thinking, "none")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt61Terra), "medium")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt6Luna), "none")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt62Sol), "low")
            XCTAssertEqual(AgentPlanner.thinkingLabel("none", for: ModelCatalog.gpt61Terra), "medium thinking")
            let body = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt61Terra, system: "S", user: "U",
                                                                          maxTokens: 4_000, careful: false, effort: "none"))
            XCTAssertEqual(Self.gptEffort(body), "medium")
            XCTAssertEqual((body["max_tokens"] ?? body["max_completion_tokens"]) as? Int, 7_000)
        }
    }

    func testLunaOnMediumTasksThinksAtMedium() throws {
        try withPicks(medium: ModelCatalog.gpt6Luna) {
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt6Luna), "medium")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt62Sol), "low")
            XCTAssertEqual(AgentPlanner.thinkingLabel("none", for: ModelCatalog.gpt6Luna), "medium thinking")
            let body = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt6Luna, system: "S", user: "U",
                                                                          maxTokens: 4_000, careful: false, effort: "none"))
            XCTAssertEqual(Self.gptEffort(body), "medium")
            XCTAssertEqual((body["max_tokens"] ?? body["max_completion_tokens"]) as? Int, 7_000)
        }
    }

    func testMediumGeminiGoesToGoogleOnTheGeminiKey() throws {
        let savedKeys = DeveloperKeychain.testOverride
        DeveloperKeychain.testOverride = [.google: "test-gemini-key"]
        defer { DeveloperKeychain.testOverride = savedKeys }
        try withPicks {
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini38Flash), "medium")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini35FlashLite), "low")
            // A routine look thinks less.
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini38Flash, careful: false), "low")
            let quick = StubURLProtocol.json(of: try AgentPlanner.geminiRequest(model: ModelCatalog.gemini38Flash, system: "S", user: "U",
                                                                                 maxTokens: 4_000, image: nil, effort: "low", stream: false))
            XCTAssertEqual(quick["reasoning_effort"] as? String, "low")
            XCTAssertEqual(AgentPlanner.thinkingLabel("none", for: ModelCatalog.gemini38Flash), "medium thinking")
            // Google's own door with the Gemini key: Google's model name, the thinking level, the screenshot.
            let body = StubURLProtocol.json(of: try AgentPlanner.geminiRequest(model: ModelCatalog.gemini38Flash, system: "S", user: "U",
                                                                                maxTokens: 4_000, image: Data([1, 2]), effort: "none",
                                                                                stream: false))
            XCTAssertEqual(body["model"] as? String, "gemini-3.8-flash")
            XCTAssertEqual(body["reasoning_effort"] as? String, "medium")
            XCTAssertNil(body["response_format"])
            let user = (body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]]
            XCTAssertEqual(user?.last?["type"] as? String, "image_url")
            // Planning calls for Gemini models take that door while a Gemini key is saved.
            let routed = try AgentPlanner.request(model: ModelCatalog.gemini38Flash, system: "S", user: "U", effort: "none")
            XCTAssertEqual(routed.url?.host, "generativelanguage.googleapis.com")
            XCTAssertEqual(routed.value(forHTTPHeaderField: "Authorization"), "Bearer test-gemini-key")
            XCTAssertEqual(AgentPlanner.loggedModel(ModelCatalog.gemini35FlashLite), "google/gemini-3.5-flash-lite (Gemini key)")
        }
    }

    func testSolGoesToOpenAIByItsOwnName() {
        XCTAssertEqual(AgentPlanner.openAIModelID(ModelCatalog.gpt62Sol), "gpt-6.2-sol")
        XCTAssertEqual(AgentPlanner.openAIModelID(ModelCatalog.gpt61Sol), "gpt-6.1-sol")
        XCTAssertEqual(AgentPlanner.reasoningEffort(for: ModelCatalog.gpt62Sol, careful: false), "low")
        XCTAssertTrue(ModelCatalog.all.contains { $0.id == "openai/gpt-6.2-sol" })
        XCTAssertTrue(AgentPlanner.loggedModel(ModelCatalog.gpt62Sol).hasPrefix("openai/gpt-6.2-sol"))
    }

    func testJevPicksLightOrMediumWhileHardIsOff() async {
        UserDefaults.standard.set(false, forKey: AgentSize.hardKey)
        defer { UserDefaults.standard.removeObject(forKey: AgentSize.hardKey) }
        XCTAssertFalse(AgentSizer.mediumOnly)
        // Whatever Jev says (or no answer), a task is never hard while hard tasks are off.
        let sizing = await AgentSizer.size(for: "compare prices on five sites and make a table")
        XCTAssertNotEqual(sizing.size, .hard)
    }

    func testJevsSizeIsUsedAsGivenEvenWhenUnsure() {
        XCTAssertEqual(AgentSizer.parse(reply("small", 0.9))?.size, .small)
        XCTAssertEqual(AgentSizer.parse(reply("small", 0.4))?.size, .small)
        XCTAssertEqual(AgentSizer.parse(reply("small", 0.64))?.logLabel, "small (Jev 64%)")
        XCTAssertEqual(AgentSizer.parse(reply("hard", 0.3))?.size, .hard)
        XCTAssertEqual(AgentSizing(size: .medium, source: "default (no answer)").logLabel, "medium (default (no answer))")
        XCTAssertNil(AgentSizer.parse(reply("huge", 0.9)))
        XCTAssertNil(AgentSizer.parse(Data("nope".utf8)))
    }

    func testOfficeAppsNeverGetTheSmallModel() {
        let small = AgentSizing(size: .small, source: "Jev", probability: 0.8)
        let inExcel = small.raised(inApp: "com.microsoft.Excel")
        XCTAssertEqual(inExcel.size, .medium)
        XCTAssertEqual(inExcel.logLabel, "medium (Jev 80%, raised for the app)")
        XCTAssertEqual(small.raised(inApp: "com.apple.iWork.Numbers").size, .medium)
        XCTAssertEqual(small.raised(inApp: "com.apple.Safari"), small, "other apps keep Jev's size")
        XCTAssertEqual(small.raised(inApp: nil), small)
        let hard = AgentSizing(size: .hard, source: "Jev", probability: 0.7)
        XCTAssertEqual(hard.raised(inApp: "com.microsoft.Excel"), hard, "never lowered")
        XCTAssertTrue(AgentSize.criteria["hard"]?.contains("Excel") == true)
    }

    func testJevIsAskedAboutHardOnlyWhileHardTasksAreOn() {
        func sizes() -> [String]? {
            let body = AgentSizer.body(text: "send a mail to myself")
            XCTAssertEqual(body["model"] as? String, ModelCatalog.jev.id)
            let size = (body["questions"] as? [String: Any])?["size"] as? [String: Any]
            return (size?["criteria"] as? [String: String])?.keys.sorted()
        }
        withPicks(hardOn: true) { XCTAssertEqual(sizes(), ["hard", "medium", "small"]) }
        withPicks(hardOn: false) { XCTAssertEqual(sizes(), ["medium", "small"]) }
    }

    func testTheModelNoteNamesModelAndSize() {
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.haiku55, size: .small, backup: false), "Haiku 5.5 · small task · no thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gemini35FlashLite, size: .small, backup: false),
                       "Gemini 3.5 Flash Lite · small task · low thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt61Terra, size: .small, backup: true),
                       "GPT-6.1 Terra · small task · no thinking (stepped up)")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt61Sol, size: .medium, backup: false),
                       "GPT-6.1 Sol · medium task · low thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt62Sol, size: .medium, backup: false),
                       "GPT-6.2 Sol · medium task · low thinking")
    }

    func testMediumThinkingIsSentToEveryProvider() throws {
        let terra = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt61Terra, system: "S", user: "U",
                                                                       effort: "medium"))
        XCTAssertEqual(Self.gptEffort(terra), "medium")
        let sonnet = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.sonnet55, system: "S", user: "U",
                                                                        careful: false, effort: "medium"))
        XCTAssertEqual((sonnet["output_config"] as? [String: Any])?["effort"] as? String, "medium")
    }

    func testNoThinkingIsSentToEveryProvider() throws {
        func body(_ model: ModelChoice) throws -> [String: Any] {
            StubURLProtocol.json(of: try AgentPlanner.request(model: model, system: "S", user: "U", effort: "none"))
        }
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt61Terra)), "none")
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt61Sol)), "low")
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt62Sol)), "low")
        let haiku = try body(ModelCatalog.haiku55)
        XCTAssertEqual((haiku["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertEqual((haiku["output_config"] as? [String: Any])?["effort"] as? String, "low")
        let sonnet = try body(ModelCatalog.sonnet55)
        XCTAssertEqual((sonnet["thinking"] as? [String: Any])?["type"] as? String, "between_tools")
    }

    /// OpenRouter's `reasoning.effort`, or OpenAI's own `reasoning_effort` when the OpenAI key is saved.
    static func gptEffort(_ body: [String: Any]) -> String? {
        (body["reasoning"] as? [String: Any])?["effort"] as? String ?? body["reasoning_effort"] as? String
    }
}
#endif

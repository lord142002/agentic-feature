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

    /// 23 Dec (asked for): the agent's models are fixed in dev mode, so none is changed by mistake.
    func testTheAgentModelsAreLocked() throws {
        try XCTSkipIf(!AgentSize.locked, "the pickers are unlocked")
        let defaults = UserDefaults.standard
        let helpKeys = [AgentHelp.key, AgentHelp.modelKey, AgentHelp.backupKey]
        let saved = helpKeys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(helpKeys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: AgentHelp.key)
        defaults.set(ModelCatalog.kimiK3.id, forKey: AgentHelp.modelKey)
        defaults.set(ModelCatalog.gemini4Neon.id, forKey: AgentHelp.backupKey)
        // Whatever is saved: Jev on, light Haiku 5.5, medium GPT-6.1 Terra (no backup), help Sonnet 5.6, its backup GPT-6.2 Sol.
        withPicks(light: ModelCatalog.gpt6Luna, medium: ModelCatalog.sonnet55, hard: ModelCatalog.gpt61Sol, hardOn: true) {
            XCTAssertTrue(AgentSize.isOn)
            XCTAssertTrue(AgentHelp.isOn)
            XCTAssertEqual(AgentSize.small.models.map(\.id), [ModelCatalog.haiku55.id])
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt61Terra.id])
            XCTAssertEqual(AgentHelp.model.id, ModelCatalog.sonnet56.id)
            XCTAssertEqual(AgentHelp.backup.id, ModelCatalog.gpt62Sol.id)
            // Hard tasks are off even when saved on: hard runs on the medium model.
            XCTAssertFalse(AgentSize.hardIsOn)
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.gpt61Terra.id])
            XCTAssertEqual(AgentSize.medium.larger, .medium)
            XCTAssertEqual(AgentSize.planners.map(\.id), [ModelCatalog.haiku55.id, ModelCatalog.gpt61Terra.id,
                                                          ModelCatalog.sonnet56.id, ModelCatalog.gpt62Sol.id])
            // Haiku on light tasks answers with no thinking; Terra on medium tasks thinks at medium.
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.haiku55), "none")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt61Terra), "medium")
            XCTAssertEqual(AgentSize.allCases.map(\.thinking), ["none", "none", "none"])
        }
    }

    /// 22 Dec: unlocked with Hard tasks on. Old picks saved before the lock are cleared once, so the models
    /// stay as tested until changed; what is changed afterwards stays.
    func testUnlockingStartsFromTheTestedModelsWithHardTasksOn() throws {
        try XCTSkipIf(AgentSize.locked, "the models are locked")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AgentSizingTests.unlock"))
        defaults.removePersistentDomain(forName: "AgentSizingTests.unlock")
        defer { defaults.removePersistentDomain(forName: "AgentSizingTests.unlock") }
        defaults.set(ModelCatalog.gpt6Luna.id, forKey: AgentSize.small.modelKey)
        defaults.set(false, forKey: AgentSize.hardKey)
        defaults.set(false, forKey: AgentSize.enabledKey)
        AgentSize.startUnlockedOnce(defaults)
        XCTAssertNil(defaults.object(forKey: AgentSize.small.modelKey), "an old pick is cleared")
        XCTAssertTrue(defaults.bool(forKey: AgentSize.hardKey))
        XCTAssertTrue(defaults.bool(forKey: AgentSize.enabledKey))
        defaults.set(false, forKey: AgentSize.hardKey)
        AgentSize.startUnlockedOnce(defaults)
        XCTAssertFalse(defaults.bool(forKey: AgentSize.hardKey), "only once: a later choice stays")
        XCTAssertEqual(AgentSize.small.defaultModel.id, ModelCatalog.haiku55.id)
        XCTAssertEqual(AgentSize.medium.defaultModel.id, ModelCatalog.gpt61Terra.id)
        // With nothing saved, every size has its tested model; hard tasks are off since 23 Dec (the help comes instead).
        withPicks {
            UserDefaults.standard.removeObject(forKey: AgentSize.hardKey)
            XCTAssertFalse(AgentSize.hardIsOn)
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.gpt61Terra.id])
        }
    }

    func testEachSizeTakesTheModelPickedForIt() throws {
        try XCTSkipIf(AgentSize.locked, "the models are locked")
        withPicks(light: ModelCatalog.haiku55, medium: ModelCatalog.gpt6Luna, hard: ModelCatalog.sonnet55) {
            XCTAssertEqual(AgentSize.small.models.map(\.id), [ModelCatalog.haiku55.id])
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt6Luna.id])
            XCTAssertEqual(AgentSize.hard.models.map(\.id), [ModelCatalog.gpt6Luna.id])
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gpt6Luna), "medium")
        }
    }

    func testTerraOnMediumTasksThinksAtMedium() throws {
        // Terra is the medium model whether the pickers are locked or not (the default since 23 Dec).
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
        try XCTSkipIf(AgentSize.locked, "the models are locked")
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
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini38Flash), "low")
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini35FlashLite), "low")
            // A routine look thinks less.
            XCTAssertEqual(AgentPlanner.effort("none", for: ModelCatalog.gemini38Flash, careful: false), "low")
            let quick = StubURLProtocol.json(of: try AgentPlanner.geminiRequest(model: ModelCatalog.gemini38Flash, system: "S", user: "U",
                                                                                 maxTokens: 4_000, image: nil, effort: "low", stream: false))
            XCTAssertEqual(quick["reasoning_effort"] as? String, "low")
            XCTAssertEqual(AgentPlanner.thinkingLabel("none", for: ModelCatalog.gemini38Flash), "low thinking")
            // Google's own door with the Gemini key: Google's model name, the thinking level, the screenshot.
            let body = StubURLProtocol.json(of: try AgentPlanner.geminiRequest(model: ModelCatalog.gemini38Flash, system: "S", user: "U",
                                                                                maxTokens: 4_000, image: Data([1, 2]), effort: "none",
                                                                                stream: false))
            XCTAssertEqual(body["model"] as? String, "gemini-3.8-flash")
            XCTAssertEqual(body["reasoning_effort"] as? String, "low")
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

    /// Hard tasks are off since 23 Dec: Jev chooses light or medium, whatever was saved.
    func testJevIsNeverAskedAboutHard() {
        func sizes() -> [String]? {
            let body = AgentSizer.body(text: "send a mail to myself")
            XCTAssertEqual(body["model"] as? String, ModelCatalog.jev.id)
            let size = (body["questions"] as? [String: Any])?["size"] as? [String: Any]
            return (size?["criteria"] as? [String: String])?.keys.sorted()
        }
        withPicks(hardOn: true) { XCTAssertEqual(sizes(), ["medium", "small"]) }
        withPicks(hardOn: false) { XCTAssertEqual(sizes(), ["medium", "small"]) }
    }

    func testTheModelNoteNamesModelAndSize() {
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.haiku55, size: .small, backup: false), "Haiku 5.5 · small task · no thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gemini35FlashLite, size: .small, backup: false),
                       "Gemini 3.5 Flash Lite · small task · low thinking")
        // A light task moved up to Terra: Terra thinks as it does on medium tasks (it is the medium model since 23 Dec).
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt61Terra, size: .small, backup: true),
                       "GPT-6.1 Terra · small task · \(AgentSize.mediumUsesTerra ? "medium" : "no") thinking (stepped up)")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt61Sol, size: .medium, backup: false),
                       "GPT-6.1 Sol · medium task · low thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt62Sol, size: .medium, backup: false),
                       "GPT-6.2 Sol · medium task · low thinking")
    }

    func testAStuckAgentThinksAtMediumOnEveryModel() {
        XCTAssertEqual(AgentSize.stuckThinking, "medium")
        XCTAssertEqual(AgentSize.afterStuckThinking, "low", "once unstuck: low, not back to the size's own")
        // Every model takes medium as sent, and the notch says so.
        for model in [ModelCatalog.gpt6Luna, ModelCatalog.gemini38Flash, ModelCatalog.gpt62Sol, ModelCatalog.sonnet55] {
            XCTAssertEqual(AgentPlanner.effort(AgentSize.stuckThinking, for: model), "medium", model.name)
        }
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gemini38Flash, size: .medium, backup: false, effort: AgentSize.stuckThinking),
                       "Gemini 3.8 Flash · medium task · medium thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt6Luna, size: .small, backup: false, effort: AgentSize.stuckThinking),
                       "GPT-6 Luna · small task · medium thinking")
        for model in [ModelCatalog.gpt6Luna, ModelCatalog.gemini38Flash, ModelCatalog.gpt62Sol, ModelCatalog.sonnet55] {
            XCTAssertEqual(AgentPlanner.effort(AgentSize.afterStuckThinking, for: model), "low", model.name)
        }
        // Once unstuck, never below the model's usual level (23 Dec: Terra on medium tasks went down to low).
        XCTAssertEqual(AgentPlanner.higher("low", "medium"), "medium")
        XCTAssertEqual(AgentPlanner.higher("high", "medium"), "high")
        XCTAssertEqual(AgentPlanner.atLeastUsual(AgentSize.afterStuckThinking, for: ModelCatalog.haiku55), "low")
        XCTAssertEqual(AgentPlanner.atLeastUsual(AgentSize.afterStuckThinking, for: nil), "low")
        if AgentSize.mediumUsesTerra {
            XCTAssertEqual(AgentPlanner.atLeastUsual(AgentSize.afterStuckThinking, for: ModelCatalog.gpt61Terra), "medium")
        }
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
        // Terra as the medium model thinks at medium (`terraThinking`); anywhere else it can turn thinking off.
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt61Terra)), AgentSize.mediumUsesTerra ? "medium" : "none")
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt61Sol)), "low")
        XCTAssertEqual(Self.gptEffort(try body(ModelCatalog.gpt62Sol)), "low")
        let haiku = try body(ModelCatalog.haiku55)
        XCTAssertEqual((haiku["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertEqual((haiku["output_config"] as? [String: Any])?["effort"] as? String, "low")
        let sonnet = try body(ModelCatalog.sonnet55)
        XCTAssertEqual((sonnet["thinking"] as? [String: Any])?["type"] as? String, "between_tools")
        // Sonnet 5.6 can't turn thinking off: no thinking field, the least level, and Anthropic's refusal fallback.
        let sonnet56 = try body(ModelCatalog.sonnet56)
        XCTAssertNil(sonnet56["thinking"])
        XCTAssertNil(sonnet56["temperature"])
        XCTAssertEqual((sonnet56["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(sonnet56["fallbacks"] as? String, "default")
        XCTAssertNil(sonnet["fallbacks"], "only Sonnet 5.6")
    }

    func testSonnet56HelpsAtMediumWithItsRefusalFallback() throws {
        let request = try AgentPlanner.request(model: ModelCatalog.sonnet56, system: "S", user: "U", effort: AgentHelp.thinking)
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let body = StubURLProtocol.json(of: request)
        XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-6")
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertNil(body["thinking"])
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        let haiku = try AgentPlanner.request(model: ModelCatalog.haiku55, system: "S", user: "U", effort: "none")
        XCTAssertNil(haiku.value(forHTTPHeaderField: "anthropic-beta"), "Haiku 5.5 has no server-side fallback")
        XCTAssertNil(StubURLProtocol.json(of: haiku)["fallbacks"])
        XCTAssertTrue(ModelCatalog.all.contains { $0.id == "claude-sonnet-5-6" })
        XCTAssertEqual(AgentPlanner.thinkingLabel("none", for: ModelCatalog.sonnet56), "low thinking")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.sonnet56, size: .medium, backup: false, effort: AgentHelp.thinking,
                                        helping: true), "Sonnet 5.6 · medium task · medium thinking (helping)")
    }

    /// Claude's cache tokens are counted apart from `input_tokens`: a look's cost has them at their own prices.
    func testAClaudeLooksCostCountsItsCache() throws {
        // 3,000 new tokens, 20,000 read from the cache, 600 out, on Sonnet 5.6 ($2 / $10, cache reads 0.05×).
        let cached = try XCTUnwrap(AgentPlanner.anthropicUsage(ModelCatalog.sonnet56, input: 3_000, output: 600,
                                                               fields: ["cache_read_input_tokens": 20_000]))
        XCTAssertEqual(cached.input, 23_000)
        XCTAssertEqual(try XCTUnwrap(cached.cost), (3_000 + 20_000 * 0.05) * 2 / 1e6 + 600 * 10 / 1e6, accuracy: 1e-12)
        // The first look writes the cache: 1.25× for those tokens.
        let first = try XCTUnwrap(AgentPlanner.anthropicUsage(ModelCatalog.sonnet56, input: 500, output: 600,
                                                              fields: ["cache_creation_input_tokens": 22_500]))
        XCTAssertEqual(try XCTUnwrap(first.cost), (500 + 22_500 * 1.25) * 2 / 1e6 + 600 * 10 / 1e6, accuracy: 1e-12)
        // Haiku 5.5 reads at 0.1×.
        XCTAssertEqual(ModelCatalog.anthropicCacheReadShare(ModelCatalog.haiku55.id), 0.1)
        XCTAssertEqual(ModelCatalog.anthropicCacheReadShare(ModelCatalog.sonnet56.id), 0.05)
        XCTAssertNil(AgentPlanner.anthropicUsage(ModelCatalog.sonnet56, input: nil, output: nil, fields: [:]))
    }

    /// OpenRouter's `reasoning.effort`, or OpenAI's own `reasoning_effort` when the OpenAI key is saved.
    static func gptEffort(_ body: [String: Any]) -> String? {
        (body["reasoning"] as? [String: Any])?["effort"] as? String ?? body["reasoning_effort"] as? String
    }

    func testMediumOffersGemini4AndNotGemini38Flash() throws {
        try XCTSkipIf(AgentSize.locked, "the models are locked")
        let medium = AgentSize.medium.choices.map(\.id)
        XCTAssertFalse(medium.contains(ModelCatalog.gemini38Flash.id))
        XCTAssertTrue(medium.contains(ModelCatalog.gemini4Neon.id))
        XCTAssertTrue(medium.contains(ModelCatalog.gemini4Hydrogen.id))
        for size in AgentSize.allCases { XCTAssertTrue(size.choices.map(\.id).contains(ModelCatalog.geminiHelium.id), "\(size)") }
        XCTAssertTrue(ModelCatalog.all.contains { $0.id == "google/gemini-helium" })
        XCTAssertTrue(AgentPlanner.geminiThinks.contains(ModelCatalog.geminiHelium.id))
        XCTAssertTrue(AgentSize.small.choices.map(\.id).contains(ModelCatalog.gemini38Flash.id), "light and hard keep it")
        XCTAssertEqual(AgentSize.medium.defaultModel.id, ModelCatalog.gpt61Terra.id)
        // Gemini 3.8 Flash saved for medium before: medium runs on the default instead.
        withPicks(medium: ModelCatalog.gemini38Flash) {
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt61Terra.id])
        }
        withPicks(medium: ModelCatalog.gemini4Hydrogen) {
            XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gemini4Hydrogen.id])
        }
    }

    func testGemini4GoesThroughOpenRouterOnly() throws {
        let savedKeys = DeveloperKeychain.testOverride
        defer { DeveloperKeychain.testOverride = savedKeys }
        // Every Google key saved too: Gemini 4 still goes through OpenRouter; other Gemini models go to Google.
        DeveloperKeychain.testOverride = [.openrouter: "test-openrouter-key", .google: "test-gemini-key", .vertex: "test-vertex-key"]
        for model in [ModelCatalog.gemini4Neon, ModelCatalog.gemini4Hydrogen, ModelCatalog.geminiHelium] {
            XCTAssertFalse(AgentPlanner.viaGemini(model), model.name)
            XCTAssertFalse(AgentPlanner.viaVertex(model), model.name)
            XCTAssertEqual(AgentPlanner.keySlot(model), .openrouter, model.name)
        }
        XCTAssertTrue(AgentPlanner.viaVertex(ModelCatalog.gemini38Flash), "other Gemini models keep Vertex when saved")
        let request = try AgentPlanner.request(model: ModelCatalog.gemini4Hydrogen, system: "S", user: "U", effort: "none")
        XCTAssertEqual(request.url?.host, "openrouter.ai")
        XCTAssertNil(request.url?.query)
        let body = StubURLProtocol.json(of: request)
        XCTAssertEqual(body["model"] as? String, "google/gemini-4-hydrogen")
        XCTAssertEqual((body["reasoning"] as? [String: Any])?["effort"] as? String, "low", "Gemini thinks at low at the least")
        XCTAssertEqual((body["response_format"] as? [String: Any])?["type"] as? String, "json_object",
                       "Gemini 4 is asked for a plain JSON object, so it writes its plan out (no schema)")
        XCTAssertNil((body["response_format"] as? [String: Any])?["json_schema"])
    }

}
#endif

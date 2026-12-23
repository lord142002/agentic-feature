#if BIBBLES_DEVELOPER
import Foundation

/// Who serves a model in Local mode (which developer key it needs).
enum ModelProvider: String {
    case openrouter, anthropic

    var keySlot: DeveloperKeySlot {
        switch self {
        case .openrouter: return .openrouter
        case .anthropic: return .anthropic
        }
    }
}

/// One pinned model ID and its price (US dollars per million tokens).
struct ModelChoice: Identifiable, Equatable {
    let id: String
    let provider: ModelProvider
    let name: String
    let inputPerMillion: Double
    let outputPerMillion: Double
    /// Whether the provider accepts `temperature` for this model.
    var acceptsTemperature = true
}

/// What a model is used for. Developer builds only; customers never see model names.
enum ModelFeature: String, CaseIterable, Identifiable {
    case light, deep, router, agentPlanner, agentBackup, screenAgent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "Light"
        case .deep: return "Deep"
        case .router: return "Router"
        case .agentPlanner: return "Agent planner"
        case .agentBackup: return "Agent backup"
        case .screenAgent: return "Screen agent"
        }
    }
}

/// Feature → model for Local mode, plus the price table for cost estimates.
/// IDs and prices verified live on 2026-10-29 (docs/MODELS.md). Pinned IDs
/// only: never a `latest` alias.
enum ModelCatalog {
    static let verifiedOn = "2026-10-29"

    // MARK: Pinned models

    static let deepSeekFlash = ModelChoice(id: "deepseek/deepseek-v4.1-flash", provider: .openrouter,
                                           name: "DeepSeek V4.1 Flash", inputPerMillion: 0.045, outputPerMillion: 0.50)
    static let haiku45 = ModelChoice(id: "claude-haiku-4-5-20251001", provider: .anthropic,
                                     name: "Haiku 4.5", inputPerMillion: 1.00, outputPerMillion: 5.00)
    static let haiku55 = ModelChoice(id: "claude-haiku-5-5", provider: .anthropic,
                                     name: "Haiku 5.5", inputPerMillion: 0.10, outputPerMillion: 0.50,
                                     acceptsTemperature: false)
    static let sonnet55 = ModelChoice(id: "claude-sonnet-5-5", provider: .anthropic,
                                      name: "Sonnet 5.5", inputPerMillion: 2.00, outputPerMillion: 10.00,
                                      acceptsTemperature: false)
    /// Sonnet 5.5's successor at the same price (out 21 Dec): the helper for a stuck part of an agent task. Its thinking
    /// can't be turned off (no "disabled", no "between_tools"): "low" is the least, and its default is "medium".
    static let sonnet56 = ModelChoice(id: "claude-sonnet-5-6", provider: .anthropic,
                                      name: "Sonnet 5.6", inputPerMillion: 2.00, outputPerMillion: 10.00,
                                      acceptsTemperature: false)
    static let gpt5Mini = ModelChoice(id: "openai/gpt-5-mini", provider: .openrouter,
                                      name: "GPT-5 mini", inputPerMillion: 0.25, outputPerMillion: 2.00,
                                      acceptsTemperature: false)
    /// TypeSafe's Jev on OpenRouter (router option, Local mode only): a decision model,
    /// not a chat model. It picks the route itself in one call (OpenRouter's Decisions API).
    /// Billed on input only. Pinned release; `~typesafe/jev-latest` is an alias.
    static let jev = ModelChoice(id: "typesafe/jev-1.14", provider: .openrouter,
                                 name: "Jev 1.14 (TypeSafe)", inputPerMillion: 0.042, outputPerMillion: 0,
                                 acceptsTemperature: false)
    /// TypeSafe's Jev Router on OpenRouter (router option, Local mode only): Jev picks
    /// a model for each request; the price is that model's (-1 = variable, from the reply).
    static let jevRouter = ModelChoice(id: "typesafe/jev-router", provider: .openrouter,
                                       name: "Jev Router (TypeSafe)", inputPerMillion: -1, outputPerMillion: -1,
                                       acceptsTemperature: false)
    /// Medium-size agent tasks (OpenRouter): between Haiku 5.5 and Sonnet 5.5 in price; takes screenshots and strict JSON.
    static let gpt61Terra = ModelChoice(id: "openai/gpt-6.1-terra", provider: .openrouter,
                                        name: "GPT-6.1 Terra", inputPerMillion: 1.00, outputPerMillion: 5.00,
                                        acceptsTemperature: false)
    /// Medium-task option (OpenRouter): the cheapest and quickest GPT-6; takes screenshots and strict JSON,
    /// and can answer with no thinking.
    static let gpt6Luna = ModelChoice(id: "openai/gpt-6-luna", provider: .openrouter,
                                      name: "GPT-6 Luna", inputPerMillion: 0.10, outputPerMillion: 0.50,
                                      acceptsTemperature: false)
    /// Deep task option (OpenRouter): same price as Sonnet 5.5; thinks by default, no temperature.
    static let gpt61Sol = ModelChoice(id: "openai/gpt-6.1-sol", provider: .openrouter,
                                      name: "GPT-6.1 Sol", inputPerMillion: 2.00, outputPerMillion: 10.00,
                                      acceptsTemperature: false)
    /// Medium agent tasks: GPT-6.1 Sol's successor at the same price. It can't turn thinking off
    /// (OpenRouter lists its reasoning as mandatory): "low" is the least.
    static let gpt62Sol = ModelChoice(id: "openai/gpt-6.2-sol", provider: .openrouter,
                                      name: "GPT-6.2 Sol", inputPerMillion: 2.00, outputPerMillion: 10.00,
                                      acceptsTemperature: false)
    /// Moonshot's Kimi K3 (OpenRouter): a strong open-weight computer-use model (sees screenshots).
    /// Many hosts at different prices ($0.15-4.50 / M input); this is OpenRouter's listed price,
    /// and the cost log uses OpenRouter's own cost for each call instead.
    static let kimiK3 = ModelChoice(id: "moonshotai/kimi-k3", provider: .openrouter,
                                    name: "Kimi K3", inputPerMillion: 1.50, outputPerMillion: 7.50)
    static let gemini38Flash = ModelChoice(id: "google/gemini-3.8-flash", provider: .openrouter,
                                           name: "Gemini 3.8 Flash", inputPerMillion: 0.825, outputPerMillion: 4.125)
    /// Gemini 4 (asked for, 21 Dec): Neon "fast, mid-priced", Hydrogen "high-efficiency, lower latency". Both see
    /// screenshots. Prices are OpenRouter's list prices (21 Dec); the calls go through OpenRouter only (`openRouterOnly`).
    static let gemini4Neon = ModelChoice(id: "google/gemini-4-neon", provider: .openrouter,
                                         name: "Gemini 4 Neon", inputPerMillion: 3.00, outputPerMillion: 15.00)
    static let gemini4Hydrogen = ModelChoice(id: "google/gemini-4-hydrogen", provider: .openrouter,
                                             name: "Gemini 4 Hydrogen", inputPerMillion: 1.50, outputPerMillion: 7.50)
    /// Gemini Helium (asked for, 22 Dec): Hydrogen's successor (out 18 Dec), sees screenshots. OpenRouter's list price
    /// (22 Dec), cache reads $0.075 / M; through OpenRouter only, like Gemini 4.
    static let geminiHelium = ModelChoice(id: "google/gemini-helium", provider: .openrouter,
                                          name: "Gemini Helium", inputPerMillion: 1.50, outputPerMillion: 7.50)
    /// Google models that go through OpenRouter on the OpenRouter key only, never Google straight (asked for, 21 Dec:
    /// on Vertex, Neon needs a paid billing account (403) and Hydrogen had no quota (429); the AI Studio credits ran out).
    static let openRouterOnly: Set<String> = [gemini4Neon.id, gemini4Hydrogen.id, geminiHelium.id]

    /// Speech (OpenRouter), and Deepgram as the speech-to-text backup.
    static let speechToText = "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b"
    /// OpenRouter lists this per second of audio.
    static let speechToTextPerSecond = 0.00000333
    static let textToSpeech = OpenRouterSpeech.model
    static let textToSpeechInputPerMillion = 0.50
    static let textToSpeechOutputPerMillion = 6.00
    static let deepgramModel = "nova-3"

    /// Small agent tasks: Google's cheapest quick model, on the Gemini key when one is saved (else OpenRouter).
    /// The price is an estimate: check it against Google's price list.
    static let gemini35FlashLite = ModelChoice(id: "google/gemini-3.5-flash-lite", provider: .openrouter,
                                               name: "Gemini 3.5 Flash Lite", inputPerMillion: 0.10, outputPerMillion: 0.40)
    static let all: [ModelChoice] = [deepSeekFlash, haiku45, haiku55, sonnet55, sonnet56, gpt5Mini, gemini38Flash, gemini4Neon, gemini4Hydrogen, geminiHelium, gemini35FlashLite, jev, gpt61Sol, gpt62Sol, gpt61Terra, gpt6Luna, kimiK3]

    // MARK: Choices

    static func choices(for feature: ModelFeature) -> [ModelChoice] {
        switch feature {
        case .light: return [deepSeekFlash]
        case .deep: return [sonnet55, gpt61Sol]
        case .router: return [haiku45, jev, jevRouter]
        case .agentPlanner: return [gpt5Mini, haiku55, gemini38Flash, haiku45, sonnet55]
        case .agentBackup: return [haiku45, haiku55]
        // GPT-5 mini: cheapest reliable screen planner in testing (2026-10-29).
        case .screenAgent: return [gpt5Mini, gemini38Flash, haiku55, sonnet55, kimiK3]
        }
    }

    static func defaultChoice(for feature: ModelFeature) -> ModelChoice {
        choices(for: feature)[0]
    }

    static func defaultsKey(for feature: ModelFeature) -> String { "bibbles.dev.model." + feature.rawValue }

    /// The picked model (model choices are not secrets, so UserDefaults is fine;
    /// keys never go there). An unknown saved ID falls back to the default.
    static func selected(_ feature: ModelFeature, defaults: UserDefaults = .standard) -> ModelChoice {
        let saved = defaults.string(forKey: defaultsKey(for: feature))
        return choices(for: feature).first { $0.id == saved } ?? defaultChoice(for: feature)
    }

    static func select(_ choice: ModelChoice, for feature: ModelFeature, defaults: UserDefaults = .standard) {
        guard choices(for: feature).contains(choice) else { return }
        defaults.set(choice.id, forKey: defaultsKey(for: feature))
    }

    // MARK: Prices

    static func choice(id: String) -> ModelChoice? {
        all.first { $0.id == id }
    }

    /// Estimated US dollars for one request; nil for an unknown model.
    static func estimatedCost(model: String, inputTokens: Int?, outputTokens: Int?) -> Double? {
        guard let choice = choice(id: model) else { return nil }
        return (Double(inputTokens ?? 0) * choice.inputPerMillion + Double(outputTokens ?? 0) * choice.outputPerMillion)
            / 1_000_000
    }

    /// OpenAI's cache prices (its pricing page, 22 Dec): a token read from the cache costs 0.05× the input price on
    /// GPT-6.1 and 6.2, 0.1× on the other GPT-6 models; a token written to it (kept 30 minutes) 1.25×.
    static func openAICacheReadShare(_ model: String) -> Double {
        model.hasPrefix("openai/gpt-6.1") || model.hasPrefix("openai/gpt-6.2") ? 0.05 : 0.1
    }

    static let openAICacheWriteShare = 1.25

    /// A call on OpenAI's own door, which reports no price: `inputTokens` counts every input token, the ones read from
    /// and written to the cache too (22 Dec: priced all in full, the cost table showed $0.183 for a task OpenAI billed
    /// about $0.09).
    static func estimatedOpenAICost(model: String, inputTokens: Int?, outputTokens: Int?,
                                    cachedTokens: Double, writtenTokens: Double) -> Double? {
        guard let choice = choice(id: model) else { return nil }
        let all = Double(inputTokens ?? 0)
        let read = min(max(cachedTokens, 0), all)
        let written = min(max(writtenTokens, 0), all - read)
        let input = (all - read - written) + read * openAICacheReadShare(model) + written * openAICacheWriteShare
        return (input * choice.inputPerMillion + Double(outputTokens ?? 0) * choice.outputPerMillion) / 1_000_000
    }

    /// Anthropic's cache prices: a token read from the cache costs 0.05× the input price on Sonnet 5.5 and 5.6
    /// ($0.10 / M), 0.1× on the others in this catalog (Haiku 5.5: $0.01 / M); a token written to it (kept 5 minutes) 1.25×.
    static func anthropicCacheReadShare(_ model: String) -> Double {
        [sonnet55.id, sonnet56.id].contains(model) ? 0.05 : 0.1
    }

    static let anthropicCacheWriteShare = 1.25

    /// A call to Anthropic: its `input_tokens` leaves out the tokens read from the cache and written to it, which are
    /// counted apart and priced at their own shares. Before 23 Dec the planner's estimate priced `input_tokens` alone,
    /// so a Claude look's cache was never in its cost.
    static func estimatedAnthropicCost(model: String, uncached: Int, read: Int, written: Int, outputTokens: Int?) -> Double? {
        guard let choice = choice(id: model) else { return nil }
        let input = Double(uncached) + Double(read) * anthropicCacheReadShare(model) + Double(written) * anthropicCacheWriteShare
        return (input * choice.inputPerMillion + Double(outputTokens ?? 0) * choice.outputPerMillion) / 1_000_000
    }

    static func formatted(_ cost: Double?) -> String {
        guard let cost else { return "—" }
        return cost < 0.01 ? String(format: "$%.5f", cost) : String(format: "$%.3f", cost)
    }
}
#endif

#if BIBBLES_DEVELOPER
import Foundation

/// How big an agent task is. Jev decides it from the request before planning,
/// and the size picks the planner model. No size thinks: a look at the screen needs a quick answer.
enum AgentSize: String, CaseIterable, Codable {
    case small, medium, hard

    /// Thinking level: "none" for every agent task (screen, apps, connected apps): each look waits on
    /// the answer, and thinking made each one seconds slower. A model that can't stop thinking
    /// (GPT-6.2 and 6.1 Sol) thinks as little as it can ("low"), and GPT-6.1 Terra, GPT-6 Luna or Gemini 3.8
    /// Flash picked for medium or hard tasks thinks at "medium": see `AgentPlanner.effort(_:for:)`.
    var thinking: String { "none" }

    // MARK: Models (Settings → Developer → Agent models)

    /// The models a size can be given in Settings → Developer: all see screenshots and answer in JSON.
    static let pickable: [ModelChoice] = [ModelCatalog.gemini35FlashLite, ModelCatalog.gemini38Flash, ModelCatalog.gemini4Hydrogen,
                                          ModelCatalog.geminiHelium, ModelCatalog.gemini4Neon, ModelCatalog.haiku55,
                                          ModelCatalog.gpt6Luna, ModelCatalog.gpt61Terra, ModelCatalog.kimiK3,
                                          ModelCatalog.gpt62Sol, ModelCatalog.gpt61Sol, ModelCatalog.sonnet55,
                                          ModelCatalog.sonnet56]

    /// This size's picker: medium has no Gemini 3.8 Flash (asked for, 21 Dec).
    var choices: [ModelChoice] {
        self == .medium ? AgentSize.pickable.filter { $0.id != ModelCatalog.gemini38Flash.id } : AgentSize.pickable
    }

    /// Where this size's model is saved.
    var modelKey: String { "bibbles.dev.agentModel." + rawValue }

    /// True (asked for, 23 Dec): the agent's models are fixed in dev mode, so none is changed by mistake (22 Dec: a
    /// run went on GPT-6.2 Sol because its picker had been changed). Jev on, light Haiku 5.5, medium GPT-6.1 Terra, and
    /// where a task gets stuck Sonnet 5.6 helps, with GPT-6.2 Sol as its backup (`AgentHelp`). Settings → Developer →
    /// Models shows them and can't change them, and the older agent pickers there (Agent planner, Agent backup, Screen
    /// agent) are hidden: agent tasks never use them while Jev is on. False: all of them can be changed again.
    static let locked = true

    /// The models while locked, and until one is picked when not: light Haiku 5.5, medium GPT-6.1 Terra (23 Dec: about
    /// half Sonnet's price a look and faster, with Sonnet 5.6 helping where it gets stuck), hard Sonnet 5.5 (used only
    /// while hard tasks are on, which they no longer are).
    var defaultModel: ModelChoice {
        switch self {
        case .small: return ModelCatalog.haiku55
        case .medium: return ModelCatalog.gpt61Terra
        case .hard: return ModelCatalog.sonnet55
        }
    }

    /// The planner for this size: the one picked in Settings → Developer, else the default.
    var model: ModelChoice {
        if AgentSize.locked { return defaultModel }
        let id = UserDefaults.standard.string(forKey: modelKey)
        return choices.first { $0.id == id } ?? defaultModel
    }

    /// Hard tasks are off since 23 Dec (asked for): Jev chooses light or medium, and a task it calls hard runs as medium.
    /// Where a task gets stuck, the help model plans those looks instead (`AgentHelp`, Settings → Developer → Help when
    /// stuck): a stronger model on the looks that need it, rather than on a whole task Jev guessed was hard.
    /// The old switch's key is kept only so `startUnlockedOnce` still runs as before.
    static let hardKey = "bibbles.dev.agentHardTasks"
    static var hardIsOn: Bool { false }

    /// Unlocked on 22 Dec with Hard tasks on. Once, on the first launch after that: model picks saved before the lock
    /// are cleared, so nothing changes quietly (Haiku 5.5, Gemini 4 Hydrogen, Sonnet 5.5 for hard), and Jev and Hard
    /// tasks start on. What is changed in Settings later stays.
    static let unlockedKey = "bibbles.dev.agentModelsUnlocked"
    static func startUnlockedOnce(_ defaults: UserDefaults = .standard) {
        guard !locked, !defaults.bool(forKey: unlockedKey) else { return }
        for size in allCases { defaults.removeObject(forKey: size.modelKey) }
        defaults.set(true, forKey: enabledKey)
        defaults.set(true, forKey: hardKey)
        defaults.set(true, forKey: unlockedKey)
    }

    /// The planners in use: light and medium, hard while hard tasks are on, and the help and its backup while help is on.
    static var planners: [ModelChoice] {
        [small.model, medium.model] + (hardIsOn ? [hard.model] : []) + (AgentHelp.isOn ? [AgentHelp.model, AgentHelp.backup] : [])
    }

    /// Every planner in use is a Google model: they go to Google on the Gemini key only, never OpenRouter
    /// (with no Gemini key the call fails saying so). True with the default picks.
    static var geminiOnly: Bool { planners.allSatisfy { $0.id.hasPrefix("google/") } }

    /// Picked for medium (or hard, while on) tasks: the models below think more there.
    private static func plansBigTasks(_ model: ModelChoice) -> Bool {
        medium.model.id == model.id || (hardIsOn && hard.model.id == model.id)
    }
    /// Gemini 3.8 Flash on bigger tasks thinks at `geminiThinking` (asked for, 20 Dec).
    static var mediumUsesGemini: Bool { plansBigTasks(ModelCatalog.gemini38Flash) }
    /// GPT-6 Luna on bigger tasks thinks first, at `lunaThinking` (the cheapest model, so thinking costs little).
    static var mediumUsesLuna: Bool { plansBigTasks(ModelCatalog.gpt6Luna) }
    /// GPT-6.1 Terra on bigger tasks thinks first too, at `terraThinking`.
    static var mediumUsesTerra: Bool { plansBigTasks(ModelCatalog.gpt61Terra) }
    static let lunaThinking = "medium"
    static let terraThinking = "medium"
    /// Low, not medium (asked for, 21 Dec): medium thinking made a look take 7–36 s (20 Dec run, 26 looks in 5 min).
    static let geminiThinking = "low"
    /// A routine look (same screen, the last step went fine). "low" is the least Gemini 3 models are sent
    /// (`AgentPlanner.geminiThinks`): they can't be sure to turn thinking off.
    static let geminiQuickThinking = "low"
    /// Any size, any model, while the agent is stuck (a step failed, the same steps did nothing, the same click
    /// twice): it thinks at this until a round goes through, then at `afterStuckThinking` (asked for, 21 Dec), but
    /// never below what the model thinks at on a usual look (`AgentPlanner.atLeastUsual`, 23 Dec: Terra on medium
    /// tasks thinks at medium, and went down to low once unstuck). While the help plans, it thinks at `AgentHelp.thinking`.
    static let stuckThinking = "medium"
    static let afterStuckThinking = "low"

    /// The size's model alone, with no backup (asked for, 20 Dec). While hard tasks are off, hard runs as medium.
    var models: [ModelChoice] {
        switch self {
        case .small, .medium: return [model]
        case .hard: return AgentSize.hardIsOn ? [model] : AgentSize.medium.models
        }
    }

    /// One size up (for a request Jev wasn't sure about).
    var larger: AgentSize {
        switch self {
        case .small: return .medium
        case .medium, .hard: return AgentSize.hardIsOn ? .hard : .medium
        }
    }

    /// What Jev chooses between.
    static let criteria: [String: String] = [
        "small": "One or two simple steps in one app or one connected app, nothing to read or compare: "
            + "open, quit or arrange apps, take a screenshot, type a sum in Calculator, send one short email, "
            + "add one to-do, read a single number such as a follower count. "
            + "Any tidy-up of files and folders is small, however many files: move, copy, rename or sort files, "
            + "make a new folder, e.g. move all the images on the Desktop into a new folder, sort Downloads by type.",
        "medium": "A few steps in one app, website or connected app, or reading something short and then acting on it: "
            + "make a Notion page with a few to-dos, reply to an email, fill a short form, read the unread emails, "
            + "post an image with a caption, find a file by what is inside it and open it.",
        "hard": "Many steps, several apps or websites, comparing or researching, building a table or document from what was "
            + "found, long forms, or anything where one mistake spoils the result: compare prices on several sites, "
            + "research and make a table, move information between apps. In a spreadsheet or document app (Excel, "
            + "Numbers, Word, Pages, PowerPoint, Keynote): making a table, a budget, formulas, totals, sorting or a chart."
    ]

    /// Office apps (spreadsheets, documents, slides): their grids and toolbars are hard to work in, so a
    /// task there is never small, however short it sounds ("type Name in A1").
    static let officeApps: Set<String> = ["com.microsoft.Excel", "com.microsoft.Word", "com.microsoft.Powerpoint",
                                          "com.apple.iWork.Numbers", "com.apple.iWork.Pages", "com.apple.iWork.Keynote"]

    /// The size to plan with in this app: at least medium in an office app.
    static func atLeast(_ size: AgentSize, inApp bundleID: String?) -> AgentSize {
        guard size == .small, let bundleID, officeApps.contains(bundleID) else { return size }
        return .medium
    }

    /// Off: the models picked in Settings → Developer → Models, as before.
    static let enabledKey = "bibbles.dev.agentSizing"
    static var isOn: Bool { locked || ((UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true) }
}

/// The size Jev gave a request, and how it was decided (shown when the task is done).
struct AgentSizing: Equatable {
    var size: AgentSize
    /// "Jev" or "default (…)".
    let source: String
    /// How sure Jev was of the size (nil when Jev didn't answer).
    var probability: Double? = nil

    /// "small (Jev 64%)" or "medium (default (no answer))": the cost log's line for it.
    /// Jev said small, but the app made it medium.
    var raisedForApp = false

    var logLabel: String {
        let raised = raisedForApp ? ", raised for the app" : ""
        guard let probability else { return size.rawValue + " (" + source + raised + ")" }
        return "\(size.rawValue) (Jev \(Int((probability * 100).rounded()))%\(raised))"
    }

    /// At least medium in an office app (Excel, Word…).
    func raised(inApp bundleID: String?) -> AgentSizing {
        let size = AgentSize.atLeast(self.size, inApp: bundleID)
        guard size != self.size else { return self }
        var copy = self
        copy.size = size
        copy.raisedForApp = true
        return copy
    }

    /// "Haiku 5.5 · small task", what the card and the notch show; "(helping)" while the help model plans.
    static func note(model: ModelChoice, size: AgentSize, backup: Bool, effort: String? = nil, helping: Bool = false) -> String {
        model.name + " · \(size.rawValue) task · " + AgentPlanner.thinkingLabel(effort ?? size.thinking, for: model)
            + (helping ? " (helping)" : backup ? " (stepped up)" : "")
    }
}

/// Asks Jev (OpenRouter's Decisions API, Local mode) how big an agent task is.
enum AgentSizer {
    static let timeout: TimeInterval = 4
    /// No answer from Jev: medium (a small task on a stronger model still works).
    static let fallback = AgentSize.medium

    /// Every agent task is medium (the model picked in Settings → Developer → Medium tasks): Jev isn't
    /// asked, so no task goes to the hard model, and the wait for Jev is gone too.
    static let mediumOnly = false

    static func size(for text: String, session: URLSession = .shared) async -> AgentSizing {
        guard AgentSize.isOn else { return AgentSizing(size: fallback, source: "off") }
        if mediumOnly { return AgentSizing(size: .medium, source: "medium only") }
        guard LocalMode.isOn, let key = DeveloperKeychain.read(.openrouter), !key.isEmpty else {
            return AgentSizing(size: fallback, source: "default (no OpenRouter key)")
        }
        var request = URLRequest(url: HybridRouter.decisionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "authorization")
        request.timeoutInterval = timeout
        guard let body = try? JSONSerialization.data(withJSONObject: body(text: text)) else {
            return AgentSizing(size: fallback, source: "default (request)")
        }
        request.httpBody = body
        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var sizing = (200..<300).contains(status)
                ? parse(data) ?? AgentSizing(size: fallback, source: "default (unreadable answer)")
                : AgentSizing(size: fallback, source: "default (http \(status))")
            // Hard tasks off (Settings → Developer): they run as medium.
            if sizing.size == .hard, !AgentSize.hardIsOn { sizing.size = .medium }
            // Its own line in the cost log: "agent size: small (Jev 64%)".
            LocalCostLog.shared.recordRouter(model: ModelCatalog.jev.id, reply: data,
                                             milliseconds: Int(Date().timeIntervalSince(started) * 1000),
                                             feature: "agent size: " + sizing.logLabel)
            return sizing
        } catch {
            return AgentSizing(size: fallback, source: "default (no answer)")
        }
    }

    /// One Choice question: the size. Only the request goes (no screen, no files).
    static func body(text: String) -> [String: Any] {
        [
            "model": ModelCatalog.jev.id,
            "state": ["request": String(text.prefix(4_000))],
            "questions": [
                "size": [
                    "type": "choice",
                    "instructions": "Bibbles is an assistant that does tasks on a Mac by itself (clicking, typing, using "
                        + "connected apps such as Gmail, Notion and Instagram). How big is this task? The request may be "
                        + "transcribed speech, in any language. When torn between two sizes, choose the bigger one.",
                    // Hard tasks off: Jev chooses only between light and medium.
                    "criteria": AgentSize.hardIsOn ? AgentSize.criteria : AgentSize.criteria.filter { $0.key != "hard" }
                ] as [String: Any]
            ]
        ]
    }

    /// Jev's size, used as given: Jev is already told to pick the bigger size when torn,
    /// so an unsure answer isn't moved up again (borderline requests kept flipping).
    static func parse(_ data: Data) -> AgentSizing? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let answer = (object["answers"] as? [String: Any])?["size"] as? [String: Any],
              let name = answer["choice"] as? String,
              let size = AgentSize(rawValue: name.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
        let probability = ((answer["probabilities"] as? [String: Any])?[name] as? NSNumber)?.doubleValue
            ?? (answer["confidence"] as? NSNumber)?.doubleValue ?? 0
        return AgentSizing(size: size, source: "Jev", probability: probability.isFinite ? probability : nil)
    }
}
#endif

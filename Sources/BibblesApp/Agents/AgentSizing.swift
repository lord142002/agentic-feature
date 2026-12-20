#if BIBBLES_DEVELOPER
import Foundation

/// How big an agent task is. Jev decides it from the request before planning,
/// and the size picks the planner model. No size thinks: a look at the screen needs a quick answer.
enum AgentSize: String, CaseIterable, Codable {
    case small, medium, hard

    /// The planner for this size.
    var model: ModelChoice {
        switch self {
        case .small: return AgentSize.small.models[0]
        case .medium: return AgentSize.mediumModels[0]
        case .hard: return ModelCatalog.sonnet55
        }
    }

    /// Thinking level: "none" for every agent task (screen, apps, connected apps): each look waits on
    /// the answer, and thinking made each one seconds slower. A model that can't stop thinking
    /// (GPT-6.2 and 6.1 Sol) thinks as little as it can ("low"), and GPT-6.1 Terra or GPT-6 Luna picked
    /// for medium tasks thinks at "medium": see `AgentPlanner.effort(_:for:)`.
    var thinking: String { "none" }

    /// Settings → Developer: the model for medium tasks. A new key when GPT-6.2 Sol became the default
    /// (20 Dec), so a choice saved before (Terra) doesn't keep it from being used; the picker still changes it.
    static let mediumModelKey = "bibbles.dev.agentMediumModel.v2"
    static let mediumSol62 = "sol62"
    static let mediumSol = "sol"
    static let mediumTerra = "terra"
    static let mediumLuna = "luna"
    static let mediumSonnetLow = "sonnetLow"
    /// Medium tasks on Sonnet 5.5 instead of GPT-6.2 Sol.
    static var mediumUsesSonnet: Bool {
        UserDefaults.standard.string(forKey: mediumModelKey) == mediumSonnetLow
    }
    /// Medium tasks on GPT-6 Luna: it thinks first, at `lunaThinking` (the quickest, cheapest model, so
    /// thinking costs little: about 0.4 cents a look at most).
    static var mediumUsesLuna: Bool {
        UserDefaults.standard.string(forKey: mediumModelKey) == mediumLuna
    }
    static let lunaThinking = "medium"
    /// Medium tasks on GPT-6.1 Terra: it thinks first too, at `terraThinking` (asked for, 20 Dec). Terra as
    /// the small tasks' backup still answers with no thinking.
    static var mediumUsesTerra: Bool {
        UserDefaults.standard.string(forKey: mediumModelKey) == mediumTerra
    }
    static let terraThinking = "medium"
    /// Medium tasks on Gemini 3.8 Flash (the Gemini key): it thinks at `geminiThinking` (asked for, 20 Dec).
    static let mediumGemini = "gemini38"
    static var mediumUsesGemini: Bool {
        geminiOnly || UserDefaults.standard.string(forKey: mediumModelKey) == mediumGemini
    }

    /// For now (asked for, 20 Dec): light and medium tasks plan on Gemini only, with the Gemini key, and no
    /// backup model; the Medium tasks picker is set aside. Hard tasks are off: Jev's "hard" runs as medium.
    static let geminiOnly = true
    static let hardIsOn = false
    static let geminiThinking = "medium"
    /// A routine look (same screen, the last step went fine) thinks less: medium thinking made a look take
    /// 7–36 s (20 Dec run, 26 looks in 5 min), and about half the looks are routine.
    static let geminiQuickThinking = "low"

    /// Medium tasks: GPT-6.2 Sol (low thinking) unless another model was picked; then the backup
    /// (GPT-6.1 Sol if 6.2 can't answer).
    private static var mediumModels: [ModelChoice] {
        if geminiOnly { return [ModelCatalog.gemini38Flash] }
        switch UserDefaults.standard.string(forKey: mediumModelKey) {
        case mediumSol: return [ModelCatalog.gpt61Sol, ModelCatalog.gpt62Sol]
        case mediumSonnetLow: return [ModelCatalog.sonnet55, ModelCatalog.gpt62Sol]
        case mediumTerra: return [ModelCatalog.gpt61Terra, ModelCatalog.gpt62Sol]
        case mediumLuna: return [ModelCatalog.gpt6Luna, ModelCatalog.gpt62Sol]
        case mediumGemini: return [ModelCatalog.gemini38Flash, ModelCatalog.gpt62Sol]
        default: return [ModelCatalog.gpt62Sol, ModelCatalog.gpt61Sol]
        }
    }

    /// Planner first, then the backup: the next size up (a plan the small model
    /// couldn't make goes to a stronger one), or GPT-6.1 Sol for hard tasks.
    var models: [ModelChoice] {
        switch self {
        // Light tasks: Gemini 3.5 Flash Lite (the Gemini key), stepping up to Haiku 5.5 (asked for, 20 Dec).
        case .small: return AgentSize.geminiOnly ? [ModelCatalog.gemini35FlashLite] : [ModelCatalog.gemini35FlashLite, ModelCatalog.haiku55]
        case .medium: return AgentSize.mediumModels
        case .hard: return AgentSize.hardIsOn ? [ModelCatalog.sonnet55, ModelCatalog.gpt61Sol] : AgentSize.medium.models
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
    static var isOn: Bool { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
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

    /// "Haiku 5.5 · small task", what the card and the notch show.
    static func note(model: ModelChoice, size: AgentSize, backup: Bool) -> String {
        model.name + " · \(size.rawValue) task · " + AgentPlanner.thinkingLabel(size.thinking, for: model) + (backup ? " (stepped up)" : "")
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
            // Hard tasks are off for now: they run as medium.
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
                    "criteria": AgentSize.criteria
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

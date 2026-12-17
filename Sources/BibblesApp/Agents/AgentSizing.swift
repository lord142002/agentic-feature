#if BIBBLES_DEVELOPER
import Foundation

/// How big an agent task is. Jev decides it from the request before planning,
/// and the size picks the planner model. Every size thinks at "medium".
enum AgentSize: String, CaseIterable, Codable {
    case small, medium, hard

    /// The planner for this size.
    var model: ModelChoice {
        switch self {
        case .small: return ModelCatalog.haiku55
        case .medium: return ModelCatalog.gpt61Terra
        case .hard: return ModelCatalog.sonnet55
        }
    }

    /// Planner first, then the backup: the next size up (a plan the small model
    /// couldn't make goes to a stronger one), or GPT-6.1 Sol for hard tasks.
    var models: [ModelChoice] {
        switch self {
        case .small: return [ModelCatalog.haiku55, ModelCatalog.gpt61Terra]
        case .medium: return [ModelCatalog.gpt61Terra, ModelCatalog.sonnet55]
        case .hard: return [ModelCatalog.sonnet55, ModelCatalog.gpt61Sol]
        }
    }

    /// One size up (for a request Jev wasn't sure about).
    var larger: AgentSize {
        switch self {
        case .small: return .medium
        case .medium, .hard: return .hard
        }
    }

    /// The thinking level for every size.
    static let thinking = "medium"

    /// What Jev chooses between.
    static let criteria: [String: String] = [
        "small": "One or two simple steps in one app or one connected app, nothing to read or compare: "
            + "open, quit or arrange apps, take a screenshot, type a sum in Calculator, send one short email, "
            + "add one to-do, read a single number such as a follower count.",
        "medium": "A few steps in ONE app, website or connected app, including finding and reading something there and "
            + "answering about it: the latest post, comment, like, message or email; the unread emails; what is in a "
            + "file or page. Also: make a Notion page with a few to-dos, reply to an email, fill a short form, post an "
            + "image with a caption, find a file and open it. Words like \"find\", \"check\" or \"read\" about one "
            + "app are medium, not hard.",
        "hard": "Work across SEVERAL apps or websites, comparing or researching many sources, building a table or "
            + "document from what was found, long forms, or anything where one mistake spoils the result: compare "
            + "prices on several sites, research a topic and make a table, move information between apps."
    ]

    /// Off: the models picked in Settings → Developer → Models, as before.
    static let enabledKey = "bibbles.dev.agentSizing"
    static var isOn: Bool { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
}

/// The size Jev gave a request, and how it was decided (shown when the task is done).
struct AgentSizing: Equatable {
    let size: AgentSize
    /// "Jev", "Jev, unsure: one size up" or "default (…)".
    let source: String
    /// What Jev itself said, and how sure it was (nil when Jev didn't answer).
    var jevSize: AgentSize? = nil
    var probability: Double? = nil

    /// "medium (Jev 72%)", "hard (Jev said medium 45%: one size up)", "medium (default: no answer)".
    var logLabel: String {
        guard let jevSize, let probability else { return size.rawValue + " (" + source + ")" }
        let percent = Int((probability * 100).rounded())
        return jevSize == size ? "\(size.rawValue) (Jev \(percent)%)"
            : "\(size.rawValue) (Jev said \(jevSize.rawValue) \(percent)%: one size up)"
    }

    /// "Haiku 5.5 · small task", what the card and the notch show.
    static func note(model: ModelChoice, size: AgentSize, backup: Bool) -> String {
        model.name + " · \(size.rawValue) task" + (backup ? " (stepped up)" : "")
    }
}

/// Asks Jev (OpenRouter's Decisions API, Local mode) how big an agent task is.
enum AgentSizer {
    /// A size is used as given only at or above this probability; below it, one size up.
    static let sureEnough = 0.6
    static let timeout: TimeInterval = 4
    /// No answer from Jev: medium (a small task on a stronger model still works).
    static let fallback = AgentSize.medium

    static func size(for text: String, session: URLSession = .shared) async -> AgentSizing {
        guard AgentSize.isOn else { return AgentSizing(size: fallback, source: "off") }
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
            let sizing = (200..<300).contains(status)
                ? parse(data) ?? AgentSizing(size: fallback, source: "default (unreadable answer)")
                : AgentSizing(size: fallback, source: "default (http \(status))")
            // Its own line in the cost log: "agent size: medium (Jev 72%)".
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

    /// Jev's size; not sure enough of it: one size up.
    static func parse(_ data: Data) -> AgentSizing? {
        guard let (size, probability) = answer(in: data) else { return nil }
        guard probability >= sureEnough else {
            return AgentSizing(size: size.larger, source: "Jev, unsure: one size up", jevSize: size, probability: probability)
        }
        return AgentSizing(size: size, source: "Jev", jevSize: size, probability: probability)
    }

    /// Jev's chosen size and its probability.
    static func answer(in data: Data) -> (AgentSize, Double)? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let answer = (object["answers"] as? [String: Any])?["size"] as? [String: Any],
              let name = answer["choice"] as? String,
              let size = AgentSize(rawValue: name.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
        let probability = ((answer["probabilities"] as? [String: Any])?[name] as? NSNumber)?.doubleValue
            ?? (answer["confidence"] as? NSNumber)?.doubleValue ?? 0
        return (size, probability.isFinite ? probability : 0)
    }
}
#endif

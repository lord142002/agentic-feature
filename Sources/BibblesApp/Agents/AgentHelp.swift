#if BIBBLES_DEVELOPER
import Foundation

/// Help for a stuck part of an agent task (asked for, 23 Dec). A task runs on its size's model (light Haiku 5.5,
/// medium GPT-6.1 Terra); where it gets stuck, a stronger model plans the looks until that part is ticked, then hands
/// back. Why this way (research, 23 Dec): help that comes on a sign of trouble (a loop, a repeat, a step that failed)
/// did better and cost less than help on a timer, and help that came early did better and cost less than help that
/// came late (a model stuck for long leaves the helper a mess to work from). In Bibbles' own logs (22–23 Dec) a part
/// that goes well takes 3 or 4 looks, and a part that took 7 had gone wrong.
/// Settings → Developer → Models: Help when stuck, the help model and its backup.
enum AgentHelp {
    static let key = "bibbles.dev.agentHelp"
    /// On unless turned off in Settings → Developer; always on while the agent's models are locked.
    static var isOn: Bool { AgentSize.locked || ((UserDefaults.standard.object(forKey: key) as? Bool) ?? true) }

    static let modelKey = "bibbles.dev.agentHelpModel"
    static let backupKey = "bibbles.dev.agentHelpBackup"
    /// Sonnet 5.6 helps: the best at using a computer of the models offered (OSWorld 2.1: 89.1, GPT-6.2 Sol 78,
    /// GPT-6.1 Terra 74.2), at Sol's price. GPT-6.2 Sol is its backup: tested in Bibbles, and from another provider,
    /// so it isn't busy or out of credit at the same time.
    static let defaultModel = ModelCatalog.sonnet56
    static let defaultBackup = ModelCatalog.gpt62Sol
    /// Models strong enough to help: all see screenshots and answer in JSON.
    static let choices: [ModelChoice] = [ModelCatalog.sonnet56, ModelCatalog.gpt62Sol, ModelCatalog.sonnet55,
                                         ModelCatalog.gpt61Sol, ModelCatalog.gemini4Neon, ModelCatalog.kimiK3]

    /// The help model picked in Settings → Developer, else Sonnet 5.6 (always, while the agent's models are locked).
    static var model: ModelChoice { picked(modelKey, or: defaultModel) }
    /// Its backup, else GPT-6.2 Sol: plans the help looks when the help model fails (busy, out of credit, no answer
    /// in time, an answer that can't be used), and tries afresh when the user taps Keep trying.
    static var backup: ModelChoice { picked(backupKey, or: defaultBackup) }

    private static func picked(_ key: String, or fallback: ModelChoice) -> ModelChoice {
        guard !AgentSize.locked else { return fallback }
        let id = UserDefaults.standard.string(forKey: key)
        return choices.first { $0.id == id } ?? fallback
    }

    /// The help thinks at this one level on all its looks: a stuck part is where thinking pays, and on Claude a level
    /// that changes between looks can cost the cache.
    static let thinking = "medium"
}

/// Who plans the next look of an agent task, and when the user is asked. Kept apart from the session so it can be
/// tested: the session reports each look and each round, and reads `role`, `models(…)` and `mustAsk`.
///
/// - The size's model plans (`planner`). A light task whose model gets stuck once goes on with the medium task's
///   model for the rest of the task.
/// - Stuck: a loop back to a screen seen before or the same click again (at once), two bad looks in a row (a step that
///   failed, the same steps again on the same screen, a plan that couldn't be used), or one part's looks (5, 4 on the
///   light model; 2 more where a look runs one step). Then the help model plans until the part is ticked; the second
///   time in a task, it plans the rest of the task.
/// - The help's own looks run out (5, and a sixth that shows whether they finished the part) or it has two bad looks in
///   a row: the user is asked in the notch. Keep trying: another model tries afresh (the help after the planner, the
///   backup after the help, the help after the backup). A hint: the model on it goes on with it, its looks counted
///   afresh. Skip this part: the planner goes on with the next part.
/// - The user answers a question Bibbles asked on its own (which file, which name): whoever plans goes on (the task's
///   model, the help or its backup), its looks counted afresh. The looks that found what to ask weren't it being stuck
///   (23 Dec: a Resolve part with a question and its answer reached 5 looks, and Sonnet 5.6 came for two easy looks).
struct AgentHelpLadder: Equatable {
    enum Role: String, Equatable { case planner, helper, backup }
    /// Why help came, or why a look was wasted. `asked`: the user tapped Keep trying.
    enum Reason: String, Equatable { case loop, sameClick, repeated, badLooks, partLooks, asked }
    /// What the user said when asked.
    enum Answer: Equatable { case keepTrying, hint, skip }

    static let looksPerPart = 5
    static let lightLooksPerPart = 4
    /// One step per look (Office, apps whose buttons can't be read): parts take more looks.
    static let oneStepExtra = 2
    static let badLooksInARow = 2
    static let helpLooks = 5

    /// What a look was: the task plan's part it is on (nil with no task plan), whether a part was ticked with its plan,
    /// whether it only waits for a job (not a try at the part), whether its plan says the task is done, and whether it
    /// was caught going round (its steps didn't run) or pressing the same click again.
    struct Look: Equatable {
        var part: Int?
        var ticked = false
        var onlyWaits = false
        var done = false
        var oneStep = false
        var caught: Reason?
    }

    /// One part of the task plan, once it is ticked or skipped: counts and kinds only, for the developer log.
    struct PartLog: Equatable {
        let part: Int
        let looks: Int
        let bad: Int
        /// "light", "medium", "help", "backup" or "skipped".
        let by: String
        let helped: Bool

        var fields: [String: Any] {
            ["event": "part", "part": part + 1, "looks": looks, "bad": bad, "by": by, "helped": helped]
        }
    }

    /// The task started light (Haiku 5.5).
    let light: Bool
    /// A light task moved up to the medium model, for the rest of the task.
    private(set) var movedUp = false
    private(set) var role: Role = .planner
    private(set) var reason: Reason?
    /// Helps started in this task; from the second, the help plans the rest of the task.
    private(set) var helps = 0
    private(set) var restOnHelp = false
    /// The help ran out on this part: the next look asks the user first.
    private(set) var mustAsk = false
    private(set) var badInARow = 0
    private(set) var part: Int?
    /// Looks on `part` since its planner took it (counted afresh when a light task moves up, or the user answers).
    private(set) var partLooks = 0
    /// Looks the help planned since it came, or since the user answered.
    private(set) var helpLooks = 0
    /// This part, for its log line.
    private(set) var partTotal = 0
    private(set) var partBad = 0
    private(set) var partHelped = false

    init(light: Bool) { self.light = light }

    /// The planner is still the light task's model.
    var usesLightModel: Bool { light && !movedUp }

    /// The models for the next look, in order: the next answers only when the one before failed (no backup for the
    /// light and medium models, asked for on 20 Dec; the help has one).
    func models(light lightModel: ModelChoice, medium: ModelChoice, help: ModelChoice, backup: ModelChoice) -> [ModelChoice] {
        switch role {
        case .planner: return [usesLightModel ? lightModel : medium]
        case .helper: return help.id == backup.id ? [help] : [help, backup]
        case .backup: return help.id == backup.id ? [backup] : [backup, help]
        }
    }

    /// The help's thinking level for all its looks; nil while the planner plans (it thinks as its size does).
    var thinking: String? { role == .planner ? nil : AgentHelp.thinking }

    /// Who plans now, for the log: "light", "medium", "help" or "backup".
    var who: String {
        switch role {
        case .planner: return usesLightModel ? "light" : "medium"
        case .helper: return "help"
        case .backup: return "backup"
        }
    }

    /// A look's plan came. Returns the log of the part it ticked, if any.
    @discardableResult
    mutating func looked(_ look: Look) -> PartLog? {
        var finished: PartLog?
        // A tick, or the plan moved on to another part: progress, and the help hands back.
        if look.ticked || (look.part != nil && part != nil && look.part != part) { finished = handBack(by: who) }
        let tries = !look.onlyWaits && !look.done
        if tries {
            if role != .planner { helpLooks += 1 }
            if let lookPart = look.part {
                if lookPart != part { start(lookPart) }
                partLooks += 1
                partTotal += 1
            }
        }
        if let caught = look.caught {
            // A loop or the same click again: the planner gets help at once. A repeat, or anything while helped: a bad look.
            if role == .planner, caught != .repeated {
                partBad += 1
                escalate(caught)
                return finished
            }
            badLook()
        }
        guard tries else { return finished }
        let extra = look.oneStep ? Self.oneStepExtra : 0
        if role == .planner {
            let limit = (usesLightModel ? Self.lightLooksPerPart : Self.looksPerPart) + extra
            if part != nil, partLooks >= limit { escalate(.partLooks) }
        } else if helpLooks > Self.helpLooks + extra {
            mustAsk = true
        }
        return finished
    }

    /// A round's steps ran: one that failed makes it a bad look; one that went through ends a run of bad looks.
    mutating func roundEnded(wentWrong: Bool, progressed: Bool) {
        if wentWrong { badLook() } else if progressed { badInARow = 0 }
    }

    /// The plan couldn't be used (asked again in the same look): a bad look.
    mutating func planUnusable() { badLook() }

    /// The model after the first in `models(…)` answered (the help model failed and its backup planned, or the other
    /// way round): it goes on with this help.
    mutating func secondModelAnswered() {
        switch role {
        case .helper: role = .backup
        case .backup: role = .helper
        case .planner: break
        }
    }

    /// The question for `mustAsk` was put to the user (or couldn't be): not again until the help runs out again.
    mutating func asked() { mustAsk = false }

    /// The user answered Bibbles' stuck question. Returns the skipped part's log.
    @discardableResult
    mutating func answered(_ answer: Answer) -> PartLog? {
        countAfresh()
        switch answer {
        case .keepTrying:
            // A fresh try by a model that didn't just fail on it.
            switch role {
            case .planner: escalate(.asked)
            case .helper: role = .backup
            case .backup: role = .helper
            }
        case .hint:
            // The user said how: the model on it goes on, with its looks counted afresh.
            break
        case .skip:
            return handBack(by: "skipped")
        }
        return nil
    }

    /// The user answered a question Bibbles asked on its own (not the stuck question): the model on the part goes on
    /// with what it was told, its looks counted afresh.
    mutating func questionAnswered() { countAfresh() }

    // MARK: Private

    /// The user said something: the part's looks, the help's and the bad looks in a row count from here, and the
    /// question for a help that ran out isn't due.
    private mutating func countAfresh() {
        mustAsk = false
        badInARow = 0
        helpLooks = 0
        partLooks = 0
    }

    private mutating func start(_ newPart: Int) {
        part = newPart
        partLooks = 0
        partTotal = 0
        partBad = 0
        partHelped = role != .planner
    }

    private mutating func badLook() {
        badInARow += 1
        partBad += 1
        guard badInARow >= Self.badLooksInARow else { return }
        if role == .planner { escalate(.badLooks) } else { mustAsk = true }
    }

    private mutating func escalate(_ why: Reason) {
        badInARow = 0
        partLooks = 0
        reason = why
        if usesLightModel {
            movedUp = true
            return
        }
        helps += 1
        if helps >= 2 { restOnHelp = true }
        role = .helper
        helpLooks = 0
        mustAsk = false
        partHelped = true
    }

    /// The part is done (or skipped): its log, and the planner plans again unless the help keeps the rest of the task.
    private mutating func handBack(by: String) -> PartLog? {
        let log = part.map { PartLog(part: $0, looks: partTotal, bad: partBad, by: by, helped: partHelped) }
        if role != .planner { role = restOnHelp ? .helper : .planner }
        if role == .planner { reason = nil }
        badInARow = 0
        helpLooks = 0
        mustAsk = false
        part = nil
        partLooks = 0
        partTotal = 0
        partBad = 0
        partHelped = false
        return log
    }
}
#endif

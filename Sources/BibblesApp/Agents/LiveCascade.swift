#if BIBBLES_DEVELOPER
import Foundation

/// Settings → Developer → Live cascade: MiniMax (or Terra, or Haiku) does Live's tasks instead of Sol (`LiveMiniRun`).
enum LiveCascadeSettings {
    static let enabledKey = "bibbles.dev.liveCascade"
    /// On until it is switched off in Settings → Developer → Live; always on while that section is hidden. Off, Live works exactly as it
    /// does without the cascade.
    static var enabled: Bool { !showsOptions || UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Whether Settings → Developer shows Live's models (shown again 26 Dec).
    static let showsOptions = true

    /// A new name (26 Dec), so that Live starts with Terra whichever pair was chosen before it was offered.
    static let pairKey = "bibbles.dev.liveCascadeModels"
    static let defaultPair = LiveCascadePair.realtimeTerra
    static var pair: LiveCascadePair { LiveCascadePair(rawValue: UserDefaults.standard.string(forKey: pairKey) ?? "") ?? defaultPair }
}

/// Who hears and speaks, and who does the tasks, in the cascade.
enum LiveCascadePair: String, CaseIterable, Identifiable {
    case realtimeTerra, realtimeHaiku, realtimeMiniMax, gptLiveMiniMax

    var id: String { rawValue }
    /// Realtime Mini hears and speaks instead of GPT-Live.
    var usesRealtime: Bool { self != .gptLiveMiniMax }
    var worker: LiveWorker {
        switch self {
        case .realtimeTerra: return .terra
        case .realtimeHaiku: return .haiku
        case .realtimeMiniMax, .gptLiveMiniMax: return .miniMax
        }
    }

    var title: String {
        switch self {
        case .gptLiveMiniMax: return "GPT-Live 1.2 + MiniMax M3.1 Flash"
        case .realtimeMiniMax: return "GPT Realtime 2.1 Mini + MiniMax M3.1 Flash"
        case .realtimeTerra: return "GPT Realtime 2.1 Mini + GPT-6.1 Terra"
        case .realtimeHaiku: return "GPT Realtime 2.1 Mini + Haiku 5.5"
        }
    }
}

/// What a tool's result says about the step, from Bibbles' own words in it: no model is asked, so it costs nothing
/// and takes no time.
enum LiveStuck {
    enum Sign: Equatable {
        /// It worked.
        case moved
        /// It read the screen.
        case read
        /// Nothing to tell from it: a key or a scroll with no visible effect.
        case neutral
        /// A click that changed nothing visible: often fine (a copy button), so MiniMax looks before it goes on.
        case quiet
        /// The result names what to fix (a wrong field, an id that is gone): MiniMax knows what to do next.
        case fixable
        /// Bibbles tried and couldn't, or nothing changed for three steps: MiniMax needs to see the window.
        case stuck
        /// The user stopped it, said no, or is the only one who may go on.
        case usersOwn
    }

    /// Results only the user can go on from: a stop, a no, a password or code box, a permission, a limit, a button
    /// Bibbles never presses.
    static let usersOwn = [
        "needs_user", "stopped by the user", "live was stopped", "live is stopped", "stopped. ", "stopped before", "stopped after",
        "you stopped", "cancelled before", "interrupted", "playback stopped", "the user is using the mac", "ask the user to",
        "interaction yourself", "cancel yourself", "action limit", "rate limit reached", "step limit", "duplicate, expired",
        "protected", "secure keyboard", "manual interaction", "permission", "isn't allowed", "privacy & security", "screen access",
        "bibbles never", "never pressed", "never touched", "bibbles doesn't"
    ]
    /// Results that say what to do about it, though they read like a failure.
    static let fixable = [
        "once more", "try again", "is gone", "no steps executed", "plan rejected", "look at the screen", "inspect", "refresh",
        "could not be read", "couldn't be read", "couldn't understand", "already exists", "do it with screen steps"
    ]
    /// Bibbles tried and couldn't.
    static let failed = [
        "couldn't", "could not", "didn't", "did not receive focus", "has not changed", "failed in a row", "stayed open",
        "wasn't chosen", "isn't in a text box", "isn't there any more"
    ]

    /// What went wrong, in Bibbles' words: an error, or the step an act stopped at.
    static func problem(_ response: [String: Any]) -> String? {
        if let error = response["error"] as? String { return error }
        guard response["stopped_at"] != nil, let reason = response["reason"] as? String else { return nil }
        guard let failed = reason.range(of: " failed: "), reason.hasPrefix("Step ") else { return reason }
        return String(reason[failed.upperBound...])
    }

    /// Which kind of trouble it was, for the developer log: one of the phrases above, never the result's own words
    /// (they can hold names from the screen). nil: none.
    static func why(_ response: [String: Any]) -> String? {
        guard let problem = (problem(response) ?? response["stop"] as? String)?.lowercased() else { return nil }
        let more = ["changed nothing", "no visible result", "needs the user's confirmation", "json array", "couldn't read", "is gone",
                    "at most", "arguments", "not a tool", "while this ran", "give "]
        return (more + usersOwn + fixable + failed).first { problem.contains($0) }?.trimmingCharacters(in: .whitespaces) ?? "other"
    }

    /// Bibbles ended the steps for this request: going round in circles, or too many.
    static func isOver(_ response: [String: Any]) -> Bool {
        if response["stop"] != nil { return true }
        guard let error = response["error"] as? String else { return false }
        return (error.hasPrefix("Stopped: ") && error.contains("changed nothing")) || (error.hasPrefix("Stopped after ") && error.contains(" steps"))
    }

    static func sign(_ tool: String, _ response: [String: Any]) -> Sign {
        func has(_ phrases: [String], in text: String) -> Bool { phrases.contains { text.contains($0) } }
        let problem = problem(response)?.lowercased()
        // The loop guard's words come with the step's own result, and instead of the next ones.
        for text in [(response["stop"] as? String)?.lowercased(), problem] {
            if let text, text.hasPrefix("stopped: "), text.contains("changed nothing") { return .stuck }
        }
        if let problem {
            // An act stops before a step the user is asked about: MiniMax calls it on its own next.
            if problem.contains("needs the user's confirmation") { return .neutral }
            if has(usersOwn, in: problem) { return .usersOwn }
            if problem.contains("no visible result") { return .quiet }
            if has(fixable, in: problem) { return .fixable }
            return has(failed, in: problem) ? .stuck : .fixable
        }
        // 40 steps for one request: the user says whether to go on.
        if response["stop"] != nil { return .usersOwn }
        if tool == "get_screen" { return .read }
        if response["verified"] as? Bool == false { return .quiet }
        // The click hit something else than it was meant for, whatever moved since.
        if response["missed"] != nil { return .quiet }
        guard response["changes"] as? String == "none visible" else { return .moved }
        // The cursor is in a text box now: that is all such a click does, and the typing after it goes on.
        if response["cursor"] != nil { return .neutral }
        switch tool {
        case "click": return .quiet
        case "do_steps": return response["found"] == nil && response["saved"] == nil ? .quiet : .moved
        case "press_keys", "scroll", "act": return .neutral
        // Typed text doesn't show in the list; an app or page that was already there is there.
        default: return .moved
        }
    }
}
#endif

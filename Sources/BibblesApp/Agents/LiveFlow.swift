#if BIBBLES_DEVELOPER
import Foundation

// Live mode's bookkeeping, kept free of AppKit so it can be tested on its own.

/// One spoken task, from the user's first words to the model's final reply:
/// model turns, actions, time to the first action, time per step.
struct LiveTaskMetrics {
    private(set) var spokeAt: Date?
    private(set) var firstActionAt: Date?
    private(set) var modelTurns = 0
    private(set) var actions = 0
    private(set) var reads = 0
    private(set) var stepMilliseconds: [Int] = []

    var isEmpty: Bool { spokeAt == nil && modelTurns == 0 && actions == 0 && reads == 0 }

    /// The user's voice: the first time in a task starts its clock.
    mutating func heard(at time: Date) {
        if spokeAt == nil { spokeAt = time }
    }

    /// One model response (a tool-call round or the final reply).
    mutating func modelTurn() { modelTurns += 1 }

    /// A tool ran. get_screen is a read, not an action; a batch counts each of its steps.
    mutating func tool(_ name: String, started: Date, milliseconds: Int, steps: Int = 1) {
        if name == "get_screen" {
            reads += 1
        } else {
            actions += max(1, steps)
            if firstActionAt == nil { firstActionAt = started }
        }
        stepMilliseconds.append(max(0, milliseconds))
    }

    /// "3 turns · 2 actions · 1.5 turns/action · first action 1840 ms · steps 420/380 ms · total 5200 ms".
    func summary(now: Date) -> String {
        var parts = ["\(modelTurns) turns", "\(actions) actions"]
        if reads > 0 { parts.append("\(reads) reads") }
        if actions > 0 {
            parts.append(String(format: "%.1f turns/action", Double(modelTurns) / Double(actions)))
        }
        if let spokeAt, let firstActionAt {
            parts.append("first action \(Self.ms(firstActionAt.timeIntervalSince(spokeAt))) ms")
        }
        if !stepMilliseconds.isEmpty {
            parts.append("steps " + stepMilliseconds.prefix(12).map(String.init).joined(separator: "/") + " ms")
        }
        if let spokeAt { parts.append("total \(Self.ms(now.timeIntervalSince(spokeAt))) ms") }
        return parts.joined(separator: " · ")
    }

    /// For the diagnostics log: numbers only.
    func fields(now: Date) -> [String: Any] {
        var fields: [String: Any] = ["turns": modelTurns, "actions": actions, "reads": reads,
                                     "steps": stepMilliseconds.map(String.init).joined(separator: "/")]
        if let spokeAt {
            fields["totalMs"] = Self.ms(now.timeIntervalSince(spokeAt))
            if let firstActionAt { fields["firstActionMs"] = Self.ms(firstActionAt.timeIntervalSince(spokeAt)) }
        }
        return fields
    }

    private static func ms(_ seconds: TimeInterval) -> Int { max(0, Int((seconds * 1000).rounded())) }
}
#endif

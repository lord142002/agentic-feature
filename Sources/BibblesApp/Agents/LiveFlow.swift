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

/// Ids for the front app's controls ("c7") that stay the same while the element exists.
/// A new element always gets a fresh id, so an id the model saw earlier never clicks
/// something else: it either finds the same element or nothing.
struct LiveControlIDs<Key: Hashable> {
    private var ids: [Key: String] = [:]
    private var keys: [String: Key] = [:]
    private var next = 1

    /// The id of each key in `current`, in order. Keys no longer present lose their id for good.
    mutating func assign(_ current: [Key]) -> [String] {
        var kept: [Key: String] = [:]
        var result: [String] = []
        for key in current {
            let id: String
            if let known = kept[key] ?? ids[key] {
                id = known
            } else {
                id = "c\(next)"
                next += 1
            }
            kept[key] = id
            result.append(id)
        }
        ids = kept
        keys = Dictionary(kept.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        return result
    }

    func key(for id: String) -> Key? { keys[id] }

    /// Another app: nothing carries over. The counter keeps going, so old ids stay unknown.
    mutating func reset() {
        ids.removeAll()
        keys.removeAll()
    }
}

/// get_screen's short lines: `c3 button "Reply"`.
enum LiveScreenLines {
    static func kind(of role: String) -> String {
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton": return "button"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "textbox"
        case "AXCheckBox", "AXSwitch": return "toggle"
        case "AXRadioButton", "AXTab": return "tab"
        case "AXLink": return "link"
        case "AXMenuItem", "AXMenuBarItem": return "menu"
        case "AXCell": return "cell"
        default: return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    static func line(id: String, role: String, title: String, isOn: Bool?) -> String {
        var line = "\(id) \(kind(of: role))"
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { line += " \"\(String(title.prefix(60)))\"" }
        if let isOn { line += isOn ? " on" : " off" }
        return line
    }

    /// Whether a control is worth listing, and the key that hides repeats (toolbar copies).
    static func listingKey(role: String, title: String, isText: Bool) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || isText else { return nil }
        return "\(kind(of: role))|\(title)"
    }
}
#endif

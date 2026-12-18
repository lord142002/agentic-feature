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

/// What an action's result says about the screen: the app, window, focus, open popups and controls.
struct LiveScreenState: Equatable {
    var app: String
    var window: String?
    var focused: String?
    var popups: [String] = []
    /// get_screen lines; each starts with its id.
    var lines: [String] = []
}

/// The compact "what changed" every action returns, so the model rarely needs get_screen.
enum LiveScreenDelta {
    static let limit = 20

    static func id(of line: String) -> String { String(line.prefix { $0 != " " }) }

    static func make(before: LiveScreenState?, after: LiveScreenState) -> [String: Any] {
        var delta: [String: Any] = [:]
        if let focused = after.focused { delta["focused"] = focused }
        if !after.popups.isEmpty { delta["popups"] = after.popups.joined(separator: "; ") }
        guard let before, before.app == after.app else {
            // Another app: the whole (short) screen, since every old id is gone.
            delta["app"] = after.app
            if let window = after.window { delta["window"] = window }
            delta["screen"] = capped(after.lines)
            return delta
        }
        if after.window != before.window { delta["window"] = after.window ?? "none" }
        let opened = after.popups.filter { !before.popups.contains($0) }
        let closed = before.popups.filter { !after.popups.contains($0) }
        if !opened.isEmpty { delta["new_popups"] = opened.joined(separator: "; ") }
        if !closed.isEmpty { delta["closed_popups"] = closed.joined(separator: "; ") }
        let old = Dictionary(before.lines.map { (id(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        let now = Set(after.lines.map(id(of:)))
        let appeared = after.lines.filter { old[id(of: $0)] == nil }
        let changed = after.lines.filter { line in old[id(of: line)].map { $0 != line } ?? false }
        let gone = before.lines.map(id(of:)).filter { !now.contains($0) }
        if !appeared.isEmpty { delta["appeared"] = capped(appeared) }
        if !changed.isEmpty { delta["changed"] = capped(changed, limit: max(1, limit - appeared.count)) }
        if !gone.isEmpty { delta["gone"] = gone.prefix(30).joined(separator: ",") + (gone.count > 30 ? ",…" : "") }
        if appeared.isEmpty, changed.isEmpty, gone.isEmpty, opened.isEmpty, closed.isEmpty, after.window == before.window {
            delta["changes"] = "none visible"
        }
        return delta
    }

    private static func capped(_ lines: [String], limit: Int = limit) -> String {
        var text = lines.prefix(limit).joined(separator: "\n")
        if lines.count > limit { text += "\n(+\(lines.count - limit) more: call get_screen for all)" }
        return text
    }
}

/// When the screen has settled after an action: Accessibility quiet for `quiet`, at most `maxWait` in all.
enum LiveSettle {
    static func isSettled(now: Date, started: Date, lastChange: Date,
                          quiet: TimeInterval = 0.15, maxWait: TimeInterval = 1) -> Bool {
        if now.timeIntervalSince(started) >= maxWait { return true }
        return now.timeIntervalSince(max(started, lastChange)) >= quiet
    }
}
#endif

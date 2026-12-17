#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit

/// Authority is fixed at submission. A model reply and a spoken "continue"
/// cannot upgrade a read-only turn into a task with input privileges.
enum ScreenRunMode: Equatable {
    case act, dryRun, review(WindowReview)
    var canExecute: Bool { self == .act }
}

/// Recognise complete, unambiguous phrases before requesting a screenshot.
/// The result is a proposal. It still goes through validation and approval.
enum ScreenDecider {
    enum Decision: Equatable {
        case instant(ScreenPlan)
        case named(String)
        case fill(field: String, value: String)
        case clickAndFill(button: String, field: String, value: String)
        case planner
    }

    static func decide(_ request: String, bundleID: String?) -> Decision {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 120, text.rangeOfCharacter(from: .newlines) == nil else { return .planner }
        let phrase = text.replacingOccurrences(of: #"(?i)^(?:please |could you |can you )"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[.!?]$"#, with: "", options: .regularExpression)
        let key = phrase.lowercased()
        if ["scroll down", "scroll up", "scroll left", "scroll right"].contains(key) {
            return .instant(.init(summary: phrase.capitalized,
                                  steps: [.scroll(direction: String(key.dropFirst(7)), amount: 1, x: nil, y: nil)]))
        }
        let shortcuts = ["new tab": "cmd+t", "open a new tab": "cmd+t", "next tab": "ctrl+tab",
                         "previous tab": "ctrl+shift+tab", "find on page": "cmd+f", "open the find bar": "cmd+f",
                         "zoom in": "cmd+=", "zoom out": "cmd+-", "go back": "cmd+[", "go forward": "cmd+]"]
        if ScreenAX.browserBundles.contains(bundleID ?? ""), let chord = shortcuts[key] {
            return .instant(.init(summary: phrase.capitalized, steps: [.key(chord, final: false)]))
        }
        let sequence = #/(?i)^(click|press|tap) (.+?) (?:and then|and|then) fill (?:the )?(.+?) with (.+)$/#
        if let match = phrase.wholeMatch(of: sequence),
           let button = namedTarget("\(match.1) \(match.2)"),
           match.4.range(of: #"(?i)\b(?:then|and (?:click|press|tap|fill|open|type|send|save|delete|submit))\b"#, options: .regularExpression) == nil {
            return .clickAndFill(button: button, field: String(match.3), value: String(match.4))
        }
        let fill = #/(?i)^fill (?:the )?(.+?) with (.+)$/#
        if let match = phrase.wholeMatch(of: fill),
           match.2.range(of: #"(?i)\b(?:then|and (?:click|press|tap|fill|open|type|send|save|delete|submit))\b"#, options: .regularExpression) == nil {
            return .fill(field: String(match.1), value: String(match.2))
        }
        if let label = namedTarget(phrase) { return .named(label) }
        return .planner
    }

    static func namedTarget(_ text: String) -> String? {
        guard let prefix = text.range(of: #"(?i)^(?:click|press|tap) (?:on )?(?:the )?"#, options: .regularExpression) else { return nil }
        let label = String(text[prefix.upperBound...])
            .replacingOccurrences(of: #"(?i) button$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"“”"))
        guard !label.isEmpty, label.count <= 64, label.split(separator: " ").count <= 6,
              label.range(of: #"(?i)[,;:\n+]|(\b(and|then|until|while|if|after|before|unless|instead|or|here|there|this|that|twice|enter|return|escape|space|tab|command|option|control|shift)\b)"#, options: .regularExpression) == nil
        else { return nil }
        return label
    }

    static func sensitiveLabel(_ value: String) -> String {
        let normalized = value.precomposedStringWithCompatibilityMapping
        let scalars = normalized.unicodeScalars.filter {
            $0.properties.generalCategory != .format && !$0.properties.isVariationSelector
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func sensitiveKey(_ key: String, focusedTitle: String, appName: String) -> Bool {
        guard let parsed = ScreenKeys.parse(key), [36, 49].contains(parsed.code) else { return false }
        if ScreenSafety.blockedWord(in: focusedTitle) != nil { return true }
        let name = appName.lowercased()
        return ["terminal", "iterm", "warp", "tradingview", "thinkorswim", "trader workstation", "webull"].contains(where: name.contains)
    }
}

/// Fixed, read-only tools. No executable action schema is exposed to the model.
enum WindowReview: String, CaseIterable {
    case developer = "Debug an error"
    case market = "Review a chart"
    case creator = "Edit a story"

    var icon: String {
        switch self {
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .market: return "chart.xyaxis.line"
        case .creator: return "film"
        }
    }

    var instruction: String {
        switch self {
        case .developer:
            return "Locate the first actionable error. Quote its location or short diagnostic, distinguish evidence from a hypothesis, and give one safe verification step. Never repeat credentials, private tokens, or sensitive paths."
        case .market:
            return "Describe the visible instrument, chart interval, timestamp, units and one observable price or volume change only if legible. Flag missing or stale context explicitly. Do not infer live prices, give trade recommendations or propose orders."
        case .creator:
            return "Review the visible draft or timeline. Identify a concrete pacing or clarity issue. Suggest a stronger opening line and one specific cut, retaining the creator’s tone. Do not publish or change anything."
        }
    }

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false,
        "properties": ["observation": ["type": "string"], "interpretation": ["type": "string"], "next": ["type": "string"]],
        "required": ["observation", "interpretation", "next"]
    ]

    static func parse(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8), let values = try? JSONDecoder().decode([String: String].self, from: data),
              values.count == 3 else { return nil }
        let fields = ["observation", "interpretation", "next"].compactMap { values[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.count <= 420 }) else { return nil }
        return fields.joined(separator: "\n\n")
    }
}

/// A preview only refers to the currently observed window. No mouse events,
/// key presses, app activation, script execution or synthetic selection.
struct DryRunTarget: Equatable {
    let point: CGPoint   // Quartz global, top left
    let label: String

    static func resolve(_ action: ScreenAction, snapshot: ScreenSnapshot, bounds: CGRect) -> Self? {
        let point: CGPoint?
        let label: String
        switch action {
        case .click(let spot, let title, _), .doubleClick(let spot, let title, _),
             .drag(let spot, _, let title, _):
            point = spot
            label = title.isEmpty ? "Proposed target" : title
        case .press(let title), .toggle(let title, _), .choose(let title, _):
            let matches = snapshot.controls.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
            guard matches.count == 1 else { return nil }
            point = matches[0].center
            label = title
        case .scroll(let at, _, _):
            point = at ?? CGPoint(x: bounds.midX, y: bounds.midY)
            label = "Scroll here"
        case .fill(let field, _):
            point = snapshot.fieldCenters[field.id]
            label = "Text field"
        default: return nil
        }
        guard let point, point.x.isFinite, point.y.isFinite, bounds.contains(point) else { return nil }
        return Self(point: point, label: String(label.prefix(48)))
    }
}
/// Stop a repeated step or a two-step cycle on unchanged observations.
/// Retain only process-local hashes, never the page or entered text.
struct ScreenRepetitionGuard {
    private var recent: [Int] = []
    mutating func repeats(app: String, controls: [String], page: String, steps: [String]) -> Bool {
        guard !steps.isEmpty else { recent.removeAll(); return false }
        var hash = Hasher()
        hash.combine(app)
        hash.combine(controls)
        hash.combine(page)
        hash.combine(steps)
        recent.append(hash.finalize())
        if recent.count > 5 { recent.removeFirst() }
        let r = Array(recent.reversed())
        return (r.count >= 3 && r[0] == r[1] && r[1] == r[2]) ||
            (r.count == 5 && r[0] == r[2] && r[2] == r[4] && r[1] == r[3])
    }
}
#endif

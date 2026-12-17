#if BIBBLES_DEVELOPER
import Foundation

/// A closed grammar for spoken app tasks (open, arrange). Recognition only:
/// the task itself runs through the normal agent.
enum LiveAppPlan {
    static func parse(_ text: String) -> [AppsStep]? {
        guard text.count <= 300 else { return nil }
        var phrase = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if phrase.hasPrefix("please ") { phrase.removeFirst(7) }
        if phrase.hasSuffix(" please") { phrase.removeLast(7) }
        let pair = phrase.hasSuffix(" side by side")
        if pair { phrase.removeLast(" side by side".count) }
        let clauses = phrase.replacingOccurrences(of: #",? (?:and then|then|and) "#, with: "|", options: .regularExpression)
            .components(separatedBy: "|")
        guard !phrase.contains("|"), clauses.count <= 4, !pair || clauses.count == 2 else { return nil }
        var steps = [AppsStep]()
        var inherited: String?
        for var clause in clauses {
            let verbs = ["open", "launch", "arrange", "put", "move", "tile", "maximize", "maximise", "center", "centre"]
            let explicit = verbs.first { clause.hasPrefix($0 + " ") }
            guard let verb = explicit ?? inherited else { return nil }
            if let explicit { clause.removeFirst(explicit.count + 1) }
            inherited = verb
            var position: AppsPosition?
            if pair {
                guard ["open", "arrange", "put", "tile"].contains(verb) else { return nil }
                position = steps.isEmpty ? .left : .right
            } else if ["maximize", "maximise"].contains(verb) { position = .full }
            else if ["center", "centre"].contains(verb) { position = .center }
            else if let range = clause.range(of: #" (?:on|to|in) (?:the )?(?:left|right|top|bottom)(?: half| side)?$"#, options: .regularExpression) {
                position = [.left, .right, .top, .bottom].first { clause[range].contains($0.rawValue) }
                clause.removeSubrange(range)
            }
            guard position != nil || verb == "open" || verb == "launch",
                  !clause.isEmpty, clause.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }) else { return nil }
            steps.append(AppsStep(action: position == nil ? .open : .arrange, app: clause, position: position))
        }
        return steps
    }
}
#endif

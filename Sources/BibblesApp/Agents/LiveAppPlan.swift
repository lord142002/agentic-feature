#if BIBBLES_DEVELOPER
import Foundation

/// A closed grammar for reversible Live operations. Never execute a parsed prefix.
struct LiveAppPlan {
    let summary: String
    let preview: AppsPreview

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

    init?(_ steps: [AppsStep], snapshot: AppsSnapshot) {
        let apps = Dictionary(grouping: snapshot.running + snapshot.installed) { AppLauncher.normalized($0.name) }
        let aliases = ["chrome": "googlechrome", "vscode": "visualstudiocode"]
        var resolved = [AppsStep]()
        var used = Set<String>()
        for var step in steps {
            let name = AppLauncher.normalized(step.app)
            let key = apps[name] == nil ? aliases[name] ?? name : name
            guard step.action == .open || step.action == .arrange,
                  used.insert(key).inserted, let matches = apps[key], matches.count == 1,
                  let app = matches.first else { return nil }
            step.app = app.name
            resolved.append(step)
        }
        summary = resolved.map { step in
            step.position.map { step.app + " " + $0.phrase } ?? "Open " + step.app
        }.joined(separator: ", ")
        preview = AppsPlanApplier.apply(AppsPlan(summary: summary, steps: resolved), to: snapshot)
        guard !preview.isEmpty, preview.dropped.isEmpty else { return nil }
    }
}
#endif

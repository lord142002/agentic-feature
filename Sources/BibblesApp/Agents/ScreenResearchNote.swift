#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import Foundation

/// A public research deliverable that can be prepared without reading the desktop.
struct ScreenResearchNote {
    let query: String
    let count: Int
    let table: Bool

    init?(_ request: String) {
        let words = ToolGateText.fold(request)
        guard words.range(of: #"^(?:(?:please|can you|could you) )*(?:create|creating|make|making|write|compile|prepare|put)\b"#,
                          options: .regularExpression) != nil,
              let amount = words.range(of: #"\b(?:last|latest|recent|top) [0-9]{1,2}\b"#, options: .regularExpression),
              let count = Int(words[amount].split(separator: " ").last ?? ""), (2...30).contains(count),
              !ScreenAgentDetector.contains(["from this", "on this page", "selected text", "my files", "excel",
                                             "numbers app", "google sheets", "send", "email"], in: words) else { return nil }
        let table = ScreenAgentDetector.contains(["table"], in: words)
        let list = ScreenAgentDetector.contains(["list"], in: words)
        let notes = Self.requestsNotes(words)
        guard (table && notes) || list else { return nil }
        if !notes, words.range(of: #"\b(?:in|into|to) (?:pages|word|slack|notion|a file|a spreadsheet)\b"#,
                               options: .regularExpression) != nil { return nil }
        self.query = request
        self.count = count
        self.table = table
    }

    static func requestsNotes(_ request: String) -> Bool {
        let text = ToolGateText.fold(request)
        return text.range(of: #"\b(?:in|into|to|on) (?:the )?(?:apple )?(?:notes(?: app)?|a new note)\b"#,
                          options: .regularExpression) != nil
    }

    var researchInstruction: String {
        """
        Find exactly \(count) entries if sources support them. Verify dates and scope using the most authoritative public sources available. For match results, use completed competitive matches across competitions unless the user gives another scope. Include full dates, competition, opponent, venue, score and result. For wealth rankings, state the as-of date, currency and source methodology. Sort by estimated personal net worth in descending order, using comparable estimates. Start from a broad global wealth index with at least twice as many candidates as requested. Search additional sources to verify current company leadership and include eligible people farther down the index. Exclude former CEOs and people whose eligibility cannot be established. Identify disagreements or missing evidence instead of filling gaps. Return the source names and relevant facts in compact form.
        """
    }

    var plannerInstruction: String {
        let format = table ? "one make_table action for Apple Notes with one header row and exactly \(count) data rows"
            : "one new_note action with a title on the first line, a scope and as-of line, and exactly \(count) entries numbered 1. through \(count)."
        return "Write \(format) from the supplied public research only. Include a scope and as-of date. Never guess missing entries. Leave the source section to Bibbles. Return no action if the research cannot support the requested count."
    }

    var schema: [String: Any] {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "additionalProperties": false,
             "properties": properties, "required": properties.keys.sorted()]
        }
        let text = ["type": "string"]
        var step: [String: Any] = ["action": ["type": "string", "enum": [table ? "make_table" : "new_note"]]]
        if table {
            step["title"] = text
            step["subtitle"] = text
            step["note"] = text
            step["rows"] = ["type": "array", "items": ["type": "array", "items": text]]
        } else {
            step["text"] = text
        }
        return object(["summary": text, "steps": ["type": "array", "items": object(step)]])
    }

    func deliverable(_ plan: ScreenPlan, sources: [WebSearchSource]) -> ScreenPlan? {
        guard plan.steps.count == 1, !sources.isEmpty else { return nil }
        let action: ScreenStep
        switch plan.steps[0] {
        case .makeTable(var spec) where table:
            let rows = spec.rows
            guard rows.count == count + 1, let header = rows.first, header.count >= 2,
                  header.allSatisfy({ !$0.isEmpty }),
                  rows.dropFirst().allSatisfy({ $0.count == header.count && $0.filter { !$0.isEmpty }.count >= 2 }),
                  Set(rows.dropFirst()).count == count else { return nil }
            spec.app = "Notes"
            spec.sources = sources.map { $0.url.absoluteString }
            action = .makeTable(spec)
        case .newNote(let text) where !table:
            let ranks = text.split(separator: "\n").compactMap { line -> Int? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let marker = trimmed.range(of: #"^[0-9]{1,2}[.)] "#, options: .regularExpression),
                      !trimmed[marker.upperBound...].isEmpty else { return nil }
                return Int(trimmed[marker].prefix(while: \.isNumber))
            }
            guard ranks == Array(1...count) else { return nil }
            let links = sources.map { "\($0.title): \($0.url.absoluteString)" }.joined(separator: "\n")
            action = .newNote(text + "\n\nSources\n" + links)
        default: return nil
        }
        return ScreenPlan(summary: plan.summary, steps: [action], done: true)
    }

    @MainActor
    static func check(inserter: FocusedTextInserter) async {
        struct Result: Encodable {
            let request: String
            let preview: String
            var rows: Int?
            var sourceCount: Int?
        }
        LocalMode.testOverride = true
        defer { LocalMode.testOverride = nil }
        let prompts = [
            "Create a table in Apple Notes of Real Madrid's last 5 football matches",
            "Create a list of the top 10 richest CEOs in Apple Notes"
        ]
        let output = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("research-note-check.json")
        var results: [Result] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for prompt in prompts {
            let session = ScreenAgentSession(text: prompt, app: nil, inserter: inserter, layer: "research_note_check")
            session.start()
            let deadline = ContinuousClock.now.advanced(by: .seconds(170))
            while session.isActive, session.phase != .preview, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            var result = Result(request: prompt, preview: session.preview.lines.map(\.text).joined(separator: "\n"))
            if case .failed(let reason) = session.phase { result = Result(request: prompt, preview: reason) }
            if result.preview.isEmpty { result = Result(request: prompt, preview: "Timed out or no preview") }
            for action in session.preview.actions {
                if case .makeTable(let table) = action {
                    result.rows = table.rows.count - 1
                    result.sourceCount = table.sources.count
                }
                if case .newNote(let body) = action {
                    let parts = body.components(separatedBy: "\nSources\n")
                    result.rows = parts.first?.split(separator: "\n").filter {
                        $0.range(of: #"^[0-9]{1,2}[.)] "#, options: .regularExpression) != nil
                    }.count
                    result.sourceCount = parts.dropFirst().first?.split(separator: "\n").count
                }
            }
            results.append(result)
            try? encoder.encode(results).write(to: output, options: .atomic)
            session.stop()
        }
    }

}
#endif

import Foundation

/// make_table with rows_from: the planner writes only the title and the columns; the light model
/// (DeepSeek) writes the rows, from a web search or from what it knows, and they go straight into
/// the sheet. Rows are written once, by the cheapest model, and the planner never reads them back
/// (21 Dec: every row of a big table was written twice, at the planner's output price, and a search
/// answer was cut at 900 tokens).
struct ScreenTableFill: Equatable {
    enum Source: String, Equatable {
        /// Facts that change (prices, rankings, results, rates): a web search.
        case web
        /// Facts that don't change (countries, capitals, currencies, elements): what the model knows.
        case known
    }

    var source: Source
    /// Exactly which rows to list ("every UN member state with its currency and ISO 4217 code").
    var query: String
    /// The header, in order.
    var columns: [String]
    /// How many rows were asked for (1 to ScreenTable.maxRows).
    var count: Int
    /// "Every country": all the rows there are, up to `count` (21 Dec: asked for every country, the planner
    /// picked 150 and the list stopped partway through the alphabet).
    var all = false

    static let defaultCount = 20
    static let minTokens = 600
    static let maxTokens = 8_000

    /// "web", "search", "known"…: where the rows come from; nil for anything else.
    static func source(_ raw: String?) -> Source? {
        let word = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        switch word {
        case "web", "search", "web_search", "internet", "online", "look_up", "lookup": return .web
        case "known", "knowledge", "general_knowledge", "memory", "model", "facts": return .known
        default: return nil
        }
    }

    /// Room for the rows: about 12 tokens a cell (at least 15 a row) and the sources line; 600 to 8,000.
    /// A 5-row search stays as quick as before; 100 rows of 3 columns get 3,800.
    static func tokenLimit(count: Int, columns: Int) -> Int {
        let perRow = max(15, columns * 12)
        return min(maxTokens, max(minTokens, count * perRow + 200))
    }

    static func system(_ fill: ScreenTableFill, today: String) -> String {
        var lines = [
            "You fill a spreadsheet. Today is \(today).",
            "Write ONLY the rows: one row per line, its cells separated by \" | \", in exactly this column order: "
                + fill.columns.joined(separator: " | ") + ".",
            "No header row, no numbering, no Markdown, no code block, nothing before or after the rows.",
            (fill.all ? "Write every row that matches, all of them (at most \(fill.count)), each once; add none that don't match."
                : "Write \(fill.count) row\(fill.count == 1 ? "" : "s") (fewer only if fewer exist).")
                + " One short value per cell; dates like 13 Dec 2026; numbers and prices as they are written (₹49,999). "
                + "Never put \"|\" inside a cell."
        ]
        switch fill.source {
        case .web:
            lines.append("Use the web search results and the newest facts in them. Never make up a value: leave the cell empty "
                         + "when the results don't have it.")
            lines.append("After the rows, one last line: SOURCES | the site names you used, comma-separated (like 91mobiles.com, Amazon.in).")
        case .known:
            lines.append("Use what you know: well-known facts that don't change. Leave a cell empty when you aren't sure of it.")
        }
        return lines.joined(separator: "\n")
    }

    struct Filled: Equatable {
        var rows: [[String]]
        var sources: [String] = []
        /// The reply ran out of room: the last row it began was left out.
        var cut = false
    }

    /// The rows in the model's reply, each exactly as wide as the header: " | " or tab lines (a Markdown
    /// table too), without a repeated header, code fences or the SOURCES line (read as the sources).
    static func parse(_ text: String, columns: [String], count: Int, cut: Bool = false) -> Filled {
        let width = max(1, columns.count)
        let header = columns.map(fold)
        let limit = max(1, min(count, ScreenTable.maxRows))
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // Out of room: the last line may stop mid-row.
        if cut, let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { lines.remove(at: last) }
        var rows: [[String]] = []
        var sources: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") { continue }
            // Markdown's line under a header: |---|:---|
            if line.allSatisfy({ "|-: \t".contains($0) }) { continue }
            let folded = fold(line)
            if folded.hasPrefix("sources") || folded.hasPrefix("source:") || folded.hasPrefix("source |") {
                let rest = line.drop(while: { $0 != ":" && $0 != "|" }).dropFirst()
                sources += rest.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " |.*")) }
                    .filter { !$0.isEmpty }
                continue
            }
            var cells: [String]
            if line.contains("\t") {
                cells = line.components(separatedBy: "\t")
            } else if line.contains("|") {
                var inner = Substring(line)
                if inner.hasPrefix("|") { inner = inner.dropFirst() }
                if inner.hasSuffix("|") { inner = inner.dropLast() }
                cells = inner.components(separatedBy: "|")
            } else if width == 1 {
                cells = [line]
            } else {
                // A sentence around the rows ("Here are the rows:").
                continue
            }
            cells = cells.map { cell in
                String(cell.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces).prefix(ScreenTable.maxCell))
            }
            cells = Array(cells.prefix(width)) + Array(repeating: "", count: max(0, width - cells.count))
            guard cells.contains(where: { !$0.isEmpty }), cells.map(fold) != header else { continue }
            rows.append(cells)
            if rows.count == limit { break }
        }
        return Filled(rows: rows, sources: sources.prefix(4).map { String($0.prefix(80)) }, cut: cut)
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).lowercased()
    }
}

#if BIBBLES_DEVELOPER
extension ScreenTableFill {
    struct Problem: Error { let message: String }

    /// The rows from the light model (DeepSeek, without thinking first; Haiku when it fails and an
    /// Anthropic key is saved). One call, logged with its real cost (OpenRouter's figure includes the search).
    static func rows(for fill: ScreenTableFill, session: URLSession = .shared) async -> Result<Filled, Problem> {
        let started = Date()
        let prompt = system(fill, today: ScreenAgentPrompt.todayText())
        let messages = [["role": "system", "content": prompt], ["role": "user", "content": "Rows: " + fill.query]]
        let limit = tokenLimit(count: fill.count, columns: fill.columns.count)
        let web = fill.source == .web
        let feature = "table rows" + (web ? " (web)" : "")
        do {
            let (text, cut) = try await LocalBackend.withLightBackup(primary: { () async throws -> (String, Bool) in
                let model = ModelCatalog.selected(.light).id
                var request = try LocalBackend.openRouterChatRequest(model: model, messages: LocalBackend.chatMessages(messages),
                                                                     maxTokens: limit, stream: false, search: web,
                                                                     key: LocalBackend.key(.openrouter), quick: true)
                request.timeoutInterval = requestTimeout
                let data = try await LocalBackend.send(request, provider: "OpenRouter", slot: .openrouter, session: session)
                record(feature, model: model, data: data, started: started)
                return (try WorkerAPI.parseChat(data, mode: .search), ranOutOfRoom(data))
            }, backup: { () async throws -> (String, Bool) in
                let model = ModelCatalog.haiku45.id
                let body = LocalBackend.anthropicBody(model: model, messages: messages, maxTokens: limit, stream: false, search: web)
                var request = try LocalBackend.anthropicRequest(body: body, key: LocalBackend.key(.anthropic))
                request.timeoutInterval = requestTimeout
                let data = try await LocalBackend.send(request, provider: "Anthropic", slot: .anthropic, session: session)
                record(feature + " (backup)", model: model, data: data, started: started)
                return (try WorkerAPI.parseChat(data, mode: .search), ranOutOfRoom(data))
            })
            let filled = parse(text, columns: fill.columns, count: fill.count, cut: cut)
            Diagnostics.log("screen_agent", ["event": "tableRows", "source": fill.source.rawValue, "asked": fill.count,
                                             "rows": filled.rows.count, "columns": fill.columns.count, "cut": cut,
                                             "maxTokens": limit])
            guard !filled.rows.isEmpty else {
                return .failure(Problem(message: web ? "the web search found no rows for “\(fill.query.prefix(80))”"
                                            : "no rows came back for “\(fill.query.prefix(80))”"))
            }
            return .success(filled)
        } catch {
            if LocalBackend.isCancellation(error) { return .failure(Problem(message: "stopped")) }
            return .failure(Problem(message: "couldn't get the table's rows (\(error.localizedDescription))"))
        }
    }

    /// Up to 8,000 tokens to write: more time than a short answer.
    static let requestTimeout: TimeInterval = 120

    /// The reply stopped at its token limit.
    static func ranOutOfRoom(_ data: Data) -> Bool {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let choice = (object?["choices"] as? [[String: Any]])?.first
        let reason = (choice?["finish_reason"] as? String) ?? (object?["stop_reason"] as? String) ?? ""
        return reason == "length" || reason == "max_tokens"
    }

    /// The cost log: OpenRouter's own figure (it includes the web search), else the token estimate.
    private static func record(_ feature: String, model: String, data: Data, started: Date) {
        let usage = LocalCostLog.usage(in: data)
        let cost = AgentPlannerReply.reportedCost(in: data)
            ?? ModelCatalog.estimatedCost(model: model, inputTokens: usage.input, outputTokens: usage.output)
        LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: feature, model: model, inputTokens: usage.input,
                                                      outputTokens: usage.output, cost: cost,
                                                      milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
    }

    /// What the planner reads on the next look.
    static func note(_ filled: Filled, fill: ScreenTableFill, title: String, app: String) -> String {
        var line = "Made the table “\(title)” in \(app): \(filled.rows.count) row\(filled.rows.count == 1 ? "" : "s") "
            + (fill.source == .web ? "found on the web" : "from what's known") + (fill.all ? " (asked for all)" : " (asked for \(fill.count))")
        if filled.cut { line += "; the rest didn't fit in one answer" }
        if !filled.sources.isEmpty { line += "; sources: " + filled.sources.joined(separator: ", ") }
        return line + ". It's done: don't make it again."
    }
}
#endif

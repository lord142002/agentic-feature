import AppKit
import Foundation

/// What an agent task did, kept with its chat reply so the notch island, the
/// chat window and the task history can show a clean result instead of the
/// raw step list: a short title, one headline, the big steps, and a preview
/// of a table it made. Saved with the conversation (older replies have none).
struct AgentTaskCard: Codable, Equatable {
    enum Status: String, Codable {
        case done, stopped, cancelled, failed
        /// Paused at a code, CAPTCHA… waiting for the user (Resume carries on).
        case waiting
        /// The user chose "Stop here" at a code, CAPTCHA…: they finish it.
        case handedOver = "handed_over"

        var label: String {
            switch self {
            case .done: return "Done"
            case .stopped: return "Stopped"
            case .cancelled: return "Cancelled"
            case .failed: return "Problem"
            case .waiting: return "Needs you"
            case .handedOver: return "Your turn"
            }
        }
    }

    struct Step: Codable, Equatable {
        var text: String
        var done: Bool
        /// How long it took, when known.
        var seconds: Int?
    }

    /// A table the task made: the header row first, then a few rows.
    struct Table: Codable, Equatable {
        static let maxRows = 6
        static let maxColumns = 6

        var title: String
        var rows: [[String]]
        /// All rows in the real table (the preview may hold fewer).
        var totalRows: Int

        init(title: String, rows: [[String]]) {
            self.title = title
            let cleaned = rows.map { Array($0.prefix(Self.maxColumns)) }.filter { !$0.isEmpty }
            self.rows = Array(cleaned.prefix(Self.maxRows + 1))
            totalRows = max(0, cleaned.count - 1)
        }

        var header: [String] { rows.first ?? [] }
        var body: [[String]] { Array(rows.dropFirst()) }
    }

    /// Everything needed to make the table again without the web: all rows and the words around them.
    struct TableRecipe: Codable, Equatable {
        static let maxRows = 201
        var title: String
        var rows: [[String]]
        var app: String?
        var subtitle: String?
        var note: String?
        var sources: [String]

        init(title: String, rows: [[String]], app: String? = nil, subtitle: String? = nil, note: String? = nil, sources: [String] = []) {
            self.title = title
            self.rows = Array(rows.prefix(Self.maxRows))
            self.app = app
            self.subtitle = subtitle
            self.note = note
            self.sources = sources
        }
    }

    /// Short name of the task ("Chelsea – last 5 matches table").
    var title: String
    /// One line of what came out ("Made “Chelsea – Last 5 Matches” in Excel").
    var headline: String
    /// A short second line ("2 W · 1 D · 2 L · from the web").
    var detail: String
    var status: Status
    /// The app the result is in ("Excel").
    var app: String?
    var bundleID: String?
    var seconds: Int?
    /// Steps actually done (all parts).
    var stepCount: Int
    var steps: [Step]
    var table: Table?
    /// Where facts came from (site names).
    var sources: [String]
    /// A file the task saved (path).
    var savedFile: String?
    /// The full table, to show it again when its sheet was closed or deleted.
    var recipe: TableRecipe?
    /// A link to what the task made in a connected app (a Notion page).
    var link: String?
    /// The model that planned the task and the task's size ("Haiku 5.5 · small task"). Developer testing.
    var model: String?

    init(title: String, headline: String, detail: String = "", status: Status, app: String? = nil,
         bundleID: String? = nil, seconds: Int? = nil, stepCount: Int = 0, steps: [Step] = [],
         table: Table? = nil, sources: [String] = [], savedFile: String? = nil, link: String? = nil, recipe: TableRecipe? = nil) {
        self.title = title
        self.headline = headline
        self.detail = detail
        self.status = status
        self.app = app
        self.bundleID = bundleID
        self.seconds = seconds
        self.stepCount = stepCount
        self.steps = steps
        self.table = table
        self.sources = sources
        self.savedFile = savedFile
        self.recipe = recipe
        self.link = link
    }

    /// The table to make again: the full recipe, or the preview when it holds every row
    /// (cards saved before recipes existed).
    var tableToRebuild: TableRecipe? {
        if let recipe { return recipe }
        guard let table, !table.body.isEmpty, table.totalRows == table.body.count else { return nil }
        return TableRecipe(title: table.title, rows: table.rows, app: app, sources: sources)
    }

    /// "Excel · 2 steps · 38 s" (task history and the chat sidebar).
    var meta: String {
        var parts: [String] = []
        if let app, !app.isEmpty { parts.append(app) }
        if stepCount > 0 { parts.append("\(stepCount) step\(stepCount == 1 ? "" : "s")") }
        if let seconds { parts.append(Self.duration(seconds)) }
        if let model, !model.isEmpty { parts.append(model) }
        return parts.joined(separator: " · ")
    }

    /// "38 s", "2 min", "1 min 20 s".
    static func duration(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(max(1, seconds)) s" }
        let minutes = seconds / 60, rest = seconds % 60
        return rest == 0 || minutes >= 5 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// Brings the result's app to the front, or shows the saved file.
    func reveal() {
        if let link, let url = URL(string: link), url.scheme == "https" {
            // The Mac app opens its own links when it's installed (Notion does).
            NSWorkspace.shared.open(url)
            return
        }
        if let bundleID, let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate(options: [.activateIgnoringOtherApps])
            return
        }
        if let savedFile {
            let url = URL(fileURLWithPath: savedFile)
            if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]); return }
        }
        if let url = appURL {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The app's own icon, when the Mac has it.
    var appIcon: NSImage? {
        if let url = appURL { return NSWorkspace.shared.icon(forFile: url.path) }
        // A web app Bibbles used through its API (Gmail): its logo from the Connected apps page.
        guard let app, !app.isEmpty else { return nil }
        let slug = app.lowercased().filter { $0.isLetter || $0.isNumber }
        return Bundle.main.url(forResource: slug, withExtension: "png", subdirectory: "AppLogos").flatMap(NSImage.init(contentsOf:))
    }

    /// The app on this Mac: by its ID, or by its name in Applications ("Microsoft Excel").
    var appURL: URL? {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return url }
        guard let app, !app.isEmpty, !app.contains("/") else { return nil }
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(app + ".app")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// What to call the reveal button ("Show table", "Show in Excel").
    var revealTitle: String? {
        if table != nil { return "Show table" }
        if link != nil { return "Open in \(app ?? "browser")" }
        if savedFile != nil, bundleID == nil { return "Show in Finder" }
        if let app, bundleID != nil || appURL != nil { return "Show in \(app)" }
        return nil
    }

    // MARK: Building

    /// Counts status words in the table's last column: "2 W · 1 D · 2 L",
    /// "3 Paid · 1 Unpaid". Nil when that column isn't status words.
    static func tally(_ table: Table?) -> String? {
        guard let table, table.totalRows > 0 else { return nil }
        let values = table.body.compactMap { $0.last?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard values.count == table.body.count else { return nil }
        var counts: [(String, Int)] = []
        for value in values {
            guard value.count <= 10, !value.contains(where: \.isNumber) else { return nil }
            if let index = counts.firstIndex(where: { $0.0.caseInsensitiveCompare(value) == .orderedSame }) {
                counts[index].1 += 1
            } else {
                counts.append((value, 1))
            }
        }
        // Status words repeat; names and free text don't.
        guard counts.count <= 4, counts.count < values.count else { return nil }
        let order = ["w", "win", "won", "d", "draw", "l", "loss", "lost"]
        let sorted = counts.sorted { (order.firstIndex(of: $0.0.lowercased()) ?? 99) < (order.firstIndex(of: $1.0.lowercased()) ?? 99) }
        return sorted.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
    }

    /// A short title from the task's words when the planner gave none.
    static func shortTitle(_ text: String, limit: Int = 48) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard cleaned.count > limit else { return cleaned.prefix(1).uppercased() + cleaned.dropFirst() }
        let cut = cleaned.prefix(limit)
        let words = cut.split(separator: " ").dropLast()
        let short = words.isEmpty ? String(cut) : words.joined(separator: " ")
        return short.prefix(1).uppercased() + short.dropFirst() + "…"
    }

    // MARK: From a text result

    /// Replies written by an agent or a Mac action (older ones had no card).
    static func looksLikeAgentReply(_ text: String) -> Bool {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, reply.count <= 900 else { return false }
        let patterns = [#"^Did \d+ steps?\b"#, #"^Filled \d+ fields?\b"#, #"^Saved .+ in "#, #"^Opened "#,
                        #"^Cancelled\. Nothing was changed"#, #"^Stopped"#, #"^Moved \d+ "#, #"^Plan: \d+ of \d+"#]
        return patterns.contains { reply.range(of: $0, options: .regularExpression) != nil }
    }

    /// A card made from a result's text: the Files and Apps agents, Mac actions,
    /// and Screen agent replies saved before cards existed.
    static func fromSummary(question: String, summary: String, app: String? = nil, bundleID: String? = nil) -> AgentTaskCard {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        let status: Status
        if lower.hasPrefix("cancelled") { status = .cancelled }
        else if lower.contains("stopped") || lower.contains("couldn't") || lower.contains("went wrong") { status = .stopped }
        else { status = .done }

        var steps = 0
        if let range = text.range(of: #"Did (\d+) step"#, options: .regularExpression) {
            steps = Int(text[range].filter(\.isNumber)) ?? 0
        }
        // "Make a table “Chelsea – Last 5 Matches”": the table is the result.
        var tableTitle: String?
        if let range = text.range(of: #"(Make|Made) a table “[^”]+”"#, options: .regularExpression) {
            let found = text[range]
            if let open = found.firstIndex(of: "“") {
                tableTitle = String(found[found.index(after: open)...].dropLast())
            }
        }
        var appName = app
        var appID = bundleID
        if tableTitle != nil, appName == nil {
            appName = lower.contains("numbers") ? "Numbers" : "Excel"
            appID = appName == "Numbers" ? "com.apple.iWork.Numbers" : "com.microsoft.Excel"
        }
        if appName == nil, let range = text.range(of: #"^Opened [^\n]+"#, options: .regularExpression) {
            let name = text[range].dropFirst("Opened ".count).trimmingCharacters(in: .whitespaces)
            if !name.contains("www."), !name.contains("://"), !name.contains("."), name.count <= 30 { appName = name }
        }

        var headline: String
        var detail = ""
        if let tableTitle {
            headline = "Made “\(tableTitle)” in \(appName ?? "Excel")"
            if lower.contains("on the web") { detail = "from the web" }
        } else {
            // "Did 3 steps in 2 parts: A → B → C." keeps the steps; one line otherwise.
            var line = text.replacingOccurrences(of: #"^Did \d+ steps?( in \d+ parts)?:?\s*"#, with: "", options: .regularExpression)
            line = line.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if let stop = line.range(of: " Stopped:") { detail = String(line[stop.upperBound...]).trimmingCharacters(in: .whitespaces); line = String(line[..<stop.lowerBound]) }
            headline = line.count > 90 ? String(line.prefix(89)) + "…" : line
            if headline.isEmpty { headline = shortTitle(question) }
        }
        if status == .cancelled { headline = "Cancelled before it started"; detail = "Nothing was changed" }
        return AgentTaskCard(title: tableTitle ?? shortTitle(question), headline: headline, detail: detail, status: status,
                             app: appName, bundleID: appID, stepCount: steps)
    }
}

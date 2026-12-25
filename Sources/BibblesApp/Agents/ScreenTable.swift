import AppKit
import Foundation

/// make_table: a new spreadsheet made directly through the app's own scripting (Excel, else
/// Numbers, else a CSV file), never by clicking cells one by one. Exact and quick.
enum ScreenTable {
    static let maxRows = 200
    static let maxColumns = 20
    static let maxCell = 200
    static let excelID = "com.microsoft.Excel"
    static let numbersID = "com.apple.iWork.Numbers"

    // MARK: Rows

    /// Rows as the planner wrote them: a list of lists, a list of objects (keys become the header),
    /// or CSV / tab text. An optional separate header goes first. Every row gets the same width.
    static func rows(from raw: Any?, header: Any? = nil) -> [[String]] {
        var rows: [[String]] = []
        if let headerCells = cells(header), !headerCells.isEmpty { rows.append(headerCells) }
        if let list = raw as? [Any] {
            let objects = list.compactMap { $0 as? [String: Any] }
            if !objects.isEmpty, objects.count == list.count {
                // [{"Date": "13 Dec", "Score": "5–0"}, …]: the keys, in the order first seen, are the header.
                var keys: [String] = []
                for object in objects { for key in object.keys.sorted() where !keys.contains(key) { keys.append(key) } }
                if rows.isEmpty { rows.append(keys) }
                rows += objects.map { object in keys.map { cell(object[$0]) } }
            } else {
                rows += list.compactMap(cells)
            }
        } else if let text = raw as? String {
            rows += text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                let separator: Character = trimmed.contains("\t") ? "\t" : (trimmed.contains("|") ? "|" : ",")
                return trimmed.split(separator: separator, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
        }
        rows = rows.filter { row in row.contains { !$0.isEmpty } }.prefix(maxRows).map { Array($0.prefix(maxColumns)) }
        // Empty columns at the end (a trailing comma) are left out.
        let width = rows.map { row in (row.lastIndex { !$0.isEmpty } ?? -1) + 1 }.max() ?? 0
        return rows.map { row in Array(row.prefix(width)) + Array(repeating: "", count: max(0, width - row.count)) }
    }

    private static func cells(_ raw: Any?) -> [String]? {
        guard let list = raw as? [Any] else { return nil }
        return list.map(cell)
    }

    private static func cell(_ value: Any?) -> String {
        switch value {
        case let text as String: return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxCell))
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    /// "B", "AA": a column's letters in Excel.
    static func columnLetters(_ number: Int) -> String {
        var number = number
        var letters = ""
        while number > 0 {
            let remainder = (number - 1) % 26
            letters = String(UnicodeScalar(65 + remainder)!) + letters
            number = (number - 1) / 26
        }
        return letters
    }

    static func appleScriptList(_ rows: [[String]]) -> String {
        "{" + rows.map { row in "{" + row.map { "\"" + ScreenExecutor.appleScriptString($0) + "\"" }.joined(separator: ", ") + "}" }
            .joined(separator: ", ") + "}"
    }

    // MARK: Apps

    enum Target: Equatable { case excel, numbers, csv }

    static func target(preferred: String?, hasExcel: Bool, hasNumbers: Bool) -> Target {
        let wanted = ToolGateText.fold(preferred ?? "")
        if wanted.contains("numbers"), hasNumbers { return .numbers }
        if hasExcel { return .excel }
        return hasNumbers ? .numbers : .csv
    }

    static func appName(preferred: String?) -> String {
        switch target(preferred: preferred, hasExcel: installed(excelID), hasNumbers: installed(numbersID)) {
        case .excel: return "Excel"
        case .numbers: return "Numbers"
        case .csv: return "a CSV file"
        }
    }

    static func installed(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    // MARK: Look

    /// What a column holds, from its header and values: decides alignment, format and colour.
    enum ColumnKind: Equatable { case text, number, date, short, status }

    static let goodWords: Set<String> = ["w", "win", "won", "yes", "done", "pass", "passed", "up", "open", "active", "paid",
                                         "complete", "completed", "available", "in stock", "on time", "✓", "✔", "✅"]
    static let badWords: Set<String> = ["l", "loss", "lost", "no", "fail", "failed", "down", "closed", "overdue", "unpaid",
                                        "cancelled", "canceled", "out of stock", "delayed", "✗", "✘", "❌"]
    static let midWords: Set<String> = ["d", "draw", "drawn", "pending", "maybe", "partial", "in progress", "waiting", "n/a", "tbd"]

    enum Mood { case good, bad, mid }

    static func mood(of value: String) -> Mood? {
        let folded = value.trimmingCharacters(in: .whitespaces).lowercased()
        if goodWords.contains(folded) { return .good }
        if badWords.contains(folded) { return .bad }
        if midWords.contains(folded) { return .mid }
        return nil
    }

    static func isNumber(_ value: String) -> Bool {
        let stripped = value.replacingOccurrences(of: #"[\s,₹$€£¥%+]"#, with: "", options: .regularExpression)
        return !stripped.isEmpty && Double(stripped.replacingOccurrences(of: "−", with: "-")) != nil
    }

    /// "13 Dec 2026", "13 Dec", "Dec 13, 2026", "13/12/2026", "2026-12-13". Not a rating or a decimal ("3.9" showed
    /// as "3 Jan 1900", 21 Dec) and not a size ("14 inch"): a month by name, or day, month and year in numbers.
    static func isDate(_ value: String) -> Bool {
        let month = "(jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sept?(ember)?|oct(ober)?|nov(ember)?|dec(ember)?)\\.?"
        let pattern = "^(\\d{1,2}[ \\-/.]?" + month + "([ \\-/.,]+\\d{2,4})?|" + month + " \\d{1,2}(,? \\d{4})?|"
            + "\\d{1,2}[\\-/.]\\d{1,2}[\\-/.]\\d{2,4}|\\d{4}-\\d{2}-\\d{2})$"
        return value.trimmingCharacters(in: .whitespaces).range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The user asked for Numbers by name ("in Numbers", "Numbers app", "numbers mein"): the planner doesn't always
    /// pass it on (21 Dec: "…in Numbers" was made in Excel).
    static func asksForNumbers(_ request: String) -> Bool {
        request.range(of: #"\b(in|on|using|into|with the)\s+(apple\s+)?numbers\b(?!\s+(of|from|for))|\bnumbers\s+app\b|\bapple\s+numbers\b|(?<!(phone|mobile|contact) )\bnumbers\s+(mein|me|main|pe|par)\b"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func wantsNumbers(_ app: String?) -> Bool { (app ?? "").lowercased().contains("numbers") }

    static func kind(header: String, values: [String]) -> ColumnKind {
        let filled = values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !filled.isEmpty else { return .text }
        func share(_ test: (String) -> Bool) -> Double { Double(filled.filter(test).count) / Double(filled.count) }
        if filled.allSatisfy({ mood(of: $0) != nil }) { return .status }
        if share(isDate) >= 0.6 { return .date }
        if share(isNumber) >= 0.8 { return .number }
        if filled.allSatisfy({ $0.count <= 7 }) { return .short }
        return .text
    }

    static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> String { "{\(red), \(green), \(blue)}" }

    // Bibbles' own look: a violet title, a thin accent stripe, a soft lavender header, light banding,
    // and coloured status pills. Different from a dark banner, and it fits any table.
    static let ink = rgb(43, 36, 82)
    static let violet = rgb(91, 70, 214)
    static let stripe = rgb(161, 140, 255)
    static let lavender = rgb(238, 234, 255)
    static let band = rgb(249, 248, 255)
    static let muted = rgb(112, 108, 140)
    static let moodColors: [Mood: (text: String, fill: String)] = [
        .good: (rgb(22, 128, 82), rgb(225, 246, 235)),
        .bad: (rgb(196, 48, 76), rgb(253, 231, 236)),
        .mid: (rgb(176, 112, 20), rgb(255, 243, 220))
    ]

    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    /// Where things go on the sheet (1-based rows).
    struct Layout: Equatable {
        let titleRow = 1, subtitleRow = 2, stripeRow = 3, header = 5
        let width: Int
        let lastData: Int
        var noteRow: Int?
        var sourcesRow: Int?

        init(spec: ScreenTableSpec) {
            width = spec.rows.first?.count ?? 1
            lastData = header + max(spec.rows.count - 1, 0)
            var next = lastData + 2
            if spec.note != nil { noteRow = next; next += 1 }
            if !spec.sources.isEmpty { sourcesRow = next }
        }
    }

    /// `here`: in the empty sheet in front (`emptyExcelScript` found it), which keeps the name the user knows it by.
    static func excelScript(_ spec: ScreenTableSpec, today: Date = Date(), here: Bool = false) -> String {
        let rows = spec.rows
        let layout = Layout(spec: spec)
        let last = columnLetters(layout.width)
        let h = layout.header, end = layout.lastData
        func range(_ address: String) -> String { "range \"\(address)\" of theSheet" }
        func text(_ value: String) -> String { "\"" + ScreenExecutor.appleScriptString(value) + "\"" }
        var styled: [String] = []
        func style(_ line: String) { styled.append("try\n" + line + "\nend try") }

        let header = rows.first.map { $0.map { $0.uppercased() } } ?? []
        let body = Array(rows.dropFirst())
        // Today's date once: the planner's subtitle may already end with it ("… · 21 Dec 2026 · Made by Bibbles · 21 Dec 2026").
        let date = shortDate(today)
        let subtitle = [spec.subtitle, "Made by Bibbles", spec.subtitle?.contains(date) == true ? nil : date]
            .compactMap { $0 }.joined(separator: "  ·  ")
        var values = [
            "set value of \(range("A\(layout.titleRow)")) to \(text(spec.title))",
            "set value of \(range("A\(layout.subtitleRow)")) to \(text(subtitle))",
            "set value of \(range("A\(h):\(last)\(end)")) to \(appleScriptList([header] + body))"
        ]
        if let row = layout.noteRow, let note = spec.note { values.append("set value of \(range("A\(row)")) to \(text(note))") }
        if let row = layout.sourcesRow {
            values.append("set value of \(range("A\(row)")) to \(text("Sources: " + spec.sources.joined(separator: "  ·  ")))")
        }

        // The whole sheet: clean canvas, one modern font.
        style("set display gridlines of active window to false")
        if !here { style("set name of theSheet to \(text(sheetName(spec.title)))") }
        style("set name of font object of \(range("A1:\(last)\((layout.sourcesRow ?? layout.noteRow ?? end))")) to \"Avenir Next\"")
        // Title and subtitle.
        style("set font size of font object of \(range("A1")) to 22")
        style("set bold of font object of \(range("A1")) to true")
        style("set color of font object of \(range("A1")) to \(violet)")
        style("set row height of \(range("A1")) to 36")
        style("set font size of font object of \(range("A2")) to 11")
        style("set italic of font object of \(range("A2")) to true")
        style("set color of font object of \(range("A2")) to \(muted)")
        // The accent stripe under the title.
        style("set color of interior object of \(range("A3:\(last)3")) to \(stripe)")
        style("set row height of \(range("A3")) to 5")
        style("set row height of \(range("A4")) to 10")
        // Header.
        style("set color of interior object of \(range("A\(h):\(last)\(h)")) to \(lavender)")
        style("set bold of font object of \(range("A\(h):\(last)\(h)")) to true")
        style("set color of font object of \(range("A\(h):\(last)\(h)")) to \(violet)")
        style("set font size of font object of \(range("A\(h):\(last)\(h)")) to 11")
        style("set row height of \(range("A\(h)")) to 28")
        style("set theEdge to get border (\(range("A\(h):\(last)\(h)"))) which border edge bottom\nset weight of theEdge to border weight medium\nset color of theEdge to \(stripe)")
        if end > h {
            // Rows: roomy, centred vertically, light banding, ink text.
            style("set row height of \(range("A\(h + 1):A\(end)")) to 24")
            style("set vertical alignment of \(range("A\(h):\(last)\(end)")) to vertical alignment center")
            style("set color of font object of \(range("A\(h + 1):\(last)\(end)")) to \(ink)")
            for row in stride(from: h + 2, through: end, by: 2) {
                style("set color of interior object of \(range("A\(row):\(last)\(row)")) to \(band)")
            }
            style("set theEdge to get border (\(range("A\(end):\(last)\(end)"))) which border edge bottom\nset weight of theEdge to border weight thin\nset color of theEdge to \(lavender)")
        }
        // Columns: alignment, formats and status pills from what each holds.
        for column in 0..<layout.width {
            let letter = columnLetters(column + 1)
            let cells = body.map { column < $0.count ? $0[column] : "" }
            let span = range("\(letter)\(h):\(letter)\(end)")
            switch kind(header: header[safe: column] ?? "", values: cells) {
            case .number:
                style("set horizontal alignment of \(span) to horizontal align right")
            case .date:
                style("set horizontal alignment of \(span) to horizontal align center")
                if end > h { style("set number format of \(range("\(letter)\(h + 1):\(letter)\(end)")) to \"d mmm yyyy\"") }
            case .short:
                style("set horizontal alignment of \(span) to horizontal align center")
                if end > h { style("set bold of font object of \(range("\(letter)\(h + 1):\(letter)\(end)")) to true") }
            case .status:
                style("set horizontal alignment of \(span) to horizontal align center")
                for (index, value) in cells.enumerated() {
                    guard let mood = mood(of: value), let colors = moodColors[mood] else { continue }
                    let cell = range("\(letter)\(h + 1 + index)")
                    style("set color of interior object of \(cell) to \(colors.fill)")
                    style("set color of font object of \(cell) to \(colors.text)")
                    style("set bold of font object of \(cell) to true")
                }
            case .text:
                style("set horizontal alignment of \(span) to horizontal align left")
                if column == 0, end > h { style("set bold of font object of \(range("A\(h + 1):A\(end)")) to true") }
            }
        }
        // Footer: the note and the sources, small and quiet.
        for row in [layout.noteRow, layout.sourcesRow].compactMap({ $0 }) {
            style("set font size of font object of \(range("A\(row)")) to 10")
            style("set italic of font object of \(range("A\(row)")) to true")
            style("set color of font object of \(range("A\(row)")) to \(muted)")
        }
        // Widths: fitted to the table (not the title), plus breathing room.
        style("autofit columns of \(range("A\(h):\(last)\(end)"))")
        for column in 1...layout.width {
            style("set column width of column \(column) of theSheet to ((column width of column \(column) of theSheet) + 4)")
        }
        style("select \(range("A1"))")

        return """
        tell application id "\(excelID)"
        activate
        \(here ? "set theSheet to active sheet" : "set newBook to make new workbook\nset theSheet to active sheet of newBook")
        \(values.joined(separator: "\n"))
        \(styled.joined(separator: "\n"))
        end tell
        """
    }

    /// Excel sheet names: up to 31 characters, none of : \ / ? * [ ].
    static func sheetName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: ":\\/?*[]")).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Table" : String(cleaned.prefix(31))
    }

    // MARK: The empty sheet in front

    /// Whether the sheet in front has nothing at all in it: no cell, no picture or chart, not locked. A script of its own: if
    /// the app doesn't know one of these words, the answer is no and the table is made in a new file, as always.
    static let emptyExcelScript = """
        tell application id "\(excelID)"
        with timeout of 5 seconds
        if (count of workbooks) is 0 then return "none"
        set theSheet to active sheet
        set usedCells to used range of theSheet
        if (count of rows of usedCells) is not 1 or (count of columns of usedCells) is not 1 then return "used"
        if ((formula of usedCells) as text) is not "" then return "used"
        if (count of shapes of theSheet) is not 0 then return "used"
        if protect contents of theSheet then return "locked"
        return "empty"
        end timeout
        end tell
        """

    /// The same for Numbers: only one table on the sheet, with nothing in it.
    static let emptyNumbersScript = """
        tell application id "\(numbersID)"
        with timeout of 5 seconds
        if (count of documents) is 0 then return "none"
        tell active sheet of front document
        if (count of iWork items) is not 1 or (count of tables) is not 1 then return "used"
        if (count of (cells of table 1 whose value is not missing value)) is not 0 then return "used"
        end tell
        return "empty"
        end timeout
        end tell
        """

    /// Asks an app that already runs. Anything but a clear yes is a no: what the user has is never written over.
    @MainActor
    private static func isEmptyInFront(_ bundleID: String, _ source: String) async -> Bool {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return false }
        let answer = await Task.detached(priority: .userInitiated) { () -> String in
            guard let script = NSAppleScript(source: source) else { return "noScript" }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let error { return "error \(error[NSAppleScript.errorNumber] as? Int ?? 0)" }
            return result.stringValue ?? "nothing"
        }.value
        Diagnostics.log("live", ["tableSheet": answer])
        return answer == "empty"
    }

    static func numbersScript(_ spec: ScreenTableSpec, here: Bool = false) -> String {
        let rows = spec.rows
        let width = rows.first?.count ?? 1
        var lines = [
            "tell application id \"\(numbersID)\"",
            "    activate",
            here ? "    set newDoc to front document" : "    set newDoc to make new document",
            "    tell table 1 of active sheet of newDoc",
            "        try",
            "            set name to \"\(ScreenExecutor.appleScriptString(spec.title))\"",
            "        end try",
            "        set row count to \(max(rows.count, 2))",
            "        set column count to \(max(width, 1))"
        ]
        for (r, row) in rows.enumerated() {
            for (c, value) in row.enumerated() where !value.isEmpty {
                lines.append("        set value of cell \(c + 1) of row \(r + 1) to \"\(ScreenExecutor.appleScriptString(value))\"")
            }
        }
        lines += ["    end tell", "end tell"]
        return lines.joined(separator: "\n")
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { value in
                value.contains(",") || value.contains("\"") || value.contains("\n")
                    ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
            }.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    /// Makes the sheet and shows it. nil when it worked; otherwise what went wrong. `usesEmpty`: in the sheet in front when it
    /// is empty (25 Dec: the user had a new sheet added for a table, and the table came in another file).
    @MainActor
    static func make(_ spec: ScreenTableSpec, usesEmpty: Bool = false) async -> String? {
        switch target(preferred: spec.app, hasExcel: installed(excelID), hasNumbers: installed(numbersID)) {
        case .excel:
            var here = false
            if usesEmpty { here = await isEmptyInFront(excelID, emptyExcelScript) }
            return await run(excelScript(spec, here: here), app: "Excel")
        case .numbers:
            var here = false
            if usesEmpty { here = await isEmptyInFront(numbersID, emptyNumbersScript) }
            return await run(numbersScript(spec, here: here), app: "Numbers")
        case .csv:
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            let safe = spec.title.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            let url = folder.appendingPathComponent((safe.isEmpty ? "Table" : safe) + ".csv")
            do { try csv(spec.rows).write(to: url, atomically: true, encoding: .utf8) } catch { return "couldn't save the table" }
            NSWorkspace.shared.open(url)
            return nil
        }
    }

    /// Runs off the main thread: Excel can take a while to start, and the panel stays responsive.
    private static func run(_ source: String, app: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let script = NSAppleScript(source: source) else { return "couldn't prepare the table for \(app)" }
            var error: NSDictionary?
            _ = script.executeAndReturnError(&error)
            guard let error else { return nil }
            let number = error[NSAppleScript.errorNumber] as? Int ?? 0
            if number == -1743 || number == -1744 {
                return "Bibbles isn't allowed to control \(app): System Settings → Privacy & Security → Automation → Bibbles → turn on \(app)"
            }
            return "\(app) didn't make the table (" + (error[NSAppleScript.errorMessage] as? String ?? "error \(number)") + ")"
        }.value
    }
}

/// A make_table step: the rows (the first is the header), plus the words around the table.
struct ScreenTableSpec: Equatable {
    var title: String
    var rows: [[String]]
    var app: String? = nil
    /// One short line under the title ("Competitive matches · as of 15 Dec").
    var subtitle: String? = nil
    /// A line under the table explaining something ("Score is Real Madrid's goals first").
    var note: String? = nil
    /// Where the facts came from (site names).
    var sources: [String] = []
    /// Rows Bibbles has written by the light model (from the web or from what it knows) before making the
    /// table; `rows` then holds only the header until they come.
    var fill: ScreenTableFill? = nil
}

extension ScreenTableSpec {
    /// Live's make_table call: the same table the agent makes. Live's fields come as text, so rows (and the
    /// header and sources) may be a JSON array written as text, CSV / tab lines, or a list.
    static func live(_ args: [String: Any]) -> ScreenTableSpec? {
        func value(_ key: String) -> Any? {
            guard let text = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return args[key] }
            if text.hasPrefix("["), let data = text.data(using: .utf8),
               let list = try? JSONSerialization.jsonObject(with: data) as? [Any] { return list }
            return text.isEmpty ? nil : text
        }
        func text(_ key: String, _ limit: Int) -> String? {
            guard let text = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return String(text.prefix(limit))
        }
        let rows = ScreenTable.rows(from: value("rows"), header: value("header"))
        guard !rows.isEmpty else { return nil }
        var sources: [String] = []
        if let list = value("sources") as? [Any] {
            sources = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else if let line = value("sources") as? String {
            sources = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return ScreenTableSpec(title: text("title", 80) ?? "Table", rows: rows, app: text("app", 40),
                               subtitle: text("subtitle", 120), note: text("note", 200),
                               sources: sources.filter { !$0.isEmpty }.prefix(4).map { String($0.prefix(80)) })
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

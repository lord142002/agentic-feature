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

    static func excelScript(_ rows: [[String]]) -> String {
        let width = rows.first?.count ?? 1
        let last = columnLetters(width)
        return """
        tell application id "\(excelID)"
            activate
            set newBook to make new workbook
            set theSheet to active sheet of newBook
            set value of range "A1:\(last)\(rows.count)" of theSheet to \(appleScriptList(rows))
            try
                set bold of font object of range "A1:\(last)1" of theSheet to true
            end try
            try
                autofit columns of range "A1:\(last)\(rows.count)" of theSheet
            end try
        end tell
        """
    }

    static func numbersScript(_ rows: [[String]]) -> String {
        let width = rows.first?.count ?? 1
        var lines = [
            "tell application id \"\(numbersID)\"",
            "    activate",
            "    set newDoc to make new document",
            "    tell table 1 of active sheet of newDoc",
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

    /// Makes the sheet and shows it. nil when it worked; otherwise what went wrong.
    @MainActor
    static func make(title: String, rows: [[String]], preferred: String?) async -> String? {
        switch target(preferred: preferred, hasExcel: installed(excelID), hasNumbers: installed(numbersID)) {
        case .excel: return await run(excelScript(rows), app: "Excel")
        case .numbers: return await run(numbersScript(rows), app: "Numbers")
        case .csv:
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            let url = folder.appendingPathComponent((safe.isEmpty ? "Table" : safe) + ".csv")
            do { try csv(rows).write(to: url, atomically: true, encoding: .utf8) } catch { return "couldn't save the table" }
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

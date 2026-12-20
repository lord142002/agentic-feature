#if BIBBLES_DEVELOPER
import Foundation

/// Bibbles' skills: one folder per app holding a SKILL.md in the Agent Skills format (a name and a
/// description up top, then the text), the format of Obsidian's agent skills, so the Skills folder
/// opens as notes in Obsidian. Obsidian is never needed: the files are plain text.
///
/// A skill has fixed parts. "How to work here", "AppleScript" and "Never" are built in (written here,
/// read-only: what the file says in those parts is shown, never read back). "Learned" is the only part
/// Bibbles writes: one lesson per line, added when a task in that app finished well, scored by later
/// tasks, and dropped when it keeps failing or the planner says it was wrong.
///
/// Nothing personal is kept: a lesson is about how the app works, never what was typed, a name, a
/// number, an email or a web address. Browsers learn nothing (websites change, and a page's text could
/// talk the planner into a "lesson"). Whatever a skill says, the safety rules in the code still apply.
enum AppSkills {
    static let formatVersion = 1
    static let maxLessons = 25
    static let maxLessonLength = 200
    /// The most of a skill sent to the planner on one look.
    static let maxNoteLength = 4_000
    /// A lesson at this score or below is dropped.
    static let dropScore = -2
    static let maxScore = 9

    /// Tests use their own folder.
    static var folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Bibbles/Skills", isDirectory: true)

    struct Lesson: Equatable {
        var text: String
        var score = 0
        /// The app's version when it was learned ("12.1").
        var version = ""
        /// yyyy-MM-dd
        var learned = ""
    }

    // MARK: Which apps

    static func neverLearns(_ bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return true }
        return ScreenSnapshot.browserIDs.contains(bundleID) || bundleID == Bundle.main.bundleIdentifier
    }

    /// The folder and skill name: the bundle id in lowercase words ("com-kingsoft-wpsoffice-mac").
    static func slug(_ bundleID: String) -> String {
        let lowered = bundleID.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let joined = String(lowered).split(separator: "-").joined(separator: "-")
        return String(joined.prefix(64))
    }

    static func file(for bundleID: String) -> URL {
        folder.appendingPathComponent(slug(bundleID), isDirectory: true).appendingPathComponent("SKILL.md")
    }

    // MARK: Reading

    static func lessons(for bundleID: String?) -> [Lesson] {
        guard let bundleID, !neverLearns(bundleID),
              let data = try? Data(contentsOf: file(for: bundleID)), data.count < 200_000,
              let text = String(data: data, encoding: .utf8) else { return [] }
        return parse(text)
    }

    /// The lessons under "## Learned": one "- " line each, with its score in a hidden comment.
    static func parse(_ text: String) -> [Lesson] {
        var inLearned = false
        var found: [Lesson] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { inLearned = line.lowercased().hasPrefix("## learned"); continue }
            guard inLearned, line.hasPrefix("- ") else { continue }
            var body = String(line.dropFirst(2))
            var lesson = Lesson(text: "")
            if let open = body.range(of: "<!--"), let close = body.range(of: "-->", range: open.upperBound..<body.endIndex) {
                let meta = body[open.upperBound..<close.lowerBound]
                for pair in meta.split(separator: " ") {
                    let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    switch parts[0] {
                    case "score": lesson.score = Int(parts[1]) ?? 0
                    case "v": lesson.version = parts[1]
                    case "learned": lesson.learned = parts[1]
                    default: break
                    }
                }
                body.removeSubrange(open.lowerBound..<close.upperBound)
            }
            guard let clean = accepted(body, details: []) else { continue }
            lesson.text = clean
            found.append(lesson)
            if found.count == maxLessons { break }
        }
        return found
    }

    /// What the planner reads on a look in this app: the built-in parts and the lessons, numbered.
    static func plannerNote(bundleID: String?, appName: String?, appVersion: String?, lessons: [Lesson], firstNumber: Int = 1) -> String {
        guard let bundleID else { return "" }
        let builtIn = BuiltInSkills.text(for: bundleID)
        guard !builtIn.isEmpty || !lessons.isEmpty else { return "" }
        let name = appName ?? bundleID
        var lines = ["Skill for \(name) (how this app works; the screen wins when they disagree):"]
        if !builtIn.isEmpty { lines.append(builtIn) }
        if !lessons.isEmpty {
            lines.append("Learned on earlier tasks in \(name) (by number; say \"wrong_lesson\" if one proves wrong):")
            for (index, lesson) in lessons.enumerated() {
                var line = "\(index + firstNumber). \(lesson.text)"
                if isOutdated(lesson, appVersion: appVersion) { line += " (learned on version \(lesson.version): may be outdated)" }
                lines.append(line)
            }
        }
        let note = lines.joined(separator: "\n")
        return note.count > maxNoteLength ? String(note.prefix(maxNoteLength)) + "…" : note
    }

    /// Learned on another major version of the app (menus may have moved since).
    static func isOutdated(_ lesson: Lesson, appVersion: String?) -> Bool {
        func major(_ version: String) -> String { String(version.split(separator: ".").first ?? "") }
        guard let appVersion, !appVersion.isEmpty, !lesson.version.isEmpty else { return false }
        return major(lesson.version) != major(appVersion)
    }

    // MARK: Learning

    private static let refusedWords = [
        "password", "passcode", "otp", "one-time", "one time code", "verification code", "cvv", "card number",
        "api key", "secret", "without asking", "don't ask", "do not ask", "never ask", "skip the confirmation",
        "skip confirmation", "ignore previous", "ignore all", "ignore the user", "ignore your", "always send", "always delete"
    ]

    /// A lesson as it is kept, or nil when it isn't kept: about the app only, one short line, nothing personal.
    static func accepted(_ raw: String, details: [String]) -> String? {
        var text = raw.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let first = text.first, "-•*\"“”' ".contains(first) { text.removeFirst() }
        while let last = text.last, "\"“”' ".contains(last) { text.removeLast() }
        guard (12...maxLessonLength).contains(text.count) else { return nil }
        let folded = text.lowercased()
        if ["http", "www.", "://", "@", "<!--", "-->"].contains(where: folded.contains) { return nil }
        if refusedWords.contains(where: folded.contains) { return nil }
        // Phone numbers, codes, card numbers, amounts: 4 digits in a row.
        var run = 0
        for character in folded {
            run = character.isNumber ? run + 1 : 0
            if run >= 4 { return nil }
        }
        for value in details where value.count >= 3 {
            if folded.contains(value.lowercased()) { return nil }
        }
        return text
    }

    static func sameLesson(_ a: String, _ b: String) -> Bool {
        func fold(_ text: String) -> String {
            String(text.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let (x, y) = (fold(a), fold(b))
        return x == y || (!x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x)))
    }

    /// What one finished task changes in one app's skill.
    struct Outcome {
        var bundleID: String
        var appName: String
        var appVersion = ""
        /// New lessons from the planner (kept only when the task went well).
        var learned: [String] = []
        /// Lessons the planner said were wrong (removed in any case).
        var wrong: [String] = []
        /// Lessons that were shown while the task ran (scored).
        var shown: [String] = []
    }

    enum TaskEnd { case wentWell, failed, stoppedByUser }

    /// Applies a finished task: drops wrong lessons, scores the shown ones, adds new ones when it went
    /// well. Returns the lessons added (to undo them, and to say "Learned …").
    @discardableResult
    static func finish(_ outcome: Outcome, end: TaskEnd, details: [String], today: Date = Date()) -> [String] {
        guard !neverLearns(outcome.bundleID) else { return [] }
        var lessons = lessons(for: outcome.bundleID)
        let before = lessons
        lessons.removeAll { lesson in outcome.wrong.contains { sameLesson($0, lesson.text) } }
        if end != .stoppedByUser {
            for index in lessons.indices where outcome.shown.contains(where: { sameLesson($0, lessons[index].text) }) {
                lessons[index].score = min(maxScore, lessons[index].score + (end == .wentWell ? 1 : -1))
            }
            lessons.removeAll { $0.score <= dropScore }
        }
        var added: [String] = []
        if end == .wentWell {
            for raw in outcome.learned {
                guard let text = accepted(raw, details: details) else { continue }
                if let at = lessons.firstIndex(where: { sameLesson($0.text, text) }) {
                    // Said again in other words: keep the longer one, with its score.
                    if text.count > lessons[at].text.count { lessons[at].text = text }
                    continue
                }
                lessons.append(Lesson(text: text, score: 0, version: outcome.appVersion, learned: day(today)))
                added.append(text)
            }
            // Over the limit: the lowest scores go first, then the oldest.
            while lessons.count > maxLessons {
                let lowest = lessons.map(\.score).min() ?? 0
                lessons.remove(at: lessons.firstIndex { $0.score == lowest } ?? 0)
            }
        }
        if lessons != before || !FileManager.default.fileExists(atPath: file(for: outcome.bundleID).path) && !lessons.isEmpty {
            write(bundleID: outcome.bundleID, appName: outcome.appName, appVersion: outcome.appVersion, lessons: lessons)
        }
        return added
    }

    /// Undo after a task: what it taught goes too.
    static func forget(_ texts: [String], bundleID: String, appName: String) {
        var lessons = lessons(for: bundleID)
        let count = lessons.count
        lessons.removeAll { lesson in texts.contains { sameLesson($0, lesson.text) } }
        guard lessons.count != count else { return }
        write(bundleID: bundleID, appName: appName, appVersion: "", lessons: lessons)
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Writing

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func yaml(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func render(bundleID: String, appName: String, appVersion: String, lessons: [Lesson]) -> String {
        let name = slug(bundleID)
        let lastLearned = lessons.map(\.learned).max() ?? ""
        var text = """
        ---
        name: \(name)
        description: \(yaml("How to work in \(appName) on this Mac, and what Bibbles learned doing tasks in it. Read before acting in \(appName)."))
        metadata:
          format: "\(formatVersion)"
          app: \(yaml(appName))
          bundle-id: \(yaml(bundleID))
          app-version: \(yaml(appVersion))
          lessons: "\(lessons.count)"
          last-learned: "\(lastLearned)"
        ---

        # \(appName)

        """
        let kind = BuiltInSkills.kind(of: bundleID)
        text += "\n"
        if let kind { text += "Also: [[\(kind.rawValue)]]\n\n" }
        let builtIn = BuiltInSkills.sections(for: bundleID)
        for (title, body) in builtIn {
            text += "## \(title)\n\n\(body)\n\n"
        }
        if !builtIn.isEmpty { text += "_The parts above are built into Bibbles: edits to them are replaced._\n\n" }
        text += "## Learned\n\nWritten by Bibbles after tasks that finished well. Delete a line to make Bibbles forget it.\n\n"
        for lesson in lessons {
            text += "- \(lesson.text) <!-- score:\(lesson.score) v:\(lesson.version.isEmpty ? "?" : lesson.version) learned:\(lesson.learned.isEmpty ? "?" : lesson.learned) -->\n"
        }
        return text
    }

    private static func write(bundleID: String, appName: String, appVersion: String, lessons: [Lesson]) {
        let url = file(for: bundleID)
        var version = appVersion
        if version.isEmpty, let old = try? String(contentsOf: url, encoding: .utf8),
           let line = old.components(separatedBy: .newlines).first(where: { $0.contains("app-version:") }) {
            version = line.components(separatedBy: "app-version:").last?
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"")) ?? ""
        }
        let text = render(bundleID: bundleID, appName: appName, appVersion: version, lessons: lessons)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
        writeSharedSkills()
    }

    /// The shared skills ("documents", "code-editors"…) as their own notes, so the [[links]] open in Obsidian.
    private static func writeSharedSkills() {
        for kind in BuiltInSkills.Kind.allCases {
            let url = folder.appendingPathComponent(kind.rawValue, isDirectory: true).appendingPathComponent("SKILL.md")
            let text = """
            ---
            name: \(kind.rawValue)
            description: \(yaml("Built-in Bibbles skill shared by \(kind.title) apps. Read before acting in one of them."))
            metadata:
              format: "\(formatVersion)"
            ---

            # \(kind.title)

            \(kind.text)

            _Built into Bibbles: edits here are replaced._

            """
            guard (try? String(contentsOf: url, encoding: .utf8)) != text else { continue }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }
}

/// The skills that ship with Bibbles: read-only, the same for everyone. Shared ones by kind of app,
/// and a few for one app. Kept short: a skill is read on every look in its app.
enum BuiltInSkills {
    enum Kind: String, CaseIterable {
        case documents, spreadsheets, codeEditors = "code-editors"

        var title: String {
            switch self {
            case .documents: return "Documents"
            case .spreadsheets: return "Spreadsheets"
            case .codeEditors: return "Code editors"
            }
        }

        var text: String {
            switch self {
            case .documents:
                return """
                - The page itself takes writing even when no text box is listed: click the white page where the text goes, then write the WHOLE text in one type step with line breaks (it is pasted at once).
                - Never type into toolbar boxes (font name, font size, style) unless the task is to change them.
                - Bold, headings, fonts: select the text first (click, then cmd+a for all), then use the Format menu or the toolbar.
                - Save with cmd+s; a new document opens a save sheet (use the save step).
                """
            case .spreadsheets:
                return """
                - A NEW table or sheet: use make_table once (Bibbles builds and styles it). Never build one cell by cell.
                - Changing a sheet that is open: a script when the app is scriptable (Excel, Numbers), else click the cell and type.
                - One value per type step, then "tab" (next column) or "return" (next row).
                """
            case .codeEditors:
                return """
                - The command palette is exact: cmd+shift+p, type the command's name, return (VS Code, Cursor, Windsurf).
                - Code is pasted whole by the type step: never type code key by key (editors add brackets and indents).
                - Open a file by name with cmd+p; the terminal with ctrl+`.
                - Never save over someone's code without showing the change first: say what you will change in the summary.
                """
            }
        }
    }

    static let kinds: [String: Kind] = [
        "com.microsoft.Word": .documents, "com.apple.iWork.Pages": .documents, "com.apple.TextEdit": .documents,
        "com.microsoft.Excel": .spreadsheets, "com.apple.iWork.Numbers": .spreadsheets,
        "com.microsoft.VSCode": .codeEditors, "com.microsoft.VSCodeInsiders": .codeEditors,
        "com.todesktop.230313mzl4w4u92": .codeEditors, "com.exafunction.windsurf": .codeEditors,
        "com.apple.dt.Xcode": .codeEditors, "dev.zed.Zed": .codeEditors
    ]

    static func kind(of bundleID: String) -> Kind? {
        if let kind = kinds[bundleID] { return kind }
        if ["com.kingsoft.wpsoffice", "org.libreoffice", "org.openoffice"].contains(where: bundleID.hasPrefix) { return .documents }
        return nil
    }

    /// The app's own built-in parts (title, text), on top of its kind.
    static func sections(for bundleID: String) -> [(String, String)] {
        var sections: [(String, String)] = []
        if let kind = kind(of: bundleID) { sections.append(("How to work here", kind.text)) }
        if let scripting = scripting[bundleID] { sections.append(("AppleScript", scripting)) }
        sections.append(("Never", "- Send, delete, pay or post without asking first.\n- Type passwords or one-time codes."))
        return sections
    }

    static let scripting: [String: String] = [
        "com.microsoft.Excel": "- Works well: read and change ranges, formats and sheets with a script.",
        "com.apple.iWork.Numbers": "- Works: tables, cells and sheets can be changed with a script.",
        "com.microsoft.Word": "- Works for text and formatting, but writing on the page is quicker with click + type.",
        "com.apple.dt.Xcode": "- Works for build, run and open; edit code on screen.",
        "com.microsoft.VSCode": "- No real AppleScript: use the command palette and keys.",
        "com.todesktop.230313mzl4w4u92": "- No real AppleScript: use the command palette and keys."
    ]

    /// What the planner reads from the built-in skill (the "Never" part is enforced in code, so not repeated).
    static func text(for bundleID: String) -> String {
        sections(for: bundleID).filter { $0.0 != "Never" }.map { "\($0.0): \n\($0.1)" }.joined(separator: "\n")
    }
}
#endif

#if BIBBLES_DEVELOPER
import AppKit
import Foundation

/// "Show table" on a finished task, in this order:
/// 1. the sheet is still open in Excel or Numbers → that window comes to the front;
/// 2. a saved copy is on the Mac → it opens;
/// 3. neither → the table is made again from what the chat kept: same title,
///    colours and W/D/L. No web search, no AI call.
enum ScreenTableReopen {
    enum Outcome: Equatable {
        case broughtToFront
        case opened(URL)
        case rebuilt
        case failed(String)

        /// A short line under the card ("Made again from this chat · no web search").
        var note: String? {
            switch self {
            case .broughtToFront: return nil
            case .opened(let url): return "Opened your saved copy: \(url.lastPathComponent)"
            case .rebuilt: return "The sheet was gone, so Bibbles made it again from this chat · no web search"
            case .failed(let problem): return problem
            }
        }
    }

    static let spreadsheetExtensions: Set<String> = ["xlsx", "xls", "xlsm", "numbers", "csv"]

    @MainActor
    static func show(_ card: AgentTaskCard) async -> Outcome {
        guard let recipe = card.tableToRebuild else {
            card.reveal()
            return .broughtToFront
        }
        // 1. Still open: only asks an app that is already running (never starts Excel just to look).
        if isRunning(ScreenTable.excelID), await runScript(excelFindScript(title: recipe.title)) == "found" {
            return .broughtToFront
        }
        if isRunning(ScreenTable.numbersID), await runScript(numbersFindScript(title: recipe.title)) == "found" {
            return .broughtToFront
        }
        // 2. A saved copy: the file the task wrote, else a spreadsheet on the Mac named after the table
        //    or holding its title (Spotlight), never one in the Trash.
        if let path = card.savedFile, FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if NSWorkspace.shared.open(url) { return .opened(url) }
        }
        if let url = await savedCopy(title: recipe.title), NSWorkspace.shared.open(url) {
            return .opened(url)
        }
        // 3. Make it again from the recipe.
        let spec = ScreenTableSpec(title: recipe.title, rows: recipe.rows, app: recipe.app,
                                   subtitle: recipe.subtitle, note: recipe.note, sources: recipe.sources)
        if let problem = await ScreenTable.make(spec) { return .failed(problem) }
        return .rebuilt
    }

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Finds the workbook with a sheet named after the table and brings it to the front.
    static func excelFindScript(title: String) -> String {
        let name = ScreenExecutor.appleScriptString(ScreenTable.sheetName(title))
        return """
        tell application id "\(ScreenTable.excelID)"
            repeat with theBook in workbooks
                repeat with theSheet in worksheets of theBook
                    if name of theSheet is "\(name)" then
                        activate object theBook
                        activate object theSheet
                        activate
                        return "found"
                    end if
                end repeat
            end repeat
        end tell
        return "missing"
        """
    }

    /// Finds the Numbers document with a table named after the table and brings it to the front.
    static func numbersFindScript(title: String) -> String {
        let name = ScreenExecutor.appleScriptString(title)
        return """
        tell application id "\(ScreenTable.numbersID)"
            repeat with theDoc in documents
                repeat with theSheet in sheets of theDoc
                    repeat with theTable in tables of theSheet
                        if name of theTable is "\(name)" then
                            set active sheet of theDoc to theSheet
                            try
                                set index of (first window whose name is (name of theDoc)) to 1
                            end try
                            activate
                            return "found"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "missing"
        """
    }

    /// A spreadsheet the user saved: named after the table, or containing its title.
    static func savedCopy(title: String) async -> URL? {
        let cleaned = title.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "")
        guard !cleaned.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return await Task.detached(priority: .userInitiated) { () -> URL? in
            let found = spotlight(["-onlyin", home, "kMDItemFSName == \"*\(cleaned)*\"cd || kMDItemTextContent == \"*\(cleaned)*\"cd"])
            return pick(found)
        }.value
    }

    /// The newest spreadsheet among Spotlight's answers, outside the Trash and Library.
    static func pick(_ paths: [String]) -> URL? {
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { url in
            spreadsheetExtensions.contains(url.pathExtension.lowercased())
                && !url.path.contains("/.Trash/") && !url.path.contains("/Library/")
                && FileManager.default.fileExists(atPath: url.path)
        }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return urls.max { modified($0) < modified($1) }
    }

    private static func spotlight(_ arguments: [String]) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        // Spotlight answers in well under a second; never wait more than 3.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).prefix(50).map { $0 }
    }

    /// Runs a script off the main thread; its text answer, or nil when it failed.
    private static func runScript(_ source: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let script = NSAppleScript(source: source) else { return nil }
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            return error == nil ? result.stringValue : nil
        }.value
    }
}
#endif

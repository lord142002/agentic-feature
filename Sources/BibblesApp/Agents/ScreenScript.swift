#if BIBBLES_DEVELOPER
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// Working through an app's own scripting (AppleScript), like an expert: read what is there,
// change it in one go, read it back. No clicks, and the user's app needn't be in front.
// Kept free of AppKit so the checks can be tested on their own.

/// A script step as the planner wrote it.
enum ScreenScriptStep: Equatable {
    /// AppleScript for one app. `about`: what it does, in a few words, for the step list.
    case run(app: String, code: String, about: String)
    /// The app's own scripting words (its dictionary) that match `query`.
    case terms(app: String, query: String)

    var app: String {
        switch self {
        case let .run(app, _, _), let .terms(app, _): return app
        }
    }
}

/// A checked script step, ready to run.
struct ScreenScriptTask: Equatable {
    enum Kind: Equatable {
        case run(code: String, about: String)
        case terms(query: String)
    }

    let appName: String
    /// The app bundle (for its dictionary).
    let bundlePath: String
    let kind: Kind
    /// Changes something in the app (set, make, sort…); false for a script that only reads.
    var changes = false
    /// Sends, deletes, saves, closes or prints: the user says OK first.
    var asksFirst = false
}

enum ScreenScriptGuard {
    enum Verdict: Equatable {
        case blocked(String)
        case runs(changes: Bool, asksFirst: Bool)
    }

    static let maxLength = 8_000

    /// Apps never scripted: they could reach anything on the Mac (keystrokes, the shell, files,
    /// passwords, settings). Files have their own checked tools; settings their own steps.
    static let neverScripted: Set<String> = [
        "system events", "terminal", "iterm", "iterm2", "finder", "system settings", "system preferences",
        "keychain access", "passwords", "script editor", "automator", "shortcuts", "1password", "1password 7",
        "bitwarden", "lastpass", "console", "activity monitor", "disk utility", "migration assistant",
        "osascript", "bibbles"
    ]

    /// Never in a script, whatever the app: running other code, reaching other apps or the
    /// network, typing keys, passwords, quitting or erasing.
    static let blockedPhrases: [[String]] = [
        ["do", "shell", "script"], ["do", "script"], ["do", "javascript"], ["run", "script"], ["load", "script"],
        ["store", "script"], ["keystroke"], ["key", "code"], ["password"], ["passwords"], ["open", "location"],
        ["quit"], ["empty", "trash"], ["erase"], ["shut", "down"], ["restart"], ["log", "out"],
        ["system", "attribute"], ["using", "terms", "from"], ["path", "to", "keychain"], ["choose", "file"],
        ["display", "dialog"], ["do", "visual", "basic"], ["run", "vb", "macro"], ["run", "macro"], ["call", "method"],
        ["open", "for", "access"], ["read", "file"], ["read", "posix"], ["list", "folder"], ["list", "disks"],
        ["mount", "volume"], ["clipboard"], ["use", "framework"], ["current", "application"], ["info", "for"]
    ]

    /// The user says OK first: these send, delete, overwrite or put something out of the Mac.
    static let askFirstWords: Set<String> = ["send", "delete", "remove", "save", "close", "print", "publish",
                                             "share", "forward", "reply", "post", "submit", "purchase", "buy"]

    /// Commands that change something (a script without any of them only reads).
    static let changeWords: Set<String> = [
        "set", "make", "delete", "remove", "move", "duplicate", "save", "close", "insert", "clear", "sort",
        "copy", "paste", "open", "create", "add", "apply", "merge", "autofit", "send", "print", "import",
        "export", "replace", "fill", "calculate", "select", "reveal", "play", "pause", "increment", "convert",
        "publish", "share", "forward", "reply", "post", "rename", "mark", "complete", "cut", "undo", "redo"
    ]

    /// Checks a script for `allowed` (the app's names and bundle id, any case).
    static func check(_ code: String, allowed: [String]) -> Verdict {
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blocked("the script is empty") }
        guard code.count <= maxLength else { return .blocked("the script is too long (at most \(maxLength) characters)") }
        // Raw Apple Event codes can do anything the words would: never.
        if code.contains("«") || code.contains("»") || code.contains("<<event") {
            return .blocked("raw Apple Event codes («event …») aren't allowed: use the app's own words")
        }
        let names = Set(allowed.map(normalized))
        let named = targets(in: code)
        guard !named.isEmpty else { return .blocked("a script must start with tell application \"…\" (its app, in quotes)") }
        // An app named any other way (a variable) can't be checked.
        let mentions = skeletonWords(code).filter { $0 == "application" || $0 == "app" }.count
        guard mentions <= named.count else { return .blocked("name the app in quotes, as tell application \"…\"") }
        for target in named {
            let name = normalized(target)
            if neverScripted.contains(name) { return .blocked("Bibbles never scripts \(target)") }
            if !names.contains(name) {
                return .blocked("a script may only talk to its own app, not “\(target)”: use another step for that app")
            }
        }
        let words = skeletonWords(code)
        for phrase in blockedPhrases where contains(words, phrase) {
            return .blocked("“\(phrase.joined(separator: " "))” is never run in a script")
        }
        let used = Set(words)
        return .runs(changes: !used.isDisjoint(with: changeWords), asksFirst: !used.isDisjoint(with: askFirstWords))
    }

    /// Every app the script names: `application "X"`, `app "X"`, `application id "…"`.
    static func targets(in code: String) -> [String] {
        let pattern = #"\b(?:application|app)\s+(?:id\s+)?"([^"]{1,120})""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(code.startIndex..., in: code)
        return regex.matches(in: code, range: range).compactMap { match in
            Range(match.range(at: 1), in: code).map { String(code[$0]) }
        }
    }

    /// The script's words outside strings and comments, lower case ("set value of cell" …).
    static func skeletonWords(_ code: String) -> [String] {
        var out = ""
        var index = code.startIndex
        var inString = false
        var blockDepth = 0
        var lineComment = false
        while index < code.endIndex {
            let char = code[index]
            let next = code.index(after: index)
            let following: Character? = next < code.endIndex ? code[next] : nil
            if lineComment {
                if char == "\n" || char == "\r" { lineComment = false; out.append(" ") }
            } else if blockDepth > 0 {
                if char == "(" && following == "*" { blockDepth += 1; index = next }
                else if char == "*" && following == ")" { blockDepth -= 1; index = next }
            } else if inString {
                if char == "\\" { if next < code.endIndex { index = next } }
                else if char == "\"" { inString = false; out.append(" ") }
            } else if char == "\"" {
                inString = true
            } else if char == "(" && following == "*" {
                blockDepth = 1
                index = next
            } else if char == "-" && following == "-" {
                lineComment = true
            } else if char == "#" {
                lineComment = true
            } else {
                out.append(char)
            }
            index = code.index(after: index)
        }
        return out.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func normalized(_ name: String) -> String {
        var text = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".app") { text.removeLast(4) }
        return text
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for start in 0...(words.count - phrase.count) where Array(words[start..<start + phrase.count]) == phrase {
            return true
        }
        return false
    }
}

/// Whether an app's AppleScript can do real work, or only the basics every app has (open, close,
/// quit, print). Read once per app version from its dictionary (sdef, about a second, done while
/// Bibbles looks at the app the first time) and remembered, so the planner is never offered scripts
/// for an app that can't do the task and Bibbles never waits on a script that was bound to fail.
enum ScreenScriptDepth {
    enum Depth: String { case rich, basic }

    static let storeKey = "ScreenAgent.scriptDepth"
    /// Tests use their own defaults.
    static var defaults: UserDefaults = .standard
    /// Words every scriptable app has (the Standard and Text suites): they don't do an app's real work.
    static let standardWords: Set<String> = [
        "open", "close", "save", "print", "quit", "count", "delete", "duplicate", "exists", "make", "move", "get", "set",
        "run", "reopen", "activate", "launch", "application", "document", "window", "item", "color", "attachment",
        "paragraph", "word", "character", "attribute run", "text", "file", "print settings", "rich text", "select"
    ]
    /// App-specific commands and classes needed to call the scripting "rich".
    static let richFrom = 3

    static func key(bundleID: String, version: String) -> String { bundleID + "|" + version }
    private static let lock = NSLock()
    private static var unreadableStore: Set<String> = []
    private static var unreadable: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return unreadableStore }
        set { lock.lock(); unreadableStore = newValue; lock.unlock() }
    }

    static func depth(of entries: [ScreenScriptTerms.Entry]) -> Depth {
        let own = entries.filter { $0.kind != .enumeration && !standardWords.contains($0.name.lowercased()) }
        return own.count >= richFrom ? .rich : .basic
    }

    static func cached(bundleID: String, version: String) -> Depth? {
        (defaults.dictionary(forKey: storeKey)?[key(bundleID: bundleID, version: version)] as? String).flatMap(Depth.init(rawValue:))
    }

    static func remember(_ depth: Depth, bundleID: String, version: String) {
        var all = defaults.dictionary(forKey: storeKey) ?? [:]
        if all.count > 300 { all = [:] }
        all[key(bundleID: bundleID, version: version)] = depth.rawValue
        defaults.set(all, forKey: storeKey)
    }

    static func identity(bundlePath: String) -> (bundleID: String, version: String)? {
        guard let info = Bundle(url: URL(fileURLWithPath: bundlePath))?.infoDictionary,
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
        return (bundleID, info["CFBundleShortVersionString"] as? String ?? "")
    }

    /// From memory only (no waiting): false when the app's scripting is known to be basic.
    static func knownBasic(bundlePath: String) -> Bool {
        guard let id = identity(bundlePath: bundlePath) else { return false }
        return cached(bundleID: id.bundleID, version: id.version) == .basic
    }

    /// Whether to offer scripts for this app: its Info.plist says scriptable and its dictionary has
    /// real words. Read the first time (at most `within` seconds; unknown counts as scriptable).
    static func isUseful(bundlePath: String, within: Double = 2) async -> Bool {
        guard ScreenScriptableApps.isScriptable(bundlePath: bundlePath) else { return false }
        guard let id = identity(bundlePath: bundlePath) else { return true }
        if let known = cached(bundleID: id.bundleID, version: id.version) { return known == .rich }
        let key = key(bundleID: id.bundleID, version: id.version)
        // Couldn't be read: not tried again until Bibbles restarts (never a wait on every look).
        guard !unreadable.contains(key) else { return true }
        guard let data = await ScreenScriptRunner.dictionary(bundlePath: bundlePath, timeout: within) else {
            unreadable.insert(key)
            return true
        }
        let depth = depth(of: ScreenScriptTerms.entries(fromSdef: data))
        remember(depth, bundleID: id.bundleID, version: id.version)
        Diagnostics.log("screen_agent", ["event": "scriptDepth", "app": id.bundleID, "depth": depth.rawValue])
        return depth == .rich
    }
}

/// How long a script may run before Bibbles stops it and uses the screen: most finish in under a
/// second, so a quick one gets 10 s (not 30: a script waiting on a hidden dialog looked frozen);
/// one that opens, saves, exports or loops over many cells gets 30 s.
enum ScreenScriptTiming {
    static let quick: Double = 10
    static let slow: Double = 30
    static let slowWords = ["export", "save", "open ", "convert", "repeat", "print", "import", "render", "every ", "duplicate"]

    static func timeout(for code: String) -> Double {
        let folded = code.lowercased()
        return slowWords.contains(where: folded.contains) ? slow : quick
    }
}

/// Whether an app can be scripted: its Info.plist says so.
enum ScreenScriptableApps {
    static func isScriptable(info: [String: Any]) -> Bool {
        if let enabled = info["NSAppleScriptEnabled"] as? Bool, enabled { return true }
        if let enabled = info["NSAppleScriptEnabled"] as? String, ["yes", "true", "1"].contains(enabled.lowercased()) { return true }
        return info["OSAScriptingDefinition"] is String
    }

    static func isScriptable(bundlePath: String) -> Bool {
        let plist = URL(fileURLWithPath: bundlePath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return false }
        return isScriptable(info: info)
    }
}

/// An app's scripting dictionary (from `sdef`), cut down to what matches the planner's words.
enum ScreenScriptTerms {
    struct Entry: Equatable {
        enum Kind: String { case command, `class`, enumeration }
        let kind: Kind
        let name: String
        let about: String
        /// Properties (classes), parameters (commands) or values (enumerations).
        var parts: [String]
    }

    static func entries(fromSdef data: Data) -> [Entry] {
        let reader = SdefReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        _ = parser.parse()
        return reader.entries
    }

    /// Lines for the planner: entries whose name or description has a word of `query`, at most `limit` characters.
    static func summary(_ entries: [Entry], query: String, limit: Int = 3_500) -> String {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 }
        func score(_ entry: Entry) -> Int {
            let name = entry.name.lowercased()
            let about = entry.about.lowercased()
            let parts = entry.parts.joined(separator: " ").lowercased()
            return words.reduce(0) { total, word in
                total + (name.contains(word) ? 4 : 0) + (about.contains(word) ? 1 : 0) + (parts.contains(word) ? 1 : 0)
            }
        }
        let picked: [Entry]
        if words.isEmpty {
            picked = entries.filter { $0.kind == .command }
        } else {
            picked = entries.map { ($0, score($0)) }.filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        var lines: [String] = []
        var size = 0
        for entry in picked {
            var line = "\(entry.kind.rawValue) “\(entry.name)”"
            if !entry.about.isEmpty { line += ": " + String(entry.about.prefix(120)) }
            if !entry.parts.isEmpty {
                let label = entry.kind == .command ? "parameters" : entry.kind == .class ? "properties" : "values"
                line += " · \(label): " + entry.parts.prefix(25).joined(separator: ", ")
            }
            guard size + line.count < limit else { break }
            lines.append(line)
            size += line.count + 1
        }
        return lines.isEmpty ? "(no matching words in its dictionary: try other words, or an empty query for its commands)"
            : lines.joined(separator: "\n")
    }

    private final class SdefReader: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        private var current: Entry?
        private var depth = 0
        private var entryDepth = 0

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            depth += 1
            let name = attributes["name"] ?? ""
            switch element {
            case "command", "class", "class-extension", "enumeration", "record-type":
                guard current == nil else { return }
                let kind: Entry.Kind = element == "command" ? .command : element == "enumeration" ? .enumeration : .class
                let title = name.isEmpty ? (attributes["extends"] ?? "") : name
                guard !title.isEmpty else { return }
                current = Entry(kind: kind, name: title, about: attributes["description"] ?? "", parts: [])
                entryDepth = depth
            case "property", "parameter", "enumerator", "element":
                guard current != nil else { return }
                let part = element == "element" ? "elements: " + (attributes["type"] ?? "") : name
                if !part.isEmpty, current!.parts.count < 40 { current!.parts.append(part) }
            case "direct-parameter":
                if current != nil, let type = attributes["type"] { current!.parts.append("(direct: \(type))") }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if let entry = current, depth == entryDepth {
                entries.append(entry)
                current = nil
            }
            depth -= 1
        }
    }
}

/// What a script's run says, in words the planner can act on.
enum ScreenScriptOutcome {
    /// osascript's error text → a line for "Already done" (nil: not a known kind of failure).
    static func problem(_ stderr: String, app: String) -> String {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("-1743") || text.lowercased().contains("not authorized") || text.lowercased().contains("not allowed to send") {
            return "\(app) doesn't let Bibbles script it (Automation is off for it). Do it with screen steps instead."
        }
        if text.contains("-1712") || text.lowercased().contains("timed out") {
            return "\(app) didn't answer the script in time (it may be showing a dialog): look at the screen."
        }
        if text.contains("-600") || text.lowercased().contains("isn't running") {
            return "\(app) isn't running: open it first."
        }
        return String(text.prefix(600))
    }

    /// What to do after a failed script: a wrong word or a typo is worth one fixed try; a timeout,
    /// Automation off, or a second failure goes straight to the screen (no waiting on more scripts).
    static func next(_ stderr: String, failures: Int, max: Int) -> String {
        let text = stderr.lowercased()
        let hopeless = text.contains("-1743") || text.contains("not authorized") || text.contains("not allowed to send")
            || text.contains("-1712") || text.contains("timed out")
        if hopeless || failures >= max {
            return "\nDon't script this app again on this task: do it with screen steps now."
        }
        return "\nFix it once (script_terms gives the app's exact words), or do it with screen steps."
    }

    /// A result for the planner, cut to `limit` characters.
    static func result(_ stdout: String, limit: Int = 6_000) -> String {
        let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "(no result)" }
        return text.count > limit ? String(text.prefix(limit)) + " … (cut: read less at once)" : text
    }
}
/// After typing into a box: does the box show what was typed? (A dialog's old "0" left in front of
/// "50", or nothing at all.) Only short values are checked; text added to a longer text is fine.
enum ScreenTypedCheck {
    static func problem(typed: String, shown: String) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, typed.count <= 60, !typed.contains("\n") else { return nil }
        let ok: Bool
        if let wanted = number(typed) {
            ok = number(shown) == wanted || shown.lowercased().contains(typed.lowercased()) && number(shown) == nil
        } else {
            ok = shown.lowercased().contains(typed.lowercased())
        }
        guard !ok else { return nil }
        let seen = shown.isEmpty ? "nothing" : "“" + (shown.count > 40 ? String(shown.prefix(40)) + "…" : shown) + "”"
        return "After typing “\(typed)”, the box shows \(seen): select all in it (cmd+a) and type “\(typed)” again before going on."
    }

    private static func number(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "₹", with: "").trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }
}

/// Runs a checked script with osascript (or reads a dictionary with sdef), off the main thread,
/// stopped after `timeout` seconds. macOS asks the user once per app ("Bibbles wants to control …").
enum ScreenScriptRunner {
    struct Output: Equatable {
        let status: Int32
        let out: String
        let err: String
    }

    static func run(_ code: String, timeout: Double = 30) async -> Output {
        await launch("/usr/bin/osascript", ["-s", "s", "-"], input: Data(code.utf8), timeout: timeout)
    }

    static func dictionary(bundlePath: String, timeout: Double = 15) async -> Data? {
        let output = await launch("/usr/bin/sdef", [bundlePath], input: nil, timeout: timeout)
        guard output.status == 0, !output.out.isEmpty else { return nil }
        return Data(output.out.utf8)
    }

    private static func launch(_ tool: String, _ arguments: [String], input: Data?, timeout: Double) async -> Output {
        await Task.detached { () -> Output in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            do { try process.run() } catch { return Output(status: -1, out: "", err: "couldn't start \(tool)") }
            if let input { stdin.fileHandleForWriting.write(input) }
            try? stdin.fileHandleForWriting.close()
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            // Read while it runs, so a long result can't fill the pipe and stall it.
            final class Box: @unchecked Sendable { var data = Data() }
            let out = Box()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global().async { out.data = stdout.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            let err = stderr.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            process.waitUntilExit()
            timer.cancel()
            let timedOut = process.terminationReason == .uncaughtSignal
            return Output(status: process.terminationStatus, out: String(decoding: out.data.prefix(400_000), as: UTF8.self),
                          err: timedOut ? "timed out" : String(decoding: err.prefix(4_000), as: UTF8.self))
        }.value
    }
}
#endif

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

    /// A result for the planner, cut to `limit` characters.
    static func result(_ stdout: String, limit: Int = 6_000) -> String {
        let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "(no result)" }
        return text.count > limit ? String(text.prefix(limit)) + " … (cut: read less at once)" : text
    }
}
/// After typing into a box: does the box show what was typed? (A dialog's old "0" left in front of
/// "50", or nothing at all.) Only short values are checked; text added to a longer text is fine.
/// The menu bar as the planner reads it (22 Dec, asked for: fewer tokens, and commands before hunting through panels).
/// One line per menu ("Edit: Undo | Redo | Paste (greyed)"), a submenu's items together ("Import ▸ (Media… | Timeline…)"):
/// the same items and paths as one line per item, in fewer words. When the menu bar is longer than what is shown, the
/// items whose words the task uses ("Change Clip Speed…" for "set the clip speed") are always in. DaVinci Resolve: its
/// menus were about 3,000 tokens a look, and a command a part needed was past the first 250 items.
enum ScreenMenuLines {
    /// Items the task's words name, shown however far down the menu bar they are (at most this many).
    static let maxNamed = 40
    /// Words too common to say which command is meant (verbs every request has, filler, Hinglish filler).
    static let commonWords: Set<String> = [
        "the", "and", "for", "with", "from", "into", "onto", "this", "that", "then", "than", "them", "your", "you", "all",
        "any", "its", "are", "was", "but", "not", "can", "out", "off", "too", "set", "put", "get", "use", "make", "open",
        "new", "add", "show", "one", "two", "please", "pls", "also", "just", "now", "app", "kar", "karo", "kro", "krdo",
        "kardo", "aur", "hai", "yeh", "isko", "usko", "mein", "par", "bhi", "wala", "wali"]

    /// The words of a task that may name a command: lowercased, three letters or more, not only digits, no plural s.
    static func words(_ text: String) -> Set<String> {
        var found = Set<String>()
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = stem(String(raw))
            guard word.count >= 3, word.contains(where: \.isLetter), !commonWords.contains(word) else { continue }
            found.insert(word)
        }
        return found
    }

    /// "files" → "file", "clips" → "clip"; "class", "bus", "zoom" stay as they are.
    static func stem(_ word: String) -> String {
        guard word.count >= 5, word.hasSuffix("s"), !word.hasSuffix("ss") else { return word }
        return String(word.dropLast())
    }

    /// The items shown: all when they fit; else the ones the task's words name first (a word few items have, such as
    /// "speed", counts more than one many have, such as "clip"), then the rest in menu bar order, up to the limit.
    static func shown(_ menus: [(path: [String], enabled: Bool)], words: Set<String>, limit: Int) -> Set<Int> {
        guard menus.count > limit else { return Set(menus.indices) }
        var shown = Set<Int>()
        if !words.isEmpty {
            // The menu's own name ("Timeline") isn't counted: it would name everything in it.
            let shared = menus.map { Self.words($0.path.dropFirst().joined(separator: " ")).intersection(words) }
            var items: [String: Int] = [:]
            for found in shared { for word in found { items[word, default: 0] += 1 } }
            let named = shared.enumerated().compactMap { index, found -> (index: Int, score: Double)? in
                found.isEmpty ? nil : (index, found.reduce(0) { $0 + 1 / Double(items[$1] ?? 1) })
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            for entry in named.prefix(min(maxNamed, limit)) { shown.insert(entry.index) }
        }
        for index in menus.indices where shown.count < limit { shown.insert(index) }
        return shown
    }

    /// The lines, in menu bar order.
    static func lines(_ menus: [(path: [String], enabled: Bool)], words: Set<String> = [], limit: Int) -> [String] {
        let shown = shown(menus, words: words, limit: limit)
        var lines: [String] = []
        var menu: String?
        var entries: [String] = []
        var submenu: [String] = []
        var subEntries: [String] = []
        func closeSubmenu() {
            guard !subEntries.isEmpty else { return }
            let name = submenu.joined(separator: " ▸ ")
            entries.append(name + " ▸ " + (subEntries.count == 1 ? subEntries[0] : "(" + subEntries.joined(separator: " | ") + ")"))
            subEntries = []
        }
        func closeMenu() {
            closeSubmenu()
            if let menu, !entries.isEmpty { lines.append(menu + ": " + entries.joined(separator: " | ")) }
            entries = []
        }
        for index in menus.indices where shown.contains(index) {
            let path = menus[index].path
            guard path.count >= 2, let top = path.first, let name = path.last else { continue }
            if top != menu {
                closeMenu()
                menu = top
                submenu = []
            }
            let entry = name + (menus[index].enabled ? "" : " (greyed)")
            let middle = Array(path.dropFirst().dropLast())
            if middle.isEmpty {
                closeSubmenu()
                submenu = []
                entries.append(entry)
            } else {
                if middle != submenu {
                    closeSubmenu()
                    submenu = middle
                }
                subEntries.append(entry)
            }
        }
        closeMenu()
        return lines
    }

    /// A path as a planner may copy it from the lines: "Import ▸ Media…" in one part, "(Media…", "Paste (greyed)".
    static func cleaned(_ path: [String]) -> [String] {
        path.flatMap { $0.components(separatedBy: "▸") }
            .map { raw -> String in
                var part = raw.trimmingCharacters(in: .whitespaces)
                if part.hasSuffix("(greyed)") { part = String(part.dropLast("(greyed)".count)).trimmingCharacters(in: .whitespaces) }
                if part.hasPrefix("("), !part.contains(")") { part.removeFirst() }
                if part.hasSuffix(")"), !part.contains("(") { part.removeLast() }
                return part.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
    }

    /// The item a planner's menu path means: that path; else the only item with its last name (written under another
    /// menu, or with a level left out); else, of several with that name, the only one under the menu it named.
    static func item(_ path: [String], in menus: [(path: [String], enabled: Bool)],
                     normalized: (String) -> String) -> (path: [String], enabled: Bool)? {
        let key = cleaned(path).map(normalized)
        guard let name = key.last, !name.isEmpty else { return nil }
        if let exact = menus.first(where: { $0.path.map(normalized) == key }) { return exact }
        let named = menus.filter { normalized($0.path.last ?? "") == name }
        if named.count == 1 { return named[0] }
        let underMenu = named.filter { normalized($0.path.first ?? "") == key.first }
        return underMenu.count == 1 ? underMenu[0] : nil
    }
}

/// Which action guides a look's message carries (22 Dec, asked for: fewer tokens). A guide the app in front calls for
/// stays while that app is in front; one only the request's words called for leaves after `idleLooks` looks in which
/// no step used it, when it is one that often comes from a passing word ("test files" on the Desktop, "mark", "play").
/// DaVinci Resolve: "test files" put the files guide (~590 tokens) into all 23 looks. A step that needs a guide that
/// left brings it back (the look is asked again with it, as before); the email and notes guides never leave, as
/// their steps often come last in a task.
struct ScreenGuideUse<Guide: Hashable> {
    static var idleLooks: Int { 3 }
    private(set) var lastUsed: [Guide: Int] = [:]

    /// This look's guides. `request`: from the request's words; `app`: from the app in front; `leaving`: the guides
    /// that may leave when unused.
    mutating func guides(round: Int, request: Set<Guide>, app: Set<Guide>, leaving: Set<Guide>) -> Set<Guide> {
        for guide in app { lastUsed[guide] = round }
        for guide in request where lastUsed[guide] == nil { lastUsed[guide] = round }
        return Set(lastUsed.filter { !leaving.contains($0.key) || round - $0.value <= Self.idleLooks }.map(\.key))
    }

    /// A plan's steps used these guides (or a look was asked again with them).
    mutating func used(_ guides: Set<Guide>, round: Int) {
        for guide in guides { lastUsed[guide] = max(lastUsed[guide] ?? round, round) }
    }
}

/// A drag as a person does it, for apps that ignore a quick one (22 Dec, DaVinci Resolve: a clip dragged from the
/// Media Pool in 0.4 s didn't land on the timeline). Press, hold a moment, a small first move (the app starts its
/// drag), a pause, the way across, a pause over the target with a small move (so it knows something is over it),
/// then let go. The model only says from where to where.
enum ScreenDragPath {
    /// The hold after pressing, before the first move.
    static let holdNanoseconds: UInt64 = 200_000_000

    /// Each point to move to, and how long to wait there.
    static func points(from: CGPoint, to: CGPoint) -> [(point: CGPoint, pause: UInt64)] {
        let dx = to.x - from.x, dy = to.y - from.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance >= 1 else { return [(to, 250_000_000)] }
        func along(_ length: CGFloat) -> CGPoint {
            CGPoint(x: from.x + dx * length / distance, y: from.y + dy * length / distance)
        }
        var path: [(point: CGPoint, pause: UInt64)] = []
        // The first move: past the few points apps wait for before a press becomes a drag, in three small steps.
        let lift = min(8, distance / 3)
        for step in 1...3 { path.append((along(lift * CGFloat(step) / 3), step == 3 ? 150_000_000 : 40_000_000)) }
        // The way across: about 12 points a step, 16 ms each (at most a second).
        let steps = max(8, min(60, Int((distance - lift) / 12)))
        for step in 1...steps {
            path.append((along(lift + (distance - lift) * CGFloat(step) / CGFloat(steps)), step == steps ? 200_000_000 : 16_000_000))
        }
        // Over the target: a small move and back, then let go.
        path.append((CGPoint(x: to.x + 2, y: to.y), 60_000_000))
        path.append((to, 250_000_000))
        return path
    }
}

/// A box Bibbles typed into and pressed Return in, read back afterwards: the app's own word that the value is set.
/// 22 Dec, DaVinci Resolve: with nothing to show for it, the planner went back three looks to show a zoom it had set,
/// and the check at the end couldn't see two values in panels no longer open (it passed them unseen).
enum ScreenReadBack {
    static let prefix = "Read back from the app: "

    /// Numbers only (a speed, a size, a volume): not a web address or a search, which say nothing about a setting.
    static func applies(typed: String) -> Bool {
        typed.count <= 30 && !typed.contains("\n") && ScreenTypedCheck.number(typed) != nil
    }

    /// The history line: what was typed and what the box shows now (the box's name when the app gives one).
    static func line(typed: String, shown: String, box: String) -> String {
        prefix + "typed “\(typed)” and pressed Return; " + (box.isEmpty ? "the box" : "the “\(box)” box")
            + " now shows “\(Self.shown(shown))”"
    }

    /// The box kept what was typed (a number the same number however it is written: 150 → 150.00).
    static func kept(typed: String, shown: String) -> Bool {
        !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ScreenTypedCheck.problem(typed: typed, shown: shown) == nil
    }

    /// After Return the box shows something else: the app didn't take it (out of range, or the box went back).
    static func notKept(typed: String, shown: String) -> String {
        "After typing “\(typed)” and pressing Return, the box shows “\(Self.shown(shown))”: the app didn't keep it "
            + "(it may be out of range, or the box went back). Look at it before going on."
    }

    /// For the check at the end: the values, after the text read from the screen.
    static func forChecker(_ lines: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        return "\n\nValues the app itself reported right after Bibbles typed them and pressed Return (exact):\n"
            + lines.suffix(12).joined(separator: "\n")
    }

    private static func shown(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 40 ? String(text.prefix(40)) + "…" : text
    }
}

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
        if number(typed) != nil {
            return "After typing “\(typed)”, the box shows \(seen): " + numberBoxHow(typed)
        }
        return "After typing “\(typed)”, the box shows \(seen): select all in it (cmd+a) and type “\(typed)” again before going on."
    }

    /// 22 Dec, DaVinci Resolve: "200" typed after one click on a number box that changes when dragged went nowhere,
    /// again and again (19 looks). Such a box takes typing only after a double-click.
    static func numberBoxHow(_ typed: String) -> String {
        "a number box that changes when dragged (the pointer shows ↔ over it) takes typing only after a double-click: "
            + "double-click the box (click with \"double\": true), select all (cmd+a), type “\(typed)” and press return, "
            + "in one answer."
    }

    /// Typed where no text box said it had the keyboard: a number (a speed, a position, a level) may have gone nowhere.
    static func blindNote(typed: String) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, typed.count <= 20, number(typed.replacingOccurrences(of: "%", with: "")) != nil else { return nil }
        return "Typed “\(typed)” where no text box reported the keyboard: if the box still shows its old number on this "
            + "screenshot, it didn't take: " + numberBoxHow(typed)
    }

    static func number(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "₹", with: "").trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }

    /// A value a one-line box takes (a name, a number, a timecode), not a message or a letter.
    static func isOneLineValue(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.count <= 60 && !text.contains("\n")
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

    static func dictionary(bundlePath: String) async -> Data? {
        let output = await launch("/usr/bin/sdef", [bundlePath], input: nil, timeout: 15)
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

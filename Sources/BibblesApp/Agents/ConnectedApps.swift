#if BIBBLES_DEVELOPER
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An app the agent can reach through its own API (via Composio): exact and off-screen,
/// where clicking in the app is slow and can go wrong. Developer builds only for now;
/// at launch the Composio key moves to the Bibbles server.
struct ConnectedApp: Identifiable, Equatable {
    /// Composio's toolkit slug ("notion", "gmail"); tool names start with it in capitals.
    let slug: String
    let name: String
    let about: String
    /// The Mac app's bundle ID, when the service has one (shown on the card).
    var macApp: String? = nil
    /// Words that make a request about this app ("email" → Gmail), whole words only.
    var words: [String] = []
    /// Naming one of these means the user wants that Mac app instead ("in Apple Mail").
    var localNames: [String] = []
    /// Bibbles' own steps this app does better when connected (ScreenAction kind names; "writeFile"
    /// for a text file): dropped when the request is about this app.
    var replaces: Set<String> = []
    var id: String { slug }

    static let all: [ConnectedApp] = [
        ConnectedApp(slug: "notion", name: "Notion", about: "Create, find and edit pages and databases.", macApp: "notion.id", words: ["notion"]),
        ConnectedApp(slug: "gmail", name: "Gmail", about: "Search, read and draft emails (sending asks you first).", words: ["gmail", "email", "emails", "e-mail", "mail", "mails", "inbox", "draft", "drafts", "unread"], localNames: ["apple mail", "mail app", "in mail", "outlook", "spark", "airmail"], replaces: ["composeEmail", "mailto", "writeFile"]),
        ConnectedApp(slug: "googlecalendar", name: "Google Calendar", about: "Find free time, read and create events.", words: ["google calendar", "calendar", "event", "events", "meeting", "meetings", "free time", "schedule"], localNames: ["apple calendar", "calendar app", "fantastical", "ical", "reminder", "reminders"]),
        ConnectedApp(slug: "googledrive", name: "Google Drive", about: "Find, read and organise files.", words: ["google drive", "drive"]),
        ConnectedApp(slug: "googledocs", name: "Google Docs", about: "Create and edit documents.", words: ["google doc", "google docs", "gdoc"], replaces: ["writeFile"]),
        ConnectedApp(slug: "googlesheets", name: "Google Sheets", about: "Read and write spreadsheets.", words: ["google sheet", "google sheets", "gsheet"]),
        ConnectedApp(slug: "slack", name: "Slack", about: "Read channels, find messages (posting asks you first).", macApp: "com.tinyspeck.slackmacgap", words: ["slack"]),
        ConnectedApp(slug: "linear", name: "Linear", about: "Find and create issues and projects.", macApp: "com.linear", words: ["linear issue", "linear issues", "in linear", "on linear"]),
        ConnectedApp(slug: "instagram", name: "Instagram",
                     about: "Post photos, read and reply to comments and DMs, see insights (Business or Creator accounts; posting asks you first).",
                     words: ["instagram", "insta", "ig", "reel", "reels"]),
        ConnectedApp(slug: "github", name: "GitHub", about: "Search repos, issues and pull requests.", words: ["github", "pull request", "pull requests"])
    ]

    static func named(_ text: String) -> ConnectedApp? {
        let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return all.first { $0.slug == key || $0.name.lowercased().filter { $0.isLetter || $0.isNumber } == key }
    }

    /// The app a tool belongs to: "GOOGLECALENDAR_CREATE_EVENT" → Google Calendar.
    static func owner(ofTool tool: String) -> ConnectedApp? {
        let lower = tool.lowercased()
        return all.sorted { $0.slug.count > $1.slug.count }.first { lower.hasPrefix($0.slug + "_") }
    }

    /// Words in a tool name that change or send something the user can't take back: asked first.
    static let askFirstWords = ["SEND", "DELETE", "REMOVE", "ARCHIVE", "TRASH", "POST", "REPLY", "FORWARD", "INVITE",
                                "SHARE", "PUBLISH", "MERGE", "CLOSE", "TRANSFER", "PERMISSION", "REVOKE", "DESTROY"]

    static func asksFirst(_ tool: String) -> Bool {
        let parts = tool.uppercased().split(separator: "_").map(String.init)
        guard let app = owner(ofTool: tool) else { return true }
        let verb = parts.dropFirst(app.slug.split(separator: "_").count).first
        let safeReadVerbs = ["GET", "LIST", "SEARCH", "FETCH", "FIND", "READ", "RETRIEVE"]
        return askFirstWords.contains(where: parts.contains) || verb.map { !safeReadVerbs.contains($0) } != false
    }
}

/// Which connected app a request is about, so it goes there and not to Bibbles' own way
/// (Apple Mail, a text file). One rule for every app: each app lists its words.
enum ConnectedAppRouting {
    /// Doing or reading words: a request to work with the app, not a question about it.
    static let doingWords = ["draft", "write", "send", "compose", "reply", "forward", "read", "check", "find", "search",
                             "show", "summarize", "summarise", "list", "make", "create", "add", "schedule", "book", "delete",
                             "archive", "move", "put", "save", "update", "edit", "post", "publish", "upload", "share", "caption", "how many", "how much", "tell me", "what are", "what's", "whats",
                             "any new", "latest", "last", "my", "myself", "likho", "bhejo", "bhej", "banao", "dikhao",
                             "kar do", "karo", "padho", "batao"]

    /// The connected app the request is mainly about (one named outright first), or nil.
    static func app(for text: String, among apps: [ConnectedApp]) -> ConnectedApp? { self.apps(for: text, among: apps).first }

    /// Every connected app the request is about ("my email subjects into Notion" → Notion, Gmail), apps named
    /// outright first. Empty when it isn't about one, and an app is left out when the user named a Mac app instead.
    static func apps(for text: String, among apps: [ConnectedApp]) -> [ConnectedApp] {
        let folded = " " + text.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}@.'-]+"#, with: " ", options: .regularExpression) + " "
        func has(_ phrase: String) -> Bool { folded.contains(" " + phrase + " ") }
        guard doingWords.contains(where: has) else { return [] }
        let named = apps.filter { has($0.name.lowercased()) || has($0.slug) }
        let byWords = apps.filter { app in !named.contains(app) && app.words.contains(where: has) }
        return (named + byWords).filter { app in !app.localNames.contains(where: has) }
    }

    /// Words that put the task on the screen itself ("on this page", "what's on my screen").
    static let screenWords = ["screen", "this page", "this tab", "this window", "this post", "this email", "this mail",
                              "this message", "open page", "in safari", "in chrome", "in the browser", "website", "site"]

    /// A request done through connected apps alone: no screen reading and no screenshot,
    /// so a few quick calls instead of a look at the screen every round.
    static func isAPIOnly(_ text: String, among apps: [ConnectedApp]) -> Bool {
        guard !self.apps(for: text, among: apps).isEmpty else { return false }
        let folded = " " + text.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression) + " "
        return !screenWords.contains { folded.contains(" " + $0 + " ") }
    }
}

/// Composio's REST API (v3.1). The key is the developer's, from the Keychain.
enum Composio {
    static let base = URL(string: "https://backend.composio.dev/api/v3.1/")!
    /// Longest result kept for the planner (it reads ids, titles and links from it).
    static let maxResult = 3_000

    struct Problem: Error, Equatable { let message: String }

    // MARK: Requests (built separately so tests can check them)

    static func request(_ path: String, method: String = "GET", query: [String: String] = [:], body: [String: Any]? = nil,
                        key: String) -> URLRequest {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        request.timeoutInterval = 30
        return request
    }

    static func send(_ request: URLRequest, session: URLSession = .shared) async -> Result<[String: Any], Problem> {
        do {
            let transport = session === URLSession.shared ? LocalBackend.providerSession : session
            let (data, response) = try await transport.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard (200..<300).contains(status) else { return .failure(problem(status: status, object: object)) }
            return .success(object)
        } catch {
            return .failure(Problem(message: "couldn't reach Composio (\(error.localizedDescription))"))
        }
    }

    static func problem(status: Int, object: [String: Any]) -> Problem {
        let detail = errorDetail(object)
        switch status {
        case 401, 403: return Problem(message: "the Composio key was refused (check it in Settings → Developer)")
        case 402: return Problem(message: "the Composio account is out of credit")
        case 404: return Problem(message: "Composio doesn't know that" + (detail.isEmpty ? "" : ": " + detail))
        case 429: return Problem(message: "Composio is busy (rate limit): try again in a minute")
        default: return Problem(message: detail.isEmpty ? "Composio said no (http \(status))" : String(detail.prefix(600)))
        }
    }

    /// Everything useful in an error reply: the message, each field error, the suggested fix.
    static func errorDetail(_ object: [String: Any]) -> String {
        let error = object["error"] as? [String: Any] ?? object
        var parts: [String] = []
        func add(_ value: Any?) {
            switch value {
            case let text as String:
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !parts.contains(text) { parts.append(text) }
            case let list as [Any]: list.prefix(6).forEach(add)
            case let item as [String: Any]:
                let path = (item["path"] as? [Any])?.map { "\($0)" }.joined(separator: ".") ?? item["field"] as? String ?? item["loc"].map { "\($0)" }
                let message = item["message"] as? String ?? item["msg"] as? String
                if let message { add(path.map { "\($0): \(message)" } ?? message) }
            default: break
            }
        }
        add(error["message"] ?? (object["error"] as? String) ?? object["message"])
        for key in ["errors", "details", "detail", "validation_errors", "suggested_fix"] { add(error[key] ?? object[key]) }
        return parts.joined(separator: " · ")
    }

    // MARK: Reading replies

    /// The id of the first enabled auth config for this app in a list reply.
    static func authConfigID(in object: [String: Any], app: String) -> String? {
        let items = object["items"] as? [[String: Any]] ?? []
        return items.first { item in
            let slug = ((item["toolkit"] as? [String: Any])?["slug"] as? String)?.lowercased()
            let disabled = (item["status"] as? String)?.uppercased() == "DISABLED" || (item["is_disabled"] as? Bool) == true
            return slug == app && !disabled
        }?["id"] as? String
    }

    /// {"auth_config": {"id": "ac_…"}} or {"id": "ac_…"}.
    static func createdAuthConfigID(in object: [String: Any]) -> String? {
        ((object["auth_config"] as? [String: Any])?["id"] as? String) ?? (object["id"] as? String)
    }

    /// The sign-in page and the account it will become.
    static func link(in object: [String: Any]) -> (url: URL, account: String)? {
        guard let raw = object["redirect_url"] as? String ?? object["redirectUrl"] as? String, let url = URL(string: raw),
              url.scheme == "https",
              let account = object["connected_account_id"] as? String ?? object["id"] as? String else { return nil }
        return (url, account)
    }

    /// App slug → active account id, from a connected-accounts list.
    static func activeAccounts(in object: [String: Any]) -> [String: String] {
        var found: [String: String] = [:]
        for item in object["items"] as? [[String: Any]] ?? [] {
            guard (item["status"] as? String)?.uppercased() == "ACTIVE", (item["is_disabled"] as? Bool) != true,
                  let id = item["id"] as? String,
                  let slug = ((item["toolkit"] as? [String: Any])?["slug"] as? String)?.lowercased() else { continue }
            if found[slug] == nil { found[slug] = id }
        }
        return found
    }

    /// Words that mean the same in action names: "list unread emails" should find GMAIL_FETCH_EMAILS.
    static let sameWords: [String: [String]] = [
        "list": ["fetch", "get", "list", "search", "find"], "show": ["fetch", "get", "list"], "read": ["fetch", "get"],
        "check": ["fetch", "get", "list"], "find": ["search", "find", "fetch", "list"], "look": ["search", "fetch"],
        "email": ["email", "emails", "message", "messages", "mail"], "mail": ["email", "emails", "message", "messages"],
        "message": ["message", "messages", "email", "emails"], "make": ["create", "add", "new"], "new": ["create", "new"],
        "write": ["create", "draft", "compose"], "add": ["add", "create", "append", "insert"], "change": ["update", "edit"],
        "edit": ["update", "edit"], "remove": ["delete", "remove", "trash"], "page": ["page", "pages"],
        "post": ["post", "publish", "media", "create", "container"], "upload": ["upload", "media", "file", "create"],
        "photo": ["photo", "image", "media"], "image": ["image", "photo", "media"], "picture": ["image", "photo", "media"],
        "attach": ["attachment", "attachments", "file"], "attachment": ["attachment", "attachments", "file"],
    ]

    /// A tool list sorted by how well each tool's name and description fit the words of `query` (best 8).
    static func ranked(_ object: [String: Any], for query: String, limit: Int = 8) -> [[String: Any]] {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 })
        }
        var wanted: Set<String> = []
        for word in words(query) {
            wanted.insert(word)
            if word.hasSuffix("s"), word.count > 3 { wanted.insert(String(word.dropLast())) }
            let stem = word.hasSuffix("s") ? String(word.dropLast()) : word
            wanted.formUnion(sameWords[stem] ?? sameWords[word] ?? [])
        }
        let items = object["items"] as? [[String: Any]] ?? []
        let scored = items.enumerated().map { index, item -> (Int, Int, [String: Any]) in
            let name = words((item["slug"] as? String ?? "").replacingOccurrences(of: "_", with: " "))
            let about = words(item["description"] as? String ?? "")
            let score = name.intersection(wanted).count * 3 + about.intersection(wanted).count
            return (score, index, item)
        }
        return scored.sorted { ($0.0, -$0.1) > ($1.0, -$1.1) }.prefix(limit).map(\.2)
    }

    /// Tools as short lines for the planner: name, what it does, its arguments.
    static func toolLines(in object: [String: Any], limit: Int = 8) -> [String] {
        let items = object["items"] as? [[String: Any]] ?? []
        return items.prefix(limit).compactMap { item -> String? in
            guard let slug = item["slug"] as? String else { return nil }
            let about = ((item["description"] as? String) ?? (item["name"] as? String) ?? "")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            let input = item["input_parameters"] as? [String: Any] ?? [:]
            let required = Set(input["required"] as? [String] ?? [])
            let properties = input["properties"] as? [String: Any] ?? [:]
            let arguments = properties.keys.sorted { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }
                .prefix(12).map { name -> String in
                    let type = typeName(properties[name] as? [String: Any] ?? [:])
                    return "\(name) (\(type)\(required.contains(name) ? ", required" : ""))"
                }
            return "\(slug): \(about.prefix(160))" + (arguments.isEmpty ? "" : " · arguments: " + arguments.joined(separator: ", "))
        }
    }

    /// "string", "array of {content, type}": what goes in an argument.
    static func typeName(_ spec: [String: Any]) -> String {
        func isFile(_ spec: [String: Any]?) -> Bool {
            (spec?["properties"] as? [String: Any])?["s3key"] != nil || (spec?["file_uploadable"] as? Bool) == true
        }
        // Composio's file objects {name, mimetype, s3key}: the planner just gives a path on the Mac.
        if isFile(spec) { return "FILE: give a path on the Mac, Bibbles uploads it" }
        if spec["type"] as? String == "array", isFile(spec["items"] as? [String: Any]) {
            return "FILES: a list of paths on the Mac, Bibbles uploads them"
        }
        let type = spec["type"] as? String ?? "any"
        guard type == "array", let items = spec["items"] as? [String: Any] else { return type }
        let fields = (items["properties"] as? [String: Any])?.keys.sorted().prefix(8).joined(separator: ", ")
        return "array of " + (fields.map { "{\($0)}" } ?? (items["type"] as? String ?? "any"))
    }

    /// One tool's arguments in full, for fixing a call that failed: name, type, required, what it is.
    static func argumentGuide(in tool: [String: Any]) -> String {
        let input = tool["input_parameters"] as? [String: Any] ?? [:]
        let required = Set(input["required"] as? [String] ?? [])
        let properties = input["properties"] as? [String: Any] ?? [:]
        let lines = properties.keys.sorted { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }
            .prefix(20).map { name -> String in
                let spec = properties[name] as? [String: Any] ?? [:]
                var type = typeName(spec)
                if let options = spec["enum"] as? [Any] { type += " one of " + options.prefix(8).map { "\($0)" }.joined(separator: "/") }
                let about = ((spec["description"] as? String) ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                return "- \(name) (\(type)\(required.contains(name) ? ", required" : "")): \(about.prefix(180))"
            }
        return lines.joined(separator: "\n")
    }

    /// A tool's reply as text for the planner (or why it failed).
    static func result(in object: [String: Any]) -> Result<String, Problem> {
        if (object["successful"] as? Bool) == false {
            let detail = errorDetail(object)
            return .failure(Problem(message: String((detail.isEmpty ? "the app said no" : detail).prefix(600))))
        }
        let data = object["data"] ?? [:]
        if let lines = listing(data) {
            return .success("\(lines.count) result\(lines.count == 1 ? "" : "s"):\n" + lines.joined(separator: "\n"))
        }
        let text: String
        if JSONSerialization.isValidJSONObject(data),
           let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .withoutEscapingSlashes]),
           let string = String(data: json, encoding: .utf8) {
            text = string
        } else {
            text = "\(data)"
        }
        return .success(text.count > maxResult ? String(text.prefix(maxResult)) + "…" : text)
    }

    /// Search-style replies (Notion pages, databases, people) as one line per item: kind, title, id, where it
    /// sits and whether a new page can go inside it. Raw JSON hides that, and gets cut off.
    static func listing(_ data: Any) -> [String]? {
        guard let items = firstList(in: data, depth: 0), !items.isEmpty else { return nil }
        return items.prefix(15).map(describe)
    }

    private static func firstList(in value: Any, depth: Int) -> [[String: Any]]? {
        guard depth <= 4 else { return nil }
        if let list = value as? [[String: Any]] {
            return list.contains { ($0["id"] != nil && ($0["object"] != nil || $0["parent"] != nil)) || $0["messageId"] != nil }
                ? list : nil
        }
        guard let object = value as? [String: Any] else { return nil }
        for key in ["results", "items", "data", "response_data", "pages", "messages"] {
            if let inner = object[key], let found = firstList(in: inner, depth: depth + 1) { return found }
        }
        return nil
    }

    static func describe(_ item: [String: Any]) -> String {
        if item["messageId"] != nil { return describeEmail(item) }
        var parts: [String] = []
        let kind = item["object"] as? String
        if let kind { parts.append(kind) }
        if let title = title(of: item) { parts.append("“\(title.prefix(80))”") }
        if let id = item["id"] as? String { parts.append("id \(id)") }
        if let parent = item["parent"] as? [String: Any], let type = parent["type"] as? String {
            switch type {
            case "workspace": parts.append("top level")
            case "page_id": parts.append("inside page \(parent["page_id"] as? String ?? "")")
            case "database_id", "data_source_id":
                parts.append("a row in a database (\(parent[type] as? String ?? "")): can't hold new pages")
            case "block_id": parts.append("inside a block")
            default: parts.append("in a \(type)")
            }
            if kind == "page", type == "workspace" || type == "page_id" { parts.append("CAN hold new pages") }
        }
        if (item["in_trash"] as? Bool) == true || (item["archived"] as? Bool) == true { parts.append("in the trash") }
        if let url = item["url"] as? String { parts.append(url) }
        return parts.joined(separator: " · ")
    }

    /// One email: who, when, subject, the start of the text, its ids (to reply or read it in full).
    static func describeEmail(_ item: [String: Any]) -> String {
        let preview = item["preview"] as? [String: Any]
        let subject = item["subject"] as? String ?? preview?["subject"] as? String ?? ""
        let body = (preview?["body"] as? String ?? item["messageText"] as? String ?? item["snippet"] as? String ?? "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        var parts = ["email"]
        if let from = item["sender"] as? String ?? item["from"] as? String { parts.append("from \(from)") }
        if let date = item["messageTimestamp"] as? String ?? item["date"] as? String { parts.append(date) }
        parts.append("“\(subject.prefix(120))”")
        if !body.isEmpty { parts.append(String(body.prefix(240))) }
        if let labels = item["labelIds"] as? [String], labels.contains("UNREAD") { parts.append("unread") }
        if let attachments = item["attachmentList"] as? [Any], !attachments.isEmpty { parts.append("\(attachments.count) attachment(s)") }
        parts.append("id \(item["messageId"] ?? "")")
        if let thread = item["threadId"] { parts.append("thread \(thread)") }
        return parts.joined(separator: " · ")
    }

    /// A Notion-style title (rich text runs, or a "title" property), or a plain name.
    static func title(of item: [String: Any]) -> String? {
        func plain(_ value: Any?) -> String? {
            if let text = value as? String { return text.isEmpty ? nil : text }
            guard let runs = value as? [[String: Any]] else { return nil }
            let text = runs.compactMap { $0["plain_text"] as? String ?? ($0["text"] as? [String: Any])?["content"] as? String }.joined()
            return text.isEmpty ? nil : text
        }
        if let title = plain(item["title"]) { return title }
        for case let property as [String: Any] in (item["properties"] as? [String: Any] ?? [:]).values
        where property["type"] as? String == "title" {
            if let title = plain(property["title"]) { return title }
        }
        return plain(item["name"])
    }

    /// The link to what an action made or changed ("url" in its reply), to open from the card.
    static func resultLink(in object: [String: Any]) -> URL? {
        var data = object["data"] as? [String: Any] ?? [:]
        if let inner = data["response_data"] as? [String: Any] { data = inner }
        guard let raw = data["url"] as? String ?? data["public_url"] as? String, let url = URL(string: raw),
              url.scheme == "https" else { return nil }
        return url
    }

    // MARK: Files from the Mac

    /// Arguments that take a file, by name, and whether each takes a list
    /// (Instagram: "image_file" → false, "child_image_files" → true). Composio's file arguments are
    /// objects {name, mimetype, s3key}: the file must be uploaded to Composio first.
    static func fileArguments(in tool: [String: Any]) -> [String: Bool] {
        let properties = (tool["input_parameters"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        func takesFile(_ spec: [String: Any]?) -> Bool {
            guard let spec else { return false }
            return (spec["properties"] as? [String: Any])?["s3key"] != nil || (spec["file_uploadable"] as? Bool) == true
        }
        var found: [String: Bool] = [:]
        for (name, raw) in properties {
            guard let spec = raw as? [String: Any] else { continue }
            if takesFile(spec) { found[name] = false }
            else if spec["type"] as? String == "array", takesFile(spec["items"] as? [String: Any]) { found[name] = true }
        }
        return found
    }

    /// The Mac file the planner gave for a file argument: a path, or {"path": …}. Nil when it is
    /// already uploaded (has an s3key) or isn't a path.
    static func localPath(_ value: Any) -> String? {
        if let text = value as? String { return isPath(text) ? text : nil }
        guard let object = value as? [String: Any], object["s3key"] == nil else { return nil }
        for key in ["path", "file", "name", "url"] {
            if let text = object[key] as? String, isPath(text) { return text }
        }
        return nil
    }

    static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~/") || text.hasPrefix("file://") }

    /// A path in the user's home folder, never hidden folders or ~/Library (keys, mail, browser data).
    static func fileURL(_ path: String, home: URL) -> URL? {
        var text = path
        if text.hasPrefix("file://") { text = URL(string: text)?.path ?? "" }
        if text.hasPrefix("~/") { text = home.path + String(text.dropFirst(1)) }
        guard text.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: text).standardizedFileURL
        let homePath = home.standardizedFileURL.path
        guard url.path.hasPrefix(homePath + "/") else { return nil }
        let inside = url.path.dropFirst(homePath.count + 1).split(separator: "/")
        guard inside.first != "Library", !inside.contains(where: { $0.hasPrefix(".") }) else { return nil }
        return url
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "pdf": return "application/pdf"
        case "txt", "md": return "text/plain"
        case "csv": return "text/csv"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }

    /// Composio's answer to an upload request: the file's key, and where to send the bytes
    /// (nil when Composio already has this exact file).
    static func uploadTarget(in object: [String: Any]) -> (key: String, url: URL?)? {
        guard let key = object["key"] as? String, !key.isEmpty else { return nil }
        if (object["type"] as? String)?.lowercased() == "existing" { return (key, nil) }
        guard let raw = object["new_presigned_url"] as? String ?? object["newPresignedUrl"] as? String,
              let url = URL(string: raw), url.scheme == "https" else { return nil }
        return (key, url)
    }

    /// The canvas a photo needs for Instagram (4:5 to 1.91:1, at most 1440 wide): the photo is
    /// scaled down and white borders fill the rest. Nil when it already fits.
    static func instagramCanvas(width: Int, height: Int) -> (width: Int, height: Int, scale: Double)? {
        guard width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        var canvasWidth = Double(width), canvasHeight = Double(height)
        if ratio < 0.8 { canvasWidth = canvasHeight * 0.8 } else if ratio > 1.91 { canvasHeight = canvasWidth / 1.91 }
        let scale = min(1, 1440 / canvasWidth)
        guard canvasWidth != Double(width) || canvasHeight != Double(height) || scale < 1 else { return nil }
        return (Int((canvasWidth * scale).rounded()), Int((canvasHeight * scale).rounded()), scale)
    }

    /// Arguments the planner wrote as an object or as a JSON string.
    static func arguments(from value: Any?) -> [String: Any]? {
        if let object = value as? [String: Any] { return object }
        if let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           let data = text.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return object
        }
        if value == nil || value is NSNull { return [:] }
        return nil
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
#endif

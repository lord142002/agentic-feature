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
    var id: String { slug }

    static let all: [ConnectedApp] = [
        ConnectedApp(slug: "notion", name: "Notion", about: "Create, find and edit pages and databases."),
        ConnectedApp(slug: "gmail", name: "Gmail", about: "Search, read and draft emails (sending asks you first)."),
        ConnectedApp(slug: "googlecalendar", name: "Google Calendar", about: "Find free time, read and create events."),
        ConnectedApp(slug: "googledrive", name: "Google Drive", about: "Find, read and organise files."),
        ConnectedApp(slug: "googledocs", name: "Google Docs", about: "Create and edit documents."),
        ConnectedApp(slug: "googlesheets", name: "Google Sheets", about: "Read and write spreadsheets."),
        ConnectedApp(slug: "slack", name: "Slack", about: "Read channels, find messages (posting asks you first)."),
        ConnectedApp(slug: "linear", name: "Linear", about: "Find and create issues and projects."),
        ConnectedApp(slug: "github", name: "GitHub", about: "Search repos, issues and pull requests.")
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
        let parts = Set(tool.uppercased().split(separator: "_").map(String.init))
        return askFirstWords.contains { parts.contains($0) }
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
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard (200..<300).contains(status) else { return .failure(problem(status: status, object: object)) }
            return .success(object)
        } catch {
            return .failure(Problem(message: "couldn't reach Composio (\(error.localizedDescription))"))
        }
    }

    static func problem(status: Int, object: [String: Any]) -> Problem {
        let detail = ((object["error"] as? [String: Any])?["message"] as? String) ?? (object["error"] as? String)
            ?? (object["message"] as? String) ?? ""
        switch status {
        case 401, 403: return Problem(message: "the Composio key was refused (check it in Settings → Developer)")
        case 402: return Problem(message: "the Composio account is out of credit")
        case 404: return Problem(message: "Composio doesn't know that" + (detail.isEmpty ? "" : ": " + detail))
        case 429: return Problem(message: "Composio is busy (rate limit): try again in a minute")
        default: return Problem(message: "Composio said no (http \(status))" + (detail.isEmpty ? "" : ": " + String(detail.prefix(200))))
        }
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
                    let type = ((properties[name] as? [String: Any])?["type"] as? String) ?? "any"
                    return "\(name) (\(type)\(required.contains(name) ? ", required" : ""))"
                }
            return "\(slug): \(about.prefix(160))" + (arguments.isEmpty ? "" : " · arguments: " + arguments.joined(separator: ", "))
        }
    }

    /// A tool's reply as text for the planner (or why it failed).
    static func result(in object: [String: Any]) -> Result<String, Problem> {
        if (object["successful"] as? Bool) == false {
            let error = (object["error"] as? String) ?? "the app said no"
            return .failure(Problem(message: String(error.prefix(300))))
        }
        let data = object["data"] ?? [:]
        let text: String
        if JSONSerialization.isValidJSONObject(data),
           let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
           let string = String(data: json, encoding: .utf8) {
            text = string
        } else {
            text = "\(data)"
        }
        return .success(text.count > maxResult ? String(text.prefix(maxResult)) + "…" : text)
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

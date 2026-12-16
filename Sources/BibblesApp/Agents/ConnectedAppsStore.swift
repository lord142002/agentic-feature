#if BIBBLES_DEVELOPER
import AppKit
import Foundation

/// Which apps are connected (through Composio) and the calls the agent makes to them.
/// The Composio key stays in the Keychain; only account ids (not secrets) are kept here.
@MainActor
final class ConnectedAppsStore: ObservableObject {
    static let shared = ConnectedAppsStore()

    /// App slug → Composio connected-account id ("ca_…").
    @Published private(set) var accounts: [String: String]
    /// Apps waiting for the user to finish signing in.
    @Published private(set) var connecting: Set<String> = []
    @Published private(set) var message: String?
    @Published private(set) var messageIsError = false

    private static let accountsKey = "BibblesConnectedAppAccounts"
    private static let authConfigsKey = "BibblesConnectedAppAuthConfigs"
    private static let userKey = "BibblesConnectedAppUser"
    /// Signing in may take a while (2-step login, choosing pages).
    static let connectTimeout: TimeInterval = 5 * 60

    private init() {
        accounts = UserDefaults.standard.dictionary(forKey: Self.accountsKey) as? [String: String] ?? [:]
    }

    var hasKey: Bool { DeveloperKeychain.has(.composio) }

    /// The apps the agent may use now (a key and an active account).
    var connectedApps: [ConnectedApp] { hasKey ? ConnectedApp.all.filter { accounts[$0.slug] != nil } : [] }

    func isConnected(_ slug: String) -> Bool { hasKey && accounts[slug] != nil }

    /// Who this Mac is at Composio: a random id made once, nothing about the user or the Mac.
    static var userID: String {
        if let saved = UserDefaults.standard.string(forKey: userKey) { return saved }
        let made = "bibbles-dev-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(made, forKey: userKey)
        return made
    }

    private var key: String? { DeveloperKeychain.read(.composio) }

    // MARK: Connect

    /// Opens the app's sign-in in the browser and waits (up to 5 minutes) until it's active.
    func connect(_ app: ConnectedApp) {
        guard let key, !connecting.contains(app.slug) else { return }
        connecting.insert(app.slug)
        say("Opening \(app.name)'s sign-in in your browser…")
        Task {
            defer { connecting.remove(app.slug) }
            let config: String
            switch await authConfig(for: app, key: key) {
            case .success(let id): config = id
            case .failure(let problem): say(problem.message, error: true); return
            }
            let body: [String: Any] = ["auth_config_id": config, "user_id": Self.userID]
            guard case .success(let reply) = await Composio.send(Composio.request("connected_accounts/link", method: "POST", body: body, key: key)),
                  let link = Composio.link(in: reply) else {
                say("Couldn't start \(app.name)'s sign-in. Check the Composio key, then try again.", error: true); return
            }
            NSWorkspace.shared.open(link.url)
            let started = Date()
            while Date().timeIntervalSince(started) < Self.connectTimeout {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard case .success(let account) = await Composio.send(Composio.request("connected_accounts/\(link.account)", key: key)) else { continue }
                switch (account["status"] as? String ?? "").uppercased() {
                case "ACTIVE":
                    accounts[app.slug] = link.account
                    save()
                    say("\(app.name) is connected ✓")
                    return
                case "FAILED", "EXPIRED", "REVOKED":
                    say("\(app.name) wasn't connected (the sign-in didn't finish).", error: true)
                    return
                default:
                    continue   // INITIATED / INACTIVE: still signing in
                }
            }
            say("\(app.name): the sign-in took too long. Try again.", error: true)
        }
    }

    /// Forgets the app here and asks Composio to remove the account.
    func disconnect(_ app: ConnectedApp) {
        guard let account = accounts[app.slug] else { return }
        accounts[app.slug] = nil
        save()
        say("\(app.name) disconnected.")
        guard let key else { return }
        Task { _ = await Composio.send(Composio.request("connected_accounts/\(account)", method: "DELETE", key: key)) }
    }

    /// Asks Composio which accounts are active (after connecting on another Mac, or removing one there).
    func refresh() {
        guard let key else { return }
        Task {
            let query = ["user_ids": Self.userID, "statuses": "ACTIVE", "limit": "100"]
            switch await Composio.send(Composio.request("connected_accounts", query: query, key: key)) {
            case .success(let reply):
                accounts = Composio.activeAccounts(in: reply)
                save()
                say(accounts.isEmpty ? "No apps connected yet." : "\(accounts.count) app\(accounts.count == 1 ? "" : "s") connected.")
            case .failure(let problem):
                say(problem.message, error: true)
            }
        }
    }

    /// The app's auth config: one already made in the dashboard, else a Composio-managed one made now.
    private func authConfig(for app: ConnectedApp, key: String) async -> Result<String, Composio.Problem> {
        var saved = UserDefaults.standard.dictionary(forKey: Self.authConfigsKey) as? [String: String] ?? [:]
        if let id = saved[app.slug] { return .success(id) }
        if case .success(let list) = await Composio.send(Composio.request("auth_configs", query: ["toolkit_slug": app.slug, "limit": "50"], key: key)),
           let id = Composio.authConfigID(in: list, app: app.slug) {
            saved[app.slug] = id
            UserDefaults.standard.set(saved, forKey: Self.authConfigsKey)
            return .success(id)
        }
        let body: [String: Any] = ["toolkit": ["slug": app.slug],
                                   "auth_config": ["type": "use_composio_managed_auth", "name": app.name]]
        switch await Composio.send(Composio.request("auth_configs", method: "POST", body: body, key: key)) {
        case .success(let reply):
            guard let id = Composio.createdAuthConfigID(in: reply) else {
                return .failure(.init(message: "Composio didn't make a sign-in for \(app.name)"))
            }
            saved[app.slug] = id
            UserDefaults.standard.set(saved, forKey: Self.authConfigsKey)
            return .success(id)
        case .failure(let problem):
            return .failure(.init(message: "\(app.name): \(problem.message). Make a \(app.name) auth config in the Composio dashboard, then try again."))
        }
    }

    // MARK: For the agent

    /// "find_app_action": the app's actions that match, with their arguments.
    func findActions(app: ConnectedApp, query: String) async -> Result<String, Composio.Problem> {
        guard let key else { return .failure(.init(message: "add a Composio key in Settings → Developer")) }
        guard isConnected(app.slug) else { return .failure(.init(message: "\(app.name) isn't connected (Settings → Developer → Connected apps)")) }
        let params = ["toolkit_slug": app.slug, "query": query, "limit": "8"]
        switch await Composio.send(Composio.request("tools", query: params, key: key)) {
        case .success(let reply):
            let lines = Composio.toolLines(in: reply)
            if !lines.isEmpty { return .success(lines.joined(separator: "\n")) }
        case .failure(let problem):
            if problem.message.contains("refused") { return .failure(problem) }
        }
        // Composio's search is strict about wording ("list unread inbox messages" finds nothing, though
        // GMAIL_FETCH_EMAILS exists): take the app's actions and rank them by the words here.
        switch await Composio.send(Composio.request("tools", query: ["toolkit_slug": app.slug, "limit": "100"], key: key)) {
        case .success(let reply):
            let ranked = Composio.ranked(reply, for: query)
            let lines = Composio.toolLines(in: ["items": ranked])
            guard !lines.isEmpty else { return .failure(.init(message: "\(app.name) has no actions Bibbles can use")) }
            return .success(lines.joined(separator: "\n"))
        case .failure(let problem):
            return .failure(problem)
        }
    }

    /// "app_action": runs one action for this user's account.
    func run(tool: String, arguments: [String: Any]) async -> Result<(text: String, link: URL?), Composio.Problem> {
        guard let key else { return .failure(.init(message: "add a Composio key in Settings → Developer")) }
        guard let app = ConnectedApp.owner(ofTool: tool), let account = accounts[app.slug] else {
            return .failure(.init(message: "“\(tool)” belongs to an app that isn't connected"))
        }
        let body: [String: Any] = ["user_id": Self.userID, "connected_account_id": account, "arguments": arguments]
        let outcome: Result<String, Composio.Problem>
        var link: URL?
        switch await Composio.send(Composio.request("tools/execute/\(tool)", method: "POST", body: body, key: key)) {
        case .success(let reply): outcome = Composio.result(in: reply); link = Composio.resultLink(in: reply)
        case .failure(let problem): outcome = .failure(problem)
        }
        if case .success(let text) = outcome { return .success((text, link)) }
        guard case .failure(let problem) = outcome else { return .failure(.init(message: "the app said no")) }
        // Wrong arguments are the usual cause: give the planner the action's full arguments to fix them.
        guard case .success(let tool) = await Composio.send(Composio.request("tools/\(tool)", key: key)) else { return .failure(problem) }
        let guide = Composio.argumentGuide(in: tool)
        return .failure(.init(message: problem.message + (guide.isEmpty ? "" : "\nIts arguments:\n" + guide)))
    }

    /// Actions that worked in the last few minutes (tool + arguments): the same call again would
    /// make a second page or add the same to-dos twice.
    private var doneCalls: [String: Date] = [:]

    func alreadyDone(_ tool: String, arguments: String, now: Date = Date()) -> Bool {
        doneCalls = doneCalls.filter { now.timeIntervalSince($0.value) < 600 }
        return doneCalls[tool + " " + arguments] != nil
    }

    func markDone(_ tool: String, arguments: String, now: Date = Date()) { doneCalls[tool + " " + arguments] = now }

    /// Failed actions in this task: the first failure is sent back to the planner to fix, the second stops.
    private var failedTools: [String: Date] = [:]

    /// True when this action already failed in the last few minutes (so this is the second try).
    func failedBefore(_ tool: String, now: Date = Date()) -> Bool {
        failedTools = failedTools.filter { now.timeIntervalSince($0.value) < 300 }
        defer { failedTools[tool] = now }
        return failedTools[tool] != nil
    }

    private func save() { UserDefaults.standard.set(accounts, forKey: Self.accountsKey) }

    private func say(_ text: String, error: Bool = false) {
        message = text
        messageIsError = error
    }
}
#endif

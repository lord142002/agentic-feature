#if BIBBLES_DEVELOPER
import AppKit
import Combine
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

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
    private var profile = ConnectedAppsStore.currentProfile
    private var profileObserver: AnyCancellable?

    private init() {
        accounts = UserDefaults.standard.dictionary(forKey: Self.accountsKey + "." + profile) as? [String: String] ?? [:]
        profileObserver = AccountSession.shared.$userID.sink { [weak self] _ in
            Task { @MainActor in self?.synchronizeProfile() }
        }
    }

    private static var currentProfile: String {
        let owner = AccountSession.shared.userID ?? "local-developer"
        return SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func synchronizeProfile() {
        let current = Self.currentProfile
        guard current != profile else { return }
        profile = current
        accounts = UserDefaults.standard.dictionary(forKey: Self.accountsKey + "." + current) as? [String: String] ?? [:]
        connecting.removeAll()
        doneCalls.removeAll()
        failedTools.removeAll()
        toolSchemas.removeAll()
        message = nil
    }

    var hasKey: Bool { DeveloperKeychain.has(.composio) }

    /// The apps the agent may use now (a key and an active account).
    var connectedApps: [ConnectedApp] { hasKey && profile == Self.currentProfile ? ConnectedApp.all.filter { accounts[$0.slug] != nil } : [] }

    func isConnected(_ slug: String) -> Bool { hasKey && profile == Self.currentProfile && accounts[slug] != nil }

    /// Who this Mac is at Composio: a random id made once, nothing about the user or the Mac.
    static var userID: String {
        let preference = userKey + "." + currentProfile
        if let saved = UserDefaults.standard.string(forKey: preference) { return saved }
        let made = "bibbles-dev-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(made, forKey: preference)
        return made
    }

    private var key: String? { DeveloperKeychain.read(.composio) }

    // MARK: Connect

    /// Opens the app's sign-in in the browser and waits (up to 5 minutes) until it's active.
    func connect(_ app: ConnectedApp) {
        synchronizeProfile()
        guard let key, !connecting.contains(app.slug) else { return }
        let owner = profile
        let user = Self.userID
        connecting.insert(app.slug)
        say("Opening \(app.name)'s sign-in in your browser…")
        Task {
            defer { if profile == owner { connecting.remove(app.slug) } }
            let config: String
            switch await authConfig(for: app, key: key) {
            case .success(let id): config = id
            case .failure(let problem): say(problem.message, error: true); return
            }
            guard owner == Self.currentProfile, self.key == key else { return }
            let body: [String: Any] = ["auth_config_id": config, "user_id": user]
            guard case .success(let reply) = await Composio.send(Composio.request("connected_accounts/link", method: "POST", body: body, key: key)),
                  let link = Composio.link(in: reply) else {
                say("Couldn't start \(app.name)'s sign-in. Check the Composio key, then try again.", error: true); return
            }
            guard owner == Self.currentProfile, self.key == key, link.url.scheme == "https" else { return }
            NSWorkspace.shared.open(link.url)
            let started = Date()
            while Date().timeIntervalSince(started) < Self.connectTimeout {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, owner == Self.currentProfile, self.key == key else { return }
                guard case .success(let account) = await Composio.send(Composio.request("connected_accounts/\(link.account)", key: key)) else { continue }
                switch (account["status"] as? String ?? "").uppercased() {
                case "ACTIVE":
                    guard owner == Self.currentProfile, self.key == key else { return }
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
        synchronizeProfile()
        guard let account = accounts[app.slug] else { return }
        accounts[app.slug] = nil
        save()
        say("\(app.name) disconnected.")
        guard let key else { return }
        Task { _ = await Composio.send(Composio.request("connected_accounts/\(account)", method: "DELETE", key: key)) }
    }

    /// Asks Composio which accounts are active (after connecting on another Mac, or removing one there).
    func refresh() {
        synchronizeProfile()
        guard let key else { return }
        let owner = profile
        let user = Self.userID
        Task {
            let query = ["user_ids": user, "statuses": "ACTIVE", "limit": "100"]
            switch await Composio.send(Composio.request("connected_accounts", query: query, key: key)) {
            case .success(let reply):
                guard owner == Self.currentProfile, self.key == key else { return }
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
        let fingerprint = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let preference = Self.authConfigsKey + "." + fingerprint
        var saved = UserDefaults.standard.dictionary(forKey: preference) as? [String: String] ?? [:]
        if let id = saved[app.slug] { return .success(id) }
        if case .success(let list) = await Composio.send(Composio.request("auth_configs", query: ["toolkit_slug": app.slug, "limit": "50"], key: key)),
           let id = Composio.authConfigID(in: list, app: app.slug) {
            saved[app.slug] = id
            UserDefaults.standard.set(saved, forKey: preference)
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
            UserDefaults.standard.set(saved, forKey: preference)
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
    func run(tool: String, arguments: [String: Any], approvedFiles: [URL: ScreenFileIdentity]) async -> Result<(text: String, link: URL?), Composio.Problem> {
        guard let key else { return .failure(.init(message: "add a Composio key in Settings → Developer")) }
        guard let app = ConnectedApp.owner(ofTool: tool), isConnected(app.slug), let account = accounts[app.slug] else {
            return .failure(.init(message: "“\(tool)” belongs to an app that isn't connected"))
        }
        let owner = profile
        let user = Self.userID
        // Files from the Mac go to Composio's storage first; the action gets {name, mimetype, s3key}.
        var arguments = arguments
        switch await uploadFiles(tool: tool, app: app, arguments: arguments, key: key, owner: owner, approvedFiles: approvedFiles) {
        case .success(let uploaded): arguments = uploaded
        case .failure(let problem): return .failure(problem)
        }
        guard !Task.isCancelled, owner == Self.currentProfile, self.key == key, accounts[app.slug] == account else {
            return .failure(.init(message: "the connection changed before dispatch"))
        }
        let body: [String: Any] = ["user_id": user, "connected_account_id": account, "arguments": arguments]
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

    // MARK: Files from the Mac

    private var toolSchemas: [String: [String: Any]] = [:]

    private func schema(of tool: String, key: String) async -> [String: Any]? {
        if let known = toolSchemas[tool] { return known }
        guard case .success(let schema) = await Composio.send(Composio.request("tools/\(tool)", key: key)) else { return nil }
        toolSchemas[tool] = schema
        return schema
    }

    /// The Mac files this call would send to the app (Bibbles asks before it does).
    func localFiles(tool: String, arguments: [String: Any]) async -> [URL] {
        guard let key, let schema = await schema(of: tool, key: key) else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Composio.fileArguments(in: schema).keys.sorted().flatMap { name -> [Any] in
            guard let value = arguments[name] else { return [] }
            return value as? [Any] ?? [value]
        }
        .compactMap { Composio.localPath($0).flatMap { Composio.fileURL($0, home: home) } }
    }

    private func uploadFiles(tool: String, app: ConnectedApp, arguments: [String: Any], key: String, owner: String,
                             approvedFiles: [URL: ScreenFileIdentity]) async
        -> Result<[String: Any], Composio.Problem> {
        guard let schema = await schema(of: tool, key: key) else { return .success(arguments) }
        let fileArguments = Composio.fileArguments(in: schema)
        guard !fileArguments.isEmpty else { return .success(arguments) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var result = arguments
        for (name, isList) in fileArguments {
            guard let value = arguments[name] else { continue }
            var uploaded: [Any] = []
            for item in (isList ? value as? [Any] ?? [value] : [value]) {
                guard let path = Composio.localPath(item) else { uploaded.append(item); continue }
                guard let url = Composio.fileURL(path, home: home) else {
                    return .failure(.init(message: "Bibbles only sends files from your home folder (not hidden folders or Library): \(path)"))
                }
                guard !Task.isCancelled, owner == Self.currentProfile, self.key == key,
                      approvedFiles[url]?.matches(url, fileManager: .default) == true else {
                    return .failure(.init(message: "the file or account changed after approval"))
                }
                switch await upload(url, tool: tool, app: app, key: key, owner: owner) {
                case .success(let file): uploaded.append(file)
                case .failure(let problem): return .failure(problem)
                }
            }
            result[name] = isList ? uploaded : uploaded.first
        }
        return .success(result)
    }

    /// One file to Composio's storage: {name, mimetype, s3key} for the action.
    private func upload(_ url: URL, tool: String, app: ConnectedApp, key: String, owner: String) async -> Result<[String: Any], Composio.Problem> {
        guard var data = try? Data(contentsOf: url) else { return .failure(.init(message: "no file at \(url.path)")) }
        guard data.count <= 50_000_000 else { return .failure(.init(message: "\(url.lastPathComponent) is over 50 MB")) }
        var filename = url.lastPathComponent
        var mimetype = Composio.mimeType(forExtension: url.pathExtension)
        // Instagram takes JPEG photos between 4:5 and 1.91:1.
        if app.slug == "instagram", mimetype.hasPrefix("image/") {
            guard let photo = Self.instagramPhoto(data) else { return .failure(.init(message: "Bibbles couldn't read \(filename) as a photo")) }
            data = photo
            filename = url.deletingPathExtension().lastPathComponent + ".jpg"
            mimetype = "image/jpeg"
        }
        let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let body: [String: Any] = ["toolkit_slug": app.slug, "tool_slug": tool, "filename": filename, "mimetype": mimetype, "md5": md5]
        let target: (key: String, url: URL?)
        switch await Composio.send(Composio.request("files/upload/request", method: "POST", body: body, key: key)) {
        case .success(let reply):
            guard let found = Composio.uploadTarget(in: reply) else { return .failure(.init(message: "Composio gave no place to upload \(filename)")) }
            target = found
        case .failure(let problem): return .failure(problem)
        }
        if let destination = target.url {
            guard !Task.isCancelled, owner == Self.currentProfile, self.key == key, destination.scheme == "https" else {
                return .failure(.init(message: "the upload was stopped before sending"))
            }
            // The upload link is signed: no Composio key goes with it.
            var request = URLRequest(url: destination)
            request.httpMethod = "PUT"
            request.setValue(mimetype, forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 120
            do {
                let (_, response) = try await LocalBackend.providerSession.upload(for: request, from: data)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { return .failure(.init(message: "uploading \(filename) failed (http \(status))")) }
            } catch {
                return .failure(.init(message: "uploading \(filename) failed (\(error.localizedDescription))"))
            }
        }
        return .success(["name": filename, "mimetype": mimetype, "s3key": target.key])
    }

    /// A photo as Instagram takes it: JPEG, 4:5 to 1.91:1 (white borders added), at most 1440 wide.
    nonisolated static func instagramPhoto(_ data: Data) -> Data? {
        // A thumbnail applies the photo's rotation (iPhone photos store it separately).
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 4_096]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Always drawn on white: transparent parts of a PNG would turn black in a JPEG.
        let canvas = Composio.instagramCanvas(width: image.width, height: image.height) ?? (image.width, image.height, 1)
        guard let context = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        context.interpolationQuality = .high
        let width = Double(image.width) * canvas.scale, height = Double(image.height) * canvas.scale
        context.draw(image, in: CGRect(x: (Double(canvas.width) - width) / 2, y: (Double(canvas.height) - height) / 2,
                                       width: width, height: height))
        guard let output = context.makeImage() else { return nil }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? jpeg as Data : nil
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

    private func save() { UserDefaults.standard.set(accounts, forKey: Self.accountsKey + "." + profile) }

    private func say(_ text: String, error: Bool = false) {
        message = text
        messageIsError = error
    }
}
#endif

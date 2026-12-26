#if BIBBLES_DEVELOPER
import AppKit
import Foundation
import Security

/// The developer's own provider keys for local testing. Developer builds only.
enum DeveloperKeySlot: String, CaseIterable, Identifiable {
    case openrouter, anthropic, deepgram, openai, google, vertex, empirio, composio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openrouter: return "OpenRouter"
        case .anthropic: return "Anthropic"
        case .deepgram: return "Deepgram"
        case .openai: return "OpenAI (GPT-Live, optional)"
        case .google: return "Google Gemini API (AI Studio key)"
        case .vertex: return "Google Vertex AI (Google Cloud key)"
        case .empirio: return "EmpirioLabs (Live, optional)"
        case .composio: return "Composio (connected apps)"
        }
    }

    /// What Local mode uses this key for.
    var usage: String {
        switch self {
        case .openrouter: return "Light tasks, web search, speech to text, spoken answers, agent planner, screen agents."
        case .anthropic: return "Deep tasks, light backup, AI router, agent backup."
        case .deepgram: return "Backup speech to text."
        case .openai: return "GPT-Live 1.2 with GPT Sol 6.2 in Live mode, when Live uses GPT-Live (Settings → Developer → Live). Also for calling OpenAI models directly."
        case .google: return "A key from AI Studio (AIza… or AQ.…). Always used for Gemini Live (3.8 Live, Live 1 and Live Duplex 1). Also Bibbles' voice and Gemini task planning when no Vertex key is saved."
        case .vertex: return "A Vertex AI key from Google Cloud. Gemini task planning (light and medium tasks) and Bibbles' voice on Vertex AI, billed to your Google Cloud project and its credits. Used before the Gemini API key when saved. Live uses the AI Studio key (Vertex only for 3.8 Live when no AI Studio key is saved)."
        case .empirio: return "Qwen 3.8 Omni Flash Realtime, when Live uses Qwen (Settings → Developer → Live)."
        case .composio: return "Lets agents use apps you connect below (Notion, Gmail, Calendar…) through their own API, off-screen."
        }
    }

    var placeholder: String {
        switch self {
        case .openrouter: return "sk-or-…"
        case .anthropic: return "sk-ant-…"
        case .deepgram: return "Deepgram key"
        case .openai: return "sk-…"
        case .google: return "AIza… or AQ.…"
        case .vertex: return "Vertex AI key"
        case .empirio: return "EmpirioLabs key"
        case .composio: return "Composio project key"
        }
    }
}

extension LiveWorker {
    /// The key its requests go with.
    var keySlot: DeveloperKeySlot {
        switch self {
        case .miniMax: return .openrouter
        case .haiku: return .anthropic
        case .terra: return .openai
        }
    }
}

/// Which model listens and watches in Live mode.
enum LiveVoiceModel {
    static let key = "bibbles.dev.liveVoiceModel"
    /// Gemini 3.8 Live straight from Google (the Gemini API row's key, else the Vertex row's).
    static let gemini = "gemini"
    /// Gemini Live 1 (Dec 2026, Google's recommended Live model): the Gemini API key only (not on Vertex yet).
    static let geminiLive1 = "geminiLive1"
    /// Gemini Live Duplex 1 (Dec 2026): listens while it speaks. Google's Live Interactions API with the
    /// Gemini API key only (no Vertex, no BidiGenerateContent).
    static let geminiDuplex1 = "geminiDuplex1"
    /// Qwen 3.8 Omni Flash Realtime through EmpirioLabs (the EmpirioLabs key).
    static let qwen = "qwen"

    /// GPT-Live-1.2 talking, GPT Sol 6.2 (medium effort) doing the task, straight from OpenAI (the OpenAI key).
    static let gptLive = "gptLive"

    static var usesQwen: Bool { UserDefaults.standard.string(forKey: key) == qwen }
    /// The cascade is part of it: the one used until another is chosen, and always while the choice is hidden.
    static var usesGPTLive: Bool { !LiveCascadeSettings.showsOptions || (UserDefaults.standard.string(forKey: key) ?? gptLive) == gptLive }
    static var usesGeminiLive1: Bool { UserDefaults.standard.string(forKey: key) == geminiLive1 }
    static var usesGeminiDuplex1: Bool { UserDefaults.standard.string(forKey: key) == geminiDuplex1 }

    static let duplexModel = "gemini-live-duplex-1"

    /// Google's model code for the picked Gemini Live model.
    static var geminiModel: String {
        usesGeminiDuplex1 ? duplexModel : usesGeminiLive1 ? "gemini-live-1" : "gemini-3.8-live"
    }
    static func geminiName(_ model: String) -> String {
        model == duplexModel ? "Gemini Live Duplex 1" : model == "gemini-live-1" ? "Gemini Live 1" : "Gemini 3.8 Live"
    }
}

/// Provider keys, stored ONLY in this Mac's Keychain (one item per provider,
/// this device only, readable while unlocked). Never in code, files, logs,
/// UserDefaults, analytics or crash reports, and never sent to the Bibbles
/// server. A saved key is never shown again: only its last 4 characters.
enum DeveloperKeychain {
    static let defaultService = "com.bibbles.dev.keys"
    /// Tests use their own service name so real keys are never touched.
    static var service = defaultService
    /// The old router-only key, moved into the `anthropic` slot. A var only
    /// so tests can use their own name.
    static var legacyService = "com.bibbles.dev.router"
    static let legacyAccount = "anthropic-router-test-key"

    /// Self-test only: when set, the Keychain is never touched.
    static var testOverride: [DeveloperKeySlot: String]?

    private static let lock = NSLock()
    private static var cache: [DeveloperKeySlot: String?] = [:]

    static func read(_ slot: DeveloperKeySlot, refresh: Bool = false) -> String? {
        if let testOverride { return testOverride[slot] }
        lock.lock()
        defer { lock.unlock() }
        if !refresh, let cached = cache[slot] { return cached }
        let value = readItem(service: service, account: slot.rawValue)
        cache[slot] = .some(value)
        return value
    }

    static func has(_ slot: DeveloperKeySlot) -> Bool { read(slot)?.isEmpty == false }

    /// Trims and saves; an empty key saves nothing.
    @discardableResult
    static func save(_ key: String, for slot: DeveloperKeySlot) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if testOverride != nil {
            testOverride?[slot] = trimmed
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        deleteItem(service: service, account: slot.rawValue)
        let ok = addItem(trimmed, service: service, account: slot.rawValue)
        cache[slot] = .some(ok ? trimmed : nil)
        return ok
    }

    static func remove(_ slot: DeveloperKeySlot) {
        if testOverride != nil {
            testOverride?[slot] = nil
            return
        }
        lock.lock()
        defer { lock.unlock() }
        deleteItem(service: service, account: slot.rawValue)
        cache[slot] = .some(nil)
    }

    /// "Not set" or "Set ✓ ····abcd" (last 4 characters only).
    static func status(_ slot: DeveloperKeySlot) -> String {
        guard let key = read(slot), !key.isEmpty else { return "Not set" }
        return "Set ✓ ····" + String(key.suffix(4))
    }

    /// Paste & Save: reads the clipboard, trims, saves, then clears the
    /// clipboard so the key doesn't stay there.
    @discardableResult
    static func pasteAndSave(_ slot: DeveloperKeySlot, pasteboard: NSPasteboard = .general) -> Bool {
        guard let pasted = pasteboard.string(forType: .string),
              !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let ok = save(pasted, for: slot)
        pasteboard.clearContents()
        return ok
    }

    /// First launch of a developer build: moves the old router key into the
    /// `anthropic` slot (unless one is already there), then deletes the old item.
    static func migrateLegacyRouterKey() {
        guard testOverride == nil,
              let legacy = readItem(service: legacyService, account: legacyAccount) else { return }
        if !has(.anthropic) { save(legacy, for: .anthropic) }
        if has(.anthropic) { deleteItem(service: legacyService, account: legacyAccount) }
    }

    /// Forgets cached values (tests switch services).
    static func resetCache() {
        lock.lock()
        cache = [:]
        lock.unlock()
    }

    // MARK: Keychain items

    static func readItem(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    static func addItem(_ value: String, service: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func deleteItem(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Key test (one tiny request)

enum DeveloperKeyTestResult: Equatable {
    case ok(String?)
    case invalidKey, noCredit, rateLimited, network
    case other(String)

    var text: String {
        switch self {
        case .ok(let detail): return detail.map { "OK · \($0)" } ?? "OK"
        case .invalidKey: return "invalid key"
        case .noCredit: return "no credit"
        case .rateLimited: return "rate limited"
        case .network: return "network"
        case .other(let problem): return problem
        }
    }

    var isOK: Bool { if case .ok = self { return true } else { return false } }
}

enum DeveloperKeyTester {
    /// The smallest request that proves the key works. The key always goes
    /// in a header, never in a URL.
    static func request(for slot: DeveloperKeySlot, key: String) -> URLRequest {
        var request: URLRequest
        switch slot {
        case .openrouter:
            // Also reports the remaining credit.
            request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": HybridRouter.model, "max_tokens": 1,
                "messages": [["role": "user", "content": "hi"]]
            ])
        case .deepgram:
            request = URLRequest(url: URL(string: "https://api.deepgram.com/v1/projects")!)
            request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
        case .openai:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .google:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .vertex:
            request = GoogleVertex.testRequest(key: key) ?? URLRequest(url: URL(string: GoogleVertex.base)!)
        case .empirio:
            request = URLRequest(url: URL(string: "https://api.empiriolabs.ai/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .composio:
            request = URLRequest(url: URL(string: "https://backend.composio.dev/api/v3.1/auth_configs?limit=1")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        request.timeoutInterval = 15
        return request
    }

    static func test(_ slot: DeveloperKeySlot, session: URLSession = .shared) async -> DeveloperKeyTestResult {
        guard let key = DeveloperKeychain.read(slot), !key.isEmpty else { return .other("not set") }
        do {
            let (data, response) = try await session.data(for: request(for: slot, key: key))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // The Vertex row: one tiny answer from Vertex AI.
            if slot == .vertex { return classifyVertex(status: status, body: data) }
            return classify(slot: slot, status: status, body: data)
        } catch {
            return .network
        }
    }

    /// A Vertex key's test: OK, or which problem (a model name Vertex doesn't have means the key itself works).
    static func classifyVertex(status: Int, body: Data) -> DeveloperKeyTestResult {
        switch status {
        case 200..<300: return .ok("Vertex")
        case 404: return .other("key works on Vertex, but it has no model “\(GoogleVertex.testModel)”")
        case 401, 403:
            return .other(vertexRefusal(status: status, body: body))
        default:
            let result = classify(slot: .vertex, status: status, body: body)
            return result == .other("http \(status)") ? .other(vertexRefusal(status: status, body: body)) : result
        }
    }

    /// Why Vertex said no, in Google's own terms (never the Gemini API row's advice).
    static func vertexRefusal(status: Int, body: Data) -> String {
        let raw = String(decoding: body, as: UTF8.self)
        if raw.contains("API_KEY_SERVICE_BLOCKED") || raw.lowercased().contains("are blocked") {
            return "Vertex: this key is not allowed to call Vertex AI. In Google Cloud → Credentials → this key → API restrictions, add “Vertex AI API”"
        }
        if raw.contains("SERVICE_DISABLED") || raw.contains("has not been used") || raw.contains("is disabled") {
            return "Vertex: the Vertex AI API is off in this key's project. Turn on “Vertex AI API” in Google Cloud"
        }
        if raw.contains("API_KEY_INVALID") || raw.lowercased().contains("api key not valid") {
            return "Vertex: Google says this key is not valid. Copy the Vertex AI key again"
        }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let message = ((object?["error"] as? [String: Any])?["message"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "Vertex refused the key (http \(status))"
            : "Vertex (http \(status)): " + String(message.prefix(220))
    }

    /// Turns the reply into the exact problem, for every provider.
    static func classify(slot: DeveloperKeySlot, status: Int, body: Data) -> DeveloperKeyTestResult {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let message = (((object?["error"] as? [String: Any])?["message"] as? String)
            ?? (object?["error"] as? String) ?? (object?["err_msg"] as? String) ?? "").lowercased()
        switch status {
        case 200..<300:
            if slot == .openrouter, let info = object?["data"] as? [String: Any] {
                if let left = (info["limit_remaining"] as? NSNumber)?.doubleValue {
                    return left <= 0 ? .noCredit : .ok(String(format: "$%.2f credit left", left))
                }
                return .ok("no credit limit set")
            }
            return .ok(nil)
        case 403 where slot == .google && (message.contains("blocked") || message.contains("not been used")
                                              || message.contains("disabled") || message.contains("permission")):
            // A real key that isn't allowed to call the Gemini API (generativelanguage.googleapis.com): a
            // Google Cloud key restricted to other APIs, or the API not turned on in its project.
            return .other("key not allowed for the Gemini API: tick “Gemini API (AI Studio)” in its restrictions")
        case 401, 403:
            return .invalidKey
        case 402:
            return .noCredit
        case 429:
            return message.contains("quota") || message.contains("billing") ? .noCredit : .rateLimited
        case 400 where message.contains("credit") || message.contains("billing"):
            return .noCredit
        case 400 where slot == .google && message.contains("api key"):
            return .invalidKey
        default:
            return .other("http \(status)")
        }
    }
}
#endif

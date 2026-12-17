#if !BIBBLES_DISTRIBUTION
import Foundation
import Security

enum ScreenPlannerMode: String, CaseIterable {
    case bibbles, direct, device

    var title: String {
        switch self {
        case .bibbles: return "Bibbles model"
        case .direct: return "Local mode · OpenRouter"
        case .device: return "On-device practice"
        }
    }
}

enum LocalScreenPlannerError: LocalizedError {
    case missingKey, requestFailed(Int), invalidReply

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Add an OpenRouter key in Settings → Developer, or choose another screen planner."
        case .requestFailed(let status): return "OpenRouter couldn’t plan the step (HTTP \(status)). Check your key and OpenRouter account."
        case .invalidReply: return "OpenRouter returned an incomplete or unreadable step."
        }
    }
}

enum LocalScreenPlanner {
    private static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func request(messages: [[String: String]], key: String) throws -> URLRequest {
        guard !key.isEmpty else { throw LocalScreenPlannerError.missingKey }
        var request = URLRequest(url: endpoint, timeoutInterval: 9)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "openai/gpt-5-mini",
            "messages": messages,
            "max_tokens": 400,
            "reasoning": ["effort": "low"],
            "provider": ["data_collection": "deny"]
        ])
        return request
    }

    static func reply(messages: [[String: String]], key: String) async throws -> String {
        let (data, response) = try await session.data(for: request(messages: messages, key: key))
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw LocalScreenPlannerError.invalidReply }
        return try decode(data, status: response.statusCode)
    }

    static func decode(_ data: Data, status: Int) throws -> String {
        guard (200..<300).contains(status) else { throw LocalScreenPlannerError.requestFailed(status) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (object["choices"] as? [[String: Any]])?.first,
              first["finish_reason"] as? String == "stop",
              let message = first["message"] as? [String: Any],
              let text = message["content"] as? String, !text.isEmpty else { throw LocalScreenPlannerError.invalidReply }
        return text
    }
}

enum LocalScreenPlannerKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: RouterKeychain.service,
         kSecAttrAccount as String: "openrouter-screen-planner-key"]
    }

    static func read() -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ input: String) -> Bool {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-or-"), key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        let value = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var attributes = query
        attributes.merge(value) { _, value in value }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
#endif

import Foundation

protocol Backend {
    func ensureReady() async throws
    func chat(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?, session: URLSession) async throws -> String
    func chatStream(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?, session: URLSession,
                    onUpdate: @MainActor (String) -> Void) async throws -> ChatStreamResult
    func vision(body: [String: Any], tier: WorkerAPI.VisionTier, session: URLSession) async throws -> Data
    func transcribe(wav: Data, language: String?, session: URLSession) async throws -> String
    func speechPCM(text: String, voice: String, session: URLSession) async throws -> Data
    func me(session: URLSession) async throws -> [String: Any]
    func deleteAccount(session: URLSession) async throws
}

enum Backends {
    static var isLocal: Bool {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        return LocalMode.isOn
        #else
        return false
        #endif
    }

    static var current: Backend {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if LocalMode.isOn { return LocalBackend() }
        #endif
        return WorkerBackend()
    }
}

/// The existing Worker entry points continue to own the authenticated request contract.
private struct WorkerBackend: Backend {
    func ensureReady() async throws {
        _ = try await AccountSession.shared.workerAccessToken()
    }

    func chat(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?, session: URLSession) async throws -> String {
        try await WorkerAPI.chat(mode: mode, messages: messages, maxTokens: maxTokens, session: session)
    }

    func chatStream(mode: WorkerAPI.Mode, messages: [[String: String]], maxTokens: Int?, session: URLSession,
                    onUpdate: @MainActor (String) -> Void) async throws -> ChatStreamResult {
        try await WorkerAPI.chatStream(mode: mode, messages: messages, maxTokens: maxTokens, session: session, onUpdate: onUpdate)
    }

    func vision(body: [String: Any], tier: WorkerAPI.VisionTier, session: URLSession) async throws -> Data {
        try await WorkerAPI.vision(body: body, tier: tier, session: session)
    }

    func transcribe(wav: Data, language: String?, session: URLSession) async throws -> String {
        try await WorkerAPI.transcribe(wav: wav, language: language, session: session)
    }

    func speechPCM(text: String, voice: String, session: URLSession) async throws -> Data {
        try await WorkerAPI.speechPCM(text: text, voice: voice, session: session)
    }

    func me(session: URLSession) async throws -> [String: Any] {
        try await WorkerAPI.me(session: session)
    }

    func deleteAccount(session: URLSession) async throws {
        try await WorkerAPI.deleteAccount(session: session)
    }
}

#if BIBBLES_DEVELOPER
import Foundation

/// Who does the cascade's tasks. One of them does all of a run's: they are never mixed (`LiveMiniRun`).
enum LiveWorker: String, Equatable, CaseIterable {
    case miniMax, haiku

    var name: String { self == .haiku ? LiveHaikuWire.name : LiveMiniWire.name }
    var shortName: String { self == .haiku ? "Haiku 5.5" : "MiniMax" }
    var model: String { self == .haiku ? LiveHaikuWire.model : LiveMiniWire.model }
    var effort: String { self == .haiku ? LiveHaikuWire.effort : LiveMiniWire.effort }
    /// Whose key it needs.
    var keyName: String { self == .haiku ? "Anthropic" : "OpenRouter" }

    /// After Live's own rules.
    var part: String { self == .haiku ? unit.worded(LiveMiniWire.part) + LiveHaikuWire.part : LiveMiniWire.part }
    /// How it counts places on the window's picture.
    var unit: LivePictureUnit { self == .haiku ? .pixels : .thousandths }

    /// The conversation is kept in the chat format for both; Haiku's is written anew for each request, always the same way.
    func body(system: String, tools: [[String: Any]], messages: [[String: Any]], provider: [String: Any], session: String,
              turn: Int) -> [String: Any] {
        self == .haiku ? LiveHaikuWire.body(system: system, tools: tools, messages: messages)
            : LiveMiniWire.body(system: system, tools: tools, messages: messages, provider: provider, session: session, turn: turn)
    }

    /// The tokens a request that only gets the cache ready may answer with.
    var warmTokens: Int { self == .haiku ? 0 : LiveMiniWire.warmTokens }

    func answer(_ object: [String: Any]) -> LiveMiniWire.Answer? {
        self == .haiku ? LiveHaikuWire.answer(object) : LiveMiniWire.answer(object)
    }

    /// Who answered, for the developer log.
    func host(_ object: [String: Any]?) -> String { self == .haiku ? "anthropic" : object?["provider"] as? String ?? "?" }
}

/// Haiku 5.5's requests and answers, in Anthropic's Messages format.
enum LiveHaikuWire {
    static let model = "claude-haiku-5-5"
    static let name = "Haiku 5.5"
    /// It thinks as much as a step needs; at "low" the least, as MiniMax does here: the user waits for each step.
    static let effort = "low"

    /// At this effort it may stop before a long task is done.
    static let part = """

        - Keep working until everything the user asked for is done; stop to ask only when you can't go on without them. Don't \
        add anything that wasn't asked for.
        """

    /// Two marks: the tools and instructions, which are the same in every request; and the conversation so far, which only
    /// grows. What was sent before is read from the cache at a tenth of the price.
    static func body(system: String, tools: [[String: Any]], messages: [[String: Any]]) -> [String: Any] {
        let mark = ["type": "ephemeral"]
        var turns = self.messages(messages)
        if var last = turns.last, var content = last["content"] as? [[String: Any]], !content.isEmpty {
            content[content.count - 1]["cache_control"] = mark
            last["content"] = content
            turns[turns.count - 1] = last
        }
        return ["model": model, "max_tokens": LiveMiniWire.maxTokens, "system": [["type": "text", "text": system, "cache_control": mark]],
                "tools": self.tools(tools), "messages": turns, "thinking": ["type": "adaptive"], "output_config": ["effort": effort]]
    }

    static func tools(_ chat: [[String: Any]]) -> [[String: Any]] {
        chat.compactMap { tool in
            guard let function = tool["function"] as? [String: Any], let name = function["name"] as? String else { return nil }
            return ["name": name, "description": function["description"] ?? "", "input_schema": function["parameters"] ?? ["type": "object"]]
        }
    }

    /// The chat format's messages as Anthropic takes them: its own answers exactly as they came (its thinking counts only
    /// then), and what follows an answer in one turn: the results first, then the user's words and the picture.
    static func messages(_ chat: [[String: Any]]) -> [[String: Any]] {
        var turns: [(role: String, content: [[String: Any]])] = []
        for message in chat {
            let role: String
            var content: [[String: Any]] = []
            switch message["role"] as? String {
            case "assistant":
                role = "assistant"
                content = message["blocks"] as? [[String: Any]] ?? text(message["content"])
            case "tool":
                role = "user"
                content = [["type": "tool_result", "tool_use_id": message["tool_call_id"] ?? "", "content": message["content"] ?? ""]]
            default:
                role = "user"
                content = text(message["content"])
            }
            guard !content.isEmpty else { continue }
            if turns.last?.role == role { turns[turns.count - 1].content += content } else { turns.append((role, content)) }
        }
        return turns.map { ["role": $0.role, "content": $0.content] }
    }

    private static func text(_ content: Any?) -> [[String: Any]] {
        if let words = content as? String { return words.isEmpty ? [] : [["type": "text", "text": words]] }
        return (content as? [[String: Any]] ?? []).compactMap { part in
            if let words = part["text"] as? String { return words.isEmpty ? nil : ["type": "text", "text": words] }
            guard let url = (part["image_url"] as? [String: Any])?["url"] as? String, let comma = url.firstIndex(of: ",") else { return nil }
            return ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": String(url[url.index(after: comma)...])]]
        }
    }

    static func answer(_ object: [String: Any]) -> LiveMiniWire.Answer? {
        guard let content = object["content"] as? [[String: Any]] else { return nil }
        // An empty text can't be sent back; everything else goes back as it came.
        let blocks = content.filter { $0["type"] as? String != "text" || ($0["text"] as? String)?.isEmpty == false }
        let calls = blocks.compactMap { block -> LiveMiniWire.Call? in
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
            var input = block["input"] as? [String: Any]
            let last = (input?.removeValue(forKey: "last_words") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LiveMiniWire.Call(id: id, name: name, input: input, lastWords: last?.isEmpty == false ? last : nil)
        }
        let finish: String
        switch object["stop_reason"] as? String {
        case "max_tokens", "model_context_window_exceeded": finish = "length"
        case "refusal": finish = "content_filter"
        default: finish = "stop"
        }
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        return LiveMiniWire.Answer(finish: finish, message: ["role": "assistant", "content": text, "blocks": blocks], calls: calls,
                                   text: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
#endif

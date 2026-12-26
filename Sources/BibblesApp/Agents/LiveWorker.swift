#if BIBBLES_DEVELOPER
import Foundation

/// Who does the cascade's tasks. One of them does all of a run's: they are never mixed (`LiveMiniRun`).
enum LiveWorker: String, Equatable, CaseIterable {
    case miniMax, haiku, terra

    var name: String {
        switch self {
        case .miniMax: return LiveMiniWire.name
        case .haiku: return LiveHaikuWire.name
        case .terra: return LiveTerraWire.name
        }
    }
    var shortName: String {
        switch self {
        case .miniMax: return "MiniMax"
        case .haiku: return "Haiku 5.5"
        case .terra: return "Terra 6.1"
        }
    }
    var model: String {
        switch self {
        case .miniMax: return LiveMiniWire.model
        case .haiku: return LiveHaikuWire.model
        case .terra: return LiveTerraWire.model
        }
    }
    var effort: String {
        switch self {
        case .miniMax: return LiveMiniWire.effort
        case .haiku: return LiveHaikuWire.effort
        case .terra: return LiveTerraWire.effort
        }
    }
    /// Whose key it needs.
    var keyName: String {
        switch self {
        case .miniMax: return "OpenRouter"
        case .haiku: return "Anthropic"
        case .terra: return "OpenAI"
        }
    }

    /// After Live's own rules. Terra gets the same as Haiku.
    var part: String { self == .miniMax ? LiveMiniWire.part : unit.worded(LiveMiniWire.part) + LiveHaikuWire.part }
    /// How it counts places on the window's picture.
    var unit: LivePictureUnit { self == .miniMax ? .thousandths : .pixels }

    /// The conversation is kept in the chat format for all; Haiku's and Terra's are written anew for each request, always the same way.
    func body(system: String, tools: [[String: Any]], messages: [[String: Any]], provider: [String: Any], session: String,
              turn: Int) -> [String: Any] {
        switch self {
        case .miniMax: return LiveMiniWire.body(system: system, tools: tools, messages: messages, provider: provider, session: session, turn: turn)
        case .haiku: return LiveHaikuWire.body(system: system, tools: tools, messages: messages)
        case .terra: return LiveTerraWire.body(system: system, tools: tools, messages: messages)
        }
    }

    /// The request that only gets the cache ready as Live starts.
    func warmBody(system: String, tools: [[String: Any]], provider: [String: Any], session: String) -> [String: Any] {
        if self == .terra { return LiveTerraWire.warmBody(system: system, tools: tools) }
        var body = self.body(system: system, tools: tools, messages: [LiveMiniWire.user("Live starts now. Say ok.")], provider: provider,
                        session: session, turn: 0)
        body["max_tokens"] = self == .haiku ? 0 : LiveMiniWire.warmTokens
        return body
    }

    func answer(_ object: [String: Any]) -> LiveMiniWire.Answer? {
        switch self {
        case .miniMax: return LiveMiniWire.answer(object)
        case .haiku: return LiveHaikuWire.answer(object)
        case .terra: return LiveTerraWire.answer(object)
        }
    }

    /// Who answered, for the developer log.
    func host(_ object: [String: Any]?) -> String {
        switch self {
        case .miniMax: return object?["provider"] as? String ?? "?"
        case .haiku: return "anthropic"
        case .terra: return "openai"
        }
    }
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

/// GPT-6.1 Terra's requests and answers, in OpenAI's Responses format: it takes tools in no other.
enum LiveTerraWire {
    static let model = "gpt-6.1-terra"
    static let name = "GPT-6.1 Terra"
    /// As Haiku here: the user waits for each step.
    static let effort = "low"

    /// OpenAI marks the end of the latest message by itself, and finds the ends of the ones before it, and of the rules: the tools,
    /// the rules and the conversation so far are read from its cache at a twentieth of the price. The rules are a message, since
    /// "instructions" can't be marked. Nothing is kept at OpenAI (`store`).
    static func body(system: String, tools: [[String: Any]], messages: [[String: Any]]) -> [String: Any] {
        let rules: [String: Any] = ["role": "developer", "content": [["type": "input_text", "text": system]]]
        return ["model": model, "store": false, "max_output_tokens": LiveMiniWire.maxTokens, "input": [rules] + items(messages),
                "tools": self.tools(tools), "tool_choice": "auto", "reasoning": ["effort": effort], "prompt_cache_options": ["mode": "implicit"]]
    }

    /// Writes the rules and tools to the cache and answers nothing.
    static func warmBody(system: String, tools: [[String: Any]]) -> [String: Any] {
        var body = self.body(system: system, tools: tools, messages: [])
        body["prompt_cache_options"] = ["mode": "implicit", "prewarm": true] as [String: Any]
        return body
    }

    /// Not strict: left out, OpenAI would make every field a tool has one that must be sent.
    static func tools(_ chat: [[String: Any]]) -> [[String: Any]] {
        chat.compactMap { tool in
            guard let function = tool["function"] as? [String: Any], let name = function["name"] as? String else { return nil }
            return ["type": "function", "name": name, "description": function["description"] ?? "",
                    "parameters": function["parameters"] ?? ["type": "object"], "strict": false]
        }
    }

    /// The chat format's messages as Responses takes them: what it sent goes back as it came, its thinking with it.
    static func items(_ chat: [[String: Any]]) -> [[String: Any]] {
        chat.flatMap { message -> [[String: Any]] in
            switch message["role"] as? String {
            case "assistant":
                if let items = message["items"] as? [[String: Any]] { return items }
                let words = message["content"] as? String ?? ""
                return words.isEmpty ? [] : [["role": "assistant", "content": words]]
            case "tool":
                return [["type": "function_call_output", "call_id": message["tool_call_id"] ?? "", "output": message["content"] ?? ""]]
            default:
                let content = parts(message["content"])
                return content.isEmpty ? [] : [["role": "user", "content": content]]
            }
        }
    }

    /// "high" leaves a picture of up to 2,048 pixels and 2,500 patches as it is, so places on it are its own pixels
    /// (`LivePictureUnit.size` stays below both).
    private static func parts(_ content: Any?) -> [[String: Any]] {
        if let words = content as? String { return words.isEmpty ? [] : [["type": "input_text", "text": words]] }
        return (content as? [[String: Any]] ?? []).compactMap { part in
            if let words = part["text"] as? String { return words.isEmpty ? nil : ["type": "input_text", "text": words] }
            guard let url = (part["image_url"] as? [String: Any])?["url"] as? String else { return nil }
            return ["type": "input_image", "image_url": url, "detail": "high"]
        }
    }

    static func answer(_ object: [String: Any]) -> LiveMiniWire.Answer? {
        guard let output = object["output"] as? [[String: Any]] else { return nil }
        var calls: [LiveMiniWire.Call] = [], items: [[String: Any]] = []
        var words: [(text: String, isFinal: Bool)] = []
        var declined = false
        for item in output {
            var item = item
            switch item["type"] as? String {
            case "function_call":
                guard let id = item["call_id"] as? String, !id.isEmpty, let name = item["name"] as? String else { continue }
                let sent = item["arguments"] as? String ?? ""
                let isEmpty = sent.allSatisfy(\.isWhitespace)
                var input = isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(sent.utf8))) as? [String: Any]
                // Sent back unreadable, they could have the next request refused.
                if input == nil || isEmpty { item["arguments"] = "{}" }
                let last = (input?.removeValue(forKey: "last_words") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                calls.append(LiveMiniWire.Call(id: id, name: name, input: input, lastWords: last?.isEmpty == false ? last : nil))
            case "message":
                let content = item["content"] as? [[String: Any]] ?? []
                if content.contains(where: { $0["type"] as? String == "refusal" }) { declined = true }
                let text = content.compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                if !text.isEmpty { words.append((text, item["phase"] as? String != "commentary")) }
            default: break
            }
            items.append(item)
        }
        // What it says on the way isn't the answer when there is one.
        let final = words.filter(\.isFinal)
        let text = (final.isEmpty ? words : final).map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var finish = declined ? "content_filter" : "stop"
        if object["status"] as? String == "incomplete" {
            let why = (object["incomplete_details"] as? [String: Any])?["reason"] as? String
            finish = why == "content_filter" ? "content_filter" : "length"
        }
        return LiveMiniWire.Answer(finish: finish, message: ["role": "assistant", "content": text, "items": items], calls: calls, text: text)
    }
}
#endif

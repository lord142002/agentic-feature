#if BIBBLES_DEVELOPER
import Foundation

// Live's cascade (Settings → Developer → Live cascade; off unless turned on). GPT-Live only hears and speaks; Bibbles
// itself is its backend: it asks MiniMax M3.1 Flash (through OpenRouter) what to do, runs each step with the same Live
// tools and checks, and gives GPT-Live the answer to say. No other model works on a task. When MiniMax can't be
// reached, Live goes on with Sol, as without the cascade.
//
// Kept free of AppKit and WebRTC so it can be tested on its own.

// MARK: What was said

/// What the user and GPT-Live said since MiniMax was last told. GPT-Live's delegation names no task: these are its words.
struct LiveSpokenWords: Equatable {
    struct Line: Equatable {
        let isUser: Bool
        var text: String
    }

    static let maxCharacters = 6_000
    private(set) var lines: [Line] = []

    var hasUser: Bool { lines.contains { $0.isUser && $0.text.contains { !$0.isWhitespace } } }

    mutating func add(_ text: String, isUser: Bool) {
        guard !text.isEmpty else { return }
        if let last = lines.last, last.isUser == isUser {
            lines[lines.count - 1].text += text
        } else {
            lines.append(Line(isUser: isUser, text: text))
        }
        while lines.count > 1, lines.reduce(0, { $0 + $1.text.count }) > Self.maxCharacters { lines.removeFirst() }
    }

    /// The words up to the user's last, and forgets them. GPT-Live's own before the user's first are left out: they only
    /// repeat the last result. nil: the user said nothing.
    mutating func take() -> String? {
        guard hasUser, let last = lines.lastIndex(where: \.isUser) else { return nil }
        let kept = lines[...last].drop { !$0.isUser }.compactMap { line -> Line? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Line(isUser: line.isUser, text: text)
        }
        lines.removeSubrange(...last)
        if kept.count == 1 { return kept[0].text }
        return kept.map { ($0.isUser ? "User: " : "Bibbles: ") + $0.text }.joined(separator: "\n")
    }
}

// MARK: What MiniMax is sent

/// MiniMax's requests and answers, in OpenRouter's chat format.
enum LiveMiniWire {
    static let model = "minimax/minimax-m3.1-flash"
    static let name = "MiniMax M3.1 Flash"
    /// It always thinks, and at "max" when nothing is sent. Live's steps are small, and the user waits for each.
    static let effort = "low"
    /// Thinking counts towards it, and a step may type a whole block of code.
    static let maxTokens = 16_000
    /// The most of one result it reads.
    static let maxText = 24_000

    /// The same hosts in the same order on every request: each keeps its own cache, so a request that went elsewhere
    /// would pay in full. All three cache by themselves, at the list price; the first was the quickest one measured. When
    /// one is down, or keeps data, the next answers.
    static let hosts = ["parasail", "together", "fireworks"]

    /// After Live's own rules. Nothing here changes from day to day: the cache reads a start that is the same.
    static let part = """

        How you work here: you do the tasks, and Bibbles' voice talks with the user. You read the user's words as speech \
        recognition heard them, so a name may be misheard: take what fits. The voice tells the user your final answer: \
        one or two short plain sentences in the user's language, no lists, links or ids, and only what results show.
        - Each request comes with the controls in front, so get_screen first is not needed. Do everything that was asked, \
        then answer without a tool call. If only a question was asked, just answer it.
        - You see the window only in a picture: ask with get_screen picture "yes" when the controls don't tell enough \
        (a video, a canvas, a photo, a design app). "The window picture" in a tool's text is the last one you got; x and y \
        run from 0 to 1000 on it. A step that failed or changed nothing may come with one.
        - Several calls in one answer run in order and stop at the first that doesn't work: put steps together when you \
        already know each of them.
        - If a detail is unclear, take the most sensible choice, go on, and say what you chose. Bibbles itself asks the user \
        before it sends, posts or deletes: just call the tool.
        - "The user just said" after a result is new: follow it.
        """

    /// Live's tools in the chat format. get_screen can bring a picture: this model gets no video of the screen.
    static func tools(_ live: [[String: Any]]) -> [[String: Any]] {
        live.compactMap { tool -> [String: Any]? in
            guard let name = tool["name"] as? String, var parameters = tool["parameters"] as? [String: Any] else { return nil }
            if name == "get_screen" {
                var fields = parameters["properties"] as? [String: Any] ?? [:]
                fields["picture"] = ["type": "string", "description": "yes to also get a picture of the window in front."]
                parameters["properties"] = fields
                parameters["required"] = [String]()
            }
            let function: [String: Any] = ["name": name, "description": tool["description"] ?? "", "parameters": parameters]
            return ["type": "function", "function": function]
        }
    }

    /// The instructions and tools come first and never change in a run, and the conversation only grows: the host reads
    /// all that came before from its cache, by itself, at a tenth of the price.
    static func body(system: String, tools: [[String: Any]], messages: [[String: Any]], provider: [String: Any],
                     session: String) -> [String: Any] {
        let first: [String: Any] = ["role": "system", "content": system]
        let hosting = provider.merging(["order": hosts]) { $1 }
        return ["model": model, "messages": [first] + messages, "tools": tools, "tool_choice": "auto", "max_tokens": maxTokens,
                "reasoning": ["effort": effort], "provider": hosting, "session_id": session, "usage": ["include": true]]
    }

    static func user(_ text: String, picture jpeg: Data? = nil) -> [String: Any] {
        guard let jpeg else { return ["role": "user", "content": text] }
        let image: [String: Any] = ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]
        return ["role": "user", "content": [["type": "text", "text": text], image]]
    }

    static func result(_ id: String, _ response: [String: Any]) -> [String: Any] {
        ["role": "tool", "tool_call_id": id, "content": String(text(response).prefix(maxText))]
    }

    /// The conversation without its pictures, for a host that takes none.
    static func withoutPictures(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            guard let parts = message["content"] as? [[String: Any]], message["role"] as? String == "user" else { return message }
            return user(parts.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        }
    }

    static func hasPictures(_ messages: [[String: Any]]) -> Bool {
        messages.contains { ($0["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "image_url" } == true }
    }

    /// The keys in one fixed order: the cache reads only a start that is the same, byte for byte.
    static func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }

    static func text(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object), let data = try? data(object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func short(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    struct Reply {
        let status: Int
        let data: Data
        var retryAfter: Double?
    }

    /// Busy or down for a moment: worth asking once more.
    static func busy(_ status: Int) -> Bool { status == 429 || (500...599).contains(status) }

    struct Call {
        let id: String
        let name: String
        /// nil: they weren't a JSON object.
        let input: [String: Any]?
    }

    struct Answer {
        let finish: String
        /// To send back: MiniMax wants its thinking and its calls as they came.
        let message: [String: Any]
        let calls: [Call]
        let text: String
    }

    static func answer(_ object: [String: Any]) -> Answer? {
        guard let choice = (object["choices"] as? [[String: Any]])?.first, let message = choice["message"] as? [String: Any] else { return nil }
        var kept: [String: Any] = ["role": "assistant", "content": message["content"] ?? ""]
        for key in ["reasoning", "reasoning_details"] {
            if let value = message[key], !(value is NSNull) { kept[key] = value }
        }
        var calls: [Call] = []
        let sent = (message["tool_calls"] as? [[String: Any]] ?? []).compactMap { call -> [String: Any]? in
            guard let id = call["id"] as? String, !id.isEmpty, let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String else { return nil }
            let words = function["arguments"] as? String ?? ""
            let empty = words.allSatisfy(\.isWhitespace)
            let input = empty ? [:] : (try? JSONSerialization.jsonObject(with: Data(words.utf8))) as? [String: Any]
            calls.append(Call(id: id, name: name, input: input))
            // Sent back unreadable, they would have the next request refused.
            return ["id": id, "type": "function", "function": ["name": name, "arguments": input == nil || empty ? "{}" : words]]
        }
        if !sent.isEmpty { kept["tool_calls"] = sent }
        var text = message["content"] as? String ?? ""
        // Some hosts leave the thinking in the answer.
        text = text.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        return Answer(finish: choice["finish_reason"] as? String ?? "", message: kept, calls: calls,
                      text: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The status of an answer: OpenRouter also reports a host's failure inside a 200.
    static func status(_ status: Int, _ object: [String: Any]?) -> Int {
        guard (200..<300).contains(status), let object else { return status }
        let choice = (object["choices"] as? [[String: Any]])?.first
        guard let error = (object["error"] ?? choice?["error"]) as? [String: Any] else {
            return choice?["finish_reason"] as? String == "error" ? 502 : status
        }
        return (error["code"] as? NSNumber)?.intValue ?? 502
    }
}

/// One answer's tokens and price. OpenRouter says what it charged; else the list price (24 Dec).
struct LiveMiniUsage: Equatable {
    static let input = 0.15, cached = 0.015, output = 0.60
    let tokens: Int, read: Int, written: Int, out: Int
    let cost: Double

    init(_ usage: [String: Any]) {
        func count(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
        let details = usage["prompt_tokens_details"] as? [String: Any] ?? [:]
        tokens = count(usage["prompt_tokens"])
        read = count(details["cached_tokens"])
        written = count(details["cache_write_tokens"])
        out = count(usage["completion_tokens"])
        let listed = (Double(max(0, tokens - read)) * Self.input + Double(read) * Self.cached + Double(out) * Self.output) / 1_000_000
        let charged = (usage["cost"] as? NSNumber)?.doubleValue ?? 0
        cost = charged > 0 ? charged : listed
    }

    /// As `GPTLiveBill` counts a backend's answer.
    var response: [String: Any] {
        let details = ["cached_tokens": read, "cache_write_tokens": written]
        let usage: [String: Any] = ["input_tokens": tokens, "input_tokens_details": details, "output_tokens": out]
        return ["usage": usage]
    }
}

// MARK: One Live run

/// MiniMax's side of one Live run: from GPT-Live's delegation to the words GPT-Live says about it.
@MainActor
final class LiveMiniRun {
    struct Hooks {
        /// Runs one Live tool with all its checks.
        var act: (String, [String: Any]) async -> [String: Any]
        /// Stops the step it is on.
        var cancelStep: () -> Void
        /// The window in front, when the user shares the screen.
        var picture: () async -> Data?
        /// One request to OpenRouter.
        var send: (Data, Double) async throws -> LiveMiniWire.Reply
        /// Sends an event to GPT-Live; false if it couldn't be sent.
        var tell: ([String: Any]) -> Bool
        /// The notch.
        var onStep: (String) -> Void
        /// Each answer's tokens, as it comes: a stop never loses what was already paid.
        var spent: (LiveMiniUsage) -> Void
        /// Numbers and names only, for the developer log.
        var log: ([String: Any]) -> Void
        /// Today's date and time.
        var today: () -> String
        var isStop: (String) -> Bool
        /// A request begins, or is over.
        var working: (Bool) -> Void
        /// MiniMax can't be reached, or GPT-Live won't say its answers: Sol goes on, with the request that is open.
        var leave: (_ why: String, _ request: String?) -> Void
    }

    struct Timing {
        /// The user's words are complete after this long without one more, but never waited for longer than `most`.
        var quiet = 0.35, most = 1.5
        /// A delegation whose words don't come.
        var noWords = 4.0
        var phraseGap = 1.5
        /// "Stop" stops the task once nothing follows it for this long ("stop the music" doesn't).
        var stopSettles = 0.7
        /// GPT-Live says it is still working.
        var stillWorking = [10.0, 35.0, 75.0]
        /// A second delegation without new words, this soon after an answer, is about the same request.
        var repeats = 15.0
        /// The conversation goes on for requests this close together; after a longer pause it starts afresh.
        var goesOn = 600.0
        var request = 90.0
        var retry = 0.5
    }

    enum Outcome: Equatable {
        case answered(String)
        case stopped
        /// Told to the user, and the next request starts a new conversation.
        case failed(String)
        case left(String)
    }

    static let maxRounds = 24
    /// Past this many tokens a new conversation costs less than going on.
    static let maxInput = 40_000

    private struct Past { let said: String, outcome: String }
    private struct Told { let text: String, spoken: Bool, delegation: String? }

    private let system: String
    private let tools: [[String: Any]]
    private let names: Set<String>
    private let provider: [String: Any]
    private let session: String
    private let hooks: Hooks
    private let timing: Timing
    private let clock: () -> Double

    private var words = LiveSpokenWords()
    private var lastWord = -Double.infinity
    private var phrase = ""
    private var settling: Task<Void, Never>?

    private var work: Task<Void, Never>?
    private var asking: Task<LiveMiniWire.Reply, Error>?
    private var delegation: String?
    /// GPT-Live handed over something that MiniMax hasn't been told yet.
    private var more = false
    private var stopping = false
    private var ended = false

    private var messages: [[String: Any]] = []
    private var usable = false
    private var lastAsked = -Double.infinity
    private var lastInput = 0
    private var past: [Past] = []
    private var lastEnded = -Double.infinity
    private var takesPictures = true

    private var told: [String: Told] = [:]
    private var keepsDelegation = true

    // One request's numbers.
    private var rounds = 0
    private var did: [String] = []
    private var spent = 0.0

    init(system: String, tools: [[String: Any]], provider: [String: Any], session: String, hooks: Hooks,
         timing: Timing = Timing(), clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.system = system
        self.tools = tools
        names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        self.provider = provider
        self.session = session
        self.hooks = hooks
        self.timing = timing
        self.clock = clock
    }

    var isWorking: Bool { work != nil }

    // MARK: What GPT-Live hears, says and hands over

    func heard(_ text: String) {
        guard !ended else { return }
        let now = clock()
        if now - lastWord > timing.phraseGap { phrase = "" }
        lastWord = now
        phrase += text
        words.add(text, isUser: true)
        settling?.cancel()
        guard isWorking, hooks.isStop(phrase) else { return }
        settling = Task { [weak self, timing] in
            try? await Task.sleep(nanoseconds: UInt64(timing.stopSettles * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isWorking, self.hooks.isStop(self.phrase) else { return }
            self.stopTask()
        }
    }

    func said(_ text: String) { words.add(text, isUser: false) }

    /// Live woke up for these words: they come with the session's start, not as speech.
    func woke(with text: String) { words.add(text, isUser: true) }

    func delegated(_ id: String) {
        guard !ended else { return }
        delegation = id.isEmpty ? nil : id
        more = true
        guard work == nil else { return }
        hooks.working(true)
        work = Task { [weak self] in
            while let self, self.more, !self.ended { await self.request() }
            guard let self else { return }
            self.work = nil
            if !self.ended { self.hooks.working(false) }
        }
    }

    /// The request it is on, for Sol to do instead.
    private(set) var openRequest: String?

    /// GPT-Live's session ended (Live sleeps): what it was still to take, or had heard, went with it.
    func sessionEnded() {
        words = LiveSpokenWords()
        told = [:]
        delegation = nil
    }

    /// Live's session is over (it stops, or goes on with Sol): nothing more is asked, done or said.
    func end() {
        ended = true
        stopTask()
    }

    /// The user stopped the task.
    private func stopTask() {
        guard isWorking, !stopping else { return }
        stopping = true
        settling?.cancel()
        asking?.cancel()
        hooks.cancelStep()
    }

    // MARK: One request

    private func request() async {
        let began = clock()
        more = false
        stopping = false
        rounds = 0
        did = []
        spent = 0
        await wordsEnd(after: began)
        guard !ended else { return }
        guard let said = words.take() else { return noWords() }
        let waited = clock() - began
        guard !hooks.isStop(said) else {
            tell("It has stopped; nothing is running.", spoken: true)
            return
        }
        // "Stop" right after the request is a phrase of its own.
        phrase = ""
        openRequest = said
        defer { openRequest = nil }
        let fresh = !(usable && clock() - lastAsked < timing.goesOn && lastInput < Self.maxInput)
        if fresh { messages = [] }
        let watching = watch(since: began)
        await open(said, fresh: fresh)
        let outcome = await turns(said)
        watching.cancel()
        hooks.log(["mini": "request", "outcome": Self.name(outcome), "fresh": fresh, "rounds": rounds, "steps": did.count,
                   "waitMs": Int(waited * 1_000), "ms": Int((clock() - began) * 1_000), "cost": String(format: "%.5f", spent)])
        lastEnded = clock()
        guard !ended else { return }
        var report: String
        switch outcome {
        case .answered(let text):
            report = text
            usable = true
        case .stopped:
            report = "Stopped, as the user asked. " + doneSoFar
            usable = true
            // The word that stopped it isn't a request of its own.
            if let rest = words.take(), !hooks.isStop(rest) { words.add(rest, isUser: true) } else { more = false }
        case .failed(let text):
            report = text
            usable = false
        case .left(let why):
            usable = false
            let open = did.isEmpty ? said : said + " (Already done for it: " + did.suffix(8).joined(separator: "; ") + ")"
            hooks.leave(why, open)
            return
        }
        remember(said, report)
        tell(report, spoken: true)
    }

    private static func name(_ outcome: Outcome) -> String {
        switch outcome {
        case .answered: return "answered"
        case .stopped: return "stopped"
        case .failed: return "failed"
        case .left(let why): return "left " + why
        }
    }

    /// GPT-Live hands a request over as soon as it understands it; the words it heard may come a moment later.
    private func wordsEnd(after began: Double) async {
        while !ended, !stopping {
            let now = clock()
            if words.hasUser {
                if now - lastWord >= timing.quiet || now - began >= timing.most { return }
            } else if now - began >= timing.noWords { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    private func noWords() {
        if clock() - lastEnded < timing.repeats, let last = past.last {
            tell("Nothing new to do: that request is already finished. " + last.outcome, spoken: false)
        } else {
            tell("Bibbles couldn't make out what the user asked. Ask them to say it once more.", spoken: true)
        }
        hooks.log(["mini": "noWords"])
    }

    private func remember(_ said: String, _ outcome: String) {
        past.append(Past(said: LiveMiniWire.short(said, 300), outcome: LiveMiniWire.short(outcome, 300)))
        if past.count > 3 { past.removeFirst() }
    }

    private var doneSoFar: String {
        did.isEmpty ? "Nothing was done yet." : "Done before that: " + did.suffix(4).joined(separator: "; ") + "."
    }

    /// What MiniMax reads first: what was asked, and the controls in front (read on the Mac: free).
    private func open(_ said: String, fresh: Bool, already: Bool = false) async {
        var lines = [hooks.today()]
        if fresh, !past.isEmpty {
            lines.append("Before this, oldest first:")
            lines += past.map { "- They said: «\($0.said)». Outcome: \($0.outcome)" }
        }
        lines.append("The user now: «\(said)»")
        if already, !did.isEmpty { lines.append("Already done for this, never do it again: " + did.joined(separator: "; ")) }
        let screen = await hooks.act("get_screen", [:])
        guard !stopping else { messages.append(LiveMiniWire.user(lines.joined(separator: "\n"))); return }
        lines.append("In front now: " + String(LiveMiniWire.text(screen).prefix(LiveMiniWire.maxText)))
        // An app that names next to none of its controls (a canvas, a game, a video editor) is only seen in a picture.
        let controls = (screen["controls"] as? String)?.split(separator: "\n").count
        let jpeg = controls.map { $0 <= 5 } == true ? await picture() : nil
        messages.append(LiveMiniWire.user(lines.joined(separator: "\n"), picture: jpeg))
    }

    private func picture() async -> Data? { takesPictures ? await hooks.picture() : nil }

    private func turns(_ said: String) async -> Outcome {
        var nudged = false, restarted = false
        while true {
            if stopping { return .stopped }
            guard rounds < Self.maxRounds else { return .failed("It took too many steps and isn't finished. " + doneSoFar) }
            rounds += 1
            let started = clock()
            lastAsked = started
            let reply: LiveMiniWire.Reply
            do { reply = try await ask() } catch { return stopping ? .stopped : .left("noAnswer") }
            let object = (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any]
            if let usage = object?["usage"] as? [String: Any] { count(usage, seconds: clock() - started, object: object) }
            if stopping { return .stopped }
            let status = LiveMiniWire.status(reply.status, object)
            guard (200..<300).contains(status) else {
                hooks.log(["mini": "refused", "status": status])
                if [400, 404, 413, 415, 422].contains(status) {
                    if LiveMiniWire.hasPictures(messages) {
                        // This host takes no pictures: on with the controls alone.
                        takesPictures = false
                        messages = LiveMiniWire.withoutPictures(messages)
                        continue
                    }
                    if !restarted, messages.count > 1 {
                        // The conversation itself was refused: once more, from the start.
                        restarted = true
                        messages = []
                        await open(said, fresh: true, already: true)
                        continue
                    }
                }
                return .left("http\(status)")
            }
            guard let object, let answer = LiveMiniWire.answer(object) else { return .left("unreadable") }
            // A cut answer may hold half a call: none of it runs.
            if answer.finish == "length" { return .failed("That was too long to do in one go, so it isn't finished. " + doneSoFar) }
            if answer.finish == "content_filter" { return .failed("The request was declined. " + doneSoFar) }
            guard !answer.calls.isEmpty else {
                guard answer.text.isEmpty else {
                    messages.append(answer.message)
                    return .answered(answer.text)
                }
                // It only thought. Asked once more, it answers.
                if nudged { return .answered(did.isEmpty ? "It gave no answer. Ask the user to say it again." : doneSoFar) }
                nudged = true
                messages.append(LiveMiniWire.user("You sent nothing. Call the next tool, or tell the user in one sentence how it went."))
                continue
            }
            messages.append(answer.message)
            await run(answer.calls)
        }
    }

    /// The answer's calls, in order, up to the first that didn't work; every one gets a result.
    private func run(_ calls: [LiveMiniWire.Call]) async {
        var skip = more && words.hasUser ? "the user just said something new" : nil
        var jpeg: Data?
        for call in calls {
            if stopping { skip = "the user stopped it" }
            if let skip {
                messages.append(LiveMiniWire.result(call.id, ["error": "Not executed: \(skip)."]))
                continue
            }
            guard names.contains(call.name) else {
                messages.append(LiveMiniWire.result(call.id, ["error": "There is no tool of that name."]))
                continue
            }
            guard var input = call.input else {
                messages.append(LiveMiniWire.result(call.id, ["error": "The arguments weren't valid JSON. Nothing was done."]))
                continue
            }
            var wantsPicture = false
            if call.name == "get_screen", let asked = input.removeValue(forKey: "picture") {
                wantsPicture = !["no", "false", "", "0"].contains("\(asked)".lowercased())
            }
            var response = await hooks.act(call.name, input)
            if call.name != "get_screen", response["error"] == nil {
                did.append(LiveMiniWire.short(call.name + ": " + (response["ok"] as? String ?? "done"), 100))
            }
            var worked = true
            switch LiveStuck.sign(call.name, response) {
            case .quiet, .stuck:
                worked = false
                wantsPicture = true
            case .fixable, .usersOwn: worked = false
            case .moved, .read, .neutral: break
            }
            if wantsPicture, !stopping {
                jpeg = await picture()
                if jpeg == nil, call.name == "get_screen" { response["picture"] = "none: the user isn't sharing the screen, or it can't be shown" }
            }
            messages.append(LiveMiniWire.result(call.id, response))
            if !worked { skip = "the call before it needs a look first" }
        }
        // Results hold only text: the picture and the user's new words follow them.
        var after: [String] = []
        if jpeg != nil { after.append("The window now:") }
        if !stopping, words.hasUser {
            await wordsEnd(after: clock())
            if !stopping, let said = words.take() {
                more = false
                after.append("The user just said (it may change what they want): «\(said)»")
            }
        }
        if !after.isEmpty { messages.append(LiveMiniWire.user(after.joined(separator: "\n"), picture: jpeg)) }
    }

    private func count(_ usage: [String: Any], seconds: Double, object: [String: Any]?) {
        let usage = LiveMiniUsage(usage)
        lastInput = usage.tokens
        spent += usage.cost
        hooks.spent(usage)
        hooks.log(["mini": "call", "ms": Int(seconds * 1_000), "in": usage.tokens, "cached": usage.read, "out": usage.out,
                   "host": String((object?["provider"] as? String ?? "?").prefix(30)), "cost": String(format: "%.5f", usage.cost)])
    }

    /// One request; up to twice more when the host is busy for a moment or the connection dropped at once.
    private func ask() async throws -> LiveMiniWire.Reply {
        let data = try LiveMiniWire.data(LiveMiniWire.body(system: system, tools: tools, messages: messages, provider: provider, session: session))
        let begun = clock()
        let (send, clock, timing) = (hooks.send, clock, timing)
        let task = Task { () async throws -> LiveMiniWire.Reply in
            var wait = timing.retry
            for _ in 0..<2 {
                do {
                    let reply = try await send(data, timing.request)
                    let object = (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any]
                    let pause = max(wait, reply.retryAfter ?? 0)
                    guard LiveMiniWire.busy(LiveMiniWire.status(reply.status, object)), clock() - begun + pause < 10 else { return reply }
                    try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                } catch {
                    guard !Task.isCancelled, clock() - begun < 8 else { throw error }
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
                wait *= 2
            }
            return try await send(data, timing.request)
        }
        asking = task
        defer { asking = nil }
        return try await task.value
    }

    // MARK: What GPT-Live says

    private func watch(since began: Double) -> Task<Void, Never> {
        Task { [weak self, timing, clock] in
            for seconds in timing.stillWorking {
                try? await Task.sleep(nanoseconds: UInt64(max(0, began + seconds - clock()) * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isWorking, !self.stopping, !self.ended else { return }
                // Late: a question to the user (send? delete?) was open until now.
                guard clock() - began - seconds < 1 else { continue }
                self.tell("Still working on it. It isn't finished yet.", spoken: true)
            }
        }
    }

    /// GPT-Live takes 500 tokens at a time.
    static func parts(_ text: String, limit: Int = 400, most: Int = 4) -> [String] {
        var parts: [String] = [], part = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            let next = part.isEmpty ? String(word) : part + " " + word
            if LiveHistory.estimatedTokens(next) > limit, !part.isEmpty {
                parts.append(part)
                part = String(word)
            } else {
                part = next
            }
        }
        if !part.isEmpty { parts.append(part) }
        return parts.prefix(most).map { String($0.prefix(1_500)) }
    }

    private func tell(_ text: String, spoken: Bool) {
        for part in Self.parts(text) { send(Told(text: part, spoken: spoken, delegation: keepsDelegation ? delegation : nil)) }
    }

    private func send(_ words: Told) {
        let event = GPTLive.append(words.text, spoken: words.spoken, delegation: words.delegation)
        guard hooks.tell(event), let id = event["event_id"] as? String else {
            if words.spoken { hooks.onStep(words.text) }
            return
        }
        told[id] = words
    }

    /// Whether an event is only about words Bibbles gave GPT-Live: taken, or refused. Refused with the delegation's
    /// name, they go once more without it; refused again, the notch shows them and Sol does the next request.
    func isAboutWords(_ event: [String: Any]) -> Bool {
        let kind = event["type"] as? String ?? ""
        if kind == "session.commentary.appended" || kind == "session.thinking.appended" {
            if let id = GPTLive.about(event) { told[id] = nil } else { told = [:] }
            return true
        }
        guard kind == "error", let id = GPTLive.refusedWords(event, waiting: Array(told.keys)), let words = told.removeValue(forKey: id) else {
            return false
        }
        hooks.log(["mini": "wordsRefused", "named": words.delegation != nil])
        guard words.spoken else { return true }
        if words.delegation != nil {
            keepsDelegation = false
            send(Told(text: words.text, spoken: true, delegation: nil))
        } else {
            hooks.onStep(words.text)
            hooks.leave("words", nil)
        }
        return true
    }
}
#endif

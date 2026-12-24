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
    /// The request that only gets the host ready.
    static let warmTokens = 16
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
        - Keyboard first: when keys do it, use press_keys, not a click; it is quicker and can't miss. "shortcuts" are the front \
        app's own menu commands with their keys: use those exactly; the usual ones (cmd+c, cmd+v, cmd+a, cmd+z, return, \
        escape, tab, arrows) work too. Put a known sequence in one act: press_keys cmd+f, type_text, press_keys return. A \
        command without keys is the menu step of do_steps. Click by id when neither does it.
        - A spot click in do_steps is the last way: give its label exactly as it is written there, and Bibbles finds the control \
        of that name near the spot.
        - Open a website, also in a new tab, with open_website: it comes up in front. Never type its address in the browser.
        - When your calls finish everything that was asked and you need nothing from their results, add the final sentence to \
        the same answer, starting with DONE: ("DONE: The new tab is open."). It is told only if every call worked; if not, \
        you get the results as always.
        - You see the window only in a picture: ask with get_screen picture "yes" when the controls don't tell enough \
        (a video, a canvas, a photo, a design app). "The window picture" in a tool's text is the last one you got; x and y \
        run from 0 to 1000 on it. A step that failed or changed nothing may come with one.
        - Several calls in one answer run in order and stop at the first that doesn't work: put steps together when you \
        already know each of them.
        - When a result has "stop", call no more tools: tell the user what was done and what wasn't.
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
    /// `turn`: the host asked first, by its place in the list.
    static func body(system: String, tools: [[String: Any]], messages: [[String: Any]], provider: [String: Any],
                     session: String, turn: Int = 0) -> [String: Any] {
        let first: [String: Any] = ["role": "system", "content": system]
        let at = turn % hosts.count
        let hosting = provider.merging(["order": Array(hosts[at...] + hosts[..<at])]) { $1 }
        // OpenRouter keeps a session on the host it began on.
        let session = at == 0 ? session : session + "-\(at)"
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

    static func isGood(_ reply: Reply) -> Bool {
        (200..<300).contains(status(reply.status, (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any]))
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
        /// The final words sent along with the last calls, for when every one of them works.
        var final: String? {
            guard let mark = text.range(of: "DONE:", options: .backwards) else { return nil }
            let words = text[mark.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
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
    private(set) var cost: Double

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

    /// The same request went to more hosts: they may charge for it too, at the full price at most.
    mutating func add(hosts: Int) { cost += Double(hosts * tokens) * Self.input / 1_000_000 }

    /// As `GPTLiveBill` counts a backend's answer.
    var response: [String: Any] {
        let details = ["cached_tokens": read, "cache_write_tokens": written]
        let usage: [String: Any] = ["input_tokens": tokens, "input_tokens_details": details, "output_tokens": out]
        return ["usage": usage]
    }
}

// MARK: Opening something plainly named

/// "Safari kholo", "open Notes and write…", "YouTube kholo": Bibbles opens it itself, at once, instead of asking MiniMax
/// first (24 Dec: 2-3 s of every such request). Only when the words say nothing else about it; anything unsure is MiniMax's.
struct LiveOpenRequest: Equatable {
    let tool: String
    let input: [String: String]
    let name: String
    /// Nothing else was asked.
    let isAll: Bool

    /// Websites people name like apps, when no app of that name is on the Mac.
    static let sites: [String: (name: String, url: String)] = [
        "youtube": ("YouTube", "https://www.youtube.com"), "gmail": ("Gmail", "https://mail.google.com"),
        "google": ("Google", "https://www.google.com"), "google maps": ("Google Maps", "https://www.google.com/maps"),
        "google drive": ("Google Drive", "https://drive.google.com"), "google docs": ("Google Docs", "https://docs.google.com"),
        "instagram": ("Instagram", "https://www.instagram.com"), "insta": ("Instagram", "https://www.instagram.com"),
        "facebook": ("Facebook", "https://www.facebook.com"), "whatsapp": ("WhatsApp", "https://web.whatsapp.com"),
        "linkedin": ("LinkedIn", "https://www.linkedin.com"), "reddit": ("Reddit", "https://www.reddit.com"),
        "netflix": ("Netflix", "https://www.netflix.com"), "github": ("GitHub", "https://github.com"),
        "chatgpt": ("ChatGPT", "https://chatgpt.com"), "spotify": ("Spotify", "https://open.spotify.com")
    ]

    private static let opens: Set<String> = ["open", "launch"]
    private static let opensAfter: Set<String> = ["open", "launch", "kholo", "khol", "kholna", "kholdo", "kholiye", "kholiyega", "khole",
                                                  "खोलो", "खोल", "खोलना", "खोलिए", "खोलिये", "खोलें", "ओपन"]
    /// After such a word: "open karo", "khol do".
    private static let helpers: Set<String> = ["karo", "kar", "kr", "kro", "krr", "karna", "krna", "kardo", "krdo", "karde", "krde", "do", "de",
                                               "dena", "dijiye", "karein", "kare", "करो", "कर", "करना", "दो", "दे", "देना", "दीजिए", "करें"]
    private static let small: Set<String> = ["the", "my", "up", "app", "ko", "को", "मेरा", "mera", "meri"]
    private static let filler: Set<String> = ["please", "plz", "hey", "hi", "hello", "ok", "okay", "bibbles", "can", "could", "you", "for", "me", "now",
                                              "zara", "jara", "bhai", "yaar", "yrr", "na", "ji", "jaldi", "se", "abhi", "just", "so", "mere", "liye",
                                              "accha", "acha", "haan", "ha", "suno", "ab", "quickly", "ज़रा", "जरा", "प्लीज", "भाई", "अब", "अभी", "हाँ", "ना"]
    private static let andThen: Set<String> = ["and", "aur", "orr", "then", "phir", "fir", "और", "फिर"]
    /// A word of these anywhere: MiniMax reads it.
    private static let refusing: Set<String> = ["don't", "dont", "not", "never", "without", "instead", "stop", "mat", "mtt", "nahi", "nhi", "nahin",
                                                "close", "quit", "band", "मत", "नहीं", "बंद"]

    init?(_ request: String, apps: [String]) {
        // The voice and the user may have talked before it: the user's last words ask.
        let lines = request.split(separator: "\n").map(String.init)
        let users = lines.count > 1 ? lines.filter { $0.hasPrefix("User: ") }.map { String($0.dropFirst(6)) } : lines
        guard let line = users.last else { return nil }
        let words = Self.words(line)
        guard (2...40).contains(words.count), !words.contains(where: Self.refusing.contains) else { return nil }
        var found: (name: String, spoken: [String], left: ArraySlice<String>)?
        for app in apps.sorted(by: { ($0.count, $0) < ($1.count, $1) }) {
            for spoken in Self.names(of: app) where spoken.count > (found?.spoken.count ?? 0) {
                if let left = Self.rest(of: words, naming: spoken) { found = (app, spoken, left) }
            }
        }
        var site: String?
        for (spoken, place) in Self.sites {
            let spoken = Self.words(spoken)
            guard spoken.count > (found?.spoken.count ?? 0), let left = Self.rest(of: words, naming: spoken) else { continue }
            found = (place.name, spoken, left)
            site = place.url
        }
        guard let found else { return nil }
        let alone = found.left.allSatisfy(Self.filler.contains)
        guard alone || found.left.first.map(Self.andThen.contains) == true else { return nil }
        // A website opened with more to do on it: MiniMax opens the right page of it at once.
        guard site == nil || (alone && users.count == 1) else { return nil }
        name = found.name
        isAll = alone && users.count == 1
        tool = site == nil ? "open_app" : "open_website"
        input = site.map { ["url": $0] } ?? ["name": found.name]
    }

    /// What follows the words that ask to open `name`; nil: they don't ask that, or something is said before them.
    private static func rest(of words: [String], naming name: [String]) -> ArraySlice<String>? {
        guard name.count < words.count else { return nil }
        for start in 0...(words.count - name.count) where Array(words[start..<start + name.count]) == name {
            var before = words[..<start]
            while let last = before.last, small.contains(last) { before.removeLast() }
            var after = words[(start + name.count)...]
            while let first = after.first, small.contains(first) { after.removeFirst() }
            if let verb = before.last, opens.contains(verb) || (verb == "to" && before.dropLast().last == "switch") {
                before.removeLast(verb == "to" ? 2 : 1)
                return before.allSatisfy(filler.contains) ? after : nil
            }
            if let verb = after.first, opensAfter.contains(verb) {
                after.removeFirst()
                while let first = after.first, helpers.contains(first) { after.removeFirst() }
                return before.allSatisfy(filler.contains) ? after : nil
            }
        }
        return nil
    }

    /// How people say an app's name: in full, or without its maker ("Google Chrome", "Microsoft Excel", "Brave Browser").
    private static func names(of app: String) -> [[String]] {
        let full = words(app)
        guard full.joined().count >= 3 else { return [] }
        var names = [full]
        if full.count > 1, let maker = full.first, ["google", "microsoft", "adobe", "apple"].contains(maker) { names.append(Array(full.dropFirst())) }
        if full.count > 1, full.last == "browser" { names.append(Array(full.dropLast())) }
        if full == ["visual", "studio", "code"] { names += [["vs", "code"], ["vscode"], ["vs"]] }
        return names.filter { $0.joined().count >= 3 || $0 == ["vs"] }
    }

    private static func words(_ text: String) -> [String] {
        let marks = CharacterSet.nonBaseCharacters
        return String(text.lowercased().replacingOccurrences(of: "’", with: "'").unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || marks.contains(scalar) || scalar == "'" ? Character(scalar) : " "
        }).split(separator: " ").map(String.init)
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
        /// One request to OpenRouter: its body, how long it may take, and whether it goes over a new connection.
        var send: (Data, Double, Bool) async throws -> LiveMiniWire.Reply
        /// Sends an event to GPT-Live; false if it couldn't be sent.
        var tell: ([String: Any]) -> Bool
        /// The notch.
        var onStep: (String) -> Void
        /// Each answer's tokens and the seconds it took, as it comes: a stop never loses what was already paid.
        var spent: (LiveMiniUsage, Double) -> Void
        /// The app in front and its menu shortcuts.
        var shortcuts: () -> (app: String, list: String)?
        /// What a request plainly asks to open.
        var opens: (String) -> LiveOpenRequest?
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
        /// An answer takes 1-3 s. One that still isn't there after this long is also asked of the next host, and the first
        /// good answer counts (24 Dec: a host said nothing for 16 s, until the user gave up).
        var nextHost = [5.0, 15.0]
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
    private var warming: Task<Void, Never>?
    /// The host asked first, and how many more were asked for the last answer.
    private var turn = 0, extra = 0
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
    /// Apps whose shortcuts are in the conversation.
    private var knows: Set<String> = []
    /// What Bibbles opened itself since MiniMax was last told.
    private var untold: [Past] = []
    /// Bibbles ended the steps for this request.
    private var isOver = false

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

    /// As Live starts, one tiny request: the connection is open, and the host has the instructions and tools in its cache,
    /// before the first task needs them (its first answer took 2.5 s, the next ones 1-2 s). They would be paid once anyway.
    func warmUp() {
        guard !ended, warming == nil, messages.isEmpty else { return }
        var body = LiveMiniWire.body(system: system, tools: tools, messages: [LiveMiniWire.user("Live starts now. Say ok.")],
                                     provider: provider, session: session)
        body["max_tokens"] = LiveMiniWire.warmTokens
        guard let data = try? LiveMiniWire.data(body) else { return }
        warming = Task { [weak self, hooks, clock] in
            let started = clock()
            guard let reply = try? await hooks.send(data, 20, false), !Task.isCancelled,
                  let object = (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any],
                  let usage = (object["usage"] as? [String: Any]).map(LiveMiniUsage.init), self?.ended == false else { return }
            hooks.spent(usage, clock() - started)
            hooks.log(["mini": "warm", "ms": Int((clock() - started) * 1_000), "in": usage.tokens, "cached": usage.read,
                       "cost": String(format: "%.5f", usage.cost)])
        }
    }

    /// GPT-Live's session ended (Live sleeps): what it was still to take, or had heard, went with it.
    func sessionEnded() {
        words = LiveSpokenWords()
        told = [:]
        delegation = nil
    }

    /// Live's session is over (it stops, or goes on with Sol): nothing more is asked, done or said.
    func end() {
        ended = true
        warming?.cancel()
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
        isOver = false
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
        if fresh { forget() }
        let watching = watch(since: began)
        let quick = await openNamed(said)
        let outcome: Outcome
        if let quick {
            outcome = quick
        } else {
            await open(said, fresh: fresh, already: !did.isEmpty)
            outcome = await turns(said)
        }
        watching.cancel()
        hooks.log(["mini": "request", "outcome": Self.name(outcome), "fresh": fresh, "quick": quick != nil, "rounds": rounds, "steps": did.count,
                   "waitMs": Int(waited * 1_000), "ms": Int((clock() - began) * 1_000), "cost": String(format: "%.5f", spent)])
        lastEnded = clock()
        guard !ended else { return }
        var report: String
        switch outcome {
        case .answered(let text):
            report = text
            if quick == nil { usable = true }
        case .stopped:
            report = "Stopped, as the user asked. " + doneSoFar
            if quick == nil { usable = true }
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
        if quick != nil, let last = past.last { untold.append(last) }
        tell(report, spoken: true)
    }

    /// A new conversation.
    private func forget() {
        messages = []
        knows = []
    }

    /// An app or website the request plainly names is opened at once. The whole request: it is done without asking
    /// MiniMax. Otherwise (or when it didn't open) nil: MiniMax goes on from there.
    private func openNamed(_ said: String) async -> Outcome? {
        guard let what = hooks.opens(said) else { return nil }
        let started = clock()
        let response = await hooks.act(what.tool, what.input)
        note(what.tool, response, since: started)
        guard !stopping else { return .stopped }
        guard response["error"] == nil, !LiveStuck.isOver(response) else { return nil }
        done(what.tool, response)
        // A window that asks something, or new words from the user: MiniMax looks at them.
        guard what.isAll, response["new_popups"] == nil, response["popups"] == nil else { return nil }
        return .answered("\(what.name) is open and in front.")
    }

    private func done(_ tool: String, _ response: [String: Any]) {
        did.append(LiveMiniWire.short(tool + ": " + (response["ok"] as? String ?? "done"), 100))
    }

    /// A step's time, and which kind of trouble it had, for the developer log: never what is on the screen.
    private func note(_ tool: String, _ response: [String: Any], since started: Double) {
        var line: [String: Any] = ["mini": "step", "tool": tool, "sign": "\(LiveStuck.sign(tool, response))", "ms": Int((clock() - started) * 1_000)]
        if let why = LiveStuck.why(response) { line["why"] = why }
        hooks.log(line)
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
        } else if !untold.isEmpty {
            lines.append("Since then Bibbles did this itself:")
            lines += untold.map { "- They said: «\($0.said)». Outcome: \($0.outcome)" }
        }
        untold = []
        lines.append("The user now: «\(said)»")
        if already, !did.isEmpty { lines.append("Already done for this, never do it again: " + did.joined(separator: "; ")) }
        var screen = await hooks.act("get_screen", [:])
        guard !stopping else { messages.append(LiveMiniWire.user(lines.joined(separator: "\n"))); return }
        addShortcuts(to: &screen)
        lines.append("In front now: " + String(LiveMiniWire.text(screen).prefix(LiveMiniWire.maxText)))
        // An app that names next to none of its controls (a canvas, a game, a video editor) is only seen in a picture.
        let controls = (screen["controls"] as? String)?.split(separator: "\n").count
        let jpeg = controls.map { $0 <= 5 } == true ? await picture() : nil
        messages.append(LiveMiniWire.user(lines.joined(separator: "\n"), picture: jpeg))
    }

    /// An app that comes to the front brings its menu shortcuts, once in a conversation.
    private func addShortcuts(to response: inout [String: Any]) {
        guard let app = response["app"] as? String, !knows.contains(app), let known = hooks.shortcuts(), known.app == app else { return }
        knows.insert(app)
        response["shortcuts"] = known.list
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
                        forget()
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
                let words = answer.final ?? answer.text.replacingOccurrences(of: "DONE:", with: "")
                guard words.isEmpty else {
                    messages.append(answer.message)
                    return .answered(words)
                }
                // It only thought. Asked once more, it answers.
                if nudged { return .answered(did.isEmpty ? "It gave no answer. Ask the user to say it again." : doneSoFar) }
                nudged = true
                messages.append(LiveMiniWire.user("You sent nothing. Call the next tool, or tell the user in one sentence how it went."))
                continue
            }
            messages.append(answer.message)
            if isOver {
                // Told that the steps are over, it still tries: the user hears where it stands.
                for call in answer.calls { messages.append(LiveMiniWire.result(call.id, ["error": "Not executed: the steps for this request are over."])) }
                return .answered("It couldn't be finished: the last steps changed nothing. " + doneSoFar)
            }
            let worked = await run(answer.calls)
            // The last steps came with the final words, and each did what it should: no need to ask again.
            if worked, !stopping, !more, let words = answer.final { return .answered(words) }
        }
    }

    /// Whether a result leaves nothing to look at: it worked, and nothing came with it that must be read.
    private static func isPlain(_ tool: String, _ response: [String: Any]) -> Bool {
        LiveStuck.sign(tool, response) == .moved
            && !["found", "problems", "skipped", "continuation_required", "stopped_at", "new_popups", "stop"].contains { response[$0] != nil }
    }

    /// The answer's calls, in order, up to the first that didn't work; every one gets a result. Whether all of them
    /// worked, with nothing in their results or from the user that needs an answer.
    private func run(_ calls: [LiveMiniWire.Call]) async -> Bool {
        var skip = more && words.hasUser ? "the user just said something new" : nil
        var jpeg: Data?
        var plain = 0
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
            let started = clock()
            var response = await hooks.act(call.name, input)
            note(call.name, response, since: started)
            if call.name != "get_screen", response["error"] == nil { done(call.name, response) }
            if Self.isPlain(call.name, response) { plain += 1 }
            addShortcuts(to: &response)
            if LiveStuck.isOver(response) {
                // No picture and no more steps: only what to tell the user is left.
                isOver = true
                messages.append(LiveMiniWire.result(call.id, response))
                skip = "the steps for this request are over; tell the user"
                continue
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
        return plain == calls.count && after.isEmpty
    }

    private func count(_ usage: [String: Any], seconds: Double, object: [String: Any]?) {
        var usage = LiveMiniUsage(usage)
        usage.add(hosts: extra)
        lastInput = usage.tokens
        spent += usage.cost
        hooks.spent(usage, seconds)
        hooks.log(["mini": "call", "ms": Int(seconds * 1_000), "in": usage.tokens, "cached": usage.read, "out": usage.out, "more": extra,
                   "host": String((object?["provider"] as? String ?? "?").prefix(30)), "cost": String(format: "%.5f", usage.cost)])
    }

    /// One request. No answer for a while: the next host is asked too, over a new connection, and the first good answer
    /// counts; later requests go to the host that gave it.
    private func ask() async throws -> LiveMiniWire.Reply {
        extra = 0
        let first = turn, began = clock()
        // Built when it is needed: the conversation doesn't change while it waits.
        let body = { [system, tools, messages, provider, session] turn in
            try LiveMiniWire.data(LiveMiniWire.body(system: system, tools: tools, messages: messages, provider: provider, session: session, turn: turn))
        }
        let data = try body(first)
        let task = Task { [weak self, timing] () async throws -> LiveMiniWire.Reply in
            enum Event { case answer(Int, Result<LiveMiniWire.Reply, Error>), late(Int) }
            let (events, feed) = AsyncStream<Event>.makeStream()
            var tasks: [Task<Void, Never>] = []
            defer { tasks.forEach { $0.cancel() } }
            func send(_ data: Data, asked: Int) {
                tasks.append(Task { [weak self] in
                    do {
                        guard let self else { throw CancellationError() }
                        feed.yield(.answer(asked, .success(try await self.attempt(data, isNew: asked > 0))))
                    } catch { feed.yield(.answer(asked, .failure(error))) }
                })
            }
            send(data, asked: 0)
            for (place, seconds) in timing.nextHost.enumerated() {
                tasks.append(Task {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if !Task.isCancelled { feed.yield(.late(place + 1)) }
                })
            }
            var waiting = 1
            for await event in events {
                switch event {
                case .late(let place):
                    guard let self, let next = try? body(first + place) else { continue }
                    waiting += 1
                    self.extra += 1
                    self.hooks.log(["mini": "slow", "asked": place + 1])
                    send(next, asked: place)
                case .answer(let place, let result):
                    waiting -= 1
                    if let reply = try? result.get(), LiveMiniWire.isGood(reply) {
                        self?.turn = first + place
                        return reply
                    }
                    // Another host may still answer.
                    if waiting == 0 { return try result.get() }
                }
            }
            throw CancellationError()
        }
        asking = task
        defer { asking = nil }
        do { return try await task.value } catch {
            hooks.log(["mini": "call", "answer": "none", "ms": Int((clock() - began) * 1_000), "more": extra])
            throw error
        }
    }

    /// The request to one host; up to twice more when it is busy for a moment or the connection dropped at once.
    private func attempt(_ data: Data, isNew: Bool) async throws -> LiveMiniWire.Reply {
        let begun = clock()
        var wait = timing.retry
        for _ in 0..<2 {
            do {
                let reply = try await hooks.send(data, timing.request, isNew)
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
        return try await hooks.send(data, timing.request, isNew)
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

#if BIBBLES_DEVELOPER
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Live's deep sleep, kept free of AppKit, CoreML and WebRTC so it can be tested on its own.
// After a quiet spell GPT-Live's session is closed (nothing is billed or sent) and Silero VAD
// listens on the Mac. When the user speaks, Bibbles records what they say, has it written out
// (any language) and starts a new session that answers it, with the conversation so far.

/// Settings → Developer → Live.
enum LiveSleepSettings {
    static let enabledKey = "bibbles.dev.liveSleep"
    static let afterKey = "bibbles.dev.liveSleepAfter"
    /// Seconds of quiet before an awake session closes. Awake costs about 7 cents a minute with the screen shared
    /// (asleep costs nothing), and waking again only takes a moment, so the default is the shortest choice.
    static let choices = [20, 30, 45, 60, 120]
    static let defaultAfter = 20

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static var after: TimeInterval {
        let saved = UserDefaults.standard.integer(forKey: afterKey)
        return TimeInterval(choices.contains(saved) ? saved : defaultAfter)
    }
}

// MARK: Silero's input

/// Silero VAD v6 at 16 kHz takes 512 new samples (32 ms) after the last 64 samples of the chunk
/// before: 576 floats from -1 to 1. Bibbles' microphone gives 20 ms frames of 16-bit PCM.
struct SileroFramer {
    static let sampleRate = 16_000
    static let chunk = 512
    static let context = 64
    static let inputCount = chunk + context
    static let chunkMilliseconds = chunk * 1_000 / sampleRate

    private var pending: [Float] = []
    private var previous = [Float](repeating: 0, count: SileroFramer.context)

    /// Every complete model input in this audio (16-bit little-endian mono PCM).
    mutating func append(pcm16 data: Data) -> [[Float]] {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            while index + 1 < bytes.count {
                let bits = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                pending.append(Float(Int16(bitPattern: bits)) / 32_768)
                index += 2
            }
        }
        var inputs: [[Float]] = []
        while pending.count >= Self.chunk {
            inputs.append(previous + pending[0..<Self.chunk])
            previous = Array(pending[(Self.chunk - Self.context)..<Self.chunk])
            pending.removeFirst(Self.chunk)
        }
        return inputs
    }

    mutating func reset() {
        pending.removeAll()
        previous = [Float](repeating: 0, count: Self.context)
    }
}

// MARK: When speech starts and ends

/// Speech start and end from Silero's speech probability, one 32 ms chunk at a time: a cough, a
/// clap or a door doesn't wake Live; a pause in the middle of a sentence doesn't end it.
struct LiveWakeGate: Equatable {
    struct Rules: Equatable {
        /// A chunk at least this sure is speech.
        var start: Float = 0.5
        /// Below this the speech has stopped (Silero's own end threshold: start - 0.15).
        var keep: Float = 0.35
        /// This much speech before it counts.
        var minSpeechMs = 250
        /// This much silence ends what the user is saying.
        var endSilenceMs = 800
        /// Never longer than this.
        var maxMs = 15_000
    }

    enum Event: Equatable {
        case none
        /// The user started speaking (`leadMs`: how long ago it began).
        case began(leadMs: Int)
        /// They stopped: `speechMs` of speech in `totalMs`.
        case ended(speechMs: Int, totalMs: Int)
    }

    private enum State: Equatable {
        case quiet
        case maybe(speechMs: Int, lowMs: Int, totalMs: Int)
        case speaking(speechMs: Int, silenceMs: Int, totalMs: Int)
    }

    var rules = Rules()
    private var state = State.quiet

    var isSpeaking: Bool { if case .speaking = state { return true } else { return false } }

    mutating func feed(_ probability: Float, chunkMs: Int = SileroFramer.chunkMilliseconds) -> Event {
        switch state {
        case .quiet:
            guard probability >= rules.start else { return .none }
            state = .maybe(speechMs: chunkMs, lowMs: 0, totalMs: chunkMs)
            return promoteIfLongEnough()
        case .maybe(var speech, var low, var total):
            total += chunkMs
            if probability >= rules.keep {
                if probability >= rules.start { speech += chunkMs }
                low = 0
            } else {
                low += chunkMs
            }
            // A blip, not speech.
            if low > 160 { state = .quiet; return .none }
            state = .maybe(speechMs: speech, lowMs: low, totalMs: total)
            return promoteIfLongEnough()
        case .speaking(var speech, var silence, var total):
            total += chunkMs
            if probability >= rules.keep { speech += chunkMs; silence = 0 } else { silence += chunkMs }
            if silence >= rules.endSilenceMs || total >= rules.maxMs {
                state = .quiet
                return .ended(speechMs: speech, totalMs: total)
            }
            state = .speaking(speechMs: speech, silenceMs: silence, totalMs: total)
            return .none
        }
    }

    private mutating func promoteIfLongEnough() -> Event {
        guard case .maybe(let speech, _, let total) = state, speech >= rules.minSpeechMs else { return .none }
        state = .speaking(speechMs: speech, silenceMs: 0, totalMs: total)
        return .began(leadMs: total)
    }

    mutating func reset() { state = .quiet }
}

/// Wakes that came to nothing (no reply, no task) and sound already playing on the Mac make the
/// next wake need clearer, longer speech, for ten minutes. A real request puts it back.
struct LiveWakeStrictness: Equatable {
    static let window: TimeInterval = 10 * 60
    private(set) var emptyWakes: [Date] = []

    mutating func cameToNothing(at now: Date) {
        emptyWakes = emptyWakes.filter { now.timeIntervalSince($0) < Self.window } + [now]
    }

    mutating func realRequest() { emptyWakes.removeAll() }

    func level(now: Date, otherAudioPlaying: Bool) -> Int {
        let recent = emptyWakes.filter { now.timeIntervalSince($0) < Self.window }.count
        return min(2, (recent >= 2 ? 2 : recent) + (otherAudioPlaying ? 1 : 0))
    }

    func rules(now: Date, otherAudioPlaying: Bool) -> LiveWakeGate.Rules {
        var rules = LiveWakeGate.Rules()
        switch level(now: now, otherAudioPlaying: otherAudioPlaying) {
        case 1: rules.start = 0.6; rules.minSpeechMs = 400
        case 2: rules.start = 0.75; rules.minSpeechMs = 700
        default: break
        }
        return rules
    }
}

// MARK: When to sleep

/// An awake session may close after `limit` seconds in which nobody spoke, nothing was said and
/// no task worked. A task that works keeps it awake however long it takes.
struct LiveIdleClock: Equatable {
    var limit: TimeInterval
    private(set) var lastActivity: Date

    init(limit: TimeInterval, now: Date = Date()) {
        self.limit = limit
        lastActivity = now
    }

    mutating func touch(at now: Date = Date()) {
        if now > lastActivity { lastActivity = now }
    }

    func mayClose(now: Date, working: Bool) -> Bool {
        !working && now.timeIntervalSince(lastActivity) >= limit
    }
}

// MARK: The conversation, across sleeps

/// What the user and Bibbles said in this Live run, so a session started after a sleep knows the
/// conversation. Kept in memory only; never logged or saved.
struct LiveHistory: Equatable {
    enum Role: String, Equatable { case user, assistant }

    struct Message: Equatable {
        let role: Role
        var text: String
    }

    static let maxMessages = 40
    static let maxMessageCharacters = 2_000
    /// session.input takes up to 128 messages and 8,192 tokens: well inside that.
    static let inputBudget = 3_000

    private(set) var messages: [Message] = []

    /// GPT-Live's transcript deltas, appended exactly as they come; a new speaker starts a message.
    mutating func heard(_ delta: String) { append(.user, delta) }
    mutating func said(_ delta: String) { append(.assistant, delta) }

    /// A whole message (the request that woke Live).
    mutating func add(_ role: Role, _ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        messages.append(Message(role: role, text: String(clean.prefix(Self.maxMessageCharacters))))
        trim()
    }

    /// The user's last few things said, oldest first: the request a task's checks read (names, folders, values
    /// must be the user's own words), with what they added after it ("and post it on Insta", "yes").
    func recentUserText(messages count: Int = 3, limit: Int = 1_500) -> String {
        let said = messages.filter { $0.role == .user }.suffix(count)
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return String(said.joined(separator: " ").suffix(limit))
    }

    private mutating func append(_ role: Role, _ delta: String) {
        guard !delta.isEmpty else { return }
        if let last = messages.last, last.role == role {
            guard last.text.count < Self.maxMessageCharacters else { return }
            messages[messages.count - 1].text += delta
        } else {
            messages.append(Message(role: role, text: delta))
        }
        trim()
    }

    private mutating func trim() {
        if messages.count > Self.maxMessages { messages.removeFirst(messages.count - Self.maxMessages) }
    }

    /// Tokens, roughly and on the safe side: about four Latin characters a token, and a token for
    /// every other character (Devanagari, CJK, emoji).
    static func estimatedTokens(_ text: String) -> Int {
        var ascii = 0, other = 0
        for scalar in text.unicodeScalars { if scalar.isASCII { ascii += 1 } else { other += 1 } }
        return ascii / 4 + other + 8
    }

    /// session.input for a new session: the newest messages that fit `budget`, oldest first, then
    /// the developer message last.
    func sessionInput(budget: Int = LiveHistory.inputBudget, developer: String? = nil) -> [[String: Any]] {
        var kept: [Message] = []
        var used = developer.map(Self.estimatedTokens) ?? 0
        for message in messages.reversed() {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let cost = Self.estimatedTokens(text)
            guard used + cost <= budget, kept.count < 100 else { break }
            used += cost
            kept.insert(Message(role: message.role, text: text), at: 0)
        }
        var items = kept.map { message -> [String: Any] in
            ["type": "message", "role": message.role.rawValue,
             "content": [["type": message.role == .user ? "input_text" : "output_text", "text": message.text]]]
        }
        if let developer, !developer.isEmpty {
            items.append(["type": "message", "role": "developer", "content": [["type": "input_text", "text": developer]]])
        }
        return items
    }
}

// MARK: What woke Live, written out

/// The words that woke Live, written out by OpenAI's gpt-transcribe (any language, detected by
/// itself), so the new session can answer them: none of them is lost while it connects.
enum LiveWakeAudio {
    static let transcriptionURL = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    static let model = "gpt-transcribe"
    /// $0.0045 a minute of audio.
    static let pricePerMinute = 0.0045

    /// A WAV file around 16-bit mono PCM.
    static func wav(pcm16: Data, sampleRate: Int = SileroFramer.sampleRate) -> Data {
        func le32(_ value: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(value).littleEndian, Array.init) }
        func le16(_ value: Int) -> [UInt8] { withUnsafeBytes(of: UInt16(value).littleEndian, Array.init) }
        var header: [UInt8] = Array("RIFF".utf8) + le32(36 + pcm16.count) + Array("WAVE".utf8)
        header += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(sampleRate) + le32(sampleRate * 2) + le16(2) + le16(16)
        header += Array("data".utf8) + le32(pcm16.count)
        return Data(header) + pcm16
    }

    /// The multipart body: the model, JSON back, and the clip. No language is given, so it is detected.
    static func body(wav: Data, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"wake.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// The key goes in the Authorization header only, to api.openai.com.
    static func request(wav: Data, key: String, boundary: String = "bibbles-" + UUID().uuidString) -> URLRequest {
        var request = URLRequest(url: transcriptionURL, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body(wav: wav, boundary: boundary)
        return request
    }

    static func transcript(_ data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = object["text"] as? String else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let fillers: Set<String> = ["uh", "um", "umm", "hmm", "hm", "mm", "mmm", "ah", "oh", "eh", "er", "huh"]

    /// "Bibbles" as transcribers write it, in Latin letters and in other scripts.
    static let names = ["bibbles", "bibble", "bibbel", "bibles", "bibels", "bibbls", "bubbles", "nibbles", "kibbles",
                        "बिबल", "बिबेल", "बिब्बल", "बबल्स", "ਬਿਬਲ", "বিবল", "బిబుల్", "பிபிள்", "ビブルス", "비블스", "比布尔斯"]

    /// The user said Bibbles' name (needed to wake while other sound plays on the Mac: a video's or a song's
    /// voices don't wake Live).
    static func namesBibbles(_ text: String) -> Bool {
        // Accents are folded ("Bíbbles"); the match is on Unicode scalars, as a String's own search keeps whole
        // characters and an Indic conjunct ("ल्स" in "बिबल्स") is one character.
        func scalars(_ value: String) -> [Unicode.Scalar] {
            Array(value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars)
        }
        let said = scalars(text)
        return names.contains { name in
            let wanted = scalars(name)
            guard !wanted.isEmpty, said.count >= wanted.count else { return false }
            return (0...(said.count - wanted.count)).contains { said[$0..<($0 + wanted.count)].elementsEqual(wanted) }
        }
    }

    /// The developer message a woken session starts with: GPT-Live answers it at once.
    static func wakeMessage(_ said: String) -> String {
        "While you were resting, the user said (from their voice, any language): «\(said)». If it is a request or a "
            + "question for you, act on it now exactly as you always do: delegate Mac tasks to your backend with their "
            + "exact words, and reply in their language. If it isn't meant for you (background speech, someone else "
            + "talking, a video), say nothing at all."
    }

    /// Words worth waking for: not empty, not only sounds the transcriber marks ([music], (silence), ♪),
    /// not only "um" or "hmm".
    static func meaningful(_ text: String) -> Bool {
        var cleaned = text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)|\*[^*]*\*"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "♪", with: " ")
        let words = cleaned.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let letters = words.joined().count
        guard letters >= 2 else { return false }
        return !words.allSatisfy { fillers.contains($0) }
    }
}

// MARK: What a GPT-Live session cost

/// GPT-Live bills seconds (audio $0.05 a minute, video $0.02 more, standby $0.02); its backend
/// (GPT Sol 6.2) bills tokens: $2 in, $0.10 cached, $2.50 written to the cache, $10 out a million.
struct GPTLiveBill: Equatable {
    struct Tokens: Equatable {
        var input = 0, cached = 0, cacheWrite = 0, output = 0, reasoning = 0

        static func + (a: Tokens, b: Tokens) -> Tokens {
            Tokens(input: a.input + b.input, cached: a.cached + b.cached, cacheWrite: a.cacheWrite + b.cacheWrite,
                   output: a.output + b.output, reasoning: a.reasoning + b.reasoning)
        }
    }

    enum Price {
        static let audioPerMinute = 0.05, videoPerMinute = 0.02, standbyPerMinute = 0.02
        static let input = 2.00, cached = 0.10, cacheWrite = 2.50, output = 10.00
    }

    /// A backend model's prices per million tokens.
    struct Rates: Hashable {
        var input, cached, cacheWrite, output: Double
        static let sol = Rates(input: Price.input, cached: Price.cached, cacheWrite: Price.cacheWrite, output: Price.output)
        /// The cascade's backend (OpenAI's price list, 24 Dec).
        static let terra = Rates(input: 1.00, cached: 0.05, cacheWrite: 1.25, output: 5.00)
    }

    /// The prices of the responses counted from now on: Sol's, unless the cascade's Terra answers.
    var rates = Rates.sol
    private var ratesByResponse: [String: Rates] = [:]

    /// The latest totals GPT-Live sent (each update replaces the last; they are not added up).
    private(set) var seconds = 0.0
    private(set) var activeSeconds: Double?
    private(set) var pausedSeconds: Double?
    private(set) var videoSeconds: Double?
    private(set) var usageRatio: Double?
    /// Each backend response once, by its id.
    private(set) var responses: [String: Tokens] = [:]
    /// The response counted last.
    private(set) var last: Tokens?

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
    private static func count(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }

    /// session.usage.updated or session.closed.
    mutating func session(_ event: [String: Any]) {
        if let usage = event["usage"] as? [String: Any] {
            if let value = Self.number(usage["seconds"]) { seconds = max(seconds, value) }
            if let value = Self.number(usage["active_seconds"]) { activeSeconds = value }
            if let value = Self.number(usage["paused_seconds"]) { pausedSeconds = value }
            if let value = Self.number(usage["video_seconds"]) { videoSeconds = value }
        }
        if let window = event["context_window"] as? [String: Any], let ratio = Self.number(window["usage_ratio"]) {
            usageRatio = ratio
        }
    }

    /// A backend response (response.completed and the like, inside response.event): counted once.
    @discardableResult
    mutating func backend(_ response: [String: Any]) -> Bool {
        guard let usage = response["usage"] as? [String: Any] else { return false }
        let id = response["id"] as? String ?? "response-\(responses.count)"
        let inputDetails = usage["input_tokens_details"] as? [String: Any] ?? [:]
        let outputDetails = usage["output_tokens_details"] as? [String: Any] ?? [:]
        let tokens = Tokens(input: Self.count(usage["input_tokens"]), cached: Self.count(inputDetails["cached_tokens"]),
                            cacheWrite: Self.count(inputDetails["cache_write_tokens"]),
                            output: Self.count(usage["output_tokens"]), reasoning: Self.count(outputDetails["reasoning_tokens"]))
        guard tokens.input + tokens.output > 0 else { return false }
        responses[id] = tokens
        ratesByResponse[id] = rates
        last = tokens
        return true
    }

    var backendTokens: Tokens { responses.values.reduce(Tokens(), +) }

    /// Every session is billed 15 s at least (the 15 s billed when it starts count towards its time).
    static let minimumSeconds = 15.0

    /// Seconds billed as active audio, in standby, and with video. GPT-Live sends its totals now and then, so by
    /// the close they are seconds old: Bibbles' own clock counts the session to its end (Live has no standby, so the
    /// rest is active, and with the screen shared, video too).
    func split(video: Bool, elapsed: Double) -> (active: Double, paused: Double, video: Double) {
        let total = max(seconds, elapsed)
        let paused = pausedSeconds ?? 0
        let active = max(activeSeconds ?? 0, total - paused, Self.minimumSeconds - paused)
        return (active, paused, video ? max(videoSeconds ?? 0, active) : (videoSeconds ?? 0))
    }

    func voiceCost(video: Bool, elapsed: Double) -> Double {
        let parts = split(video: video, elapsed: elapsed)
        return (parts.active * Price.audioPerMinute + parts.paused * Price.standbyPerMinute + parts.video * Price.videoPerMinute) / 60
    }

    var backendCost: Double {
        Dictionary(grouping: responses.keys) { ratesByResponse[$0] ?? .sol }.reduce(0) { cost, group in
            let (rates, ids) = group
            let tokens = ids.compactMap { responses[$0] }.reduce(Tokens(), +)
            let plain = max(0, tokens.input - tokens.cached - tokens.cacheWrite)
            return cost + (Double(plain) * rates.input + Double(tokens.cached) * rates.cached
                           + Double(tokens.cacheWrite) * rates.cacheWrite + Double(tokens.output) * rates.output) / 1_000_000
        }
    }

    /// The cost log's line for one awake session.
    func summary(video: Bool, elapsed: Double, backendModel: String, delegations: Int, tools: Int) -> String {
        let parts = split(video: video, elapsed: elapsed)
        func clock(_ value: Double) -> String { String(format: "%d:%02d", Int(value) / 60, Int(value) % 60) }
        let tokens = backendTokens
        var line = "GPT-Live 1.2 (active \(clock(parts.active))"
        if parts.paused > 0 { line += ", standby \(clock(parts.paused))" }
        if parts.video > 0 { line += ", video \(clock(parts.video))" }
        line += ") + \(backendModel) (\(responses.count) call\(responses.count == 1 ? "" : "s"): in \(tokens.input)"
            + ", cached \(tokens.cached)" + (tokens.cacheWrite > 0 ? ", cache write \(tokens.cacheWrite)" : "")
            + ", out \(tokens.output)" + (tokens.reasoning > 0 ? " incl. \(tokens.reasoning) thinking" : "") + ")"
        line += " · \(delegations) task\(delegations == 1 ? "" : "s"), \(tools) tool call\(tools == 1 ? "" : "s")"
        if let usageRatio { line += String(format: " · context %.0f%%", usageRatio * 100) }
        return line
    }
}
#endif

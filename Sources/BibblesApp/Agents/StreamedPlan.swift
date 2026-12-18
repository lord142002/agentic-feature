#if BIBBLES_DEVELOPER
import Foundation

// Streamed planner rounds: the Screen agent runs a step as soon as the planner has written it,
// while the planner is still writing the next ones. The reply keeps today's JSON format (so the
// providers that force it, OpenAI's strict mode included, stream too); each step of its "steps"
// list is taken the moment its object closes. Every step still passes the same checks before it
// runs: the validator sees the steps so far exactly as it will see the whole plan (its checks only
// look back), and anything it wouldn't run straight away waits for the whole reply.

/// Reads the planner's reply as it arrives and gives each element of the top-level "steps" list
/// once it is complete. Nothing is guessed: an element that isn't a JSON object is reported as
/// unreadable, and an unfinished one at the end is never given.
struct StreamedPlanParser {
    enum Event: Equatable {
        /// A complete step object, as the planner wrote it (JSON text).
        case step(index: Int, json: String)
        /// A list element that isn't a step object (a sentence, a number…).
        case unreadable(index: Int)
    }

    /// More steps than this and the whole plan is refused (as today); none past it is given.
    let limit: Int
    private var bytes: [UInt8] = []
    private var position = 0
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var stringStart = 0
    private var lastTopString: String?
    private var key: String?
    /// The depth of the elements of the "steps" list while it is open.
    private var stepsDepth: Int?
    private var elementStart: Int?
    private var started = false
    private var sawText = false
    private(set) var count = 0
    /// The "steps" list closed: everything after it is the plan's other fields.
    private(set) var stepsClosed = false
    /// More steps than the limit: the whole plan will be refused, so nothing more may run early.
    var overLimit: Bool { count > limit }

    init(limit: Int) { self.limit = limit }

    /// Adds text from the stream; returns the steps completed by it, in order.
    mutating func feed(_ chunk: String) -> [Event] {
        bytes.append(contentsOf: chunk.utf8)
        var events: [Event] = []
        while position < bytes.count {
            let byte = bytes[position]
            defer { position += 1 }
            if !started {
                // Text before the plan's first "{" (a code fence, a word) is skipped. A reply that starts
                // at its first key (the "{" was given to the model) is read as if the "{" were there.
                if byte == UInt8(ascii: "\""), !sawText {
                    started = true
                    depth = 1
                    inString = true
                    stringStart = position + 1
                    continue
                }
                if byte != UInt8(ascii: "{") {
                    if !Self.isSpace(byte) { sawText = true }
                    continue
                }
                started = true
            }
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") {
                    inString = false
                    if depth == 1, stepsDepth == nil {
                        lastTopString = String(decoding: bytes[stringStart..<position], as: UTF8.self)
                    }
                }
                continue
            }
            if let stepsDepth, depth == stepsDepth, elementStart == nil, !Self.isSpace(byte),
               byte != UInt8(ascii: ","), byte != UInt8(ascii: "]") {
                elementStart = position
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
                stringStart = position + 1
            case UInt8(ascii: ":") where depth == 1:
                key = lastTopString
            case UInt8(ascii: ","):
                if depth == 1 { key = nil }
                if let stepsDepth, depth == stepsDepth { events += closeElement(end: position) }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if byte == UInt8(ascii: "["), depth == 1, key == "steps", stepsDepth == nil, !stepsClosed {
                    stepsDepth = depth + 1
                }
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if let stepsDepth, depth == stepsDepth, byte == UInt8(ascii: "]") {
                    // The list itself closes (after a last element that isn't an object).
                    events += closeElement(end: position)
                    self.stepsDepth = nil
                    stepsClosed = true
                }
                depth -= 1
                if let stepsDepth, depth == stepsDepth, let start = elementStart {
                    // An object (or list) element just closed.
                    events += give(start: start, end: position + 1)
                }
            default:
                break
            }
        }
        return events
    }

    /// The element ending before `end`, when it isn't an object or list (those are given as they close).
    private mutating func closeElement(end: Int) -> [Event] {
        guard let start = elementStart else { return [] }
        return give(start: start, end: end)
    }

    private mutating func give(start: Int, end: Int) -> [Event] {
        elementStart = nil
        guard count < limit else { count += 1; return [] }
        let text = String(decoding: bytes[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let index = count
        count += 1
        if text.hasPrefix("{"), let data = text.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
            return [.step(index: index, json: text)]
        }
        return [.unreadable(index: index)]
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    /// The step objects of events, in order (unreadable ones as their JSON value, for the parser's own wording).
    static func object(_ json: String) -> [String: Any]? {
        json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
}

/// Which streamed steps may run before the reply ends. Only what today's rules run straight away:
/// new checked actions, in order, up to the first one that asks the user first. A step the checks
/// dropped, a "look again", or anything unexpected holds the rest until the whole reply is in,
/// where today's rules decide as before.
struct StreamedRound: Equatable {
    /// What the validator made of the steps so far.
    struct Check: Equatable {
        /// The checked actions' preview lines, in order.
        var lines: [String]
        /// Which of them ask the user first (send, pay, delete…).
        var asksFirst: [Bool]
        /// A step was dropped or unreadable, or the validator wants a new look: nothing more runs early.
        var problem: String?
    }

    private(set) var released: [String] = []
    /// Why nothing more runs before the reply ends.
    private(set) var held: String?

    /// The indexes (into the check's lines) that may run now.
    mutating func release(_ check: Check) -> Range<Int> {
        guard held == nil else { return released.count..<released.count }
        // What already ran must still be what the plan says, word for word.
        guard check.lines.count >= released.count, Array(check.lines.prefix(released.count)) == released else {
            held = "the plan changed under the steps that ran"
            return released.count..<released.count
        }
        let start = released.count
        var end = start
        while end < check.lines.count {
            if check.asksFirst.indices.contains(end), check.asksFirst[end] {
                held = "“\(check.lines[end])” asks you first"
                break
            }
            end += 1
        }
        released += check.lines[start..<end]
        if let problem = check.problem, held == nil { held = problem }
        return start..<end
    }

    mutating func hold(_ reason: String) {
        if held == nil { held = reason }
    }
}

/// Runs a round's steps while the reply streams: the executor reads `actions`; steps go in as they
/// pass the checks; the rest goes in once the whole reply is checked. Stopping (Escape, a failed
/// step, a screen the next steps can't have known) ends it and cancels the planner's stream.
@MainActor
final class StreamedPipeline<Action> {
    enum End: Equatable {
        /// Running to the end of the plan.
        case open
        /// Stopped early, with the reason (the next look plans with it).
        case stopped(String)
    }

    let actions: AsyncStream<Action>
    private let continuation: AsyncStream<Action>.Continuation
    private var round = StreamedRound()
    private var elements: [Any] = []
    private let check: ([Any]) -> (check: StreamedRound.Check, actions: [Action])
    private let cancelStream: () -> Void
    private(set) var end = End.open
    private(set) var releasedActions: [Action] = []
    /// The whole reply is in and checked: what's left runs as a whole plan does today.
    private(set) var replyIn = false
    private var closed = false

    /// `check`: the validator over the list elements so far (as the whole reply will be checked).
    init(check: @escaping ([Any]) -> (check: StreamedRound.Check, actions: [Action]), cancelStream: @escaping () -> Void) {
        var made: AsyncStream<Action>.Continuation?
        actions = AsyncStream { made = $0 }
        continuation = made!
        self.check = check
        self.cancelStream = cancelStream
    }

    var released: [String] { round.released }
    var held: String? { round.held }
    /// May the executor run its next action (checked before each one, so nothing queued runs after a stop).
    var mayRun: Bool { end == .open }

    /// A list element arrived (a step object, or a value that isn't one).
    func add(_ element: Any) {
        guard end == .open, !closed else { return }
        elements.append(element)
        let checked = check(elements)
        for index in round.release(checked.check) where index < checked.actions.count {
            releasedActions.append(checked.actions[index])
            continuation.yield(checked.actions[index])
        }
    }

    /// The whole reply is in and checked: the rest of its actions run (today's rules), unless it stopped.
    func replyEnded(lines: [String], actions all: [Action]) {
        guard end == .open, !closed else { return close() }
        guard lines.count >= round.released.count, Array(lines.prefix(round.released.count)) == round.released else {
            stop("the plan changed under the steps that ran")
            return
        }
        replyIn = true
        for action in all.dropFirst(round.released.count) {
            releasedActions.append(action)
            continuation.yield(action)
        }
        close()
    }

    /// Nothing more runs; the planner's stream is cancelled.
    func stop(_ reason: String) {
        if end == .open { end = .stopped(reason) }
        round.hold(reason)
        cancelStream()
        close()
    }

    /// The executor finished before the reply did (a step failed, Stop, a list to look at): stop.
    func executorEnded() {
        guard !closed else { return }
        stop("a step didn't go as planned")
    }

    private func close() {
        guard !closed else { return }
        closed = true
        continuation.finish()
    }
}
#endif

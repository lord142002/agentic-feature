#if BIBBLES_DEVELOPER
import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

// The reusable agent pipeline (developer builds only):
// scan → summarize → plan → apply + validate → preview → execute → undo → summary.
// AI is used for exactly one step, the plan. Everything else is local code.

/// Developer toggle "AI Agents (Files)", default OFF. OFF = today's behaviour everywhere.
enum AgentSettings {
    static let filesKey = "bibbles.dev.agents.files"
    /// Tests only.
    static var testOverride: Bool?

    static var filesEnabled: Bool {
        get { testOverride ?? UserDefaults.standard.bool(forKey: filesKey) }
        set { UserDefaults.standard.set(newValue, forKey: filesKey) }
    }

    static let screenKey = "bibbles.dev.agents.screen"
    /// Tests only.
    static var screenTestOverride: Bool?

    /// "AI Agents (Screen)", default OFF.
    static var screenEnabled: Bool {
        get { screenTestOverride ?? UserDefaults.standard.bool(forKey: screenKey) }
        set { UserDefaults.standard.set(newValue, forKey: screenKey) }
    }

    static let appsKey = "bibbles.dev.agents.apps"
    /// Tests only.
    static var appsTestOverride: Bool?

    /// "AI Agents (Apps & windows)", default OFF.
    static var appsEnabled: Bool {
        get { appsTestOverride ?? UserDefaults.standard.bool(forKey: appsKey) }
        set { UserDefaults.standard.set(newValue, forKey: appsKey) }
    }

    static let askBeforeStartKey = "bibbles.dev.agents.askBeforeStart"
    /// Tests only.
    static var askBeforeStartTestOverride: Bool?

    /// "Ask before starting agent tasks", default OFF: Screen and Apps tasks run
    /// straight away. Final actions (send, pay, buy, delete…) and quitting apps
    /// always ask; the Files agent always shows its preview.
    static var askBeforeStart: Bool {
        get { askBeforeStartTestOverride ?? UserDefaults.standard.bool(forKey: askBeforeStartKey) }
        set { UserDefaults.standard.set(newValue, forKey: askBeforeStartKey) }
    }

    /// Any agent is on: the AI router then decides every request.
    static var anyEnabled: Bool { filesEnabled || screenEnabled || appsEnabled }
}

/// The spoken version of an agent's result: the first sentence or two, short.
enum AgentSpeech {
    /// What a finished task says: whole sentences up to `limit`, never cut inside a word.
    static func short(_ summary: String, limit: Int = 160) -> String {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        var spoken = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            if !spoken.isEmpty, spoken.count + sentence.count > limit { stop = true; return }
            spoken += sentence
        }
        if spoken.isEmpty || spoken.count > limit {
            // One long sentence: up to the last whole word.
            let cut = String(text.prefix(limit))
            spoken = cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut
        }
        return spoken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The answer to a question ("what's the latest comment?") is the point: said in
    /// full up to 400 characters; longer, its first part and where the rest is.
    static func answer(_ answer: String, limit: Int = 400) -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        return short(text, limit: limit) + " … The rest is in the notch."
    }
}

/// What the user asked, in their own words and language.
struct AgentRequest: Equatable {
    let text: String
    let language: ToolGate.DetectedLanguage
    let date: Date

    init(text: String, date: Date = Date()) {
        self.text = text
        self.language = ToolGate.detectLanguage(text)
        self.date = date
    }
}

enum AgentError: LocalizedError, Equatable {
    /// Agents use the developer's keys for now (server mode comes later).
    case needsLocalMode
    case planFailed(String)
    case tooBig(String)
    case permission(String)
    case folder(String)

    var errorDescription: String? {
        switch self {
        case .needsLocalMode:
            return "Agents run in Local mode for now. Turn on Local mode in Settings → Developer."
        case .planFailed(let detail): return "Bibbles couldn't make a plan for that (\(detail)). Nothing was changed."
        case .tooBig(let message), .permission(let message), .folder(let message): return message
        }
    }
}

// MARK: - Plan (rules, not file lists)

enum AgentAction: String, CaseIterable {
    case createFolder, move, rename, trash
}

/// Which files a step applies to. Every field that is set must match.
struct AgentMatch: Equatable {
    var ext: [String] = []
    var kind: [String] = []
    var nameStarts: String?
    var nameContains: String?
    var olderThanDays: Int?
    var newerThanDays: Int?
    var minSize: Int64?
    var maxSize: Int64?

    static let fields = ["ext", "kind", "name_starts", "name_contains", "older_than_days", "newer_than_days",
                         "min_size", "max_size"]

    var isEmpty: Bool {
        ext.isEmpty && kind.isEmpty && nameStarts == nil && nameContains == nil && olderThanDays == nil
            && newerThanDays == nil && minSize == nil && maxSize == nil
    }
}

struct AgentStep: Equatable {
    var action: AgentAction
    /// createFolder: the folder to make.
    var path: String?
    var match = AgentMatch()
    /// move: the destination folder; rename: the new name. May contain
    /// {year} {month} {day} {ext} {kind}, and for rename {name} {n}.
    var to: String?
}

/// The planner's answer.
struct AgentRulePlan: Equatable {
    var summary: String
    var steps: [AgentStep]
}

/// A step that was not used, and why (shown to the user).
struct AgentDroppedStep: Equatable {
    let index: Int
    let reason: String
}

struct AgentParseResult: Equatable {
    var plan: AgentRulePlan?
    var dropped: [AgentDroppedStep] = []
    var error: String?

    var isValid: Bool { plan != nil && error == nil }
}

/// Strict JSON plan format, plus a forgiving parser (clean, fenced,
/// prose-wrapped, or the continuation of a `{` prefill).
enum AgentPlanParser {
    static let maxSteps = 20

    /// JSON schema for providers that support structured output.
    static var schema: [String: Any] {
        let match: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "ext": ["type": "array", "items": ["type": "string"]],
                "kind": ["type": "array", "items": ["type": "string"]],
                "name_starts": ["type": "string"],
                "name_contains": ["type": "string"],
                "older_than_days": ["type": "integer", "minimum": 0],
                "newer_than_days": ["type": "integer", "minimum": 0],
                "min_size": ["type": "integer", "minimum": 0],
                "max_size": ["type": "integer", "minimum": 0]
            ]
        ]
        let step: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["action"],
            "properties": [
                "action": ["type": "string", "enum": AgentAction.allCases.map(\.rawValue)],
                "path": ["type": "string"],
                "match": match,
                "to": ["type": "string"]
            ]
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["summary", "steps"],
            "properties": [
                "summary": ["type": "string"],
                "steps": ["type": "array", "maxItems": maxSteps, "items": step]
            ]
        ]
    }

    static func parse(_ raw: String) -> AgentParseResult {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The continuation of a `{` prefill.
        if !text.hasPrefix("{"), !text.hasPrefix("```"), text.hasPrefix("\"") { text = "{" + text }
        let json = ClaudeAPI.jsonObjectText(text)
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return AgentParseResult(error: "not JSON")
        }
        guard let rawSteps = object["steps"] as? [Any] else { return AgentParseResult(error: "no steps") }
        guard rawSteps.count <= maxSteps else { return AgentParseResult(error: "more than \(maxSteps) steps") }
        var steps: [AgentStep] = []
        var dropped: [AgentDroppedStep] = []
        for (index, value) in rawSteps.enumerated() {
            guard let stepObject = value as? [String: Any] else {
                dropped.append(AgentDroppedStep(index: index, reason: "not a step"))
                continue
            }
            switch step(from: stepObject) {
            case .success(let step): steps.append(step)
            case .failure(let problem): dropped.append(AgentDroppedStep(index: index, reason: problem.reason))
            }
        }
        let summary = (object["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentParseResult(plan: AgentRulePlan(summary: String(summary.prefix(300)), steps: steps), dropped: dropped)
    }

    struct StepProblem: Error, Equatable { let reason: String }

    static func step(from object: [String: Any]) -> Result<AgentStep, StepProblem> {
        func fail(_ reason: String) -> Result<AgentStep, StepProblem> { .failure(StepProblem(reason: reason)) }
        let name = (object["action"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        // Only these four actions exist; anything else ("delete", "run"…) is rejected.
        guard let action = AgentAction(rawValue: name) else {
            return fail(name.isEmpty ? "no action" : "action “\(String(name.prefix(30)))” is not allowed")
        }
        var step = AgentStep(action: action)
        step.path = (object["path"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
        step.to = (object["to"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
        if let rawMatch = object["match"] {
            guard let matchObject = rawMatch as? [String: Any] else { return fail("match is not an object") }
            if let unknown = matchObject.keys.first(where: { !AgentMatch.fields.contains($0) }) {
                // An ignored field could make the rule match far more files than meant.
                return fail("unknown match field “\(String(unknown.prefix(30)))”")
            }
            step.match.ext = strings(matchObject["ext"]).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
                .filter { !$0.isEmpty }
            step.match.kind = strings(matchObject["kind"]).map { $0.lowercased() }
            step.match.nameStarts = nonEmpty(matchObject["name_starts"])
            step.match.nameContains = nonEmpty(matchObject["name_contains"])
            step.match.olderThanDays = number(matchObject["older_than_days"]).map { Int($0) }
            step.match.newerThanDays = number(matchObject["newer_than_days"]).map { Int($0) }
            step.match.minSize = size(matchObject["min_size"])
            step.match.maxSize = size(matchObject["max_size"])
            if [step.match.olderThanDays, step.match.newerThanDays].contains(where: { ($0 ?? 0) < 0 }) {
                return fail("negative days")
            }
        }
        switch action {
        case .createFolder:
            guard step.path?.isEmpty == false else { return fail("createFolder needs a path") }
        case .move:
            guard step.to?.isEmpty == false else { return fail("move needs a destination") }
            guard !step.match.isEmpty else { return fail("move needs a match") }
        case .rename:
            guard step.to?.isEmpty == false else { return fail("rename needs a new name") }
            guard !step.match.isEmpty else { return fail("rename needs a match") }
        case .trash:
            guard !step.match.isEmpty else { return fail("trash needs a match") }
        }
        return .success(step)
    }

    private static func strings(_ value: Any?) -> [String] {
        if let single = value as? String { return [single] }
        return (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return text
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.doubleValue }
        return (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Bytes; also "100MB", "1.5 GB", "200kb".
    static func size(_ value: Any?) -> Int64? {
        if let bytes = number(value) { return bytes >= 0 ? Int64(bytes) : nil }
        guard let text = (value as? String)?.lowercased().replacingOccurrences(of: " ", with: "") else { return nil }
        let units: [(String, Double)] = [("gb", 1_000_000_000), ("mb", 1_000_000), ("kb", 1_000), ("b", 1)]
        for (unit, scale) in units where text.hasSuffix(unit) {
            guard let amount = Double(text.dropLast(unit.count)), amount >= 0 else { return nil }
            return Int64(amount * scale)
        }
        return nil
    }
}

// MARK: - Operations, undo, results

/// One concrete change on disk, made only after the user pressed Start.
enum AgentOperation: Equatable {
    case createFolder(URL)
    case move(from: URL, to: URL)
    case rename(from: URL, to: URL)
    /// Never a permanent delete: always the Trash.
    case trash(URL)

    var isTrash: Bool { if case .trash = self { return true } else { return false } }
}

/// Everything an agent changed, newest last, so it can all be put back.
struct UndoLog: Equatable {
    enum Entry: Equatable {
        case createdFolder(URL)
        case moved(from: URL, to: URL)
        case trashed(original: URL, trashURL: URL)
    }

    /// Undo stays available this long.
    static let lifetime: TimeInterval = 30 * 60

    private(set) var entries: [Entry] = []
    let createdAt: Date

    init(createdAt: Date = Date()) { self.createdAt = createdAt }

    mutating func append(_ entry: Entry) { entries.append(entry) }

    var isEmpty: Bool { entries.isEmpty }

    func isAvailable(at date: Date = Date()) -> Bool {
        !entries.isEmpty && date.timeIntervalSince(createdAt) < Self.lifetime
    }
}

struct AgentResult: Equatable {
    var foldersCreated = 0
    var moved = 0
    var renamed = 0
    var trashed = 0
    var failed = 0
    var stopped = false
    var timedOut = false
    var completed = 0
    var total = 0
    var undo = UndoLog()
    /// The first problem, in plain words (a permission, a missing file…).
    var firstError: String?
    var milliseconds = 0
    /// Folders the moved files went into.
    var destinationFolders: Set<URL> = []
}

struct UndoOutcome: Equatable {
    var restored = 0
    var removedFolders = 0
    var failed = 0
}

/// Runs operations with FileManager, one file at a time, with progress and
/// a clean Stop (the current file finishes, then it halts). Call `run` off
/// the main thread.
final class AgentExecutor: @unchecked Sendable {
    static let maxDuration: TimeInterval = 10 * 60

    private let fileManager: FileManager
    private let lock = NSLock()
    private var stopRequested = false
    private let maxDuration: TimeInterval

    init(fileManager: FileManager = .default, maxDuration: TimeInterval = AgentExecutor.maxDuration) {
        self.fileManager = fileManager
        self.maxDuration = maxDuration
    }

    func stop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    var isStopRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    /// `progress(done, total, operation)` after each operation.
    func run(_ operations: [AgentOperation], progress: (Int, Int, AgentOperation) -> Void = { _, _, _ in }) -> AgentResult {
        let started = Date()
        var result = AgentResult(total: operations.count, undo: UndoLog(createdAt: started))
        for operation in operations {
            if isStopRequested { result.stopped = true; break }
            if Date().timeIntervalSince(started) > maxDuration { result.timedOut = true; break }
            do {
                try perform(operation, into: &result)
            } catch {
                result.failed += 1
                if result.firstError == nil { result.firstError = Self.describe(error) }
                // Without permission every later file fails the same way.
                if Self.isPermission(error) { result.stopped = true; break }
            }
            result.completed += 1
            progress(result.completed, operations.count, operation)
        }
        result.milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        return result
    }

    private func perform(_ operation: AgentOperation, into result: inout AgentResult) throws {
        switch operation {
        case .createFolder(let url):
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }
                return
            }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
            result.undo.append(.createdFolder(url))
            result.foldersCreated += 1
        case .move(let from, let to), .rename(let from, let to):
            guard fileManager.fileExists(atPath: from.path) else { throw CocoaError(.fileNoSuchFile) }
            // Never overwrite: if something appeared there since the preview, use "name 2".
            let destination = Self.freeURL(for: to, fileManager: fileManager)
            try fileManager.moveItem(at: from, to: destination)
            result.undo.append(.moved(from: from, to: destination))
            if case .rename = operation {
                result.renamed += 1
            } else {
                result.moved += 1
                result.destinationFolders.insert(destination.deletingLastPathComponent().standardizedFileURL)
            }
        case .trash(let url):
            guard fileManager.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
            var resulting: NSURL?
            try fileManager.trashItem(at: url, resultingItemURL: &resulting)
            if let trashURL = resulting as URL? { result.undo.append(.trashed(original: url, trashURL: trashURL)) }
            result.trashed += 1
        }
    }

    /// Puts everything back, newest first: moved and renamed items return,
    /// Trash items come back out, and folders the agent made are removed if
    /// they are empty.
    static func undo(_ log: UndoLog, fileManager: FileManager = .default) -> UndoOutcome {
        var outcome = UndoOutcome()
        for entry in log.entries.reversed() {
            do {
                switch entry {
                case .moved(let from, let to):
                    try fileManager.moveItem(at: to, to: freeURL(for: from, fileManager: fileManager))
                    outcome.restored += 1
                case .trashed(let original, let trashURL):
                    try fileManager.moveItem(at: trashURL, to: freeURL(for: original, fileManager: fileManager))
                    outcome.restored += 1
                case .createdFolder(let url):
                    let contents = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
                    // Finder may have left a .DS_Store; anything else means it's in use.
                    guard contents.allSatisfy({ $0 == ".DS_Store" }) else { continue }
                    try fileManager.removeItem(at: url)
                    outcome.removedFolders += 1
                }
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    /// `url`, or "name 2.ext", "name 3.ext"… when it is taken on disk or reserved.
    static func freeURL(for url: URL, reserved: Set<String> = [], fileManager: FileManager = .default) -> URL {
        func taken(_ candidate: URL) -> Bool {
            fileManager.fileExists(atPath: candidate.path) || reserved.contains(candidate.standardizedFileURL.path.lowercased())
        }
        guard taken(url) else { return url }
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        for number in 2...10_000 {
            let name = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !taken(candidate) { return candidate }
        }
        return folder.appendingPathComponent("\(stem) \(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    static func isPermission(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code) {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, [1, 13].contains(underlying.code) { return true }
        return ns.domain == NSPOSIXErrorDomain && [1, 13].contains(ns.code)
    }

    static func describe(_ error: Error) -> String {
        if isPermission(error) { return "permission" }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileNoSuchFileError { return "a file was moved or deleted meanwhile" }
        return ns.localizedDescription
    }
}

// MARK: - Planner (the one AI call)

struct AgentPlannerReply {
    let text: String
    let model: ModelChoice
    let milliseconds: Int
    let inputTokens: Int?
    let outputTokens: Int?
    let usedBackup: Bool
    /// OpenRouter's own cost for the call: exact when a model's price depends on who hosts it.
    var reportedCost: Double? = nil

    var estimatedCost: Double? {
        reportedCost ?? ModelCatalog.estimatedCost(model: model.id, inputTokens: inputTokens, outputTokens: outputTokens)
    }

    /// `usage.cost` in an OpenRouter reply (in dollars).
    static func reportedCost(in data: Data) -> Double? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return ((object?["usage"] as? [String: Any])?["cost"] as? NSNumber)?.doubleValue
    }
}

/// One planning call to the agent planner model (Settings → Developer →
/// Models), with the agent backup model when the plan is invalid or slower
/// than 5 seconds. Local mode only for now.
enum AgentPlanner {
    static let timeout: TimeInterval = 5
    static let maxOutputTokens = 400

    struct Attempt {
        let reply: AgentPlannerReply
        let parsed: AgentParseResult
    }

    static func plan(system: String, user: String, size: AgentSize? = nil,
                     session: URLSession = .shared) async throws -> Attempt {
        let (reply, parsed) = try await planned(system: system, user: user,
                                                models: size?.models
                                                    ?? [ModelCatalog.selected(.agentPlanner), ModelCatalog.selected(.agentBackup)],
                                                effort: size?.thinking,
                                                session: session) { text -> AgentParseResult? in
            let parsed = AgentPlanParser.parse(text)
            return parsed.isValid ? parsed : nil
        }
        return Attempt(reply: reply, parsed: parsed)
    }

    /// One planning call per model in order (planner, then backup) until one
    /// returns a plan `parse` accepts; each call is limited to 5 seconds.
    static func planned<Parsed>(system: String, user: String, models: [ModelChoice],
                                schema: [String: Any] = AgentPlanParser.schema, schemaName: String = "agent_plan",
                                strictSchema: [String: Any]? = nil,
                                maxTokens: Int = maxOutputTokens, timeLimit: TimeInterval = timeout, image: Data? = nil,
                                careful: Bool = true, effort: String? = nil, session: URLSession,
                                parse: (String) -> Parsed?) async throws -> (AgentPlannerReply, Parsed) {
        guard LocalMode.isOn else { throw AgentError.needsLocalMode }
        // A set thinking level (agent sizes think at "medium"): room and time to think.
        let timeLimit = effort == nil ? timeLimit : max(timeLimit, 30)
        // Each model's own problem, so the card says what really went wrong.
        var problems: [String] = []
        for (index, model) in models.enumerated() {
            // Stopped (Esc, Stop) between two models: the next one isn't asked.
            try Task.checkCancellation()
            let started = Date()
            var problem: String
            do {
                func once(_ note: String = "", thinking: String? = effort, limit: TimeInterval = timeLimit) async throws -> AgentPlannerReply {
                    try await withTimeout(limit) {
                        try await ask(model: model, system: system, user: user + note, backup: index > 0, session: session,
                                      schema: schema, schemaName: schemaName, strictSchema: strictSchema,
                                      maxTokens: maxTokens, image: image, careful: careful, effort: thinking)
                    }
                }
                let reply: AgentPlannerReply
                do {
                    reply = try await once()
                } catch let error as LocalBackendError where error.worthOneMoreTry {
                    // Once more, a second later (there's no backup model to fall back on). The provider was busy or
                    // failed (429, 5xx, an error inside the reply): the same request. The model only thought, or called
                    // a function, and wrote no plan (Gemini 4 Hydrogen, 21 Dec, in any app): as when stuck, it thinks
                    // more this time, told what was missing.
                    Diagnostics.log("planner", ["event": error.providerBusy ? "retryBusy"
                                                    : error.calledAFunction ? "retryFunctionCall" : "retryOnlyThought",
                                                "model": model.id])
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    if error.providerBusy {
                        reply = try await once()
                    } else {
                        reply = try await once(error.calledAFunction ? noFunctionsNote : noPlanNote,
                                               thinking: AgentSize.stuckThinking, limit: max(timeLimit, 45))
                    }
                }
                if let parsed = parse(reply.text) { return (reply, parsed) }
                // Which kind of slip, for the developer log (never the reply itself: it may hold screen text).
                let object = ClaudeAPI.lenientJSONObject(reply.text)
                problem = object == nil ? "its plan wasn't JSON" : "its plan was JSON without usable steps ("
                    + (object?.keys.sorted().prefix(4).joined(separator: ",") ?? "") + ")"
            } catch is CancellationError {
                throw CancellationError()
            } catch where Task.isCancelled {
                // Stopped (Esc, Stop) while the model answered: not its failure (no FAILED cost line), and no backup.
                throw CancellationError()
            } catch AgentError.needsLocalMode {
                throw AgentError.needsLocalMode
            } catch let error as LocalBackendError {
                problem = error.localizedDescription
            } catch PlannerTimeout.timedOut {
                problem = "no answer within \(Int(timeLimit)) s"
            } catch {
                problem = "network problem"
            }
            problems.append("\(model.name): \(problem)")
            // Failed calls go in the cost log too (no tokens known).
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: schemaName.replacingOccurrences(of: "_", with: " ")
                                                          + " FAILED: " + String(problem.prefix(60)), model: model.id,
                                                          inputTokens: nil, outputTokens: nil, cost: nil,
                                                          milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
        }
        throw AgentError.planFailed(problems.isEmpty ? "no reply" : problems.joined(separator: "; "))
    }

    /// Added to the request when the model only thought and wrote no answer (`LocalBackendError.onlyThought`).
    static let noPlanNote = "\n\nYour last answer was only thinking, with no plan in it. Think it through, then write "
        + "your whole answer as the JSON object."

    /// Added to the request when the model called a function instead of answering (`LocalBackendError.calledAFunction`).
    static let noFunctionsNote = "\n\nYour last answer tried to call a function. There are no functions to call: "
        + "write your whole answer as the JSON object, as plain text."

    static func ask(model: ModelChoice, system: String, user: String, backup: Bool,
                    session: URLSession, schema: [String: Any] = AgentPlanParser.schema,
                    schemaName: String = "agent_plan", strictSchema: [String: Any]? = nil,
                    maxTokens: Int = maxOutputTokens, image: Data? = nil, careful: Bool = true,
                    effort: String? = nil) async throws -> AgentPlannerReply {
        let started = Date()
        let request = try request(model: model, system: system, user: user, schema: schema, schemaName: schemaName,
                                  strictSchema: strictSchema, maxTokens: maxTokens, image: image, careful: careful,
                                  effort: effort)
        let provider = providerName(model)
        let data: Data
        do {
            data = try await LocalBackend.send(request, provider: provider, slot: keySlot(model), session: session)
        } catch {
            return try await withoutCacheMarkOn400(model: model, system: system, error: error) {
                try await ask(model: model, system: system, user: user, backup: backup, session: session, schema: schema,
                              schemaName: schemaName, strictSchema: strictSchema, maxTokens: maxTokens, image: image,
                              careful: careful, effort: effort)
            }
        }
        let vertex = viaVertex(model)
        guard var text = vertex ? GoogleVertex.text(in: data) : ClaudeAPI.responseText(from: data),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw emptyReplyProblem(data, provider: provider)
        }
        if prefills(model), !text.trimmingCharacters(in: .whitespaces).hasPrefix("{") { text = "{" + text }
        var usage = vertex ? GoogleVertex.usage(in: data) : LocalCostLog.usage(in: data)
        // Claude: the cache's tokens are counted apart from `input_tokens`, and priced at their own share.
        let claude = model.provider == .anthropic
            ? anthropicUsage(model, input: usage.input, output: usage.output, fields: ChatStreamParser.cacheFields(inReply: data)) : nil
        if let claude { usage.input = claude.input }
        let reply = AgentPlannerReply(text: text, model: model, milliseconds: Int(Date().timeIntervalSince(started) * 1000),
                                      inputTokens: usage.input, outputTokens: usage.output, usedBackup: backup,
                                      reportedCost: viaOpenAI(model)
                                          ? openAICost(model, input: usage.input, output: usage.output,
                                                       fields: ChatStreamParser.cacheFields(inReply: data))
                                          : claude != nil ? claude?.cost
                                          : model.provider == .openrouter && !viaGemini(model)
                                          ? AgentPlannerReply.reportedCost(in: data) : nil)
        LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: schemaName.replacingOccurrences(of: "_", with: " ") + (careful ? "" : " (quick)")
                                                          + (backup ? " (backup)" : "")
                                                          + (vertex ? "" : LocalCostLog.cachedNote(LocalCostLog.cachedTokens(in: data))),
                                                      model: loggedModel(model) + LocalCostLog.providerNote(vertex ? nil : LocalCostLog.provider(in: data)),
                                                      inputTokens: usage.input, outputTokens: usage.output,
                                                      cost: reply.estimatedCost, milliseconds: reply.milliseconds))
        if !vertex {
            logCache(model: model, system: system, user: user, host: LocalCostLog.provider(in: data),
                     fields: ChatStreamParser.cacheFields(inReply: data), streamed: false)
        }
        return reply
    }

    #if BIBBLES_DEVELOPER
    /// `ask`, with the reply read as it is written: `onText` gets the text so far (with the "{" the
    /// model was given in front). The same request (format, thinking, image) and the same cost log.
    static func askStreamed(model: ModelChoice, system: String, user: String, session: URLSession,
                            schema: [String: Any], schemaName: String, strictSchema: [String: Any]?,
                            maxTokens: Int, image: Data?, careful: Bool, effort: String?,
                            onText: @MainActor (String) -> Void) async throws -> AgentPlannerReply {
        guard LocalMode.isOn else { throw AgentError.needsLocalMode }
        // Vertex answers in Google's own stream format: ask for the whole reply, then hand it over at once.
        if viaVertex(model) {
            let reply = try await ask(model: model, system: system, user: user, backup: false, session: session, schema: schema,
                                      schemaName: schemaName, strictSchema: strictSchema, maxTokens: maxTokens, image: image,
                                      careful: careful, effort: effort)
            await onText(reply.text)
            return reply
        }
        let started = Date()
        let request = try request(model: model, system: system, user: user, schema: schema, schemaName: schemaName,
                                  strictSchema: strictSchema, maxTokens: maxTokens, image: image, careful: careful,
                                  effort: effort, stream: true)
        let provider = providerName(model)
        let prefix = prefills(model) ? "{" : ""
        let result: ChatStreamResult
        do {
            result = try await LocalBackend.stream(request, provider: provider, slot: keySlot(model), session: session) { text in
                onText(prefix + text)
            }
        } catch {
            return try await withoutCacheMarkOn400(model: model, system: system, error: error) {
                try await askStreamed(model: model, system: system, user: user, session: session, schema: schema,
                                      schemaName: schemaName, strictSchema: strictSchema, maxTokens: maxTokens, image: image,
                                      careful: careful, effort: effort, onText: onText)
            }
        }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let problem = result.stopReason == "length" || result.stopReason == "max_tokens"
                ? "ran out of room before answering (it spent it thinking)" : "sent no plan"
            throw LocalBackendError.provider(name: provider, status: 200, problem: problem)
        }
        var text = result.text
        if !prefix.isEmpty, !text.trimmingCharacters(in: .whitespaces).hasPrefix("{") { text = prefix + text }
        var usage = WorkerAPI.lastUsage
        // Claude: the cache's tokens are counted apart from `input_tokens`, and priced at their own share.
        let claude = model.provider == .anthropic
            ? anthropicUsage(model, input: usage?.input, output: usage?.output, fields: WorkerAPI.lastCacheFields) : nil
        if let claude { usage = (input: claude.input, output: usage?.output) }
        // OpenRouter reports the real cost in the stream's last event (cached input is cheaper): the log
        // showed full-price estimates for every streamed look before.
        let reply = AgentPlannerReply(text: text, model: model, milliseconds: Int(Date().timeIntervalSince(started) * 1000),
                                      inputTokens: usage?.input, outputTokens: usage?.output, usedBackup: false,
                                      reportedCost: viaOpenAI(model)
                                          ? openAICost(model, input: usage?.input, output: usage?.output,
                                                       fields: WorkerAPI.lastCacheFields)
                                          : claude != nil ? claude?.cost
                                          : model.provider == .openrouter && !viaGemini(model)
                                          ? WorkerAPI.lastCost : nil)
        LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: schemaName.replacingOccurrences(of: "_", with: " ")
                                                          + (careful ? "" : " (quick)") + " (streamed)"
                                                          + LocalCostLog.cachedNote(WorkerAPI.lastCachedTokens),
                                                      model: loggedModel(model) + LocalCostLog.providerNote(WorkerAPI.lastProvider),
                                                      inputTokens: usage?.input, outputTokens: usage?.output,
                                                      cost: reply.estimatedCost, milliseconds: reply.milliseconds))
        logCache(model: model, system: system, user: user, host: WorkerAPI.lastProvider, fields: WorkerAPI.lastCacheFields,
                 streamed: true)
        return reply
    }
    #endif

    /// OpenAI's own door reports no price: worked out with its cache prices, from the cache numbers in the usage.
    static func openAICost(_ model: ModelChoice, input: Int?, output: Int?, fields: [String: Double]) -> Double? {
        ModelCatalog.estimatedOpenAICost(model: model.id, inputTokens: input, outputTokens: output,
                                         cachedTokens: fields["cached_tokens"] ?? 0,
                                         writtenTokens: fields["cache_write_tokens"] ?? 0)
    }

    /// A Claude reply's input, all of it (`input_tokens` leaves out the tokens read from the cache and written to it),
    /// and its cost with the cache at its own prices (`ModelCatalog.estimatedAnthropicCost`). Nil with no usage.
    static func anthropicUsage(_ model: ModelChoice, input: Int?, output: Int?,
                               fields: [String: Double]) -> (input: Int, cost: Double?)? {
        guard input != nil || output != nil else { return nil }
        let read = Int(fields["cache_read_input_tokens"] ?? 0)
        let written = Int(fields["cache_creation_input_tokens"] ?? 0)
        let uncached = input ?? 0
        return (uncached + read + written,
                ModelCatalog.estimatedAnthropicCost(model: model.id, uncached: uncached, read: read, written: written,
                                                    outputTokens: output))
    }

    /// Why a reply had no text: the model ran out of room (often while
    /// thinking), declined, or something else.
    static func emptyReplyProblem(_ data: Data, provider: String) -> LocalBackendError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let choice = (object?["choices"] as? [[String: Any]])?.first
        Diagnostics.log("planner", replyShape(object, bytes: data.count, provider: provider))
        // An error inside a 200 reply: OpenRouter's upstream provider (Google…) failed while answering (21 Dec:
        // Gemini 4 Hydrogen, "unreadable reply"). Its own words go on the card.
        if let error = (object?["error"] as? [String: Any]) ?? (choice?["error"] as? [String: Any]) {
            let message = (error["message"] as? String).map(oneLine) ?? "the model's provider failed while answering"
            let code = (error["code"] as? NSNumber)?.intValue ?? 200
            return .provider(name: provider, status: code, problem: String(message.prefix(160)))
        }
        let reason = (object?["stop_reason"] as? String)
            ?? (choice?["finish_reason"] as? String)
            ?? ((object?["candidates"] as? [[String: Any]])?.first?["finishReason"] as? String)?.lowercased() ?? ""
        let native = (choice?["native_finish_reason"] as? String)?.lowercased() ?? ""
        if ["max_tokens", "length"].contains(native) {
            return .provider(name: provider, status: 200, problem: "ran out of room before answering (it spent it thinking)")
        }
        if ["malformed_function_call", "unexpected_tool_call"].contains(native) {
            return .provider(name: provider, status: 200, problem: LocalBackendError.calledAFunction)
        }
        if ["safety", "prohibited_content", "blocklist", "spii", "recitation"].contains(native) {
            return .provider(name: provider, status: 200, problem: "declined to answer (\(native))")
        }
        if reason == "error" || !native.isEmpty && native != "stop" {
            return .provider(name: provider, status: 200, problem: "stopped without a plan (\(native.isEmpty ? reason : native))")
        }
        let message = choice?["message"] as? [String: Any]
        if message != nil, (message?["content"] as? String)?.isEmpty ?? true, (message?["reasoning"] as? String)?.isEmpty == false {
            return .provider(name: provider, status: 200, problem: LocalBackendError.onlyThought)
        }
        switch reason {
        case "safety", "prohibited_content":
            return .provider(name: provider, status: 200, problem: "declined to answer")
        case "max_tokens", "length":
            return .provider(name: provider, status: 200, problem: "ran out of room before answering (it spent it thinking)")
        case "refusal", "content_filter":
            return .provider(name: provider, status: 200, problem: "declined to answer")
        default:
            return .invalidResponse(provider)
        }
    }

    /// What a reply that couldn't be read looked like, for the developer log: its fields, why it ended and how much
    /// came back, never its text (it may hold screen text).
    static func replyShape(_ object: [String: Any]?, bytes: Int, provider: String) -> [String: Any] {
        guard let object else { return ["event": "unreadableReply", "provider": provider, "bytes": bytes, "json": false] }
        let choice = (object["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        func kind(_ value: Any?) -> String {
            switch value {
            case nil, is NSNull: return "none"
            case let text as String: return "text(\(text.count))"
            case let list as [Any]: return "list(\(list.count))"
            default: return "other"
            }
        }
        var fields: [String: Any] = [
            "event": "unreadableReply", "provider": provider, "bytes": bytes,
            "keys": object.keys.sorted().joined(separator: ","),
            "choices": (object["choices"] as? [Any])?.count ?? 0,
            "finish": choice?["finish_reason"] as? String ?? "none",
            "native": choice?["native_finish_reason"] as? String ?? "none",
            "content": kind(message?["content"]), "reasoning": kind(message?["reasoning"]),
            "outTokens": ((object["usage"] as? [String: Any])?["completion_tokens"] as? NSNumber)?.intValue ?? -1
        ]
        if let error = (object["error"] as? [String: Any]) ?? (choice?["error"] as? [String: Any]) {
            fields["error"] = (error["message"] as? String).map { String(oneLine($0).prefix(160)) } ?? "yes"
        }
        return fields
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Anthropic models without adaptive thinking get a `{` prefill; the
    /// others answer the JSON schema (OpenRouter) or are parsed forgivingly.
    static func prefills(_ model: ModelChoice) -> Bool {
        model.provider == .anthropic && model.acceptsTemperature
    }

    static func request(model: ModelChoice, system: String, user: String,
                        schema: [String: Any] = AgentPlanParser.schema, schemaName: String = "agent_plan",
                        strictSchema: [String: Any]? = nil,
                        maxTokens: Int = maxOutputTokens, image: Data? = nil, careful: Bool = true,
                        effort: String? = nil, stream: Bool = false) throws -> URLRequest {
        // The part of the message that is the same on every look of a task (the request), and what changes after it.
        let split = Self.splitAtChangingPart(user)
        let user = split.whole
        // Thinking counts toward the limit: a set level gets room for it.
        let effort = effort.map { Self.effort($0, for: model, careful: careful) }
        let maxTokens = effort == nil || effort == "none" ? maxTokens : maxTokens + 3_000
        if viaVertex(model) {
            let body = GoogleVertex.planBody(system: system, user: user, image: image, maxTokens: maxTokens,
                                             thinking: Self.effort(effort ?? reasoningEffort(for: model, careful: careful), for: model, careful: careful))
            return try GoogleVertex.request(model: geminiModelID(model), body: body, key: LocalBackend.key(.vertex),
                                            timeout: stream ? LocalBackend.streamTimeout : LocalBackend.timeout)
        }
        if viaGemini(model) {
            return try geminiRequest(model: model, system: system, user: user, maxTokens: maxTokens, image: image,
                                     effort: effort ?? reasoningEffort(for: model, careful: careful), stream: stream)
        }
        if viaOpenAI(model) {
            return try openAIRequest(model: model, system: system, user: user, stable: split.stable, changing: split.changing,
                                     schema: schema, schemaName: schemaName,
                                     strictSchema: strictSchema, maxTokens: maxTokens, image: image,
                                     effort: effort ?? reasoningEffort(for: model, careful: careful), stream: stream)
        }
        switch model.provider {
        case .openrouter:
            // A screenshot, when there is one, goes with the text as a data URL.
            let userContent: Any
            if let image {
                userContent = [["type": "text", "text": user],
                               ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString(),
                                                     // Full detail: small text and exact positions (GPT models default lower).
                                                     "detail": "high"]]]
                    as [[String: Any]]
            } else {
                userContent = user
            }
            let messages: [[String: Any]]
            let screenshot = (userContent as? [[String: Any]])?.last.flatMap { $0["type"] as? String == "image_url" ? $0 : nil }
            let mark: [String: Any] = ["type": "ephemeral"]
            if marksInUserMessage(model), marksCache(system, for: model) {
                // Gemini through OpenRouter (only its last mark counts): the instructions (the same on every look) first,
                // then the request (the same on every look of a task), the mark right after them, then what changes
                // (the steps so far, the screen), the screenshot last.
                var parts: [[String: Any]]
                if let stable = split.stable {
                    parts = [["type": "text", "text": system], ["type": "text", "text": stable, "cache_control": mark],
                             ["type": "text", "text": split.changing]]
                } else {
                    parts = [["type": "text", "text": system, "cache_control": mark], ["type": "text", "text": user]]
                }
                if let screenshot { parts.append(screenshot) }
                messages = [["role": "user", "content": parts]]
            } else if let stable = split.stable, marksCache(system, for: model) {
                // Marked instructions, then the request marked too: only the steps, the screen and the screenshot are new.
                var parts: [[String: Any]] = [["type": "text", "text": stable, "cache_control": mark],
                                              ["type": "text", "text": split.changing]]
                if let screenshot { parts.append(screenshot) }
                messages = [["role": "system", "content": cachedSystem(system, for: model)], ["role": "user", "content": parts]]
            } else {
                messages = [["role": "system", "content": cachedSystem(system, for: model)], ["role": "user", "content": userContent]]
            }
            var body: [String: Any] = [
                "model": model.id,
                "messages": messages,
                "max_tokens": maxTokens,
                "provider": LocalBackend.privacy,
                "reasoning": ["effort": effort ?? reasoningEffort(for: model, careful: careful)],
                "usage": ["include": true],
                // One routing session per launch: OpenRouter keeps sending the looks to the same host, whose
                // cache already holds the instructions (a quarter of the price), from the first look on.
                "session_id": routingSession
            ]
            if model.id.hasPrefix("openai/"), let strictSchema {
                // OpenAI's strict mode: the reply must match the format exactly.
                body["response_format"] = ["type": "json_schema",
                                           "json_schema": ["name": schemaName, "strict": true, "schema": strictSchema]]
            } else if ModelCatalog.openRouterOnly.contains(model.id) {
                // Gemini 4 now and then thought and wrote no answer at all (21 Dec: "only thought, and sent no
                // plan"). Asked for JSON it has to write its answer out. A plain JSON object, no schema: Gemini
                // rejects loosely defined schemas.
                body["response_format"] = ["type": "json_object"]
            } else if !model.id.hasPrefix("google/") {
                // Gemini rejects loosely defined formats, so it gets plain JSON instructions only.
                body["response_format"] = ["type": "json_schema",
                                           "json_schema": ["name": schemaName, "strict": false, "schema": schema]]
            }
            if model.acceptsTemperature { body["temperature"] = 0 }
            if stream { body["stream"] = true }
            var request = try LocalBackend.openRouterRequest(path: "chat/completions", json: body, key: LocalBackend.key(.openrouter))
            if stream { request.timeoutInterval = LocalBackend.streamTimeout }
            return request
        case .anthropic:
            let userContent: Any
            let picture: [String: Any]? = image.map {
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
            }
            if let stable = split.stable {
                // The request (the same on every look of a task) marked after the instructions, then what changes, the
                // screenshot last: before the mark, nothing may change between looks.
                var parts: [[String: Any]] = [["type": "text", "text": stable, "cache_control": ["type": "ephemeral"]],
                                              ["type": "text", "text": split.changing]]
                if let picture { parts.append(picture) }
                userContent = parts
            } else if let picture {
                userContent = [picture, ["type": "text", "text": user]] as [[String: Any]]
            } else {
                userContent = user
            }
            var messages: [[String: Any]] = [["role": "user", "content": userContent]]
            if prefills(model) { messages.append(["role": "assistant", "content": "{"]) }
            var body: [String: Any] = [
                "model": model.id,
                // Haiku 5.5 / Sonnet 5.5 may think first: thinking counts toward the limit, so give twice the room.
                "max_tokens": model.acceptsTemperature ? maxTokens : maxTokens * 2,
                // The instructions are the same on every look: cached, they cost a tenth after the first.
                "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]] as [[String: Any]],
                "messages": messages
            ]
            if model.acceptsTemperature {
                body["temperature"] = 0
            } else {
                // Always a level: Sonnet 5.5 thinks at "high" when none is sent, billed as output (a plan needs less, and
                // a routine look, same screen and the last part went fine, less still: faster).
                body["output_config"] = ["effort": effort == "none" ? "low" : effort ?? (careful ? "medium" : "low")]
                if effort == "none" {
                    // Thinking off: Haiku 5.5 takes "disabled"; Sonnet 5.5 refuses it and takes "between_tools". Sonnet
                    // 5.6 takes neither (`mustThink`: it never gets "none" here).
                    body["thinking"] = ["type": model.id == ModelCatalog.sonnet55.id ? "between_tools" : "disabled"]
                }
            }
            if Self.fallsBackOnRefusal(model) { body["fallbacks"] = "default" }
            if stream { body["stream"] = true }
            var request = try LocalBackend.anthropicRequest(body: body, key: LocalBackend.key(.anthropic), stream: stream)
            if Self.fallsBackOnRefusal(model) { request.setValue(Self.refusalFallbackBeta, forHTTPHeaderField: "anthropic-beta") }
            return request
        }
    }

    /// OpenRouter thinking level: "low", and for a routine look on OpenAI models (which
    /// have a lower level) "minimal": the plan comes back sooner.
    static func reasoningEffort(for model: ModelChoice, careful: Bool) -> String {
        guard !careful, model.id.hasPrefix("openai/") else { return "low" }
        if mustThink.contains(model.id) { return "low" }
        return [ModelCatalog.gpt61Terra.id, ModelCatalog.gpt6Luna.id].contains(model.id) ? "none" : "minimal"
    }

    /// OpenAI models (GPT-6.2 and 6.1 Sol, Terra, GPT-6 Luna) go straight to OpenAI with the OpenAI key saved in
    /// Settings → Developer, when there is one, instead of through OpenRouter.
    static func viaOpenAI(_ model: ModelChoice) -> Bool {
        model.provider == .openrouter && model.id.hasPrefix("openai/") && !(DeveloperKeychain.read(.openai) ?? "").isEmpty
    }

    /// Google models (Gemini 3.8 Flash, 3.5 Flash Lite) go straight to Google with the Gemini key saved in
    /// Settings → Developer, when there is one, instead of through OpenRouter. While tasks are Gemini only
    /// (`AgentSize.geminiOnly`), always: with no Gemini key the call fails saying so, never OpenRouter.
    static func viaGemini(_ model: ModelChoice) -> Bool {
        model.provider == .openrouter && model.id.hasPrefix("google/") && !ModelCatalog.openRouterOnly.contains(model.id)
            && (AgentSize.geminiOnly
                || !(DeveloperKeychain.read(.google) ?? "").isEmpty || GoogleVertex.isOn)
    }

    /// A Google model while a Vertex key is saved: Google's own request format at Vertex AI, on that key.
    /// Never Gemini 4 Neon and Hydrogen: they go through OpenRouter (`ModelCatalog.openRouterOnly`).
    static func viaVertex(_ model: ModelChoice) -> Bool {
        viaGemini(model) && GoogleVertex.isOn
    }

    static func providerName(_ model: ModelChoice) -> String {
        model.provider == .anthropic ? "Anthropic" : viaOpenAI(model) ? "OpenAI"
            : viaVertex(model) ? "Vertex" : viaGemini(model) ? "Gemini" : "OpenRouter"
    }

    static func keySlot(_ model: ModelChoice) -> DeveloperKeySlot {
        viaOpenAI(model) ? .openai : viaVertex(model) ? .vertex : viaGemini(model) ? .google : model.provider.keySlot
    }

    /// Google's OpenAI-style door: the same chat format, with the Gemini key.
    static let geminiChatURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!

    /// The model's name at Google: "google/gemini-3.8-flash" is "gemini-3.8-flash".
    static func geminiModelID(_ model: ModelChoice) -> String {
        model.id.hasPrefix("google/") ? String(model.id.dropFirst("google/".count)) : model.id
    }

    /// A Gemini planning call on the Gemini key. No response format (Gemini refuses loosely defined
    /// ones, as on OpenRouter): the instructions ask for JSON and the reply is read forgivingly.
    static func geminiRequest(model: ModelChoice, system: String, user: String, maxTokens: Int, image: Data?,
                              effort: String, stream: Bool) throws -> URLRequest {
        let userContent: Any
        if let image {
            userContent = [["type": "text", "text": user],
                           ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]]
                as [[String: Any]]
        } else {
            userContent = user
        }
        var body: [String: Any] = [
            "model": geminiModelID(model),
            "messages": [["role": "system", "content": system], ["role": "user", "content": userContent]],
            "max_tokens": maxTokens,
            "reasoning_effort": Self.effort(effort, for: model)
        ]
        if stream { body["stream"] = true }
        var request = URLRequest(url: geminiChatURL)
        request.httpMethod = "POST"
        request.timeoutInterval = stream ? LocalBackend.streamTimeout : LocalBackend.timeout
        request.setValue("Bearer " + (try LocalBackend.key(.google)), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static let openAIChatURL = URL(string: "https://api.openai.com/v1/chat/completions")!

    /// The model's name at OpenAI: "openai/gpt-6.2-sol" is "gpt-6.2-sol".
    static func openAIModelID(_ model: ModelChoice) -> String {
        model.id.hasPrefix("openai/") ? String(model.id.dropFirst("openai/".count)) : model.id
    }

    /// The cost log's model column: which key paid, so a call on the OpenAI key is told from OpenRouter.
    static func loggedModel(_ model: ModelChoice) -> String {
        viaOpenAI(model) ? model.id + " (OpenAI key)" : viaVertex(model) ? model.id + " (Vertex)"
            : viaGemini(model) ? model.id + " (Gemini key)" : model.id
    }

    /// The same request in OpenAI's own Chat Completions form: the model without "openai/",
    /// `max_completion_tokens`, `reasoning_effort`, and the usage in the last streamed chunk.
    static func openAIRequest(model: ModelChoice, system: String, user: String, stable: String? = nil, changing: String = "",
                              schema: [String: Any], schemaName: String,
                              strictSchema: [String: Any]?, maxTokens: Int, image: Data?, effort: String,
                              stream: Bool) throws -> URLRequest {
        let explicit = explicitOpenAICache(model) && marksCache(system, for: model)
        let marks = explicit && openAIMarks
        let screenshot: [String: Any]? = image.map {
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + $0.base64EncodedString(), "detail": "high"]]
        }
        let breakpoint: [String: Any] = ["mode": "explicit"]
        let userContent: Any
        let systemContent: Any
        if marks {
            // 22 Dec: on its own, OpenAI wrote the whole prompt (screenshot and all) at 1.25x on every look and read
            // nothing back: a write is only reused when everything up to it is the same. Marked by hand: the
            // instructions (the same on every look of every task), then the request (the same on every look of a
            // task); what changes after the last mark is plain input, never written.
            systemContent = [["type": "text", "text": system, "prompt_cache_breakpoint": breakpoint]] as [[String: Any]]
            var parts: [[String: Any]]
            if let stable {
                parts = [["type": "text", "text": stable, "prompt_cache_breakpoint": breakpoint], ["type": "text", "text": changing]]
            } else {
                parts = [["type": "text", "text": user]]
            }
            if let screenshot { parts.append(screenshot) }
            userContent = parts
        } else {
            systemContent = system
            if let screenshot {
                userContent = [["type": "text", "text": user], screenshot] as [[String: Any]]
            } else {
                userContent = user
            }
        }
        // Worked out apart: in the body's literal, the choice was too much for the type checker (22 Dec).
        let responseFormat: [String: Any]
        if openAIPlainJSON(model, system: system, user: user) {
            responseFormat = ["type": "json_object"]
        } else if let strictSchema {
            let format: [String: Any] = ["name": schemaName, "strict": true, "schema": strictSchema]
            responseFormat = ["type": "json_schema", "json_schema": format]
        } else {
            let format: [String: Any] = ["name": schemaName, "strict": false, "schema": schema]
            responseFormat = ["type": "json_schema", "json_schema": format]
        }
        var body: [String: Any] = [
            "model": openAIModelID(model),
            "messages": [["role": "system", "content": systemContent], ["role": "user", "content": userContent]],
            "max_completion_tokens": maxTokens,
            "reasoning_effort": Self.effort(effort, for: model),
            // OpenAI caches the same start of a prompt by itself (no mark); the key sends the looks to where it is.
            "prompt_cache_key": openAICacheKey(system),
            "response_format": responseFormat
        ]
        if explicit { body["prompt_cache_options"] = explicitCacheOptions }
        if stream {
            body["stream"] = true
            body["stream_options"] = ["include_usage": true]
        }
        var request = URLRequest(url: openAIChatURL)
        request.httpMethod = "POST"
        request.timeoutInterval = stream ? LocalBackend.streamTimeout : LocalBackend.timeout
        request.setValue("Bearer " + (try LocalBackend.key(.openai)), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Models that can't turn thinking off, "low" the least: GPT-6.2 and 6.1 Sol (OpenRouter lists their reasoning as
    /// mandatory) and Sonnet 5.6 (it refuses "disabled" and "between_tools").
    static let mustThink: Set<String> = [ModelCatalog.gpt61Sol.id, ModelCatalog.gpt62Sol.id, ModelCatalog.sonnet56.id]
    /// Sonnet 5.6 can decline a request (a safety check, `stop_reason` "refusal"): with `fallbacks: "default"` Anthropic
    /// runs the same request on the model it names for that kind of decline (Sonnet 5.5) and returns that answer, in
    /// the same call. Busy, overloaded and failed calls are not retried this way: those go to the help's backup.
    static func fallsBackOnRefusal(_ model: ModelChoice) -> Bool { model.id == ModelCatalog.sonnet56.id }
    static let refusalFallbackBeta = "server-side-fallback-2026-07-01"

    /// Thinking levels, least first.
    static let effortOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// The higher of two levels.
    static func higher(_ first: String, _ second: String) -> String {
        (effortOrder.firstIndex(of: first) ?? 0) >= (effortOrder.firstIndex(of: second) ?? 0) ? first : second
    }

    /// `effort`, but never below what the model thinks at on a usual look (21–23 Dec: once unstuck, Terra on medium
    /// tasks went down to "low", below its usual "medium").
    static func atLeastUsual(_ effort: String, for model: ModelChoice?) -> String {
        guard let model else { return effort }
        return higher(effort, Self.effort("none", for: model))
    }

    /// Gemini 3 models can't be sure to turn thinking off: "low" is the least sent to them.
    static let geminiThinks: Set<String> = [ModelCatalog.gemini38Flash.id, ModelCatalog.gemini35FlashLite.id,
                                            ModelCatalog.gemini4Neon.id, ModelCatalog.gemini4Hydrogen.id,
                                            ModelCatalog.geminiHelium.id]

    /// The level sent for a model: "none" becomes "low" on a model that must think, and "medium" on
    /// GPT-6.1 Terra, GPT-6 Luna or Gemini 3.8 Flash when it is the medium-task model (Settings → Developer →
    /// Medium tasks). Gemini models think at least at "low".
    /// `careful`: a first look, or one after something went wrong; Gemini 3.8 Flash thinks less on the others.
    static func effort(_ effort: String, for model: ModelChoice, careful: Bool = true) -> String {
        guard effort == "none" else { return effort }
        if mustThink.contains(model.id) { return "low" }
        if model.id == ModelCatalog.gemini38Flash.id, AgentSize.mediumUsesGemini {
            return careful ? AgentSize.geminiThinking : AgentSize.geminiQuickThinking
        }
        if geminiThinks.contains(model.id) { return "low" }
        if model.id == ModelCatalog.gpt6Luna.id, AgentSize.mediumUsesLuna { return AgentSize.lunaThinking }
        if model.id == ModelCatalog.gpt61Terra.id, AgentSize.mediumUsesTerra { return AgentSize.terraThinking }
        return effort
    }

    /// "no thinking" / "low thinking": what the card and the notch show.
    static func thinkingLabel(_ effort: String, for model: ModelChoice) -> String {
        let sent = Self.effort(effort, for: model)
        return sent == "none" ? "no thinking" : sent + " thinking"
    }

    /// Every model through OpenRouter gets its instructions marked for the cache (`marksCache`).
    /// A random id, the same for every planner call while the app runs (no user data in it).
    static let routingSession = UUID().uuidString

    static func cachedSystem(_ system: String, for model: ModelChoice) -> Any {
        guard marksCache(system, for: model) else { return system }
        return [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]] as [[String: Any]]
    }

    /// The instructions are the same on every look, so they are marked for the cache on EVERY model, by default.
    /// Models change over time and will be chosen on the server, so no list of models decides it here: a provider
    /// that reads the mark caches them (Claude: a tenth of the price after the first); one that caches by itself
    /// (Gemini 4) or not at all just ignores it. A provider that refuses the mark (http 400) is asked again without
    /// it once, and that model then goes unmarked while the app runs.
    static func marksCache(_ system: String, for model: ModelChoice) -> Bool {
        !explicitCacheRefused.contains(model.id)
    }

    /// Gemini through OpenRouter: never a cache read or write with the mark on the instructions as a system message
    /// (22 Dec: 0 of 40 Gemini Helium looks, every one marked, the same instructions, one host). OpenRouter caches Gemini
    /// from marks in message content: there the instructions go first in the user message, marked.
    static func marksInUserMessage(_ model: ModelChoice) -> Bool {
        model.provider == .openrouter && ModelCatalog.openRouterOnly.contains(model.id)
    }

    /// In a user message, between what is the same on every look of a task (the request, the date) and what changes
    /// (the steps so far, the screen): the cache mark goes there. Never sent: `request` takes it out.
    static let changingPartStarts = "\u{1E}"

    static func splitAtChangingPart(_ user: String) -> (stable: String?, changing: String, whole: String) {
        guard let range = user.range(of: changingPartStarts) else { return (nil, user, user) }
        let stable = String(user[..<range.lowerBound])
        let changing = String(user[range.upperBound...]).replacingOccurrences(of: changingPartStarts, with: "")
        return stable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (nil, changing, changing) : (stable, changing, stable + changing)
    }

    /// The same key for the same instructions (a hash, never their text): OpenAI sends requests with one key to the
    /// machine that already holds that start of the prompt.
    static func openAICacheKey(_ system: String) -> String { "bibbles-" + stableHash(system) }

    /// GPT-6 models on OpenAI's own door: caching by hand ("explicit"). Left alone they write the whole prompt at 1.25x
    /// the input price, and it's never read back when its end changes (OpenAI's prompt caching guide). By hand, only
    /// the marked start is written, what follows is plain input, never written. Older models: no such mode.
    static func explicitOpenAICache(_ model: ModelChoice) -> Bool {
        viaOpenAI(model) && model.id.hasPrefix("openai/gpt-6")
    }

    static let explicitCacheOptions: [String: Any] = ["mode": "explicit"]

    /// Marks on GPT-6 (the instructions, the request). 22 Dec: 23 GPT-6.1 Terra looks with them each wrote the same
    /// 6.6k tokens at 1.25x and read none back; the cache test then showed why: with any JSON schema (strict or not)
    /// OpenAI never reads its cache, not even a whole repeat; with plain JSON it reads the marked start. So marked
    /// requests ask for plain JSON (`openAIPlainJSON`). Off: no mark, nothing written, plain input.
    static var openAIMarks = true

    /// GPT-6, marked: plain JSON instead of the schema, so the cache is read back. The instructions describe the format
    /// (as for Gemini, which has no schema either), and a plan that can't be used is asked for again. OpenAI's JSON mode
    /// needs the word JSON in the messages: without it, the schema stays.
    static func openAIPlainJSON(_ model: ModelChoice, system: String, user: String) -> Bool {
        explicitOpenAICache(model) && marksCache(system, for: model) && openAIMarks
            && (system.range(of: "json", options: .caseInsensitive) != nil || user.range(of: "json", options: .caseInsensitive) != nil)
    }

    /// Where the cache mark went, for the log.
    static func markPlace(_ model: ModelChoice, system: String, user: String) -> String {
        let request = splitAtChangingPart(user).stable != nil
        if explicitOpenAICache(model) {
            guard marksCache(system, for: model) else { return "auto+key" }
            guard openAIMarks else { return "explicit:none" }
            return request ? "explicit:system+request" : "explicit:system"
        }
        if viaOpenAI(model) { return "auto+key" }
        if model.provider == .anthropic { return request ? "system+request" : "system" }
        guard marksCache(system, for: model) else { return "none" }
        if marksInUserMessage(model) { return request ? "request" : "user" }
        return request ? "system+request" : "system"
    }

    /// Models whose provider refused the cache mark (http 400) and then answered without it: unmarked while the
    /// app runs.
    static var explicitCacheRefused: Set<String> = []

    /// Why the instructions are or aren't read from the cache (22 Dec: 0 of 7 Gemini looks read them, every look on
    /// the same host): whether the mark went out, which host answered, whether the instructions were the same as
    /// the last look's, and every cache number the provider gave. Never the text itself: a short hash of it.
    /// Writes are logged with reads: a write can cost more than the input (1.25x), so reads alone can't tell a cache
    /// that saves from one that quietly costs more. `cacheUse` sums it up per look.
    static func logCache(model: ModelChoice, system: String, user: String = "", host: String?, fields: [String: Double],
                         streamed: Bool, category: String = "planner") {
        var fields = fields
        // Google's own door reports its cache in another shape (and caches by itself).
        guard !viaGemini(model), !viaVertex(model) else { return }
        let hash = stableHash(system)
        let marked = viaOpenAI(model) ? explicitOpenAICache(model) && marksCache(system, for: model) && openAIMarks
            : model.provider == .anthropic || marksCache(system, for: model)
        let read = fields["cached_tokens"] ?? fields["cache_read_input_tokens"] ?? 0
        let wrote = fields["cache_write_tokens"] ?? fields["cache_creation_input_tokens"] ?? 0
        let use = read > 0 && wrote > 0 ? "readAndWrote" : read > 0 ? "read" : wrote > 0 ? "wrote" : "none"
        let door = viaOpenAI(model) ? "openai" : model.provider == .anthropic ? "anthropic" : "openrouter"
        if viaOpenAI(model), category == "planner" {
            // A JSON schema stops OpenAI reading its cache (22 Dec, the cache test): which one this look sent.
            fields["plainJSON"] = openAIPlainJSON(model, system: system, user: user) ? 1 : 0
        }
        var entry: [String: Any] = ["event": "cache", "model": model.id, "marked": marked, "door": door,
                                    "markIn": markPlace(model, system: system, user: user), "cacheUse": use,
                                    "refused": explicitCacheRefused.contains(model.id),
                                    "host": (host ?? "?").replacingOccurrences(of: " ", with: "_"),
                                    "system": hash,
                                    "systemChars": system.count, "streamed": streamed]
        for (key, value) in fields {
            if value == value.rounded(), abs(value) < 1e12 { entry[key] = Int(value) } else { entry[key] = value }
        }
        let key = category + " " + model.id
        entry["sameSystem"] = lastSystemHash[key] == hash
        lastSystemHash[key] = hash
        Diagnostics.log(category, entry)
    }

    /// The last instructions sent to each model (as a hash): a change between looks empties any cache.
    static var lastSystemHash: [String: String] = [:]

    /// FNV-1a: the same text gives the same short hash on every run.
    static func stableHash(_ text: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return String(hash, radix: 16)
    }

    /// A 400 on a marked request may be the mark itself: tried once without it. When that works, the model goes
    /// unmarked from then on; when it fails too, the mark wasn't the problem (and stays).
    static func withoutCacheMarkOn400<T>(model: ModelChoice, system: String, error: Error,
                                         again: () async throws -> T) async throws -> T {
        // The OpenRouter request carries the mark, and OpenAI's own door for GPT-6 (caching by hand); Google's own door
        // has no such field.
        let carriesMark = viaOpenAI(model) ? explicitOpenAICache(model) : model.provider == .openrouter && !viaGemini(model)
        guard case LocalBackendError.provider(name: _, status: 400, problem: _) = error, carriesMark,
              marksCache(system, for: model) else { throw error }
        explicitCacheRefused.insert(model.id)
        do {
            let result = try await again()
            Diagnostics.log("planner", ["event": "cacheMarkRefused", "model": model.id])
            return result
        } catch {
            explicitCacheRefused.remove(model.id)
            throw error
        }
    }

    enum PlannerTimeout: Error { case timedOut }

    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw PlannerTimeout.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw PlannerTimeout.timedOut }
            return first
        }
    }
}

// MARK: - Developer log (no file names, no user text)

/// One agent run for the developer Tool Gate log.
struct AgentLogEntry: Equatable {
    var date = Date()
    var route = "agent_files"
    /// keyword / router
    var layer = "keyword"
    var plannerModel = "—"
    var filesScanned = 0
    var stepsPlanned = 0
    var stepsValid = 0
    var stepsDropped = 0
    var planMilliseconds: Int?
    var executeMilliseconds: Int?
    var stopped = false
    var undone = false
    var estimatedCost: Double?
}

@MainActor
final class AgentLog {
    static let shared = AgentLog()
    private(set) var entries: [AgentLogEntry] = []

    /// Records only while "Record Tool Gate Log" is on, like the Tool Gate log.
    func record(_ entry: AgentLogEntry) {
        guard ToolGateLog.shared.isRecording else { return }
        entries.append(entry)
        if entries.count > 50 { entries.removeFirst(entries.count - 50) }
    }

    func markUndone(at date: Date) {
        guard let index = entries.lastIndex(where: { $0.date == date }) else { return }
        entries[index].undone = true
    }

    func clear() { entries.removeAll() }

    func table() -> String {
        func value(_ number: Int?) -> String { number.map(String.init) ?? "—" }
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        var lines = ["| # | time | route | layer | planner model | files scanned | steps planned | valid | dropped | plan ms | execute ms | stopped | undone | est. cost |",
                     "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for (index, entry) in entries.enumerated() {
            lines.append("| \(index + 1) | \(time.string(from: entry.date)) | \(entry.route) | \(entry.layer) | \(entry.plannerModel) | "
                         + "\(entry.filesScanned) | \(entry.stepsPlanned) | \(entry.stepsValid) | \(entry.stepsDropped) | "
                         + "\(value(entry.planMilliseconds)) | \(value(entry.executeMilliseconds)) | \(entry.stopped ? "yes" : "no") | "
                         + "\(entry.undone ? "yes" : "no") | \(ModelCatalog.formatted(entry.estimatedCost)) |")
        }
        return lines.joined(separator: "\n")
    }
}
/// Settings → Developer → Test OpenAI cache: does OpenAI read a written cache back? (22 Dec: GPT-6 looks marked by hand
/// wrote the same ~6.6k tokens, give or take a few, on every look and read none; this test, with text only, read the
/// marked start back on both doors.) The same made-up text (never the user's), marked like a screen look, three calls
/// a way: the first writes, the second is the same request, the third changes only what comes after the marks (a read
/// there means the marked start is reused). Each way adds one thing a screen look has: a screenshot after the marks
/// (a made-up picture, one colour per look), the screenshot in a message of its own, the screen plan's JSON format.
/// About 3k tokens a call.
enum OpenAICacheProbe {
    struct Call: Equatable {
        let way: String
        let number: Int
        let read: Int
        let wrote: Int
        let problem: String?
    }

    /// text: as before; picture: a screenshot after the marks; pictureApart: the screenshot in its own message, last;
    /// format: the screen plan's strict JSON format; formatLoose: the same format, not strict; jsonObject: JSON, no format.
    /// 22 Dec: text, picture and pictureApart read the marked start; format never read, not even a whole repeat.
    static let ways = ["text", "format", "formatLoose", "jsonObject"]

    static func asksForJSON(_ way: String) -> Bool { ["format", "formatLoose", "jsonObject"].contains(way) }
    static let lines = 160

    static func instructions(_ run: String, way: String) -> String {
        "Cache test \(run) (\(way)). " + (asksForJSON(way) ? "Answer in JSON." : "Answer with the single word ok.") + "\n"
            + (1...lines).map { "Line \($0): Bibbles is checking whether a written cache is read back on the next request." }
                .joined(separator: "\n")
    }

    static let request = "User request: <<<say ok>>>\n"

    static func tail(_ number: Int) -> String { number == 3 ? "Look 2: still say ok." : "Look 1: say ok." }

    static func body(way: String, model: ModelChoice, instructions: String, call number: Int, picture: Data?) -> [String: Any] {
        let mark: [String: Any] = ["mode": "explicit"]
        var user: [[String: Any]] = [["type": "text", "text": request, "prompt_cache_breakpoint": mark],
                                     ["type": "text", "text": tail(number)]]
        let image: [String: Any]? = picture.map {
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + $0.base64EncodedString(), "detail": "high"]]
        }
        var messages: [[String: Any]] = [["role": "system", "content": [["type": "text", "text": instructions,
                                                                          "prompt_cache_breakpoint": mark]]]]
        if way == "picture", let image { user.append(image) }
        messages.append(["role": "user", "content": user])
        if way == "pictureApart", let image { messages.append(["role": "user", "content": [image]]) }
        var body: [String: Any] = ["model": AgentPlanner.openAIModelID(model), "messages": messages,
                                   "max_completion_tokens": asksForJSON(way) ? 2_000 : 400, "reasoning_effort": "low",
                                   "prompt_cache_options": AgentPlanner.explicitCacheOptions,
                                   "prompt_cache_key": AgentPlanner.openAICacheKey(instructions)]
        switch way {
        case "format":
            body["response_format"] = ["type": "json_schema",
                                       "json_schema": ["name": "screen_plan", "strict": true, "schema": ScreenPlanParser.strictSchema]]
        case "formatLoose":
            // What the planner sends a model with no strict format: the loose schema, not strict.
            body["response_format"] = ["type": "json_schema",
                                       "json_schema": ["name": "screen_plan", "strict": false, "schema": ScreenPlanParser.schema]]
        case "jsonObject":
            body["response_format"] = ["type": "json_object"]
        default:
            break
        }
        return body
    }

    /// A made-up picture the size of a small screenshot: one colour for looks 1 and 2, another for look 3.
    static func picture(look: Int) -> Data? {
        #if canImport(ImageIO)
        let width = 1_024, height = 640
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(look == 3 ? CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
                                       : CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 100 * look, y: 200, width: 300, height: 120))
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality as String: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
        #else
        return nil
        #endif
    }

    /// The GPT-6 model the screen agent uses (the medium model, or the help's), else GPT-6 Luna (the cheapest).
    static func model() -> ModelChoice? {
        [AgentSize.medium.model, AgentHelp.model, AgentHelp.backup, ModelCatalog.gpt6Luna].first(where: AgentPlanner.explicitOpenAICache)
    }

    static func run(session: URLSession = .shared) async -> (summary: String, failed: Bool) {
        guard let model = model() else { return ("Test OpenAI cache needs the OpenAI key saved above.", true) }
        let run = String(UUID().uuidString.prefix(8))
        var calls: [Call] = []
        for way in ways {
            let text = instructions(run, way: way)
            for number in 1...3 {
                if number > 1 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                let picture = way.hasPrefix("picture") ? Self.picture(look: number) : nil
                calls.append(await call(way: way, number: number, model: model, instructions: text, picture: picture,
                                        session: session))
            }
        }
        return (summary(calls, model: model), calls.contains { $0.problem != nil })
    }

    static func call(way: String, number: Int, model: ModelChoice, instructions: String, picture: Data?,
                     session: URLSession) async -> Call {
        let started = Date()
        do {
            if way.hasPrefix("picture"), picture == nil { throw LocalBackendError.invalidResponse("no test picture") }
            var request = URLRequest(url: AgentPlanner.openAIChatURL)
            request.httpMethod = "POST"
            request.timeoutInterval = LocalBackend.timeout
            request.setValue("Bearer " + (try LocalBackend.key(.openai)), forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body(way: way, model: model, instructions: instructions,
                                                                                call: number, picture: picture))
            let data = try await LocalBackend.send(request, provider: "OpenAI", slot: .openai, session: session)
            let fields = ChatStreamParser.cacheFields(inReply: data)
            let usage = LocalCostLog.usage(in: data)
            LocalCostLog.shared.record(LocalCostLog.Entry(
                date: Date(), feature: "cache test \(way) \(number)", model: AgentPlanner.loggedModel(model),
                inputTokens: usage.input, outputTokens: usage.output,
                cost: AgentPlanner.openAICost(model, input: usage.input, output: usage.output, fields: fields),
                milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
            let found = Call(way: way, number: number, read: Int(fields["cached_tokens"] ?? 0),
                             wrote: Int(fields["cache_write_tokens"] ?? 0), problem: nil)
            log(found, model: model, input: usage.input)
            return found
        } catch {
            let found = Call(way: way, number: number, read: 0, wrote: 0, problem: String(error.localizedDescription.prefix(120)))
            log(found, model: model, input: nil)
            return found
        }
    }

    private static func log(_ call: Call, model: ModelChoice, input: Int?) {
        var entry: [String: Any] = ["event": "cacheTest", "way": call.way, "call": call.number, "model": model.id,
                                    "cached_tokens": call.read, "cache_write_tokens": call.wrote, "input": input ?? -1]
        // The provider's own words about its own fields (never the user's): which field it refused.
        if let problem = call.problem { entry["problem"] = problem.replacingOccurrences(of: " ", with: "_") }
        Diagnostics.log("planner", entry)
    }

    static func summary(_ calls: [Call], model: ModelChoice) -> String {
        func way(_ name: String) -> String {
            let mine = calls.filter { $0.way == name }
            if let problem = mine.first(where: { $0.problem != nil })?.problem { return "\(name): failed (\(problem))" }
            let parts = mine.map { "\($0.number) read \($0.read)/wrote \($0.wrote)" }.joined(separator: ", ")
            let same = mine.first { $0.number == 2 }?.read ?? 0
            let changed = mine.first { $0.number == 3 }?.read ?? 0
            let verdict = changed > 0 ? "reads the marked start" : same > 0 ? "reads only a whole repeat" : "never reads"
            return "\(name): \(verdict) (\(parts))"
        }
        var seen = ways.filter { name in calls.contains { $0.way == name } }
        for call in calls where !seen.contains(call.way) { seen.append(call.way) }
        return "OpenAI cache, \(AgentPlanner.loggedModel(model)): " + seen.map(way).joined(separator: " · ")
    }
}

#endif

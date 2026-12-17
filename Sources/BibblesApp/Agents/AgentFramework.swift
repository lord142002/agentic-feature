#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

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

    static let screenLiveKey = "bibbles.dev.agents.screen.live"
    static let googleScreenKey = "bibbles.dev.agents.screen.google"
    static var screenLive: Bool {
        get { UserDefaults.standard.bool(forKey: screenLiveKey) }
        set { UserDefaults.standard.set(newValue, forKey: screenLiveKey) }
    }

    static let browserReadingKey = "bibbles.dev.agents.browserReading"
    static var browserReading: Bool { UserDefaults.standard.bool(forKey: browserReadingKey) }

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
        get { askBeforeStartTestOverride ?? (UserDefaults.standard.object(forKey: askBeforeStartKey) as? Bool ?? true) }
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
        case .planFailed(let detail): return "Bibbles couldn’t make a plan (\(detail)). No actions were sent for this plan."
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
        let allowedKeys: Set<String>
        switch action {
        case .createFolder: allowedKeys = ["action", "path"]
        case .move, .rename: allowedKeys = ["action", "match", "to"]
        case .trash: allowedKeys = ["action", "match"]
        }
        if let unknown = object.keys.sorted().first(where: { !allowedKeys.contains($0) }) {
            return fail("unexpected step field “" + String(unknown.prefix(30)) + "”")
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
            step.match.olderThanDays = number(matchObject["older_than_days"]).flatMap(Int.init(exactly:))
            step.match.newerThanDays = number(matchObject["newer_than_days"]).flatMap(Int.init(exactly:))
            step.match.minSize = size(matchObject["min_size"])
            step.match.maxSize = size(matchObject["max_size"])

            let numericFields = [("older_than_days", step.match.olderThanDays.map(Int64.init)),
                                 ("newer_than_days", step.match.newerThanDays.map(Int64.init)),
                                 ("min_size", step.match.minSize), ("max_size", step.match.maxSize)]
            if let invalid = numericFields.first(where: { field, value in
                matchObject[field] != nil && (value == nil || Int64(0) > (value ?? 0))
            }) { return fail("invalid “" + invalid.0 + "” filter") }
            let textFields = [("name_starts", step.match.nameStarts), ("name_contains", step.match.nameContains)]
            if let invalid = textFields.first(where: { matchObject[$0.0] != nil && $0.1 == nil }) {
                return fail("invalid “" + invalid.0 + "” filter")
            }
            for (field, normalized) in [("ext", step.match.ext), ("kind", step.match.kind)] {
                guard let raw = matchObject[field] else { continue }
                if normalized.isEmpty || (raw as? [Any]).map({ $0.count != normalized.count }) == true {
                    return fail("invalid “" + field + "” filter")
                }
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
        if let bytes = number(value) { return bytes >= 0 ? Int64(exactly: bytes) : nil }
        guard let text = (value as? String)?.lowercased().replacingOccurrences(of: " ", with: "") else { return nil }
        let units: [(String, Double)] = [("gb", 1_000_000_000), ("mb", 1_000_000), ("kb", 1_000), ("b", 1)]
        for (unit, scale) in units where text.hasSuffix(unit) {
            guard let amount = Double(text.dropLast(unit.count)), amount >= 0 else { return nil }
            return Int64(exactly: (amount * scale).rounded(.down))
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

/// Binds the allowed roots to their filesystem identities. Resolve through
/// an existing parent so a new destination under a link is checked too.
struct FilesOperationScope: Equatable {
    struct Root: Equatable {
        let url: URL
        let resolved: URL
        let identity: RenameCheckpoint.Identity
    }

    let roots: [Root]

    init(roots: [URL] = []) {
        var seen: Set<String> = []
        self.roots = roots.compactMap { root in
            let url = root.standardizedFileURL
            guard seen.insert(url.path).inserted, let identity = RenameCheckpoint.Identity.read(url) else { return nil }
            return Root(url: url, resolved: url.resolvingSymlinksInPath().standardizedFileURL, identity: identity)
        }
    }

    func contains(_ url: URL) -> Bool { resolvedPath(for: url) != nil }

    func resolvedPath(for url: URL) -> String? {
        let candidate = url.standardizedFileURL
        for root in roots {
            guard candidate.path != root.url.path,
                  FilesPathSafety.isInside(candidate, root: root.url),
                  RenameCheckpoint.Identity.read(root.url) == root.identity else { continue }
            var existing = candidate
            var missing: [String] = []
            while RenameCheckpoint.Identity.read(existing) == nil, existing.path != root.url.path {
                missing.append(existing.lastPathComponent)
                existing = existing.deletingLastPathComponent().standardizedFileURL
            }
            guard FileManager.default.fileExists(atPath: existing.path) else { continue }
            let resolved = existing.resolvingSymlinksInPath().standardizedFileURL
            guard FilesPathSafety.isInside(resolved, root: root.resolved) else { continue }
            return missing.reversed().reduce(resolved) { $0.appendingPathComponent($1) }.path
        }
        return nil
    }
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
    let scope: FilesOperationScope
    private(set) var identities: [URL: RenameCheckpoint.Identity] = [:]

    init(createdAt: Date = Date(), scope: FilesOperationScope = FilesOperationScope()) {
        self.createdAt = createdAt
        self.scope = scope
    }

    mutating func append(_ entry: Entry, current: URL) {
        guard let identity = RenameCheckpoint.Identity.read(current) else { return }
        entries.append(entry)
        identities[current] = identity
    }

    func matches(_ current: URL) -> Bool {
        guard let identity = identities[current] else { return false }
        return RenameCheckpoint.Identity.read(current) == identity
    }

    var isEmpty: Bool { entries.isEmpty }

    func isAvailable(at date: Date = Date()) -> Bool {
        !entries.isEmpty && (0..<Self.lifetime).contains(date.timeIntervalSince(createdAt))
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
    func run(_ preview: FilesAgentPreview, progress: (Int, Int, AgentOperation) -> Void = { _, _, _ in }) -> AgentResult {
        let started = Date()
        let operations = preview.operations
        var result = AgentResult(total: operations.count, undo: UndoLog(createdAt: started, scope: preview.scope))
        for operation in operations {
            if isStopRequested { result.stopped = true; break }
            if Date().timeIntervalSince(started) > maxDuration { result.timedOut = true; break }
            do {
                try perform(operation, preview: preview, into: &result)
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

    private enum ChangedPath: LocalizedError {
        case invalidated
        var errorDescription: String? { "a file or folder changed after preview" }
    }

    private func perform(_ operation: AgentOperation, preview: FilesAgentPreview, into result: inout AgentResult) throws {
        func verifySource(_ url: URL) throws {
            guard preview.scope.contains(url), let expected = preview.sourceIdentities[url],
                  RenameCheckpoint.Identity.read(url) == expected else { throw ChangedPath.invalidated }
        }

        switch operation {
        case .createFolder(let url):
            guard preview.destinationMatches(url) else { throw ChangedPath.invalidated }
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }
                return
            }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
            result.undo.append(.createdFolder(url), current: url)
            result.foldersCreated += 1
        case .move(let from, let to), .rename(let from, let to):
            try verifySource(from)
            guard preview.destinationMatches(to) else { throw ChangedPath.invalidated }
            // Never overwrite: if something appeared there since the preview, use "name 2".
            let destination = Self.freeURL(for: to, fileManager: fileManager)
            guard preview.scope.contains(destination) else { throw ChangedPath.invalidated }
            try fileManager.moveItem(at: from, to: destination)
            result.undo.append(.moved(from: from, to: destination), current: destination)
            if case .rename = operation {
                result.renamed += 1
            } else {
                result.moved += 1
                result.destinationFolders.insert(destination.deletingLastPathComponent().standardizedFileURL)
            }
        case .trash(let url):
            try verifySource(url)
            var resulting: NSURL?
            try fileManager.trashItem(at: url, resultingItemURL: &resulting)
            if let trashURL = resulting as URL? { result.undo.append(.trashed(original: url, trashURL: trashURL), current: trashURL) }
            result.trashed += 1
        }
    }

    /// Puts everything back, newest first: moved and renamed items return,
    /// Trash items come back out, and folders the agent made are removed if
    /// they are empty.
    static func undo(_ log: UndoLog, fileManager: FileManager = .default) -> UndoOutcome {
        var outcome = UndoOutcome()
        guard log.isAvailable() else { return UndoOutcome(failed: log.entries.count) }
        for entry in log.entries.reversed() {
            do {
                switch entry {
                case .moved(let from, let to):
                    guard log.scope.contains(from), log.scope.contains(to), log.matches(to) else { throw ChangedPath.invalidated }
                    try fileManager.moveItem(at: to, to: freeURL(for: from, fileManager: fileManager))
                    outcome.restored += 1
                case .trashed(let original, let trashURL):
                    guard log.scope.contains(original), log.matches(trashURL) else { throw ChangedPath.invalidated }
                    try fileManager.moveItem(at: trashURL, to: freeURL(for: original, fileManager: fileManager))
                    outcome.restored += 1
                case .createdFolder(let url):
                    guard log.scope.contains(url), log.matches(url) else { throw ChangedPath.invalidated }
                    let contents = try fileManager.contentsOfDirectory(atPath: url.path)
                    // Finder may have left a .DS_Store; anything else means it's in use.
                    guard contents.allSatisfy({ $0 == ".DS_Store" }) else { outcome.failed += 1; continue }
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

    private struct RouteResult {
        let model: ModelChoice
        let reply: AgentPlannerReply?
        let problem: String?
        let started: Date
        let transfer: PlannerTransferMetrics?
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

    /// Returns the first validated plan. A second provider can start after a short head start.
    static func planned<Parsed>(system: String, user: String, models: [ModelChoice],
                                schema: [String: Any] = AgentPlanParser.schema, schemaName: String = "agent_plan",
                                strictSchema: [String: Any]? = nil,
                                maxTokens: Int = maxOutputTokens, timeLimit: TimeInterval = timeout, image: Data? = nil,
                                careful: Bool = true, effort: String? = nil, session: URLSession, metrics: PlannerTransferMetrics? = nil,
                                retryProvider: Bool = true, backupDelay: Duration? = nil,
                                backupTimeLimit: TimeInterval? = nil,
                                accessibilityBackup: ((String) -> Parsed?)? = nil,
                                parse: (String) -> Parsed?) async throws -> (AgentPlannerReply, Parsed) {
        guard LocalMode.isOn else { throw AgentError.needsLocalMode }
        guard !models.isEmpty else {
            throw AgentError.planFailed("add an Anthropic or OpenRouter key, or enable Gemini direct screen planner with a Google key")
        }
        let sendsAccessibilityBackup = accessibilityBackup != nil
        @Sendable func attempt(_ model: ModelChoice, backup: Bool) async throws -> RouteResult {
            let started = Date()
            let transfer = metrics.map { _ in PlannerTransferMetrics() }
            let allotted = backup ? (backupTimeLimit ?? timeLimit) : timeLimit
            let deadline = effort == nil ? allotted : max(allotted, 30)
            let textOnly = backup && sendsAccessibilityBackup
            var problem: String
            do {
                let reply = try await withTimeout(deadline) {
                    try await ask(model: model, system: system,
                                  user: textOnly ? user + "\nUse the visible accessibility text only. Propose one press action with the exact button name, or no action if the evidence is insufficient." : user,
                                  backup: backup, session: session,
                                  schema: schema, schemaName: schemaName, strictSchema: strictSchema,
                                  maxTokens: textOnly ? min(1000, maxTokens) : maxTokens,
                                  image: textOnly ? nil : image, careful: textOnly ? false : careful, effort: textOnly ? nil : effort, metrics: transfer,
                                  retryProvider: retryProvider)
                }
                return RouteResult(model: model, reply: reply, problem: nil, started: started, transfer: transfer)
            } catch is CancellationError {
                throw CancellationError()
            } catch AgentError.needsLocalMode {
                throw AgentError.needsLocalMode
            } catch let error as LocalBackendError {
                if case let .provider(_, status, _) = error, [408, 429, 500, 502, 503, 504].contains(status) {
                    problem = "temporary network failure (HTTP \(status))"
                } else {
                    problem = error.localizedDescription
                }
            } catch PlannerTimeout.timedOut {
                problem = "no answer within \(Int(deadline)) s"
            } catch let error as URLError {
                try Task.checkCancellation()
                switch error.code {
                case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
                    problem = "temporary network failure"
                default:
                    problem = "network problem"
                }
            } catch {
                try Task.checkCancellation()
                problem = "network problem"
            }
            return RouteResult(model: model, reply: nil, problem: problem, started: started, transfer: transfer)
        }

        var problems: [String] = []
        func accept(_ result: RouteResult) -> (AgentPlannerReply, Parsed)? {
            if let reply = result.reply {
                let parsed: Parsed?
                if reply.usedBackup, let accessibilityBackup {
                    parsed = accessibilityBackup(reply.text)
                } else {
                    parsed = parse(reply.text)
                }
                if let parsed {
                    metrics?.use(result.transfer?.sample)
                    return (reply, parsed)
                }
            }
            let problem = result.problem ?? (result.reply.flatMap { ClaudeAPI.lenientJSONObject($0.text) } == nil
                ? "its plan wasn't JSON" : "its plan was JSON without usable steps")
            problems.append("\(result.model.name): \(problem)")
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: schemaName.replacingOccurrences(of: "_", with: " ")
                                                          + " FAILED: " + String(problem.prefix(60)), model: result.model.id,
                                                          inputTokens: nil, outputTokens: nil, cost: nil,
                                                          milliseconds: Int(Date().timeIntervalSince(result.started) * 1000)))
            return nil
        }

        if let backupDelay, models.count == 2, models[0].id != models[1].id {
            let winner = try await withThrowingTaskGroup(of: RouteResult?.self) { group -> (AgentPlannerReply, Parsed)? in
                group.addTask { try await attempt(models[0], backup: false) }
                group.addTask { try await Task.sleep(for: backupDelay); return nil }
                defer { group.cancelAll() }
                var backupStarted = false
                var responses = 0
                while let event = try await group.next() {
                    try Task.checkCancellation()
                    if let result = event {
                        if let accepted = accept(result) { return accepted }
                        responses += 1
                        if responses == 2 { break }
                    }
                    if !backupStarted {
                        backupStarted = true
                        group.addTask { try await attempt(models[1], backup: true) }
                    }
                }
                return nil
            }
            if let winner { return winner }
        } else {
            for (index, model) in models.enumerated() {
                let result = try await attempt(model, backup: index > 0)
                try Task.checkCancellation()
                if let accepted = accept(result) { return accepted }
            }
        }
        throw AgentError.planFailed(problems.isEmpty ? "no reply" : problems.joined(separator: "; "))
    }

    static func ask(model: ModelChoice, system: String, user: String, backup: Bool,
                    session: URLSession, schema: [String: Any] = AgentPlanParser.schema,
                    schemaName: String = "agent_plan", strictSchema: [String: Any]? = nil,
                    maxTokens: Int = maxOutputTokens, image: Data? = nil, careful: Bool = true,
                    effort: String? = nil, metrics: PlannerTransferMetrics? = nil, retryProvider: Bool = true) async throws -> AgentPlannerReply {
        let started = Date()
        let request = try request(model: model, system: system, user: user, schema: schema, schemaName: schemaName,
                                  strictSchema: strictSchema, maxTokens: maxTokens, image: image, careful: careful, effort: effort)
        let provider = model.provider.name
        let data = try await LocalBackend.send(request, provider: provider, slot: model.provider.keySlot, session: session,
                                               retryPlanning: retryProvider && schemaName == "screen_plan" && model.provider == .openrouter,
                                               metrics: metrics)
        let google = model.provider == .google ? googleReply(data) : nil
        guard var text = google?.text ?? ClaudeAPI.responseText(from: data), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw emptyReplyProblem(data, provider: provider)
        }
        if prefills(model), !text.trimmingCharacters(in: .whitespaces).hasPrefix("{") { text = "{" + text }
        let usage = google?.usage ?? LocalCostLog.usage(in: data)
        let reply = AgentPlannerReply(text: text, model: model, milliseconds: Int(Date().timeIntervalSince(started) * 1000),
                                      inputTokens: usage.input, outputTokens: usage.output, usedBackup: backup,
                                      reportedCost: model.provider == .openrouter ? AgentPlannerReply.reportedCost(in: data) : nil)
        LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: schemaName.replacingOccurrences(of: "_", with: " ") + (careful ? "" : " (quick)")
                                                          + (backup ? " (backup)" : ""),
                                                      model: model.id, inputTokens: usage.input, outputTokens: usage.output,
                                                      cost: reply.estimatedCost, milliseconds: reply.milliseconds))
        return reply
    }

    static func googleReply(_ data: Data) -> (text: String, usage: (input: Int?, output: Int?))? {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let candidates = body["candidates"] as? [[String: Any]], let candidate = candidates.first,
              candidate["finishReason"] as? String == "STOP", let content = candidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        let usage = body["usageMetadata"] as? [String: Int] ?? [:]
        let output = usage["candidatesTokenCount"].map { $0 + (usage["thoughtsTokenCount"] ?? 0) }
        return (text, (usage["promptTokenCount"], output))
    }

    /// Why a reply had no text: the model ran out of room (often while
    /// thinking), declined, or something else.
    static func emptyReplyProblem(_ data: Data, provider: String) -> LocalBackendError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let reason = (object?["stop_reason"] as? String)
            ?? ((object?["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String) ?? ""
        switch reason {
        case "max_tokens", "length":
            return .provider(name: provider, status: 200, problem: "ran out of room before answering (it spent it thinking)")
        case "refusal", "content_filter":
            return .provider(name: provider, status: 200, problem: "declined to answer")
        default:
            return .invalidResponse(provider)
        }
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
                        effort: String? = nil) throws -> URLRequest {
        // Thinking counts toward the limit: a set level gets room for it.
        let maxTokens = effort == nil ? maxTokens : maxTokens + 3_000
        switch model.provider {
        case .google:
            var input: [[String: Any]] = [["text": user]]
            if let image {
                input.append(["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]])
            }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": input]],
                "generationConfig": ["responseMimeType": "application/json", "maxOutputTokens": maxTokens * 2,
                                     "thinkingConfig": ["thinkingLevel": "LOW"]]
            ]
            return try LocalBackend.googlePlanningRequest(model: model.id, body: body, key: LocalBackend.key(.google))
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
            var body: [String: Any] = [
                "model": model.id,
                "messages": [["role": "system", "content": cachedSystem(system, for: model)], ["role": "user", "content": userContent]],
                "max_tokens": maxTokens,
                "provider": LocalBackend.privacy,
                "reasoning": ["effort": effort ?? reasoningEffort(for: model, careful: careful)],
                "usage": ["include": true]
            ]
            if schemaName == "screen_plan" {
                var routing = LocalBackend.privacy
                routing["preferred_max_latency"] = ["p90": 4]
                body["provider"] = routing
            }
            if model.id.hasPrefix("openai/") || model.strictFormat, let strictSchema {
                // OpenAI's strict mode: the reply must match the format exactly.
                body["response_format"] = ["type": "json_schema",
                                           "json_schema": ["name": schemaName, "strict": true, "schema": strictSchema]]
            } else if !model.id.hasPrefix("google/"), model.id != ModelCatalog.sonnet55OpenRouter.id {
                // These hosted routes reject the loose schema envelope. The same
                // prompt and local plan parser still require valid JSON.
                body["response_format"] = ["type": "json_schema",
                                           "json_schema": ["name": schemaName, "strict": false, "schema": schema]]
            }
            if model.acceptsTemperature { body["temperature"] = 0 }
            return try LocalBackend.openRouterRequest(path: "chat/completions", json: body, key: LocalBackend.key(.openrouter))
        case .anthropic:
            let userContent: Any
            if let image {
                userContent = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]],
                               ["type": "text", "text": user]] as [[String: Any]]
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
                // Sonnet 5.5 thinks at "high" by default, billed as output: a plan needs less,
                // and a routine look (same screen, last part went fine) less still: faster.
                body["output_config"] = ["effort": effort ?? (careful ? "medium" : "low")]
            }
            return try LocalBackend.anthropicRequest(body: body, key: LocalBackend.key(.anthropic))
        }
    }

    /// OpenRouter thinking level: "low", and for a routine look on OpenAI models (which
    /// have a lower level) "minimal": the plan comes back sooner.
    static func reasoningEffort(for model: ModelChoice, careful: Bool) -> String {
        if model.id == ModelCatalog.gpt61Terra.id { return careful ? "low" : "none" }
        return !careful && model.id.hasPrefix("openai/") ? "minimal" : "low"
    }

    /// Claude models through OpenRouter keep the instructions cached between looks
    /// (a tenth of the price after the first); other models cache them by themselves.
    static func cachedSystem(_ system: String, for model: ModelChoice) -> Any {
        guard model.id.hasPrefix("anthropic/") else { return system }
        return [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]] as [[String: Any]]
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
#endif

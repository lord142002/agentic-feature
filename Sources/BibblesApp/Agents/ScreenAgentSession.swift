#if BIBBLES_DEVELOPER
import AppKit
import Foundation

/// One Screen agent run, in rounds: look (Accessibility text + a screenshot)
/// → plan (one AI call; "fill … with my details" is planned on the Mac with
/// no AI) → check every step → preview → Start → run (Stop) → look again
/// while the planner says more is needed (up to 8 rounds, 10 minutes).
/// Rounds that type text or contain a final action wait for Continue; final
/// actions (Send, Buy…) also ask right before they happen.
@MainActor
final class ScreenAgentSession: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case looking, planning, preview
        case running(done: Int, total: Int)
        case stopping, done, undoing, undone
        case failed(String)
    }

    static let maxRounds = 15
    static let maxDuration: TimeInterval = 10 * 60
    /// Total steps across all rounds before the agent stops (borrowed from Hermes' iteration budget).
    static let maxTotalSteps = 40

    let id = UUID()
    let request: AgentRequest
    let strings: FilesAgentStrings
    let layer: String
    /// The app being worked in; changes when the agent switches apps or opens a file.
    private(set) var app: NSRunningApplication?
    private let inserter: FocusedTextInserter

    @Published private(set) var phase: Phase = .looking
    @Published private(set) var preview = ScreenPreview()
    @Published private(set) var planSummary = ""
    @Published private(set) var resultSummary = ""
    @Published private(set) var canUndo = false
    /// True when the plan was made on the Mac with no AI call.
    @Published private(set) var madeOnMac = false
    /// The file a save or export wrote (Show in Finder).
    @Published private(set) var savedFile: URL?
    /// 1 for the first plan; more when Bibbles looked again.
    @Published private(set) var round = 1
    /// What was done so far, one line per step.
    @Published private(set) var history: [String] = []
    /// Files this task listed or made: later steps may name them exactly.
    private var knownFiles: [URL] = []
    /// The task's big steps, ticked off as Bibbles goes (written by the planner on its first look).
    @Published private(set) var checklist = ScreenChecklist()
    /// The finished task's result for the island, the chat and the task history.
    @Published private(set) var card: AgentTaskCard?
    /// The planner's short name for the task (first answer).
    private var taskTitle: String?

    private var executor: ScreenExecutor?
    private var result = ScreenRunResult()
    private var planDone = true
    /// Why steps were skipped, over all parts (shown at the end).
    private var skipped: [String] = []
    /// Times the AI was asked again because a step of its plan was skipped.
    private var skipRetries = 0
    /// The next look needs full thought: a new app or page, or the last part went wrong.
    /// Otherwise (same screen, all went fine) it is a routine look, planned with less thinking: faster.
    private var lookCarefully = true
    /// Told once per task how to let the browser read pages for Bibbles.
    private var toldAboutPageReading = false
    static let maxSkipRetries = 2
    private var startedAt = Date()
    private var finishedAt: Date?

    /// How long the finished task took, in whole seconds (nil while it runs).
    var elapsedSeconds: Int? {
        finishedAt.map { max(1, Int($0.timeIntervalSince(startedAt).rounded())) }
    }
    private var work: Task<Void, Never>?
    private var log = AgentLogEntry(route: "agent_screen")
    /// Total steps done across all rounds (for the step budget cap).
    private var totalStepsDone = 0
    /// The AI's first plan (kept when the whole task works in one part).
    private var firstPlan: ScreenPlan?
    /// The first plan came from task memory, not the AI.
    private var usedMemory = false
    /// The app the task started in (task memory is per app).
    private var startBundleID: String?

    /// A final action (Send, Buy…) waiting for the user's OK, in the user's words
    /// ("Press “Send” in Mail"). The robot shows a red 1; the card asks.
    @Published private(set) var pendingConfirmation: String?
    private var confirmation: CheckedContinuation<Bool, Never>?

    var onFinished: ((String) -> Void)?
    /// A plan is ready and waits for Start/Continue (said or clicked).
    var onWaiting: (() -> Void)?

    /// Still working or waiting: "stop" and "continue" said by voice apply to it.
    var isActive: Bool {
        switch phase {
        case .looking, .planning, .preview, .running: return true
        default: return false
        }
    }

    /// "stop" / "continue" said while the task is open. Returns true when handled.
    func handle(_ command: AgentVoiceCommand) -> Bool {
        if pendingConfirmation != nil {
            answerConfirmation(command == .proceed)
            if command == .stop { stop() }
            return true
        }
        switch command {
        case .stop:
            guard isActive else { return false }
            if phase == .preview { cancel(); result.stopped = true; finish() } else { stop() }
            return true
        case .proceed:
            guard phase == .preview, !preview.isEmpty else { return false }
            confirm()
            return true
        }
    }

    init(text: String, app: NSRunningApplication?, inserter: FocusedTextInserter, layer: String = "keyword") {
        request = AgentRequest(text: text)
        strings = FilesAgentStrings.forRequest(text)
        self.app = app
        self.inserter = inserter
        self.layer = layer
    }

    var progressText: String {
        if case let .running(done, total) = phase {
            return (round > 1 ? "Part \(round) · " : "") + "Step \(done) of \(total)…"
        }
        return ""
    }

    /// "Start" for the first plan, "Continue" for later ones.
    var startTitle: String { round == 1 ? strings.start : "Continue" }

    func start() {
        work?.cancel()
        round = 1
        history = []
        checklist = ScreenChecklist()
        knownFiles = []
        skipped = []
        result = ScreenRunResult()
        totalStepsDone = 0
        firstPlan = nil
        usedMemory = false
        startBundleID = app?.bundleIdentifier
        startedAt = Date()
        log = AgentLogEntry(route: "agent_screen", layer: layer)
        planRound()
    }

    // MARK: Look and plan

    private func planRound() {
        phase = .looking
        let text = request.text
        let isFirst = round == 1
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard AXIsProcessTrusted() else {
                    throw AgentError.permission("Bibbles needs Accessibility: System Settings → Privacy & Security → Accessibility → Bibbles Dev.")
                }
                guard let app = self.app, !app.isTerminated else {
                    throw AgentError.folder("Click into the app you want Bibbles to work in, then ask again.")
                }
                // "open Safari", "open youtube.com": no AI and no screenshot.
                if isFirst, let quick = ScreenQuickPlan.plan(for: text) {
                    let snapshot = ScreenSnapshot(appName: app.localizedName ?? "this app", menus: [], controls: [], fields: [])
                    self.madeOnMac = true
                    self.log.plannerModel = "on this Mac (no AI)"
                    self.planSummary = quick.summary
                    self.preview = ScreenPlanValidator.preview(quick, snapshot: snapshot, request: text, details: MyDetails())
                    self.planDone = true
                    self.log.stepsPlanned += quick.steps.count
                    self.log.stepsValid += self.preview.actions.count
                    self.phase = .preview
                    // Opening an app or a website is harmless: go straight on.
                    if !self.preview.isEmpty { self.confirm() }
                    return
                }
                // The screenshot is taken while Accessibility is read (both take time), not after it.
                let wantsScreenshot = !(isFirst && (ScreenQuickPlan.isOpenRequest(text) || ScreenAgentDetector.isDetailsFill(text)))
                let shotCenter = Self.windowCenter(of: app) ?? NSEvent.mouseLocation
                let pendingShot = wantsScreenshot ? Task.detached(priority: .userInitiated) { await Self.capture(center: shotCenter) } : nil
                var snapshot = await ScreenAX.snapshot(of: app)
                snapshot.isBrowser = ScreenSnapshot.browserIDs.contains(app.bundleIdentifier ?? "")
                // Like a browser extension: the browser reads its own page (exact items and text).
                var pageReadingHint: String?
                if snapshot.isBrowser, wantsScreenshot {
                    switch BrowserPageReader.read(app) {
                    case .page(let page, let webArea): snapshot.usePage(page, webArea: webArea)
                    case .notAllowed(let howTo) where !self.toldAboutPageReading:
                        self.toldAboutPageReading = true
                        pageReadingHint = "Tip: let the browser read pages for Bibbles (exact clicks, fewer looks): " + howTo
                    default: break
                    }
                }
                let details = MyDetailsStore.load()
                self.log.filesScanned += snapshot.fields.count + snapshot.controls.count
                let plan: ScreenPlan
                var dropped: [AgentDroppedStep] = []
                // The same request worked here before: reuse those steps if they all still fit this screen.
                var remembered: ScreenPlan?
                if isFirst, !ScreenAgentDetector.isDetailsFill(text),
                   let saved = ScreenPlanMemory.recall(app: app.bundleIdentifier, request: text) {
                    let check = ScreenPlanValidator.preview(saved, snapshot: snapshot, request: text, details: details)
                    if !check.isEmpty, check.dropped.isEmpty, !check.looksAgain { remembered = saved }
                }
                if let remembered {
                    plan = remembered
                    self.usedMemory = true
                    self.madeOnMac = true
                    self.log.plannerModel = "remembered plan (no AI)"
                } else if isFirst, ScreenAgentDetector.isDetailsFill(text) {
                    // Personal details: matched on the Mac, never sent to an AI.
                    guard !details.isEmpty else {
                        throw AgentError.folder("Add your details first: Settings → Developer → My details (or use your Contacts card).")
                    }
                    guard !snapshot.fields.isEmpty else {
                        throw AgentError.folder("Bibbles can't see any fields in \(snapshot.appName). Click into the form, then ask again.")
                    }
                    plan = ScreenPlanValidator.detailsPlan(fields: snapshot.fields, details: details)
                    self.madeOnMac = true
                    self.log.plannerModel = "on this Mac (no AI)"
                } else {
                    // A screenshot lets the planner click what Accessibility can't describe.
                    // "open the holi7 file in Downloads" needs none: faster and cheaper.
                    let capture: (jpeg: Data, frame: CGRect)?
                    if isFirst && ScreenQuickPlan.isOpenRequest(text) {
                        capture = nil
                    } else if let pendingShot, !(snapshot.isBrowser && snapshot.controls.count < 6) {
                        capture = await pendingShot.value
                    } else {
                        // The page was still loading when the early screenshot was taken: take it again.
                        capture = await Self.screenshot(of: app)
                    }
                    let careful = isFirst || self.lookCarefully
                    snapshot.screenFrame = capture?.frame
                    self.phase = .planning
                    let started = Date()
                    let models = [ModelCatalog.selected(.screenAgent), ModelCatalog.selected(.agentBackup)]
                    let userMessage = ScreenAgentPrompt.user(request: text, snapshot: snapshot.describe(details: details),
                                                             history: self.history, checklist: self.checklist)
                    func ask(_ message: String) async throws -> (AgentPlannerReply, ScreenParseResult) {
                        try await AgentPlanner.planned(
                            system: ScreenAgentPrompt.system(replyLanguage: ToolGate.replyLanguageRule),
                            user: message, models: models, schema: ScreenPlanParser.schema, schemaName: "screen_plan",
                            strictSchema: ScreenPlanParser.strictSchema,
                            maxTokens: 4_000, timeLimit: 45, image: capture?.jpeg,
                            careful: careful || message != userMessage, session: .shared) { raw -> ScreenParseResult? in
                            let candidate = ScreenPlanParser.parse(raw)
                            return candidate.isValid ? candidate : nil
                        }
                    }
                    var (reply, parsed) = try await ask(userMessage)
                    // Steps that couldn't be read and nothing usable: ask once more, saying exactly why.
                    if parsed.plan?.steps.isEmpty ?? true, !parsed.dropped.isEmpty {
                        let reasons = parsed.dropped.prefix(4).map(\.reason).joined(separator: "; ")
                        let retry = userMessage + "\n\nYour previous answer couldn't be used: \(reasons). "
                            + "Answer again with every step as an object with an \"action\" field, exactly in the format described."
                        (reply, parsed) = try await ask(retry)
                    }
                    try Task.checkCancellation()
                    guard let parsedPlan = parsed.plan else { throw AgentError.planFailed("invalid plan") }
                    plan = parsedPlan
                    if isFirst { self.firstPlan = parsedPlan }
                    dropped = parsed.dropped
                    self.log.planMilliseconds = (self.log.planMilliseconds ?? 0) + Int(Date().timeIntervalSince(started) * 1000)
                    self.log.plannerModel = reply.model.id + (reply.usedBackup ? " (backup)" : "")
                    self.log.estimatedCost = (self.log.estimatedCost ?? 0) + (reply.estimatedCost ?? 0)
                }
                var preview = ScreenPlanValidator.preview(plan, snapshot: snapshot, request: text, details: details, dropped: dropped,
                                                          knownFiles: self.knownFiles)
                if let pageReadingHint { preview.notes.append(pageReadingHint) }
                if isFirst, self.usedMemory { preview.notes.insert("Using the steps that worked last time (no AI needed)", at: 0) }
                self.log.stepsPlanned += plan.steps.count + dropped.count
                self.log.stepsDropped += preview.dropped.count
                self.log.stepsValid += preview.actions.count
                // After switching apps or opening a file, always look at the new window.
                self.skipped += preview.dropped.map(\.reason)
                // The next part's planner sees what was skipped and why, so it can do it another way.
                self.history += preview.dropped.prefix(3).map { "Not done (skipped): " + $0.reason }
                // (A filled new email is finished as it is: looking again could write it twice.)
                let lookAtNewApp = preview.actions.last.map { action -> Bool in
                    if case .mailto = action { return false }
                    return action.changesApp
                } ?? false
                // A step was skipped: the task isn't done, ask again (it reads why in "Already done").
                let retryAfterSkip = !preview.dropped.isEmpty && self.skipRetries < Self.maxSkipRetries
                    && self.round < Self.maxRounds
                if retryAfterSkip, plan.done || preview.isEmpty { self.skipRetries += 1 }
                self.planDone = plan.done && !lookAtNewApp && !preview.looksAgain && !retryAfterSkip
                self.lookCarefully = lookAtNewApp || !preview.dropped.isEmpty || preview.looksAgain
                if !plan.summary.isEmpty { self.planSummary = plan.summary }
                self.checklist.update(with: plan)
                if self.taskTitle == nil, let title = plan.title { self.taskTitle = title }
                self.preview = preview
                if preview.isEmpty, retryAfterSkip {
                    self.round += 1
                    self.planRound()
                } else if preview.isEmpty, !isFirst {
                    self.finish()
                } else if preview.isEmpty || (AgentSettings.askBeforeStart && (isFirst || preview.needsApproval)) {
                    self.phase = .preview
                    if !preview.isEmpty { self.onWaiting?() }
                } else {
                    // Runs straight on (Stop works). Final actions (send, pay, delete…)
                    // still ask, one by one, while it runs.
                    self.phase = .preview
                    self.confirm()
                }
            } catch is CancellationError {
                return
            } catch {
                if isFirst {
                    self.phase = .failed(error.localizedDescription)
                    AgentLog.shared.record(self.log)
                } else {
                    self.result.firstError = self.result.firstError ?? error.localizedDescription
                    self.finish()
                }
            }
        }
    }

    /// The screen under the app's window, as JPEG, plus where that display is.
    private static func screenshot(of app: NSRunningApplication) async -> (jpeg: Data, frame: CGRect)? {
        let center = windowCenter(of: app) ?? NSEvent.mouseLocation
        return await Task.detached(priority: .userInitiated) { await capture(center: center) }.value
    }

    /// Capture, grid and JPEG off the main thread, so reading Accessibility can go on meanwhile.
    nonisolated private static func capture(center: CGPoint) async -> (jpeg: Data, frame: CGRect)? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard let capture = try? await ScreenCaptureService().captureDisplayOverview(cursor: center, maximumLongEdgePixels: 1_600),
              let jpeg = NSBitmapImageRep(cgImage: ScreenGrid.overlay(capture.image) ?? capture.image)
                .representation(using: .jpeg, properties: [.compressionFactor: 1.0])
        else { return nil }
        return (jpeg, capture.descriptor.displayFrameInQuartzPoints)
    }

    /// The front window's centre in AppKit coordinates (picks the display to capture).
    private static func windowCenter(of app: NSRunningApplication) -> CGPoint? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute),
              let rawPosition = ScreenAX.value(window, kAXPositionAttribute), let rawSize = ScreenAX.value(window, kAXSizeAttribute),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(rawPosition, to: AXValue.self), .cgPoint, &position)
        AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize, &size)
        return CGPoint(x: position.x + size.width / 2, y: ScreenGeometry.primaryHeight - (position.y + size.height / 2))
    }

    // MARK: Asking before final actions

    /// Waits for the user's answer in the card (or by voice); Stop or Cancel answers no.
    private func askUser(_ action: String, in app: NSRunningApplication) async -> Bool {
        answerConfirmation(false)   // never two questions at once
        pendingConfirmation = action + " in " + (app.localizedName ?? "this app")
        onWaiting?()
        let yes = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            confirmation = continuation
        }
        // The answer was given in Bibbles: put the user's app back in front for the step.
        app.activate(options: [.activateIgnoringOtherApps])
        try? await Task.sleep(nanoseconds: 350_000_000)
        return yes
    }

    func answerConfirmation(_ yes: Bool) {
        guard let waiting = confirmation else { pendingConfirmation = nil; return }
        confirmation = nil
        pendingConfirmation = nil
        waiting.resume(returning: yes)
    }

    // MARK: Run

    /// Start / Continue: the only way anything happens on screen.
    func confirm() {
        guard phase == .preview, !preview.isEmpty, let app else { return }
        let executor = self.executor ?? ScreenExecutor(inserter: inserter)
        executor.stepBudget = max(0, Self.maxTotalSteps - totalStepsDone)
        executor.confirm = { [weak self] action, app in
            guard let self else { return false }
            return await self.askUser(action, in: app)
        }
        self.executor = executor
        let actions = preview.actions
        let lines = preview.lines.map(\.text)
        phase = .running(done: 0, total: actions.count)
        let roundStarted = Date()
        work = Task { [weak self] in
            let roundResult = await executor.run(actions, in: app) { done, total in
                self?.phase = .running(done: done, total: total)
            }
            guard let self else { return }
            self.merge(roundResult)
            if let switched = roundResult.switchedApp { self.app = switched }
            // Pauses are not steps: left out of the count and of what the next look reads.
            self.history += lines.prefix(roundResult.done).filter { !$0.hasPrefix("Wait ") }
            // What a web search found: the next look plans with it (kept in full).
            self.history += roundResult.foundOnWeb
            self.knownFiles += roundResult.knownFiles
            self.totalStepsDone += roundResult.done - roundResult.waits
            self.log.executeMilliseconds = (self.log.executeMilliseconds ?? 0) + Int(Date().timeIntervalSince(roundStarted) * 1000)
            let outOfTime = Date().timeIntervalSince(self.startedAt) > Self.maxDuration
            // A list opened that Bibbles couldn't pick from: look again before going on.
            if roundResult.looksAgain || roundResult.failed > 0 || roundResult.switchedApp != nil { self.lookCarefully = true }
            if roundResult.looksAgain {
                self.planDone = false
                self.history.append("Typing opened a list of suggestions that Bibbles couldn't pick from: click the right one first")
            }
            let outOfBudget = self.totalStepsDone >= Self.maxTotalSteps
            if roundResult.stopped || roundResult.firstError != nil || self.planDone || self.round >= Self.maxRounds || outOfTime || outOfBudget {
                if !self.planDone, self.round >= Self.maxRounds || outOfTime { self.result.stopped = true }
                if outOfBudget, !self.planDone {
                    self.result.stopped = true
                    if self.result.firstError == nil { self.result.firstError = "reached the \(Self.maxTotalSteps)-step limit" }
                }
                self.finish()
            } else {
                self.round += 1
                self.planRound()
            }
        }
    }

    private func merge(_ part: ScreenRunResult) {
        result.done += part.done
        result.waits += part.waits
        result.total += part.total
        result.failed += part.failed
        result.filled += part.filled
        result.verified += part.verified
        result.unverified += part.unverified
        result.stopped = result.stopped || part.stopped
        result.firstError = result.firstError ?? part.firstError
        result.previousValues += part.previousValues
        result.fileChanges += part.fileChanges
        result.darkModeBefore = result.darkModeBefore ?? part.darkModeBefore
        result.savedFile = part.savedFile ?? result.savedFile
        result.madeTables += part.madeTables
        result.foundOnWeb += part.foundOnWeb
    }

    func stop() {
        answerConfirmation(false)
        switch phase {
        case .running:
            executor?.stop()
            phase = .stopping
        case .looking, .planning:
            work?.cancel()
            result.stopped = true
            finish()
        default:
            break
        }
    }

    /// Task memory: keep a plan that worked in one part; drop a remembered one that failed.
    private func updateTaskMemory() {
        let failed = result.failed > 0 || result.firstError != nil
        if usedMemory {
            if failed { ScreenPlanMemory.forget(app: startBundleID, request: request.text) }
            return
        }
        let worked = round == 1 && planDone && !failed && !result.stopped && skipped.isEmpty && result.done > 0
        if worked, let firstPlan { ScreenPlanMemory.remember(firstPlan, app: startBundleID, request: request.text) }
    }

    private func finish() {
        finishedAt = Date()
        updateTaskMemory()
        var sentences: [String] = []
        savedFile = result.savedFile
        if let file = result.savedFile {
            sentences.append("Saved \(file.lastPathComponent) in \(ScreenSaveLocation.display(file.deletingLastPathComponent())).")
        }
        if result.filled > 0 { sentences.append("Filled \(result.filled) field\(result.filled == 1 ? "" : "s").") }
        let other = result.done - result.waits - result.filled - result.failed
        if other > 0 {
            // Say which steps ran, so a task that ended early shows where it stopped.
            let ran = history.filter { !$0.hasPrefix("Not done (skipped): ") && !$0.hasPrefix("Remember: ") && !ScreenAgentPrompt.isData($0) }
            let listed = ran.prefix(5).map { $0.count > 60 ? String($0.prefix(60)) + "…" : $0 }.joined(separator: " → ")
            sentences.append("Did \(other) step\(other == 1 ? "" : "s")" + (round > 1 ? " in \(round) parts" : "")
                             + (listed.isEmpty ? "." : ": " + listed + (ran.count > 5 ? " → …" : "") + "."))
        }
        if !skipped.isEmpty {
            sentences.append("Skipped \(skipped.count) step\(skipped.count == 1 ? "" : "s"): \(skipped[0]).")
        }
        if result.unverified > 0 { sentences.append("\(result.unverified) action\(result.unverified == 1 ? "" : "s") couldn't be verified.") }
        if let problem = result.firstError { sentences.append("Stopped: \(problem).") }
        else if result.stopped { sentences.append(strings.stopped(result.done, result.total)) }
        // The task plan: all ticked when it finished well, else where it stopped.
        let wentWell = result.firstError == nil && !result.stopped && planDone
        if wentWell { checklist.complete() } else { checklist.stop() }
        if !checklist.isEmpty, !wentWell, checklist.doneCount < checklist.items.count {
            sentences.append("Plan: \(checklist.doneCount) of \(checklist.items.count) done, stopped at “\(checklist.items[checklist.doneCount])”.")
        }
        resultSummary = sentences.isEmpty ? strings.nothing : sentences.joined(separator: " ")
        canUndo = !result.previousValues.isEmpty || result.darkModeBefore != nil || !result.fileChanges.isEmpty
        card = makeCard(wentWell: wentWell, steps: max(0, other) + result.filled)
        phase = .done
        log.stopped = result.stopped
        AgentLog.shared.record(log)
        onFinished?(resultSummary)
    }

    /// The clean result: what came out, in which app, the big steps with their times, a table preview.
    private func makeCard(wentWell: Bool, steps: Int) -> AgentTaskCard {
        let table = result.madeTables.last
        let status: AgentTaskCard.Status
        if wentWell { status = .done }
        else if result.firstError != nil, result.done > 0 || !result.stopped { status = .failed }
        else if result.stopped, result.done == 0 { status = .cancelled }
        else { status = .stopped }

        var appName = app?.localizedName
        var bundleID = app?.bundleIdentifier
        if let table {
            appName = ScreenTable.appName(preferred: table.app)
            if appName == "Excel" { bundleID = ScreenTable.excelID }
            else if appName == "Numbers" { bundleID = ScreenTable.numbersID }
            else { appName = nil; bundleID = nil }
        }
        let preview = table.map { AgentTaskCard.Table(title: $0.title, rows: $0.rows) }
        let title = taskTitle ?? table?.title ?? AgentTaskCard.shortTitle(request.text)
        let fromWeb = result.foundOnWeb.contains { $0.hasPrefix("Found on the web") }

        var headline: String
        var detail: [String] = []
        if let table {
            headline = "Made “\(table.title)” in \(appName ?? "a CSV file")"
            if let tally = AgentTaskCard.tally(preview) { detail.append(tally) }
            else if let preview { detail.append("\(preview.totalRows) rows · \(preview.header.count) columns") }
        } else if let file = result.savedFile {
            headline = "Saved \(file.lastPathComponent)"
            detail.append("in " + ScreenSaveLocation.display(file.deletingLastPathComponent()))
        } else if result.filled > 0 {
            headline = "Filled \(result.filled) field\(result.filled == 1 ? "" : "s")" + (appName.map { " in \($0)" } ?? "")
        } else {
            let summary = planSummary.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            headline = summary.isEmpty ? title : summary
        }
        if fromWeb { detail.append("from the web") }
        switch status {
        case .done: break
        case .cancelled:
            headline = "Cancelled before it started"
            detail = ["Nothing was changed"]
        case .stopped, .failed:
            let at = checklist.doneCount < checklist.items.count ? checklist.items[checklist.doneCount] : nil
            if let at { headline = "Stopped at “\(at)”" }
            else if status == .stopped { headline = "Stopped after \(steps) step\(steps == 1 ? "" : "s")" }
            if let problem = result.firstError { detail = [problem.prefix(1).uppercased() + problem.dropFirst()] }
        }

        var lines: [AgentTaskCard.Step] = []
        if !checklist.isEmpty {
            for (index, item) in checklist.items.enumerated() {
                lines.append(AgentTaskCard.Step(text: item, done: checklist.state(of: index) == .done,
                                                seconds: checklist.seconds(of: index, since: startedAt)))
            }
        } else {
            let ran = history.filter { !$0.hasPrefix("Not done (skipped): ") && !$0.hasPrefix("Remember: ") && !ScreenAgentPrompt.isData($0) }
            lines = ran.suffix(4).map { AgentTaskCard.Step(text: String($0.prefix(80)), done: true, seconds: nil) }
        }
        return AgentTaskCard(title: title, headline: headline, detail: detail.joined(separator: " · "), status: status,
                             app: appName, bundleID: bundleID, seconds: elapsedSeconds, stepCount: steps, steps: lines,
                             table: preview, sources: table?.sources ?? [], savedFile: result.savedFile?.path,
                             recipe: table.map { AgentTaskCard.TableRecipe(title: $0.title, rows: $0.rows, app: $0.app,
                                                                           subtitle: $0.subtitle, note: $0.note, sources: $0.sources) })
    }

    var undoAvailable: Bool {
        guard canUndo, let finishedAt else { return false }
        return Date().timeIntervalSince(finishedAt) < UndoLog.lifetime
    }

    /// Puts typed fields back as they were, dark mode, and files (new ones to the Trash,
    /// moved or renamed ones back). Clicks, typed text and sent messages can't be undone.
    func undo() {
        guard undoAvailable, let executor, let app else { canUndo = false; return }
        let result = self.result
        phase = .undoing
        canUndo = false
        let entryDate = log.date
        work = Task { [weak self] in
            _ = await executor.undo(result, in: app)
            guard let self else { return }
            self.phase = .undone
            AgentLog.shared.markUndone(at: entryDate)
        }
    }

    func cancel() {
        answerConfirmation(false)
        work?.cancel()
        executor?.stop()
    }
}
#endif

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
        /// Almost done: the page needs something only the user has (a code, a CAPTCHA…).
        case needsYou
    }

    /// After this long waiting for the user, the island tucks away and the chat shows "Needs you" with Resume.
    static let handoffPause: TimeInterval = 5 * 60
    /// Watching the code boxes stops after this (Continue, Resume and "continue" still work).
    static let handoffWatchLimit: TimeInterval = 30 * 60

    /// Looks a task may take (each is a paid call): 25 since 21 Dec, so a task built in an app (a screen in a design
    /// app, a document, a form) can finish; the 10-minute limit and the stall guard still stop one that goes nowhere.
    nonisolated static let maxRounds = 25
    /// Looks a task may take while it keeps getting somewhere: each ticked part of its task plan gives the next one
    /// `lookLimitPerPart` looks from there (22 Dec: in DaVinci Resolve Sol took 24 and Terra 23 of the 25 looks for six
    /// parts; one part more would have stopped halfway). 80 since 23 Dec: 40 could never fit a nine-part Resolve task
    /// (three parts took 21 looks). A part going nowhere still ends at its own 12 looks, and the user is asked then.
    /// The time and step limits grow the same way.
    nonisolated static let progressingRounds = 80
    /// Looks the part after a ticked one may take (the stuck help comes after `maxLooksPerPart`).
    nonisolated static let lookLimitPerPart = 12
    /// One step per look (Office and apps whose buttons can't be read): more, smaller rounds.
    nonisolated static let oneStepRounds = 40
    nonisolated static let maxDuration: TimeInterval = 10 * 60
    /// Time the part after a ticked one may take (work time: waiting for the user never counts), up to `maxTaskDuration`.
    nonisolated static let timePerPart: TimeInterval = 5 * 60
    nonisolated static let maxTaskDuration: TimeInterval = 30 * 60
    /// Looks after the user said how to go on, when Bibbles was stuck and asked (Keep trying, Skip this part, a hint).
    nonisolated static let looksAfterHelp = 8
    /// The step limit grows with the look limit: this many steps a look on average.
    nonisolated static let stepsPerLook = 4
    /// Total steps across all rounds before the agent stops (borrowed from Hermes' iteration budget). Steps cost
    /// nothing (looks do): 120 since 21 Dec, after a Figma login screen stopped at 40 halfway, in any app (one step
    /// per look too, since 22 Dec: it had 60, and it can now switch on late in a task that already ran more).
    /// A long task that keeps getting somewhere has `stepsPerLook` for each look it may take, when that is more.
    static let maxTotalSteps = 120

    let id = UUID()
    let request: AgentRequest
    let strings: FilesAgentStrings
    let layer: String
    /// The app being worked in; changes when the agent switches apps or opens a file.
    private(set) var app: NSRunningApplication?
    private let inserter: FocusedTextInserter

    @Published private(set) var phase: Phase = .looking {
        // Esc is Bibbles' while the task works (`EscapeTap`).
        didSet { AgentActivity.changed() }
    }
    @Published private(set) var preview = ScreenPreview()
    @Published private(set) var planSummary = ""
    /// Bibbles has moved the pointer or typed in this task: from then on the violet frame shows
    /// and the user is asked to keep hands off (never before, never for a task that doesn't).
    @Published private(set) var takesControl = false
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
    /// How big Jev said the task is (asked once, before the first plan).
    private(set) var sizing: AgentSizing?
    /// "Haiku 5.5 · small task": the model that planned it, shown when it's done (testing).
    @Published private(set) var modelNote: String?
    /// The planner's short name for the task (first answer).
    private var taskTitle: String?
    /// What the user must do now (phase .needsYou).
    @Published private(set) var handoff: ScreenHandoff?
    /// "Verifying in 3 s…" once the code boxes are filled (nil: not counting).
    @Published private(set) var handoffCountdown: Int?
    /// Waited too long: the island tucked away; the chat shows Resume.
    @Published private(set) var handoffPaused = false
    /// A short line under the ask ("Typing the code…").
    @Published private(set) var handoffNote: String?
    /// Counts each turn shown, so a press meant for an earlier question answers nothing.
    @Published private(set) var handoffID = 0
    /// Sent (an answer, Continue or Stop): the notch's box and buttons close at once, so one press, two quick
    /// presses, or a press and a spoken answer together reach the task once.
    @Published private(set) var handoffAnswered = false
    /// What the user answered to Bibbles' questions in this task: for the next looks and the check.
    private(set) var answers: [ScreenAnswer] = []
    private var handoffStarted: Date?
    private var handoffWatch: Task<Void, Never>?
    /// The user chose "Stop here": they finish it themselves.
    private var handedOver = false
    /// How many times the user has had a turn (the page is looked at again at most twice).
    private var handoffsDone = 0
    /// Looks taken only to check the work before saying Done (at most 2 a task).
    private var checks = 0
    /// The next look is such a check.
    private var checking = false
    /// The action guides this look's message carries (`ScreenGuide`; they are after the cached part of the message).
    private var guides: Set<ScreenGuide> = []
    /// When each guide was last called for or used (`ScreenGuideUse`): one no step needs leaves the messages.
    private var guideUse = ScreenGuideUse<ScreenGuide>()
    /// A streamed plan used an action without its guide: the guide is in now, and the look is asked again.
    private var guideAddedInStream = false
    /// verifyTask (asked for, 22 Dec): other models are checking the finished screen against the request.
    @Published private(set) var verifying = false
    /// Checks so far, and fixes made after one failed (at most `ScreenVerifier.maxFixPasses`).
    private var verifyChecks = 0
    private var fixPasses = 0
    /// Looks the fix that is going on may still take before the screen is checked again.
    private var fixLooksLeft: Int?
    /// The parts the last check found wrong (empty once a check passes).
    private var verifyGaps: [ScreenVerifier.Item] = []
    /// For the card when the check passed or didn't answer ("checked: all 6 parts right").
    private var verifyNote: String?
    /// Where the planner said the result is, when it said done (0…1 on the screenshot).
    private var resultBox: CGRect?
    /// The screen before any step ran (small and grey) and its text: what the task changed is found from them.
    private var firstLook: (pixels: ScreenPixels, bundleID: String?)?
    private var firstScreenText: String?
    /// Something was asked before it was done (a send, a payment…): no fix runs by itself after that.
    private var confirmsAsked = 0
    /// What the last check found still wrong, sent in full on every look of the fix that follows.
    private var checkerFindings: ScreenVerifier.Findings?
    /// Parts the last check couldn't see (can't see is not a pass: the card says so).
    private var verifyUnseen: [ScreenVerifier.Item] = []
    /// What boxes read back after typing and Return, this task (`ScreenReadBack`): evidence for the check at the end.
    private var readBackLines: [String] = []
    /// Rounds that only made unseen parts show, and whether this round is one (only steps that look run).
    private var lookCloserPasses = 0
    private var lookingCloser = false
    /// Fixing in a task that sends, pays, posts or deletes: no step that could do it again (`ScreenVerifier.safeFix`).
    private var fixingSafely = false
    /// Every look's screen and what its steps pressed, to find a button that opens and closes the same thing.
    private var pressLooks: [ScreenToggles.Look] = []
    /// Buttons found to be on/off: never pressed again in this task.
    private var toggles: [ScreenToggles.Press] = []
    /// This look's screen, until its steps are known.
    private var lookPixels: ScreenPixels?
    /// The checklist part the looks are on, and how many looks it has had.
    private var partNow = -1
    private var partLooks = 0
    /// Parts that already had the hard model's look: once a part.
    private var helpedParts: Set<Int> = []
    /// The next look is planned by the hard model (one look). Only while help is off (`helpLadder` nil).
    private var stuckHelpNext = false
    /// Who plans each look once Jev sized the task, and when the user is asked, while help is on (`AgentHelpLadder`).
    private var helpLadder: AgentHelpLadder?
    /// The question waiting in the notch came because the task is long, not stuck ("Keep going").
    private var stuckAskLong = false
    /// The last round started an app: the next look waits until it has loaded (free, on this Mac).
    private var appJustLaunched = false
    /// The last look's steps ended with a wait that ran (a render, an export, a download, a page): the next look first
    /// watches the screen, free, until it stops changing. True when that look planned nothing but the wait.
    private var jobWaitNext: Bool?
    /// The screen changed while Bibbles watched it before this look: something was under way.
    private var lastWaitChanged = false
    /// The answer to a question in the request, read from the screen ("Your favorites: …").
    @Published private(set) var answer: String?
    /// Told to the planner before Done: the screen must show every part of the task.
    static let checkLine = "CHECK before finishing: you said the task is done. Look at this screen and confirm that every item "
        + "of the task plan and of the request is really visible as done (the item in the list, the star filled, the right "
        + "page or result open, the text on the page). Everything the user named must be recognisable on screen as that "
        + "thing: a field, button, column or slide shows its label, placeholder or text (an Email box shows "
        + "\"Email\", a Login button says \"Login\"); a plain shape or an empty box isn't it yet. Only what the user "
        + "named counts: a title, heading or styling they didn't ask for is not missing, so never add one now. "
        + "If anything is missing or wrong, give the steps to do it now. "
        + "If everything is right, answer done:true with NO steps, and the answer if the user asked something. "
        + "Work done through a connected app (\"Connected app …, … done\" in Already done) is not on this screen: "
        + "it is done, never do it again."
    /// Waited too long: the chat keeps a "Needs you" card until the task goes on.
    var onPaused: ((AgentTaskCard) -> Void)?
    /// The page needs a code: Bibbles opens the mic so the user can say it.
    var onListenForCode: (() -> Void)?
    /// The mic is open for the code (set by whoever listens).
    @Published var listeningForCode = false

    private var executor: ScreenExecutor?
    private var result = ScreenRunResult()
    private var planDone = true
    /// Why steps were skipped, over all parts (shown at the end).
    private var skipped: [String] = []
    /// Times the AI was asked again because a step of its plan was skipped.
    private var skipRetries = 0
    /// The last plan's steps and the screen they were planned on, to spot a repeat with no progress.
    private var lastLook: (steps: [ScreenStep], screen: String)?
    /// Repeats already told to the planner since the last progress.
    private var repeatWarnings = 0
    /// Every look since a part of the task plan was last ticked: its steps, the screen they were planned on and its
    /// round, to spot a loop the check against the last look misses (a dialog, the window, the same dialog again).
    private var seenLooks: [(steps: [ScreenStep], screen: String, round: Int)] = []
    /// Loops told to the planner since a part was last ticked: a second one stops the task.
    private var loopWarnings = 0
    /// Looks kept in `seenLooks` (a part rarely takes more; each is one screen's text).
    nonisolated static let seenLooksKept = 16
    /// This look works one step at a time, checking the screenshot after each (like a person). Decided on every
    /// look for the app in front (`ScreenOneStep.applies`), not once for the task.
    private(set) var oneStep = false
    /// The app the last one-step looks were in (its clicks are the ones in `knownClicks`).
    private var oneStepApp: String?
    /// Looks of this task worked one step at a time: each adds a look to the round limit.
    private var oneStepLooks = 0
    /// One step per look: the last step run, to catch the same click twice in a row.
    private var lastOneStep: ScreenStep?
    /// The click held back last round (the same click twice in a row); asked for again, Bibbles stops.
    private var heldClick: ScreenStep?
    /// One step per look: clicks that worked in this task (told to the planner, so a way through menus that
    /// worked can be replayed in one look), this round's steps, and whether this round is such a replay.
    private var knownClicks: [ScreenStep] = []
    private var roundSteps: [ScreenStep] = []
    private var replaysClicks = false
    /// Failed steps looked at again in a row, instead of ending the task (one step per look).
    private var recoveries = 0
    private var roundLimit: Int {
        max(Self.lookLimit(lastTickRound: checklist.isEmpty ? nil : lastTickRound, oneStepLooks: oneStepLooks,
                           waitLooks: jobWaitLooks), limitFloor ?? 0)
    }
    /// After the user said how to go on (Bibbles was stuck and asked): the looks and the work time it has from then.
    private var limitFloor: Int?
    private var timeFloor: TimeInterval?
    /// Work time (seconds since the start, waiting for the user left out) when a part of the task plan was last ticked.
    private var lastTickAfter: TimeInterval?
    /// The question waiting in the notch is Bibbles' own, asked because it got stuck on this part of the task plan
    /// (-1: a task without one); nil when the planner asked it, or nothing waits.
    private var stuckAsked: Int?
    /// The time this task may take: 10 minutes, or `timePerPart` from the last ticked part, up to 30 minutes.
    private var timeLimit: TimeInterval {
        max(Self.timeLimit(lastTickAfter: checklist.isEmpty ? nil : lastTickAfter), timeFloor ?? 0)
    }

    nonisolated static func timeLimit(lastTickAfter: TimeInterval?) -> TimeInterval {
        guard let lastTickAfter else { return maxDuration }
        return max(maxDuration, min(maxTaskDuration, lastTickAfter + timePerPart))
    }
    /// Looks that only waited for a job the screen showed running (a render, an export, a download).
    private var jobWaitLooks = 0
    /// Each look that only waits for a running job adds one look, up to this many (the 10-minute limit still applies).
    nonisolated static let maxWaitLooks = 10

    /// 25 looks; a look worked one step at a time does less, so each adds one, up to `oneStepRounds` (a task worked
    /// that way throughout gets 40; one look of it in Terminal before the app opened adds one, not fifteen). Once a
    /// part of the task plan is ticked, the next part may take `lookLimitPerPart` looks from there, up to 40 in all.
    /// The limit never falls below a part's own looks: 22 Dec, 9 of 10 parts were done by round 22, and when the
    /// export's render ran past 8 more looks the limit fell from 40 to 29 at round 31: stopped with the file rendering.
    nonisolated static func lookLimit(lastTickRound: Int?, oneStepLooks: Int, waitLooks: Int = 0) -> Int {
        let base = min(oneStepRounds, maxRounds + max(0, oneStepLooks))
        let parts = lastTickRound.map { max(base, min(progressingRounds, $0 + lookLimitPerPart)) } ?? base
        return parts + min(max(0, waitLooks), maxWaitLooks)
    }
    /// The look in which a part of the task plan was last ticked.
    private var lastTickRound: Int?
    /// The same for every look: one step at a time can switch on late in a task, and a lower limit then would leave
    /// no steps (steps cost nothing; looks do, and the round limit counts those).
    private var stepLimit: Int { max(Self.maxTotalSteps, roundLimit * Self.stepsPerLook) }
    /// Why Bibbles stopped by itself (shown while testing): a limit hit, or a repeat.
    private var stopReason: String?
    /// Told to the planner when it plans the same steps again on an unchanged screen.
    static let repeatLine = "REPEATING: you planned exactly the same steps as last time, and the screen hasn't changed since, "
        + "so they didn't work. Don't plan them again. Do it a different way (keys instead of clicks, a direct web address, "
        + "a menu, another action), or answer done:true if it is already done, or set needs_user if only the user can do it."

    /// Told to the planner when it plans the same steps on a screen it was on a few looks ago (with others between).
    nonisolated static func loopLine(looksAgo: Int, steps: [String]) -> String {
        "LOOP: \(looksAgo) looks ago you were on this same screen and planned exactly these steps ("
            + steps.joined(separator: ", ") + "), and the looks after them came back here, so they don't get it done. "
            + "Don't plan them again. Do it another way: press return after typing into a box (in a dialog it often presses "
            + "the main button too), keys instead of clicks, a menu or a shortcut, the value in a side panel or an inspector, "
            + "a direct web address; or answer done:true if it is already done, or set needs_user if only the user can do it."
    }

    /// The round of a look since the last ticked part with exactly these steps on exactly this screen, if any.
    nonisolated static func loopStart(steps: [ScreenStep], screen: String,
                                      seen: [(steps: [ScreenStep], screen: String, round: Int)]) -> Int? {
        seen.last { $0.screen == screen && ScreenStep.same($0.steps, steps) }?.round
    }

    /// The next look needs full thought: a new app or page, or the last part went wrong.
    /// Otherwise (same screen, all went fine) it is a routine look, planned with less thinking: faster.
    private var lookCarefully = true
    /// The last look went wrong (a step failed, the same steps on an unchanged screen, the same click twice):
    /// the next looks think at `AgentSize.stuckThinking` until a round goes through, then at
    /// `AgentSize.afterStuckThinking` (low) for the rest of the task (asked for, 21 Dec). A new app alone
    /// doesn't count: it isn't being stuck.
    private var thinkHarder = false
    private var wasStuck = false
    /// Told once per task how to let the browser read pages for Bibbles.
    /// The browser said no to reading pages by script: Accessibility only from now on.
    private static var browserScriptRefused = false
    static let maxSkipRetries = 2
    private var startedAt = Date()
    private var finishedAt: Date?

    /// How long the finished task took, in whole seconds (nil while it runs).
    var elapsedSeconds: Int? {
        finishedAt.map { max(1, Int($0.timeIntervalSince(startedAt).rounded())) }
    }
    private var work: Task<Void, Never>?
    /// The round being planned while its first steps already run (streamed rounds).
    private var streamed: StreamedScreenRound?
    private var log = AgentLogEntry(route: "agent_screen")
    /// Total steps done across all rounds (for the step budget cap).
    private var totalStepsDone = 0
    /// The AI's first plan (kept when the whole task works in one part).
    private var firstPlan: ScreenPlan?
    /// The first plan came from task memory, not the AI.
    private var usedMemory = false
    /// A connected-app task done through the apps' APIs only: no screen reading, no screenshot,
    /// no extra checking look. Turns off for good once a plan needs the screen.
    private(set) var apiOnly = false
    /// The app the task started in (task memory is per app).
    private var startBundleID: String?

    /// A final action (Send, Buy…) waiting for the user's OK, in the user's words
    /// ("Press “Send” in Mail"). The robot shows a red 1; the card asks.
    @Published private(set) var pendingConfirmation: String?
    /// Files the waiting action sends from the Mac (thumbnails in the question).
    @Published private(set) var pendingFiles: [URL] = []
    private var nextConfirm: (files: [URL], connectedApp: String?) = ([], nil)
    private var confirmation: CheckedContinuation<Bool, Never>?

    var onFinished: ((String) -> Void)?
    /// A plan is ready and waits for Start/Continue (said or clicked).
    var onWaiting: (() -> Void)?
    /// Esc while the island waits on the user (a preview, "Nothing Bibbles can do…"): close it as Close does.
    var onDismiss: (() -> Void)?
    /// This task drew on the screen: closing its island takes the drawing away.
    private(set) var drewOnScreen = false

    /// Still working or waiting: "stop" and "continue" said by voice apply to it.
    var isActive: Bool {
        switch phase {
        case .looking, .planning, .preview, .running, .needsYou: return true
        default: return false
        }
    }

    /// "stop" / "continue" said while the task is open. Returns true when handled.
    func handle(_ command: AgentVoiceCommand) -> Bool {
        if phase == .needsYou {
            if command == .proceed { continueAfterHandoff() } else { stopAtHandoff() }
            return true
        }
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
        cancelled = false
        stoppedByUser = false
        ended = false
        streamedRun = nil
        round = 1
        history = []
        checklist = ScreenChecklist()
        knownFiles = []
        skipped = []
        result = ScreenRunResult()
        totalStepsDone = 0
        modelNote = nil
        handoff = nil
        handoffPaused = false
        handoffAnswered = false
        answers = []
        handedOver = false
        handoffsDone = 0
        checks = 0
        checking = false
        verifying = false
        verifyChecks = 0
        fixPasses = 0
        fixLooksLeft = nil
        verifyGaps = []
        verifyNote = nil
        resultBox = nil
        firstLook = nil
        firstScreenText = nil
        confirmsAsked = 0
        checkerFindings = nil
        fixingSafely = false
        pressLooks = []
        toggles = []
        lookPixels = nil
        partNow = -1
        partLooks = 0
        lastTickRound = nil
        lastTickAfter = nil
        limitFloor = nil
        timeFloor = nil
        stuckAsked = nil
        helpedParts = []
        stuckHelpNext = false
        helpLadder = nil
        stuckAskLong = false
        verifyUnseen = []
        lookCloserPasses = 0
        lookingCloser = false
        appJustLaunched = false
        jobWaitNext = nil
        lastWaitChanged = false
        jobWaitLooks = 0
        answer = nil
        firstPlan = nil
        usedMemory = false
        lastLook = nil
        repeatWarnings = 0
        seenLooks = []
        loopWarnings = 0
        thinkHarder = false
        wasStuck = false
        oneStep = false
        oneStepApp = nil
        oneStepLooks = 0
        lastOneStep = nil
        heldClick = nil
        knownClicks = []
        roundSteps = []
        replaysClicks = false
        recoveries = 0
        stopReason = nil
        apiOnly = ConnectedAppRouting.isAPIOnly(request.text, among: ConnectedAppsStore.shared.connectedApps)
            && !ScreenAgentDetector.isDetailsFill(request.text)
        // The app the user was last in may have quit, or been a background helper: the task then
        // starts where the user is now (or on the desktop), never with "click into an app".
        let picked = ScreenApps.workingApp(after: app)
        if picked.from != "last" {
            Diagnostics.log("screen_agent", ["event": "appPicked", "from": picked.from, "lastWas": picked.lastWas,
                                             "app": picked.app?.bundleIdentifier ?? "none"])
        }
        app = picked.app
        startBundleID = app?.bundleIdentifier
        startedAt = Date()
        log = AgentLogEntry(route: "agent_screen", layer: layer)
        takesControl = false
        planRound()
    }

    /// Said as the agent starts working on the screen, until its first step says what it does.
    static let handsOffLine = "Please keep your hands off the mouse while I work · Esc stops me"

    /// The first step that moves the pointer or types is about to run: say hands off, once a task.
    private func noteControl(_ actions: [ScreenAction]) {
        guard !takesControl, actions.contains(where: \.takesControl) else { return }
        takesControl = true
        planSummary = Self.handsOffLine
    }
    /// Closed from the island or by voice before it ran (`cancel()`): nothing of it works any more, whatever its phase.
    private(set) var cancelled = false
    /// The user stopped it (the Stop button, "stop", Esc): the card says so, rather than a step's error.
    private(set) var stoppedByUser = false
    /// The task has ended (`finish()`): a look it stopped can't make it count as working again, and keep Esc.
    private(set) var ended = false
    /// The steps of a streamed round, while they run: Stop and Esc end them at once, also once the reply is in (the
    /// round no longer counts as streamed then, and the rest of its plan runs in the same task).
    private var streamedRun: Task<ScreenRunResult, Never>?

    /// While this is true, Esc is Bibbles' wherever it is pressed (`EscapeTap`): the task works (it looks, plans or
    /// acts). Not while it waits for the user (its plan for Start, their own turn: a code, a CAPTCHA, a question):
    /// nothing moves on screen then, and Esc is the app's as well.
    var escapeStops: Bool {
        guard !cancelled, !ended else { return false }
        switch phase {
        case .looking, .planning, .running, .stopping: return true
        default: return false
        }
    }

    /// Esc, pressed by the user (Bibbles' own Escape never comes here). A task that works stops at once, as with
    /// Stop; a plan waiting for Start closes, as with Close (as before 23 Dec). A task waiting on the user's turn
    /// stops only when Esc was pressed in the notch (`inNotch`: its answer box had the keys); elsewhere the Esc was
    /// for the app the user works in. Returns whether it did anything.
    @discardableResult
    func escape(inNotch: Bool) -> Bool {
        guard !cancelled, !ended else { return false }
        switch phase {
        case .looking, .planning, .running, .stopping:
            stop()
            return true
        case .preview:
            if let onDismiss { onDismiss() } else { cancel() }
            return true
        case .needsYou:
            guard inNotch else { return false }
            stopAtHandoff()
            return true
        default:
            return false
        }
    }

    // MARK: Look and plan

    private func planRound() {
        // A fix after a check that failed has a few looks: then the screen is checked again, finished or not.
        if let left = fixLooksLeft {
            if left <= 0, let app, !app.isTerminated {
                fixLooksLeft = nil
                verifyTask(in: app)
                return
            }
            fixLooksLeft = left - 1
        }
        // The help's looks ran out on this part, or it went wrong twice: the user is asked how to go on before another look.
        if helpLadder?.mustAsk == true {
            helpLadder?.asked()
            if askWhenStuck("help") { return }
            // Can't ask (the task's questions are used, or it is stopping): it stops here, as a stuck task did before.
            result.stopped = true
            stopReason = stopReason ?? "stuck on one part after the help model's looks too (round \(round))"
            finish()
            return
        }
        phase = .looking
        let text = request.text
        // What a step's typed values, file names and options may come from: the request and the user's answers
        // to Bibbles' questions (a name given in an answer is the user's, as if the request said it).
        let allowed = ScreenAnswer.request(text, with: answers)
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
                    self.modelNote = "Made on this Mac (no AI)"
                    self.planSummary = quick.summary
                    self.preview = ScreenPlanValidator.preview(quick, snapshot: snapshot, request: allowed, details: MyDetails())
                    self.planDone = true
                    self.log.stepsPlanned += quick.steps.count
                    self.log.stepsValid += self.preview.actions.count
                    self.phase = .preview
                    // Opening an app or a website is harmless: go straight on.
                    if !self.preview.isEmpty { self.confirm() }
                    return
                }
                // Jev sizes the task while the screen is read (not after it): one wait instead of two.
                let pendingSizing: Task<AgentSizing, Never>? = AgentSize.isOn && self.sizing == nil
                    && !ScreenAgentDetector.isDetailsFill(text) ? Task { await AgentSizer.size(for: text) } : nil
                // A connected-app task: Bibbles looks up the app's matching actions itself, so the
                // planner can run one straight away instead of spending a round asking for them.
                let pendingActions: Task<[String], Never>? = isFirst && self.apiOnly ? Task { await Self.findActions(for: text) } : nil
                // The screenshot is taken while Accessibility is read (both take time), not after it.
                let apiOnly = self.apiOnly
                let wantsScreenshot = !apiOnly
                    && !(isFirst && (ScreenQuickPlan.isOpenRequest(text) || ScreenAgentDetector.isDetailsFill(text)))
                // One step per look: the menu the last click opened has time to appear on the screenshot.
                if !isFirst, self.oneStep { try? await Task.sleep(nanoseconds: ScreenOneStep.settleNanoseconds) }
                // An app that just started shows a splash and loads: waited for here, free, not with a paid look.
                if self.appJustLaunched {
                    self.appJustLaunched = false
                    self.jobWaitNext = nil
                    let waited = await Self.waitUntilStill(app)
                    Diagnostics.log("screen_agent", ["event": "appSettled", "still": waited.still, "ms": waited.ms,
                                                     "splash": waited.splash])
                    try Task.checkCancellation()
                }
                // The last steps ended with a wait (a render, an export, a download, a page loading): the screen is
                // watched here, free, until it stops changing, rather than with a paid look every few seconds.
                if let waitOnly = self.jobWaitNext {
                    self.jobWaitNext = nil
                    let timeLeft = self.timeLimit - 60 - Date().timeIntervalSince(self.startedAt)
                    let waited = await Self.waitUntilSettled(app, waitOnly: waitOnly,
                                                             limit: min(waitOnly ? Self.jobWaitLimit : Self.pageWaitLimit, timeLeft))
                    self.lastWaitChanged = waited.changed
                    Diagnostics.log("screen_agent", ["event": "jobWait", "round": self.round, "waitOnly": waitOnly,
                                                     "changed": waited.changed, "settled": waited.settled, "ms": waited.ms])
                    if let line = Self.waitedLine(ms: waited.ms, changed: waited.changed, settled: waited.settled,
                                                  waitOnly: waitOnly) {
                        self.history.append(line)
                    }
                    try Task.checkCancellation()
                }
                let shotCenter = Self.windowCenter(of: app) ?? NSEvent.mouseLocation
                let pendingShot = wantsScreenshot ? Task.detached(priority: .userInitiated) { await Self.capture(center: shotCenter) } : nil
                var snapshot = apiOnly ? ScreenSnapshot(appName: app.localizedName ?? "this app", menus: [], controls: [], fields: [])
                    : await ScreenAX.snapshot(of: app)
                snapshot.isBrowser = ScreenSnapshot.browserIDs.contains(app.bundleIdentifier ?? "")
                // The menu items the request and the parts still to do name are described however far down they are.
                snapshot.menuWords = ScreenMenuLines.words(text + " " + self.checklist.partsLeft.joined(separator: " "))
                // The page, read through Accessibility (no setting for the user to turn on). Only when
                // that finds little, the browser's own reading, if the user happens to allow it.
                if snapshot.isBrowser, wantsScreenshot {
                    let axPage = BrowserPageAX.read(app)
                    if let axPage, BrowserPageAX.isUseful(axPage.page) {
                        snapshot.usePage(axPage.page, webArea: axPage.webArea)
                    } else {
                        var readByBrowser = false
                        if !Self.browserScriptRefused {
                            switch BrowserPageReader.read(app) {
                            case .page(let page, let webArea):
                                ScreenWebElements.clear()   // the script's items are clicked at their spot
                                snapshot.usePage(page, webArea: webArea)
                                readByBrowser = true
                            case .notAllowed:
                                Self.browserScriptRefused = true   // don't ask again this run
                            case .unavailable:
                                break
                            }
                        }
                        if !readByBrowser, let axPage { snapshot.usePage(axPage.page, webArea: axPage.webArea) }
                    }
                }
                let details = MyDetailsStore.load()
                // One step per look or not, for the app this look is in (not the one in front when the task began).
                let appKey = app.bundleIdentifier ?? app.localizedName ?? "?"
                let oneStepNow = apiOnly ? (on: false, changed: self.oneStep, otherApp: false)
                    : ScreenOneStep.decide(wasOn: self.oneStep, lastApp: self.oneStepApp, app: appKey,
                                           bundleID: app.bundleIdentifier, isBrowser: snapshot.isBrowser,
                                           controls: snapshot.controls.count)
                if oneStepNow.changed {
                    Diagnostics.log("screen_agent", ["event": "oneStep", "on": oneStepNow.on, "app": app.bundleIdentifier ?? "?",
                                                     "controls": snapshot.controls.count, "round": self.round])
                    // The last click and a held one were on another screen: the same click now isn't a repeat of them.
                    self.lastOneStep = nil
                    self.heldClick = nil
                    self.replaysClicks = false
                }
                // Clicks that worked are places in one app's window.
                if oneStepNow.otherApp { self.knownClicks = [] }
                self.oneStep = oneStepNow.on
                if oneStepNow.on {
                    self.oneStepApp = appKey
                    self.oneStepLooks += 1
                }
                // One step per look: the screen only, so the description doesn't offer scripting.
                if self.oneStep { snapshot.scriptable = false }
                self.log.filesScanned += snapshot.fields.count + snapshot.controls.count
                let plan: ScreenPlan
                var dropped: [AgentDroppedStep] = []
                // The same click held back this look (one step per look): the ladder hears of it with the look.
                var caughtNow: AgentHelpLadder.Reason?
                // The same request worked here before: reuse those steps if they all still fit this screen.
                var remembered: ScreenPlan?
                if isFirst, !apiOnly, !ScreenAgentDetector.isDetailsFill(text),
                   let saved = ScreenPlanMemory.recall(app: app.bundleIdentifier, request: text) {
                    let check = ScreenPlanValidator.preview(saved, snapshot: snapshot, request: allowed, details: details)
                    if !check.isEmpty, check.dropped.isEmpty, !check.looksAgain { remembered = saved }
                }
                if let remembered {
                    plan = remembered
                    self.usedMemory = true
                    self.madeOnMac = true
                    self.log.plannerModel = "remembered plan (no AI)"
                    self.modelNote = "Made on this Mac (no AI)"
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
                    self.modelNote = "Made on this Mac (no AI)"
                } else {
                    // A screenshot lets the planner click what Accessibility can't describe.
                    // "open the holi7 file in Downloads" needs none: faster and cheaper.
                    let capture: (jpeg: Data, frame: CGRect, pixels: ScreenPixels?)?
                    if apiOnly || (isFirst && ScreenQuickPlan.isOpenRequest(text)) {
                        capture = nil
                    } else if let pendingShot, !(snapshot.isBrowser && snapshot.controls.count < 6) {
                        capture = await pendingShot.value
                    } else {
                        // The page was still loading when the early screenshot was taken: take it again.
                        capture = await Self.screenshot(of: app)
                    }
                    let careful = isFirst || self.lookCarefully
                    snapshot.screenFrame = capture?.frame
                    self.lookPixels = capture?.pixels
                    // Pressed a second time, a button put the screen back as before its first press: on/off.
                    if let found = ScreenToggles.toggle(looks: self.pressLooks, now: capture?.pixels),
                       !self.toggles.contains(where: { ScreenToggles.same($0, found) }) {
                        self.toggles.append(found)
                        self.history.append(ScreenToggles.line(found))
                        Diagnostics.log("screen_agent", ["event": "toggleFound", "round": self.round,
                                                         "byPlace": found.point != nil])
                    }
                    // The screen before any step ran: the check finds what the task changed by comparing with it.
                    if isFirst, self.firstLook == nil, let pixels = capture?.pixels {
                        self.firstLook = (pixels, app.bundleIdentifier)
                    }
                    // Stopped while the screen was read (Esc, Stop): the task has ended, and its card stays as it is.
                    try Task.checkCancellation()
                    self.phase = .planning
                    let started = Date()
                    // Jev sizes the task once; the size picks the planner.
                    if AgentSize.isOn, self.sizing == nil {
                        let sized: AgentSizing
                        if let pendingSizing { sized = await pendingSizing.value } else { sized = await AgentSizer.size(for: text) }
                        // Excel, Word…: never the small model, however short the request sounds.
                        self.sizing = sized.raised(inApp: app.bundleIdentifier)
                        try Task.checkCancellation()
                    }
                    if let pendingActions {
                        let found = await pendingActions.value
                        self.history += found
                        if !found.isEmpty, let app = ConnectedAppRouting.app(for: text, among: ConnectedAppsStore.shared.connectedApps) {
                            self.result.connectedApp = app
                        }
                        try Task.checkCancellation()
                    }
                    let sizing = self.sizing
                    // Jev sized the task: from here the ladder says who plans each look, while help is on.
                    if self.helpLadder == nil, AgentHelp.isOn, let sizing { self.helpLadder = AgentHelpLadder(light: sizing.size == .small) }
                    var models = sizing?.size.models ?? [ModelCatalog.selected(.screenAgent), ModelCatalog.selected(.agentBackup)]
                    if let ladder = self.helpLadder {
                        // Stuck: the help model plans (its backup if it fails); a light task stuck once goes on medium.
                        models = ladder.models(light: AgentSize.small.model, medium: AgentSize.medium.model,
                                               help: AgentHelp.model, backup: AgentHelp.backup)
                    } else if self.stuckHelpNext {
                        // One part took too many looks: this one look, the hard-task model plans it (once a part).
                        self.stuckHelpNext = false
                        let hard = AgentSize.hard.model
                        if AgentSize.hardIsOn, hard.id != models.first?.id { models = [hard] }
                        Diagnostics.log("screen_agent", ["event": "stuckHelp", "round": self.round,
                                                         "model": models.first?.id ?? "?", "looks": self.partLooks])
                    }
                    // This look's guides: the app in front's, and the request's while a step used them lately or a part
                    // still to do names them (22 Dec: "test files" put the files guide in all 23 looks of a Resolve task).
                    let guidesBefore = self.guides
                    self.guides = self.guideUse.guides(
                        round: self.round, request: ScreenGuide.wanted(request: text),
                        app: ScreenGuide.wanted(appName: snapshot.appName, isBrowser: snapshot.isBrowser, scriptable: snapshot.scriptable),
                        leaving: ScreenGuide.leaving(partsLeft: self.checklist.partsLeft))
                    if self.guides != guidesBefore {
                        Diagnostics.log("screen_agent", ["event": "guides", "round": self.round,
                                                         "guides": self.guides.sorted().map(\.rawValue).joined(separator: ","),
                                                         "left": guidesBefore.subtracting(self.guides).sorted().map(\.rawValue).joined(separator: ","),
                                                         "chars": ScreenGuide.message(self.guides).count])
                    }
                    if isFirst, self.firstScreenText == nil { self.firstScreenText = snapshot.describe(details: details) }
                    let screenText = snapshot.describe(details: details)
                        + (apiOnly ? ScreenAgentPrompt.apiOnlyNote : "")
                        + (self.oneStep ? ScreenOneStep.note + ScreenOneStep.knownClicks(self.knownClicks) : "")
                        + (LiveDrawingOverlay.shared.isEmpty ? "" : ScreenQuickPlan.drawingNote)
                        + ScreenToggles.screenNote(self.toggles)
                        + (LiveSecurity.restricted(bundleID: app.bundleIdentifier, name: app.localizedName ?? "")
                            ? ScreenQuickPlan.protectedAppNote(app.localizedName ?? "The app in front") : "")
                    let history = self.history
                    let checklist = self.checklist
                    let checked = self.checkerFindings
                    let answers = self.answers
                    // Done is checked by another model (the same test as `shouldVerify`): no look only to confirm.
                    let checkedAfter = ScreenVerifier.isOn && !apiOnly && !self.lookingCloser
                        && (sizing.map { $0.size != .small } ?? true) && (checklist.items.count >= 2 || self.round > 1)
                    // The guides go in as a value: a local function can't read the session's own state.
                    func makeUserMessage(_ guides: Set<ScreenGuide>) -> String {
                        ScreenAgentPrompt.user(request: text, snapshot: screenText, history: history, checklist: checklist,
                                               guides: guides, checked: checked, checkedAfter: checkedAfter, answers: answers)
                    }
                    var userMessage = makeUserMessage(self.guides)
                    // Where a look's tokens go (lengths and counts only, never the text).
                    Diagnostics.log("screen_agent", ["event": "lookSize", "round": self.round, "message": userMessage.count,
                                                     "screen": screenText.count,
                                                     "menus": snapshot.menuSection.reduce(0) { $0 + $1.count + 1 },
                                                     "menuItems": snapshot.menus.count, "menusCut": snapshot.menusCut,
                                                     "menuMs": snapshot.menuMs,
                                                     "controls": snapshot.controls.count, "fields": snapshot.fields.count,
                                                     "guides": ScreenGuide.message(self.guides).count,
                                                     "history": ScreenAgentPrompt.compactHistory(history).count,
                                                     "shotBytes": capture?.jpeg.count ?? 0])
                    let system = ScreenAgentPrompt.system(replyLanguage: ToolGate.replyLanguageRule)
                        + ScreenAgentPrompt.connectedApps(ConnectedAppsStore.shared.connectedApps, request: text)
                    // The help: medium on all its looks (one level keeps Claude's cache). Stuck: medium until a round goes
                    // through, then low but never below the model's usual level; never stuck: the size's own.
                    let effort = self.helpLadder?.thinking
                        ?? (self.thinkHarder ? AgentSize.stuckThinking
                            : self.wasStuck ? AgentPlanner.atLeastUsual(AgentSize.afterStuckThinking, for: models.first)
                            : sizing.map { $0.size.thinking })
                    if self.thinkHarder { Diagnostics.log("screen_agent", ["event": "thinkHarder", "round": self.round]) }
                    func ask(_ message: String, models: [ModelChoice]) async throws -> (AgentPlannerReply, ScreenParseResult) {
                        try await AgentPlanner.planned(
                            system: system,
                            user: message, models: models, schema: ScreenPlanParser.schema, schemaName: "screen_plan",
                            strictSchema: ScreenPlanParser.strictSchema,
                            maxTokens: 4_000, timeLimit: 45, image: capture?.jpeg,
                            careful: careful || message != userMessage,
                            effort: effort,
                            session: .shared) { raw -> ScreenParseResult? in
                            let candidate = ScreenPlanParser.parse(raw)
                            return candidate.isValid ? candidate : nil
                        }
                    }
                    var answer: (AgentPlannerReply, ScreenParseResult)?
                    var askModels = models
                    // Streamed: the first steps run while the planner is still writing the next ones.
                    // Looking closer: the whole plan first, so a step that would change the work never runs.
                    if !self.lookingCloser, !self.fixingSafely, self.toggles.isEmpty, self.mayStream(screen: snapshot.describe(details: details)), let first = models.first {
                        self.guideAddedInStream = false
                        switch try await self.planStreamed(model: first, system: system, user: userMessage, image: capture?.jpeg,
                                                           careful: careful, effort: effort,
                                                           app: app, snapshot: snapshot, details: details) {
                        case .reply(let streamedReply, let streamedParse):
                            answer = (streamedReply, streamedParse)
                        case .fellThrough:
                            if self.guideAddedInStream {
                                // Nothing ran: the same model again, now with the guide its plan needed.
                                userMessage = makeUserMessage(self.guides)
                            } else if models.count > 1 {
                                // Nothing ran: the usual way, with the next model (as when a plan fails today).
                                askModels = Array(models.dropFirst())
                            }
                        case .endedEarly:
                            return
                        }
                    }
                    var reply: AgentPlannerReply
                    var parsed: ScreenParseResult
                    if let answer { (reply, parsed) = answer } else { (reply, parsed) = try await ask(userMessage, models: askModels) }
                    // A step used an action whose guide wasn't in the message: nothing ran; asked once more with it.
                    let missing = ScreenGuide.needed(by: parsed.plan?.steps ?? []).subtracting(self.guides)
                    if answer == nil, !missing.isEmpty {
                        self.guides.formUnion(missing)
                        self.guideUse.used(missing, round: self.round)
                        Diagnostics.log("screen_agent", ["event": "guideAdded", "round": self.round,
                                                         "guides": missing.sorted().map(\.rawValue).joined(separator: ",")])
                        userMessage = makeUserMessage(self.guides)
                        (reply, parsed) = try await ask(userMessage, models: askModels)
                    }
                    // Steps that couldn't be read and nothing usable: ask once more, saying exactly why.
                    if parsed.plan?.steps.isEmpty ?? true, !parsed.dropped.isEmpty {
                        self.dropStreamed()
                        let reasons = parsed.dropped.prefix(4).map(\.reason).joined(separator: "; ")
                        // How often a plan can't be used (22 Dec: GPT-6 went from a strict format to plain JSON).
                        Diagnostics.log("screen_agent", ["event": "planUnusable", "round": self.round, "model": reply.model.id,
                                                         "dropped": parsed.dropped.count,
                                                         "why": parsed.dropped.prefix(4).map { ScreenPlanParser.reasonKind($0.reason) }
                                                            .joined(separator: ",")])
                        self.updateLadder { $0.planUnusable(); return nil }
                        let retry = userMessage + "\n\nYour previous answer couldn't be used: \(reasons). "
                            + "Answer again with every step as an object with an \"action\" field, exactly in the format described."
                        (reply, parsed) = try await ask(retry, models: models)
                    }
                    try Task.checkCancellation()
                    guard let parsedPlan = parsed.plan else { throw AgentError.planFailed("invalid plan") }
                    self.guideUse.used(ScreenGuide.needed(by: parsedPlan.steps), round: self.round)
                    self.log.estimatedCost = (self.log.estimatedCost ?? 0) + (reply.estimatedCost ?? 0)
                    if apiOnly, parsedPlan.steps.contains(where: { !$0.worksWithoutScreen }) {
                        // This part needs the screen after all: look at it, then plan this part again.
                        self.apiOnly = false
                        self.lookCarefully = true
                        self.planRound()
                        return
                    }
                    // The help model failed and its backup planned (or the other way round): it goes on with this help.
                    if self.helpLadder?.role != .planner, let first = models.first, reply.model.id != first.id {
                        self.updateLadder { $0.secondModelAnswered(); return nil }
                    }
                    // One step per look: only the first step runs; Bibbles looks again after it.
                    var thisPlan = self.oneStep ? ScreenOneStep.first(of: parsedPlan, earlierClicks: self.knownClicks) : parsedPlan
                    if self.oneStep {
                        if ScreenOneStep.hasScript(parsedPlan) { self.history.append(ScreenOneStep.scriptsOffLine) }
                        if let heldClick = self.heldClick, let step = thisPlan.steps.first, step.repeats(heldClick) {
                            if self.askWhenStuck("click") { return }
                            self.result.stopped = true
                            self.stopReason = ScreenOneStep.stuckLine(Self.stepName(step))
                            Diagnostics.log("screen_agent", ["event": "stuckOnClick", "round": self.round])
                            self.finish()
                            return
                        }
                        self.heldClick = nil
                        if let held = ScreenOneStep.holdingRepeatedClick(thisPlan, lastStep: self.lastOneStep) {
                            self.heldClick = thisPlan.steps.first
                            thisPlan = held
                            self.history.append(ScreenOneStep.repeatedClickLine)
                            self.thinkHarder = true
                            caughtNow = .sameClick
                            Diagnostics.log("screen_agent", ["event": "heldRepeatedClick", "round": self.round])
                        }
                        // The step that runs last this look (a look may run two: type 50, then OK).
                        self.lastOneStep = thisPlan.steps.last
                        self.roundSteps = thisPlan.steps
                        self.replaysClicks = ScreenOneStep.replayLength(thisPlan.steps, earlierClicks: self.knownClicks) >= 2
                        if self.replaysClicks {
                            Diagnostics.log("screen_agent", ["event": "replayClicks", "round": self.round, "clicks": thisPlan.steps.count])
                        }
                    }
                    plan = thisPlan
                    if isFirst { self.firstPlan = parsedPlan }
                    dropped = parsed.dropped
                    self.log.planMilliseconds = (self.log.planMilliseconds ?? 0) + Int(Date().timeIntervalSince(started) * 1000)
                    self.log.plannerModel = reply.model.id + (reply.usedBackup ? " (backup)" : "")
                    let helping = self.helpLadder.map { $0.role != .planner } ?? false
                    self.modelNote = sizing.map {
                        AgentSizing.note(model: reply.model, size: $0.size, backup: reply.usedBackup || self.helpLadder?.movedUp == true,
                                         effort: effort, helping: helping)
                    } ?? reply.model.name
                }
                // The same steps again on a screen that didn't change: the last ones did nothing.
                // Once, the planner is told and tries another way; a second time, Bibbles stops (each look costs).
                let screenNow = snapshot.describe(details: details)
                let stepsNow = plan.steps
                // Only a wait, after the screen changed while Bibbles watched it: a job under way (a render, an export, a
                // download) waited for, never a repeat or a loop. 22 Dec, DaVinci Resolve: the render's second "wait" was
                // taken for a repeat, and the task stopped while the file rendered.
                let waitsForJob = ScreenStep.onlyWaits(stepsNow) && self.lastWaitChanged
                if waitsForJob { self.jobWaitLooks += 1 }
                if !stepsNow.isEmpty, !waitsForJob, let last = self.lastLook, ScreenStep.same(last.steps, stepsNow),
                   last.screen == screenNow {
                    // A wasted look: twice in a row, a stronger model plans (and is warned afresh, below).
                    self.ladderCaught(.repeated)
                    if self.repeatWarnings >= 1 {
                        let count = stepsNow.count
                        let first = plan.steps.first.map(Self.stepName) ?? ""
                        // Told once and the same again: the user is asked how to go on (or the task stops, as before).
                        if self.askWhenStuck("repeat") {
                            self.log.stepsPlanned += plan.steps.count
                            return
                        }
                        self.result.stopped = true
                        self.stopReason = "repeated the same \(count) step\(count == 1 ? "" : "s") twice and the screen didn't "
                            + "change (round \(self.round)); first step: \(first)"
                        self.log.stepsPlanned += plan.steps.count
                        self.finish()
                        return
                    }
                    self.repeatWarnings += 1
                    self.thinkHarder = true
                    self.history.append(Self.repeatLine)
                    self.lookCarefully = true
                    self.round += 1
                    if self.round > self.roundLimit {
                        self.result.stopped = true
                        self.stopReason = "reached the \(self.roundLimit)-round limit while repeating (round \(self.round - 1))"
                        self.finish()
                        return
                    }
                    self.planRound()
                    return
                }
                // The same steps on a screen seen a few looks ago, with other screens between (a dialog, the window, the
                // same dialog again): a loop the check above misses. 22 Dec, DaVinci Resolve: the same 2 steps on the
                // window and 4 in its dialog, three times over, until the 28-look limit. Told once, with harder thinking
                // and the steps not run again; another loop before a part of the task plan is ticked stops the task.
                // (A plan that moves on to a later part of the task plan is progress, never a loop.)
                let movesOn = !self.checklist.isEmpty && (plan.workingOn ?? 0) - 1 > self.checklist.current
                if !stepsNow.isEmpty, !movesOn, !waitsForJob,
                   let loopedFrom = Self.loopStart(steps: stepsNow, screen: screenNow, seen: self.seenLooks) {
                    Diagnostics.log("screen_agent", ["event": "loop", "looksAgo": self.round - loopedFrom, "round": self.round,
                                                     "warned": self.loopWarnings])
                    // A loop: a stronger model plans from the next look (and is warned afresh, below).
                    self.ladderCaught(.loop)
                    if self.loopWarnings >= 1 {
                        let count = stepsNow.count
                        if self.askWhenStuck("loop") {
                            self.log.stepsPlanned += plan.steps.count
                            return
                        }
                        self.result.stopped = true
                        self.stopReason = "went round in a loop: the same \(count) step\(count == 1 ? "" : "s") on the screen of round "
                            + "\(loopedFrom), after being told once (round \(self.round)); first step: "
                            + (stepsNow.first.map(Self.stepName) ?? "")
                        self.log.stepsPlanned += plan.steps.count
                        self.finish()
                        return
                    }
                    self.loopWarnings += 1
                    self.thinkHarder = true
                    self.history.append(Self.loopLine(looksAgo: self.round - loopedFrom, steps: stepsNow.prefix(4).map(Self.stepName)))
                    self.lookCarefully = true
                    self.round += 1
                    if self.round > self.roundLimit {
                        self.result.stopped = true
                        self.stopReason = "reached the \(self.roundLimit)-round limit in a loop (round \(self.round - 1))"
                        self.finish()
                        return
                    }
                    self.planRound()
                    return
                }
                if let last = self.lastLook, !ScreenStep.same(last.steps, stepsNow) || last.screen != screenNow { self.repeatWarnings = 0 }
                self.lastLook = (stepsNow, screenNow)
                if !stepsNow.isEmpty {
                    self.seenLooks.append((stepsNow, screenNow, self.round))
                    if self.seenLooks.count > Self.seenLooksKept { self.seenLooks.removeFirst() }
                }
                var preview = ScreenPlanValidator.preview(plan, snapshot: snapshot, request: allowed, details: details, dropped: dropped,
                                                          knownFiles: self.knownFiles)
                if self.lookingCloser {
                    let looked = ScreenVerifier.lookOnly(preview)
                    if looked.dropped.count > preview.dropped.count {
                        Diagnostics.log("verify", ["event": "lookOnlySkipped", "round": self.round,
                                                   "count": looked.dropped.count - preview.dropped.count])
                    }
                    preview = looked
                }
                if !self.toggles.isEmpty {
                    let kept = ScreenToggles.withoutToggles(preview, toggles: self.toggles)
                    if kept.dropped.count > preview.dropped.count {
                        Diagnostics.log("screen_agent", ["event": "toggleSkipped", "round": self.round,
                                                         "count": kept.dropped.count - preview.dropped.count])
                    }
                    preview = kept
                }
                // This look's screen and what it presses (once the steps are known).
                self.pressLooks.append(ScreenToggles.Look(pixels: self.lookPixels,
                                                          presses: ScreenToggles.presses(in: preview.actions)))
                self.lookPixels = nil
                if self.fixingSafely {
                    let safe = ScreenVerifier.safeFix(preview)
                    if safe.dropped.count > preview.dropped.count {
                        Diagnostics.log("verify", ["event": "safeFixSkipped", "round": self.round,
                                                   "count": safe.dropped.count - preview.dropped.count])
                    }
                    preview = safe
                }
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
                    && self.round < self.roundLimit
                if retryAfterSkip, plan.done || preview.isEmpty { self.skipRetries += 1 }
                self.planDone = plan.done && !lookAtNewApp && !preview.looksAgain && !retryAfterSkip
                self.lookCarefully = lookAtNewApp || !preview.dropped.isEmpty || preview.looksAgain
                if !plan.summary.isEmpty { self.planSummary = plan.summary }
                let wasCheck = self.checking
                self.checking = false
                // Why a task took the looks it took: what each look planned (kinds and counts only, never text).
                Diagnostics.log("screen_agent", ["event": "look", "round": self.round, "planned": plan.steps.count,
                                                 "kept": preview.actions.count, "dropped": preview.dropped.count,
                                                 "done": plan.done, "looksAgain": preview.looksAgain, "newApp": lookAtNewApp,
                                                 "check": wasCheck, "oneStep": self.oneStep,
                                                 "kinds": preview.actions.prefix(20).map(\.kindName).joined(separator: ",")])
                if let answer = plan.answer { self.answer = answer }
                if plan.done, let box = plan.resultBox { self.resultBox = box }
                let doneBefore = self.checklist.doneCount
                self.checklist.update(with: plan)
                let ticked = self.checklist.doneCount > doneBefore
                let look = AgentHelpLadder.Look(part: self.checklist.isEmpty ? nil : self.checklist.current, ticked: ticked,
                                                onlyWaits: ScreenStep.onlyWaits(plan.steps), done: plan.done,
                                                oneStep: self.oneStep, caught: caughtNow)
                self.updateLadder { $0.looked(look) }
                if ticked {
                    self.lastTickRound = self.round
                    self.lastTickAfter = Date().timeIntervalSince(self.startedAt)
                    // A part done: what came before it is no loop.
                    self.seenLooks = []
                    self.loopWarnings = 0
                }
                // A look that only waits (for a render, an export) isn't a try at the part: no hard-model look for it.
                if !ScreenStep.onlyWaits(plan.steps) { self.countPartLook(done: plan.done) }
                if self.taskTitle == nil, let title = plan.title { self.taskTitle = title }
                self.preview = preview
                if let live = self.streamed {
                    // A streamed round: the steps that ran early were checked as this plan's first ones.
                    self.streamed = nil
                    if let run = live.run {
                        if !preview.isEmpty, !(AgentSettings.askBeforeStart && (isFirst || preview.needsApproval)) {
                            // The rest runs after them, under today's rules (final actions still ask).
                            live.pipeline.replyEnded(lines: preview.lines.map(\.text), actions: preview.actions)
                        } else {
                            live.pipeline.stop("the rest of the plan waits for you")
                        }
                        await self.finishStreamed(live, run: run, lines: preview.lines.map(\.text))
                        return
                    }
                    live.pipeline.stop("nothing ran early")
                }
                if let handoff = plan.needsUser, preview.isEmpty {
                    // A code, a CAPTCHA…: the user's turn. Bibbles waits and carries on after.
                    self.enterHandoff(handoff)
                } else if preview.isEmpty, retryAfterSkip {
                    self.round += 1
                    self.planRound()
                } else if preview.isEmpty, !isFirst {
                    // "Done" with nothing left to do: unless the page now waits for a code, a CAPTCHA…
                    // This look compared the finished screen with the request (the prompt's "done" rule), so it is
                    // the check: 21 Dec, Figma, a look said done with no steps and a check look said it again.
                    if plan.done, self.result.firstError == nil, !self.result.stopped {
                        self.finishOrHandOff(after: [], seenText: snapshot.pageText, checked: true)
                    } else {
                        self.finish()
                    }
                } else if preview.isEmpty, preview.dropped.isEmpty, plan.done, !(plan.answer ?? "").isEmpty {
                    // Nothing to do on the screen, only an answer: show it, not "Nothing Bibbles can do safely here".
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
                // Stopped or closed while a model was asked: the task has ended already (its card says so).
                if self.stoppedByUser || self.cancelled || Task.isCancelled { return }
                if isFirst {
                    self.phase = .failed(error.localizedDescription)
                    AgentLog.shared.record(self.log)
                } else {
                    // Earlier rounds did change things: the card mustn't say nothing was changed.
                    let problem: String
                    if case AgentError.planFailed(let detail) = error {
                        problem = "Bibbles couldn't plan the next step (\(detail)). What it did before stays as it is."
                    } else {
                        problem = error.localizedDescription
                    }
                    self.result.firstError = self.result.firstError ?? problem
                    self.finish()
                }
            }
        }
    }

    /// The screen under the app's window, as JPEG, plus where that display is.
    private static func screenshot(of app: NSRunningApplication) async -> (jpeg: Data, frame: CGRect, pixels: ScreenPixels?)? {
        let center = windowCenter(of: app) ?? NSEvent.mouseLocation
        return await Task.detached(priority: .userInitiated) { await capture(center: center) }.value
    }

    /// Capture, grid and JPEG off the main thread, so reading Accessibility can go on meanwhile.
    /// `pixels`: the same screen small and grey (no grid), to find later what the task changed.
    nonisolated private static func capture(center: CGPoint) async -> (jpeg: Data, frame: CGRect, pixels: ScreenPixels?)? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        guard let capture = try? await ScreenCaptureService().captureDisplayOverview(cursor: center, maximumLongEdgePixels: 1_600),
              let jpeg = NSBitmapImageRep(cgImage: ScreenGrid.overlay(capture.image) ?? capture.image)
                .representation(using: .jpeg, properties: [.compressionFactor: 1.0])
        else { return nil }
        return (jpeg, capture.descriptor.displayFrameInQuartzPoints, ScreenPixels.make(from: capture.image))
    }

    /// A just-started app (DaVinci Resolve, Xcode, Photoshop) shows a splash and loads for many seconds; 22 Dec, the
    /// look after opening one only said "wait" (a paid look). Bibbles waits itself until the app has a window and
    /// the screen stays still for about two seconds, at most 20 seconds; the planner looks after that.
    static let launchWaitLimit: TimeInterval = 20
    /// A still window with no close button and no control is a splash (DaVinci Resolve's stays still for seconds
    /// while it loads): waited past, up to this long from the start.
    static let splashWaitLimit: TimeInterval = 14

    private static func waitUntilStill(_ app: NSRunningApplication) async -> (still: Bool, ms: Int, splash: Bool) {
        let started = Date()
        var last: ScreenPixels?
        var stillLooks = 0
        var splash = false
        while Date().timeIntervalSince(started) < launchWaitLimit, !Task.isCancelled, !app.isTerminated {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let center = windowCenter(of: app) else {
                last = nil
                stillLooks = 0
                continue
            }
            guard let pixels = await Task.detached(priority: .utility, operation: { await stillPixels(center: center) }).value
            else { break }
            if let previous = last, ScreenPixels.changedBox(before: previous, after: pixels) == nil {
                stillLooks += 1
            } else {
                stillLooks = 0
            }
            last = pixels
            if stillLooks >= 2 {
                if isWorkWindow(of: app) || Date().timeIntervalSince(started) >= splashWaitLimit {
                    return (true, Int(Date().timeIntervalSince(started) * 1000), splash)
                }
                splash = true
            }
        }
        return (false, Int(Date().timeIntervalSince(started) * 1000), splash)
    }

    /// A wait at the end of a look's steps is watched, free: until the screen has stopped changing (a render, an export,
    /// a download or a page that finished), at most `jobWaitLimit` when the look only waited (for a job it saw running)
    /// and `pageWaitLimit` after other steps. When the look only waited, the screen must be still for `jobQuiet` (a slow
    /// progress bar moves less often than a page loads), and a screen that doesn't change at all is watched at least
    /// `jobWaitAtLeast`. 22 Dec, DaVinci Resolve: the render was waited for with a paid look every 3 seconds, the second
    /// taken for a repeat, and the task stopped mid-render.
    nonisolated static let jobWaitLimit: TimeInterval = 60
    nonisolated static let pageWaitLimit: TimeInterval = 20
    nonisolated static let jobWaitAtLeast: TimeInterval = 6
    nonisolated static let jobQuiet: TimeInterval = 4
    nonisolated static let pageQuiet: TimeInterval = 1.6
    /// The menu bar (its clock) is left out of what counts as a change.
    nonisolated static let watchedArea = CGRect(x: 0, y: 0.04, width: 1, height: 0.96)

    private static func waitUntilSettled(_ app: NSRunningApplication, waitOnly: Bool,
                                         limit: TimeInterval) async -> (changed: Bool, settled: Bool, ms: Int) {
        let started = Date()
        func elapsed() -> TimeInterval { Date().timeIntervalSince(started) }
        // Compared with the screen as it was at the last change (not just the look before), so a bar that moves a
        // little at a time still counts once it has moved enough; a blinking caret never does (one block is noise).
        var reference: ScreenPixels?
        var changedAt: TimeInterval = 0
        var changed = false
        while elapsed() < limit, !Task.isCancelled, !app.isTerminated {
            let center = windowCenter(of: app) ?? NSEvent.mouseLocation
            guard let pixels = await Task.detached(priority: .utility, operation: { await stillPixels(center: center) }).value
            else { break }
            if let before = reference, ScreenPixels.changedBox(before: before, after: pixels, within: watchedArea) != nil {
                changed = true
                changedAt = elapsed()
                reference = pixels
            }
            if reference == nil { reference = pixels }
            if settled(sinceChange: elapsed() - changedAt, changed: changed, elapsed: elapsed(), waitOnly: waitOnly) {
                return (changed, true, Int(elapsed() * 1000))
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        return (changed, false, Int(elapsed() * 1000))
    }

    /// Settled: still long enough since the last change; a screen that never changed, once the least time has passed.
    nonisolated static func settled(sinceChange: TimeInterval, changed: Bool, elapsed: TimeInterval, waitOnly: Bool) -> Bool {
        guard sinceChange >= (waitOnly ? jobQuiet : pageQuiet) else { return false }
        return changed || !waitOnly || elapsed >= jobWaitAtLeast
    }

    /// nil unless every step ran and the last one was a wait; true when they all were waits.
    nonisolated static func endsWithWait(_ actions: [ScreenAction], done: Int, wentWrong: Bool) -> Bool? {
        guard !wentWrong, let last = actions.last, done >= actions.count, case .wait = last else { return nil }
        return actions.allSatisfy { if case .wait = $0 { return true } else { return false } }
    }

    nonisolated static let waitedPrefix = "Waited "

    /// What the planner is told after a watched wait (no screen text): only when the look only waited, or a job ran.
    nonisolated static func waitedLine(ms: Int, changed: Bool, settled: Bool, waitOnly: Bool) -> String? {
        guard waitOnly || (changed && ms >= 5_000) else { return nil }
        let seconds = max(1, Int((Double(ms) / 1_000).rounded()))
        if !changed { return waitedPrefix + "\(seconds) s and the screen didn't change" }
        return waitedPrefix + "\(seconds) s" + (settled ? " while the screen changed, until it stopped changing"
            : " and the screen was still changing (it may still be working: wait again if it shows progress)")
    }

    /// The app's front window is one a person works in, not a splash: it has a close button, or a button, a box or
    /// a link a few levels down (in any app: a splash is a picture).
    private static func isWorkWindow(of app: NSRunningApplication) -> Bool {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute) ?? ScreenAX.element(appElement, kAXMainWindowAttribute)
        else { return false }
        if ScreenAX.element(window, kAXCloseButtonAttribute) != nil { return true }
        var queue = ScreenAX.children(window).map { ($0, 1) }
        var read = 0
        while !queue.isEmpty, read < 300 {
            let (element, depth) = queue.removeFirst()
            read += 1
            let role = ScreenAX.string(element, kAXRoleAttribute) ?? ""
            if ScreenAX.controlRoles.contains(role) || ScreenAX.textRoles.contains(role) { return true }
            if depth < 4 { queue.append(contentsOf: ScreenAX.children(element).map { ($0, depth + 1) }) }
        }
        return false
    }

    /// The screen small and grey (Bibbles' own windows left out), only to see whether it still changes.
    nonisolated private static func stillPixels(center: CGPoint) async -> ScreenPixels? {
        guard CGPreflightScreenCaptureAccess(),
              let capture = try? await ScreenCaptureService().captureDisplayOverview(cursor: center, maximumLongEdgePixels: 800)
        else { return nil }
        return ScreenPixels.make(from: capture.image)
    }

    /// The front window's centre in AppKit coordinates (picks the display to capture).
    private static func windowCenter(of app: NSRunningApplication) -> CGPoint? {
        windowFrame(of: app).map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// The front window in AppKit coordinates (origin bottom-left).
    private static func windowFrame(of app: NSRunningApplication) -> CGRect? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute),
              let rawPosition = ScreenAX.value(window, kAXPositionAttribute), let rawSize = ScreenAX.value(window, kAXSizeAttribute),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeBitCast(rawPosition, to: AXValue.self), .cgPoint, &position)
        AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize, &size)
        return CGRect(x: position.x, y: ScreenGeometry.primaryHeight - (position.y + size.height), width: size.width, height: size.height)
    }

    // MARK: Asking before final actions

    /// Waits for the user's answer in the card (or by voice); Stop or Cancel answers no.
    private func askUser(_ action: String, in app: NSRunningApplication) async -> Bool {
        confirmsAsked += 1
        answerConfirmation(false)   // never two questions at once
        // A connected-app action runs through the app's API, not in the app on screen ("… in Finder").
        pendingConfirmation = nextConfirm.connectedApp != nil ? action : action + " in " + (app.localizedName ?? "this app")
        pendingFiles = nextConfirm.files
        nextConfirm = ([], nil)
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
        // Only when one is waiting: setting it again re-published it, and the island (watching it)
        // showed itself again right after Close hid it, so Close seemed to do nothing (20 Dec).
        guard let waiting = confirmation else { if pendingConfirmation != nil { pendingConfirmation = nil }; return }
        confirmation = nil
        pendingConfirmation = nil
        pendingFiles = []
        waiting.resume(returning: yes)
    }

    // MARK: Run

    /// Start / Continue: the only way anything happens on screen.
    func confirm() {
        guard phase == .preview, !preview.isEmpty, let app else { return }
        let executor = prepareExecutor()
        let actions = preview.actions
        let lines = preview.lines.map(\.text)
        phase = .running(done: 0, total: actions.count)
        noteControl(actions)
        let roundStarted = Date()
        work = Task { [weak self] in
            let roundResult = await executor.run(actions, in: app) { done, total in
                self?.phase = .running(done: done, total: total)
            }
            guard let self else { return }
            self.afterRun(roundResult, actions: actions, lines: lines, roundStarted: roundStarted)
        }
    }

    /// The executor for this round: the step budget left, and its questions asked in the agent card.
    private func prepareExecutor() -> ScreenExecutor {
        let executor = self.executor ?? ScreenExecutor(inserter: inserter)
        executor.stepBudget = max(0, stepLimit - totalStepsDone)
        executor.clicksByPlace = oneStep
        executor.checksReplayedClicks = oneStep && replaysClicks
        executor.confirm = { [weak self] action, app in
            guard let self else { return false }
            return await self.askUser(action, in: app)
        }
        executor.aboutNextConfirm = { [weak self] files, connectedApp in self?.nextConfirm = (files, connectedApp) }
        self.executor = executor
        return executor
    }

    /// After a round's steps ran: what they did goes in the history, then the task ends or the next look starts.
    private func afterRun(_ roundResult: ScreenRunResult, actions: [ScreenAction], lines: [String], roundStarted: Date) {
        var roundResult = roundResult
        // Esc came while the steps ran: the user stopped it, even before the stop itself got here.
        if roundResult.escaped { stoppedByUser = true }
        if actions.contains(where: { if case .draw(let drawing) = $0 { return !drawing.clear } else { return false } }) {
            drewOnScreen = true
        }
        // A step that failed is looked at again (another way), rather than ending the task: one step per look, and
        // since 21 Dec every round too (Figma: one click that didn't go through ended the whole task).
        var failedLine: String?
        if ScreenStepRecovery.recovers(roundResult.firstError, stoppedByUser: phase == .stopping || stoppedByUser
                                                  || (executor?.stopRequested ?? false), inARow: recoveries),
           let problem = roundResult.firstError {
            if ScreenStepRecovery.countsInARow(problem) { recoveries += 1 }
            let at = roundResult.done - 1
            failedLine = ScreenStepRecovery.line(step: lines.indices.contains(at) ? lines[at] : nil, problem: problem)
            roundResult.firstError = nil
            roundResult.stopped = false
            planDone = false
            Diagnostics.log("screen_agent", ["event": "stepRecovered", "round": round, "inARow": recoveries,
                                             "step": actions.indices.contains(at) ? actions[at].kindName : "unknown",
                                             "why": ScreenStepRecovery.kind(of: problem)])
        } else if roundResult.firstError == nil {
            recoveries = 0
        }
        // Stuck → think harder on the next looks; a round that went through after that → low thinking.
        let wentWrong = failedLine != nil || roundResult.failed > 0 || roundResult.firstError != nil
        if wentWrong {
            thinkHarder = true
        } else if roundResult.done > 0, thinkHarder {
            thinkHarder = false
            wasStuck = true
        }
        // A round that went wrong is a bad look (two in a row: a stronger model); one that went through ends a run of them.
        // Not a round the user stopped: the step it cut short didn't go wrong, and no next look follows.
        if !stoppedByUser {
            updateLadder { $0.roundEnded(wentWrong: wentWrong, progressed: roundResult.done > 0); return nil }
        }
        // Clicks that worked, where they were: a way through menus can be replayed later.
        if oneStep, actions.count == roundSteps.count {
            let worked = roundResult.done - (failedLine == nil && roundResult.firstError == nil ? 0 : 1)
            for step in roundSteps.prefix(max(0, worked)) { ScreenOneStep.remember(step, in: &knownClicks) }
            // A step that failed didn't run: the same-click-twice check compares with the last one that did.
            if failedLine != nil { lastOneStep = worked > 0 ? roundSteps[worked - 1] : nil }
        }
        self.merge(roundResult)
        if let switched = roundResult.switchedApp { self.app = switched }
        if roundResult.launchedApp { self.appJustLaunched = true }
        // Steps that ended with a wait that ran (a render, an export, a download, a page): the next look first watches
        // the screen, free, until it stops changing.
        self.lastWaitChanged = false
        self.jobWaitNext = Self.endsWithWait(actions, done: roundResult.done, wentWrong: wentWrong || roundResult.stopped)
        // Pauses are not steps: left out of the count and of what the next look reads.
        let ran = failedLine == nil ? roundResult.done : roundResult.done - 1
        self.history += lines.prefix(max(0, ran)).filter { !$0.hasPrefix("Wait ") }
        if let failedLine { self.history.append(failedLine) }
        // What a web search found: the next look plans with it (kept in full).
        self.history += roundResult.foundOnWeb
        // Boxes the app read back after typing, with the part of the task being worked on: for the planner and the check.
        let part = self.checklist.items.indices.contains(self.checklist.current) ? self.checklist.items[self.checklist.current] : nil
        let readBack = roundResult.readBack.map { $0 + (part.map { " (for “\($0)”)" } ?? "") }
        self.history += readBack
        self.readBackLines += readBack
        self.knownFiles += roundResult.knownFiles
        self.totalStepsDone += roundResult.done - roundResult.waits
        self.log.executeMilliseconds = (self.log.executeMilliseconds ?? 0) + Int(Date().timeIntervalSince(roundStarted) * 1000)
        let outOfTime = Date().timeIntervalSince(self.startedAt) > self.timeLimit
        // A list opened that Bibbles couldn't pick from: look again before going on.
        if roundResult.looksAgain || roundResult.failed > 0 || roundResult.switchedApp != nil { self.lookCarefully = true }
        if roundResult.looksAgain {
            self.planDone = false
            if let notShown = roundResult.notShown {
                self.history.append("“\(notShown)” didn't show after the step before it, so it wasn't pressed: "
                                    + "look at what opened and pick from what is on screen now")
            } else {
                self.history.append("Typing opened a list of suggestions that Bibbles couldn't pick from: click the right one first")
            }
        }
        let outOfBudget = self.totalStepsDone >= self.stepLimit
        // The looks or the time ran out with the task not done (one part going nowhere: a long task that keeps ticking
        // parts gets more of both): the user is asked how to go on, rather than the task stopping halfway.
        if !self.planDone, !roundResult.stopped, !self.stoppedByUser, roundResult.firstError == nil, !outOfBudget,
           self.round >= self.roundLimit || outOfTime, self.askWhenStuck(outOfTime ? "time" : "looks") {
            return
        }
        if roundResult.stopped || roundResult.firstError != nil || self.planDone || self.round >= self.roundLimit || outOfTime || outOfBudget
            || self.stoppedByUser {
            if !self.planDone, self.round >= self.roundLimit || outOfTime {
                self.result.stopped = true
                self.stopReason = outOfTime ? "reached the \(Int(self.timeLimit / 60))-minute limit (round \(self.round))"
                    : "reached the \(self.roundLimit)-round limit (round \(self.round))"
            }
            if outOfBudget, !self.planDone {
                self.result.stopped = true
                if self.result.firstError == nil {
                    self.result.firstError = "reached the \(self.stepLimit)-step limit (round \(self.round))"
                }
            }
            if self.planDone, !self.result.stopped, !self.stoppedByUser, self.result.firstError == nil {
                // "Done" — unless the page now waits for a code or a check only the user can do.
                self.finishOrHandOff(after: actions)
            } else {
                self.finish()
            }
        } else {
            self.round += 1
            self.planRound()
        }
    }

    // MARK: Streamed rounds

    /// Streamed rounds can be turned off for testing (defaults write … bibbles.dev.streamedRounds -bool NO).
    static var streamsRounds: Bool { UserDefaults.standard.object(forKey: "bibbles.dev.streamedRounds") as? Bool ?? true }

    /// A round streams only where today's rules run it straight on: no Start to wait for
    /// (Ask before starting is off), a screen to work on, and not a repeat of the last look
    /// (that check compares whole plans, so its round waits for the whole reply).
    private func mayStream(screen: String) -> Bool {
        guard Self.streamsRounds, !apiOnly, !oneStep, !AgentSettings.askBeforeStart else { return false }
        if let last = lastLook, last.screen == screen { return false }
        // A screen seen before since the last ticked part: the loop check needs the whole plan too.
        if seenLooks.contains(where: { $0.screen == screen }) { return false }
        return true
    }

    enum StreamedOutcome {
        /// The whole reply arrived and reads as a plan: today's code goes on with it
        /// (`streamed` still holds the steps that ran or wait to run).
        case reply(AgentPlannerReply, ScreenParseResult)
        /// Nothing ran: plan the usual way.
        case fellThrough
        /// Steps ran, then the reply broke off or was stopped: the round ended with what ran.
        case endedEarly
    }

    /// Asks the first model with its reply streamed. Each step goes through the parser and the
    /// validator as part of the plan so far; the ones today's rules would run straight away run at
    /// once, in order, on the same executor. The reply is read whole at the end as today.
    private func planStreamed(model: ModelChoice, system: String, user: String, image: Data?, careful: Bool, effort: String?,
                              app: NSRunningApplication, snapshot: ScreenSnapshot, details: MyDetails) async throws -> StreamedOutcome {
        let request = ScreenAnswer.request(self.request.text, with: answers)
        let knownFiles = self.knownFiles
        let live = StreamedScreenRound()
        let guides = self.guides
        live.pipeline = StreamedPipeline<ScreenAction>(check: { [weak self] elements in
            let (allSteps, dropped) = ScreenPlanParser.steps(from: elements)
            // A step whose action guide isn't in the message waits: nothing from it on runs early.
            let needsGuide = allSteps.firstIndex { step in
                guard let guide = ScreenGuide.guide(for: step) else { return false }
                return !guides.contains(guide)
            }
            let steps = needsGuide.map { Array(allSteps.prefix($0)) } ?? allSteps
            let preview = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: steps, done: false), snapshot: snapshot,
                                                      request: request, details: details, dropped: dropped, knownFiles: knownFiles)
            // The island shows the steps as they arrive.
            if !preview.isEmpty { self?.preview = preview }
            let problem: String? = needsGuide != nil ? "a step needs its guide"
                : !preview.dropped.isEmpty ? "a step was skipped"
                : preview.looksAgain ? "Bibbles looks again before the next steps" : nil
            return (StreamedRound.Check(lines: preview.lines.map(\.text), asksFirst: preview.lines.map(\.asksFirst), problem: problem), preview.actions)
        }, cancelStream: { [weak live] in live?.stream?.cancel() })
        self.streamed = live
        var parser = StreamedPlanParser(limit: ScreenPlanParser.maxSteps)
        var fed = 0
        let onText: @MainActor (String) -> Void = { [weak self, weak live] text in
            guard let self, let live, live.pipeline.mayRun else { return }
            let utf8 = text.utf8
            guard utf8.count > fed else { return }
            let chunk = String(decoding: utf8.dropFirst(fed), as: UTF8.self)
            fed = utf8.count
            for event in parser.feed(chunk) {
                switch event {
                case .step(_, let json): live.pipeline.add(StreamedPlanParser.object(json) ?? json)
                case .unreadable: live.pipeline.add("(not a step)")
                }
            }
            if live.run == nil, !live.pipeline.releasedActions.isEmpty { self.startStreamedRun(live, app: app) }
        }
        live.stream = Task { @MainActor in
            try await AgentPlanner.askStreamed(model: model, system: system, user: user, session: .shared,
                                               schema: ScreenPlanParser.schema, schemaName: "screen_plan",
                                               strictSchema: ScreenPlanParser.strictSchema, maxTokens: 4_000, image: image,
                                               careful: careful, effort: effort, onText: onText)
        }
        // The same time limit as a whole reply (45 s); steps that already ran are kept.
        let watchdog = Task { @MainActor [weak live] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            live?.stream?.cancel()
        }
        defer { watchdog.cancel() }
        do {
            guard let stream = live.stream else { throw CancellationError() }
            let reply = try await stream.value
            let parsed = ScreenPlanParser.parse(reply.text)
            guard parsed.isValid, live.pipeline.mayRun else { throw AgentError.planFailed("the streamed plan couldn't be used") }
            // Its steps use an action whose guide wasn't in the message: the guide goes in, and this part is asked
            // again with it (what ran early stays done).
            let missing = ScreenGuide.needed(by: parsed.plan?.steps ?? []).subtracting(guides)
            if !missing.isEmpty {
                self.guides.formUnion(missing)
                self.guideUse.used(missing, round: round)
                self.guideAddedInStream = true
                Diagnostics.log("screen_agent", ["event": "guideAdded", "round": round, "streamed": true,
                                                 "guides": missing.sorted().map(\.rawValue).joined(separator: ",")])
                live.pipeline.stop("its next steps needed a guide, now added")
                throw AgentError.planFailed("a guide was missing")
            }
            return .reply(reply, parsed)
        } catch {
            let reason: String
            if case .stopped(let why) = live.pipeline.end { reason = why } else { reason = "the planner's reply broke off" }
            live.pipeline.stop(reason)
            self.streamed = nil
            guard let run = live.run else {
                if Task.isCancelled { throw CancellationError() }
                return .fellThrough
            }
            self.log.stepsValid += live.pipeline.releasedActions.count
            await finishStreamed(live, run: run, lines: nil)
            return .endedEarly
        }
    }

    /// The executor starts on the first released step and takes the next as each is released.
    private func startStreamedRun(_ live: StreamedScreenRound, app: NSRunningApplication) {
        let executor = prepareExecutor()
        let pipeline = live.pipeline!
        live.firstStep = Date()
        phase = .running(done: 0, total: pipeline.releasedActions.count)
        var screen: String?
        live.run = Task { @MainActor [weak self] in
            let result = await executor.run(pipeline.actions, total: { pipeline.releasedActions.count }, in: app, mayRun: { action in
                guard pipeline.mayRun else { return false }
                self?.noteControl([action])
                // Once the whole reply is in, its steps run as a whole plan does today.
                guard !pipeline.replyIn, !action.isOffScreen else { return true }
                // The next steps were written for the screen as it was: a new window, a sheet or another
                // app in front means they may not fit any more. Stop, and look again.
                let now = Self.screenKey(app)
                // A press of what the step before opens expects a new window or menu: it waits for its own
                // button by name. The steps after it compare with the screen as it is now.
                if case .pressWhenShown = action {
                    screen = now
                    return true
                }
                if let screen, screen != now {
                    pipeline.stop("the screen changed before the next step")
                    return false
                }
                screen = now
                return true
            }) { done, total in
                self?.phase = .running(done: done, total: total)
            }
            pipeline.executorEnded()
            return result
        }
        streamedRun = live.run
    }

    /// The app in front, how many windows the app has, and whether its window shows a sheet.
    private static func screenKey(_ app: NSRunningApplication) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let windows = (ScreenAX.value(element, kAXWindowsAttribute) as? [AXUIElement])?.count ?? 0
        let sheets = ScreenAX.element(element, kAXFocusedWindowAttribute)
            .flatMap { ScreenAX.value($0, kAXChildrenAttribute) as? [AXUIElement] }?
            .filter { ScreenAX.string($0, kAXRoleAttribute) == "AXSheet" }.count ?? 0
        return "\(front)|\(windows)|\(sheets)"
    }

    /// Waits for the streamed round's steps, then goes on as after any round. Stopped early, the
    /// task isn't done: the next look plans the rest, told why.
    private func finishStreamed(_ live: StreamedScreenRound, run: Task<ScreenRunResult, Never>, lines: [String]?) async {
        let roundResult = await run.value
        var ranLines = lines ?? live.pipeline.released
        if case .stopped(let why) = live.pipeline.end {
            ranLines = live.pipeline.released
            planDone = false
            lookCarefully = true
            if !roundResult.stopped, roundResult.firstError == nil { history.append("Stopped early: \(why)") }
        }
        afterRun(roundResult, actions: live.pipeline.releasedActions, lines: ranLines, roundStarted: live.firstStep ?? live.started)
    }

    /// The round is planned the usual way after all: nothing of the stream runs.
    private func dropStreamed() {
        guard let live = streamed, live.run == nil else { return }
        live.pipeline.stop("planned again")
        streamed = nil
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
        result.connectedApp = part.connectedApp ?? result.connectedApp
        result.connectedLink = part.connectedLink ?? result.connectedLink
        result.madeTables += part.madeTables
        result.foundOnWeb += part.foundOnWeb
        result.readBack += part.readBack
    }

    func stop() {
        answerConfirmation(false)
        let live = streamed
        live?.pipeline.stop("you stopped it")
        switch phase {
        case .running, .stopping:
            stoppedByUser = true
            executor?.stop()
            // At once: a wait (a pause, a page loading, a job to finish) ends now rather than running out, and the
            // round ends with what ran (`afterRun` finishes the task).
            live?.run?.cancel()
            streamedRun?.cancel()
            work?.cancel()
            phase = .stopping
        case .looking, .planning:
            stoppedByUser = true
            work?.cancel()
            result.stopped = true
            finish()
        case .needsYou:
            stopAtHandoff()
        default:
            break
        }
    }

    // MARK: The user's turn (codes, CAPTCHAs, passwords…)

    /// After a "done" part that pressed something in a browser (or a page with code boxes):
    /// one look, no AI, for "Verify your email", a code, a CAPTCHA… Else the task is done.
    /// `seenText`: the page text the planner just saw (when it said done with nothing left).
    private func finishOrHandOff(after actions: [ScreenAction], seenText: String = "", checked: Bool = false) {
        // A longer task: look once more and check the screen shows it all before saying Done (when other models
        // check it instead, verifyTask, that look isn't taken).
        if !checked, !shouldVerify, shouldCheck {
            checks += 1
            checking = true
            history.append(Self.checkLine)
            planDone = false
            lookCarefully = true
            round += 1
            planRound()
            return
        }
        // Connected apps answer through their APIs: nothing on screen to check.
        guard let app, !app.isTerminated, handoffsDone < 2, !apiOnly else { finishDone(); return }
        // Only a sign-in, a submit, a "Continue"… can lead to a code or CAPTCHA page: after anything
        // else, done is done (no waiting). Nothing pressed (the planner said done on what it saw): one look now.
        guard actions.isEmpty || Self.mayLeadToUserStep(actions) else { finishDone(); return }
        let isBrowser = ScreenSnapshot.browserIDs.contains(app.bundleIdentifier ?? "")
        let looks = actions.isEmpty ? 1 : 2
        phase = .looking
        work = Task { [weak self] in
            // The next page may still be loading: look twice before calling it done.
            for attempt in 0..<looks {
                let pause: UInt64 = actions.isEmpty ? 0 : attempt == 0 ? 1_200_000_000 : 1_500_000_000
                if pause > 0 { try? await Task.sleep(nanoseconds: pause) }
                guard let self, !Task.isCancelled else { return }
                let scan = ScreenCodeBoxes.scan(in: app)
                guard !Task.isCancelled else { return }
                let text = attempt == 0 ? seenText + "\n" + scan.text : scan.text
                if isBrowser || scan.boxes != nil, scan.boxes?.isFilled != true,
                   let handoff = ScreenHandoff.detect(screenText: text, codeBoxes: scan.boxes?.elements.count ?? 0) {
                    self.enterHandoff(handoff)
                    return
                }
                if !isBrowser { break }
            }
            self?.finishDone()
        }
    }

    // MARK: verifyTask

    /// Done, as far as the planner can tell: another model checks the screen first, when it is a task to check.
    private func finishDone() {
        guard shouldVerify, let app else { finish(); return }
        verifyTask(in: app)
    }

    /// The tasks the planner checked itself before (several parts or looks), with a screen that may be looked at
    /// and time left; after a fix, always.
    private var shouldVerify: Bool {
        guard ScreenVerifier.isOn, let app, !app.isTerminated, !madeOnMac, !apiOnly, !handedOver,
              result.firstError == nil, !result.stopped, LiveSecurity.captureAllowed(app),
              verifyChecks < ScreenVerifier.maxChecks,
              Date().timeIntervalSince(startedAt) < timeLimit - 20 else { return false }
        if verifyChecks > 0 { return true }
        return (sizing.map { $0.size != .small } ?? true) && (checklist.items.count >= 2 || round > 1)
    }

    /// Looks at the finished screen (sharp crops of where the work is, the whole screen small, its text) and asks the
    /// checkers about it; the deciding one's answer says Done, or what to fix.
    private func verifyTask(in app: NSRunningApplication) {
        lookingCloser = false
        verifyChecks += 1
        let check = verifyChecks
        verifying = true
        phase = .looking
        let text = ScreenAnswer.request(RequestText.clipped(request.text), with: answers)
        let plannerBox = resultBox
        let before = firstLook?.bundleID == app.bundleIdentifier ? firstLook?.pixels : nil
        let beforeText = firstScreenText
        work = Task { [weak self] in
            // The last step's animation (a menu closing, a layer moving) settles first.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            let center = Self.windowCenter(of: app) ?? NSEvent.mouseLocation
            let window = Self.windowFrame(of: app)
            let pendingShot = Task.detached(priority: .userInitiated) { await ScreenVerifier.capture(center: center) }
            let snapshot = await ScreenAX.snapshot(of: app)
            let screenText = ScreenVerifier.trimmedText(now: snapshot.describe(details: MyDetailsStore.load()), before: beforeText)
                + ScreenReadBack.forChecker(self.readBackLines)
            let shot = await pendingShot.value
            guard !Task.isCancelled else { return }
            guard let shot else { self.verified(nil, check: check); return }
            let windowBox = window.flatMap { ScreenVerifier.normalized(appKit: $0, in: shot.display) }
            let prepared = await Task.detached(priority: .userInitiated) {
                ScreenVerifier.prepare(shot, plannerBox: plannerBox, before: before, window: windowBox)
            }.value
            guard !Task.isCancelled else { return }
            guard !prepared.pictures.isEmpty else { self.verified(nil, check: check); return }
            let outcome = await ScreenVerifier.check(request: text, pictures: prepared.pictures, screenText: screenText,
                                                     check: check, prepared: prepared)
            guard !Task.isCancelled else { return }
            self.verified(outcome.verdict, check: check)
        }
    }

    /// What the deciding checker said: Done; a fix, from the screen as it is; or the user told what isn't right.
    private func verified(_ verdict: ScreenVerifier.Verdict?, check: Int) {
        verifying = false
        fixLooksLeft = nil
        guard let verdict else {
            // No other model as a backup: the task is shown as done, and as not checked.
            verifyNote = "not checked (the check didn't answer)"
            Diagnostics.log("verify", ["event": "verifyEnd", "check": check, "end": "notChecked", "fixes": fixPasses])
            finish()
            return
        }
        let failed = verdict.failed
        if failed.isEmpty {
            verifyGaps = []
            let unseen = verdict.unseen
            verifyUnseen = unseen
            verifyNote = unseen.isEmpty ? "checked: all \(verdict.items.count) parts right"
                : "checked: \(verdict.passedCount) of \(verdict.items.count) parts right, couldn't see "
                    + unseen.prefix(3).map(\.ask).joined(separator: ", ")
            // Can't see is not a pass (asked for, 22 Dec): once, the planner makes those parts show, then another check.
            let showable = unseen.filter { !$0.toSee.isEmpty }
            if !showable.isEmpty, mayLookCloser {
                lookCloserPasses += 1
                Diagnostics.log("verify", ["event": "verifyLookCloser", "check": check, "cantSee": unseen.count,
                                           "toSee": showable.count])
                checkerFindings = ScreenVerifier.lookCloserFindings(showable)
                history.append(ScreenVerifier.lookCloserLine(showable.count))
                lookingCloser = true
                planDone = false
                lookCarefully = true
                fixLooksLeft = ScreenVerifier.maxLooksToSee
                round += 1
                planRound()
                return
            }
            // Every part it could see is right: done, even when the last look ran out before the planner said so.
            planDone = true
            let ending = unseen.isEmpty ? "pass" : "passUnseen"
            Diagnostics.log("verify", ["event": "verifyEnd", "check": check, "end": ending, "fixes": fixPasses,
                                       "cantSee": unseen.count, "lookedCloser": lookCloserPasses])
            finish()
            return
        }
        verifyUnseen = []
        let before = verifyGaps
        verifyGaps = failed
        let end: String?
        // A confirm was asked (Ripple Delete, Send): such a step ran or was refused, so the fix runs as in a task
        // that deletes (asked for, 22 Dec: stop only when the step to fix itself deletes, sends or pays).
        let sendsOrDeletes = ScreenVerifier.forbidsAutoFix(request.text) || confirmsAsked > 0
        if sendsOrDeletes && !ScreenVerifier.mayFixSafely(failed) {
            end = "autofixOff"
        } else if fixPasses >= ScreenVerifier.maxFixPasses {
            end = "maxFixes"
        } else if ScreenVerifier.nothingFixed(before: before, now: failed) {
            end = "sameGap"
        } else if Date().timeIntervalSince(startedAt) > timeLimit - 60 || round >= roundLimit {
            end = "noTime"
        } else {
            end = nil
        }
        if let end {
            verifyNote = nil
            Diagnostics.log("verify", ["event": "verifyEnd", "check": check, "end": end, "fixes": fixPasses, "fail": failed.count])
            finish()
            return
        }
        fixPasses += 1
        fixingSafely = sendsOrDeletes
        Diagnostics.log("verify", ["event": "verifyFix", "check": check, "fix": fixPasses, "fail": failed.count,
                                   "safe": sendsOrDeletes])
        // In full on every look of the fix (a line of "Already done" is cut short); the history only says when.
        checkerFindings = ScreenVerifier.findings(failed, safe: sendsOrDeletes)
        history.append(ScreenVerifier.checkedLine(failed.count))
        planDone = false
        lookCarefully = true
        fixLooksLeft = ScreenVerifier.maxLooksPerFix
        round += 1
        planRound()
    }

    /// A round that only makes unseen parts show: once a task, never where a step could send, pay or delete
    /// (nor after one was asked), and only with time left.
    private var mayLookCloser: Bool {
        lookCloserPasses < ScreenVerifier.maxLookCloser && !ScreenVerifier.forbidsAutoFix(request.text) && confirmsAsked == 0
            && Date().timeIntervalSince(startedAt) < timeLimit - 60 && round < roundLimit
    }

    /// Words on a button that can open a code, CAPTCHA or sign-in step.
    static let userStepWords = ["sign in", "log in", "login", "verify", "continue", "next", "submit", "confirm", "send code",
                                "get code", "sign up", "register", "create account", "checkout", "pay", "place order"]

    /// Pressing these can bring up a page only the user can get past.
    static func mayLeadToUserStep(_ actions: [ScreenAction]) -> Bool {
        func matches(_ label: String) -> Bool {
            let folded = " " + label.lowercased() + " "
            return userStepWords.contains { folded.contains(" " + $0) }
        }
        return actions.contains { action in
            switch action {
            // A spot's label with a final word ("Pay") counts too: the plan no longer marks it final itself.
            case let .click(_, label, final): return final || matches(label) || ScreenSafety.blockedWord(in: label) != nil
            case let .key(keys, final): return final || ["return", "enter"].contains(keys.lowercased())
            case let .press(target): return matches(target)
            default: return false
            }
        }
    }

    /// The connected apps' actions that match the request (as "Already done" lines), looked up before the first plan.
    static func findActions(for text: String) async -> [String] {
        let apps = ConnectedAppRouting.apps(for: text, among: ConnectedAppsStore.shared.connectedApps).prefix(2)
        var lines: [String] = []
        for app in apps {
            let query = String(text.prefix(200))
            if case .success(let found) = await ConnectedAppsStore.shared.findActions(app: app, query: query) {
                lines.append("Connected app \(app.name), actions for “\(query)” (use these names exactly):\n" + found)
            }
        }
        return lines
    }

    /// One check per task (asked for, 21 Dec): it compares the screen with everything the user asked for.
    static let maxChecks = 1

    /// Tasks of several parts or plan items, planned by the AI, with time and looks left.
    /// Medium tasks too, in every app (21 Dec): with hard tasks off every big task is sized medium, and a Figma
    /// login screen was called done with three unlabelled boxes. Small tasks (one or two steps) aren't checked.
    private var shouldCheck: Bool {
        checks < Self.maxChecks && !madeOnMac && !apiOnly && (sizing.map { $0.size != .small } ?? true) && (checklist.items.count >= 2 || round > 1) && round < roundLimit
            && Date().timeIntervalSince(startedAt) < timeLimit - 30
    }

    /// Bibbles is stuck: one part took its looks (or the time) and isn't done, or the same steps came back after the
    /// warning. Rather than stopping halfway, it asks in the notch how to go on: a hint in the box, Keep trying or
    /// Skip this part (Stop is the button). No looks while it waits, and the answer goes after the cache mark like any
    /// other. False when it can't ask (the user stopped, the task's 3 questions are used): the task stops as before.
    private func askWhenStuck(_ why: String) -> Bool {
        guard phase != .stopping, !(executor?.stopRequested ?? false), handoff == nil, !Task.isCancelled,
              answers.count < ScreenAnswer.maxQuestions else { return false }
        let index = checklist.current
        let part = !checklist.finished && checklist.items.indices.contains(index) ? checklist.items[index] : nil
        let tries = part == nil ? round : max(1, partLooks)
        // The limit came on a part that only just started: the task is long (80 looks, or 30 minutes), not stuck.
        let long = part != nil && (why == "looks" || why == "time") && partLooks < Self.maxLooksPerPart
        Diagnostics.log("screen_agent", ["event": "stuckAsk", "round": round, "why": why, "tries": tries, "long": long,
                                         "limit": roundLimit, "asked": answers.count + 1])
        stuckAsked = part == nil ? -1 : index
        stuckAskLong = long
        enterHandoff(long ? ScreenHandoff.long(looks: round, partsLeft: checklist.partsLeft.count)
                          : ScreenHandoff.stuck(part: part, tries: tries, app: app?.localizedName))
        return true
    }

    private func enterHandoff(_ handoff: ScreenHandoff) {
        // A planner asking again and again: after the last question, the task stops as the user's turn (no more looks).
        if handoff.takesAnswer, answers.count >= ScreenAnswer.maxQuestions {
            Diagnostics.log("screen_agent", ["event": "askUser", "round": round, "tooMany": true, "asked": answers.count])
            self.handoff = handoff
            handedOver = true
            finish()
            return
        }
        if handoff.takesAnswer {
            Diagnostics.log("screen_agent", ["event": "askUser", "round": round, "asked": answers.count + 1,
                                             "askLength": handoff.ask.count, "options": handoff.options.count])
        }
        handoffID += 1
        handoffAnswered = false
        self.handoff = handoff
        handoffPaused = false
        handoffCountdown = nil
        handoffNote = nil
        handoffStarted = Date()
        // A question can come in the middle of a task: the task plan stays as it is (a user's step would tick
        // every part after it, and add "Verify and finish").
        if !handoff.takesAnswer { checklist.addUserStep(handoff.userStep) }
        phase = .needsYou
        NSSound(named: "Glass")?.play()
        onWaiting?()
        watchHandoff()
        if handoff.acceptsSpokenCode { onListenForCode?() }
    }

    /// Watches the code boxes: once all are filled, counts down and carries on by itself.
    private func watchHandoff() {
        handoffWatch?.cancel()
        handoffWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.phase == .needsYou, let handoff = self.handoff else { return }
                let waited = Date().timeIntervalSince(self.handoffStarted ?? Date())
                if waited > Self.handoffPause, !self.handoffPaused { self.pauseHandoff() }
                if waited > Self.handoffWatchLimit { return }
                guard handoff.kind == .code, self.handoffCountdown == nil, let app = self.app else { continue }
                let boxes = ScreenCodeBoxes.read(in: app)
                if boxes?.isFilled == true {
                    await self.countDownAndContinue()
                    return
                }
            }
        }
    }

    /// "Got it, verifying in 3 s…" (Cancel stops it), then Bibbles presses Verify.
    private func countDownAndContinue() async {
        for second in stride(from: 3, through: 1, by: -1) {
            handoffCountdown = second
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard handoffCountdown != nil, phase == .needsYou else { return }
        }
        handoffCountdown = nil
        continueAfterHandoff()
    }

    /// "Say the code" in the island: open the mic again.
    func listenForCode() {
        guard phase == .needsYou, handoff?.acceptsSpokenCode == true, !listeningForCode else { return }
        onListenForCode?()
    }

    /// Cancel on the countdown: Bibbles waits for Continue instead.
    func cancelCountdown() {
        handoffCountdown = nil
        handoffWatch?.cancel()
        handoffNote = "Press “I've entered it” or say “continue” when you're ready."
    }

    /// Continue (button, "continue", Resume, or the code boxes filled): Bibbles looks
    /// again and finishes (Verify, Continue…). Waiting time doesn't count as work time.
    func continueAfterHandoff() {
        continueAfterHandoff(answered: false)
    }

    private func continueAfterHandoff(answered: Bool) {
        guard phase == .needsYou, let handoff, !handoffAnswered else { return }
        handoffAnswered = true
        handoffWatch?.cancel()
        handoffCountdown = nil
        handoffNote = nil
        if let handoffStarted { startedAt = startedAt.addingTimeInterval(Date().timeIntervalSince(handoffStarted)) }
        // "continue" to a question: the planner chooses itself and doesn't ask it again.
        if handoff.takesAnswer, !answered { answers.append(ScreenAnswer(question: handoff.ask, answer: nil)) }
        history.append(handoff.doneByUser)
        if let part = stuckAsked {
            helpedAfterStuck(part: part, answered: answered)
        } else if answered, handoff.takesAnswer {
            // The user answered Bibbles' own question: the model on the part goes on, its looks counted afresh, so the
            // looks that found what to ask don't bring the help. (A code or a login adds the user's step to the task
            // plan, and the part after it is counted afresh anyway.)
            updateLadder { $0.questionAnswered(); return nil }
        }
        // A question isn't a page the user got past: the finished page is still checked for a code after it.
        if !handoff.takesAnswer { handoffsDone += 1 }
        checklist.finishUserStep()
        self.handoff = nil
        handoffPaused = false
        planDone = false
        lookCarefully = true
        round += 1
        app?.activate(options: [.activateIgnoringOtherApps])
        planRound()
    }

    /// The user answered Bibbles' stuck question (or said "continue"): `looksAfterHelp` more looks and `timePerPart` more
    /// time from now, the loop and repeat checks start again, and "Skip this part" moves the task plan on.
    private func helpedAfterStuck(part: Int, answered: Bool) {
        stuckAsked = nil
        limitFloor = round + Self.looksAfterHelp
        timeFloor = Date().timeIntervalSince(startedAt) + Self.timePerPart
        repeatWarnings = 0
        loopWarnings = 0
        seenLooks = []
        lastLook = nil
        heldClick = nil
        lastOneStep = nil
        partLooks = 0
        thinkHarder = true
        let skips = answered && ScreenHandoff.isSkip(answers.last?.answer ?? "")
        if skips, checklist.items.indices.contains(part) {
            let name = checklist.items[part]
            checklist.skip(part)
            history.append("The user said to skip “\(String(name.prefix(60)))”: leave it as it is and go on with the next part.")
            lastTickRound = round
            lastTickAfter = Date().timeIntervalSince(startedAt)
        }
        // Stuck (not only long): Keep trying, or "continue", brings a fresh model; a hint keeps the one on it; Skip moves on.
        if !stuckAskLong {
            let said = answered ? (answers.last?.answer ?? "") : ""
            let answer: AgentHelpLadder.Answer = skips ? .skip
                : (!answered || ScreenHandoff.isKeepTrying(said)) ? .keepTrying : .hint
            updateLadder { $0.answered(answer) }
        }
        stuckAskLong = false
        Diagnostics.log("screen_agent", ["event": "stuckHelped", "round": round, "answered": answered, "skip": skips,
                                         "limit": roundLimit, "next": helpLadder?.who ?? "none"])
    }

    /// "4 8 2 9 1 5" said while Bibbles waits for a code: typed into the code boxes, then Verify.
    /// The code itself is never kept (not in the history, the log or the chat).
    func typeSpokenCode(_ code: String) -> Bool {
        guard phase == .needsYou, handoff?.acceptsSpokenCode == true, let app else { return false }
        handoffWatch?.cancel()
        handoffCountdown = nil
        handoffNote = "Typing the \(code.count)-character code…"
        let inserter = self.inserter
        work = Task { [weak self] in
            let boxes = ScreenCodeBoxes.read(in: app)
            guard let self, !Task.isCancelled, self.phase == .needsYou else { return }
            guard let boxes, await boxes.type(code, in: app, inserter: inserter) else {
                self.handoffNote = "Bibbles couldn't find the code box: click into it, then say the code again."
                self.watchHandoff()
                return
            }
            self.handoffNote = nil
            self.continueAfterHandoff()
        }
        return true
    }

    /// The user's answer to Bibbles' question (typed in the notch, a tapped option, or said), or a reply typed
    /// under "other": kept for the next looks and the check, then Bibbles looks again. Only the first counts:
    /// a second press, or a press and a spoken answer at once, does nothing (`id`: the turn the press was for).
    @discardableResult
    func answerQuestion(_ text: String, id: Int? = nil, byVoice: Bool = false) -> Bool {
        guard phase == .needsYou, let handoff, handoff.takesReply, !handoffAnswered, id.map({ $0 == handoffID }) ?? true else { return false }
        let answer = ScreenAnswer.clean(text)
        guard !answer.isEmpty else { return false }
        answers.append(ScreenAnswer(question: handoff.ask, answer: answer))
        // Lengths and kinds only: the answer itself is never logged.
        Diagnostics.log("screen_agent", ["event": "askUser", "round": round, "answered": true, "kind": handoff.kind.rawValue,
                                         "length": answer.count, "option": handoff.options.contains(answer), "byVoice": byVoice])
        continueAfterHandoff(answered: true)
        return true
    }

    /// "Stop here": the user finishes it themselves. Shown as "Your turn", not as a failure.
    func stopAtHandoff() {
        guard phase == .needsYou, !handoffAnswered else { return }
        handoffAnswered = true
        stuckAsked = nil
        handoffWatch?.cancel()
        handoffCountdown = nil
        handedOver = true
        // The notch's answer box had the keys: they go back to the app the user finishes the task in.
        if handoff?.takesReply == true { app?.activate(options: [.activateIgnoringOtherApps]) }
        finish()
    }

    /// Waited 5 minutes: the island tucks away and the chat shows "Needs you" with Resume.
    private func pauseHandoff() {
        handoffPaused = true
        let card = makeCard(wentWell: false, steps: max(0, result.done - result.waits - result.failed), forced: .waiting)
        onPaused?(card)
    }

    /// Task memory: keep a plan that worked in one part; drop a remembered one that failed.
    /// A step in a few readable words, for the stop reason: "click “Send”", "type “hello”".
    static func stepName(_ step: ScreenStep) -> String {
        func cut(_ text: String) -> String { text.count > 40 ? String(text.prefix(40)) + "…" : text }
        switch step {
        case let .click(_, _, label, _): return "click “\(cut(label))”"
        case let .clickItem(number, label, _): return "click [\(number)] “\(cut(label))”"
        case let .type(text): return "type “\(cut(text))”"
        case let .key(keys, _): return "press \(keys)"
        case let .press(target): return "press “\(cut(target))”"
        case let .fill(field, _): return "fill “\(cut(field))”"
        case let .scroll(direction, _, _, _): return "scroll \(direction)"
        case let .appAction(tool, _): return tool
        case let .findAppAction(app, query): return "find \(app) action “\(cut(query))”"
        default: return cut(String(describing: step))
        }
    }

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
        ended = true
        verifying = false
        fixLooksLeft = nil
        handoffWatch?.cancel()
        handoffCountdown = nil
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
            let ran = history.filter(Self.isStepLine)
            let listed = ran.prefix(5).map { $0.count > 60 ? String($0.prefix(60)) + "…" : $0 }.joined(separator: " → ")
            sentences.append("Did \(other) step\(other == 1 ? "" : "s")" + (round > 1 ? " in \(round) parts" : "")
                             + (listed.isEmpty ? "." : ": " + listed + (ran.count > 5 ? " → …" : "") + "."))
        }
        if !skipped.isEmpty {
            sentences.append("Skipped \(skipped.count) step\(skipped.count == 1 ? "" : "s"): \(skipped[0]).")
        }
        if result.unverified > 0 { sentences.append("\(result.unverified) action\(result.unverified == 1 ? "" : "s") couldn't be verified.") }
        // Stopped by the user: said so, rather than the error of the step it cut short ("Input context changed…").
        if stoppedByUser { sentences.append(strings.stopped(result.done, result.total)) }
        else if let problem = result.firstError { sentences.append("Stopped: \(problem).") }
        else if let stopReason { sentences.append("Stopped: \(stopReason).") }
        else if result.stopped { sentences.append(strings.stopped(result.done, result.total)) }
        // The task plan: all ticked when it finished well, else where it stopped.
        // A check that found parts still wrong: not Done, whatever the planner said.
        let wentWell = result.firstError == nil && !result.stopped && planDone && !handedOver && verifyGaps.isEmpty
        if wentWell { checklist.complete() } else if !handedOver { checklist.stop() }
        if handedOver, let handoff { sentences.append("Almost done: your turn. \(handoff.ask).") }
        if !verifyGaps.isEmpty {
            sentences.append("Checked, and not everything is right yet. Still missing: "
                             + verifyGaps.prefix(4).map(ScreenVerifier.gapLine).joined(separator: "; ") + ".")
        } else if let verifyNote, wentWell {
            sentences.append(verifyNote.prefix(1).uppercased() + verifyNote.dropFirst() + ".")
        }
        if !checklist.isEmpty, !wentWell, checklist.doneCount < checklist.items.count {
            sentences.append("Plan: \(checklist.doneCount) of \(checklist.items.count) done, stopped at “\(checklist.items[checklist.doneCount])”.")
        }
        if let answer, wentWell { sentences.insert(answer, at: 0) }
        resultSummary = sentences.isEmpty ? strings.nothing : sentences.joined(separator: " ")
        canUndo = !result.previousValues.isEmpty || result.darkModeBefore != nil || !result.fileChanges.isEmpty
        card = makeCard(wentWell: wentWell, steps: max(0, other) + result.filled)
        phase = .done
        log.stopped = result.stopped
        AgentLog.shared.record(log)
        onFinished?(resultSummary)
    }

    /// 22 Dec, DaVinci Resolve: 19 looks on one part ("speed to 200%"), trying the same thing. After this many looks on
    /// one part of the checklist, the planner is told to try another way, and with help off the next look is planned by
    /// the hard-task model. With help on, `AgentHelpLadder` brings the help model sooner (5 looks, 4 on a light task).
    nonisolated static let maxLooksPerPart = 6
    nonisolated static let stuckPrefix = "STUCK: "

    nonisolated static func stuckLine(_ part: String, looks: Int = maxLooksPerPart) -> String {
        stuckPrefix + "\(looks) looks on “\(String(part.prefix(45)))”, not done: another way (menu, dialog, shortcut) "
            + "or look_up how this app does it"
    }

    private func countPartLook(done: Bool) {
        guard !checklist.isEmpty, !done else { return }
        let part = checklist.current
        if part == partNow { partLooks += 1 } else { partNow = part; partLooks = 1 }
        // While help is on, the ladder says when a stronger model plans (`updateLadder`).
        guard helpLadder == nil else { return }
        guard partLooks > Self.maxLooksPerPart, !helpedParts.contains(part), checklist.items.indices.contains(part) else { return }
        helpedParts.insert(part)
        stuckHelpNext = true
        thinkHarder = true
        history.append(Self.stuckLine(checklist.items[part]))
    }

    /// Tells the help ladder about a look or a round. When a stronger model takes over (the help, or the medium model
    /// on a light task), the loop and repeat checks warn it afresh, its look gets full thought, and after a part's looks
    /// the history says so. Who plans, why, and each part done go in the developer log (counts and kinds only).
    private func updateLadder(_ change: (inout AgentHelpLadder) -> AgentHelpLadder.PartLog?) {
        guard var ladder = helpLadder else { return }
        let before = ladder
        let finished = change(&ladder)
        helpLadder = ladder
        if let finished {
            var fields = finished.fields
            fields["round"] = round
            Diagnostics.log("screen_agent", fields)
        }
        let steppedUp = ladder.helps > before.helps || ladder.movedUp != before.movedUp
        if steppedUp {
            loopWarnings = 0
            repeatWarnings = 0
            lookCarefully = true
            if ladder.reason == .partLooks, checklist.items.indices.contains(checklist.current) {
                history.append(Self.stuckLine(checklist.items[checklist.current], looks: before.partLooks + 1))
            }
        }
        guard steppedUp || ladder.role != before.role || (ladder.mustAsk && !before.mustAsk) else { return }
        let next = ladder.models(light: AgentSize.small.model, medium: AgentSize.medium.model,
                                 help: AgentHelp.model, backup: AgentHelp.backup).first
        Diagnostics.log("screen_agent", ["event": "stuckHelp", "round": round, "from": before.who, "to": ladder.who,
                                         "why": ladder.reason?.rawValue ?? "none", "helps": ladder.helps,
                                         "rest": ladder.restOnHelp, "ask": ladder.mustAsk, "model": next?.id ?? "?",
                                         "looks": before.partLooks])
    }

    /// A look caught going round, or repeating, before its steps ran: the ladder hears of it as a look.
    private func ladderCaught(_ reason: AgentHelpLadder.Reason) {
        let look = AgentHelpLadder.Look(part: checklist.isEmpty ? nil : checklist.current, oneStep: self.oneStep, caught: reason)
        updateLadder { $0.looked(look) }
    }

    /// A line of the history that says a step that ran (not a note to the planner: skipped, remembered, a check…).
    private static func isStepLine(_ line: String) -> Bool {
        let notes = ["Not done (skipped): ", "Remember: ", "The user did this themselves", "CHECK before finishing",
                     ScreenVerifier.fixPrefix, ScreenVerifier.lookPrefix, ScreenStepRecovery.prefix, ScreenToggles.prefix,
                     Self.stuckPrefix, Self.waitedPrefix, "REPEATING: ", "LOOP: "]
        return !notes.contains(where: line.hasPrefix) && !ScreenAgentPrompt.isData(line)
    }

    /// The clean result: what came out, in which app, the big steps with their times, a table preview.
    private func makeCard(wentWell: Bool, steps: Int, forced: AgentTaskCard.Status? = nil) -> AgentTaskCard {
        let table = result.madeTables.last
        let status: AgentTaskCard.Status
        if let forced { status = forced }
        else if handedOver { status = .handedOver }
        else if wentWell { status = .done }
        else if result.firstError != nil { status = .failed }
        // Only the user's own stop before any step is "Cancelled"; Bibbles stopping itself shows why (21 Dec).
        else if result.stopped, result.done == 0, stopReason == nil { status = .cancelled }
        else { status = .stopped }

        var appName = app?.localizedName
        var bundleID = app?.bundleIdentifier
        if let table {
            appName = ScreenTable.appName(preferred: table.app)
            if appName == "Excel" { bundleID = ScreenTable.excelID }
            else if appName == "Numbers" { bundleID = ScreenTable.numbersID }
            else { appName = nil; bundleID = nil }
        }
        if table == nil, let connected = result.connectedApp {
            // Done through the app's API: the card is about that app, not whatever was in front.
            appName = connected.name
            bundleID = connected.macApp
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
        if let answer, wentWell || status == .done {
            // Asked "which…" / "tell me…": the answer leads, what was done follows.
            detail.insert(headline, at: 0)
            headline = answer
        }
        switch status {
        case .done: break
        case .waiting, .handedOver:
            let ask = handoff?.ask ?? ""
            headline = ask.isEmpty ? "Almost done: your turn" : "Almost done: " + ask.prefix(1).lowercased() + ask.dropFirst()
            detail = [status == .waiting ? "Paused, waiting for you · say “continue” or press Resume"
                                          : "Bibbles stopped here so you can finish it"]
            // A question: Resume shows it again in the notch, with the box for the answer.
            if handoff?.takesAnswer == true {
                headline = "Bibbles asked: " + ask
                if status == .waiting { detail = ["Paused, waiting for your answer · press Resume to answer it in the notch"] }
            }
        case .cancelled:
            headline = "Cancelled before it started"
            detail = ["Nothing was changed"]
        case .stopped, .failed:
            let at = checklist.doneCount < checklist.items.count ? checklist.items[checklist.doneCount] : nil
            if let at { headline = "Stopped at “\(at)”" }
            else if status == .stopped { headline = "Stopped after \(steps) step\(steps == 1 ? "" : "s")" }
            if let problem = result.firstError ?? stopReason { detail = [problem.prefix(1).uppercased() + problem.dropFirst()] }
        }
        if !verifyGaps.isEmpty, status == .stopped, result.firstError == nil, stopReason == nil, !result.stopped {
            // The check found parts still wrong and no fix could put them right: said plainly, never "Done".
            headline = "Not all done: \(verifyGaps.count) part\(verifyGaps.count == 1 ? "" : "s") not right yet"
            detail = ["Still missing: " + verifyGaps.prefix(3).map(ScreenVerifier.gapLine).joined(separator: "; ")]
        } else if status == .done, !verifyUnseen.isEmpty {
            // Can't see is not a pass (asked for, 22 Dec): what was done comes second, never a plain "Done".
            detail.insert(headline, at: 0)
            headline = ScreenVerifier.unseenHeadline(verifyUnseen.count)
            if let verifyNote { detail.append(verifyNote) }
        } else if status == .done, let verifyNote {
            detail.append(verifyNote)
        }

        var lines: [AgentTaskCard.Step] = []
        if !checklist.isEmpty {
            for (index, item) in checklist.items.enumerated() {
                lines.append(AgentTaskCard.Step(text: item, done: checklist.state(of: index) == .done,
                                                seconds: checklist.seconds(of: index, since: startedAt)))
            }
        } else {
            let ran = history.filter(Self.isStepLine)
            lines = ran.suffix(4).map { AgentTaskCard.Step(text: String($0.prefix(80)), done: true, seconds: nil) }
        }
        var card = AgentTaskCard(title: title, headline: headline, detail: detail.joined(separator: " · "), status: status,
                             app: appName, bundleID: bundleID, seconds: elapsedSeconds, stepCount: steps, steps: lines,
                             table: preview, sources: table?.sources ?? [], savedFile: result.savedFile?.path,
                             link: result.connectedLink?.absoluteString,
                             recipe: table.map { AgentTaskCard.TableRecipe(title: $0.title, rows: $0.rows, app: $0.app,
                                                                           subtitle: $0.subtitle, note: $0.note, sources: $0.sources) })
        card.model = modelNote
        return card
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
        cancelled = true
        AgentActivity.changed()
        answerConfirmation(false)
        streamed?.pipeline.stop("you stopped it")
        handoffWatch?.cancel()
        work?.cancel()
        streamedRun?.cancel()
        executor?.stop()
    }
}

/// A Screen agent round whose steps run while the planner still writes it.
@MainActor
final class StreamedScreenRound {
    var pipeline: StreamedPipeline<ScreenAction>!
    var stream: Task<AgentPlannerReply, Error>?
    var run: Task<ScreenRunResult, Never>?
    let started = Date()
    var firstStep: Date?
}
#endif

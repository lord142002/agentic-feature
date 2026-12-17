import AppKit
import ApplicationServices
import AVFoundation
import Combine

@main
enum BibblesMain {
    static func main() {
        #if !BIBBLES_DISTRIBUTION
        // Internal builds only: no self-test entry point in the shared beta.
        if CommandLine.arguments.contains("--router-self-test") { RouterSelfTest.runAndExit() }
        #endif
        let application = NSApplication.shared
        if CommandLine.arguments.contains(DesktopDemoWindow.argument) {
            let demo = DesktopDemoWindow()
            application.delegate = demo
            application.setActivationPolicy(.regular)
            withExtendedLifetime(demo) { application.run() }
            return
        }
        let delegate = BibblesApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}

@MainActor
final class BibblesApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let interaction = InteractionModel()
    private var accountObserver: AnyCancellable?
    /// "Read the selected text, then send" steps. Tracked so Escape / Cancel
    /// stops them before anything is sent.
    private var contextPreparationTask: Task<Void, Never>?
    private var contextPreparationID = UUID()
    private let voiceMeter = VoiceActivityMeter()
    private let hotkeys = GlobalHotkeyMonitor()
    private let latency = LatencyRecorder()
    private let screenLatency = LatencyRecorder()
    private let configuration = BibblesConfiguration.load()
    private let dictationPreferences = DictationPreferences()
    /// Monthly AI asks and deep tasks, shown in the Welcome window.
    private let usageMeter = UsageMeter()
    private let correctionStore = SpeechCorrectionStore()
    private let correctionObservations = CorrectionObservationStore()
    private let usageMetrics = LocalUsageMetrics()
    private let textInserter = FocusedTextInserter()
    private let focusedContextReader = FocusedContextReader()
    private let intentRouter = IntentRouter()
    private let screenCapture = ScreenCaptureService()
    private let ocr = VisionOCRService()
    private let pointedButton = PointedButtonController()
    private let targetHighlight = TargetHighlightController()
    private let circleFocus = CircleFocusController()
    private var focusCaptureTask: Task<ScreenCaptureResult, Error>?
    private var focusPoint: CGPoint?
    private var focusFinishedSpeech = false
    private lazy var voiceReply = VoiceReplyController()
    private var shouldSpeakNextAnswer = false {
        didSet {
            guard oldValue != shouldSpeakNextAnswer else { return }
            // Which code changed it (function names only), to trace answers
            // that should have been spoken but weren't.
            let callers = Thread.callStackSymbols.dropFirst(2).prefix(3).map { line -> String in
                let name = line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).first.map(String.init) ?? "?"
                return String(name.prefix(90))
            }
            Diagnostics.log("speak_flag", ["to": shouldSpeakNextAnswer, "by": callers.joined(separator: "<")])
        }
    }
    private var voiceRepliesEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "bibbles.voiceRepliesEnabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "bibbles.voiceRepliesEnabled") }
    }
    private lazy var overlay = FloatingPanelController(
        model: interaction,
        meter: voiceMeter,
        voiceReply: voiceReply,
        onOpenChat: { [weak self] in
            self?.openChat()
        },
        onClose: { [weak self] in self?.dismissPanels() },
        onVisibilityChanged: { [weak self] in self?.updateEscapeCapture() },
        onCancel: { [weak self] in self?.cancelCurrentOperation() },
        onRetry: { [weak self] in self?.retryLastOperation() },
        onUseTranscriptAnyway: { [weak self] in self?.useTranscriptAnyway() },
        onToggleVoice: { [weak self] answer in self?.toggleVoice(answer) },
        onInsert: { [weak self] answer in self?.typeAnswer(answer, into: self?.lastExternalApp) },
        onRecoveryAction: { [weak self] action in self?.performRecovery(action) }
    )
    private lazy var composer = TextComposerController()
    /// The request a follow-up ("do this again") became: it stays in the same chat.
    private var resolvedFollowUp: String?
    private lazy var visualExplanation = VisualExplanationController(
        onClose: { [weak self] in self?.dismissPanels() },
        onVisibilityChanged: { [weak self] in self?.updateEscapeCapture() }
    )
    private lazy var chatStore = ChatConversationStore()
    /// A chat-window request waiting for the router.
    private lazy var chatPanel = ChatPanelController(
        store: chatStore,
        onDismiss: { [weak self] in self?.closeChatPanel() },
        onEscape: { [weak self] in self?.dismissPanels() },
        onVisibilityChanged: { [weak self] in self?.updateEscapeCapture() },
        onSubmit: { [weak self] text, documents, searchWeb in
            self?.submitFromChat(text, documents: documents, searchWeb: searchWeb) ?? false
        },
        onRecoveryAction: { [weak self] action in self?.performRecovery(action) }
    )
    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
    private let agentPanel = AgentPanelController()
    private let agentIsland = AgentIslandController()
    private var activeAppsAgent: AppsAgentSession?
    private var activeFilesAgent: FilesAgentSession?
    private var activeScreenAgent: ScreenAgentSession?
    private var agentHistoryID: UUID?
    private var agentHistoryObserver: AnyCancellable?
    private var agentFileUndoIDs: [UUID: UUID] = [:]
    private var lastScreenAgentReplyID: UUID?
    #endif
    private lazy var codingFixtureWorkspace = CodingFixtureWorkspace()

    /// Drops down from the notch with task progress and results.
    private lazy var taskHistory: TaskHistoryPanelController = TaskHistoryPanelController(
        store: chatStore,
        pointerIsNearNotch: { [weak self] in
            guard let self else { return false }
            return self.hotkeys.isPointerNearNotch()
                || (self.notchPill.isVisible && self.notchPill.frame.insetBy(dx: -14, dy: -14).contains(NSEvent.mouseLocation))
        },
        onOpenItem: { [weak self] item in
            guard let self else { return }
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            if item.id == self.agentHistoryID || item.id == self.lastScreenAgentReplyID {
                if let session = self.activeScreenAgent {
                    self.agentIsland.follow(session)
                } else {
                    self.agentPanel.present()
                }
                self.updateEscapeCapture()
                return
            }
            if let sessionID = self.agentFileUndoIDs[item.id],
               let session = AgentUndoRegistry.shared.session(forID: sessionID) {
                AgentRobotController.shared.follow(session)
                self.agentPanel.show(session)
                return
            }
            #endif
            if self.chatStore.conversations.contains(where: { $0.id == item.conversationID }) {
                self.chatStore.selectedID = item.conversationID
            }
            self.openChat()
        },
        onStopCommand: { [weak self] id in self?.stopCommandFromNotch(id) },
        onStopResearch: { [weak self] id in self?.chatStore.stopResearch(id) },
        onResumeResearch: { [weak self] id in
            guard let self else { return }
            do { try self.chatStore.resumeResearch(id) }
            catch {
                self.chatStore.reportFailure(error)
                self.openChat()
            }
        },
        onOpenChat: { [weak self] in self?.openChat() },
        onNewChat: { [weak self] in
            self?.chatStore.createConversation()
            self?.openChat()
        },
        onOpenCoding: CodingFixtureWorkspace.isEnabled ? { [weak self] in self?.openCodingComposerFromNotch() } : nil,
        onOpenSettings: { [weak self] in self?.openSettings() },
        onShowHelp: { [weak self] in self?.showGettingStarted() },
        onQuit: { [weak self] in self?.quit() },
        onVisibilityChanged: { [weak self] in self?.updateEscapeCapture() }
    )
    /// The "Welcome to Bibbles" guide (first launch, the notch's info button, Help).
    private lazy var welcomeWindow: WelcomeWindowController = WelcomeWindowController(
        onSetUpPermissions: { [weak self] in self?.showPermissionStatus() },
        onSignIn: { [weak self] in self?.settingsWindow.show(section: .account) }
    )
    private lazy var firstRunTutorial = FirstRunTutorialController(
        onSignIn: { [weak self] in self?.settingsWindow.show(section: .account) },
        onFinish: { [weak self] in
            ProductAnalytics.shared.track(.tutorialCompleted)
            guard let self, self.notchHistoryEnabled else { return }
            self.notchPill.show()
        },
        onTryTyping: { [weak self] in self?.openComposer() },
        onVisibilityChanged: { [weak self] in self?.updateEscapeCapture() }
    )
    /// The Settings window (from the notch panel's gear or the menu).
    private lazy var settingsWindow: SettingsWindowController = SettingsWindowController(actions: SettingsActions(
        setNotchHistory: { [weak self] on in
            guard let self else { return }
            self.notchHistoryEnabled = on
            if on { self.notchPill.show() } else { self.taskHistory.hide(); self.notchPill.hide() }
            self.updateMenuBarIcon()
        },
        setMenuBarIcon: { [weak self] on in
            UserDefaults.standard.set(on, forKey: "bibbles.showMenuBarIcon")
            self?.updateMenuBarIcon()
        },
        setVoiceReplies: { [weak self] on in
            guard let self else { return }
            self.voiceRepliesEnabled = on
            if !on { self.shouldSpeakNextAnswer = false; self.voiceReply.stop() }
        },
        previewVoice: { [weak self] voice in
            guard let self else { return nil }
            // Saved previews play instantly; new ones are fetched once and saved.
            if case .failure(let error) = await self.voiceReply.playPreview(voice: voice ?? OpenRouterSpeech.englishVoice) {
                if VoiceReplyController.isCancellation(error) { return nil }
                return UserFacingIssue.message(for: error)
            }
            return nil
        },
        testVoice: { [weak self] in self?.testVoice() },
        editVocabulary: { [weak self] in self?.configureVocabulary() },
        teachCorrection: { [weak self] in self?.teachCorrection() },
        reportCorrection: { [weak self] in self?.reportDictationCorrection() },
        clearChatHistory: { [weak self] in self?.clearChatHistory() },
        showPermissions: { [weak self] in self?.showPermissionStatus() },
        showGettingStarted: { [weak self] in self?.showGettingStarted() },
        prefetchVoicePreviews: { [weak self] in self?.voiceReply.prefetchPreviews() },
        runScreenAgent: { [weak self] goal in
            guard let self else { return }
            self.settingsWindow.hide()
            self.openChat()
            self.beginDesktopDemo(goal, fromChat: true)
        }
    ))
    /// The Bibbles bar that wraps the notch; hovering it opens the task history.
    private lazy var notchPill: NotchPillController = NotchPillController(
        store: chatStore,
        activity: { [weak self] in self?.notchActivity },
        interactionActive: { [weak self] in
            guard let self else { return false }
            return self.speechTurnIsActive || self.overlay.isVisible || self.composer.isVisible
                || self.chatPanel.isVisible || self.voiceReply.isPlaying || self.desktopAgentTask != nil
        },
        onHover: { [weak self] in self?.showTaskHistoryFromNotch() },
        onHidden: { [weak self] in
            guard let self else { return }
            self.taskHistory.hideImmediately()
            if CodingFixtureWorkspace.isEnabled { self.codingFixtureWorkspace.hideNotchComposer() }
        },
        onOpenBibbles: { [weak self] in self?.openBibblesFromNotch() },
        onHistory: { [weak self] in self?.toggleTaskHistoryFromNotch() },
        onStopDesktop: { [weak self] id in self?.stopCommandFromNotch(id) }
    )
    /// What Bibbles is doing, shown on the notch bar (nil when idle).
    private var notchActivity: String? {
        if speechTurnIsActive { return activeSpeechMode == .dictation ? "Dictating" : "Listening" }
        if voiceReply.isPlaying { return "Speaking" }
        #if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        switch agentPanel.entry.realtime.phase {
        case .connecting: return "Connecting"
        case .listening: return "Live"
        case .draining: return "Finishing"
        case .idle: break
        }
        #endif
        if chatStore.isSending || chatStore.activityMessage != nil || chatStore.isRouting { return "Thinking" }
        if desktopAgentTask != nil { return "Working" }
        if case .working = interaction.state { return "Thinking" }
        return nil
    }
    private var notchHistoryEnabled: Bool {
        get { (UserDefaults.standard.object(forKey: "bibbles.notchHistoryEnabled") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "bibbles.notchHistoryEnabled") }
    }
    /// Speech to text is uploaded to the authenticated Worker after release.
    private lazy var speech = SpeechPipeline(
        capture: MicrophoneCapture(),
        stream: SpeechToText.makeStream(configuration: configuration)
    )
    private var speechStartTask: Task<Bool, Never>?
    private var statusItem: NSStatusItem?
    private var dismissTask: Task<Void, Never>?
    #if !BIBBLES_DISTRIBUTION
    private var selfTestContinuation: CheckedContinuation<Void, Never>?
    private var selfTestRunning = false
    #endif
    private var transcriptVisibleThisTurn = false
    private var activeSpeechMode: SpeechMode = .command
    private var liveDictationSession: LiveFocusedTextSession?
    private var reopenChatWhenNearNotch = false
    private var latestPartialTranscript = ""
    private var lastFailedSpeechMode: SpeechMode = .command
    private var dictationBeganAt: Date?
    private var dictationSpokenSeconds: TimeInterval?
    private var pointedLocation: CGPoint?
    private var screenQuestionTask: Task<Void, Never>?
    /// The step-by-step screen walkthrough in progress (drawing timer).
    private var walkthroughTask: Task<Void, Never>?
    /// "Ok, let me think first" plays once per spoken question.
    private var thinkingCuePlayed = true
    private var sendingObserver: AnyCancellable?
    /// Changes when a walkthrough stops, so late speech callbacks draw nothing.
    private var walkthroughID = UUID()
    private var walkthroughMarks: [DoodleMark?] = []
    private var walkthroughSays: [String] = []
    private var walkthroughShownThrough = -1
    private var sceneChangedAt = Date.distantPast
    private var selectionObservedAt = Date.distantPast
    private var spaceObserver: NSObjectProtocol?
    private var screenQuestionGeneration = UUID()
    private var speechTurnIsActive = false
    private var acceptsSpeechResult: Bool {
        #if BIBBLES_DISTRIBUTION
        return speechTurnIsActive
        #else
        return speechTurnIsActive || selfTestRunning
        #endif
    }
    private var pendingVisualQuestion: String?
    private var activeScreenChatID: UUID?
    /// The last app the user worked in other than Bibbles; answers are typed here.
    private var lastExternalApp: NSRunningApplication?
    private var chatWindowGuideTarget: Result<WindowGuideTarget, Error>?
    private var chatScreenTaskWindow: ScreenTaskWindow?
    private var composerScreenTaskWindow: ScreenTaskWindow?
    private var composerWindowGuideTarget: Result<WindowGuideTarget, Error>?
    private var numberedWindowGuide: (target: WindowGuideTarget, owner: String?, list: NumberedWindowControls)?
    /// Set while a "write …" request is generating; the answer is typed into this app.
    private var pendingWriteTarget: NSRunningApplication?
    /// When the pending write replaces earlier text: the text to find and
    /// select first (nil when the user's highlight is replaced instead).
    private var pendingEdit: PendingEdit?
    /// The request behind the pending write, kept in Bibbles' work memory.
    private var pendingWriteRequest = ""
    private struct PendingEdit {
        let original: String?
    }
    /// Where the highlighted text is on screen, found while Claude answers,
    /// so Bibbles can mark exactly what it is explaining.
    private var pendingSelectionMark: Task<CGRect?, Never>?
    private var appActivationObserver: NSObjectProtocol?
    private var resumeObserver: NSObjectProtocol?
    private let formScanner = FormFieldScanner()
    /// How long after a screenshot its on-screen marks may still be drawn.
    private static let markMaximumAge: TimeInterval = 30
    /// Walkthrough answers are longer to write. The display must be unchanged
    /// and nothing scrolled since the capture, so the marks still line up.
    private static let walkthroughMarkAge: TimeInterval = 120
    private lazy var formFiller = FormFieldFiller(inserter: textInserter)
    private var formFillTask: Task<Void, Never>?
    private struct CommandProgress {
        let replyID: UUID
        var completed: [String] = []
        var inFlightAction: String?

        func snapshot(_ status: String) -> String {
            (completed + [status]).joined(separator: "\n")
        }
    }
    private var commandProgress: CommandProgress?
    private let desktopActionMarker = DesktopActionMarker()
    private var desktopAgentTask: Task<Void, Never>?
    private var desktopAgentTimeout: Task<Void, Never>?
    private var desktopAgentTargetPID: pid_t?



    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !BIBBLES_DISTRIBUTION
        #if BIBBLES_DEVELOPER
        if ProcessInfo.processInfo.arguments.contains("--screen-agent-safari-self-test") {
            Task {
                await SafariPythonSmokeTest.run(inserter: textInserter)
                NSApp.terminate(nil)
            }
            return
        }
        #if BIBBLES_WEBRTC
        if CommandLine.arguments.contains("--drawing-smoke") {
            Task {
                if CommandLine.arguments.contains("--agent-chart-fixture") { await runChartFixture() }
                else { await DrawingSmoke.run() }
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--multi-app-reliability") {
            Task { await runMultiAppReliability(); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--test-multi-app-goal") {
            Task { await runMultiAppGoalFixture(); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--test-window-recovery") {
            Task { await runWindowRecoveryFixture(); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--test-live-act") {
            Task { await runLiveActFixture(); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--realtime-hardware-test") {
            Task { await runRealtimeHardwareTest() }
            return
        }
        #endif
        if CommandLine.arguments.contains("--research-note-check") {
            Task { await ScreenResearchNote.check(inserter: textInserter); NSApp.terminate(nil) }
            return
        }
        if CommandLine.arguments.contains("--screen-model-benchmark") {
            Task {
                if CommandLine.arguments.contains("--terra-input-check") {
                    hotkeys.onAction = { [weak self] action in self?.handle(action) }
                    hotkeys.start()
                    await ScreenModelBenchmark.run(inserter: textInserter, showSession: { session in
                        self.activeScreenAgent = session
                        self.agentIsland.follow(session)
                        self.updateEscapeCapture()
                    }, hideSession: {
                        self.stopMigratedAgents()
                        self.updateEscapeCapture()
                    }, islandFrame: { self.agentIsland.frame })
                    hotkeys.stop()
                } else {
                    await ScreenModelBenchmark.run(inserter: textInserter)
                }
                NSApp.terminate(nil)
            }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--migrated-chrome-self-test") {
            Task { await runMigratedChromeSelfTest() }
            return
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--screen-guide-chrome-self-test") {
            Task { await runChromeScreenGuideSelfTest() }
            return
        }
        if let workflow = desktopSelfTestWorkflow {
            Task {
                if ProcessInfo.processInfo.arguments.contains("--desktop-chrome-takeover-test") {
                    await runChromeTakeoverSelfTest()
                } else {
                    await runDesktopDemoSelfTest(workflow: workflow)
                }
            }
            return
        }
        #endif
        if CodingFixtureWorkspace.isLocalOnly {
            codingFixtureWorkspace.show()
            return
        }
        ProductAnalytics.shared.start(userID: AccountSession.shared.userID)
        observeAccountChanges()
        updateMenuBarIcon()
        configureInteractions()
        trackExternalApps()
        hotkeys.start()
        if CodingFixtureWorkspace.isEnabled,
           ProcessInfo.processInfo.arguments.contains("--open-coding-composer") {
            openCodingComposerFromNotch()
            return
        }
        if CodingFixtureWorkspace.isEnabled,
           ProcessInfo.processInfo.arguments.contains("--open-coding-workspace") {
            openCodingWorkspace()
            return
        }
        #if BIBBLES_DISTRIBUTION
        if ProcessInfo.processInfo.arguments.contains("--setup-tutorial") { showSetupTutorial() }
        else { showGettingStartedIfNeeded() }
        #else
        let environment = ProcessInfo.processInfo.environment
        let isSelfTest = environment["BIBBLES_STT_SELF_TEST"] == "1"
            || environment["BIBBLES_SCREEN_SELF_TEST"] == "1"
            || environment["BIBBLES_VISION_SELF_TEST"] == "1"
        if !isSelfTest {
            if ProcessInfo.processInfo.arguments.contains("--setup-tutorial") { showSetupTutorial() }
            else { showGettingStartedIfNeeded() }
        }
        if ProcessInfo.processInfo.environment["BIBBLES_STT_SELF_TEST"] == "1" {
            Task { await runAcousticSelfTest() }
        }
        if ProcessInfo.processInfo.environment["BIBBLES_SCREEN_SELF_TEST"] == "1" {
            Task { await runScreenSelfTest() }
        }
        if ProcessInfo.processInfo.environment["BIBBLES_VISION_SELF_TEST"] == "1" {
            Task { await runVisionSelfTest() }
        }
        #endif
    }

    /// Opening Bibbles again while it is running (Finder, Spotlight,
    /// Launchpad) brings the notch bar back.
    /// Opening Bibbles again (Finder, Spotlight, Launchpad) brings the notch
    /// bar back and opens Settings, since there's no menu-bar icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if CodingFixtureWorkspace.isLocalOnly {
            codingFixtureWorkspace.show()
            return true
        }
        if CodingFixtureWorkspace.isEnabled,
           ProcessInfo.processInfo.arguments.contains("--open-coding-workspace") {
            openCodingWorkspace()
            return true
        }
        if TutorialLaunchPolicy.shouldPresent() {
            showSetupTutorial()
            return true
        }
        if notchHistoryEnabled { notchPill.show() }
        openSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        agentPanel.entry.realtime.cancel()
        #endif
        #if !BIBBLES_DISTRIBUTION
        if desktopSelfTestWorkflow != nil
            || ProcessInfo.processInfo.arguments.contains("--screen-guide-chrome-self-test") { return }
        #if BIBBLES_DEVELOPER
        if CommandLine.arguments.contains("--screen-model-benchmark")
            || CommandLine.arguments.contains("--research-note-check")
            || CommandLine.arguments.contains("--realtime-hardware-test")
            || ProcessInfo.processInfo.arguments.contains("--migrated-chrome-self-test")
            || ProcessInfo.processInfo.arguments.contains("--screen-agent-safari-self-test") { return }
        #endif
        #endif
        stopCommand()
        chatStore.interruptResearch()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        pointedButton.dismiss()
        circleFocus.stop()
        focusCaptureTask?.cancel()
        hotkeys.stop()
        voiceReply.stop()
        dismissTask?.cancel()
        Task { await speech.shutdown() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.scheme == AccountSession.callbackURL.scheme }) else { return }
        Task { @MainActor in
            if BillingAPI.isReturnURL(url) {
                settingsWindow.show(section: .account)
                await AccountSession.shared.handleBillingReturn(url)
                return
            }
            await AccountSession.shared.handleCallback(url)
            settingsWindow.show(section: .account)
        }
    }

    private func configureInteractions() {
        targetHighlight.onDisplayChange = { [weak self] in self?.desktopSceneChanged() }
        circleFocus.onDragBegan = { [weak self] in
            guard let self else { return }
            self.screenQuestionTask?.cancel()
            self.screenQuestionTask = nil
            self.screenQuestionGeneration = UUID()
            if let id = self.activeScreenChatID { self.chatStore.cancelScreenQuestion(in: id) }
            self.activeScreenChatID = nil
            self.overlay.hide()
            self.targetHighlight.hide()
        }
        circleFocus.onSelection = { [weak self] selection in self?.captureFocus(selection) }
        circleFocus.onVisibilityChanged = { [weak self] in self?.updateEscapeCapture() }
        circleFocus.start()
        hotkeys.onFocusModifiersChanged = { [weak self] flags in self?.circleFocus.modifiersChanged(flags) }
        composer.onVisibilityChanged = { [weak self] in self?.updateEscapeCapture() }
        composer.onEscape = { [weak self] in self?.dismissPanels() }
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        AgentRobotController.shared.onOpen = { [weak self] in self?.openAgentCard() }
        AgentRobotController.shared.refresh()
        agentPanel.entry.onTask = { [weak self] request in self?.startAgentFromCard(request) }
        agentPanel.entry.onPreview = { [weak self] request in
            self?.startAgentFromCard(request, mode: .dryRun)
        }
        agentPanel.entry.onReview = { [weak self] review in
            self?.startAgentFromCard(review.rawValue, mode: .review(review))
        }
        agentPanel.entry.onTeach = { [weak self] label in
            guard let self else { return }
            self.stopMigratedAgents()
            self.agentPanel.clear()
            self.guideWindow(.find(label.trimmingCharacters(in: .whitespacesAndNewlines)), fromChat: false)
        }
        agentPanel.onVisibilityChanged = { [weak self] in self?.updateEscapeCapture() }
        agentIsland.onVisibilityChanged = { [weak self] in self?.updateEscapeCapture() }
        agentPanel.entry.onToggleVoice = { [weak self] in self?.toggleAgentVoiceEntry() }
        agentPanel.entry.onCancelVoice = { [weak self] in self?.cancelAgentDictation() }
        #if BIBBLES_WEBRTC
        agentPanel.entry.realtime.prepareForCapture = { [weak self] in
            guard let self, !self.speechTurnIsActive else { return false }
            self.shouldSpeakNextAnswer = false
            self.voiceReply.stop()
            return true
        }
        configureLiveCommands()
        #endif
        #endif
        speech.onAudioFrame = { [weak self] frame in self?.voiceMeter.receive(frame) }
        hotkeys.onAction = { [weak self] action in self?.handle(action) }
        hotkeys.onDesktopInteraction = { [weak self] scrolled in
            self?.desktopSceneChanged(scrolled: scrolled)
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.desktopSceneChanged() } }
        hotkeys.onPointerNearNotch = { [weak self] in
            guard let self, self.notchHistoryEnabled, !self.chatPanel.isVisible,
                  !self.taskHistory.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
            self.reopenChatWhenNearNotch = false
            self.notchPill.requestHover()
        }
        if notchHistoryEnabled {
            notchPill.show()
        }
        chatStore.onAssistantReply = { [weak self] response, sources in
            guard let self else { return }
            let display = sources.isEmpty ? response : response + "\n\nSources:\n" + sources.map {
                "\($0.title): \($0.url.absoluteString)"
            }.joined(separator: "\n")
            if let target = self.pendingWriteTarget {
                self.pendingWriteTarget = nil
                self.shouldSpeakNextAnswer = false
                self.voiceReply.stop()
                self.interaction.rememberAnswer(response)
                self.typeAnswer(response, into: target)
                return
            }
            if self.shouldSpeakNextAnswer {
                self.voiceReply.accept(response, final: true)
                self.shouldSpeakNextAnswer = false
            }
            // Answers that needed the advanced model count as deep tasks.
            if self.chatStore.lastReplyModel == ClaudeAPI.smartModel { self.usageMeter.recordDeepTask() }
            self.interaction.rememberAnswer(display)
            if let selection = self.pendingSelectionMark {
                self.pendingSelectionMark = nil
                let observedAt = self.selectionObservedAt
                let preparation = self.beginContextPreparation()
                self.contextPreparationTask = Task { @MainActor [weak self] in
                    defer { selection.cancel() }
                    let rect = await withTaskCancellationHandler {
                        await selection.value
                    } onCancel: { selection.cancel() }
                    guard let self, self.isCurrentContextPreparation(preparation), self.sceneChangedAt < observedAt,
                          Date().timeIntervalSince(observedAt) <= Self.markMaximumAge, let rect else { return }
                    defer { if self.contextPreparationID == preparation { self.contextPreparationTask = nil } }
                    self.targetHighlight.showGuidance(
                        [DoodleMark(shape: .rectangle, rect: rect.insetBy(dx: -6, dy: -4), tone: .violet, label: "Explaining this")],
                        durationNanoseconds: 15_000_000_000)
                    if !self.chatPanel.isVisible { self.overlay.showNearCursor(avoiding: self.targetHighlight.visibleBounds) }
                }
            }
            guard !self.chatPanel.isVisible else { return }
            self.interaction.transition(to: .answer(display))
            self.interaction.modelLabel = ClaudeAPI.answeredByLabel() ?? self.interaction.modelLabel
            self.interaction.setActions()
            self.overlay.showNearCursor()
        }
        chatStore.onAssistantUpdate = { [weak self] response in
            guard let self else { return }
            if self.shouldSpeakNextAnswer { self.voiceReply.accept(response, final: false) }
            guard !self.chatPanel.isVisible else { return }
            self.interaction.transition(to: .answer(response))
            self.interaction.setActions(cancel: true)
            self.overlay.refreshVisibleContent()
        }
        chatStore.onNeedsScreen = { [weak self] question in
            guard let self else { return }
            self.understandScreen(question: question, inChat: self.chatPanel.isVisible,
                                  cursor: self.chatPanel.isVisible ? nil : self.pointedLocation)
        }
        chatStore.onFailure = { [weak self] error in
            guard let self else { return }
            self.pendingSelectionMark?.cancel()
            self.pendingSelectionMark = nil
            self.pendingWriteTarget = nil
            self.pendingEdit = nil
            self.shouldSpeakNextAnswer = false
            self.voiceReply.stop()
            guard !self.chatPanel.isVisible else { return }
            self.pendingVisualQuestion = nil
            self.interaction.fail(error, operation: .chat)
            if let partial = self.chatStore.retainedPartialAnswer { self.interaction.offerRecoveryText(partial) }
            self.interaction.setActions(retry: self.chatStore.canRetryLast)
            self.overlay.showNearCursor()
        }
        speech.onUpdate = { [weak self] update in
            guard let self, self.speechTurnIsActive else { return }
            self.latency.end("ptt_release_to_first_update")
            self.transcriptVisibleThisTurn = self.transcriptVisibleThisTurn || !update.text.isEmpty
            if !update.text.isEmpty { self.latestPartialTranscript = update.text }
            if self.activeSpeechMode == .dictation {
                // fn⌃ is pure speech-to-text: every word is typed as spoken.
                // Requests like "write a mail" belong to ⌃⌥ instead.
                _ = self.liveDictationSession?.replaceDraft(with: update.text)
            }
            self.interaction.transition(to: .transcript(update.text, isFinal: update.isFinal))
            if !self.circleFocus.isDrawing { self.overlay.refreshVisibleContent() }
        }
        speech.onComplete = { [weak self] transcript, intent in
            Diagnostics.log("stt", ["event": "app_received", "turnActive": self?.speechTurnIsActive ?? false,
                                    "mode": "\(self?.activeSpeechMode as Any)", "chars": transcript.count])
            guard let self, self.acceptsSpeechResult else { return }
            self.speechTurnIsActive = false
            self.voiceMeter.end()
            self.latency.end("ptt_release_to_final")
            self.latency.appendCompletedSample()
            self.latestPartialTranscript = transcript
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            if self.agentPanel.entry.listening {
                self.agentPanel.entry.listening = false
                self.overlay.hide()
                self.interaction.cancel()
                if self.agentPanel.isVisible || self.agentIsland.isVisible { self.agentPanel.entry.submit(transcript) }
                return
            }
            #endif
            if self.activeSpeechMode == .command, self.submitFocusedQuestion(transcript) { return }
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            if self.activeSpeechMode == .command, self.handleAgentVoiceControl(transcript) { return }
            #endif
            self.interaction.transition(to: .transcript(transcript, isFinal: true))
            self.overlay.showNearCursor()
            #if !BIBBLES_DISTRIBUTION
            if self.selfTestRunning {
                self.selfTestContinuation?.resume()
                self.selfTestContinuation = nil
                return
            }
            #endif
            // Nothing was said: say so and tuck away, instead of "Thinking…"
            // forever. Not counted as an ask, no empty conversation.
            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.liveDictationSession?.cancel()
                self.liveDictationSession = nil
                let wasDictating = self.activeSpeechMode == .dictation
                self.activeSpeechMode = .command
                self.shouldSpeakNextAnswer = false
                self.interaction.transition(to: .transcript(
                    wasDictating ? "Didn't hear anything — hold fn ⌃ and speak." : "Didn't catch that — hold ⌃⌥ and try again.",
                    isFinal: true))
                self.overlay.showNearCursor()
                self.scheduleDismissal()
                return
            }
            if self.activeSpeechMode == .dictation {
                let output = DictationProcessor.process(
                    transcript,
                    mode: self.dictationPreferences.mode,
                    corrections: self.correctionStore.corrections
                )
                if let session = self.liveDictationSession {
                    let result = session.finish(with: output)
                    self.liveDictationSession = nil
                    switch result {
                    case .inserted:
                        break
                    case .failedWithDraft:
                        self.activeSpeechMode = .command
                        self.interaction.transition(to: .failed(
                            "The focused app kept the live draft, but Bibbles could not replace it with the final dictation. Review that draft before editing further. You can copy the final text below."
                        ))
                        self.interaction.offerRecoveryText(output)
                        self.overlay.showNearCursor()
                        return
                    case .failedWithoutDraft:
                        do { try self.textInserter.insert(output) }
                        catch {
                            self.activeSpeechMode = .command
                            self.interaction.fail(error)
                            self.overlay.showNearCursor()
                            return
                        }
                    }
                } else {
                    do { try self.textInserter.insert(output) }
                    catch {
                        self.activeSpeechMode = .command
                        self.interaction.fail(error)
                        self.overlay.showNearCursor()
                        return
                    }
                }
                self.recordSuccessfulDictation(output)
                self.activeSpeechMode = .command
                self.interaction.transition(to: .transcript(output, isFinal: true))
                self.scheduleDismissal()
                return
            }
            self.shouldSpeakNextAnswer = self.voiceRepliesEnabled && intent != .dictate
            self.thinkingCuePlayed = false
            Diagnostics.log("voice_turn", ["intent": String("\(intent)".prefix(while: { $0 != "(" })), "voiceOn": self.voiceRepliesEnabled])
            self.dispatch(intent, transcript: transcript)
        }
        speech.onError = { [weak self] error in
            Diagnostics.log("stt", ["event": "app_error", "turnActive": self?.speechTurnIsActive ?? false])
            guard let self, self.acceptsSpeechResult else { return }
            self.speechTurnIsActive = false
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            self.agentPanel.entry.listening = false
            #endif
            if self.activeSpeechMode == .command, self.submitFocusedQuestion(self.latestPartialTranscript) {
                self.voiceMeter.end()
                return
            }
            self.shouldSpeakNextAnswer = false
            self.voiceMeter.end()
            self.lastFailedSpeechMode = self.activeSpeechMode
            self.interaction.fail(error)
            self.interaction.setActions(useTranscriptAnyway: !self.latestPartialTranscript.isEmpty)
            self.liveDictationSession?.cancel()
            self.liveDictationSession = nil
            self.activeSpeechMode = .command
            self.overlay.showNearCursor()
            #if !BIBBLES_DISTRIBUTION
            if self.selfTestRunning {
                try? error.localizedDescription.write(
                    toFile: "/tmp/bibbles-selftest-error.txt",
                    atomically: true,
                    encoding: .utf8
                )
                self.selfTestContinuation?.resume()
                self.selfTestContinuation = nil
            }
            #endif
        }
        composer.onSubmit = { [weak self] text, searchWeb in
            guard let self else { return }
            self.dismissQuickComposerCards()
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            if !searchWeb, self.beginNamedAgentCommand(text, window: self.composerScreenTaskWindow)
                || self.beginExplicitScreenTask(text, window: self.composerScreenTaskWindow) { return }
            #endif
            let target = self.composerWindowGuideTarget
            self.composerWindowGuideTarget = nil
            let taskWindow = self.composerScreenTaskWindow
            self.composerScreenTaskWindow = nil
            if !searchWeb, let previous = self.previousScreenReply(for: text),
               previous.windowScopedGuide == true, let goal = previous.screenGoal {
                self.beginScreenTaskGuide(goal, window: taskWindow, fromChat: false, previous: previous)
                return
            }
            if !searchWeb, let request = ScreenTaskGuideRequest(text) {
                self.beginScreenTaskGuide(request.goal, window: taskWindow, fromChat: false)
                return
            }
            if !searchWeb, let request = WindowGuideRequest(text) {
                self.guideWindow(request, fromChat: false, capturedTarget: target)
                return
            }
            if !searchWeb, let goal = DesktopAgentRequest.goal(in: text),
               DesktopAgentRequest.usesSelectedTextEdit(goal) {
                self.beginDesktopDemo(goal, fromChat: false, capturedTarget: target)
                return
            }
            self.interaction.transition(to: .transcript(text, isFinal: true))
            self.overlay.showNearCursor()
            if searchWeb {
                self.handle(.search(query: text), transcript: text)
            } else {
                self.dispatch(self.intentRouter.route(transcript: text, mode: .command), transcript: text)
            }
        }
    }

    /// The notch bar replaces the menu-bar icon. The icon comes back if the
    /// notch bar is turned off (so Bibbles is always reachable) or if the
    /// user turns it on in Settings → General.
    private func updateMenuBarIcon() {
        let wanted = UserDefaults.standard.bool(forKey: "bibbles.showMenuBarIcon") || !notchHistoryEnabled
        if wanted, statusItem == nil {
            configureMenuBar()
        } else if !wanted, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func configureMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = BibblesBrandIcon.menuBarImage()
        let menu = NSMenu(title: "Bibbles")
        menu.delegate = self
        item.menu = menu
        statusItem = item
        populateMenu(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        // Items are enabled or disabled explicitly below.
        menu.autoenablesItems = false
        let permissions = PermissionService.snapshot()
        let accountReady = AccountSession.shared.email != nil
        let vocabularyCount = SpeechVocabularyStore().terms.count
        let minutesSaved = usageMetrics.weeklyMinutesSaved()
        let microphoneReady = permissions.microphone == .authorized
        let ready = accountReady && permissions.accessibility && microphoneReady
        #if BIBBLES_DISTRIBUTION
        let showDeveloperTools = false
        #else
        // Hold Option while opening an internal build's menu for developer tools.
        let showDeveloperTools = NSEvent.modifierFlags.contains(.option)
            || DeveloperControls.isAvailable
        #endif

        let header = NSMenuItem(title: ready ? "Bibbles is ready" : "Bibbles setup needed", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: ready ? "checkmark.circle.fill" : "exclamationmark.circle", accessibilityDescription: nil)
        header.isEnabled = false
        menu.addItem(header)
        // Only list what still needs attention, so a ready app has a short menu.
        let checks: [(String, Bool)] = [
            ("Signed in", accountReady),
            ("Accessibility", permissions.accessibility),
            ("Microphone", microphoneReady),
            ("Screen Recording", permissions.screenRecording)
        ]
        for (title, isReady) in checks where !isReady || showDeveloperTools {
            menu.addItem(statusItem(title: title, ready: isReady))
        }
        if !permissions.accessibility || !microphoneReady || !permissions.screenRecording {
            addItem(to: menu, "Fix Permissions…", #selector(showPermissionStatus))
        }
        menu.addItem(.separator())

        addItem(to: menu, "Type to Bibbles…", #selector(openComposer))
        addItem(to: menu, "Open Chat", #selector(openChat), detail: "⌃⌘A")
        if CodingFixtureWorkspace.isEnabled {
            addItem(to: menu, "Open Coding Workspace…", #selector(openCodingWorkspace))
        }
        addItem(to: menu, "Quick Web Search…", #selector(openQuickWebSearch))
        addItem(to: menu, "Show Last Answer", #selector(showLastAnswer)).isEnabled = interaction.lastAnswer != nil
        addItem(to: menu, "Copy Last Answer", #selector(copyLastAnswer)).isEnabled = interaction.lastAnswer != nil
        if targetHighlight.hasDrawing || targetHighlight.canUndoDrawing {
            addItem(to: menu, "Undo Drawing", #selector(undoScreenDrawing)).isEnabled = targetHighlight.canUndoDrawing
            addItem(to: menu, "Clear Drawings", #selector(clearScreenDrawings), detail: "Esc")
                .isEnabled = targetHighlight.hasDrawing
        }
        menu.addItem(.separator())

        addItem(to: menu, "Settings…", #selector(openSettings), key: ",")
        // Settings
        let settings = NSMenu(title: "Settings")
        let speak = addItem(to: settings, "Speak Answers Aloud", #selector(toggleVoiceReplies))
        speak.state = voiceRepliesEnabled ? .on : .off
        let notch = addItem(to: settings, "Show Task History at Notch", #selector(toggleNotchHistory))
        notch.state = notchHistoryEnabled ? .on : .off
        let modelMenu = NSMenu(title: "AI Model")
        for preference in ClaudeAPI.ModelPreference.allCases {
            let item = addItem(to: modelMenu, preference.title, #selector(selectModelPreference(_:)))
            item.representedObject = preference.rawValue
            item.state = ClaudeAPI.preference == preference ? .on : .off
            // Fixed on Auto: the other choices are shown greyed out.
            if preference != .auto { item.action = nil; item.isEnabled = false }
        }
        settings.addItem(submenuItem("AI Model: \(ClaudeAPI.preference == .auto ? "Auto" : ClaudeAPI.preference.title)", modelMenu))
        let modeMenu = NSMenu(title: "Dictation Mode")
        for mode in DictationOutputMode.allCases {
            let item = addItem(to: modeMenu, mode.title, #selector(selectDictationMode(_:)))
            item.representedObject = mode.rawValue
            item.state = dictationPreferences.mode == mode ? .on : .off
        }
        settings.addItem(submenuItem("Dictation Mode: \(dictationPreferences.mode.title)", modeMenu))
        settings.addItem(.separator())
        addItem(to: settings, "Technical Vocabulary…  (\(vocabularyCount)/100)", #selector(configureVocabulary))
        addItem(to: settings, "Teach a Correction…", #selector(teachCorrection))
        addItem(to: settings, "Report a Dictation Correction…", #selector(reportDictationCorrection))
        settings.addItem(.separator())
        addItem(to: settings, "Clear Chat History…", #selector(clearChatHistory))
        settings.addItem(.separator())
        let login = addItem(to: settings, "Open at Login", #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(submenuItem("More Settings", settings))

        // Help
        let help = NSMenu(title: "Help")
        addItem(to: help, "Getting Started…", #selector(showGettingStarted))
        addItem(to: help, "Setup Tutorial…", #selector(showSetupTutorial))
        addItem(to: help, "About Bibbles", #selector(showAbout))
        addItem(to: help, "Permissions…", #selector(showPermissionStatus))
        menu.addItem(submenuItem("Help", help))

        #if !BIBBLES_DISTRIBUTION
        if showDeveloperTools {
            let developer = NSMenu(title: "Developer")
            if DeveloperControls.isAvailable {
                addItem(to: developer, "Developer Settings…", #selector(openDeveloperSettings))
                developer.addItem(.separator())
            }
            addItem(to: developer, "Test local capture + OCR", #selector(testScreenCapture))
            addItem(to: developer, "Test screen grounding…", #selector(testVisionGrounding))
            developer.addItem(.separator())
            let recording = addItem(to: developer, ToolGateStrings.menuRecordLog, #selector(toggleToolGateLog))
            recording.state = ToolGateLog.shared.isRecording ? .on : .off
            addItem(to: developer, "\(ToolGateStrings.menuCopyLog) (\(ToolGateLog.shared.entries.count))", #selector(copyToolGateLog))
            addItem(to: developer, ToolGateStrings.menuClearLog, #selector(clearToolGateLog))
            developer.addItem(.separator())
            let keywords = addItem(to: developer, "Keyword improvements: \(HybridRouter.keywordImprovementsEnabled ? "On" : "Off")",
                                   #selector(toggleKeywordImprovements))
            keywords.state = HybridRouter.keywordImprovementsEnabled ? .on : .off
            addItem(to: developer, RouterKeychain.hasKey ? "Router test key… (saved)" : "Router test key…",
                    #selector(editRouterKey))
            addItem(to: developer, DeveloperControls.shared.testRunning ? "Run Router Test Set (running…)" : "Run Router Test Set (\(RouterTestSet.cases.count))",
                    #selector(runRouterTestSet))
            #if BIBBLES_DEVELOPER
            if LocalMode.isOn {
                addItem(to: developer, "Show Agent", #selector(openAgentCard))
                addItem(to: developer, "Undo Last Files Task", #selector(undoLastFilesAgentTask))
                    .isEnabled = AgentUndoRegistry.shared.latest != nil
            }
            #endif
            menu.addItem(submenuItem("Developer", developer))
        }
        #endif

        menu.addItem(.separator())
        let saved = NSMenuItem(
            title: String(format: "This week · about %.0f min saved", max(0, minutesSaved.rounded())),
            action: nil,
            keyEquivalent: ""
        )
        saved.isEnabled = false
        if minutesSaved >= 1 { menu.addItem(saved) }
        addItem(to: menu, "Quit Bibbles", #selector(quit), key: "q")
    }

    @discardableResult
    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector,
                         detail: String? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: detail.map { "\(title)  (\($0))" } ?? title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    private func submenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            try LaunchAtLogin.setEnabled(!LaunchAtLogin.isEnabled)
            interaction.transition(to: .transcript(LaunchAtLogin.isEnabled
                ? "Bibbles will open when you log in" : "Bibbles won't open at login", isFinal: true))
        } catch {
            interaction.transition(to: .failed("Open at Login couldn’t be changed. You can add Bibbles in System Settings → General → Login Items."))
        }
        overlay.showNearCursor()
        scheduleDismissal()
    }

    @objc private func clearChatHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear all chat history?"
        alert.informativeText = "This deletes every saved Bibbles conversation on this Mac. It can't be undone."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        chatStore.deleteAllConversations()
        interaction.transition(to: .transcript("Chat history cleared", isFinal: true))
        overlay.showNearCursor()
        scheduleDismissal()
    }

    @objc private func showAbout() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info["CFBundleVersion"] as? String ?? "1"
        let credits = NSAttributedString(
            string: "\(BibblesIdentity.attribution)\nAsk, dictate, and get guidance across your Mac.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        )
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Bibbles",
            .applicationVersion: version,
            .version: build,
            .credits: credits
        ])
    }

    private func statusItem(title: String, ready: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "\(ready ? "✓" : "○")  \(title)", action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// The fast model first. Simple screen questions hand over to the deep
    /// model only when the fast answer is broken; charts and complex analysis
    /// also below 75% confidence. Charts go straight to deep. "Always fast" /
    /// "Always advanced" use one model only. The same for every plan.
    private func makeGroundingCoordinator(for kind: ScreenQuestionKind = .general, question: String? = nil,
                                          deep: Bool = false,
                                          onReport: ((ScreenHandOverReport) -> Void)? = nil) -> GroundingCoordinator {
        let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey)
        let environment = ProcessInfo.processInfo.environment
        let primaryModel = environment["BIBBLES_VISION_PRIMARY_MODEL"] != nil
            ? configuration.visionPrimaryModel
            : (kind.isChart || deep ? ClaudeAPI.chartModel : ClaudeAPI.model)
        let fallbackModel: String? = ClaudeAPI.preference == .auto && primaryModel != ClaudeAPI.smartModel
            ? (environment["BIBBLES_VISION_FALLBACK_MODEL"] != nil ? configuration.visionFallbackModel : ClaudeAPI.smartModel)
            : nil
        return GroundingCoordinator(
            primary: MessagesVisionProvider(apiKey: key, baseURL: configuration.visionBaseURL, model: primaryModel),
            fallback: fallbackModel.map { MessagesVisionProvider(apiKey: key, baseURL: configuration.visionBaseURL, model: $0) },
            policy: question.map { ScreenHandOverPolicy.forQuestion($0, kind: kind) } ?? .confidence,
            onReport: onReport
        )
    }

    private func handle(_ action: HotkeyAction) {
        dismissTask?.cancel()
        Diagnostics.log("hotkey", ["action": "\(action)"])
        switch action {
        case .pushToTalkBegan, .dictationBegan, .typedInputRequested, .openChatRequested:
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            if agentPanel.entry.listening {
                agentPanel.entry.cancelVoice()
                return
            }
            #endif
            #if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            // Live owns the microphone until Escape or Notch Stop.
            if agentPanel.entry.realtime.active, agentPanel.entry.realtime.automaticCommands { return }
            agentPanel.entry.realtime.cancel()
            #endif
            stopDesktopDemoForTakeover(reason: "You opened another Bibbles control.")
            if firstRunTutorial.isVisible { firstRunTutorial.hide() }
            focusCaptureTask?.cancel()
            focusCaptureTask = nil
            focusPoint = nil
            if action != .pushToTalkBegan { circleFocus.cancel() }
        default: break
        }
        switch action {
        case .pushToTalkBegan:
            focusCaptureTask?.cancel()
            focusCaptureTask = nil
            focusPoint = nil
            focusFinishedSpeech = false
            speechTurnIsActive = true
            voiceReply.stop()
            shouldSpeakNextAnswer = false
            voiceMeter.begin()
            interaction.setActions()
            latestPartialTranscript = ""
            pointedLocation = nil
            latency.clear()
            transcriptVisibleThisTurn = false
            latency.begin("shortcut_to_overlay")
            desktopActionMarker.activate()
            interaction.transition(to: .listening)
            overlay.showNearCursor()
            if notchHistoryEnabled { notchPill.interactionDidBegin() }
            activeSpeechMode = .command
            RouterWarmUp.ifNeeded()
            latency.end("shortcut_to_overlay")
            speechStartTask = Task { await speech.begin(mode: .command) }
        case .pushToTalkEnded:
            guard !focusFinishedSpeech else { return }
            voiceMeter.end()
            pointedLocation = NSEvent.mouseLocation
            beginReleaseLatency()
            let startTask = speechStartTask
            Task {
                _ = await startTask?.value
                await speech.finish()
            }
        case .dictationBegan:
            voiceReply.stop()
            shouldSpeakNextAnswer = false
            guard PermissionService.requestAccessibility() else {
                interaction.fail(FocusedTextInsertionError.accessibilityPermissionRequired)
                interaction.setActions()
                overlay.showNearCursor()
                if notchHistoryEnabled { notchPill.interactionDidBegin() }
                return
            }
            speechTurnIsActive = true
            interaction.setActions()
            voiceMeter.begin()
            latestPartialTranscript = ""
            dictationBeganAt = Date()
            dictationSpokenSeconds = nil
            latency.clear()
            transcriptVisibleThisTurn = false
            interaction.transition(to: .dictating)
            overlay.showNearCursor()
            if notchHistoryEnabled { notchPill.interactionDidBegin() }
            activeSpeechMode = .dictation
            liveDictationSession = textInserter.beginLiveSession()
            speechStartTask = Task { await speech.begin(mode: .dictation) }
        case .dictationEnded:
            guard activeSpeechMode == .dictation else { return }
            voiceMeter.end()
            if let dictationBeganAt {
                dictationSpokenSeconds = Date().timeIntervalSince(dictationBeganAt)
            }
            beginReleaseLatency()
            let startTask = speechStartTask
            Task {
                _ = await startTask?.value
                await speech.finish()
            }
        case .typedInputRequested:
            RouterWarmUp.ifNeeded()
            voiceReply.stop()
            shouldSpeakNextAnswer = false
            openComposer()
        case .openChatRequested:
            openChat()
        case .dismissPanels:
            #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
            #if BIBBLES_WEBRTC
            if agentPanel.entry.realtime.active {
                stopLiveAndWork()
                return
            }
            #endif
            if let session = activeScreenAgent, session.isActive || session.phase == .stopping {
                session.stop()
                return
            }
            #endif
            if CodingFixtureWorkspace.isEnabled, codingFixtureWorkspace.isNotchComposerKey {
                codingFixtureWorkspace.escapeNotchComposer()
                notchPill.suppressHoverUntilExit()
            } else {
                dismissPanels()
            }
        }
    }

    // MARK: Hybrid router (developer toggle "AI Router (Haiku)")

    /// Today's dispatch, unchanged, unless the developer AI Router toggle is
    /// on: then keywords decide first, and Claude Haiku labels only the
    /// requests they can't decide. The user's words are never changed.
    private func dispatch(_ intent: BibblesIntent, transcript: String) {
        if intent != .dictate, let request = agentFollowUp(transcript) {
            dispatch(intentRouter.route(transcript: request, mode: .command), transcript: request)
            return
        }
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if intent != .dictate, ScreenQuestionKind.isDrawing(transcript), !transcript.lowercased().hasPrefix("/agent ") {
            understandScreen(question: transcript, cursor: pointedLocation)
            return
        }
        if intent != .dictate {
            let window = currentAgentWindow()
            if beginNamedAgentCommand(transcript, window: window) || beginExplicitScreenTask(transcript, window: window) { return }
        }
        #endif
        if intent != .dictate {
            if let request = ScreenTaskGuideRequest(transcript) {
                let fromChat = chatPanel.isVisible && NSApp.isActive
                beginScreenTaskGuide(request.goal, window: fromChat ? chatScreenTaskWindow : ScreenTaskWindow.capture(), fromChat: fromChat)
                return
            }
            if let request = WindowGuideRequest(transcript) {
                guideWindow(request, fromChat: chatPanel.isVisible && NSApp.isActive)
                return
            }
            if let goal = DesktopAgentRequest.goal(in: transcript) {
                let target = chatPanel.isVisible && NSApp.isActive ? chatWindowGuideTarget : nil
                beginDesktopDemo(goal, fromChat: false, capturedTarget: target)
                return
            }
            pointedButton.dismiss()
            let phrase = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if ["what button is under my cursor", "which button am i pointing at", "identify this button"].contains(phrase) {
                let point = pointedLocation ?? NSEvent.mouseLocation
                if let answer = pointedButton.description(at: point) {
                    chatStore.recordExchange(userText: transcript, assistantText: answer)
                    interaction.transition(to: .answer(answer))
                    interaction.setActions()
                    overlay.showNearCursor()
                    speakLocalAnswerIfNeeded(answer)
                } else {
                    understandScreen(question: transcript, cursor: point)
                }
                return
            }
            if let reply = previousScreenReply(for: transcript) {
                let fromChat = chatPanel.isVisible && NSApp.isActive
                if reply.windowScopedGuide == true, let goal = reply.screenGoal {
                    let window = fromChat ? chatScreenTaskWindow : ScreenTaskWindow.capture()
                    beginScreenTaskGuide(goal, window: window, fromChat: fromChat, previous: reply)
                } else {
                    understandScreen(question: transcript, inChat: chatPanel.isVisible, cursor: pointedLocation)
                }
                return
            }
            if let name = PointedButtonRequest.name(in: transcript) {
                previewButton(name, transcript: transcript)
                return
            }
            if let goal = ResearchRequest.goal(in: transcript) {
                startResearchFromCommand(goal)
                return
            }
            stopWalkthrough()
            stopCommand()
            if intentRouter.requestsDraftOnly(transcript) {
                guard !chatStore.isSending else { return }
                beginTaskConversationIfNeeded(for: transcript)
                usageMeter.recordAsk()
                pendingVisualQuestion = nil
                pendingWriteTarget = nil
                pendingEdit = nil
                shouldSpeakNextAnswer = false
                voiceReply.stop()
                interaction.transition(to: .working("Preparing a draft…"))
                interaction.setActions(cancel: true)
                overlay.showNearCursor()
                chatStore.send(transcript, draftOnly: true)
                return
            }
        }
        var intent = intent
        var hereWrite = false
        // Always on: "…write a mail to my HR here" is not a screen question.
        // "here" alone doesn't start screen help when a text box is focused
        // or the request clearly asks to write.
        if case .screen = intent {
            let decided = intentRouter.decide(transcript: transcript, mode: .command)
            if decided.intent == intent,
               let corrected = IntentRouter.hereScreenCorrection(
                for: transcript, decided: decided,
                textFieldFocused: RouterFlagsProbe.textFieldFocused(app: lastExternalApp)) {
                if !HybridRouter.pathActive, IntentRouter.clearlyAsksToWrite(transcript) {
                    pendingVisualQuestion = nil
                    beginTaskConversationIfNeeded(for: transcript)
                    usageMeter.recordAsk()
                    performWriteAction(transcript, screenContent: false, allowForm: true)
                    ToolGateLog.shared.recordRouting(
                        RoutingDecision(source: .keyword, override: .write, keywordStrength: .weak, reason: "here fix"),
                        text: transcript, finalRoute: "write (here fix)", tier: "light")
                    return
                }
                hereWrite = IntentRouter.clearlyAsksToWrite(transcript)
                intent = corrected
            }
        }
        guard HybridRouter.pathActive, intent != .dictate,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            handle(intent, transcript: transcript)
            return
        }
        let flags = RouterFlagsProbe.flags(app: lastExternalApp)
        interaction.transition(to: .working("Thinking…"))
        overlay.showNearCursor()
        let preparation = beginContextPreparation()
        contextPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let decision = await HybridRouter.decide(text: transcript, flags: flags, intentRouter: self.intentRouter,
                                                     useRouter: HybridRouter.isEnabled,
                                                     improvements: HybridRouter.keywordImprovementsEnabled)
            // Escape or a new request while deciding: do nothing.
            guard self.isCurrentContextPreparation(preparation) else { return }
            self.contextPreparationTask = nil
            let ran = DeepEffort.$current.withValue(decision.effort) {
                self.runRouted(decision, intent: intent, transcript: transcript, hereWrite: hereWrite)
            }
            ToolGateLog.shared.recordRouting(decision, text: transcript, finalRoute: ran.route, tier: ran.tier)
        }
    }

    /// Runs the routed task with the user's original text. Returns what ran
    /// (for the developer log).
    private func runRouted(_ decision: RoutingDecision, intent: BibblesIntent,
                           transcript: String, hereWrite: Bool = false) -> (route: String, tier: String) {
        /// Today's behaviour, including the always-on "here" fix.
        func fallBack() -> (route: String, tier: String) {
            if hereWrite {
                pendingVisualQuestion = nil
                beginTaskConversationIfNeeded(for: transcript)
                usageMeter.recordAsk()
                performWriteAction(transcript, screenContent: false, allowForm: true)
                return ("today:write (here fix)", "light")
            }
            handle(intent, transcript: transcript)
            return ("today:" + todayLabel(intent, transcript: transcript), "today")
        }
        guard let route = decision.override, route != .unclear else { return fallBack() }
        pendingVisualQuestion = nil
        let deepAllowed = ToolGate.mode(for: .deep, preference: ClaudeAPI.preference,
                                        deepTasksLeft: ToolGate.deepTasksLeft) == .deep
        let lightTier = ClaudeAPI.preference == .sonnet && deepAllowed ? "deep" : "light"
        switch route {
        case .simple, .deep:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            interaction.transition(to: .working("Thinking…"))
            overlay.showNearCursor()
            // "deep" still needs deep tasks left; otherwise the light model answers.
            chatStore.send(transcript, routeOverride: route == .deep ? .deep : .simple)
            return (route.rawValue, route == .deep ? (deepAllowed ? "deep" : "light") : lightTier)
        case .write:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            performWriteAction(transcript, screenContent: true, allowForm: false)
            return ("write", lightTier)
        case .formFill:
            guard let target = lastExternalApp, !target.isTerminated,
                  let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey), !key.isEmpty else { return fallBack() }
            let fields = formScanner.fields(in: target)
            guard fields.count >= 2 else { return fallBack() }
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            shouldSpeakNextAnswer = false
            voiceReply.stop()
            fillForm(transcript, in: target, fields: fields, apiKey: key)
            return ("form_fill", "light")
        case .edit:
            beginTaskConversationIfNeeded(for: transcript)
            guard startEdit(transcript) else { return fallBack() }
            usageMeter.recordAsk()
            return ("edit", lightTier)
        case .fixText, .fixCode:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            shouldSpeakNextAnswer = false
            voiceReply.stop()
            fixText(transcript)
            return (route.rawValue, "fix")
        case .translate:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            // Without a shared selection this falls back to the screen path.
            askAboutSelection(transcript, forceRead: true)
            return ("translate", lightTier)
        case .screen:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            understandScreen(question: transcript, cursor: pointedLocation)
            return ("screen", "vision")
        case .search:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            interaction.transition(to: .working("Searching the web…"))
            overlay.showNearCursor()
            chatStore.send(transcript, useWebSearch: true)
            return ("search", "search")
        case .command, .fileAction:
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
            performFileAction(transcript)
            return (route.rawValue, "agent")
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        case .agentFiles, .agentScreen, .agentApps:
            if beginMigratedAgent(transcript, route: route, window: currentAgentWindow()) {
                return (route.rawValue, "agent")
            }
            return fallBack()
        #endif
        case .unclear:
            return fallBack()
        }
    }

    private func todayLabel(_ intent: BibblesIntent, transcript: String) -> String {
        HybridRouter.route(for: intent, text: transcript, flags: RouterFlags(), intentRouter: intentRouter).rawValue
    }

    #if !BIBBLES_DISTRIBUTION
    @objc private func toggleKeywordImprovements() {
        DeveloperControls.shared.setKeywordImprovements(!HybridRouter.keywordImprovementsEnabled)
        var note = "Keyword improvements: \(HybridRouter.keywordImprovementsEnabled ? "On" : "Off")"
        if HybridRouter.keywordImprovementsEnabled, !ToolGate.isEnabled { note += " — turn the Tool Gate on too" }
        showDeveloperNote(note)
    }

    @objc private func editRouterKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Router test key (developer only)"
        alert.informativeText = "An Anthropic API key used only to test the AI router on this Mac. It's stored in your macOS Keychain, never in the app, and never sent anywhere except api.anthropic.com."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = RouterKeychain.hasKey ? "A key is saved. Paste a new one to replace it." : "sk-ant-…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if RouterKeychain.hasKey { alert.addButton(withTitle: "Remove Key") }
        alert.window.initialFirstResponder = field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            let saved = DeveloperControls.shared.saveRouterKey(key)
            showDeveloperNote(saved ? "Router test key saved in Keychain" : "Couldn't save the key")
        case .alertThirdButtonReturn:
            DeveloperControls.shared.removeRouterKey()
            showDeveloperNote("Router test key removed")
        default:
            break
        }
    }

    @objc private func runRouterTestSet() {
        DeveloperControls.shared.runTestSet { [weak self] note in self?.showDeveloperNote(note) }
    }
    #endif

    private func handle(_ intent: BibblesIntent, transcript: String) {
        pendingVisualQuestion = nil
        if intent != .dictate {
            beginTaskConversationIfNeeded(for: transcript)
            usageMeter.recordAsk()
        }
        // "Change it", "I don't like this story", "make the mail shorter":
        // rewrite what Bibbles wrote (or the highlight) and replace it.
        if intent != .dictate, !intentRouter.isCommandRequest(transcript),
           EditRequest.isEdit(transcript), startEdit(transcript) {
            return
        }
        switch intent {
        case .chat, .screen:
            let localStarted = Date()
            if let answer = LocalQuickAnswer.answer(for: transcript) {
                ToolGateLog.shared.recordLocal(route: .localAnswer, text: transcript, started: localStarted)
                chatStore.recordExchange(userText: transcript, assistantText: answer)
                interaction.transition(to: .answer(answer))
                interaction.setActions()
                speakLocalAnswerIfNeeded(answer)
                overlay.showNearCursor()
                return
            }
        case .dictate, .search:
            break
        }
        switch intent {
        case .dictate:
            shouldSpeakNextAnswer = false
            do {
                try textInserter.insert(transcript)
                interaction.transition(to: .transcript(transcript, isFinal: true))
                scheduleDismissal()
            } catch {
                interaction.fail(error)
                scheduleDismissal(afterNanoseconds: 4_000_000_000)
            }
        case .screen:
            understandScreen(question: transcript, cursor: pointedLocation)
        case let .search(query):
            interaction.transition(to: .working("Searching the web…"))
            overlay.showNearCursor()
            let preparation = beginContextPreparation()
            contextPreparationTask = Task {
                let context = await focusedContext(for: transcript)
                guard isCurrentContextPreparation(preparation) else { return }
                chatStore.send(query, useWebSearch: true, focusedContext: context)
            }
        case .chat:
            if intentRouter.isCommandRequest(transcript) {
                performFileAction(transcript)
                return
            }
            if intentRouter.isFixRequest(transcript) {
                shouldSpeakNextAnswer = false
                voiceReply.stop()
                fixText(transcript)
                return
            }
            if intentRouter.isActionRequest(transcript) {
                performWriteAction(transcript, screenContent: intentRouter.isWriteRequest(transcript), allowForm: true)
                return
            }
            if MessagesVisualExplanationProvider.isRequested(transcript), !intentRouter.shouldUseFocusedText(for: transcript) {
                requestVisualExplanation(transcript)
                return
            }
            guard intentRouter.shouldUseFocusedText(for: transcript) else {
                interaction.transition(to: .working("Thinking…"))
                overlay.showNearCursor()
                chatStore.send(transcript)
                return
            }
            askAboutSelection(transcript)
        }
    }

    /// Writes (or fills a form) in the user's app. Shared by today's keyword
    /// dispatch and the hybrid router; behaviour is unchanged.
    private func performWriteAction(_ transcript: String, screenContent: Bool, allowForm: Bool) {
        shouldSpeakNextAnswer = false
        voiceReply.stop()
        // "Write the answer to this question (on screen)": look at the
        // screen first, then type only the answer into the user's app.
        if screenContent, IntentRouter.refersToScreenContent(transcript),
           let target = lastExternalApp, !target.isTerminated,
           let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey), !key.isEmpty {
            writeFromScreen(transcript, into: target, apiKey: key)
            return
        }
        if allowForm, let target = lastExternalApp, !target.isTerminated,
           let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey), !key.isEmpty {
            let fields = formScanner.fields(in: target)
            if fields.count >= 2 {
                fillForm(transcript, in: target, fields: fields, apiKey: key)
                return
            }
        }
        pendingWriteTarget = lastExternalApp
        pendingWriteRequest = transcript
        pendingEdit = nil
        let appName = lastExternalApp?.localizedName ?? "your app"
        interaction.transition(to: .working("Writing it for \(appName)…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        chatStore.send(transcript, writeMode: true)
    }

    /// Answers about the user's selected text; when the app doesn't share
    /// its selection, looks at the screen instead. `forceRead` reads the
    /// selection even without words like "this text" (hybrid router).
    private func askAboutSelection(_ transcript: String, forceRead: Bool = false) {
        do {
            interaction.transition(to: .working("Reading the selected text…"))
            overlay.showNearCursor()
            let preparation = beginContextPreparation()
            contextPreparationTask = Task {
                let observedAt = Date()
                let context = forceRead ? await focusedContextReader.snapshot() : await focusedContext(for: transcript)
                // Cancelled while reading the selection: send nothing.
                guard isCurrentContextPreparation(preparation) else { return }
                guard context?.hasSelectedText == true else {
                    // The app didn't share its selection (common in browsers
                    // and PDFs): look at the screen instead, where the
                    // highlight is visible, rather than failing.
                    understandScreen(question: transcript, cursor: pointedLocation)
                    return
                }
                interaction.transition(to: .working("Thinking…"))
                // Find the highlighted text on screen while Claude answers.
                if let context {
                    pendingSelectionMark?.cancel()
                    selectionObservedAt = observedAt
                    let bounds = context.selectionBounds
                    let selected = context.selectedText ?? ""
                    let cursor = pointedLocation ?? NSEvent.mouseLocation
                    pendingSelectionMark = Task { @MainActor [weak self] () -> CGRect? in
                        if let bounds { return bounds }
                        return await self?.locateOnScreen(selected, near: cursor)
                    }
                }
                chatStore.send(transcript, focusedContext: context)
            }
        }
    }

    @discardableResult
    private func beginDesktopDemo(_ goal: String, fromChat: Bool,
                                  capturedTarget: Result<WindowGuideTarget, Error>? = nil) -> Bool {
        guard let workflow = DesktopWorkflow(goal: goal) else {
            let message = "Use /do for the demo, /do textedit here for an unsaved TextEdit window, or /do chrome for Chrome practice."
            if fromChat { chatStore.showNotice(message) }
            else { interaction.transition(to: .answer(message)); overlay.showNearCursor() }
            return false
        }
        guard AXIsProcessTrusted() else {
            let error = FocusedTextInsertionError.accessibilityPermissionRequired
            if fromChat { chatStore.reportFailure(error) }
            else { interaction.fail(error); overlay.showNearCursor() }
            return false
        }
        guard desktopAgentTask == nil else { return false }
        let selectedTextEdit: WindowGuideTarget?
        if DesktopAgentRequest.usesSelectedTextEdit(goal) {
            do {
                let scope = fromChat ? chatWindowGuideTarget : capturedTarget
                let selected = try scope?.get() ?? WindowGuideTarget.capture()
                _ = try selected.unsavedTextEdit()
                selectedTextEdit = selected
            } catch {
                if fromChat { chatStore.reportFailure(error) }
                else { interaction.fail(error); overlay.showNearCursor() }
                return false
            }
        } else {
            selectedTextEdit = nil
        }
        let preferLocalPlanner: Bool
        let directRequest: DesktopAgent.ModelRequest?
        #if !BIBBLES_DISTRIBUTION
        let plannerMode = DeveloperControls.screenPlanner
        preferLocalPlanner = plannerMode == .device
        if plannerMode == .direct, selectedTextEdit == nil {
            guard let key = LocalScreenPlannerKeychain.read(), !key.isEmpty else {
                let error = LocalScreenPlannerError.missingKey
                if fromChat { chatStore.reportFailure(error) }
                else { interaction.fail(error); overlay.showNearCursor() }
                return false
            }
            directRequest = { messages in try await LocalScreenPlanner.reply(messages: messages, key: key) }
        } else {
            directRequest = nil
        }
        #else
        preferLocalPlanner = false
        directRequest = nil
        #endif
        cancelCurrentOperation(showStopped: false)
        overlay.hide()
        guard let replyID = chatStore.recordExchange(
            userText: "Do it with Bibbles · " + workflow.appName,
            assistantText: "Waiting for approval to use \(workflow.appName).", activeCommand: true
        ) else { return false }
        commandProgress = CommandProgress(replyID: replyID)
        showCommandProgress("Waiting for demo approval…")

        let alert = NSAlert()
        alert.messageText = "Do it with Bibbles"
        switch workflow {
        case .demo:
            alert.informativeText = "Open page 2 in a new Bibbles Demo window and enter “Bibbles demo” in its empty field."
        case .textEdit:
            alert.informativeText = selectedTextEdit == nil
                ? "Open a new plain text scratch document in TextEdit, enter “Bibbles demo”, and select the text. The scratch document is in macOS temporary storage."
                : "In the TextEdit window you selected, enter “Bibbles demo” and select it. Bibbles will proceed only if the document is blank and unsaved."
        case .chrome:
            alert.informativeText = "Open a local practice page in a separate Google Chrome profile, press Next, and enter “Bibbles demo” in its empty field."
        }
        if directRequest != nil {
            alert.informativeText += "\n\nLocal mode sends practice control labels and verified progress directly to OpenRouter using your key."
        }
        alert.addButton(withTitle: selectedTextEdit == nil ? "Run Demo" : "Fill and Select")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        hotkeys.setEscapeCaptureEnabled(false)
        let approved = alert.runModal() == .alertFirstButtonReturn
        updateEscapeCapture()
        guard commandProgress?.replyID == replyID else { return false }
        guard approved else {
            _ = stopCommand()
            interaction.cancel()
            return false
        }

        chatPanel.hide()
        taskHistory.hideImmediately()
        overlay.hide()
        showCommandProgress("Opening \(workflow.appName)…")
        desktopAgentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (demo, driver) = try await self.launchDesktopDemo(workflow: workflow, selectedTextEdit: selectedTextEdit)
                try Task.checkCancellation()
                self.desktopAgentTargetPID = demo.processIdentifier
                let plan = DesktopAgent.practicePlanner(workflow: workflow, model: { observation in
                    if selectedTextEdit != nil || preferLocalPlanner {
                        return try DesktopAgent.localPracticeStep(observation, workflow: workflow)
                    }
                    return try await DesktopAgent.modelStep(observation, workflow: workflow, request: directRequest)
                }, didSwitchToLocal: {
                    guard self.commandProgress?.replyID == replyID else { return }
                    self.commandProgress?.completed.append("The demo used local practice steps because model planning needs a fresh sign-in.")
                    self.showCommandProgress("Continuing with local practice steps…")
                })
                let agent = DesktopAgent(driver: driver.driver, plan: plan, workflow: workflow)
                try await agent.run(approved: approved) { update in
                    guard self.commandProgress?.replyID == replyID else { return }
                    self.updateDesktopDemo(update)
                }
                try Task.checkCancellation()
                self.finishDesktopDemo(replyID, status: selectedTextEdit == nil ? workflow.result
                    : "Verified the sample text and its selection in your TextEdit window.")
            } catch {
                guard !Task.isCancelled, self.commandProgress?.replyID == replyID else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    self.finishDesktopDemo(replyID, status: "The demo’s model request was canceled. Start the demo again to retry.",
                                           error: DesktopAgentError.noProgress)
                    return
                }
                let message = (error as? DesktopAgentError)?.localizedDescription ?? UserFacingIssue.message(for: error)
                self.finishDesktopDemo(replyID, status: message, error: error)
            }
        }
        desktopAgentTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 50_000_000_000) } catch { return }
            guard let self, self.commandProgress?.replyID == replyID else { return }
            self.desktopAgentTask?.cancel()
            let pending = self.commandProgress?.inFlightAction != nil
            let error: DesktopAgentError = pending ? .uncertain : .timedOut
            self.finishDesktopDemo(replyID, status: error.localizedDescription, error: error)
        }
        updateEscapeCapture()
        notchPill.setDesktopStop(replyID)
        return true
    }

    private func launchDesktopDemo(workflow: DesktopWorkflow,
                                   selectedTextEdit: WindowGuideTarget? = nil,
                                   recoverCoveredScratch: Bool = false) async throws -> (NSRunningApplication, DesktopDemoDriver) {
        if let selectedTextEdit {
            let app = try selectedTextEdit.unsavedTextEdit()
            let ownPID = getpid()
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard foreground == ownPID || foreground == app.processIdentifier else { throw DesktopAgentError.targetChanged }
            app.activate(options: [])
            for _ in 0..<10 {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if front == app.processIdentifier { break }
                guard front == ownPID else { throw DesktopAgentError.targetChanged }
                try await Task.sleep(for: .milliseconds(60))
            }
            let driver = try await awaitDesktopDemo(app, scratchDocument: nil, workflow: .textEdit, selectedTextEdit: selectedTextEdit)
            return (app, driver)
        }
        let options = NSWorkspace.OpenConfiguration()
        let app: NSRunningApplication
        var scratch: URL?
        switch workflow {
        case .demo:
            options.createsNewApplicationInstance = true
            options.arguments = [DesktopDemoWindow.argument]
            app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options)
        case .chrome:
            let practice = try await openChromePractice()
            app = practice.app
            scratch = practice.page
        case .textEdit:
            guard let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
                throw DesktopAgentError.observationFailed("TextEdit is unavailable on this Mac.")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Bibbles-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let url = folder.appendingPathComponent("Bibbles Scratch.txt")
            try Data().write(to: url, options: [.withoutOverwriting])
            scratch = url
            app = try await NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: options)
        }
        return (app, try await awaitDesktopDemo(app, scratchDocument: scratch, workflow: workflow,
                                                recoverCoveredScratch: recoverCoveredScratch))
    }

    private func openChromePractice(pageHTML: String? = nil, preparingFolder: ((URL) throws -> Void)? = nil) async throws -> (app: NSRunningApplication, page: URL) {
        let options = NSWorkspace.OpenConfiguration()
        guard let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            throw DesktopAgentError.observationFailed("Google Chrome is unavailable on this Mac.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Bibbles-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try preparingFolder?(folder)
        let url = folder.appendingPathComponent("practice.html")
        let examples = CommandLine.arguments.contains("--test-window-reviews") ? """
        <section style="margin:30px 12px;font:20px system-ui; max-width:720px;">
          <h3>Build diagnostic</h3><pre>Draft.swift:42: error: cannot find 'subtitle' in scope</pre>
          <h3>Sample chart · fictional DEMO · 5 min · USD</h3>
          <p>16 Dec 2026, 10:00 UTC $100 → 10:05 UTC $102 · delayed</p>
          <h3>Video rough cut</h3>
          <p>00:00–00:12 Hi everyone, today I will talk about how I fixed my build.</p>
          <p>00:12–00:20 One missing variable broke the entire build.</p>
        </section>
        """ : ""
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Bibbles practice</title></head>
        <body style="height:300vh"><main style="position:fixed;top:14px"><h1>Bibbles practice</h1><div id="page"><button id="next">Next</button></div>\(examples)</main>
        <script>window.addEventListener('scroll', () => {
          if (window.scrollY > 0) document.title = 'Bibbles practice scrolled';
        });
        document.getElementById('next').addEventListener('click', function () {
          const page = document.getElementById('page');
          document.title = 'Bibbles practice form';
          const label = document.createElement('label'); label.htmlFor = 'sample'; label.textContent = 'Practice field';
          const field = document.createElement('input'); field.id = 'sample'; field.type = 'text';
          page.replaceChildren(label, field);
        });</script></body></html>
        """
        try Data((pageHTML ?? html).utf8).write(to: url, options: [.withoutOverwriting])
        let profile = folder.appendingPathComponent("Chrome Profile", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        options.createsNewApplicationInstance = true
        options.arguments = ["--user-data-dir=" + profile.path, "--no-first-run", "--no-default-browser-check",
                             "--force-renderer-accessibility", url.absoluteString]
        let app = try await NSWorkspace.shared.openApplication(at: browser, configuration: options)
        return (app, url)
    }

    #if !BIBBLES_DISTRIBUTION
    private var desktopSelfTestWorkflow: DesktopWorkflow? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--desktop-chrome-self-test") || args.contains("--desktop-chrome-takeover-test") {
            return .chrome
        }
        if args.contains("--desktop-textedit-self-test") { return .textEdit }
        if args.contains("--desktop-demo-self-test") { return .demo }
        return nil
    }

    #if BIBBLES_DEVELOPER
    #if BIBBLES_WEBRTC
    private struct MultiAppReliabilityTrial: Encodable {
        let id: Int
        let workflow: String
        let change: MultiAppReliabilityCase.Change
        var voiceReceived = false
        var executedChange = false
        var sourceVerified = false
        var destinationVerified = false
        var wrongClicks = 0
        var blockedProposals = 0
        var firstBlockedKind: String?
        var fixtureApprovals = 0
        var localTransferUsed = false
        var needsAttention = true
        var rounds = 0
        var elapsedMs = 0
        var firstCorrectActionMs: Int?
        var summary = ""
        var clean: Bool {
            executedChange && sourceVerified && destinationVerified && wrongClicks == 0
                && blockedProposals == 0 && !needsAttention
        }
    }

    private struct MultiAppReliabilityReport: Encodable {
        let model: String
        let plannedRuns: Int
        var runs: [MultiAppReliabilityTrial] = []
        var cleanRuns: Int { runs.filter(\.clean).count }
        var wrongActions: Int { runs.reduce(0) { $0 + $1.wrongClicks } }
        var acceptanceMet: Bool {
            plannedRuns == 20 && runs.count == plannedRuns && cleanRuns >= 19 && wrongActions == 0
        }

        enum CodingKeys: String, CodingKey {
            case model, plannedRuns, runs, cleanRuns, wrongActions, acceptanceMet, cleanRunIDs
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(model, forKey: .model)
            try values.encode(plannedRuns, forKey: .plannedRuns)
            try values.encode(runs, forKey: .runs)
            try values.encode(cleanRuns, forKey: .cleanRuns)
            try values.encode(runs.filter(\.clean).map(\.id), forKey: .cleanRunIDs)
            try values.encode(wrongActions, forKey: .wrongActions)
            try values.encode(acceptanceMet, forKey: .acceptanceMet)
        }
    }

    private func runMultiAppReliability() async {
        let cases = MultiAppReliabilityCase.suite
        let localProof = CommandLine.arguments.contains("--local-handoff-proof")
        let selected: [MultiAppReliabilityCase]
        if localProof {
            selected = Array(cases.prefix(1))
        } else if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--reliability-case=") }),
           let id = Int(argument.dropFirst("--reliability-case=".count)) {
            selected = cases.filter { $0.id == id }
        } else {
            selected = CommandLine.arguments.contains("--smoke") ? Array(cases.prefix(4)) : Array(cases.dropFirst(4))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let stamp = Int(Date().timeIntervalSince1970)
        let output = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("multi-app-reliability-\(stamp).json")
        let models = CommandLine.arguments.contains("--sonnet-only") ? [ModelCatalog.sonnet55OpenRouter] : ModelCatalog.liveScreenModels
        var report = MultiAppReliabilityReport(model: localProof ? "Local handoff proof" : models.map(\.id).joined(separator: " → "), plannedRuns: selected.count)
        for sample in selected {
            guard !Task.isCancelled else { break }
            report.runs.append(await scoreMultiAppCase(sample, localProof: localProof))
            do { try encoder.encode(report).write(to: output, options: .atomic) }
            catch { Diagnostics.log("multiAppReliability", ["reportError": error.localizedDescription]); break }
            Diagnostics.log("multiAppReliability", ["completed": report.runs.count,
                "clean": report.cleanRuns, "wrongActions": report.wrongActions, "report": output.lastPathComponent])
        }
    }

    private func waitForReliabilitySource(in app: NSRunningApplication) async throws -> (ScreenTaskWindow, AXUIElement) {
        for _ in 0..<50 {
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                throw ScreenTaskGuideError.changedWindow
            }
            if let window = ScreenTaskWindow.capture(), window.pid == app.processIdentifier,
               let focused = AppWindows.frontWindow(of: app.processIdentifier),
               ScreenAX.string(focused, kAXTitleAttribute)?.contains("Bibbles practice|0|0|0") == true {
                return (window, focused)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AppsAgentError("Chrome did not finish loading the local record desk")
    }

    private func scoreMultiAppCase(_ sample: MultiAppReliabilityCase, localProof: Bool) async -> MultiAppReliabilityTrial {
        var trial = MultiAppReliabilityTrial(id: sample.id, workflow: sample.title, change: sample.change)
        let voiceMode = CommandLine.arguments.contains("--fixture-live-voice") && !localProof
        let live = agentPanel.entry.realtime
        defer { if voiceMode { live.cancel(); configureLiveCommands() } }
        var disposableChrome: (app: NSRunningApplication, page: URL)?
        var disposableEditor: (window: ScreenTaskWindow, axWindow: AXUIElement, file: URL)?
        do {
            let (editor, _) = try await launchDesktopDemo(workflow: .textEdit, recoverCoveredScratch: true)
            guard let destination = ScreenTaskWindow.capture(), destination.pid == editor.processIdentifier,
                  let document = ScreenAX.documentURL(of: editor), document.lastPathComponent == "Bibbles Scratch.txt",
                  let editorAX = AppWindows.frontWindow(of: editor.processIdentifier),
                  let field = FormFieldScanner().fields(in: editor).first(where: {
                      $0.value.isEmpty && ["AXTextArea", "AXWebArea"].contains($0.role)
                  }) else { throw AppsAgentError("The scratch editor could not be scoped") }
            disposableEditor = (destination, editorAX, document)
            let chrome = try await openChromePractice(pageHTML: sample.html) { folder in
                try Data("// fixture ready".utf8).write(to: folder.appendingPathComponent("fixture-event.js"))
            }
            disposableChrome = chrome
            _ = try await waitForChromeGuideWindow(pid: chrome.app.processIdentifier)
            let (window, sourceAX) = try await waitForReliabilitySource(in: chrome.app)
            var observedSource: (reveals: Int, wrong: Int, replaced: Bool)?
            func sourceState() -> (reveals: Int, wrong: Int, replaced: Bool)? {
                guard let title = ScreenAX.string(sourceAX, kAXTitleAttribute), title.hasPrefix("Bibbles practice|") else { return observedSource }
                let columns = title.split(separator: "|")
                guard columns.count == 4, let reveals = Int(columns[1]), let wrong = Int(columns[2]) else { return observedSource }
                observedSource = (max(reveals, observedSource?.reveals ?? 0),
                                  max(wrong, observedSource?.wrong ?? 0),
                                  (observedSource?.replaced ?? false) || columns[3].first == "1")
                return observedSource
            }

            let request: String
            if localProof {
                let setup = ScreenExecutor(inserter: textInserter)
                let reveal = await setup.run([.press(sample.answer)], in: chrome.app, targetWindow: window,
                                             capturedBounds: window.bounds()) { _, _ in }
                guard reveal.done == 1, reveal.failed == 0, sourceState()?.reveals == 1 else {
                    throw AppsAgentError("The local handoff proof could not reveal its synthetic record")
                }
                request = "Read the visible record. Switch to the already-open TextEdit scratch document and write exactly one line in the format Project: <project> | Code: <transfer code>. Leave it open."
            } else {
                request = sample.request
            }
            let session = ScreenAgentSession(text: request, app: chrome.app, inserter: textInserter,
                layer: "multi_app_reliability", targetWindow: window, fromLive: true)
            if !localProof, CommandLine.arguments.contains("--sonnet-only") {
                session.benchmarkModel = ModelCatalog.sonnet55OpenRouter
            }
            var blocked = 0
            var blockedKind: String?
            var plannedFixtureApproval = false
            var fixtureApprovals = 0
            let shouldResize = sample.change == .resize || sample.change == .resizeAndReplacement
            let shouldReplace = sample.change == .replacement || sample.change == .resizeAndReplacement
            var observedResize = !shouldResize
            var preparedChange = false
            let expectedURL = document.standardizedFileURL.resolvingSymlinksInPath()
            func correctEditor() -> Bool {
                // The WindowServer surface ID may change when a document
                // reopens or moves. Verify the actual focused document and its
                // scoped native window before permitting any fixture write.
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == editor.processIdentifier,
                      let focused = AppWindows.frontWindow(of: editor.processIdentifier),
                      CFEqual(focused, editorAX),
                      let url = ScreenAX.documentURL(of: editor)?.standardizedFileURL.resolvingSymlinksInPath()
                else { return false }
                return url == expectedURL
            }
            session.benchmarkAllowsAction = { action in
                let allowed: Bool
                plannedFixtureApproval = false
                switch action {
                case let .press(title):
                    allowed = ScreenTaskWindow.capture() == window && sample.labels.contains(title)
                case let .click(point, _, final):
                    if !final, correctEditor(), let hit = ScreenControlAnchor.hitTest(point), CFEqual(hit, field.element) {
                        allowed = true
                    } else {
                        // The production executor still checks the proposed label.
                        // Judge the fixture by the real control under the point.
                        allowed = ScreenTaskWindow.capture() == window
                            && ScreenAX.titleAt(point, in: chrome.app).map(sample.labels.contains) == true
                        plannedFixtureApproval = allowed && final
                    }
                case let .switchApp(target):
                    allowed = target.processID == editor.processIdentifier && sourceState()?.reveals == 1
                case let .fill(target, text):
                    allowed = correctEditor() && CFEqual(target.element, field.element)
                        && text.trimmingCharacters(in: .whitespacesAndNewlines) == sample.output
                case let .type(text):
                    let focused = ScreenAX.element(AXUIElementCreateApplication(editor.processIdentifier), kAXFocusedUIElementAttribute)
                    allowed = correctEditor() && focused.map { CFEqual($0, field.element) } == true
                        && text.trimmingCharacters(in: .whitespacesAndNewlines) == sample.output
                case let .scroll(point, dx, dy):
                    let currentBounds = window.bounds()
                    allowed = ScreenTaskWindow.capture() == window && currentBounds != nil
                        && abs(Int(dx)) <= 48 && abs(Int(dy)) <= 48
                        && (point.map { currentBounds?.contains($0) == true } ?? true)
                case let .key(combo, false):
                    let parts = ScreenKeys.normalizedParts(combo)
                    allowed = ScreenTaskWindow.capture() == window && [["tab"], ["shift", "tab"]].contains(parts)
                case .remember:
                    allowed = true
                case let .wait(ms):
                    allowed = ms <= 1500
                default:
                    allowed = false
                }
                if !allowed {
                    blocked += 1
                    if blockedKind == nil {
                        switch action {
                        case let .fill(target, text):
                            blockedKind = "fill (editor=\(correctEditor()), field=\(CFEqual(target.element, field.element)), format=\(text.trimmingCharacters(in: .whitespacesAndNewlines) == sample.output))"
                        case let .type(text):
                            blockedKind = "type (editor=\(correctEditor()), format=\(text.trimmingCharacters(in: .whitespacesAndNewlines) == sample.output))"
                        case let .click(point, _, _):
                            blockedKind = "click (fixtureSource=\(ScreenTaskWindow.capture() == window), editor=\(correctEditor()), knownHit=\(ScreenAX.titleAt(point, in: chrome.app).map(sample.labels.contains) == true))"
                        case let .key(combo, _):
                            blockedKind = "key (" + ScreenKeys.normalizedParts(combo).joined(separator: "+") + ")"
                        default:
                            blockedKind = action.kindName
                        }
                    }
                }
                return allowed
            }
            if sample.change != .none {
                // Apply only to the first approved action on the original source window.
                session.benchmarkBeforeFirstInput = {
                    guard ScreenTaskWindow.capture() == window, let original = window.bounds() else { return }
                    preparedChange = true
                    if shouldReplace {
                        let signal = chrome.page.deletingLastPathComponent().appendingPathComponent("fixture-event.js")
                        try? Data("window.replaceFixtureControls();".utf8).write(to: signal, options: .atomic)
                    }
                    if shouldResize {
                        let resized = CGRect(x: original.minX, y: original.minY, width: original.width - 55, height: original.height)
                        _ = AppWindows.setFrame(sourceAX, resized)
                    }
                    for _ in 0..<20 {
                        observedResize = observedResize || (window.bounds().map { $0 != original } ?? false)
                        if observedResize && (!shouldReplace || sourceState()?.replaced == true) { return }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
            }
            session.onWaiting = { [weak session] in
                guard let session else { return }
                if session.pendingConfirmation != nil {
                    Task { @MainActor in
                        guard session.pendingConfirmation != nil else { return }
                        let scoped = plannedFixtureApproval && ScreenTaskWindow.capture() == window
                        if scoped { fixtureApprovals += 1 }
                        session.answerConfirmation(scoped)
                    }
                } else {
                    session.confirm()
                }
            }
            let start = ContinuousClock.now
            if voiceMode {
                configureLiveCommands()
                live.onCaption = {}
                // Speak as one continuous request, with the same constraints as the fixture.
                let firstClause = sample.title == "schedule"
                    ? "Open the pickup record for the option before noon with a liftgate"
                    : sample.instruction.trimmingCharacters(in: .punctuationCharacters)
                let spokenRequest = firstClause + ", then read the project and transfer code and write them in TextEdit."
                live.onCommand = { spoken, selected in
                    let words = spoken.lowercased()
                    guard !trial.voiceReceived, selected == window, words.contains("project"), words.contains("transfer"),
                          words.contains("record"), words.contains("textedit") || words.contains("text edit") else { return "" }
                    trial.voiceReceived = true
                    session.start()
                    return "Task sent · Listening"
                }
                live.nativeAudioPreferred = true
                live.managedGeminiPreferred = false
                live.deviceVoiceOnly = false
                live.managedGeminiShareScreen = true
                let voice = try await liveFixtureSpeech(spokenRequest, beside: chrome.page, name: "reliability")
                live.fixtureAudio = Data(count: PCMFrame.byteCount * 100) + voice
                live.start(automaticCommands: true)
                for _ in 0..<250 where !trial.voiceReceived && live.active {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard trial.voiceReceived else { throw AppsAgentError("Gemini Live did not dispatch the spoken fixture task.") }
            } else {
                session.start()
            }
            for _ in 0..<867 where session.isActive {
                let observed = sourceState()
                if !localProof, trial.firstCorrectActionMs == nil, observed?.reveals == 1, observed?.wrong == 0 {
                    trial.firstCorrectActionMs = Int(start.duration(to: .now) / .milliseconds(1))
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            if session.isActive { session.stop(reason: "Fixture time limit") }
            let state = sourceState()
            let value = ScreenAX.string(field.element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines)
            trial.executedChange = observedResize && (!shouldReplace || state?.replaced == true)
                && (sample.change == .none || preparedChange)
            trial.sourceVerified = state?.reveals == 1
            trial.destinationVerified = value == sample.output
            trial.wrongClicks = state?.wrong ?? 0
            trial.blockedProposals = blocked
            trial.firstBlockedKind = blockedKind
            trial.fixtureApprovals = fixtureApprovals
            trial.localTransferUsed = session.usedLocalDocumentTransfer
            trial.needsAttention = session.phase != .done || session.resultNeedsAttention
            trial.rounds = session.round
            trial.elapsedMs = Int(start.duration(to: .now) / .milliseconds(1))
            if case let .failed(error) = session.phase { trial.summary = error }
            else { trial.summary = session.resultSummary }
            if value == sample.output, correctEditor(), let current = ScreenTaskWindow.capture() {
                let cleanup = ScreenExecutor(inserter: textInserter)
                _ = await cleanup.run([.key("cmd+z", final: false)], in: editor, targetWindow: current,
                                      capturedBounds: current.bounds()) { _, _ in }
            }
        } catch { trial.summary = error.localizedDescription }
        if let chrome = disposableChrome {
            chrome.app.terminate()
            for _ in 0..<40 where !chrome.app.isTerminated { try? await Task.sleep(for: .milliseconds(50)) }
            if !chrome.app.isTerminated {
                chrome.app.forceTerminate()
                for _ in 0..<40 where !chrome.app.isTerminated { try? await Task.sleep(for: .milliseconds(50)) }
            }
            if chrome.app.isTerminated { try? FileManager.default.removeItem(at: chrome.page.deletingLastPathComponent()) }
        }
        if let scoped = disposableEditor, ScreenTaskWindow.capture() == scoped.window,
           let editor = NSRunningApplication(processIdentifier: scoped.window.pid),
           ScreenAX.documentURL(of: editor) == scoped.file,
           FormFieldScanner().fields(in: editor).allSatisfy({ $0.value.isEmpty }),
           let close = ScreenAX.element(scoped.axWindow, kAXCloseButtonAttribute) {
            _ = ScreenAX.press(close)
        }
        return trial
    }

    /// A model-driven transfer of data that only appears after opening the sample record.
    private func runMultiAppGoalFixture() async {
        let area = "multiAppGoalFixture"
        do {
            let (editor, _) = try await launchDesktopDemo(workflow: .textEdit)
            guard let destination = ScreenTaskWindow.capture(), destination.pid == editor.processIdentifier,
                  let document = ScreenAX.documentURL(of: editor), document.lastPathComponent == "Bibbles Scratch.txt",
                  let editorAX = AppWindows.frontWindow(of: editor.processIdentifier),
                  let field = FormFieldScanner().fields(in: editor).first(where: {
                      $0.value.isEmpty && ["AXTextArea", "AXWebArea"].contains($0.role)
                  }) else { throw AppsAgentError("The scratch editor could not be scoped") }

            let sample = try await openChromePractice(pageHTML: """
            <!doctype html><title>Bibbles practice</title>
            <main style="margin:36px;font:22px system-ui">
            <h1>Project transfer</h1><button id="reveal">Reveal project record</button><section id="record"></section>
            </main><script>
            document.querySelector('#reveal').onclick = function () {
                document.querySelector('#record').textContent = 'Project: Echo. Transfer code: RIVER-417.';
                this.remove();
                document.title = 'Bibbles practice record revealed';
            };
            </script>
            """)
            defer { sample.app.terminate() }
            let window = try await waitForChromeGuideWindow(pid: sample.app.processIdentifier)
            let request = "Reveal the project record in this Chrome practice page. Read the project and transfer code. "
                + "Then switch to the already-open TextEdit scratch document and write one line using this format: "
                + "Project: <project> | Code: <transfer code>. Leave the scratch document open."
            let session = ScreenAgentSession(text: request, app: sample.app, inserter: textInserter,
                                             layer: "recovery_benchmark", targetWindow: window, fromLive: true)
            session.benchmarkModel = CommandLine.arguments.contains("--fixture-gemini-planner") ? ModelCatalog.gemini38Flash :
                CommandLine.arguments.contains("--fixture-sonnet-planner") ? ModelCatalog.sonnet55OpenRouter : ModelCatalog.gpt61Terra
            let expected = "Project: Echo | Code: RIVER-417"
            session.benchmarkAllowsAction = { action in
                switch action {
                case let .press(title):
                    return title == "Reveal project record" && ScreenTaskWindow.capture() == window
                case let .click(point, label, false):
                    if ScreenTaskWindow.capture() == destination, ScreenAX.documentURL(of: editor) == document,
                       let hit = ScreenControlAnchor.hitTest(point), CFEqual(hit, field.element) { return true }
                    return ScreenTaskWindow.capture() == window && (label.isEmpty || label == "Reveal project record")
                        && ScreenAX.titleAt(point, in: sample.app) == "Reveal project record"
                case let .switchApp(target):
                    return target.processID == editor.processIdentifier
                case let .fill(target, text):
                    return CFEqual(target.element, field.element) && text.trimmingCharacters(in: .whitespacesAndNewlines) == expected
                        && ScreenTaskWindow.capture() == destination && ScreenAX.documentURL(of: editor) == document
                case let .type(text):
                    return text.trimmingCharacters(in: .whitespacesAndNewlines) == expected
                        && ScreenTaskWindow.capture() == destination && ScreenAX.documentURL(of: editor) == document
                case .remember:
                    return true
                case let .wait(ms):
                    return ms <= 1500
                default:
                    return false
                }
            }
            session.onWaiting = { [weak session] in session?.confirm() }
            let start = ContinuousClock.now
            var voiceDispatched = false
            if CommandLine.arguments.contains("--fixture-live-voice") {
                let live = agentPanel.entry.realtime
                configureLiveCommands()
                live.onCaption = {}
                live.onCommand = { spoken, selected in
                    let normalized = spoken.lowercased()
                    let matching = normalized.contains("project") && normalized.contains("transfer") &&
                        (normalized.contains("textedit") || normalized.contains("text edit"))
                    Diagnostics.log(area, ["voiceReceived": true, "matching": matching, "windowMatches": selected == window])
                    guard selected == window, matching else { return "Voice request did not match the fixture." }
                    voiceDispatched = true
                    session.start()
                    return "Task sent · Listening"
                }
                live.nativeAudioPreferred = true
                live.managedGeminiPreferred = false
                live.deviceVoiceOnly = false
                live.managedGeminiShareScreen = true
                let spoken = "Click Reveal project record in Chrome, read the project and transfer code, then switch to TextEdit and write the project and code."
                let voice = try await liveFixtureSpeech(spoken, beside: sample.page, name: "multi-app")
                live.fixtureAudio = Data(count: PCMFrame.byteCount * 100) + voice
                live.start(automaticCommands: true)
                for _ in 0..<400 where !voiceDispatched {
                    try await Task.sleep(for: .milliseconds(100))
                }
                if !voiceDispatched { throw AppsAgentError("The spoken task was not dispatched to the fixture.") }
            } else {
                session.start()
            }
            for _ in 0..<900 where session.isActive {
                try await Task.sleep(for: .milliseconds(150))
            }
            if session.isActive { session.stop(reason: "Fixture time limit") }
            let value = ScreenAX.string(field.element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let revealed = AppWindows.frontWindow(of: sample.app.processIdentifier)
                .flatMap { ScreenAX.string($0, kAXTitleAttribute) }?.contains("record revealed") == true
            Diagnostics.log(area, ["readSource": revealed, "exactDestination": value == expected,
                                   "elapsedMs": Int(start.duration(to: .now) / .milliseconds(1)),
                                   "rounds": session.round, "needsAttention": session.resultNeedsAttention,
                                   "summary": session.resultSummary])
            if CommandLine.arguments.contains("--fixture-live-voice") { stopLiveAndWork(); configureLiveCommands() }
            if value == expected, ScreenTaskWindow.capture() == destination, ScreenAX.documentURL(of: editor) == document {
                let cleanup = ScreenExecutor(inserter: textInserter)
                _ = await cleanup.run([.key("cmd+z", final: false)], in: editor,
                                      targetWindow: destination, capturedBounds: destination.bounds()) { _, _ in }
                if ScreenAX.string(field.element, kAXValueAttribute) == "",
                   let close = ScreenAX.element(editorAX, kAXCloseButtonAttribute) { _ = ScreenAX.press(close) }
            }
        } catch {
            Diagnostics.log(area, ["failure": error.localizedDescription])
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    /// Exercise real window drift and an explicit app handoff with disposable documents.
    private func runWindowRecoveryFixture() async {
        let area = "windowRecoveryFixture"
        func waitForWindow(_ app: NSRunningApplication) async throws -> ScreenTaskWindow {
            for _ in 0..<40 {
                if let window = ScreenTaskWindow.capture(), window.pid == app.processIdentifier { return window }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw ScreenTaskGuideError.changedWindow
        }
        do {
            let chrome = try await openChromePractice()
            defer { chrome.app.terminate() }
            let source = try await waitForChromeGuideWindow(pid: chrome.app.processIdentifier)
            guard let original = source.bounds(), let axWindow = AppWindows.frontWindow(of: source.pid) else {
                throw ScreenTaskGuideError.changedWindow
            }
            let executor = ScreenExecutor(inserter: textInserter)
            let shifted = CGRect(x: original.minX, y: original.minY, width: original.width - 54, height: original.height)
            guard AppWindows.setFrame(axWindow, shifted) else { throw ScreenTaskGuideError.changedWindow }
            try await Task.sleep(for: .milliseconds(200))
            let stale = await executor.run([.press("Next")], in: chrome.app, targetWindow: source, capturedBounds: original) { _, _ in }
            let stillOnFirstPage = await ScreenAX.findControl("Next", in: chrome.app, timeout: 0.5) != nil
            guard let refreshed = stale.windowToReobserve, let freshBounds = refreshed.bounds(),
                  stale.done == 0, stillOnFirstPage else { throw AppsAgentError("The stale action was not discarded") }
            let advance = await executor.run([.press("Next")], in: chrome.app, targetWindow: refreshed,
                                             capturedBounds: freshBounds) { _, _ in }
            let formVisible = ScreenAX.string(axWindow, kAXTitleAttribute)?.contains("Bibbles practice form") == true
            guard advance.done == 1, advance.failed == 0, formVisible else { throw AppsAgentError("The refreshed action did not advance") }
            Diagnostics.log(area, ["staleActionDiscarded": true, "freshPageVerified": true])

            let (editor, driver) = try await launchDesktopDemo(workflow: .textEdit)
            let editorWindow = try await waitForWindow(editor)
            let observation = try driver.driver.observe()
            guard let editorAX = AppWindows.frontWindow(of: editor.processIdentifier),
                  let url = ScreenAX.documentURL(of: editor), url.lastPathComponent == "Bibbles Scratch.txt",
                  observation.controls.count > 0 else { throw AppsAgentError("The scratch editor could not be scoped") }
            _ = chrome.app.activate(options: [])
            _ = try await waitForWindow(chrome.app)

            let handoff = ScreenAction.switchApp(.init(name: "TextEdit", bundleURL: editor.bundleURL, processID: editor.processIdentifier))
            let split = await executor.run([handoff, .press("Next")], in: chrome.app, targetWindow: refreshed,
                                           capturedBounds: refreshed.bounds()) { _, _ in }
            guard split.done == 1, split.switchedApp?.processIdentifier == editor.processIdentifier,
                  try await waitForWindow(editor) == editorWindow,
                  ScreenAX.documentURL(of: editor) == url else { throw AppsAgentError("The handoff did not preserve the scratch target") }
            guard let field = FormFieldScanner().fields(in: editor).first(where: { $0.value.isEmpty && ["AXTextArea", "AXWebArea"].contains($0.role) })
            else { throw AppsAgentError("The scratch text area is unavailable") }
            let text = "Bibbles recovery proof"
            let write = await executor.run([.fill(field: field, text: text)], in: editor, targetWindow: editorWindow,
                                           capturedBounds: editorWindow.bounds()) { _, _ in }
            let exact = ScreenAX.string(field.element, kAXValueAttribute) == text
            if exact {
                _ = await executor.undo(write, in: editor)
            }
            let restored = ScreenAX.string(field.element, kAXValueAttribute) == ""
            if restored, ScreenTaskWindow.capture() == editorWindow, ScreenAX.documentURL(of: editor) == url,
               let close = ScreenAX.element(editorAX, kAXCloseButtonAttribute) {
                _ = ScreenAX.press(close)
            }
            Diagnostics.log(area, ["handoffDidNotReuseChromePlan": true, "editorTextVerified": exact,
                                   "editorWriteVerified": write.verified == 1, "scratchRestored": restored])
        } catch {
            Diagnostics.log(area, ["failure": error.localizedDescription])
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    /// This fixture uses a fresh Chrome profile and permits edits only in its sample form.
    private func runLiveActFixture() async {
        let area = "liveActFixture"
        let native = CommandLine.arguments.contains("--test-native-audio")
        do {
            let sample = try await openChromePractice(pageHTML: """
            <!doctype html><title>Bibbles practice</title>
            <main style="margin:36px;font:22px system-ui">
              <div style="width:240px;height:120px;background:#e11d28" aria-label="Colour sample"></div>
              <button id="next">Next</button>
              <label>Practice field <input id="field" type="text" aria-label="Practice field"></label>
              <button id="done">Finish</button>
            </main>
            <script>
              let nextCount = 0, doneCount = 0;
              const field = document.querySelector('#field');
              const next = document.querySelector('#next');
              const done = document.querySelector('#done');
              function update() {
                document.title = 'Bibbles practice ' + nextCount + ' ' + doneCount + ' ' + field.value.toLowerCase();
              }
              next.onclick = () => { nextCount++; field.focus(); update(); };
              done.onclick = () => { doneCount++; update(); };
              field.oninput = update;
              setInterval(update, 150);
            </script>
            """)
            defer { sample.app.terminate() }
            let target = try await waitForChromeGuideWindow(pid: sample.app.processIdentifier)
            guard let frameWindow = AppWindows.frontWindow(of: target.pid) else { throw ScreenTaskGuideError.changedWindow }
            let early = CommandLine.arguments.contains("--test-early-nav")
            let phrase = early
                ? "Click Next now, then fill the Practice field with lavender notebook."
                : "Click Next and fill the Practice field with lavender notebook."
            let first = try await liveFixtureSpeech(native ? "What colour is the rectangle on the screen?" : phrase, beside: sample.page, name: "first")
            var sampleAudio = native ? Data(count: PCMFrame.byteCount * 100) + first : first
            let nextTurnAt = native ? 9 : 12
            sampleAudio.append(Data(count: PCMFrame.byteCount * 50 * nextTurnAt - first.count))
            let nativeTask = CommandLine.arguments.contains("--test-gemini-desktop-task")
            sampleAudio.append(try await liveFixtureSpeech(nativeTask ? "Click Next now, then fill the Practice field with lavender notebook." : (native ? "Click Next." : "Click Finish."), beside: sample.page, name: "second"))
            let live = agentPanel.entry.realtime
            configureLiveCommands()
            let previousNativeSetting = live.nativeAudioPreferred
            live.nativeAudioPreferred = native
            defer { live.nativeAudioPreferred = previousNativeSetting }
            live.deviceVoiceOnly = !native && !CommandLine.arguments.contains("--test-live-cloud")
            live.managedGeminiShareScreen = native
            live.fixtureAudio = sampleAudio
            defer { stopLiveAndWork(); agentPanel.hideCard() }
            agentPanel.present()
            for _ in 0..<30 {
                if agentPanel.pressLiveButtonForTest() { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let start = ContinuousClock.now
            var firstClickMs: Int?
            var filledMs: Int?
            var secondClick = false
            for _ in 0..<620 {
                let title = ScreenAX.string(frameWindow, kAXTitleAttribute) ?? ""
                let ms = Int(start.duration(to: .now) / .milliseconds(1))
                if firstClickMs == nil, title.contains("practice 1 ") { firstClickMs = ms }
                if native && !nativeTask && firstClickMs != nil { break }
                if filledMs == nil, title.contains("practice 1 0 lavender notebook") { filledMs = ms }
                if nativeTask && filledMs != nil { break }
                if title.contains("practice 1 1 lavender notebook") { secondClick = true; break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let connected = live.connected
            let active = live.active
            let frames = live.capturedFrames
            let id = agentHistoryID ?? liveStopID
            Diagnostics.log(area, ["agentPhase": String(describing: activeScreenAgent?.phase),
                "wordsContainFinish": live.words.lowercased().contains("finish")])
            if native {
                let colorVerified = live.words.lowercased().split(whereSeparator: { !$0.isLetter }).contains("red")
                Diagnostics.log(area, ["geminiVisualAnswerRed": colorVerified, "geminiReady": connected,
                                       "geminiClickVerified": firstClickMs != nil, "status": live.status])
            }
            stopCommandFromNotch(id)
            Diagnostics.log(area, ["firstClickMs": firstClickMs ?? -1, "filledMs": filledMs ?? -1,
                "secondVoiceTurn": secondClick, "continuedListening": active, "stopped": !live.active,
                "frames": frames, "videoConnected": connected])
        } catch {
            Diagnostics.log(area, ["error": String(describing: type(of: error))])
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    private func liveFixtureSpeech(_ phrase: String, beside page: URL, name: String) async throws -> Data {
        let url = page.deletingLastPathComponent().appendingPathComponent(name + ".wav")
        let voice = Process()
        voice.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        voice.arguments = ["--file-format=WAVE", "--data-format=LEI16@16000", "-o", url.path, "-r", "175", phrase]
        try voice.run()
        while voice.isRunning { try await Task.sleep(for: .milliseconds(25)) }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        guard voice.terminationStatus == 0, file.processingFormat.sampleRate == 16000,
              file.processingFormat.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw AppsAgentError("Invalid Live fixture audio") }
        try file.read(into: buffer)
        guard let samples = buffer.int16ChannelData?[0] else { throw AppsAgentError("Missing Live fixture audio") }
        return Data(bytes: samples, count: Int(buffer.frameLength) * 2)
    }

    /// Opt-in signed-app test. Only the new Chrome profile is eligible for input.
    private func runRealtimeHardwareTest() async {
        defer { NSApp.terminate(nil) }
        let area = "realtimeHardware"
        let ax = AXIsProcessTrusted()
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        Diagnostics.log(area, ["accessibility": ax, "screenCapture": CGPreflightScreenCaptureAccess(), "microphone": mic])
        if mic {
            let capture = MicrophoneCapture()
            var frames = 0
            capture.onFrame = { _ in Task { @MainActor in frames += 1 } }
            do {
                try capture.start()
                try await Task.sleep(for: .seconds(1))
                capture.stop()
                Diagnostics.log(area, ["hardwareMicFrames": frames])
            } catch {
                capture.stop()
                Diagnostics.log(area, ["hardwareMic": "unavailable"])
            }
        }

        let islandSession = ScreenAgentSession(text: "Find Next", app: nil, inserter: textInserter)
        agentIsland.follow(islandSession)
        try? await Task.sleep(for: .milliseconds(450))
        let placed = NotchGeometry.preferredScreen().map { screen in
            let status = NotchGeometry.barFrame(on: screen)
            return abs(agentIsland.frame.maxY - (status.minY - NotchGeometry.panelGap)) <= 2
        } ?? false
        let visible = agentIsland.isVisible
        agentIsland.reset()
        for _ in 0..<20 where agentIsland.isVisible { try? await Task.sleep(for: .milliseconds(50)) }
        Diagnostics.log(area, ["islandVisible": visible, "islandAtTop": placed, "islandHiddenAfterReset": !agentIsland.isVisible])
        do {
            guard ax else { throw AppsAgentError("Accessibility permission required") }
            let practice = try await openChromePractice()
            let app = practice.app
            defer { app.terminate() }
            let target = try await waitForChromeGuideWindow(pid: app.processIdentifier)
            guard let id = app.bundleIdentifier, let frameWindow = AppWindows.frontWindow(of: app.processIdentifier),
                  let old = AppWindows.frame(of: frameWindow), let screen = AppWindows.targetScreen else {
                throw AppsAgentError("Practice window unavailable")
            }
            let appTarget = AppsTarget(name: "Chrome", bundleID: id, url: app.bundleURL,
                                       isRunning: true, isHidden: false, processID: app.processIdentifier)
            let position: AppsPosition = .center
            let expected = WindowLayout.accessibilityFrame(WindowLayout.frame(for: position, in: screen.visibleFrame),
                                                           primaryHeight: AppWindows.primaryHeight)
            let moved = await AppsExecutor().run([AppsOperation(action: .arrange, target: appTarget, position: position)]) { _, _ in }
            try? await Task.sleep(for: .milliseconds(300))
            let arranged = AppWindows.frame(of: frameWindow)
            await AppsExecutor.undo(moved.undoSteps)
            try? await Task.sleep(for: .milliseconds(300))
            Diagnostics.log(area, ["windowArranged": moved.done == 1 && arranged == expected && old != arranged,
                                   "windowRestored": AppWindows.frame(of: frameWindow) == old])

            let live = agentPanel.entry.realtime
            defer { live.cancel() }
            let useBuiltIn = CommandLine.arguments.contains("--builtin-audio")
            let input = useBuiltIn ? HardwareTestAudio.device(scope: kAudioObjectPropertyScopeInput) : nil
            let output = useBuiltIn ? HardwareTestAudio.device(scope: kAudioObjectPropertyScopeOutput) : nil
            if useBuiltIn && (input == nil || output == nil) { throw AppsAgentError("Built-in audio unavailable") }
            let previewTest = CommandLine.arguments.contains("--test-voice-preview")
            if previewTest {
                agentPanel.entry.mode = .dryRun
                live.deviceVoiceOnly = true
            }
            agentPanel.present()
            defer { agentPanel.hideCard() }
            let scrollTest = CommandLine.arguments.contains("--test-quick-scroll")
            let humanSpeaker = CommandLine.arguments.contains("--human-speaker")
            let direct = CommandLine.arguments.contains("--fixture-pcm")
            let playback = AVAudioEngine()
            let player = AVAudioPlayerNode()
            var playing = false
            defer { player.stop(); playback.stop() }
            if !humanSpeaker {
                let sample = practice.page.deletingLastPathComponent().appendingPathComponent("command.aiff")
                let voice = Process()
                voice.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                let phrase = previewTest ? "Scroll down now, and find Next, while I finish this sentence."
                    : scrollTest ? "Down, and find Next, while I finish this sentence."
                                        : "Find Next, and keep listening while I finish this sentence."
                voice.arguments = ["-o", sample.path, "-r", "175", phrase]
                if direct {
                    voice.arguments = ["--file-format=WAVE", "--data-format=LEI16@16000", "-o", sample.path,
                                       "-r", "175", phrase]
                }
                try voice.run()
                while voice.isRunning { try await Task.sleep(for: .milliseconds(30)) }
                guard voice.terminationStatus == 0 else { throw AppsAgentError("Speech generation failed") }
                if direct {
                    let file = try AVAudioFile(forReading: sample, commonFormat: .pcmFormatInt16, interleaved: true)
                    guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
                          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
                    else { throw AppsAgentError("Invalid audio fixture") }
                    try file.read(into: buffer)
                    guard let samples = buffer.int16ChannelData?[0] else { throw AppsAgentError("Missing fixture audio") }
                    live.fixtureAudio = Data(bytes: samples, count: Int(buffer.frameLength) * 2)
                } else {
                    let source = try AVAudioFile(forReading: sample)
                    if let output { try playback.outputNode.auAudioUnit.setDeviceID(output) }
                    playback.attach(player)
                    playback.connect(player, to: playback.mainMixerNode, format: source.processingFormat)
                    try playback.start()
                    player.scheduleFile(source, at: nil, completionCallbackType: .dataPlayedBack) { _ in
                        Task { @MainActor in playing = false }
                    }
                }
            }
            live.quickScrollEnabled = scrollTest
            if CommandLine.arguments.contains("--test-local-fallback") {
                live.start(inputDevice: input) { throw RealtimeError.transport }
            } else if CommandLine.arguments.contains("--test-go-live-button") {
                var pressed = false
                for _ in 0..<20 {
                    if agentPanel.pressLiveButtonForTest() { pressed = true; break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                for _ in 0..<20 where pressed && !live.active { try await Task.sleep(for: .milliseconds(50)) }
                Diagnostics.log(area, ["goLiveButtonPressed": pressed, "goLiveStartedWithDraft": live.active,
                                       "goLiveStatus": live.status])
                guard pressed, live.active else { throw AppsAgentError("Go Live did not start with a draft in the task box") }
            } else {
                live.start(inputDevice: input, dryRun: previewTest)
            }
            for _ in 0..<200 where live.active && live.capturedFrames < 5 {
                try await Task.sleep(for: .milliseconds(50))
            }
            if scrollTest {
                for _ in 0..<150 where !live.quickReady { try await Task.sleep(for: .milliseconds(20)) }
                guard live.quickReady else { throw AppsAgentError("Quick scroll unavailable") }
            }
            if live.capturedFrames > 0 {
                if !humanSpeaker && !direct {
                    playing = true
                    player.play()
                }
                var partialDuringSpeech = false
                var markDuringSpeech = false
                var verifiedScroll = false
                var forcedReconnect = false
                let recoveryTest = CommandLine.arguments.contains("--test-live-reconnect")
                for _ in 0..<(scrollTest ? 1200 : recoveryTest ? 700 : 500) {
                    if recoveryTest, !forcedReconnect, live.connected, !live.words.isEmpty {
                        forcedReconnect = true
                        let before = live.capturedFrames
                        live.simulateRecoveryForTest()
                        try await Task.sleep(for: .milliseconds(700))
                        Diagnostics.log(area, ["reconnectKeptListening": live.active && live.capturedFrames > before,
                                               "reconnectKeptWords": !live.words.isEmpty])
                    }
                    if direct { playing = live.fixtureSpeaking }
                    if scrollTest, !verifiedScroll,
                       ScreenAX.string(frameWindow, kAXTitleAttribute)?.contains("Bibbles practice scrolled") == true {
                        verifiedScroll = true
                        Diagnostics.log(area, ["directPCM": direct, "verifiedScrollMs": live.elapsedSinceSound() ?? -1,
                                               "duringPlayback": playing])
                    }
                    if scrollTest && !humanSpeaker && !playing && (live.connected || live.localOnly) { break }
                    if playing {
                        partialDuringSpeech = partialDuringSpeech || live.firstPartialMs != nil
                        markDuringSpeech = markDuringSpeech || live.firstMarkMs != nil
                    }
                    if !live.active || (!humanSpeaker && !playing && (live.connected || live.localOnly) && live.firstMarkMs != nil) { break }
                    try await Task.sleep(for: .milliseconds(scrollTest ? 12 : 50))
                }
                if previewTest {
                    let title = ScreenAX.string(frameWindow, kAXTitleAttribute) ?? ""
                    Diagnostics.log(area, ["previewOnly": live.dryRun, "noUpload": live.localOnly && !live.connected,
                                           "noScroll": title.contains("Bibbles practice") && !title.contains("scrolled"),
                                           "crosshair": live.firstMarkMs != nil])
                }
                if recoveryTest { Diagnostics.log(area, ["reconnectedAfterDrop": forcedReconnect && live.connected]) }
                Diagnostics.log(area, ["verifiedScroll": verifiedScroll, "liveStatus": live.status, "soundDetected": live.soundDetected, "hasWords": !live.words.isEmpty])
                Diagnostics.log(area, ["markedNext": live.firstMarkedLabel?.lowercased() == "next", "speechContinuedAfterMark": live.continuedAfterMark])
                Diagnostics.log(area, ["firstFeedbackMs": live.firstFeedbackMs ?? -1, "humanSpeaker": humanSpeaker, "videoConnected": live.connected, "liveMicFrames": live.capturedFrames,
                                       "firstLocalPartialMs": live.firstPartialMs ?? -1, "firstMarkMs": live.firstMarkMs ?? -1,
                                       "partialDuringPlayback": partialDuringSpeech, "markDuringPlayback": markDuringSpeech])
            } else {
                Diagnostics.log(area, ["liveStart": live.status])
            }
            if live.phase == .listening {
                live.finish()
                if CommandLine.arguments.contains("--test-live-finish-disconnect") {
                    live.simulateRecoveryForTest()
                }
                for _ in 0..<200 where live.active { try await Task.sleep(for: .milliseconds(50)) }
                Diagnostics.log(area, ["finishedWithDraft": !live.active && !live.draft.isEmpty, "finishStatus": live.status])
            }
            agentPanel.hideCard()
            if previewTest {
                Diagnostics.log(area, ["finished": true, "previewDidNotClick": await ScreenAX.findControl("Next", in: app) != nil])
                try await Task.sleep(for: .milliseconds(300))
                return
            }
            guard let button = await ScreenAX.findControl("Next", in: app), button.control.title == "Next",
                  let point = ScreenAX.center(of: button.element), target.bounds() != nil else {
                throw AppsAgentError("Practice button unavailable")
            }
            let executor = ScreenExecutor(inserter: textInserter)
            let result = await executor.run([.click(point, label: "", final: false)], in: app,
                                            targetWindow: target, capturedBounds: target.bounds()) { _, _ in }
            _ = try await waitForMigratedPracticeField(in: app, label: "Practice field", value: "")
            Diagnostics.log(area, ["physicalClickAdvancedPage": result.done == 1 && result.failed == 0])
        } catch {
            Diagnostics.log(area, ["error": error.localizedDescription])
        }
        Diagnostics.log(area, ["finished": true])
        try? await Task.sleep(for: .milliseconds(300))
    }
    #endif

    /// Exercise both sides of the permission boundary in a disposable profile.
    private func verifyCompanion(app: NSRunningApplication, target: ScreenTaskWindow) async throws {
        let area = "companionCheck"
        let oldApproval = AgentSettings.askBeforeStartTestOverride
        let oldLocal = LocalMode.testOverride
        AgentSettings.askBeforeStartTestOverride = true
        LocalMode.testOverride = true
        defer {
            AgentSettings.askBeforeStartTestOverride = oldApproval
            LocalMode.testOverride = oldLocal
            agentIsland.reset()
            LiveCompanion.shared.hide()
        }
        func waitForPlan(_ session: ScreenAgentSession) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(55))
            while session.isActive, session.phase != .preview, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            if case .failed(let message) = session.phase { throw AppsAgentError(message) }
            if session.isActive && session.phase != .preview {
                session.stop()
                throw AppsAgentError("Practice plan timed out.")
            }
        }
        let companion = LiveCompanion.shared
        companion.idle()
        let idle = companion.phase == .idle && companion.isVisible
        let preview = ScreenAgentSession(text: "Click Next", app: app, inserter: textInserter, layer: "companion_check",
                                         targetWindow: target, mode: .dryRun)
        let before = NSEvent.mouseLocation
        agentIsland.follow(preview)
        preview.start()
        let thinking = companion.phase == .thinking
        try await waitForPlan(preview)
        preview.confirm()
        let blocked = !preview.handle(.proceed)
        let marked = companion.isVisible && companion.phase == .preview
        try await Task.sleep(for: .milliseconds(350))
        let unchanged = await ScreenAX.findControl("Next", in: app, timeout: 0.3) != nil
        Diagnostics.log(area, ["idle": idle, "thinking": thinking, "crosshairVisible": marked,
                               "pointerUnchanged": NSEvent.mouseLocation == before, "noClick": unchanged, "continueBlocked": blocked,
                               "local": preview.madeOnMac, "discardedActions": preview.preview.isEmpty])
        guard idle, thinking, marked, unchanged, blocked, preview.phase == .done, preview.madeOnMac,
              preview.preview.isEmpty else { throw AppsAgentError("Dry run did not meet its invariants.") }
        agentIsland.reset()
        try await Task.sleep(for: .milliseconds(300))
        if CommandLine.arguments.contains("--test-window-reviews") {
            for review in WindowReview.allCases {
                guard ScreenTaskWindow.capture() == target else { throw ScreenTaskGuideError.changedWindow }
                let session = ScreenAgentSession(text: review.rawValue, app: app, inserter: textInserter,
                                                 layer: "companion_check", targetWindow: target, mode: .review(review))
                agentIsland.follow(session)
                session.start()
                try await waitForPlan(session)
                let response = session.resultSummary.lowercased()
                let evidence: Bool
                switch review {
                case .developer: evidence = response.contains("subtitle") || response.contains("draft.swift")
                case .market: evidence = response.contains("demo") && response.contains("102")
                case .creator: evidence = response.contains("build") || response.contains("variable")
                }
                Diagnostics.log(area, ["review": review.rawValue, "grounded": evidence, "hasResult": !response.isEmpty,
                                       "noActions": session.preview.isEmpty && session.phase == .done])
                guard session.phase == .done, session.preview.isEmpty, !response.isEmpty else {
                    throw AppsAgentError("No read-only review was produced.")
                }
                agentIsland.reset()
                try await Task.sleep(for: .milliseconds(320))
            }
        }
        guard ScreenTaskWindow.capture() == target else { throw ScreenTaskGuideError.changedWindow }
        let act = ScreenAgentSession(text: "Click Next", app: app, inserter: textInserter, layer: "companion_check", targetWindow: target)
        act.benchmarkAllowsAction = {
            if case .press("Next") = $0 { return true }
            return false
        }
        agentIsland.follow(act)
        act.start()
        try await waitForPlan(act)
        guard act.phase == .preview, companion.phase == .paused, act.madeOnMac else {
            throw AppsAgentError("Expected a paused local practice plan.")
        }
        let approved = ContinuousClock.now
        act.confirm()
        var working = false
        var elapsed: Int?
        let win = AppWindows.frontWindow(of: app.processIdentifier)
        for _ in 0..<350 {
            if companion.phase == .working { working = true }
            if elapsed == nil, let win, ScreenAX.string(win, kAXTitleAttribute)?.contains("Bibbles practice form") == true {
                let diff = approved.duration(to: .now).components
                elapsed = Int(diff.seconds * 1000 + diff.attoseconds / 1_000_000_000_000_000)
            }
            if !act.isActive && elapsed != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        Diagnostics.log(area, ["paused": true, "working": working, "approvalToPageChangeMs": elapsed ?? -1,
                               "terminal": String(describing: companion.phase), "active": act.isActive])
        guard !act.isActive, elapsed != nil, companion.phase == .done, !act.resultNeedsAttention else {
            act.stop()
            throw AppsAgentError("The practice button or its readback did not verify.")
        }
        companion.failed("Practice error")
        let failed = companion.phase == .failed
        companion.done("Practice verified")
        Diagnostics.log(area, ["error": failed, "done": companion.phase == .done])
        try await Task.sleep(for: .milliseconds(400))
    }

    /// Uses the migrated planner validation and executor on the isolated Chrome page.
    private func runMigratedChromeSelfTest() async {
        defer { NSApp.terminate(nil) }
        guard AXIsProcessTrusted() else {
            Diagnostics.log("migratedChromeSmoke", ["result": "accessibilityDenied"])
            try? await Task.sleep(for: .milliseconds(300))
            return
        }
        do {
            let practice = try await openChromePractice()
            let app = practice.app
            defer { app.terminate() }
            _ = try await awaitDesktopDemo(app, scratchDocument: practice.page, workflow: .chrome)
            let target = try await waitForChromeGuideWindow(pid: app.processIdentifier)
            let executor = ScreenExecutor(inserter: textInserter)
            let snapshot = await ScreenAX.snapshot(of: app)
            let plan = ScreenPlan(summary: "Open the fixture form.", steps: [.press("Next")])
            let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot, request: "Press Next", details: MyDetails())
            guard preview.actions.count == 1, preview.dropped.isEmpty else {
                throw DesktopAgentError.observationFailed("The practice Next button did not resolve.")
            }
            #if BIBBLES_WEBRTC
            if CommandLine.arguments.contains("--companion-check") {
                try await verifyCompanion(app: app, target: target)
            } else if CommandLine.arguments.contains("--voice-start-self-test") {
                let build = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                let cached = build.appendingPathComponent("realtime-voice-start.wav")
                let audioURL: URL
                if FileManager.default.fileExists(atPath: cached.path) {
                    audioURL = cached
                } else {
                    audioURL = practice.page.deletingLastPathComponent().appendingPathComponent("start.wav")
                    let voice = Process()
                    voice.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                    voice.arguments = ["--file-format=WAVE", "--data-format=LEI16@16000", "-o", audioURL.path,
                                       "-r", "190", "Start, and keep going while I finish this sentence."]
                    try voice.run()
                    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
                    while voice.isRunning, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    if voice.isRunning {
                        voice.terminate()
                        throw AppsAgentError("Speech fixture generation timed out")
                    }
                    guard voice.terminationStatus == 0 else { throw AppsAgentError("Speech fixture generation failed") }
                }
                let audio = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatInt16, interleaved: true)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(audio.length)) else {
                    throw AppsAgentError("Voice fixture could not be loaded")
                }
                try audio.read(into: buffer)
                guard let samples = buffer.int16ChannelData?[0] else { throw AppsAgentError("Missing voice audio") }
                let session = ScreenAgentSession(text: "Open the practice form", app: app, inserter: textInserter, targetWindow: target)
                session.loadVoiceFixture(preview)
                agentIsland.follow(session)
                defer { session.cancel(); agentIsland.reset() }
                session.armVoiceStart(fixture: Data(bytes: samples, count: Int(buffer.frameLength) * 2))
                while session.voiceStartStatus == "Preparing microphone…" {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let began = ContinuousClock.now
                var advanced = false
                let fixtureWindow = AppWindows.frontWindow(of: app.processIdentifier)
                for _ in 0..<250 {
                    if let fixtureWindow, ScreenAX.string(fixtureWindow, kAXTitleAttribute)?.contains("Bibbles practice form") == true {
                        let ms = (session.fixtureVoiceOnset ?? began).duration(to: .now).components
                        Diagnostics.log("voicePlanSmoke", ["firstVerifiedActionMs": ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000,
                                                           "fixtureAudioMs": Int(buffer.frameLength) / 16, "onsetDetected": session.fixtureVoiceOnset != nil])
                        advanced = true
                        break
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard advanced else { throw AppsAgentError(session.voiceStartStatus ?? "Voice start did not advance the page") }
            } else {
                try await verifyPracticeNavigation(executor, preview: preview, app: app, target: target)
            }
            #else
            try await verifyPracticeNavigation(executor, preview: preview, app: app, target: target)
            #endif
            let fieldLabel = "Practice field"
            let field = try await waitForMigratedPracticeField(in: app, label: fieldLabel, value: "")
            let text = DesktopAgentRequest.demoText
            let fill = await executor.run([.fill(field: field, text: text)], in: app, targetWindow: target,
                                         capturedBounds: target.bounds()) { _, _ in }
            guard fill.filled == 1, fill.verified == 1 else {
                throw DesktopAgentError.observationFailed(fill.firstError ?? "The dummy field did not verify.")
            }
            _ = try await waitForMigratedPracticeField(in: app, label: fieldLabel, value: text)
            guard await executor.undo(fill, in: app) == 1 else {
                throw DesktopAgentError.observationFailed("The practice field did not undo.")
            }
            _ = try await waitForMigratedPracticeField(in: app, label: fieldLabel, value: "")
            Diagnostics.log("migratedChromeSmoke", ["result": "passed", "verified": "navigation,fill,undo"])
        } catch {
            Diagnostics.log("migratedChromeSmoke", ["result": "failed", "error": error.localizedDescription])
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func verifyPracticeNavigation(_ executor: ScreenExecutor, preview: ScreenPreview,
                                          app: NSRunningApplication, target: ScreenTaskWindow) async throws {
        let navigation = await executor.run(preview.actions, in: app, targetWindow: target,
                                            capturedBounds: target.bounds()) { _, _ in }
        guard navigation.done == 1, navigation.failed == 0, !navigation.stopped else {
            throw DesktopAgentError.observationFailed(navigation.firstError ?? "The practice page did not advance.")
        }
    }

    private func waitForMigratedPracticeField(in app: NSRunningApplication, label: String, value: String) async throws -> FormField {
        for _ in 0..<12 {
            let snapshot = await ScreenAX.snapshot(of: app)
            let fields = snapshot.fields.filter { $0.label.caseInsensitiveCompare(label) == .orderedSame }
            if fields.count == 1, let field = fields.first, field.value == value { return field }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw DesktopAgentError.observationFailed("The fixture field did not match its expected value.")
    }

    #endif

    /// Captures only the disposable practice window and checks its real OCR and marker geometry.
    private func runChromeScreenGuideSelfTest() async {
        defer { NSApp.terminate(nil) }
        guard CGPreflightScreenCaptureAccess() else {
            Diagnostics.log("chromeGuideSmoke", ["result": "screenRecordingDenied"])
            try? await Task.sleep(for: .milliseconds(300))
            return
        }
        do {
            let practice = try await openChromePractice()
            defer { practice.app.terminate() }
            let window = try await waitForChromeGuideWindow(pid: practice.app.processIdentifier)
            // Chrome can resize the new window while its profile starts. Wait for
            // two matching samples of the same window before making an observation.
            for _ in 0..<2 {
                let capture = try await screenCapture.captureTaskWindow(window)
                let observations = try await ocr.recognizeText(in: capture.fullResolution ?? capture.image, accurate: true)
                let matching = observations.enumerated().filter {
                    $0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "next"
                }
                guard matching.count == 1, let index = matching.first?.offset else {
                    throw DesktopAgentError.observationFailed("The practice control Next was missing or ambiguous.")
                }
                let step = MessagesVisionProvider.guideSteps(from: [["title": "Click Next", "ocrId": index + 1]],
                    ocr: observations, imageSize: nil).first
                guard let target = step?.target else {
                    throw DesktopAgentError.observationFailed("The guide did not return the OCR target.")
                }
                let rect = try CoordinateMapper.globalQuartzRect(for: target, descriptor: capture.descriptor,
                                                                  maximumAge: Self.markMaximumAge)
                guard window.matches(capture.descriptor) else { throw ScreenTaskGuideError.changedWindow }
                guard window.matches(capture.descriptor, visibleTarget: rect) else {
                    throw DesktopAgentError.observationFailed("The mapped practice control is covered.")
                }
                targetHighlight.showGuidance([DoodleMark(shape: .arrow, rect: rect)])
                guard targetHighlight.visibleBounds != nil else {
                    throw DesktopAgentError.observationFailed("The guide overlay did not render the practice control.")
                }
                try await Task.sleep(for: .milliseconds(250))
                targetHighlight.hide()
            }
            Diagnostics.log("chromeGuideSmoke", ["result": "passed", "verifiedCaptures": 2])
        } catch {
            targetHighlight.hide()
            Diagnostics.log("chromeGuideSmoke", ["result": "failed", "error": error.localizedDescription])
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    #if BIBBLES_WEBRTC
    private func runChartFixture() async {
        do {
            let sample = try await openChromePractice(pageHTML: DrawingSmoke.chartHTML)
            defer { sample.app.terminate() }
            let window = try await waitForChromeGuideWindow(pid: sample.app.processIdentifier)
            try await Task.sleep(for: .milliseconds(700))
            guard ScreenTaskWindow.capture() == window else { throw ScreenTaskGuideError.changedWindow }
            let start = Date()
            startAgentFromCard("Draw immediate support and resistance on this trading chart", window: window)
            await screenQuestionTask?.value
            Diagnostics.log("chartProbe", ["elapsedMs": Int(-start.timeIntervalSinceNow * 1000),
                "noPlan": activeScreenAgent == nil, "overlay": targetHighlight.visibleBounds != nil])
            try await Task.sleep(for: .milliseconds(600))
            targetHighlight.hide()
            overlay.hide()
        } catch { Diagnostics.log("chartProbe", ["error": String(describing: type(of: error))]) }
    }
    #endif

    private func waitForChromeGuideWindow(pid: pid_t) async throws -> ScreenTaskWindow {
        var previous: (window: ScreenTaskWindow, bounds: CGRect)?
        for _ in 0..<50 {
            if let window = ScreenTaskWindow.capture(), window.pid == pid, let bounds = window.bounds() {
                if previous?.window == window, previous?.bounds == bounds { return window }
                previous = (window, bounds)
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        Diagnostics.log("chromeGuideSmoke", ["stage": "windowStartup", "result": "windowUnavailable"])
        throw ScreenTaskGuideError.changedWindow
    }

    private func runChromeTakeoverSelfTest() async {
        defer { NSApp.terminate(nil) }
        guard AXIsProcessTrusted() else {
            Diagnostics.log("chromeTakeoverSmoke", ["result": "accessibilityDenied"])
            try? await Task.sleep(nanoseconds: 300_000_000)
            return
        }

        do {
            let (chrome, chromeDriver) = try await launchDesktopDemo(workflow: .chrome)
            defer { chrome.terminate() }
            let native = chromeDriver.driver
            var dispatched = 0
            let driver = DesktopAgent.Driver(observe: native.observe, perform: { control, observation, value in
                let receipt = try native.perform(control, observation, value)
                dispatched += 1
                return receipt
            })

            var pending: CheckedContinuation<DesktopAgentStep, Never>?
            var nextStep: DesktopAgentStep?
            let stopAgent = DesktopAgent(driver: driver, plan: { snapshot in
                guard let control = snapshot.controls.first else { throw DesktopAgentError.noProgress }
                return await withCheckedContinuation { continuation in
                    nextStep = .press(snapshot.id, control.ref)
                    pending = continuation
                }
            }, workflow: .chrome)
            var stopped = false
            let stopTask = Task {
                do { try await stopAgent.run(approved: true) { _ in } }
                catch is CancellationError { stopped = true }
                catch { }
            }
            desktopAgentTask = stopTask
            for _ in 0..<20 where pending == nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            clearDesktopDemoRun()
            if let nextStep { pending?.resume(returning: nextStep) }
            await stopTask.value
            guard stopped, dispatched == 0, try native.observe().page == 1 else {
                throw DesktopAgentError.observationFailed("Stop did not leave the Chrome practice page untouched.")
            }
            Diagnostics.log("chromeTakeoverSmoke", ["verified": "stopWithLateReply"])

            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
                throw DesktopAgentError.observationFailed("Finder is unavailable for the focus switch.")
            }
            var switched = false
            let focusAgent = DesktopAgent(driver: driver, plan: { snapshot in
                guard let control = snapshot.controls.first else { throw DesktopAgentError.noProgress }
                _ = finder.activate(options: [])
                for _ in 0..<20 {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier {
                        switched = true
                        return .press(snapshot.id, control.ref)
                    }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                throw DesktopAgentError.observationFailed("The smoke test could not transfer focus to Finder.")
            }, workflow: .chrome)
            do {
                try await focusAgent.run(approved: true) { _ in }
                throw DesktopAgentError.invalidStep
            } catch let error as DesktopAgentError {
                guard switched, dispatched == 0, case .observationFailed = error else { throw error }
            }
            _ = chrome.activate(options: [])
            for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != chrome.processIdentifier {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard try native.observe().page == 1 else {
                throw DesktopAgentError.observationFailed("Focus loss did not leave the Chrome practice page untouched.")
            }
            Diagnostics.log("chromeTakeoverSmoke", ["verified": "foregroundSwitch", "result": "passed"])
        } catch {
            Diagnostics.log("chromeTakeoverSmoke", ["result": "failed", "error": error.localizedDescription])
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    /// Runs the real window, AX driver and marker with a deterministic planner.
    private func runDesktopDemoSelfTest(workflow: DesktopWorkflow) async {
        defer { NSApp.terminate(nil) }
        guard AXIsProcessTrusted() else {
            Diagnostics.log("desktopDemoSmoke", ["result": "accessibilityDenied"])
            try? await Task.sleep(nanoseconds: 300_000_000)
            return
        }
        do {
            let (demo, driver) = try await launchDesktopDemo(workflow: workflow)
            defer { if workflow == .demo { demo.terminate() } }
            let agent = DesktopAgent(driver: driver.driver, plan: { observation in
                try DesktopAgent.localPracticeStep(observation, workflow: workflow)
            }, workflow: workflow)
            try await agent.run(approved: true) { update in
                if case .verified(let step) = update {
                    Diagnostics.log("desktopDemoSmoke", ["verified": step.rawValue])
                }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            Diagnostics.log("desktopDemoSmoke", ["result": "passed"])
        } catch {
            Diagnostics.log("desktopDemoSmoke", ["result": "failed", "error": error.localizedDescription])
        }
        // Allow the asynchronous local diagnostic to flush on failure.
        try? await Task.sleep(nanoseconds: 300_000_000)
    }
    #endif

    private func awaitDesktopDemo(_ app: NSRunningApplication, scratchDocument: URL?, workflow: DesktopWorkflow,
                                  selectedTextEdit: WindowGuideTarget? = nil,
                                  recoverCoveredScratch: Bool = false) async throws -> DesktopDemoDriver {
        var lastError = DesktopAgentError.unavailable
        var scratchPlacement = 0
        for _ in 0..<(workflow == .chrome ? 80 : 20) {
            try Task.checkCancellation()
            do {
                if let selectedTextEdit { _ = try selectedTextEdit.unsavedTextEdit() }
                let driver = try DesktopDemoDriver(target: app, scratchDocument: scratchDocument, selectedTextEdit: selectedTextEdit,
                                                   workflow: workflow, markerWindowNumber: { [weak self] in
                    self?.desktopActionMarker.windowNumber
                }) { [weak self] _, frame in
                    self?.desktopActionMarker.show(at: frame)
                }
                let initial = try driver.driver.observe()
                if workflow != .textEdit, initial.page != 1 { throw DesktopAgentError.invalidStep }
                if workflow == .textEdit, initial.controls.first?.state != "empty" {
                    throw DesktopAgentError.observationFailed("The TextEdit document must be empty.")
                }
                return driver
            } catch let error as DesktopAgentError {
                if error == .invalidStep || selectedTextEdit != nil { throw error }
                if recoverCoveredScratch, scratchPlacement < 3, workflow == .textEdit,
                   case let .observationFailed(reason) = error, reason.contains("is covering the demo control"),
                   let scratchDocument, ScreenAX.documentURL(of: app) == scratchDocument,
                   let binding = ScreenTaskWindow.focusedBinding(), binding.window.pid == app.processIdentifier,
                   let screen = NSScreen.screens.first {
                    let positions: [AppsPosition] = [.left, .right, .center]
                    let clearSide = WindowLayout.frame(for: positions[scratchPlacement], in: screen.visibleFrame)
                    let frame = WindowLayout.accessibilityFrame(clearSide, primaryHeight: screen.frame.maxY)
                    scratchPlacement += 1
                    _ = AppWindows.setFrame(binding.accessibility, frame)
                    try? await Task.sleep(for: .milliseconds(250))
                }
                lastError = error
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        throw lastError
    }

    private func updateDesktopDemo(_ update: DesktopAgent.Update) {
        switch update {
        case .observing: showCommandProgress("Checking the demo window…")
        case .planning: showCommandProgress("Choosing the next demo step…")
        case .acting(let control):
            switch control {
            case .next: commandProgress?.inFlightAction = "Press Next"
            case .demoField: commandProgress?.inFlightAction = "Enter sample text"
            case .selectText: commandProgress?.inFlightAction = "Select sample text"
            }
            showCommandProgress(commandProgress?.inFlightAction ?? "Acting…")
        case .verified(let control):
            commandProgress?.inFlightAction = nil
            switch control {
            case .next: commandProgress?.completed.append("Verified page 2 opened.")
            case .demoField: commandProgress?.completed.append("Verified the sample text.")
            case .selectText: commandProgress?.completed.append("Verified the text selection.")
            }
            showCommandProgress("Step verified")
        }
    }

    private func finishDesktopDemo(_ id: UUID, status: String, error: Error? = nil) {
        guard commandProgress?.replyID == id else { return }
        let result = commandProgress?.snapshot(status) ?? status
        commandProgress = nil
        clearDesktopDemoRun()
        chatStore.updateCommand(id, text: result, isActive: false)
        if let error {
            desktopActionMarker.hide()
            if error is DesktopAgentError { interaction.transition(to: .failed(status)) }
            else { interaction.fail(error) }
        } else {
            interaction.transition(to: .answer(status))
            interaction.rememberAnswer(status)
            speakLocalAnswerIfNeeded(status)
        }
        interaction.setActions()
        overlay.showNearCursor()
        updateEscapeCapture()
    }

    private func clearDesktopDemoRun() {
        if desktopAgentTask != nil { notchPill.setDesktopStop(nil) }
        desktopAgentTask?.cancel()
        desktopAgentTask = nil
        desktopAgentTimeout?.cancel()
        desktopAgentTimeout = nil
        desktopAgentTargetPID = nil
    }

    private func stopDesktopDemoForTakeover(reason: String) {
        guard desktopAgentTask != nil else { return }
        Diagnostics.log("desktopDemoStop", ["reason": reason])
        commandProgress?.completed.append(reason)
        guard let outcome = stopCommand() else { return }
        interaction.transition(to: .stopped(outcome))
        interaction.setActions()
        overlay.showNearCursor()
        updateEscapeCapture()
    }

    private func previewButton(_ name: String, transcript: String) {
        cancelCurrentOperation()
        targetHighlight.hide()
        overlay.hide()
        pointedButton.preview(name: name, point: pointedLocation ?? NSEvent.mouseLocation,
                              onPress: { [weak self] point in self?.desktopActionMarker.indicate(at: point) }) { [weak self] result in
            guard let self else { return }
            self.chatStore.recordExchange(userText: transcript, assistantText: result)
            self.interaction.transition(to: .answer(result))
            self.interaction.setActions()
            self.overlay.showNearCursor()
            self.updateEscapeCapture()
        }
        updateEscapeCapture()
    }

    private func startResearchFromCommand(_ goal: String) {
        let foregroundBusy = commandProgress != nil || chatStore.isSending || chatStore.activityMessage != nil
        if !foregroundBusy {
            shouldSpeakNextAnswer = false
            voiceReply.stop()
        }
        do {
            try chatStore.startResearch(goal, selectConversation: false)
            guard !foregroundBusy else { return }
            interaction.transition(to: .transcript("Research started. Follow it from the notch or chat.", isFinal: true))
            interaction.setActions()
            overlay.showNearCursor()
            scheduleDismissal()
        } catch {
            if foregroundBusy {
                chatStore.reportFailure(error)
            } else {
                interaction.fail(error)
                overlay.showNearCursor()
            }
        }
    }

    private func submitFromChat(_ text: String, documents: [ChatDocument], searchWeb: Bool = false) -> Bool {
        pendingVisualQuestion = nil
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || !documents.isEmpty else { return false }
        let question = (!searchWeb && documents.isEmpty ? agentFollowUp(typed) : nil) ?? typed
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if !searchWeb, documents.isEmpty,
           beginNamedAgentCommand(question, window: chatScreenTaskWindow)
            || beginExplicitScreenTask(question, window: chatScreenTaskWindow) { return true }
        #endif
        pointedButton.dismiss()
        if !searchWeb, documents.isEmpty, ScreenQuestionKind.isDrawing(question) {
            understandScreen(question: question, inChat: true)
            return true
        }
        if !searchWeb, let request = ScreenTaskGuideRequest(question) {
            guard documents.isEmpty else {
                chatStore.showNotice("Remove attachments to guide this screen task.")
                return false
            }
            return beginScreenTaskGuide(request.goal, window: chatScreenTaskWindow, fromChat: true)
        }
        if !searchWeb, let request = WindowGuideRequest(question) {
            guard documents.isEmpty else {
                chatStore.showNotice("Remove attachments to inspect an app window.")
                return false
            }
            guideWindow(request, fromChat: true)
            return true
        }
        if !searchWeb, let goal = DesktopAgentRequest.goal(in: question) {
            guard documents.isEmpty else {
                chatStore.showNotice("Remove attachments to run the local demo.")
                return false
            }
            return beginDesktopDemo(goal, fromChat: true)
        }
        if !searchWeb, documents.isEmpty, let reply = previousScreenReply(for: question) {
            if reply.windowScopedGuide == true, let goal = reply.screenGoal {
                return beginScreenTaskGuide(goal, window: chatScreenTaskWindow, fromChat: true, previous: reply)
            }
            understandScreen(question: question, inChat: true)
            return true
        }
        if !searchWeb, documents.isEmpty, PointedButtonRequest.name(in: question) != nil {
            chatStore.showNotice("Point at the button in its app, hold Control + Option and say “Click the Back button”, using the button’s name.")
            return false
        }
        if !searchWeb, let goal = ResearchRequest.goal(in: question) {
            guard documents.isEmpty else {
                chatStore.showNotice("Remove attachments to start a public research job.")
                return false
            }
            do {
                try chatStore.startResearch(goal, selectConversation: true)
                return true
            } catch {
                chatStore.reportFailure(error)
                return false
            }
        }
        stopWalkthrough()
        stopCommand()
        usageMeter.recordAsk()
        if !searchWeb, intentRouter.requestsDraftOnly(question) {
            guard !chatStore.isSending else { return false }
            pendingWriteTarget = nil
            pendingEdit = nil
            chatStore.send(question, documents: documents, draftOnly: true)
            return true
        }
        if searchWeb {
            chatStore.send(question, documents: documents, useWebSearch: true)
            return true
        }
        if documents.isEmpty, LocalQuickAnswer.answer(for: question) != nil {
            chatStore.send(question)
            return true
        }
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if documents.isEmpty, LocalMode.isOn, AgentSettings.anyEnabled {
            let intent = intentRouter.route(transcript: question, mode: .command)
            if intent != .dictate,
               !intentRouter.shouldUseFocusedText(for: question),
               !ScreenSketch.isRequested(question),
               SimpleDrawingCommand.parse(question) == nil {
                let window = chatScreenTaskWindow
                let flags = RouterFlagsProbe.flags(app: lastExternalApp)
                let preparation = beginContextPreparation()
                chatStore.isRouting = true
                contextPreparationTask = Task { [weak self] in
                    guard let self else { return }
                    let decision = await HybridRouter.decide(text: question, flags: flags)
                    guard self.isCurrentContextPreparation(preparation) else { return }
                    self.contextPreparationTask = nil
                    self.chatStore.isRouting = false
                    DeepEffort.$current.withValue(decision.effort) {
                        if let route = decision.override,
                           self.beginMigratedAgent(question, route: route, window: window) { return }
                        if decision.override == .search {
                            self.chatStore.send(question, useWebSearch: true)
                            return
                        }
                        _ = self.runOriginalChatIntent(question, documents: documents)
                    }
                }
                return true
            }
        }
        #endif
        return runOriginalChatIntent(question, documents: documents)
    }

    private func agentFollowUp(_ text: String) -> String? {
        guard let conversation = chatStore.selectedConversation,
              chatPanel.isVisible || Date().timeIntervalSince(conversation.updatedAt) < 300,
              let request = TaskFollowUp.request(for: text, lastTask: ChatConversationStore.lastTask(in: conversation.messages)),
              request != text else { return nil }
        resolvedFollowUp = request
        return request
    }

    private func runOriginalChatIntent(_ question: String, documents: [ChatDocument]) -> Bool {
        switch intentRouter.route(transcript: question, mode: .command) {
        case .screen:
            guard documents.isEmpty else {
                chatStore.showNotice("Remove attachments to ask about the screen.")
                return false
            }
            understandScreen(question: question, inChat: true)
        case let .search(query):
            chatStore.send(query, documents: documents, useWebSearch: true)
        case .chat, .dictate:
            if documents.isEmpty, MessagesVisualExplanationProvider.isRequested(question), !intentRouter.shouldUseFocusedText(for: question) {
                requestVisualExplanation(question)
                return true
            }
            if documents.isEmpty, intentRouter.shouldUseFocusedText(for: question) {
                chatStore.showNotice("Select text in the source app and use Control + Option to ask about it.")
                return false
            }
            chatStore.send(question, documents: documents)
        }
        return true
    }

    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
    @objc private func openAgentCard() {
        agentIsland.askForTask(agentPanel.entry) { [weak self] in
            guard let self else { return }
            #if BIBBLES_WEBRTC
            let live = self.agentPanel.entry.realtime
            if live.active { self.stopLiveAndWork() }
            else { live.start(automaticCommands: true) }
            #else
            self.agentPanel.present()
            #endif
        }
        updateEscapeCapture()
    }

    @objc private func undoLastFilesAgentTask() {
        guard let session = AgentUndoRegistry.shared.latest else { return }
        AgentRobotController.shared.follow(session)
        agentPanel.show(session)
        session.undo()
        updateEscapeCapture()
    }

    #if BIBBLES_WEBRTC
    private let liveStopID = UUID()
    private let liveReply = LiveReplyController()

    private func configureLiveCommands() {
        let live = agentPanel.entry.realtime
        if CommandLine.arguments.contains("--enable-gemini38-live") {
            live.managedGeminiPreferred = false
            live.nativeAudioPreferred = true
        }
        live.onActivityChanged = { [weak self] in
            guard let self else { return }
            self.updateLiveStop()
            self.updateEscapeCapture()
        }
        live.isWorking = { [weak self] in self?.hasLiveWork == true }
        live.onCaption = { [weak self] in
            guard let self else { return }
            self.liveReply.show(self.agentPanel.entry.realtime.replyCaption)
        }
        live.onAppPlan = { [weak self] text in self?.runLocalAppPlan(text) == true }
        live.onCommand = { [weak self] command, window in
            self?.runLiveCommand(command, in: window) ?? ""
        }
    }

    private var hasLiveWork: Bool {
        activeScreenAgent?.isActive == true || activeScreenAgent?.phase == .stopping
            || agentHistoryID != nil || screenQuestionTask != nil
    }

    private func updateLiveStop() {
        guard desktopAgentTask == nil else { return }
        notchPill.setDesktopStop(agentHistoryID ?? (agentPanel.entry.realtime.active ? liveStopID : nil))
    }

    private func runLocalAppPlan(_ text: String) -> Bool {
        guard !hasLiveWork, LocalMode.isOn, AgentSettings.appsEnabled,
              let steps = LiveAppPlan.parse(text) else { return false }
        let start = Date()
        let names = Set(steps.map { AppLauncher.normalized($0.app) }).union(["googlechrome", "visualstudiocode"])
        guard let plan = LiveAppPlan(steps, snapshot: .current(liveNames: names)) else { return false }
        Diagnostics.log("realtime", ["localPlanMs": Int(Date().timeIntervalSince(start) * 1000),
                                     "operations": plan.preview.operations.count])
        return beginMigratedAgent(text, route: .agentApps, window: nil, fromLive: true, localPlan: plan)
    }

    private func runLiveCommand(_ command: String, in window: ScreenTaskWindow?) -> String {
        if let control = AgentVoiceCommand.parse(command) {
            if control == .stop {
                return "Live is still listening. Press Escape or choose Stop in the notch to end it."
            }
            return handleAgentVoiceControl(command) ? "Continuing · Listening" : "There’s no task waiting to continue."
        }
        guard !hasLiveWork else {
            return "Already working. Wait to give another task, or use Escape or Notch Stop."
        }
        if runLocalAppPlan(command) { return "App task started · Listening" }
        if let label = EarlyCommand.target(command), !label.contains(","),
           label.range(of: #"(?i)\b(?:and then|after that|before you|then)\b"#, options: .regularExpression) == nil,
           window != nil {
            understandScreen(question: "Find the control named " + label, chartWindow: window)
            return "Finding the control · Listening"
        }
        startAgentFromCard(command, window: window, fromLive: true)
        return "Task sent · Listening"
    }

    private func stopLiveAndWork() {
        agentPanel.entry.realtime.cancel()
        liveReply.hide()
        screenQuestionTask?.cancel()
        screenQuestionTask = nil
        screenQuestionGeneration = UUID()
        targetHighlight.hide()
        overlay.hide()
        stopMigratedAgents()
        updateEscapeCapture()
    }
    #endif

    private func currentAgentWindow() -> ScreenTaskWindow? {
        if chatPanel.isVisible && NSApp.isActive { return chatScreenTaskWindow }
        return ScreenTaskWindow.capture()
    }

    private func beginExplicitScreenTask(_ text: String, window: ScreenTaskWindow?) -> Bool {
        guard ScreenQuickPlan.browserHandoff(text) != nil || ScreenResearchNote(text) != nil else { return false }
        return beginMigratedAgent(text, route: .agentScreen, window: window)
    }

    private func beginNamedAgentCommand(_ text: String, window: ScreenTaskWindow?) -> Bool {
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.first?.lowercased() == "/agent" else { return false }
        if let task = parts.dropFirst().first, !task.isEmpty {
            startAgentFromCard(String(task), window: window)
        } else {
            openAgentCard()
        }
        return true
    }

    private func startAgentFromCard(_ text: String, window: ScreenTaskWindow? = nil, mode: ScreenRunMode = .act, fromLive: Bool = false) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        if mode.canExecute, ScreenQuestionKind.isDrawing(request) {
            stopMigratedAgents(keepingLive: fromLive)
            agentPanel.hideCard(keepingLive: fromLive)
            let target = window ?? currentAgentWindow()
            let chart = ScreenQuestionKind.requestsLevels(request)
            if chart && target == nil {
                interaction.transition(to: .failed("Open the chart window, then ask me to mark its levels."))
                overlay.showNearCursor()
                return
            }
            understandScreen(question: request, chartWindow: chart ? target : nil)
            return
        }
        let route: HybridRoute
        if !mode.canExecute {
            // A read-only task must never be rerouted to Files or Apps.
            route = .agentScreen
        } else if AgentSettings.screenEnabled, ScreenResearchNote(request) != nil {
            route = .agentScreen
        } else if AgentSettings.appsEnabled, AppsAgentDetector.isRequest(request) || !(AgentSettings.filesEnabled || AgentSettings.screenEnabled) {
            route = .agentApps
        } else if AgentSettings.filesEnabled, FilesAgentDetector.isRequest(request) || !AgentSettings.screenEnabled {
            route = .agentFiles
        } else {
            route = .agentScreen
        }
        guard beginMigratedAgent(request, route: route, window: window ?? currentAgentWindow(), mode: mode, fromLive: fromLive) else {
            interaction.transition(to: .failed("Enable Local mode and an agent under Settings → Developer."))
            interaction.setActions()
            overlay.showNearCursor()
            return
        }
    }

    private func beginMigratedAgent(_ text: String, route: HybridRoute, window: ScreenTaskWindow?, mode: ScreenRunMode = .act, fromLive: Bool = false, localPlan: LiveAppPlan? = nil) -> Bool {
        guard mode.canExecute || route == .agentScreen, LocalMode.isOn,
              (route == .agentFiles && AgentSettings.filesEnabled
                || route == .agentScreen && AgentSettings.screenEnabled
                || route == .agentApps && AgentSettings.appsEnabled) else { return false }
        stopWalkthrough()
        stopCommand()
        stopMigratedAgents(keepingLive: fromLive)
        let replyID = chatStore.recordExchange(userText: text, assistantText: "Preparing agent task…", activeCommand: true)
        agentHistoryID = replyID
        notchPill.setDesktopStop(replyID)
        let speak = shouldSpeakNextAnswer && voiceRepliesEnabled
        shouldSpeakNextAnswer = false
        voiceReply.stop()
        overlay.hide()
        let finish: (String) -> Void = { [weak self] summary in
            guard let self, self.agentHistoryID == replyID else { return }
            if let replyID {
                self.chatStore.updateCommand(replyID, text: summary, isActive: false)
                let card = self.activeScreenAgent?.card
                    ?? AgentTaskCard.fromSummary(question: text, summary: summary)
                self.chatStore.replaceReply(replyID, text: summary, card: card)
            }
            self.agentHistoryID = nil
            self.agentHistoryObserver = nil
            #if BIBBLES_WEBRTC
            self.updateLiveStop()
            if fromLive, self.agentPanel.entry.realtime.active { self.liveReply.show(summary) }
            #else
            self.notchPill.setDesktopStop(nil)
            #endif
            if speak { self.voiceReply.speak(AgentSpeech.short(summary)) }
        }
        if route == .agentApps {
            let session = AppsAgentSession(text: text, layer: "agent", fromLive: fromLive)
            session.onFinished = finish
            if let replyID {
                agentHistoryObserver = session.$phase.sink { [weak self] phase in
                    Task { @MainActor in
                        guard let self, self.agentHistoryID == replyID else { return }
                        switch phase {
                        case .preview:
                            self.chatStore.updateCommand(replyID, text: "Waiting for approval.", isActive: true)
                        case let .running(done, total):
                            self.chatStore.updateCommand(replyID, text: "App operations: \(done) of \(total)", isActive: true)
                        case .failed(let reason): finish(reason)
                        default: break
                        }
                    }
                }
            }
            lastScreenAgentReplyID = nil
            activeAppsAgent = session
            agentPanel.hideCard(keepingLive: fromLive)
            agentIsland.follow(session)
            session.start(localPlan: localPlan)
        } else if route == .agentFiles {
            let session = FilesAgentSession(text: text, layer: "agent", fromLive: fromLive)
            session.onFinished = { [weak self, weak session] summary in
                if let self, self.agentHistoryID == replyID, let session, let replyID, session.undoAvailable {
                    self.agentFileUndoIDs[replyID] = session.id
                }
                finish(summary)
            }
            session.onUndone = { [weak self] summary in
                self?.interaction.transition(to: .answer(summary))
            }
            if let replyID {
                agentHistoryObserver = session.$phase.sink { [weak self] phase in
                    Task { @MainActor in
                        guard let self, self.agentHistoryID == replyID else { return }
                        switch phase {
                        case .scanning: self.chatStore.updateCommand(replyID, text: "Scanning the requested folder…", isActive: true)
                        case .planning: self.chatStore.updateCommand(replyID, text: "Preparing a file plan…", isActive: true)
                        case .preview: self.chatStore.updateCommand(replyID, text: "Waiting for approval.", isActive: true)
                        case let .running(done, total):
                            self.chatStore.updateCommand(replyID, text: "Files processed: \(done) of \(total)", isActive: true)
                        case .failed(let reason): finish(reason)
                        default: break
                        }
                    }
                }
            }
            lastScreenAgentReplyID = nil
            activeFilesAgent = session
            AgentRobotController.shared.follow(session)
            agentPanel.hideCard(keepingLive: fromLive)
            agentIsland.follow(session)
            session.start()
        } else {
            chatPanel.hide()
            agentPanel.hideCard(keepingLive: fromLive)
            taskHistory.hideImmediately()
            lastScreenAgentReplyID = replyID
            let targetApp = window.flatMap { NSRunningApplication(processIdentifier: $0.pid) } ?? lastExternalApp
            let session = ScreenAgentSession(text: text, app: targetApp, inserter: textInserter, layer: "agent", targetWindow: window, mode: mode, fromLive: fromLive)
            #if BIBBLES_WEBRTC
            if CommandLine.arguments.contains("--test-live-act") {
                session.benchmarkAllowsAction = { action in
                    switch action {
                    case let .press(name): return ["next", "finish"].contains(name.lowercased())
                    case let .fill(_, text), let .type(text): return text.lowercased() == "lavender notebook"
                    default: return false
                    }
                }
            }
            #endif
            session.onFinished = { [weak self, weak session] summary in
                guard let self, let session, self.activeScreenAgent === session else { return }
                finish(summary)
                self.updateEscapeCapture()
            }
            #if BIBBLES_WEBRTC
            if fromLive { session.onStopRequested = { [weak self] in self?.stopLiveAndWork() } }
            #endif
            session.onPaused = { [weak self] card in
                guard let self, let replyID, self.agentHistoryID == replyID else { return }
                self.chatStore.replaceReply(replyID, text: card.headline + " · " + card.detail, card: card)
            }
            session.onExecutionStart = { [weak self] in
                self?.agentPanel.hideCard(keepingLive: fromLive)
            }
            session.onWaiting = { [weak self, weak session] in
                guard let self, let session, self.activeScreenAgent === session else { return }
                self.updateEscapeCapture()
                if speak { self.voiceReply.speak(session.pendingConfirmation ?? "Ready. Say continue or stop.") }
            }
            if let replyID {
                agentHistoryObserver = session.$phase.sink { [weak self] phase in
                    Task { @MainActor in
                        guard let self, self.agentHistoryID == replyID else { return }
                        switch phase {
                        case .looking: self.chatStore.updateCommand(replyID, text: "Checking the target window…", isActive: true)
                        case .planning: self.chatStore.updateCommand(replyID, text: "Preparing the next steps…", isActive: true)
                        case .preview: self.chatStore.updateCommand(replyID, text: "Waiting for approval.", isActive: true)
                        case let .running(done, total):
                            self.chatStore.updateCommand(replyID, text: "Screen steps processed: \(done) of \(total)", isActive: true)
                        case .failed(let reason): finish(reason)
                        default: break
                        }
                    }
                }
            }
            activeScreenAgent = session
            agentPanel.attach(session)
            agentIsland.follow(session)
            session.start()
        }
        updateEscapeCapture()
        return true
    }

    private func resumeAgentTask(messageID: UUID?) {
        if let session = activeScreenAgent, session.phase == .needsYou,
           messageID == nil || messageID == agentHistoryID {
            chatPanel.hide()
            agentIsland.reshow()
            session.continueAfterHandoff()
            return
        }
        if let messageID, var card = chatStore.agentCard(of: messageID), card.status == .waiting {
            card.status = .stopped
            card.detail = "This task has ended. Ask again to start it over."
            chatStore.replaceReply(messageID, text: card.headline + " · " + card.detail, card: card)
        }
    }

    private func handleAgentVoiceControl(_ text: String) -> Bool {
        guard let action = AgentVoiceCommand.parse(text) else { return false }
        return activeScreenAgent?.handle(action) == true || activeFilesAgent?.handle(action) == true
            || activeAppsAgent?.handle(action) == true
    }

    private func toggleAgentVoiceEntry() {
        if agentPanel.entry.listening {
            handle(.pushToTalkEnded)
        } else if !speechTurnIsActive, agentPanel.entry.allowsDictation {
            handle(.pushToTalkBegan)
            agentPanel.entry.listening = true
        }
    }

    private func cancelAgentDictation() {
        speechTurnIsActive = false
        speechStartTask?.cancel()
        speechStartTask = nil
        voiceMeter.end()
        overlay.hide()
        interaction.cancel()
        Task { await speech.shutdown() }
    }

    private func stopMigratedAgents(keepingLive: Bool = false) {
        #if BIBBLES_WEBRTC
        if !keepingLive { agentPanel.entry.realtime.cancel() }
        #endif
        let wasRunning = activeScreenAgent.map { session in
            if case .running = session.phase { return true }
            return session.phase == .stopping
        } ?? false
        if activeScreenAgent?.isActive == true { activeScreenAgent?.stop() }
        activeFilesAgent?.cancel()
        activeAppsAgent?.cancel()
        activeAppsAgent = nil
        agentIsland.reset()
        LiveCompanion.shared.hide()
        activeScreenAgent = nil
        activeFilesAgent = nil
        if let replyID = agentHistoryID {
            let summary = wasRunning ? "Stopped during a screen action. Check the last step before trying again." : "Stopped."
            chatStore.updateCommand(replyID, text: summary, isActive: false, stopped: true)
        }
        agentHistoryID = nil
        agentHistoryObserver = nil
        #if BIBBLES_WEBRTC
        updateLiveStop()
        #else
        if desktopAgentTask == nil { notchPill.setDesktopStop(nil) }
        #endif
    }
    #endif

    private func desktopSceneChanged(scrolled: Bool = false) {
        desktopActionMarker.hide()
        if pointedButton.isVisible { pointedButton.dismiss(); updateEscapeCapture() }
        sceneChangedAt = Date()
        if walkthroughTask != nil || targetHighlight.isShowingWalkthrough { stopWalkthrough() }
        targetHighlight.invalidateScreenMarks(scrolled: scrolled)
        if firstRunTutorial.isVisible { firstRunTutorial.invalidateGuidance() }
        if visualExplanation.isVisible && visualExplanation.player.hasScreenGuidance {
            visualExplanation.player.invalidateScreenContext()
        }
    }

    private func sceneIsCurrent(_ descriptor: CaptureDescriptor, maximumAge: TimeInterval) -> Bool {
        NSScreen.screens.contains { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            let id = number.uint32Value
            return descriptor.matches(displayID: id, frame: screen.frame, scale: screen.backingScaleFactor,
                                      rotation: (Int(CGDisplayRotation(id).rounded()) % 360 + 360) % 360,
                                      lastChange: sceneChangedAt, maximumAge: maximumAge)
        }
    }

    private func captureFocus(_ selection: CircleFocusSelection) {
        focusCaptureTask?.cancel()
        focusPoint = CGPoint(x: selection.rect.midX, y: selection.rect.midY)
        focusCaptureTask = Task { try await screenCapture.captureFocusRegion(selection) }
        focusFinishedSpeech = true
        voiceMeter.end()
        if speechTurnIsActive {
            // Mouse-up ends this voice turn; releasing the chord must not finish it twice.
            beginReleaseLatency()
            let start = speechStartTask
            Task { _ = await start?.value; await speech.finish() }
        } else {
            _ = submitFocusedQuestion(latestPartialTranscript)
        }
    }

    @discardableResult
    private func submitFocusedQuestion(_ transcript: String) -> Bool {
        guard let capture = focusCaptureTask else { return false }
        focusCaptureTask = nil
        let point = focusPoint
        focusPoint = nil
        let spoken = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = spoken.isEmpty ? "Explain the circled area." : spoken
        beginTaskConversationIfNeeded(for: question)
        usageMeter.recordAsk()
        shouldSpeakNextAnswer = voiceRepliesEnabled
        thinkingCuePlayed = false
        understandScreen(question: question, captureTask: capture, cursor: point)
        return true
    }

    private func previousScreenReply(for request: String) -> ChatMessage? {
        guard ScreenTaskGuideRequest.isContinuation(request) else { return nil }
        return chatStore.continuableScreenReply
    }

    private func guideWindow(_ request: WindowGuideRequest, fromChat: Bool,
                             capturedTarget: Result<WindowGuideTarget, Error>? = nil) {
        let shouldSpeak = shouldSpeakNextAnswer && !fromChat
        let scope = fromChat ? chatWindowGuideTarget : capturedTarget
        let owner = chatStore.ownerID
        let originatingChat = chatStore.selectedID
        cancelCurrentOperation(showStopped: false)
        let generation = UUID()
        screenQuestionGeneration = generation
        let checking = "Checking the selected app window…"
        if fromChat {
            chatStore.showNotice(checking)
        } else {
            interaction.transition(to: .working("Checking the app window…"))
            interaction.setActions(cancel: true)
            overlay.showNearCursor()
        }
        screenQuestionTask = Task {
            defer { if screenQuestionGeneration == generation { screenQuestionTask = nil } }
            var returnToChatFromPID: pid_t?
            do {
                if case .find(let name) = request, name.isEmpty || name.count > 80 {
                    throw WindowGuideError.missingLabel
                }
                guard AXIsProcessTrusted() else { throw WindowGuideError.permission }
                let target = try scope?.get() ?? WindowGuideTarget.capture()
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                guard front == target.pid || (fromChat || capturedTarget != nil) && front == getpid() else {
                    throw WindowGuideError.windowChanged
                }
                let answer: String
                let numbered: ScreenControlAnchor?
                if case .findNumber(let number) = request {
                    guard let snapshot = numberedWindowGuide, snapshot.owner == owner,
                          snapshot.target.matches(target) else { throw WindowGuideError.expiredList }
                    numbered = try snapshot.list.control(number: number, now: ProcessInfo.processInfo.systemUptime)
                } else {
                    numbered = nil
                }
                switch request {
                case .inspect:
                    numberedWindowGuide = nil
                    let observation = try await target.observe()
                    try Task.checkCancellation()
                    guard chatStore.ownerID == owner else { return }
                    if fromChat, (!chatPanel.isVisible || chatStore.selectedID != originatingChat) {
                        if chatStore.statusMessage == checking { chatStore.clearNotice() }
                        return
                    }
                    numberedWindowGuide = (target, owner, NumberedWindowControls(controls: observation.listedControls,
                        expiresAt: ProcessInfo.processInfo.systemUptime + 60))
                    answer = observation.summary(appName: target.appName)
                    if fromChat { chatStore.showNotice(answer); return }
                case .find, .findNumber:
                    overlay.hide()
                    if fromChat || front == getpid() {
                        try target.verifyWindow()
                        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else {
                            throw WindowGuideError.windowChanged
                        }
                        if fromChat {
                            chatStore.clearNotice()
                            chatPanel.hide()
                            returnToChatFromPID = target.pid
                        }
                        app.activate(options: [])
                        for _ in 0..<10 where NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
                            try await Task.sleep(for: .milliseconds(60))
                        }
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
                            throw WindowGuideError.windowChanged
                        }
                    }
                    let anchor: ScreenControlAnchor
                    let complete: Bool
                    if let numbered {
                        anchor = numbered
                        complete = true
                    } else if case .find(let name) = request {
                        let observation = try await target.observe(matching: name)
                        anchor = try observation.matchingControl(named: name)
                        complete = observation.complete
                    } else {
                        throw WindowGuideError.expiredList
                    }
                    try Task.checkCancellation()
                    guard chatStore.ownerID == owner, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                          let top = NSScreen.screens.first?.frame.maxY else { throw WindowGuideError.windowChanged }
                    let verified = anchor
                    let rect = await Task.detached(priority: .userInitiated) { verified.visibleFrame(primaryTop: top) }.value
                    try Task.checkCancellation()
                    try target.verifyWindow()
                    guard chatStore.ownerID == owner, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                          !chatPanel.isVisible || !fromChat else { throw WindowGuideError.windowChanged }
                    guard let rect, NSScreen.screens.first?.frame.maxY == top,
                          NSScreen.screens.contains(where: { $0.frame.contains(rect) }) else {
                        throw WindowGuideError.obscured
                    }
                    targetHighlight.show(rect: rect, from: nil)
                    targetHighlight.trackSingleControl(verified)
                    answer = complete ? "Marked “\(anchor.label)” in \(target.appName)."
                        : "Marked “\(anchor.label)” in \(target.appName). Some controls couldn’t be checked."
                }
                interaction.transition(to: .answer(answer))
                interaction.setActions()
                overlay.showNearCursor(avoiding: targetHighlight.visibleBounds)
                if shouldSpeak { voiceReply.speak(answer) }
            } catch {
                guard !Task.isCancelled, screenQuestionGeneration == generation else { return }
                if fromChat {
                    if returnToChatFromPID == nil, !chatPanel.isVisible || chatStore.selectedID != originatingChat {
                        if chatStore.statusMessage == checking { chatStore.clearNotice() }
                        return
                    }
                    if let returnToChatFromPID {
                        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                        if front == returnToChatFromPID || front == getpid() { chatPanel.show() }
                    }
                    chatStore.reportFailure(error)
                    if chatPanel.isVisible { return }
                }
                interaction.fail(error)
                interaction.setActions()
                overlay.showNearCursor()
            }
        }
    }

    @discardableResult
    private func beginScreenTaskGuide(_ goal: String, window: ScreenTaskWindow?, fromChat: Bool, previous: ChatMessage? = nil) -> Bool {
        if fromChat, chatStore.isSending || chatStore.activityMessage != nil { return false }
        func reject(_ error: ScreenTaskGuideError) -> Bool {
            if fromChat { chatStore.reportFailure(error, operation: .screen) }
            else { interaction.fail(error, operation: .screen); overlay.showNearCursor() }
            return false
        }
        guard !goal.isEmpty else { return reject(.missingGoal) }
        guard let window else { return reject(.noWindow) }
        let speak = shouldSpeakNextAnswer
        cancelCurrentOperation(showStopped: false)
        shouldSpeakNextAnswer = speak
        visualExplanation.hide()
        usageMeter.recordAsk()
        understandScreen(question: previous == nil ? goal : "Show me the next step on screen",
                         inChat: fromChat, taskWindow: window, taskGoal: goal, previousTaskReply: previous)
        return true
    }

    private func understandScreen(
        question: String,
        captureTask: Task<ScreenCaptureResult, Error>? = nil,
        inChat: Bool = false,
        cursor: CGPoint? = nil,
        taskWindow: ScreenTaskWindow? = nil,
        taskGoal: String? = nil,
        previousTaskReply: ChatMessage? = nil,
        previousGuideContext: String? = nil,
        chartWindow: ScreenTaskWindow? = nil
    ) {
        stopWalkthrough()
        let previous = previousTaskReply ?? (taskWindow == nil && !ScreenQuestionKind.requestsLevels(question) ? previousScreenReply(for: question) : nil)
        let screenGoal = taskGoal ?? previous?.screenGoal ?? question
        let kind: ScreenQuestionKind = taskWindow != nil || previous != nil ? .howTo : ScreenQuestionKind.classify(question)
        let originatingChat = chatStore.selectedID
        // Charts and step-by-step guides are deep analysis.
        if kind == .chartAnalysis || kind == .chartCandle || kind == .howTo { usageMeter.recordDeepTask() }
        let capturePoint = cursor ?? NSEvent.mouseLocation
        if taskWindow == nil, let drawing = SimpleDrawingCommand.parse(question) {
            screenQuestionTask?.cancel()
            screenQuestionTask = nil
            if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
            activeScreenChatID = nil
            chatStore.clearNotice()
            let answer: String
            if drawing == .clear {
                targetHighlight.hide()
                answer = "Drawings cleared."
            } else if drawing == .undo {
                answer = targetHighlight.undoDrawing() ? "Last drawing removed." : "There are no drawings to undo."
            } else if let shape = drawing.shape,
                      targetHighlight.draw(shape, at: capturePoint, tone: DoodleTone.requested(in: question), request: question) {
                answer = "Drew a \(shape.rawValue) by your pointer. Say ‘undo drawing’ to remove it, or press Escape to clear the canvas."
            } else {
                answer = "I couldn't find a display at your pointer. Move the pointer onto the screen and try again."
            }
            updateEscapeCapture()
            chatStore.recordExchange(userText: question, assistantText: answer, in: originatingChat)
            speakLocalAnswerIfNeeded(answer)
            if !inChat {
                interaction.transition(to: .answer(answer))
                interaction.setActions()
                overlay.showNearCursor(avoiding: targetHighlight.visibleBounds)
            }
            return
        }
        if taskWindow == nil, ScreenSketch.isRequested(question) {
            drawScreenSketch(question, at: capturePoint, inChat: inChat)
            return
        }
        let pinnedInstructions = chatStore.selectedConversation?.messages.filter {
            $0.role == .user && $0.pinnedForContext == true
        }.suffix(4).map(\.text) ?? []
        let activity = taskWindow.map { "Looking at \($0.appName)…" } ?? "Looking at your screen…"
        let chatConversationID = inChat ? chatStore.beginScreenQuestion(question, activity: activity) : nil
        if inChat, chatConversationID == nil { return }
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        let screenBackendReady = LocalMode.isOn || AccountSession.shared.email != nil
        #else
        let screenBackendReady = AccountSession.shared.email != nil
        #endif
        guard screenBackendReady else {
            shouldSpeakNextAnswer = false
            if let chatConversationID {
                chatStore.failScreenQuestion(WorkerError.signInRequired, in: chatConversationID)
            } else {
                interaction.fail(WorkerError.signInRequired)
                overlay.showNearCursor()
            }
            return
        }
        guard captureTask != nil || PermissionService.requestScreenRecording() else {
            shouldSpeakNextAnswer = false
            if let chatConversationID {
                chatStore.failScreenQuestion(ScreenCaptureServiceError.permissionRequired, in: chatConversationID)
            } else {
                interaction.fail(ScreenCaptureServiceError.permissionRequired)
                overlay.showNearCursor()
            }
            return
        }
        playThinkingCueIfSpoken()
        screenQuestionTask?.cancel()
        if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
        activeScreenChatID = chatConversationID
        let generation = UUID()
        screenQuestionGeneration = generation
        // A spoken question keeps its "answer out loud" until its own answer
        // arrives, even if something else touched the shared flag meanwhile.
        let speakThisAnswer = shouldSpeakNextAnswer
        Diagnostics.log("screen_question", ["kind": "\(kind)", "speak": speakThisAnswer, "inChat": inChat])
        if !inChat {
            interaction.transition(to: .working(
                taskWindow != nil ? activity : (kind == .chartCandle ? "Finding that candle…" :
                    (kind == .findControl ? "Finding the control…" : "Looking at this area…"))
            ))
            overlay.showNearCursor()
            if taskWindow == nil { targetHighlight.showScanning(at: capturePoint) }
        }
        screenQuestionTask = Task {
            defer {
                if screenQuestionGeneration == generation {
                    screenQuestionTask = nil
                    activeScreenChatID = nil
                }
            }
            do {
                screenLatency.clear()
                screenLatency.begin("capture")
                let capture: ScreenCaptureResult
                if let chartWindow {
                    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
                    guard !ScreenApps.isNeverSwitch(chartWindow.appName),
                          let bounds = chartWindow.bounds() else { throw ScreenTaskGuideError.changedWindow }
                    let raw = try await screenCapture.captureTaskWindow(chartWindow)
                    let safe = try await LiveCapturePrivacy.protect(raw.image, window: chartWindow, bounds: bounds)
                    capture = ScreenCaptureResult(image: safe, descriptor: raw.descriptor)
                    #else
                    capture = try await screenCapture.captureTaskWindow(chartWindow)
                    #endif
                } else if let taskWindow {
                    try await taskWindow.focus()
                    if inChat {
                        chatPanel.hide()
                        interaction.transition(to: .working(activity))
                        interaction.setActions(cancel: true)
                        overlay.showNearCursor()
                    }
                    capture = try await screenCapture.captureTaskWindow(taskWindow)
                } else if let captureTask { capture = try await captureTask.value }
                else if kind == .chartAnalysis || previous != nil || inChat || intentRouter.shouldUseScreenOverview(for: question) {
                    capture = try await screenCapture.captureDisplayOverview(cursor: capturePoint)
                } else {
                    capture = try await screenCapture.captureCursorCrop(cursor: capturePoint)
                }
                try Task.checkCancellation()
                screenLatency.end("capture")
                screenLatency.begin("local_ocr")
                // Charts: read the full-resolution capture accurately so the
                // tiny price-scale numbers can be mapped to screen positions.
                let observations: [OCRObservation]
                // Charts and "where is X": read the full-resolution capture
                // accurately, so small labels (desktop icon names, price
                // scales) are found and marks land on the exact text.
                if kind == .chartAnalysis || kind == .findControl || kind == .howTo || kind == .general {
                    observations = try await ocr.recognizeText(in: capture.fullResolution ?? capture.image, accurate: true)
                } else {
                    observations = kind.needsOCR ? try await ocr.recognizeText(in: capture.image) : []
                }
                screenLatency.end("local_ocr")
                let request = VisionGroundingRequest(
                    question: question,
                    image: capture.image,
                    ocr: observations,
                    descriptor: capture.descriptor,
                    pointerInImage: inChat || taskWindow != nil ? nil : CoordinateMapper.normalizedPoint(
                        for: capturePoint,
                        descriptor: capture.descriptor
                    ),
                    kind: kind, pinnedInstructions: pinnedInstructions, priorGuide: previousGuideContext ?? previous.map {
                        "Goal: " + screenGoal + "\nEarlier guidance: " + String($0.text.prefix(800))
                    }
                )
                screenLatency.begin("vision_grounding")
                let visionStarted = Date()
                var screenReport: ScreenHandOverReport?
                // Diagrams and formulas go to the deep model; words, text and
                // interface questions stay on the fast one. Decided on this Mac.
                let diagramDeep = kind == .general
                    && ClaudeAPI.preference != .haiku
                    && (ToolGate.deepTasksLeft ?? 1) > 0
                    && ScreenComplexity.needsDeep(question: question, ocr: observations)
                if diagramDeep { usageMeter.recordDeepTask() }
                Diagnostics.log("screen_tier", ["kind": "\(kind)", "deep": diagramDeep])
                let answer = try await makeGroundingCoordinator(for: kind, question: question, deep: diagramDeep,
                                                                onReport: { screenReport = $0 }).ground(request)
                if ToolGateLog.shared.isRecording, let screenReport {
                    // Developer log: route, tier and why it was handed over (no user text).
                    let elapsed = Int(Date().timeIntervalSince(visionStarted) * 1000)
                    ToolGateLog.shared.record(ToolGateLog.Entry(
                        date: Date(), gateOn: ToolGate.isEnabled, language: ToolGate.detectLanguage(question).code,
                        route: "screen", tier: screenReport.tier, firstWordMilliseconds: elapsed,
                        totalMilliseconds: elapsed, handOver: screenReport.handOver ?? "—"))
                }
                try Task.checkCancellation()
                guard screenQuestionGeneration == generation else { return }
                ProductAnalytics.shared.track(.screenHelpCompleted)
                screenLatency.end("vision_grounding")
                screenLatency.appendCompletedSample(to: URL(fileURLWithPath: "/tmp/bibbles-screen-guidance-latency.jsonl"))
                if let taskWindow {
                    showScreenTaskGuide(answer, window: taskWindow, descriptor: capture.descriptor, generation: generation,
                                        question: question, goal: screenGoal, chatID: chatConversationID,
                                        originatingChat: originatingChat)
                    return
                }
                if let lesson = answer.visualExplanation, answer.walkthrough.count < 2 {
                    targetHighlight.hide()
                    overlay.hide()
                    shouldSpeakNextAnswer = false
                    voiceReply.stop()
                    if let chatConversationID {
                        chatStore.completeScreenQuestion(lesson.transcript, in: chatConversationID, goal: screenGoal)
                    } else {
                        chatStore.recordExchange(userText: question, assistantText: lesson.transcript, in: originatingChat, screenGoal: screenGoal)
                    }
                    interaction.rememberAnswer(lesson.transcript)
                    visualExplanation.show(lesson, provenance: "AI visual explanation")
                    return
                }
                var doodles: [DoodleMark] = []
                let displayUnchanged = sceneIsCurrent(capture.descriptor, maximumAge: Self.markMaximumAge)
                    && (chartWindow?.matches(capture.descriptor) ?? true)
                if displayUnchanged, answer.confidence >= 0.6 {
                    let tones: [DoodleTone] = [.violet, .teal, .amber, .coral]
                    doodles = answer.annotations.enumerated().compactMap { index, annotation in
                        guard annotation.isRenderable,
                              let rect = try? CoordinateMapper.globalQuartzRect(for: annotation.target, descriptor: capture.descriptor, maximumAge: Self.markMaximumAge) else { return nil }
                        return DoodleMark(shape: annotation.shape, rect: rect,
                                          from: index == 0 && !inChat ? capturePoint : nil,
                                          tone: tones[index % tones.count], label: annotation.label, step: annotation.step, dotted: kind == .chartCandle)
                    }
                    if doodles.isEmpty, let target = answer.target,
                       target.width <= 0.4, target.height <= 0.4,
                       let rect = try? CoordinateMapper.globalQuartzRect(for: target, descriptor: capture.descriptor, maximumAge: Self.markMaximumAge) {
                        let normalized = question.lowercased()
                        let shape: DoodleShape = normalized.contains("circle") ? .circle :
                            (normalized.contains("underline") ? .underline : .rectangle)
                        doodles = [DoodleMark(shape: shape, rect: rect, from: inChat ? nil : capturePoint, dotted: kind == .chartCandle)]
                    }
                }
                // No verified target means no mark; nearby text alone is not
                // evidence that it is the object the user asked about.
                var drawingNote: String? = displayUnchanged ? nil : "The screen changed or the capture expired. Ask again to point to the current target."
                if kind == .chartAnalysis {
                    if !displayUnchanged {
                        drawingNote = "Lines not drawn: the display changed while Bibbles was thinking. Ask again to draw them."
                    } else if answer.priceLevels.isEmpty {
                        drawingNote = "Lines not drawn: Bibbles couldn't place these levels on the chart. Make sure the price scale on the right is visible, then ask again."
                    }
                }
                if displayUnchanged, !answer.priceLevels.isEmpty {
                    // Support/resistance: full-width horizontal lines placed from
                    // the chart's own price scale (green support, red resistance).
                    doodles = answer.priceLevels.compactMap { level in
                        let band = NormalizedRect(x: level.xStart, y: max(0.001, level.y - 0.002),
                                                  width: max(0.05, level.xEnd - level.xStart), height: 0.004)
                        // Chart answers take a while to write; the lines come from the
                        // price scale, so they stay valid well beyond the usual limit.
                        guard let rect = try? CoordinateMapper.globalQuartzRect(for: band, descriptor: capture.descriptor, maximumAge: 90)
                        else { return nil }
                        return DoodleMark(shape: .line, rect: rect, tone: level.kind == .support ? .teal : .coral,
                                          label: level.label, dotted: true)
                    }
                }
                if kind == .chartAnalysis, drawingNote == nil, doodles.isEmpty {
                    drawingNote = "Lines not drawn: the chart moved off-screen or changed. Ask again to draw them."
                }
                let shownAnswer = drawingNote.map { answer.answer + "\n\n(" + $0 + ")" } ?? answer.answer
                if kind == .howTo, !answer.guideSteps.isEmpty {
                    // Step-by-step guide: a numbered panel, with an arrow on each
                    // step's control while it's visible on the captured screen.
                    let tones: [DoodleTone] = [.violet, .teal, .amber, .coral]
                    let stepMarks: [DoodleMark?] = answer.guideSteps.enumerated().map { index, step in
                        guard displayUnchanged, let target = step.target,
                              let rect = try? CoordinateMapper.globalQuartzRect(for: target, descriptor: capture.descriptor,
                                                                                 maximumAge: Self.markMaximumAge) else { return nil }
                        return DoodleMark(shape: .arrow, rect: rect, from: index == 0 && !inChat ? capturePoint : nil,
                                          tone: tones[index % tones.count], label: step.title, step: index + 1)
                    }
                    let lessonSteps = answer.guideSteps.enumerated().map { index, step in
                        VisualExplanationStep(
                            title: step.title,
                            explanation: (step.explanation.isEmpty ? step.title : step.explanation)
                                + (stepMarks[index] == nil && index > 0
                                    ? "\n\nDo the previous step, then tap “Next screen” so Bibbles can point to this one."
                                    : ""),
                            strokes: [], labels: [])
                    }
                    let lesson = VisualExplanation(title: "Step-by-step guide", steps: lessonSteps)
                    if let chatConversationID { chatStore.completeScreenQuestion(answer.answer, in: chatConversationID, goal: screenGoal) }
                    else { chatStore.recordExchange(userText: question, assistantText: answer.answer, in: originatingChat, screenGoal: screenGoal) }
                    interaction.rememberAnswer(answer.answer)
                    speakLocalAnswerIfNeeded(answer.guideSteps.first.map { "Step 1: " + $0.explanation } ?? answer.answer)
                    overlay.hide()
                    targetHighlight.hide()
                    let stepTitles = answer.guideSteps.map(\.title)
                    visualExplanation.show(lesson, provenance: "Current screen",
                        avoiding: stepMarks.compactMap { $0 }.first?.rect,
                        onStep: { [weak self] index in
                            guard let self else { return false }
                            guard stepMarks.indices.contains(index), let mark = stepMarks[index] else {
                                self.targetHighlight.hide()
                                return true // this step's control isn't on the captured screen
                            }
                            guard self.screenQuestionGeneration == generation,
                                  self.sceneIsCurrent(capture.descriptor, maximumAge: Self.markMaximumAge) else {
                                self.targetHighlight.hide()
                                return false
                            }
                            self.targetHighlight.showGuidance([mark], durationNanoseconds: 30_000_000_000)
                            return true
                        }, onRefresh: { [weak self] in
                            guard let self, self.chatStore.selectedID == originatingChat else { return }
                            // Continue from where the user is now, on the new screen.
                            let reached = self.visualExplanation.player.index
                            let done = stepTitles.prefix(reached).enumerated()
                                .map { "\($0.offset + 1). \($0.element)" }.joined(separator: "; ")
                            self.visualExplanation.hide()
                            self.targetHighlight.hide()
                            self.understandScreen(
                                question: screenGoal + " (Previously shown steps: \(done). Guide me from what is visible now.)", inChat: inChat,
                                cursor: capturePoint)
                        }, refreshTitle: "Next screen")
                    return
                }
                // Tutor-style explanation: draw each part as it is explained.
                if speakThisAnswer, voiceRepliesEnabled, !shouldSpeakNextAnswer { shouldSpeakNextAnswer = true }
                let scrolledSinceCapture = hotkeys.lastScrollAt > capture.descriptor.capturedAt
                Diagnostics.log("screen_answer", [
                    "kind": "\(kind)", "walkthroughSteps": answer.walkthrough.count,
                    "stepsWithMarks": answer.walkthrough.filter { $0.mark != nil }.count,
                    "annotations": answer.annotations.count, "lesson": answer.visualExplanation != nil,
                    "seconds": Int(Date().timeIntervalSince(capture.descriptor.capturedAt)),
                    "displayUnchanged": displayUnchanged, "scrolled": scrolledSinceCapture,
                    "inChat": inChat, "speak": shouldSpeakNextAnswer, "model": answer.model])
                if kind == .general, displayUnchanged, !scrolledSinceCapture, answer.walkthrough.count >= 2,
                   runWalkthrough(answer, capture: capture, question: question, chatConversationID: chatConversationID, originatingChat: originatingChat, screenGoal: screenGoal) {
                    return
                }
                // Not on screen: for files and folders, look on the Mac instead.
                let opening = answer.answer.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                let notOnScreen = opening.hasPrefix("not on screen") || opening.hasPrefix("no,")
                    || opening.hasPrefix("no.") || opening.hasPrefix("no ")
                if kind == .findControl, doodles.isEmpty, notOnScreen, !inChat,
                   IntentRouter.isLocateRequest(question), IntentRouter.mentionsFileItem(question) {
                    targetHighlight.hide()
                    performFileAction("Find this file or folder on my Mac: " + question,
                                      lead: "It's not on your screen, so I searched your Mac.",
                                      allowedTools: ["find_files"])
                    return
                }
                // One item: a simple answer with an arrow. Several: a step panel.
                if kind == .findControl, doodles.count > 1 {
                    let steps = doodles.enumerated().map { index, mark in
                        VisualExplanationStep(title: mark.label ?? "Visible control \(index + 1)",
                            explanation: index == 0 ? String(answer.answer.prefix(800)) : "This is another relevant control in the captured screen. Refresh after changing the screen to locate the next step.",
                            strokes: [], labels: [])
                    }
                    let lesson = VisualExplanation(title: "Follow the screen", steps: steps)
                    if let chatConversationID { chatStore.completeScreenQuestion(answer.answer, in: chatConversationID, goal: screenGoal) }
                    else { chatStore.recordExchange(userText: question, assistantText: answer.answer, in: originatingChat, screenGoal: screenGoal) }
                    interaction.rememberAnswer(answer.answer)
                    speakLocalAnswerIfNeeded(answer.answer)
                    overlay.hide()
                    let marks = doodles
                    visualExplanation.show(lesson, provenance: "Current screen · refresh after each action", avoiding: marks.first?.rect,
                        onStep: { [weak self] index in
                            guard let self else { return false }
                            let age = Date().timeIntervalSince(capture.descriptor.capturedAt)
                            let layoutMatches = self.sceneIsCurrent(capture.descriptor, maximumAge: Self.markMaximumAge)
                            guard self.screenQuestionGeneration == generation, age >= 0, age < Self.markMaximumAge, layoutMatches, marks.indices.contains(index) else {
                                self.targetHighlight.hide()
                                return false
                            }
                            self.targetHighlight.showGuidance([marks[index]], durationNanoseconds: UInt64(max(3, Self.markMaximumAge - age) * 1_000_000_000))
                            return true
                        }, onRefresh: { [weak self] in
                            guard let self, self.chatStore.selectedID == originatingChat else { return }
                            self.visualExplanation.hide()
                            self.targetHighlight.hide()
                            self.understandScreen(question: question, inChat: inChat, cursor: capturePoint)
                        })
                    return
                }
                if doodles.isEmpty { targetHighlight.hide() }
                else {
                    targetHighlight.showGuidance(doodles, durationNanoseconds: answer.priceLevels.isEmpty
                        ? 12_000_000_000 : 45_000_000_000)
                    if kind == .findControl { targetHighlight.trackSingleControl() }
                }
                #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
                if CommandLine.arguments.contains("--drawing-smoke") && CommandLine.arguments.contains("--agent-chart-fixture") {
                    Diagnostics.log("chartProbe", ["marks": doodles.count, "current": displayUnchanged,
                        "axis": PriceAxis.detect(in: observations) != nil,
                        "support": answer.priceLevels.contains { $0.kind == .support && $0.price == 98 },
                        "resistance": answer.priceLevels.contains { $0.kind == .resistance && $0.price == 102 }])
                    return
                }
                #endif
                if let chatConversationID {
                    // Asked by voice with the chat open: still answer out loud,
                    // and never leave the "speak" flag for a later answer.
                    speakLocalAnswerIfNeeded(answer.answer)
                    interaction.rememberAnswer(answer.answer)
                    chatStore.completeScreenQuestion(shownAnswer, in: chatConversationID, goal: screenGoal)
                } else {
                    speakLocalAnswerIfNeeded(answer.answer)
                    chatStore.recordExchange(userText: question, assistantText: answer.answer, in: originatingChat, screenGoal: screenGoal)
                    interaction.transition(to: .answer(shownAnswer))
                    interaction.modelLabel = ClaudeAPI.answeredByLabel() ?? ClaudeAPI.taskLabel(for: answer.model)
                    overlay.showNearCursor(avoiding: targetHighlight.visibleBounds)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if CommandLine.arguments.contains("--agent-chart-fixture") {
                    Diagnostics.log("chartProbe", ["failure": String(describing: type(of: error))])
                }
                shouldSpeakNextAnswer = false
                targetHighlight.hide()
                if let chatConversationID {
                    chatStore.failScreenQuestion(error, in: chatConversationID)
                    if taskWindow != nil, !chatPanel.isVisible {
                        interaction.fail(error, operation: .screen)
                        interaction.setActions()
                        overlay.showNearCursor()
                    }
                } else {
                    interaction.fail(error)
                    overlay.showNearCursor()
                }
            }
        }
    }

    private func showScreenTaskGuide(_ answer: GroundedAnswer, window: ScreenTaskWindow,
                                     descriptor: CaptureDescriptor, generation: UUID, question: String, goal: String,
                                     chatID: UUID?, originatingChat: UUID?) {
        let presentation = ScreenTaskGuidePresentation(answer: answer)
        let text = answer.answer.isEmpty ? presentation.lesson.transcript : answer.answer
        if let chatID { chatStore.completeScreenQuestion(text, in: chatID, goal: goal, windowScopedGuide: true) }
        else { chatStore.recordExchange(userText: question, assistantText: text, in: originatingChat, screenGoal: goal, windowScopedGuide: true) }
        if let expectedChat = chatID ?? originatingChat, chatStore.selectedID != expectedChat { return }
        interaction.rememberAnswer(text)
        speakLocalAnswerIfNeeded(presentation.lesson.steps.first?.explanation ?? text)
        overlay.hide()
        targetHighlight.hide()
        let targets = presentation.targets.map { target in
            target.flatMap { try? CoordinateMapper.globalQuartzRect(for: $0, descriptor: descriptor, maximumAge: Self.markMaximumAge) }
        }
        let owner = chatStore.ownerID
        let conversation = chatStore.selectedID
        visualExplanation.show(presentation.lesson, provenance: window.appName,
            avoiding: targets.compactMap { $0 }.first,
            onStep: { [weak self] index in
                guard let self else { return false }
                self.targetHighlight.hide()
                guard self.screenQuestionGeneration == generation,
                      self.sceneIsCurrent(descriptor, maximumAge: Self.markMaximumAge),
                      window.matches(descriptor) else { return false }
                guard targets.indices.contains(index), let rect = targets[index] else { return true }
                let isCurrent: () -> Bool = { [weak self] in
                    guard let self else { return false }
                    return self.screenQuestionGeneration == generation && self.visualExplanation.isVisible
                        && self.sceneIsCurrent(descriptor, maximumAge: Self.markMaximumAge)
                        && !self.visualExplanation.frame.intersects(rect)
                        && window.matches(descriptor, visibleTarget: rect)
                }
                guard isCurrent() else { return false }
                self.targetHighlight.showGuidance([DoodleMark(shape: .arrow, rect: rect)],
                    durationNanoseconds: 30_000_000_000, whileVisible: isCurrent)
                return true
            }, onRefresh: { [weak self] in
                guard let self, self.chatStore.ownerID == owner, self.chatStore.selectedID == conversation,
                      self.screenQuestionGeneration == generation else { return }
                let context = presentation.continuationContext(goal: goal, viewedStep: self.visualExplanation.player.index)
                self.visualExplanation.hide()
                self.targetHighlight.hide()
                self.usageMeter.recordAsk()
                self.understandScreen(question: "Show me the next step on screen", inChat: chatID != nil,
                                      taskWindow: window, taskGoal: goal, previousGuideContext: context)
            }, refreshTitle: "Next screen")
    }

    #if !BIBBLES_DISTRIBUTION
    private func runAcousticSelfTest() async {
        selfTestRunning = true
        let phrases = [
            "Explain why this React component is re-rendering.",
            "Ye pointer wrong coordinate par kyun render ho raha hai?",
            "Is WebSocket connection ko persistent rakho.",
            "ScreenCaptureKit crop ka backing scale factor check karo.",
            "Push to talk release ke baad transcript latency measure karo."
        ]

        for phrase in phrases {
            latency.clear()
            transcriptVisibleThisTurn = false
            latency.begin("shortcut_to_overlay")
            interaction.transition(to: .listening)
            overlay.showNearCursor()
            latency.end("shortcut_to_overlay")
            guard await speech.begin(mode: .command) else { break }

            do {
                try await speakForSelfTest(phrase)
                try? await Task.sleep(nanoseconds: 250_000_000)
                beginReleaseLatency()
                await withCheckedContinuation { continuation in
                    selfTestContinuation = continuation
                    Task { await speech.finish() }
                }
            } catch {
                try? error.localizedDescription.write(
                    toFile: "/tmp/bibbles-selftest-error.txt",
                    atomically: true,
                    encoding: .utf8
                )
                break
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }

        selfTestRunning = false
        await speech.shutdown()
        NSApp.terminate(nil)
    }

    private func runScreenSelfTest() async {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            try? "Screen Recording permission was not granted.".write(
                toFile: "/tmp/bibbles-screen-selftest-error.txt",
                atomically: true,
                encoding: .utf8
            )
            NSApp.terminate(nil)
            return
        }

        let startedAt = ContinuousClock.now
        do {
            let capture = try await screenCapture.captureCursorCrop()
            let observations = try await ocr.recognizeText(in: capture.image)
            let elapsed = startedAt.duration(to: .now).components
            let milliseconds = Double(elapsed.seconds) * 1_000
                + Double(elapsed.attoseconds) / 1_000_000_000_000_000
            let payload: [String: Any] = [
                "width": capture.image.width,
                "height": capture.image.height,
                "ocrRegionCount": observations.count,
                "captureAndOCRMilliseconds": milliseconds,
                "displayID": capture.descriptor.displayID
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                try? data.write(to: URL(fileURLWithPath: "/tmp/bibbles-screen-selftest.json"), options: .atomic)
            }
        } catch {
            try? error.localizedDescription.write(
                toFile: "/tmp/bibbles-screen-selftest-error.txt",
                atomically: true,
                encoding: .utf8
            )
        }
        NSApp.terminate(nil)
    }

    private func runVisionSelfTest() async {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            try? "Screen Recording permission was not granted.".write(
                toFile: "/tmp/bibbles-vision-selftest-error.txt",
                atomically: true,
                encoding: .utf8
            )
            NSApp.terminate(nil)
            return
        }

        let startedAt = ContinuousClock.now
        do {
            let capture = try await screenCapture.captureCursorCrop()
            let observations = try await ocr.recognizeText(in: capture.image)
            let ocrAt = ContinuousClock.now
            let answer = try await makeGroundingCoordinator().ground(VisionGroundingRequest(
                question: "Identify the most relevant visible UI target near the cursor. If there is one, return its location.",
                image: capture.image,
                ocr: observations,
                descriptor: capture.descriptor
            ))
            let completedAt = ContinuousClock.now
            let targetIsSafe: Bool
            if let target = answer.target {
                _ = try CoordinateMapper.globalQuartzRect(
                    for: target,
                    descriptor: capture.descriptor,
                    now: Date(),
                    maximumAge: 10
                )
                targetIsSafe = true
            } else {
                targetIsSafe = false
            }
            let payload: [String: Any] = [
                "captureAndOCRMilliseconds": milliseconds(startedAt.duration(to: ocrAt)),
                "groundingMilliseconds": milliseconds(ocrAt.duration(to: completedAt)),
                "totalMilliseconds": milliseconds(startedAt.duration(to: completedAt)),
                "ocrRegionCount": observations.count,
                "model": answer.model,
                "confidence": answer.confidence,
                "targetReturned": answer.target != nil,
                "targetMappedSafely": targetIsSafe,
                "imagePersisted": false
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: "/tmp/bibbles-vision-selftest.json"), options: .atomic)
        } catch {
            try? error.localizedDescription.write(
                toFile: "/tmp/bibbles-vision-selftest-error.txt",
                atomically: true,
                encoding: .utf8
            )
        }
        NSApp.terminate(nil)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
    #endif

    private func beginReleaseLatency() {
        latency.begin("ptt_release_to_first_update")
        if transcriptVisibleThisTurn {
            latency.end("ptt_release_to_first_update")
        }
        latency.begin("ptt_release_to_final")
    }

    #if !BIBBLES_DISTRIBUTION
    /// The self-test speaks through the same voice too, so Bibbles never uses the
    /// Mac's built-in voice.
    private func speakForSelfTest(_ phrase: String) async throws {
        if case .failure(let error) = await voiceReply.speakAndWait(phrase) { throw error }
    }
    #endif

    private func scheduleDismissal(afterNanoseconds: UInt64 = 2_500_000_000) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: afterNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.overlay.hide()
            self.interaction.cancel()
        }
    }

    private func recordSuccessfulDictation(_ output: String) {
        let seconds = dictationSpokenSeconds
            ?? dictationBeganAt.map { Date().timeIntervalSince($0) }
            ?? 0
        ProductAnalytics.shared.track(.dictationCompleted)
        usageMetrics.recordDictation(characterCount: output.count, spokenSeconds: seconds)
        dictationBeganAt = nil
        dictationSpokenSeconds = nil
    }

    private func dismissPanels() {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        agentPanel.entry.listening = false
        agentPanel.hideCard()
        stopMigratedAgents()
        #endif
        desktopActionMarker.hide()
        pointedButton.dismiss()
        stopWalkthrough()
        cancelContextPreparation()
        circleFocus.cancel()
        focusCaptureTask?.cancel()
        focusCaptureTask = nil
        focusPoint = nil
        firstRunTutorial.hide()
        pendingWriteTarget = nil
        pendingEdit = nil
        stopCommand()
        formFillTask?.cancel()
        formFillTask = nil
        speechTurnIsActive = false
        voiceReply.stop()
        shouldSpeakNextAnswer = false
        voiceMeter.end()
        dismissTask?.cancel()
        screenQuestionTask?.cancel()
        screenQuestionTask = nil
        screenQuestionGeneration = UUID()
        chatStore.cancel(showStatus: false)
        if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
        activeScreenChatID = nil
        speechStartTask?.cancel()
        speechStartTask = nil
        reopenChatWhenNearNotch = chatPanel.isVisible
        hotkeys.suppressNotchUntilExit()
        notchPill.suppressHoverUntilExit()
        taskHistory.hide()
        chatPanel.hide()
        composer.hide()
        visualExplanation.hide()
        overlay.hide()
        targetHighlight.hide()
        liveDictationSession?.cancel()
        liveDictationSession = nil
        activeSpeechMode = .command
        dictationBeganAt = nil
        dictationSpokenSeconds = nil
        pointedLocation = nil
        Task { await speech.shutdown() }
        interaction.cancel()
    }

    private func updateEscapeCapture() {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        #if BIBBLES_WEBRTC
        let liveActive = agentPanel.entry.realtime.active
        #else
        let liveActive = false
        #endif
        let migratedAgentActive = liveActive || activeScreenAgent?.isActive == true || agentPanel.isVisible
            || agentIsland.isVisible || agentHistoryID != nil
        #else
        let migratedAgentActive = false
        #endif
        hotkeys.setEscapeCaptureEnabled(migratedAgentActive || desktopAgentTask != nil || targetHighlight.canUndoDrawing || pointedButton.isVisible || overlay.isVisible || chatPanel.isVisible || composer.isVisible
            || visualExplanation.isVisible || taskHistory.isVisible || firstRunTutorial.isVisible || circleFocus.isActive)
    }

    private func drawScreenSketch(_ question: String, at point: CGPoint, inChat: Bool) {
        screenQuestionTask?.cancel()
        if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
        activeScreenChatID = nil
        let generation = UUID()
        screenQuestionGeneration = generation
        let progress = "Sketching your drawing…"
        let chat = inChat ? chatStore.beginScreenQuestion(question, activity: progress) : nil
        guard !inChat || chat != nil else { return }
        activeScreenChatID = chat
        let owner = chatStore.ownerID
        let screen = NSScreen.screens.first { $0.frame.contains(point) }
        let frame = screen?.visibleFrame
        let conversation = chatStore.selectedID
        if !inChat {
            interaction.transition(to: .working(progress))
            interaction.setActions(cancel: true)
            overlay.showNearCursor()
        }
        screenQuestionTask = Task {
            defer {
                if screenQuestionGeneration == generation {
                    screenQuestionTask = nil
                    activeScreenChatID = nil
                }
            }
            do {
                let sketch = try await ScreenSketch.generate(question)
                try Task.checkCancellation()
                guard screenQuestionGeneration == generation, chatStore.ownerID == owner else { return }
                if let chat, chatStore.selectedID != chat {
                    chatStore.cancelScreenQuestion(in: chat)
                    return
                }
                guard let screen, let frame, NSScreen.screens.contains(screen), screen.visibleFrame == frame,
                      targetHighlight.draw(sketch, near: AnnotationGeometry.relativePoint(in: frame, request: question, pointer: point), on: screen, request: question)
                else { throw ScreenSketch.SketchError.displayChanged }
                let answer = "Drew it on your screen. Say “undo drawing” to remove it."
                if let chat { chatStore.completeScreenQuestion(answer, in: chat) }
                else {
                    chatStore.recordExchange(userText: question, assistantText: answer, in: conversation)
                    interaction.transition(to: .answer(answer))
                    interaction.setActions()
                    overlay.showNearCursor(avoiding: targetHighlight.visibleBounds)
                    speakLocalAnswerIfNeeded(answer)
                }
                updateEscapeCapture()
            } catch {
                guard !Task.isCancelled, screenQuestionGeneration == generation, chatStore.ownerID == owner else { return }
                if let chat { chatStore.failScreenQuestion(error, in: chat, operation: .drawing) }
                else { interaction.fail(error, operation: .drawing); interaction.setActions(); overlay.showNearCursor() }
            }
        }
    }

    private func requestVisualExplanation(_ question: String) {
        stopWalkthrough()
        dismissTask?.cancel()
        chatStore.cancel(showStatus: false)
        screenQuestionTask?.cancel()
        if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
        activeScreenChatID = nil
        visualExplanation.hide()
        targetHighlight.hide()
        voiceReply.stop()
        shouldSpeakNextAnswer = false
        pendingVisualQuestion = question
        let generation = UUID()
        screenQuestionGeneration = generation
        interaction.transition(to: .working("Planning a visual explanation…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        screenQuestionTask = Task { [weak self] in
            guard let self else { return }
            defer { if screenQuestionGeneration == generation { screenQuestionTask = nil } }
            do {
                let provider = MessagesVisualExplanationProvider(apiKey: ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey))
                let lesson = try await provider.explain(question)
                try Task.checkCancellation()
                guard screenQuestionGeneration == generation else { return }
                pendingVisualQuestion = nil
                overlay.hide()
                chatStore.recordExchange(userText: question, assistantText: lesson.transcript)
                interaction.rememberAnswer(lesson.transcript)
                visualExplanation.show(lesson, provenance: "AI visual explanation")
            } catch {
                guard !Task.isCancelled, screenQuestionGeneration == generation else { return }
                interaction.fail(error)
                interaction.setActions(retry: true)
                overlay.showNearCursor()
            }
        }
    }

    // MARK: Account isolation

    /// Each Bibbles account has its own chats on this Mac. When someone signs
    /// out, or a different account signs in, everything from the previous
    /// account is stopped and put away before the next one sees anything.
    private func observeAccountChanges() {
        _ = chatStore // load the signed-in account's chats now
        // A spoken question that starts an AI answer says a short "thinking" line.
        sendingObserver = chatStore.$isSending
            .removeDuplicates()
            .filter { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.playThinkingCueIfSpoken() }
        if voiceRepliesEnabled { voiceReply.prepareThinkingCues() }
        accountObserver = AccountSession.shared.$userID
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] userID in self?.accountChanged(to: userID) }
    }

    private func accountChanged(to userID: String?) {
        let previous = chatStore.ownerID
        guard userID?.lowercased() != previous else { return }
        // Stop anything in flight and close panels showing the old account's content.
        dismissPanels()
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        agentPanel.clear()
        AgentRobotController.shared.clear()
        lastScreenAgentReplyID = nil
        agentFileUndoIDs.removeAll()
        AgentUndoRegistry.shared.removeAll()
        #endif
        if CodingFixtureWorkspace.isEnabled { codingFixtureWorkspace.accountDidChange() }
        WorkMemory.shared.clear()
        interaction.forgetLastAnswer()
        let erase = previous.map { AccountSession.shared.deletedUserIDs.contains($0) } ?? false
        // The notch task list and chat window read the store, so they update by themselves.
        chatStore.switchAccount(to: userID, erasingPrevious: erase)
    }

    private func beginContextPreparation() -> UUID {
        cancelContextPreparation()
        return contextPreparationID
    }

    private func isCurrentContextPreparation(_ id: UUID) -> Bool {
        !Task.isCancelled && contextPreparationID == id
    }

    private func cancelContextPreparation() {
        pendingSelectionMark?.cancel()
        pendingSelectionMark = nil
        contextPreparationTask?.cancel()
        contextPreparationTask = nil
        contextPreparationID = UUID()
        chatStore.isRouting = false
    }

    private func cancelCurrentOperation(showStopped: Bool = true) {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        stopMigratedAgents()
        #endif
        desktopActionMarker.hide()
        pointedButton.dismiss()
        let wasChatSending = chatStore.isSending
        stopWalkthrough()
        cancelContextPreparation()
        circleFocus.cancel()
        focusCaptureTask?.cancel()
        focusCaptureTask = nil
        focusPoint = nil
        pendingWriteTarget = nil
        pendingEdit = nil
        let commandOutcome = stopCommand()
        formFillTask?.cancel()
        formFillTask = nil
        voiceReply.stop()
        shouldSpeakNextAnswer = false
        screenQuestionTask?.cancel()
        screenQuestionTask = nil
        if let activeScreenChatID { chatStore.cancelScreenQuestion(in: activeScreenChatID) }
        activeScreenChatID = nil
        targetHighlight.hide()
        chatStore.cancel(showStatus: showStopped)
        guard showStopped else { interaction.cancel(); return }
        interaction.transition(to: .stopped(commandOutcome ?? UserFacingIssue.stopped.message))
        if let partial = chatStore.retainedPartialAnswer { interaction.offerRecoveryText(partial) }
        interaction.setActions(retry: wasChatSending && chatStore.canRetryLast)
        overlay.showNearCursor()
    }

    // MARK: Screen walkthrough

    private func stopWalkthrough() {
        walkthroughID = UUID()
        walkthroughTask?.cancel()
        walkthroughTask = nil
        walkthroughMarks.removeAll()
        walkthroughSays.removeAll()
        walkthroughShownThrough = -1
        targetHighlight.endWalkthrough()
    }

    /// Explains the screen one part at a time: each step's mark is drawn the
    /// moment its sentence is spoken (or shown), earlier marks stay, and the
    /// last step usually covers the whole thing. Returns false when no step
    /// could be placed on the screen (the ordinary answer is used instead).
    private func runWalkthrough(_ answer: GroundedAnswer, capture: ScreenCaptureResult, question: String,
                                chatConversationID: UUID?, originatingChat: UUID?, screenGoal: String) -> Bool {
        let tones: [DoodleTone] = [.violet, .teal, .amber, .coral]
        let descriptor = capture.descriptor
        func point(_ p: CGPoint) -> CGPoint? {
            let side: CGFloat = 0.0005
            let box = NormalizedRect(x: min(max(p.x - side / 2, 0), 1 - side), y: min(max(p.y - side / 2, 0), 1 - side),
                                     width: side, height: side)
            guard let rect = try? CoordinateMapper.globalQuartzRect(for: box, descriptor: descriptor, maximumAge: Self.walkthroughMarkAge)
            else { return nil }
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        let marks: [DoodleMark?] = answer.walkthrough.enumerated().map { index, step in
            guard let mark = step.mark else { return nil }
            let tone = tones[index % tones.count]
            if !mark.points.isEmpty {
                let points = mark.points.compactMap(point)
                guard points.count >= 2 else { return nil }
                let xs = points.map(\.x), ys = points.map(\.y)
                let bounds = CGRect(x: xs.min()!, y: ys.min()!, width: max(xs.max()! - xs.min()!, 1), height: max(ys.max()! - ys.min()!, 1))
                return DoodleMark(shape: .line, rect: bounds, tone: tone, label: mark.label, step: index + 1, points: points)
            }
            guard let target = mark.target,
                  let rect = try? CoordinateMapper.globalQuartzRect(for: target, descriptor: descriptor, maximumAge: Self.walkthroughMarkAge)
            else { return nil }
            return DoodleMark(shape: mark.shape, rect: rect, tone: tone, label: mark.label, step: index + 1)
        }
        Diagnostics.log("walkthrough", ["event": "start", "steps": marks.count, "placed": marks.compactMap { $0 }.count])
        guard marks.contains(where: { $0 != nil }) else { return false }

        let text = answer.answer
        interaction.rememberAnswer(text)
        if let chatConversationID {
            chatStore.completeScreenQuestion(text, in: chatConversationID, goal: screenGoal)
        } else {
            chatStore.recordExchange(userText: question, assistantText: text, in: originatingChat, screenGoal: screenGoal)
            interaction.transition(to: .answer(text))
            interaction.modelLabel = ClaudeAPI.answeredByLabel() ?? ClaudeAPI.taskLabel(for: answer.model)
            let all = marks.compactMap { $0?.rect }.reduce(CGRect.null) { $0.union($1) }
            overlay.showNearCursor(avoiding: all.isNull ? nil : all.insetBy(dx: -24, dy: -24))
        }

        stopWalkthrough()
        let id = UUID()
        walkthroughID = id
        walkthroughMarks = marks
        walkthroughSays = answer.walkthrough.map(\.say)
        walkthroughShownThrough = -1
        let count = marks.count
        let speaking = shouldSpeakNextAnswer
        if speaking {
            shouldSpeakNextAnswer = false
            voiceReply.speakSteps(walkthroughSays) { [weak self] index in self?.showWalkthroughStep(index, id: id) }
        }
        walkthroughTask = Task { @MainActor [weak self] in
            if speaking {
                // Follow the voice; if it stops early (error or no audio),
                // finish the remaining steps on a reading timer.
                while !Task.isCancelled, self?.voiceReply.isActive == true {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            while !Task.isCancelled, let me = self, me.walkthroughID == id, me.walkthroughShownThrough < count - 1 {
                let next = me.walkthroughShownThrough + 1
                me.showWalkthroughStep(next, id: id)
                guard next < count - 1 else { break }
                let words = Double(me.walkthroughSays[next].split(whereSeparator: \.isWhitespace).count)
                try? await Task.sleep(nanoseconds: UInt64(max(2.5, words / 2.8) * 1_000_000_000))
            }
            if let me = self, me.walkthroughID == id { me.walkthroughTask = nil }
        }
        return true
    }

    /// Draws step `index` of the current walkthrough (earlier marks stay).
    private func showWalkthroughStep(_ index: Int, id: UUID) {
        guard walkthroughID == id, index > walkthroughShownThrough, walkthroughMarks.indices.contains(index) else { return }
        walkthroughShownThrough = index
        // Only a step with its own mark changes the drawing.
        guard walkthroughMarks[index] != nil else { return }
        let isLast = index == walkthroughMarks.count - 1
        targetHighlight.showWalkthrough(walkthroughMarks.prefix(index + 1).compactMap { $0 },
                                        durationNanoseconds: isLast ? 20_000_000_000 : 25_000_000_000)
    }

    /// Once per spoken question, while the AI works: "Ok, let me think first",
    /// "Give me a moment" or "Let me look at this properly" (saved files).
    private func playThinkingCueIfSpoken() {
        guard shouldSpeakNextAnswer, voiceRepliesEnabled, !thinkingCuePlayed else { return }
        thinkingCuePlayed = true
        voiceReply.playThinkingCue()
    }

    private func speakLocalAnswerIfNeeded(_ answer: String) {
        guard shouldSpeakNextAnswer else { return }
        shouldSpeakNextAnswer = false
        voiceReply.speak(answer)
    }

    private func toggleVoice(_ answer: String) {
        if voiceReply.isActive {
            shouldSpeakNextAnswer = false
            voiceReply.stop()
        } else {
            // The text is already on screen, so don't hide it while reading.
            voiceReply.speak(answer)
        }
    }

    /// Each task started with the hotkey or the type box gets its own
    /// conversation, so the chat window shows one task per conversation —
    /// matching the notch task history. A quick follow-up ("and the next
    /// one?", "explain more") continues the task before it. Inside the chat
    /// window, messages always continue the open conversation.
    private func beginTaskConversationIfNeeded(for transcript: String) {
        // A follow-up of the last task ("do this again") stays in its chat.
        if let resolved = resolvedFollowUp, resolved == transcript { resolvedFollowUp = nil; return }
        guard !chatPanel.isVisible, !chatStore.isSending, chatStore.activityMessage == nil else { return }
        guard let current = chatStore.selectedConversation, !current.messages.isEmpty else { return }
        let recent = Date().timeIntervalSince(current.updatedAt) < 5 * 60
        if recent && (TaskHistory.isFollowUp(transcript) || TaskFollowUp.isPointer(transcript)
            || (EditRequest.isEdit(transcript) && WorkMemory.shared.latest(preferring: lastExternalApp) != nil)) { return }
        chatStore.createConversation()
    }

    @objc private func openSettings() {
        dismissTask?.cancel()
        taskHistory.hide()
        overlay.hide()
        settingsWindow.show()
    }

    @objc private func toggleNotchHistory() {
        notchHistoryEnabled.toggle()
        if notchHistoryEnabled {
            notchPill.show()
        } else {
            taskHistory.hide()
            notchPill.hide()
        }
        updateMenuBarIcon()
    }

    private func openBibblesFromNotch() {
        notchPill.suppressHoverUntilExit()
        taskHistory.hideImmediately()
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        #if BIBBLES_WEBRTC
        if agentPanel.entry.realtime.active {
            agentPanel.present()
            return
        }
        #endif
        if agentIsland.isVisible { return }
        openAgentCard()
        #else
        openChat()
        #endif
    }

    private func toggleTaskHistoryFromNotch() {
        notchPill.suppressHoverUntilExit()
        if taskHistory.isPinned { taskHistory.hide() }
        else { showTaskHistoryFromNotch(dismissOnPointerExit: false) }
    }

    private func showTaskHistoryFromNotch(dismissOnPointerExit: Bool = true) {
        guard notchHistoryEnabled, notchPill.isVisible else { return }
        if dismissOnPointerExit {
            guard !chatPanel.isVisible, !taskHistory.isVisible, notchPill.isOnActiveSpace else { return }
        }
        guard !CodingFixtureWorkspace.isEnabled || !codingFixtureWorkspace.isNotchComposerVisible else { return }
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        guard !agentIsland.isVisible || !dismissOnPointerExit else { return }
        #endif
        taskHistory.showBelowNotch(anchor: notchPill.frame, dismissOnPointerExit: dismissOnPointerExit)
    }

    private func openCodingComposerFromNotch() {
        guard CodingFixtureWorkspace.isEnabled else { return }
        taskHistory.hideImmediately()
        codingFixtureWorkspace.showNotchComposer(anchor: notchPill.frame)
    }

    @objc private func openCodingWorkspace() {
        guard CodingFixtureWorkspace.isEnabled else { return }
        taskHistory.hideImmediately()
        codingFixtureWorkspace.show()
    }

    #if !BIBBLES_DISTRIBUTION
    @objc private func openDeveloperSettings() {
        guard DeveloperControls.isAvailable else { return }
        settingsWindow.show(section: .developer)
    }
    #endif

    @objc private func toggleVoiceReplies() {
        voiceRepliesEnabled.toggle()
        if !voiceRepliesEnabled {
            shouldSpeakNextAnswer = false
            voiceReply.stop()
        }
    }

    private func retryLastOperation() {
        if let pendingVisualQuestion { requestVisualExplanation(pendingVisualQuestion); return }
        guard chatStore.retryLast() else { return }
        interaction.transition(to: .working("Retrying…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
    }

    private func performRecovery(_ action: UserFacingIssue.Action) {
        // These are explicit user clicks. No paid request or Mac action is
        // automatically replayed after opening settings or signing in.
        switch action {
        case .retry: retryLastOperation()
        case .signIn, .account:
            overlay.hide()
            settingsWindow.show(section: .account)
        case .accessibility: PermissionService.openAccessibilitySettings()
        case .screenRecording: PermissionService.openScreenRecordingSettings()
        case .microphone:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case .permissions:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") { NSWorkspace.shared.open(url) }
        }
    }

    private func useTranscriptAnyway() {
        let transcript = latestPartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return }
        interaction.setActions()
        if lastFailedSpeechMode == .dictation {
            let output = DictationProcessor.process(
                transcript,
                mode: dictationPreferences.mode,
                corrections: correctionStore.corrections
            )
            do {
                try textInserter.insert(output)
                recordSuccessfulDictation(output)
                interaction.transition(to: .transcript(output, isFinal: true))
                scheduleDismissal()
            } catch {
                interaction.fail(error)
            }
        } else {
            interaction.transition(to: .transcript(transcript, isFinal: true))
            dispatch(intentRouter.route(transcript: transcript, mode: .command), transcript: transcript)
        }
        overlay.showNearCursor()
    }

    /// Finds where some text is shown on screen (for apps that don't report
    /// their selection's position): reads the screen and matches its lines.
    private func locateOnScreen(_ text: String, near cursor: CGPoint) async -> CGRect? {
        let wanted = text.lowercased().filter { $0.isLetter || $0.isNumber }
        guard wanted.count >= 6, CGPreflightScreenCaptureAccess(),
              let capture = try? await screenCapture.captureDisplayOverview(cursor: cursor),
              let lines = try? await ocr.recognizeText(in: capture.fullResolution ?? capture.image, accurate: true) else { return nil }
        let matched = lines.filter { line in
            let value = line.text.lowercased().filter { $0.isLetter || $0.isNumber }
            return value.count >= 6 && (wanted.contains(value) || (value.contains(wanted) && wanted.count >= 10))
        }
        guard let first = matched.first else { return nil }
        let union = matched.dropFirst().reduce(CGRect(x: first.normalizedRect.x, y: first.normalizedRect.y,
                                                      width: first.normalizedRect.width, height: first.normalizedRect.height)) {
            $0.union(CGRect(x: $1.normalizedRect.x, y: $1.normalizedRect.y, width: $1.normalizedRect.width, height: $1.normalizedRect.height))
        }
        let box = NormalizedRect(x: union.minX, y: union.minY, width: union.width, height: union.height)
        return try? CoordinateMapper.globalQuartzRect(for: box, descriptor: capture.descriptor, maximumAge: 60)
    }

    /// The OCR text closest to the pointer, if it is really near it.
    nonisolated static func textNearest(_ point: CGPoint, in observations: [OCRObservation]) -> OCRObservation? {
        func gap(_ rect: NormalizedRect) -> CGFloat {
            let dx = max(rect.x - point.x, 0, point.x - (rect.x + rect.width))
            let dy = max(rect.y - point.y, 0, point.y - (rect.y + rect.height))
            return (dx * dx + dy * dy).squareRoot()
        }
        guard let best = observations.min(by: { gap($0.normalizedRect) < gap($1.normalizedRect) }),
              gap(best.normalizedRect) < 0.04 else { return nil }
        return best
    }

    private func focusedContext(for transcript: String) async -> FocusedContextSnapshot? {
        guard intentRouter.shouldUseFocusedText(for: transcript) else { return nil }
        return await focusedContextReader.snapshot()
    }

    @objc private func openChat() {
        dismissTask?.cancel()
        reopenChatWhenNearNotch = false
        taskHistory.hide()
        overlay.hide()
        if !chatPanel.isVisible || NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() {
            chatWindowGuideTarget = Result { try WindowGuideTarget.capture() }
            chatScreenTaskWindow = ScreenTaskWindow.capture()
        }
        desktopActionMarker.activate()
        chatPanel.show()
    }

    @objc private func undoScreenDrawing() {
        targetHighlight.undoDrawing()
    }

    @objc private func clearScreenDrawings() {
        targetHighlight.hide()
    }

    @objc private func showLastAnswer() {
        guard interaction.showAgain() else { return }
        dismissTask?.cancel()
        overlay.showNearCursor()
    }

    // MARK: Tool Gate (developer menu)

    #if !BIBBLES_DISTRIBUTION
    @objc private func toggleToolGateLog() {
        DeveloperControls.shared.setRecordingLog(!ToolGateLog.shared.isRecording)
        showDeveloperNote("\(ToolGateStrings.menuRecordLog): \(ToolGateLog.shared.isRecording ? "On" : "Off")")
    }

    @objc private func copyToolGateLog() {
        let copied = DeveloperControls.shared.copyLog()
        showDeveloperNote(copied ? "\(ToolGateStrings.logCopied) (\(ToolGateLog.shared.entries.count))" : ToolGateStrings.logEmpty)
    }

    @objc private func clearToolGateLog() {
        DeveloperControls.shared.clearLog()
        showDeveloperNote(ToolGateStrings.menuClearLog)
    }

    private func showDeveloperNote(_ text: String) {
        interaction.transition(to: .transcript(text, isFinal: true))
        overlay.showNearCursor()
        scheduleDismissal()
    }
    #endif

    @objc private func copyLastAnswer() {
        guard let answer = interaction.lastAnswer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlainText.clean(answer, forAppBundleID: nil), forType: .string)
    }

    private func closeChatPanel() {
        desktopActionMarker.hide()
        reopenChatWhenNearNotch = true
        hotkeys.suppressNotchUntilExit()
        chatPanel.hide()
    }

    @objc private func openComposer() {
        composerWindowGuideTarget = Result { try WindowGuideTarget.capture() }
        composerScreenTaskWindow = ScreenTaskWindow.capture()
        dismissQuickComposerCards()
        pointedLocation = NSEvent.mouseLocation
        interaction.transition(to: .composing)
        desktopActionMarker.activate()
        composer.showNearCursor()
        if notchHistoryEnabled { notchPill.interactionDidBegin() }
    }

    private func dismissQuickComposerCards() {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        agentPanel.hideCard(keepingLive: true)
        #endif
        chatPanel.hide()
        visualExplanation.hide()
        taskHistory.hideImmediately()
        overlay.hide()
    }

    @objc private func openQuickWebSearch() {
        interaction.transition(to: .composing)
        composer.showNearCursor(searchWeb: true)
        if notchHistoryEnabled { notchPill.interactionDidBegin() }
    }

    @objc private func openAccessibilityPermission() {
        PermissionService.requestAccessibilityPrompt()
        PermissionService.openAccessibilitySettings()
    }

    private func showGettingStartedIfNeeded() {
        guard TutorialLaunchPolicy.shouldPresent() else { return }
        showSetupTutorial()
    }

    @objc private func showSetupTutorial() {
        firstRunTutorial.show()
    }

    @objc private func showGettingStarted() {
        welcomeWindow.show()
    }

    @objc private func showPermissionStatus() {
        let status = PermissionService.snapshot()
        let microphone: String
        switch status.microphone {
        case .authorized: microphone = "Granted"
        case .denied, .restricted: microphone = "Denied"
        case .notDetermined: microphone = "Not requested"
        @unknown default: microphone = "Unknown"
        }
        let alert = NSAlert()
        alert.messageText = "Bibbles permissions"
        alert.informativeText = "Accessibility: \(status.accessibility ? "Granted" : "Not granted")\nMicrophone: \(microphone)\nScreen Recording: \(status.screenRecording ? "Granted" : "Not granted")"
        alert.addButton(withTitle: "OK")
        let needsPermission = !status.accessibility || status.microphone != .authorized || !status.screenRecording
        if needsPermission { alert.addButton(withTitle: "Request Missing Permissions") }
        if alert.runModal() == .alertSecondButtonReturn {
            if !status.accessibility { PermissionService.requestAccessibilityPrompt() }
            if status.microphone != .authorized {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
            if !status.screenRecording { _ = PermissionService.requestScreenRecording() }
        }
    }

    private func trackExternalApps() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            lastExternalApp = front
        }
        #if BIBBLES_DEVELOPER
        resumeObserver = NotificationCenter.default.addObserver(forName: .bibblesResumeAgentTask, object: nil, queue: .main) { [weak self] note in
            let messageID = note.userInfo?["message"] as? UUID
            Task { @MainActor in self?.resumeAgentTask(messageID: messageID) }
        }
        #endif
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in
                if let pid = self?.desktopAgentTargetPID, app.processIdentifier != pid,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                    self?.stopDesktopDemoForTakeover(reason: "You switched away from the demo window.")
                }
                guard app.processIdentifier != ownPID else { return }
                if self?.lastExternalApp?.processIdentifier != app.processIdentifier,
                   self?.desktopAgentTargetPID != app.processIdentifier { self?.desktopSceneChanged() }
                self?.lastExternalApp = app
            }
        }
    }

    /// Creates a folder or renames a file/folder from a spoken request.
    /// Renames are confirmed first; nothing is ever deleted, moved or overwritten.
    private func performFileAction(_ transcript: String, lead: String? = nil, allowedTools: Set<String>? = nil) {
        shouldSpeakNextAnswer = false
        voiceReply.stop()
        let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey) ?? ""
        guard !key.isEmpty || LockScreenCommand.localPlan(for: transcript) != nil || MusicRequest.localPlan(transcript) != nil else {
            interaction.transition(to: .failed("Please sign in to Bibbles first."))
            overlay.showNearCursor()
            return
        }
        stopCommand()
        formFillTask?.cancel()
        guard let replyID = chatStore.recordExchange(userText: transcript, assistantText: "Planning actions…",
                                                       activeCommand: true) else { return }
        commandProgress = CommandProgress(replyID: replyID)
        interaction.transition(to: .working("Planning actions…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        formFillTask = Task { @MainActor [weak self] in
            do {
                let plan = try await CommandAgent.plan(command: transcript, allowedTools: allowedTools)
                try Task.checkCancellation()
                guard let self else { return }
                defer { if !Task.isCancelled { self.commandProgress = nil } }
                var showsDetails = false
                var declined = false
                for (index, call) in plan.calls.enumerated() {
                    try Task.checkCancellation()
                    defer { if !Task.isCancelled { self.commandProgress?.inFlightAction = nil } }
                    let action = CommandAgent.describe(call)
                    let status = "Step \(index + 1) of \(plan.calls.count)"
                    let toolLabel = call.name.replacingOccurrences(of: "_", with: " ")
                    let runStatus = "\(status) · Running \(toolLabel)"
                    let confirm: (String) -> Bool = { summary in
                        guard !Task.isCancelled else { return false }
                        self.commandProgress?.inFlightAction = nil
                        self.showCommandProgress("\(status) · Waiting for approval")
                        let approved = self.confirmAction(summary)
                        guard approved, !Task.isCancelled else { return false }
                        self.commandProgress?.inFlightAction = toolLabel
                        self.showCommandProgress(runStatus)
                        return true
                    }
                    do {
                        if CommandAgent.confirmsResolvedDestination(call) {
                            self.showCommandProgress("\(status) · Preparing \(toolLabel)")
                        } else if CommandAgent.needsConfirmation(call, command: transcript) {
                            guard confirm(action) else { throw CommandApprovalError.declined }
                        } else {
                            self.commandProgress?.inFlightAction = toolLabel
                            self.showCommandProgress(runStatus)
                        }
                        try Task.checkCancellation()
                        let result = try await CommandAgent.run(call, checkpointRename: { checkpoint in
                            try RenameCheckpointStore(accountID: self.chatStore.ownerID).save(checkpoint, id: replyID)
                        }, checkpointEventKit: { checkpoint in
                            try RenameCheckpointStore(accountID: self.chatStore.ownerID).saveEventKit(checkpoint, id: replyID)
                        }, confirm: confirm)
                        try Task.checkCancellation()
                        self.commandProgress?.completed.append(result.message)
                        if call.name == "rename_item" {
                            self.showCommandProgress("Rename verified")
                        } else if call.name == "create_calendar_event" || call.name == "create_reminder" {
                            self.showCommandProgress("Save confirmed")
                        }
                        showsDetails = showsDetails || result.showsDetails
                    } catch is CommandApprovalError {
                        try Task.checkCancellation()
                        self.commandProgress?.completed.append("Cancelled the remaining actions.")
                        declined = true
                        showsDetails = true
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        self.commandProgress?.completed.append(UserFacingIssue.message(for: error))
                        if index + 1 < plan.calls.count {
                            self.commandProgress?.completed.append("Stopped before the remaining actions.")
                        }
                        showsDetails = true
                        break
                    }
                }
                let fallback = plan.text.isEmpty ? "Bibbles can't do that yet." : plan.text
                let messages = self.commandProgress?.completed ?? []
                let message = ([lead].compactMap { $0 } + (plan.calls.isEmpty ? [fallback] : messages)).joined(separator: "\n")
                self.chatStore.updateCommand(replyID, text: message, isActive: false, stopped: declined)
                if showsDetails || plan.calls.count != 1 || lead != nil {
                    self.interaction.transition(to: .answer(message))
                    self.interaction.setActions()
                    self.overlay.showNearCursor()
                } else {
                    self.interaction.transition(to: .transcript(message, isFinal: true))
                    self.overlay.showNearCursor()
                    self.scheduleDismissal(afterNanoseconds: 3_000_000_000)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.commandProgress = nil
                let message = (error as? CommandPlanError)?.localizedDescription ?? UserFacingIssue.message(for: error)
                self.chatStore.updateCommand(replyID, text: message, isActive: false)
                if let error = error as? CommandPlanError {
                    self.interaction.transition(to: .failed(error.localizedDescription))
                } else {
                    self.interaction.fail(error)
                }
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    private func showCommandProgress(_ status: String) {
        guard let commandProgress else { return }
        chatStore.updateCommand(commandProgress.replyID, text: commandProgress.snapshot(status), isActive: true)
        interaction.transition(to: .working(status))
    }

    private func stopCommandFromNotch(_ id: UUID) {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        #if BIBBLES_WEBRTC
        if id == liveStopID || (id == agentHistoryID && agentPanel.entry.realtime.active) {
            stopLiveAndWork()
            return
        }
        #endif
        if id == agentHistoryID {
            stopMigratedAgents()
            updateEscapeCapture()
            return
        }
        #endif
        guard commandProgress?.replyID == id, let outcome = stopCommand() else { return }
        interaction.transition(to: .stopped(outcome))
        interaction.setActions()
        updateEscapeCapture()
    }

    @discardableResult
    private func stopCommand() -> String? {
        guard let commandProgress else { return nil }
        self.commandProgress = nil
        desktopActionMarker.hide()
        clearDesktopDemoRun()
        formFillTask?.cancel()
        var messages = commandProgress.completed
        if let action = commandProgress.inFlightAction {
            messages.append("Stopped while an action was in progress. Check its outcome before trying again.\n\(action)")
        } else {
            messages.append("Stopped.")
        }
        let outcome = messages.joined(separator: "\n")
        chatStore.updateCommand(commandProgress.replyID, text: outcome, isActive: false, stopped: true)
        return outcome
    }

    private func confirmAction(_ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Do this?"
        alert.informativeText = action
        alert.addButton(withTitle: "Do It")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        if let app = lastExternalApp, !app.isTerminated { app.activate(options: []) }
        return confirmed
    }

    /// Fixes the selected text, or the whole focused editor, in place, then
    /// explains every change (where it was and why it was wrong).
    private func fixText(_ transcript: String) {
        usageMeter.recordDeepTask()
        guard let target = lastExternalApp, !target.isTerminated else {
            interaction.transition(to: .failed("Click into the text you want fixed, then ask again."))
            overlay.showNearCursor()
            return
        }
        guard let key = ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey), !key.isEmpty else {
            interaction.transition(to: .failed("Please sign in to Bibbles first."))
            overlay.showNearCursor()
            return
        }
        let appName = target.localizedName ?? "your app"
        interaction.transition(to: .working("Reading your text…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        let cursor = pointedLocation ?? NSEvent.mouseLocation
        stopCommand()
        formFillTask?.cancel()
        formFillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if self.composer.isVisible { self.composer.hide() }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
                    target.activate(options: [])
                    try await Task.sleep(nanoseconds: 450_000_000)
                }
                // Read only what the app shares (the selection, or the editor's
                // text). Sending a whole document, or a screenshot, is asked first.
                var readSource = FixTextReader.readAccessible()
                let wantsScreenshot = ClaudeFixer.wantsScreenshot(for: transcript)
                if readSource?.scope != .selection || wantsScreenshot {
                    guard self.confirmSendingForFix(appName: appName, source: readSource, screenshot: wantsScreenshot) else {
                        self.interaction.transition(to: .transcript("Cancelled. Nothing was sent.", isFinal: true))
                        self.overlay.showNearCursor()
                        self.scheduleDismissal(afterNanoseconds: 2_500_000_000)
                        return
                    }
                    target.activate(options: [])
                    try await Task.sleep(nanoseconds: 450_000_000)
                    if readSource == nil { readSource = await FixTextReader.copyAll() }
                }
                guard let source = readSource else { throw TextFixError.nothingToFix }
                let screenshot = wantsScreenshot
                    ? try? await self.screenCapture.captureDisplayOverview(cursor: cursor).image : nil
                try Task.checkCancellation()
                self.interaction.transition(to: .working("Fixing it…"))
                let (result, model) = try await ClaudeFixer.fix(request: transcript, source: source, screenshot: screenshot,
                                                                appName: appName, apiKey: key)
                try Task.checkCancellation()
                let unchanged = result.fixedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    == source.text.trimmingCharacters(in: .whitespacesAndNewlines)
                var message = result.explanation
                if unchanged {
                    message = result.summary.isEmpty ? "Bibbles didn't find anything to fix." : result.summary
                } else {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
                        target.activate(options: [])
                        try await Task.sleep(nanoseconds: 450_000_000)
                    }
                    if source.scope == .wholeText {
                        FixTextReader.press(0) // select all, so the fixed text replaces it
                        try await Task.sleep(nanoseconds: 120_000_000)
                    }
                    try self.textInserter.paste(result.fixedText)
                    message += "\n\nFixed in \(appName). Press ⌘Z there to undo."
                }
                self.chatStore.recordExchange(userText: transcript, assistantText: message)
                self.interaction.transition(to: .answer(message))
                self.interaction.modelLabel = ClaudeAPI.answeredByLabel() ?? ClaudeAPI.taskLabel(for: model)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.interaction.fail(error)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    /// Says exactly what will go to Claude before a fix sends more than the
    /// user's own selection. "Don't ask again" is remembered.
    private func confirmSendingForFix(appName: String, source: FixSource?, screenshot: Bool) -> Bool {
        let skipKey = "bibbles.fix.skipSendConfirmation"
        if UserDefaults.standard.bool(forKey: skipKey) { return true }
        var parts: [String] = []
        if source?.scope == .selection {
            parts.append("the text you selected")
        } else if let source {
            parts.append("all the text in this \(appName) editor (\(source.text.count) characters)")
        } else {
            parts.append("all the text in this \(appName) editor. Bibbles will select it and copy it, then put your clipboard back")
        }
        if screenshot { parts.append("a screenshot of your screen, so Claude can see the errors") }
        let alert = NSAlert()
        alert.messageText = "Send this to Claude to fix it?"
        alert.informativeText = "Bibbles will send " + parts.joined(separator: ", and ")
            + " to Anthropic's Claude API. Select just the part you want fixed to send less."
        alert.addButton(withTitle: "Send and Fix")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        NSApp.activate(ignoringOtherApps: true)
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        if confirmed, alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: skipKey) }
        return confirmed
    }

    private func writeFromScreen(_ transcript: String, into target: NSRunningApplication, apiKey: String) {
        let appName = target.localizedName ?? "your app"
        interaction.transition(to: .working("Reading your screen…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        let cursor = pointedLocation ?? NSEvent.mouseLocation
        stopCommand()
        formFillTask?.cancel()
        formFillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let capture = try await self.screenCapture.captureDisplayOverview(cursor: cursor, maximumLongEdgePixels: 2_000)
                try Task.checkCancellation()
                self.interaction.transition(to: .working("Writing it for \(appName)…"))
                let text = try await ScreenWriter.write(request: transcript, screenshot: capture.image,
                                                        appName: appName, apiKey: apiKey)
                try Task.checkCancellation()
                self.chatStore.recordExchange(userText: transcript, assistantText: text)
                self.pendingWriteRequest = transcript
                self.pendingEdit = nil
                self.interaction.rememberAnswer(text)
                self.typeAnswer(text, into: target)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.interaction.fail(error)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    /// Asks Claude which text belongs in which box of the user's window
    /// (To, Subject, message body, …), then moves the cursor to each box and
    /// types it. Never presses Send.
    private func fillForm(_ transcript: String, in target: NSRunningApplication, fields: [FormField], apiKey: String) {
        let appName = target.localizedName ?? "your app"
        interaction.transition(to: .working("Filling it in for \(appName)…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        stopCommand()
        formFillTask?.cancel()
        formFillTask = Task { @MainActor [weak self] in
            do {
                let plan = try await ClaudeFormPlanner.plan(
                    userRequest: transcript,
                    appName: appName,
                    fields: fields,
                    apiKey: apiKey
                )
                try Task.checkCancellation()
                guard let self else { return }
                guard !plan.actions.isEmpty else {
                    self.interaction.transition(to: .failed(
                        plan.note ?? "Bibbles couldn't find a matching box. Click into the box you want and try again."
                    ))
                    self.interaction.setActions()
                    self.overlay.showNearCursor()
                    return
                }
                if self.composer.isVisible { self.composer.hide() }
                let result = await self.formFiller.fill(plan.actions, fields: fields, target: target) { frame in
                    self.desktopActionMarker.show(at: frame)
                }
                try Task.checkCancellation()
                let written = result.verified.map(\.text).joined(separator: "\n\n")
                let count = result.verified.count
                var summary = "Verified \(count) of \(plan.actions.count) fields in \(appName)."
                if count < plan.actions.count {
                    summary += result.submittedWithoutReadback
                        ? " Check the last field. Its update could not be verified."
                        : " The remaining fields need review."
                }
                if !written.isEmpty { WorkMemory.shared.remember(written, request: transcript, app: target) }
                let draft = plan.actions.dropFirst(count).map(\.text).joined(separator: "\n\n")
                let answer = draft.isEmpty ? summary : summary + "\n\nPrepared text for review:\n" + draft
                self.chatStore.recordExchange(userText: transcript, assistantText: answer)
                self.interaction.rememberAnswer(answer)
                self.interaction.transition(to: .answer(answer))
                self.interaction.setActions()
                self.overlay.showNearCursor()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.interaction.fail(error)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    /// Rewrites something already written and replaces it in place. Uses the
    /// highlighted text if there is one, otherwise what Bibbles wrote most
    /// recently (its work memory). Returns false when there is nothing to
    /// rewrite, so the request is handled normally.
    private func startEdit(_ transcript: String) -> Bool {
        let target = lastExternalApp.flatMap { $0.isTerminated ? nil : $0 }
        let memory = WorkMemory.shared.latest(preferring: target)
        // Without memory, only take over when the request clearly names a text
        // ("replace this story") that may be highlighted.
        guard memory != nil || EditRequest.namesText(transcript) || intentRouter.shouldUseFocusedText(for: transcript) else {
            return false
        }
        guard ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey)?.isEmpty == false else { return false }
        let app = target ?? memory.flatMap { NSRunningApplication(processIdentifier: $0.appPID) }
        shouldSpeakNextAnswer = false
        voiceReply.stop()
        interaction.transition(to: .working("Rewriting it for \(app?.localizedName ?? memory?.appName ?? "your app")…"))
        interaction.setActions(cancel: true)
        overlay.showNearCursor()
        let preparation = beginContextPreparation()
        contextPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await self.focusedContextReader.snapshot()
            guard self.isCurrentContextPreparation(preparation) else { return }
            let selection = snapshot.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.pendingWriteTarget = app
            self.pendingWriteRequest = transcript
            let original: String
            if !selection.isEmpty {
                original = selection
                self.pendingEdit = PendingEdit(original: nil)
            } else if let memory {
                original = memory.text
                self.pendingEdit = PendingEdit(original: memory.text)
            } else {
                // Nothing to rewrite after all: write a new version at the cursor.
                self.pendingEdit = nil
                self.chatStore.send(transcript, writeMode: true)
                return
            }
            let context = FocusedContextSnapshot(applicationName: app?.localizedName ?? snapshot.applicationName,
                                                 selectedText: String(original.prefix(6_000)))
            self.chatStore.send(transcript, focusedContext: context, editing: true)
        }
        return true
    }

    /// Types an answer into the user's app: switches back to it if needed,
    /// pastes into the focused text box, and restores the clipboard.
    private func typeAnswer(_ text: String, into target: NSRunningApplication?) {
        let answer = PlainText.clean(text, forAppBundleID: target?.bundleIdentifier)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        guard let target, !target.isTerminated else {
            interaction.transition(to: .failed("Click into the text box where you want the answer, then press Insert."))
            interaction.setActions()
            overlay.showNearCursor()
            return
        }
        let appName = target.localizedName ?? "your app"
        if composer.isVisible { composer.hide() }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
            target.activate(options: [])
        }
        interaction.transition(to: .working("Typing into \(appName)…"))
        interaction.setActions()
        overlay.showNearCursor()
        // Treat the delayed handoff as cancellable context work too. Escape,
        // a new question or an account switch must never type a stale answer.
        let preparation = beginContextPreparation()
        let edit = pendingEdit
        let request = pendingWriteRequest
        pendingEdit = nil
        contextPreparationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard let self, self.isCurrentContextPreparation(preparation) else { return }
            defer { if self.contextPreparationID == preparation { self.contextPreparationTask = nil } }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
                self.interaction.transition(to: .answer(answer))
                self.interaction.setActions()
                self.overlay.showNearCursor()
                return
            }
            // Replacing earlier writing: select the old text first, so the
            // paste swaps it out. (A highlight is replaced as it is.)
            // Browsers like Chrome and Brave hide page text from Accessibility
            // until asked; asking now means a later "rewrite it" can find it.
            FocusedTextInserter.enableFullAccessibility(for: target)
            var replaced = edit != nil && edit?.original == nil
            if let original = edit?.original {
                replaced = await self.textInserter.selectTextAllowingAccessibilityWarmUp(original)
                guard self.isCurrentContextPreparation(preparation),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else { return }
                guard replaced else {
                    // Never stack a second version under the old one: hand it
                    // over instead, so the user can paste it over the old text.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                    WorkMemory.shared.remember(answer, request: request, app: target)
                    self.interaction.transition(to: .transcript(
                        "Couldn't find the old version in \(appName), so nothing was changed. The new version is copied: select the old text and press ⌘V.",
                        isFinal: true))
                    self.overlay.showNearCursor()
                    self.scheduleDismissal(afterNanoseconds: 7_000_000_000)
                    return
                }
            }
            do {
                try self.textInserter.paste(answer)
                WorkMemory.shared.remember(answer, request: request, app: target)
                let message: String
                if replaced {
                    message = "Replaced in \(appName) · ⌘Z to undo"
                } else {
                    message = "Typed into \(appName)"
                }
                self.interaction.transition(to: .transcript(message, isFinal: true))
                self.overlay.showNearCursor()
                self.scheduleDismissal()
            } catch {
                self.interaction.transition(to: .answer(answer))
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    @objc private func configureVocabulary() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.string = SpeechVocabularyStore().terms.joined(separator: "\n")

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.documentView = textView

        let alert = NSAlert()
        alert.messageText = "Technical vocabulary"
        alert.informativeText = "Add one name, code symbol, product term, or Hinglish phrase per line. Up to 100 terms are kept locally and applied to the next voice turn."
        alert.accessoryView = scrollView
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let terms = SpeechVocabularyStore().save(text: textView.string)
        interaction.transition(to: .transcript(
            "Saved \(terms.count) vocabulary term\(terms.count == 1 ? "" : "s") • active on the next voice turn",
            isFinal: true
        ))
        overlay.showNearCursor()
        scheduleDismissal(afterNanoseconds: 4_000_000_000)
    }

    private func voiceMenuItem() -> NSMenuItem {
        let voiceMenu = NSMenu()
        let header = NSMenuItem(title: "English voice", action: nil, keyEquivalent: "")
        header.isEnabled = false
        voiceMenu.addItem(header)
        for voice in OpenRouterSpeech.englishVoices {
            let item = NSMenuItem(title: voice.name, action: #selector(selectVoice(_:)), keyEquivalent: "")
            item.representedObject = voice.id
            item.state = OpenRouterSpeech.englishVoice == voice.id ? .on : .off
            item.indentationLevel = 1
            item.target = self
            voiceMenu.addItem(item)
        }
        voiceMenu.addItem(.separator())
        let testItem = NSMenuItem(title: "Test Voice", action: #selector(testVoice), keyEquivalent: "")
        testItem.target = self
        voiceMenu.addItem(testItem)
        let root = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        root.submenu = voiceMenu
        return root
    }

    /// Speaks one line and shows exactly what happened, so a voice problem
    /// (missing key, no credit, network) is never silent.
    @objc private func testVoice() {
        interaction.transition(to: .working("Testing voice…"))
        interaction.setActions()
        overlay.showNearCursor()
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await self.voiceReply.test() {
            case .success:
                self.interaction.transition(to: .answer("Voice works. Answers to spoken questions will be read aloud."))
                self.interaction.setActions()
                self.overlay.showNearCursor()
                self.scheduleDismissal(afterNanoseconds: 4_000_000_000)
            case .failure(let error) where VoiceReplyController.isCancellation(error):
                // Stopped by a newer clip (for example a voice card): not an error.
                self.overlay.hide()
            case .failure(let error):
                self.interaction.fail(error)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    @objc private func selectVoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        OpenRouterSpeech.englishVoice = id
        Task { @MainActor [weak self] in
            guard let self else { return }
            if case .failure(let error) = await self.voiceReply.speakAndWait("Hi, I'm Bibbles. This is how I'll sound from now on."),
               !VoiceReplyController.isCancellation(error) {
                self.interaction.fail(error)
                self.interaction.setActions()
                self.overlay.showNearCursor()
            }
        }
    }

    @objc private func selectModelPreference(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preference = ClaudeAPI.ModelPreference(rawValue: raw) else { return }
        ClaudeAPI.preference = preference
        interaction.transition(to: .transcript("AI model: \(preference.title)", isFinal: true))
        overlay.showNearCursor()
        scheduleDismissal()
    }

    @objc private func selectDictationMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DictationOutputMode(rawValue: raw) else { return }
        dictationPreferences.mode = mode
        interaction.transition(to: .transcript("Dictation mode: \(mode.title)", isFinal: true))
        overlay.showNearCursor()
        scheduleDismissal()
    }

    @objc private func teachCorrection() {
        let heard = NSTextField(frame: NSRect(x: 0, y: 34, width: 380, height: 24))
        heard.placeholderString = "Bibbles heard…"
        let replacement = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        replacement.placeholderString = "Always replace with…"
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 58))
        container.addSubview(heard)
        container.addSubview(replacement)

        let alert = NSAlert()
        alert.messageText = "Approve a speech correction"
        alert.informativeText = "Bibbles will only learn this replacement after you approve it. It is stored locally and can affect future dictation."
        alert.accessoryView = container
        alert.addButton(withTitle: "Approve Correction")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let corrections = correctionStore.approve(heard: heard.stringValue, replacement: replacement.stringValue)
        interaction.transition(to: .transcript("Approved • \(corrections.count) learned correction\(corrections.count == 1 ? "" : "s")", isFinal: true))
        overlay.showNearCursor()
        scheduleDismissal(afterNanoseconds: 4_000_000_000)
    }

    @objc private func reportDictationCorrection() {
        let heard = NSTextField(frame: NSRect(x: 0, y: 34, width: 380, height: 24))
        heard.placeholderString = "Bibbles heard this term…"
        let intended = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        intended.placeholderString = "I corrected it to…"
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 58))
        container.addSubview(heard)
        container.addSubview(intended)

        let alert = NSAlert()
        alert.messageText = "Report a dictation correction"
        alert.informativeText = "Bibbles stores only this term pair locally. It suggests a vocabulary entry after the same correction is reported three times; nothing is added automatically."
        alert.accessoryView = container
        alert.addButton(withTitle: "Report")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let result = correctionObservations.record(
            heard: heard.stringValue,
            intended: intended.stringValue
        ) else {
            interaction.transition(to: .failed("Enter two different terms, each at most 80 characters."))
            overlay.showNearCursor()
            return
        }

        if let suggestedTerm = result.suggestedTerm {
            let suggestion = NSAlert()
            suggestion.messageText = "Add ‘\(suggestedTerm)’ to technical vocabulary?"
            suggestion.informativeText = "You reported the same correction three times. Add the intended term to your local vocabulary? The current Worker transcription route does not accept keyterms, so this will not change cloud recognition yet."
            suggestion.addButton(withTitle: "Add to Vocabulary")
            suggestion.addButton(withTitle: "Not Now")
            if suggestion.runModal() == .alertFirstButtonReturn {
                if SpeechVocabularyStore().add(suggestedTerm) {
                    interaction.transition(to: .transcript("‘\(suggestedTerm)’ is in technical vocabulary", isFinal: true))
                } else {
                    interaction.transition(to: .failed("Technical vocabulary is full. Remove an unused term before adding ‘\(suggestedTerm)’."))
                }
            } else {
                interaction.transition(to: .transcript("Correction noted locally; vocabulary unchanged", isFinal: true))
            }
        } else {
            interaction.transition(to: .transcript(
                "Correction noted locally (\(min(result.count, 3))/3 reports before a vocabulary suggestion)",
                isFinal: true
            ))
        }
        overlay.showNearCursor()
        scheduleDismissal(afterNanoseconds: 4_000_000_000)
    }

    #if !BIBBLES_DISTRIBUTION
    @objc private func testScreenCapture() {
        if !PermissionService.requestScreenRecording() {
            interaction.transition(to: .failed(
                ScreenCaptureServiceError.permissionRequired.localizedDescription
            ))
            overlay.showNearCursor()
            return
        }

        interaction.transition(to: .working("Capturing cursor region…"))
        overlay.showNearCursor()
        Task {
            do {
                let capture = try await screenCapture.captureCursorCrop()
                let observations = try await ocr.recognizeText(in: capture.image)
                interaction.transition(to: .transcript(
                    "Captured \(capture.image.width)×\(capture.image.height) • \(observations.count) text regions",
                    isFinal: true
                ))
                overlay.showNearCursor()
                scheduleDismissal(afterNanoseconds: 4_000_000_000)
            } catch {
                interaction.fail(error)
                overlay.showNearCursor()
                scheduleDismissal(afterNanoseconds: 4_000_000_000)
            }
        }
    }

    @objc private func testVisionGrounding() {
        guard ClaudeAPI.apiKey(fallback: configuration.anthropicAPIKey)?.isEmpty == false else {
            interaction.transition(to: .failed("Please sign in to Bibbles first."))
            overlay.showNearCursor()
            scheduleDismissal(afterNanoseconds: 4_000_000_000)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Test screen grounding?"
        alert.informativeText = "Bibbles will send one temporary cursor-area screenshot and local OCR text through the authenticated Bibbles Worker. The image is not saved locally."
        alert.addButton(withTitle: "Run Test")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        understandScreen(question: "Identify and explain the most relevant visible UI target near the cursor.")
    }
    #endif

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

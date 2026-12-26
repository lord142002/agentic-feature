#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation

/// Live mode as the app sees it: starting, stopping, what the notch shows, and when it must end. GPT Realtime 2.1 Mini hears
/// and writes replies, Claude handles the tasks (`LiveAdapter`).
@MainActor
final class RealtimeSession: ObservableObject {
    enum Phase { case idle, connecting, listening }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status = ""
    @Published private(set) var words = ""
    @Published private(set) var privacyStatus: String?
    /// Between tasks (deep sleep): "Sleeping · …", "Listening…", "Waking…"; nil while awake.
    @Published private(set) var restStatus: String?
    @Published var sharesWindow = true
    @Published private(set) var microphoneMuted = false
    @Published private(set) var presentationPaused = false
    @Published private(set) var presentationWriting = false
    @Published private(set) var presentationThinking = false
    @Published private(set) var hearing = false

    let inputMeter = DoppioMeter.live

    func setMicrophoneMuted(_ muted: Bool) {
        guard active else { return }
        adapter?.mute(muted)
        microphoneMuted = muted
        if muted {
            hearing = false
            inputMeter.reset()
            if LiveCompanion.shared.phase == .listening { LiveCompanion.shared.idle() }
        }
    }

    func pause() {
        guard active else { return }
        cancel()
        presentationPaused = true
    }

    @Published private(set) var replyCaption = ""

    private var adapter: LiveAdapter?
    private let feed = LiveWindowFeed()
    private var generation = UUID()
    private var safetyTimer: Timer?
    private var sleepObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?
    /// The displays when Live started (or last really changed), and the check that waits for a burst of notices to end.
    private var displayLayout = LiveDisplayLayout(screens: [])
    private var displayCheck: Task<Void, Never>?
    private var displayNoted = Date.distantPast

    var onCaption: (() -> Void)?
    var onActivityChanged: (() -> Void)?
    var prepareForCapture: () -> Bool = { true }
    /// Turns the Escape-stops-Live hotkey off and on around Live's own Escape key.
    var escapeCapture: (Bool) -> Void = { _ in }
    var active: Bool { phase != .idle }

    private static let listening = LiveAdapter.voiceName + " · Listening · Text replies"
    /// Who gets the window in front.
    private static let privacy = "Bibbles sees the window in front only during a task · password boxes hidden"

    /// Microphone and speaker go through WebRTC (the system's default devices).
    func start() {
        guard !active else { return }
        presentationPaused = false
        privacyStatus = nil
        restStatus = nil
        words = ""
        replyCaption = ""
        func fail(_ message: String) {
            status = message
            LiveCompanion.shared.failed(message)
        }
        guard #available(macOS 14.2, *) else { fail("Live requires macOS 14.2 or newer."); return }
        guard LocalMode.isOn, AgentSettings.screenEnabled else {
            fail("Enable Local mode and Screen Agent in Developer settings.")
            return
        }
        guard let key = DeveloperKeychain.read(.openai, refresh: true), !key.isEmpty else {
            fail("Add an OpenAI key in Settings → Developer → API keys: Doppio uses it to understand speech.")
            return
        }
        let workerKey = sharesWindow ? DeveloperKeychain.read(.anthropic, refresh: true) ?? "" : ""
        guard !sharesWindow || !workerKey.isEmpty else {
            fail("Add an Anthropic key in Settings → Developer → API keys: Bibbles uses it for Doppio tasks.")
            return
        }
        guard prepareForCapture() else { fail("Finish dictation before starting Live."); return }
        phase = .connecting
        // With deep sleep a Live run can last a working day: nothing is billed or sent while it sleeps.
        armSafetyMonitor(limit: LiveSleepSettings.enabled ? .seconds(8 * 3_600) : .seconds(20 * 60))
        status = "Connecting to \(LiveAdapter.voiceName)…"
        LiveCompanion.shared.thinking()
        let id = UUID()
        generation = id
        let actions = LiveActions()
        actions.escapeCapture = { [weak self] on in self?.escapeCapture(on) }
        actions.onStep = { [weak self] step in
            guard let self, self.generation == id else { return }
            self.status = "\(LiveAdapter.voiceName) · " + step
        }
        let adapter = LiveAdapter(feed: feed) { [weak self] event in
            guard let self, self.generation == id else { return }
            switch event {
            case .ready:
                Diagnostics.log("realtime", ["liveReady": true])
                self.phase = .listening
                self.status = Self.listening
                self.privacyStatus = self.sharesWindow ? Self.privacy : "Voice in · Text out"
                LiveCompanion.shared.idle()
                self.onActivityChanged?()
            case .caption(let text):
                self.words = String((self.words + text).suffix(2400))
                if text.hasPrefix("\n") { self.replyCaption = "" }
                self.replyCaption = String((self.replyCaption + text).suffix(2400))
                self.onCaption?()
            case .ended(let message):
                self.stop(message, keepWords: true)
            }
        }
        adapter.onRest = { [weak self] rest in
            guard let self, self.generation == id else { return }
            self.rest(rest)
        }
        adapter.onWorking = { [weak self] working in
            guard let self, generation == id else { return }
            presentationThinking = working
        }
        adapter.onLevel = { [weak self] rms in
            guard let self, generation == id, !microphoneMuted, restStatus == nil else { return }
            inputMeter.update(rms, speech: hearing)
            LiveCompanion.shared.listen(level: inputMeter.level)
        }
        adapter.onVoice = { [weak self] event in
            guard let self, generation == id else { return }
            switch event {
            case "input_audio_buffer.speech_started":
                hearing = !microphoneMuted
                presentationWriting = false
            case "input_audio_buffer.speech_stopped": hearing = false
            case "response.output_text.delta": presentationWriting = true
            case "response.done", "response.output_text.done", "error": presentationWriting = false
            default: break
            }
        }
        self.adapter = adapter
        adapter.start(key: key, workerKey: workerKey, actions: actions, sharesWindow: sharesWindow)
        onActivityChanged?()
    }

    func cancel() {
        guard active else { return }
        stop("Live stopped.")
    }

    /// The notch while Live sleeps, hears the user, wakes and is awake again.
    private func rest(_ rest: LiveAdapter.Rest) {
        inputMeter.reset()
        hearing = false
        switch rest {
        case .asleep(let hint):
            restStatus = hint.map { "Sleeping · " + $0 } ?? "Sleeping · say anything to wake Bibbles"
            privacyStatus = nil
            words = ""
            replyCaption = ""
            status = "\(LiveAdapter.voiceName) · Sleeping"
            LiveCompanion.shared.hide()
        case .hearing:
            restStatus = "Listening…"
            LiveCompanion.shared.idle()
        case .waking:
            restStatus = "Waking…"
            LiveCompanion.shared.thinking()
        case .awake:
            restStatus = nil
            privacyStatus = sharesWindow ? Self.privacy : "Voice in · Text out"
            status = Self.listening
            LiveCompanion.shared.idle()
        }
        onActivityChanged?()
    }

    /// Permission revocation has no public notification; a low-rate timer complements
    /// immediate input/capture checks. Sleep and display changes have explicit notifications.
    private func armSafetyMonitor(limit: Duration) {
        disarmSafetyMonitor()
        let deadline = ContinuousClock.now + limit
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                // Asleep, Live sees and sends nothing: a password box doesn't stop it (it won't wake until it's done).
                let resting = self.adapter?.isResting == true
                if ContinuousClock.now >= deadline { self.stop("Live session time limit reached. Start Live again.") }
                else if (self.sharesWindow && !AXIsProcessTrusted()) || (!resting && LiveSecurity.secureInput()) {
                    self.stop("Live stopped because Accessibility was revoked or protected keyboard input is active.")
                }
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.active == true { self?.stop("Live stopped before Mac sleep. Start Live again after waking.") } }
        }
        displayLayout = Self.currentDisplays()
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
    }

    /// macOS says the screens changed. Most often only the Dock or the menu bar did: opening an app adds its icon
    /// and the Dock shrinks a point. That moves nothing Live uses, so Live goes on. Checked once the notices settle.
    /// When a display really changed, it goes on too, with its controls read again.
    private func screensChanged() {
        displayCheck?.cancel()
        displayCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, self.active else { return }
            let now = Self.currentDisplays()
            let change = self.displayLayout.change(to: now)
            let before = self.displayLayout.screens.count
            self.displayLayout = now
            guard change == .displays else {
                // Kinds and counts only, at most every 10 s.
                if Date().timeIntervalSince(self.displayNoted) >= 10 {
                    self.displayNoted = Date()
                    Diagnostics.log("realtime", ["displayChange": change.rawValue, "action": "ignored", "displays": now.screens.count])
                }
                return
            }
            Diagnostics.log("realtime", ["displayChange": "displays", "action": "followed", "displays": now.screens.count, "before": before])
            self.adapter?.displaysChanged()
        }
    }

    private static func currentDisplays() -> LiveDisplayLayout {
        LiveDisplayLayout(screens: NSScreen.screens.map { screen in
            LiveDisplayLayout.Screen(
                id: (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0,
                frame: screen.frame, visible: screen.visibleFrame, scale: Double(screen.backingScaleFactor))
        })
    }

    private func disarmSafetyMonitor() {
        safetyTimer?.invalidate()
        safetyTimer = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        sleepObserver = nil
        displayObserver = nil
        displayCheck?.cancel()
        displayCheck = nil
    }

    private func stop(_ message: String, keepWords: Bool = false) {
        disarmSafetyMonitor()
        adapter?.stop()
        adapter = nil
        feed.stop()
        generation = UUID()
        inputMeter.reset()
        microphoneMuted = false
        presentationWriting = false
        presentationThinking = false
        hearing = false
        phase = .idle
        privacyStatus = nil
        restStatus = nil
        if !keepWords { words = "" }
        if message == "Live stopped." { LiveCompanion.shared.hide() } else { LiveCompanion.shared.failed(message) }
        status = message
        onActivityChanged?()
    }
}
#endif

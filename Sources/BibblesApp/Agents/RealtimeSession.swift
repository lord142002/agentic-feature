#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation
import Speech

/// Only the local recognizer can request a native action. Model tool calls
/// are suggestions for the click-through overlay.
struct EarlyCommand {
    private(set) var consumed = false

    static func direction(_ words: String) -> Int32? {
        let tokens = words.lowercased().split { !$0.isLetter }
        guard tokens.count >= 3, tokens[0] == "scroll", tokens[2] == "now",
              !tokens.contains(where: { ["stop", "cancel", "wait", "no", "don", "not", "instead", "actually"].contains($0) })
        else { return nil }
        switch tokens[1] {
        case "down": return -5
        case "up": return 5
        default: return nil
        }
    }

    mutating func take(_ words: String) -> Int32? {
        guard !consumed, let direction = Self.direction(words) else { return nil }
        consumed = true
        return direction
    }

    mutating func takeQuick(_ direction: String, partial: String) -> Int32? {
        let tokens = partial.lowercased().split { !$0.isLetter }
        guard !consumed, ["up", "down"].contains(direction),
              tokens.isEmpty || tokens.first.map(String.init) == direction,
              !tokens.contains(where: { ["no", "stop", "cancel", "wait", "instead", "don", "not", "actually"].contains($0) })
        else { return nil }
        consumed = true
        return direction == "down" ? -5 : 5
    }

    static func remainingTask(_ words: String, sentScroll: Bool, quick: Bool = false) -> String {
        guard sentScroll else { return words }
        // A recognizer correction can change the prefix. Never queue the
        // original request for execution if the scroll was already sent.
        let pattern = quick ? #"(?i)^(up|down)\b[., ]*(?:and |then )?"# : #"(?i)^scroll (up|down) now[., ]*(?:and |then )?"#
        guard let prefix = words.range(of: pattern,
                                       options: .regularExpression) else { return "" }
        return words[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Now" commits a named navigation action. A following "then" begins a new step.
    static func navigationPrefix(_ words: String) -> (label: String, suffix: String)? {
        let pattern = #/(?i)^(?:please )?click (?:the )?(next|back|expand|show details)[, ]+now\b(?:[,.!: ]+(?:(?:and )?then|and|to)\b[ ,:]*(.*)|[,.!: ]*)$/#
        guard let match = words.wholeMatch(of: pattern) else { return nil }
        return (String(match.1), match.2.map(String.init) ?? "")
    }

    /// Only the words after the explicit boundary can be submitted after a
    /// press. Speech recognition may revise the already-executed button name.
    static func navigationRemainder(_ words: String) -> String {
        let boundary = #/(?i)^(?:please )?click [\p{L} ,]{1,64}? now[,.!: ]+(?:(?:and )?then|and|to)\b[ ,:]*(.*)$/#
        guard let match = words.wholeMatch(of: boundary) else { return "" }
        return String(match.1)
    }

    static func target(_ words: String) -> String? {
        let pattern = #"(?i)^(?:scroll (?:down|up) now[,.]? (?:and )?)?(?:find|point (?:at|to)|show me|highlight) (?:the )?(.{1,80})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
              let range = Range(result.range(at: 1), in: words) else { return nil }
        // Partial transcripts can grow past the target before AX lookup completes.
        // Keep ordinary multiword labels such as “Terms and Conditions” intact.
        let candidate = String(words[range])
        let continuation = candidate.range(of: #"(?i)[, ]+and keep listening\b|[, ]+while I\b"#,
                                          options: .regularExpression)
        let label = candidate[..<(continuation?.lowerBound ?? candidate.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return label.isEmpty ? nil : label
    }
}

/// A short pause can end a command, provided it doesn't end in an unfinished clause.
enum LiveUtterance {
    static func command(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = value.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let last = tokens.last, value.utf8.count <= 8192 else { return nil }
        if AgentVoiceCommand.parse(value) != nil { return value }
        if tokens.count == 1 { return nil }
        let tail: Set<Substring> = ["and", "then", "the", "a", "an", "my", "to", "for", "with", "on", "in", "or",
                                    "into", "at", "of", "but", "this", "if", "while", "except", "because"]
        guard !tail.contains(last) else { return nil }
        return value
    }
}

@MainActor
final class RealtimeSession: ObservableObject {
    enum Phase { case idle, connecting, listening, draining }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status = ""
    @Published private(set) var words = ""
    @Published private(set) var draft = ""
    let meter = VoiceActivityMeter()
    @Published private(set) var connected = false
    @Published private(set) var localOnly = false
    @Published private(set) var privacyStatus: String?
    /// GPT-Live between tasks (deep sleep): "Sleeping · …", "Listening…", "Waking…"; nil while awake.
    @Published private(set) var restStatus: String?
    @Published var deviceVoiceOnly = false
    @Published var nativeAudioPreferred = UserDefaults.standard.bool(forKey: "liveNativeAudio") {
        didSet { UserDefaults.standard.set(nativeAudioPreferred, forKey: "liveNativeAudio") }
    }
    @Published var managedGeminiPreferred = UserDefaults.standard.bool(forKey: "liveManagedGemini") {
        didSet { UserDefaults.standard.set(managedGeminiPreferred, forKey: "liveManagedGemini") }
    }
    @Published var managedGeminiShareScreen = true
    @Published private(set) var usingManagedGemini = false
    private var managedGemini: GeminiLiveAdapter?
    private var gptLive: GPTLiveAdapter?
    @Published private(set) var cloudProvider: RealtimeProvider = .openrouter
    private enum NativeTurn { case idle, recording, awaiting, delivered }
    private var nativeTurn = NativeTurn.idle
    private var nativePreroll: [Data] = []
    private var nativeBegan: ContinuousClock.Instant?
    private var nativeWindow: ScreenTaskWindow?
    private var nativeDeadline: Task<Void, Never>?
    private(set) var dryRun = false
    @Published private(set) var targetName = ""
    private var waitingAudio: ArraySlice<Data> = []
    private let feed = LiveWindowFeed()
    private let mic = MicrophoneCapture()
    var fixtureAudio: Data?
    private var fixturePlayback: Task<Void, Never>?
    private(set) var fixtureSpeaking = false
    private let marker = TargetHighlightController()
    private var peer: RealtimePeer?
    private var connection: Task<Void, Never>?
    private var reconnect: (() -> Void)?
    private var cloudStartedAt = 0.0
    private var video: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var safetyTimer: Timer?
    private let audioIngress = LiveAudioIngress()
    private var sleepObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?
    /// The displays when Live started (or last really changed), and the check that waits for a burst of notices to end.
    private var displayLayout = LiveDisplayLayout(screens: [])
    private var displayCheck: Task<Void, Never>?
    private var displayNoted = Date.distantPast
    private var lookup: Task<Void, Never>?
    private var warmControls: Task<Void, Never>?
    private var initialControls: WindowGuideObservation?
    private var locatedAnchor: ScreenControlAnchor?
    private var scroll: Task<Void, Never>?
    private var earlyPress: Task<Void, Never>?
    private var pressedLabel: String?
    private var earlyPressAccepted = false
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private(set) var desktopVoice = false
    private var window: ScreenTaskWindow?
    private var scope: WindowGuideTarget?
    private var bounds: CGRect?
    private var generation = UUID()
    private var early = EarlyCommand()
    private var partial = ""
    private var transcript = ""
    private var proposedLabel = ""
    private var utteranceEnd: Task<Void, Never>?
    private var recognitionID = UUID()
    private var recognitionRetried = false
    private var lastAudibleAt = ContinuousClock.now
    private var lastTextAt = ContinuousClock.now
    private var spokenWindow: ScreenTaskWindow?
    private(set) var automaticCommands = false
    var onAppPlan: ((String) -> Bool)?
    var onCaption: (() -> Void)?
    private(set) var replyCaption = ""
    var onCommand: ((String, ScreenTaskWindow?) -> String)?
    var onActivityChanged: (() -> Void)?
    var isWorking: () -> Bool = { false }
    private var videoStarted = false
    @Published var quickScrollEnabled = false
    @Published var useBuiltInMicrophone = false
    @Published private(set) var microphoneQuiet = false
    @Published private(set) var quickReady = false
    private var quick: QuickScroll?
    private var quickSent = false
    private var sentScroll = false
    private var beganAt = 0.0
    private var soundOnset: ContinuousClock.Instant?
    var soundDetected: Bool { soundOnset != nil }
    @Published private(set) var voiceDetected = false
    private var activeSoundFrames = 0
    private(set) var firstFeedbackMs: Int?

    func feedbackPresented() {
        guard phase == .listening, voiceDetected, firstFeedbackMs == nil,
              let elapsed = elapsedSinceSound() else { return }
        firstFeedbackMs = elapsed
        Diagnostics.log("realtime", ["firstFeedbackMs": elapsed])
    }
    private(set) var firstPartialMs: Int?
    private(set) var firstMarkMs: Int?
    private(set) var capturedFrames = 0
    private(set) var firstMarkedLabel: String?
    private(set) var continuedAfterMark = false
    private var wordsAtMark = ""

    func elapsedSinceSound() -> Int? {
        guard let soundOnset else { return nil }
        let duration = soundOnset.duration(to: .now).components
        return Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(PCMFrame.sampleRate),
                                       channels: 1, interleaved: true)

    var active: Bool { phase != .idle }
    var prepareForCapture: () -> Bool = { true }
    /// Turns the Escape-stops-Live hotkey off and on around Live's own Escape key.
    var escapeCapture: (Bool) -> Void = { _ in }

    func start(inputDevice: AudioDeviceID? = nil, dryRun: Bool = false, automaticCommands: Bool = false, makePeer: @escaping @MainActor () throws -> RealtimePeer = { try RealtimePeer() }) {
        guard !active else { return }
        self.dryRun = dryRun
        self.automaticCommands = automaticCommands && !dryRun && onCommand != nil
        if dryRun { quickScrollEnabled = false }
        privacyStatus = nil
        draft = ""
        words = ""
        transcript = ""
        partial = ""
        proposedLabel = ""
        soundOnset = nil
        microphoneQuiet = false
        voiceDetected = false
        activeSoundFrames = 0
        recognitionRetried = false
        spokenWindow = nil
        firstFeedbackMs = nil
        firstPartialMs = nil
        firstMarkMs = nil
        firstMarkedLabel = nil
        continuedAfterMark = false
        wordsAtMark = ""
        capturedFrames = 0
        early = EarlyCommand()
        quickSent = false
        sentScroll = false
        pressedLabel = nil
        videoStarted = false
        func fail(_ message: String) {
            status = message
            LiveCompanion.shared.failed(message)
        }
        guard #available(macOS 14.2, *) else { fail("Live requires macOS 14.2 or newer."); return }
        guard LocalMode.isOn, AgentSettings.screenEnabled else {
            fail("Enable Local mode and Screen Agent in Developer settings.")
            return
        }
        // Finder can have layer-zero surfaces without a focused AX window.
        // Only a coherent, focused target gets video or live pointer privileges.
        let fixture = CommandLine.arguments.contains("--drawing-smoke") && CommandLine.arguments.contains("--desktop-voice-fixture")
        let candidate = fixture ? nil : ScreenTaskWindow.capture()
        let guide = candidate.flatMap { _ in try? WindowGuideTarget.capture() }
        let rect = candidate?.bounds()
        let target = candidate.flatMap { window -> ScreenTaskWindow? in
            guard guide?.pid == window.pid, rect != nil, !ScreenApps.isNeverSwitch(window.appName) else { return nil }
            return window
        }
        let selected = target == nil ? nil : guide
        let frame = target == nil ? nil : rect
        if !dryRun && self.automaticCommands && managedGeminiPreferred && !deviceVoiceOnly {
            guard prepareForCapture() else { fail("Finish dictation before starting Live."); return }
            startManagedGemini(target: target, inputDevice: inputDevice)
            return
        }
        // Live mode: the picked Live model (Gemini 3.8 Live straight from Google, or Qwen 3.8
        // Omni Flash Realtime from EmpirioLabs) hears, sees the screen and does the task itself.
        if !dryRun && self.automaticCommands && !deviceVoiceOnly && LiveVoiceModel.usesGPTLive && !nativeAudioPreferred {
            guard let key = DeveloperKeychain.read(.openai, refresh: true), !key.isEmpty else {
                fail("Add an OpenAI key in Settings → Developer → API keys to use GPT-Live.")
                return
            }
            guard prepareForCapture() else { fail("Finish dictation before starting Live."); return }
            startGPTLive(key: key)
            return
        }
        if !dryRun && self.automaticCommands && !deviceVoiceOnly {
            let qwen = LiveVoiceModel.usesQwen && !nativeAudioPreferred
            // The row the key is saved in decides where it goes. Live prefers the Gemini API row: Vertex's
            // Live endpoint closes with 1007 "Invalid resource field value" for the bare
            // publishers/google/models/... name, and Gemini Live 1 isn't on Vertex yet. Vertex is the fallback
            // for Gemini 3.8 Live only when no Gemini API key is saved.
            let live1 = !qwen && (LiveVoiceModel.usesGeminiLive1 || LiveVoiceModel.usesGeminiDuplex1)
            let hasGeminiAPIKey = !(DeveloperKeychain.read(.google, refresh: true) ?? "").isEmpty
            let vertexKey = qwen || live1 || hasGeminiAPIKey ? nil
                : DeveloperKeychain.read(.vertex, refresh: true).flatMap { $0.isEmpty ? nil : $0 }
            guard let key = vertexKey ?? DeveloperKeychain.read(qwen ? .empirio : .google, refresh: true), !key.isEmpty else {
                fail(qwen ? "Add an EmpirioLabs key in Settings → Developer → API keys to use Qwen Live."
                     : live1 ? "Add a Google Gemini API (AI Studio) key in Settings → Developer → API keys to use "
                        + LiveVoiceModel.geminiName(LiveVoiceModel.geminiModel) + "."
                     : "Add a Google Vertex AI key (or a Gemini API key) in Settings → Developer → API keys to use Gemini Live.")
                return
            }
            guard prepareForCapture() else { fail("Finish dictation before starting Live."); return }
            startManagedGemini(target: target, inputDevice: inputDevice, directKey: qwen ? nil : key, qwenKey: qwen ? key : nil,
                               vertex: vertexKey != nil)
            return
        }
        cloudProvider = LiveVoiceModel.usesQwen ? .qwen : .openrouter
        let slot: DeveloperKeySlot = cloudProvider == .google ? .google : cloudProvider == .qwen ? .empirio : .openrouter
        let windowRequired = cloudProvider != .google
        let key = deviceVoiceOnly || (windowRequired && target == nil) ? nil : DeveloperKeychain.read(slot, refresh: true)
        let onDevice = deviceVoiceOnly || (windowRequired && target == nil) || (self.automaticCommands && (key?.isEmpty ?? true))
        guard onDevice || key?.isEmpty == false else {
            fail(cloudProvider == .qwen ? "Add an EmpirioLabs key in Developer settings to use Qwen Live."
                 : "Choose On-device voice or add an OpenRouter key in Developer settings.")
            return
        }
        guard target == nil || AXIsProcessTrusted(), onDevice || target == nil || CGPreflightScreenCaptureAccess() else {
            fail(onDevice ? "Allow Accessibility in System Settings." : RealtimeError.permission.localizedDescription)
            return
        }
        guard prepareForCapture() else { fail("Finish dictation before starting Live."); return }
        desktopVoice = target == nil
        targetName = target?.appName ?? "Desktop"
        window = target
        scope = selected
        bounds = frame
        status = onDevice ? "Starting on-device voice…" : "Connecting to \(cloudProvider.name) · " + targetName
        LiveCompanion.shared.thinking()
        phase = .connecting
        armSafetyMonitor()
        let id = UUID()
        generation = id
        onActivityChanged?()
        connection = Task { [weak self] in
            guard let self else { return }
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RealtimeError.permission }
                try Task.checkCancellation()
                if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                    await withCheckedContinuation { continuation in
                        SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
                    }
                }
                try Task.checkCancellation()
                guard self.validTarget else { throw RealtimeError.target }
                // Start speech recognition and capture while ICE and the provider negotiate.
                let selectedInput = inputDevice ?? (self.useBuiltInMicrophone ? HardwareTestAudio.device(scope: kAudioObjectPropertyScopeInput) : nil)
                if self.useBuiltInMicrophone && selectedInput == nil {
                    self.stop("Built-in microphone unavailable. Select System default and retry.")
                    return
                }
                try self.beginListening(id: id, inputDevice: selectedInput)
                // Look up control names while the user speaks. Validate geometry at display time.
                self.warmControls = Task { [weak self] in
                    guard let selected else { return }
                    let controls = try? await selected.observe()
                    guard !Task.isCancelled, self?.generation == id else { return }
                    self?.initialControls = controls
                }
                let build = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                let python = build.appendingPathComponent("rtc-python/bin/python")
                if !self.desktopVoice && self.quickScrollEnabled && !self.dryRun && (onDevice || self.cloudProvider != .google) {
                    let decoder = QuickScroll()
                    self.quick = decoder
                    do {
                        try decoder.start(python: python) { [weak self] line in
                            guard let self, self.generation == id, self.phase == .listening,
                                  self.quick != nil else { return }
                            Diagnostics.log("quickScroll", ["event": line == "ready" ? "ready" : line == "ended" ? "ended" : "direction",
                                                             "elapsed": self.elapsedSinceSound() ?? -1])
                            if line == "ready" { self.quickReady = true; return }
                            self.stopQuick()
                            guard ["up", "down"].contains(line), !self.sentScroll,
                                  self.validTarget, let bounds = self.bounds, let scope = self.scope,
                                  let elapsed = self.elapsedSinceSound(), elapsed < 1500 else { return }
                            guard let delta = self.early.takeQuick(line, partial: self.partial) else { return }
                            self.postScroll(delta, bounds: bounds, scope: scope)
                            self.quickSent = self.sentScroll
                        }
                    } catch { self.stopQuick() }
                }
                if onDevice {
                    guard self.request != nil else {
                        self.stop(self.desktopVoice
                            ? "Desktop voice needs on-device speech. Allow Speech Recognition or open an app window for cloud Live."
                            : "On-device speech is unavailable. Check Speech Recognition or the selected provider key.")
                        return
                    }
                    self.startLocalOnly()
                    self.status = self.desktopVoice
                        ? (self.automaticCommands ? "Listening on the desktop · Say what to do" : "Voice only. Finish to edit your task.")
                        : (self.cloudProvider == .google && !self.deviceVoiceOnly
                            ? "On-device voice · Add a Google key for Gemini Live" : "On-device voice · No window or audio upload")
                    return
                }
                guard let key else { self.stop(RealtimeError.missingKey.localizedDescription); return }
                self.reconnect = { [weak self] in
                    self?.connectCloud(id: id, key: key, makePeer: makePeer, recovering: true)
                }
                self.connectCloud(id: id, key: key, makePeer: makePeer)
            } catch {
                guard self.generation == id, !Task.isCancelled else { return }
                self.connectionFailed(error as? RealtimeError ?? .transport)
            }
        }
    }

    private func connectCloud(id: UUID, key: String,
                              makePeer: @escaping @MainActor () throws -> RealtimePeer,
                              recovering: Bool = false) {
        guard generation == id, phase == .listening, validTarget else { return }
        cloudStartedAt = ProcessInfo.processInfo.systemUptime
        videoStarted = false
        if let window { feed.begin(window, protectingVideo: true) }
        video = Task { [weak self] in await self?.pumpVideo(id: id) }
        connection = Task { [weak self] in
            guard let self else { return }
            do {
                let peer = try makePeer()
                self.peer = peer
                let build = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                let python = build.appendingPathComponent("rtc-python/bin/python")
                guard let script = Bundle.main.url(forResource: "bridge", withExtension: "py") else {
                    throw RealtimeError.unavailable
                }
                try await peer.connect(python: python, script: script, key: key, provider: self.cloudProvider)
                for try await event in peer.events {
                    guard self.generation == id, !Task.isCancelled else { return }
                    try self.receive(event, id: id)
                }
                throw RealtimeError.transport
            } catch {
                guard self.generation == id, !Task.isCancelled else { return }
                self.connectionFailed(error as? RealtimeError ?? .transport)
            }
        }
        if recovering { status = "Listening on this Mac · Reconnecting to \(cloudProvider.name)…" }
    }

    private func connectionFailed(_ error: RealtimeError, finishLocalUtterance: Bool = true) {
        guard active, !localOnly || phase == .draining else { return }
        Diagnostics.log("realtime", ["failure": String(describing: error), "phase": String(describing: phase)])
        let fallback = nativeTurn == .awaiting
        resetNativeTurn()
        connected = false
        videoStarted = false
        waitingAudio.removeAll()
        video?.cancel()
        connection?.cancel()
        feed.stop()
        peer?.close()
        peer = nil
        if phase == .draining {
            saveDraft(unavailable: "The connection closed while finishing.")
            return
        }
        guard phase == .listening, validTarget else {
            stop(cloudProvider.describe(error))
            return
        }
        let startFallbackTask = fallback && finishLocalUtterance && request != nil && LiveUtterance.command(partial) != nil
        if let retry = reconnect, error.canReconnect, !fallback {
            reconnect = nil
            retry()
            return
        }
        reconnect = nil
        guard request != nil else {
            saveDraft(unavailable: cloudProvider.describe(error))
            return
        }
        startLocalOnly()
        switch error {
        case .helper(let code) where [41, 42, 43, 44, 46, 49].contains(code):
            status = "Listening on this Mac · " + cloudProvider.describe(error)
        default:
            status = "Listening on this Mac · \(cloudProvider.name) unavailable"
        }
        if startFallbackTask { submitUtterance(partial, restartRecognition: true) }
    }

    private func startLocalOnly() {
        privacyStatus = nil
        waitingAudio.removeAll()
        localOnly = true
        video = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                if !self.validTarget {
                    if self.automaticCommands, self.request != nil { self.releaseWindow() }
                    else { self.stop(RealtimeError.target.localizedDescription); return }
                }
            }
        }
    }

    /// Keep local speech running when the visible app changes. A new window is
    /// eligible for task grounding, but never inherits the previous video grant.
    private func releaseWindow() {
        resetNativeTurn()
        connection?.cancel()
        reconnect = nil
        video?.cancel()
        feed.stop()
        peer?.close()
        peer = nil
        connected = false
        warmControls?.cancel()
        initialControls = nil
        locatedAnchor = nil
        lookup?.cancel()
        scroll?.cancel()
        marker.hide()
        window = nil
        scope = nil
        bounds = nil
        targetName = "This Mac"
        startLocalOnly()
        status = "Listening on this Mac · Window sharing ended"
    }

    func simulateRecoveryForTest() {
        guard CommandLine.arguments.contains("--realtime-hardware-test") else { return }
        connectionFailed(.helper(48))
    }

    private var validTarget: Bool {
        if desktopVoice { return LocalMode.isOn && AgentSettings.screenEnabled && window == nil && scope == nil }
        guard let window, let bounds, let scope, LocalMode.isOn, AgentSettings.screenEnabled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
              window.bounds() == bounds, (try? scope.verifyWindow()) != nil else { return false }
        return true
    }

    private func receive(_ event: RealtimeEvent, id: UUID) throws {
        switch event.kind {
        case "ready":
            guard phase == .listening, !videoStarted, validTarget else { throw RealtimeError.target }
            videoStarted = true
            if desktopVoice, cloudProvider == .google {
                connected = true
                status = "Gemini Live · Listening to audio"
                Diagnostics.log("realtime", ["readyMs": Int((ProcessInfo.processInfo.systemUptime - beganAt) * 1000), "audioOnly": true])
            } else {
                status = "Starting window video…"
            }
        case "videoReady":
            guard phase == .listening, videoStarted, validTarget else { throw RealtimeError.target }
            connected = true
            status = cloudProvider == .google ? "Gemini Live · Listening to audio"
                : (request == nil ? "OpenRouter connected · early scrolling off" : "OpenRouter connected")
            Diagnostics.log("realtime", ["readyMs": Int((ProcessInfo.processInfo.systemUptime - beganAt) * 1000)])
        case "voiceTask":
            guard cloudProvider == .google, automaticCommands, connected, phase == .listening,
                  nativeTurn == .awaiting, validTarget, LiveUtterance.command(event.text) != nil else { return }
            nativeTurn = .delivered
            submitUtterance(event.text, restartRecognition: true, fromNativeAudio: true)
        case "voiceProgress":
            if CommandLine.arguments.contains("--test-native-audio") {
                Diagnostics.log("realtime", ["nativeResponse": event.text, "elapsedMs": elapsedSinceSound() ?? -1])
            }
        case "voiceTurnComplete":
            guard cloudProvider == .google, nativeTurn == .awaiting || nativeTurn == .delivered else { return }
            let ignored = nativeTurn == .awaiting
            resetNativeTurn()
            if ignored {
                utteranceEnd?.cancel()
                partial = ""
                words = ""
                spokenWindow = nil
                beginRecognition(id: id)
            }
        case "error":
            if let code = Int32(event.text), (41...51).contains(code) { throw RealtimeError.helper(code) }
            let codes: [String: Int32] = ["invalid_api_key": 41, "insufficient_quota": 42, "permission_denied": 43, "model_not_found": 44]
            throw codes[event.text].map(RealtimeError.helper) ?? RealtimeError.model
        case "transcript":
            guard phase == .listening || phase == .draining else { return }
            guard !automaticCommands || recognizer == nil else { return }
            guard transcript.utf8.count + event.text.utf8.count <= 8192 else { throw RealtimeError.backlog }
            transcript += event.text
            if partial.isEmpty {
                words = transcript
                let instruction = quickSent ? EarlyCommand.remainingTask(words, sentScroll: true, quick: true) : words
                if let label = EarlyCommand.target(instruction) { point(label) }
            }
        case "finalTranscript", "utterance":
            guard event.text.utf8.count <= 8192 else { throw RealtimeError.backlog }
            if automaticCommands {
                guard phase == .listening, recognizer == nil else { return }
                submitUtterance(event.text.isEmpty ? transcript : event.text)
                transcript = ""
            } else if !event.text.isEmpty {
                transcript = event.text
                if partial.isEmpty { words = transcript }
            }
        case "point":
            if !words.isEmpty { point(event.text) }
        case "finished":
            guard phase == .draining else { return }
            saveDraft()
        default: throw RealtimeError.model
        }
    }

    private func pumpVideo(id: UUID) async {
        var lastSample = -Double.infinity
        var lastSend = 0.0
        var nextValidation = 0.0
        while generation == id && !Task.isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            guard desktopVoice || NSWorkspace.shared.frontmostApplication?.processIdentifier == window?.pid else {
                if automaticCommands, request != nil { releaseWindow() } else { stop(RealtimeError.target.localizedDescription) }
                return
            }
            if now >= nextValidation {
                guard validTarget else {
                    if automaticCommands, request != nil { releaseWindow() } else { stop(RealtimeError.target.localizedDescription) }
                    return
                }
                nextValidation = now + 0.2
            }
            do {
                if !connected {
                    let elapsed = now - cloudStartedAt
                    if elapsed > (cloudProvider == .google ? 10 : 18) {
                        connectionFailed(videoStarted ? .noVideo : .helper(47))
                        return
                    }
                    if elapsed > 5, request != nil, !videoStarted {
                        status = reconnect == nil ? "Listening on this Mac · Reconnecting to \(cloudProvider.name)…"
                            : "Listening on this Mac · Waiting for \(cloudProvider.name)…"
                    }
                }
                if !desktopVoice, privacyStatus != feed.videoPrivacyMessage { privacyStatus = feed.videoPrivacyMessage }
                if !desktopVoice, videoStarted, let frame = try feed.currentFrame(), frame.time > lastSample || now - lastSend >= 0.5 {
                    peer?.sendVideo(frame.value)
                    lastSample = frame.time
                    lastSend = now
                }
            } catch {
                connectionFailed(.noVideo)
                return
            }
            try? await Task.sleep(for: .milliseconds(67))
        }
    }

    private func beginListening(id: UUID, inputDevice: AudioDeviceID?) throws {
        phase = .listening
        beganAt = ProcessInfo.processInfo.systemUptime
        if !automaticCommands { armTimeout(60, error: .expired) }
        let engine = SFSpeechRecognizer()
        Diagnostics.log("realtime", ["speechPermission": SFSpeechRecognizer.authorizationStatus().rawValue,
                                      "localSpeech": engine?.supportsOnDeviceRecognition ?? false,
                                      "speechAvailable": engine?.isAvailable ?? false])
        if SFSpeechRecognizer.authorizationStatus() == .authorized,
           let engine, engine.supportsOnDeviceRecognition, engine.isAvailable {
            recognizer = engine
            beginRecognition(id: id)
        }
        status = request == nil ? "Listening · Connecting to \(cloudProvider.name)…"
            : "Listening · Say “Find Share” or “Scroll down now”"
        audioIngress.start(mic: mic) { [weak self] frame in
            guard let self, self.generation == id, self.phase == .listening else { return }
            guard !LiveSecurity.secureInput(), AXIsProcessTrusted() else {
                self.stop("Protected input or Accessibility revocation stopped Live.")
                return
            }
            do {
                let recent = frame.capturedAt.duration(to: .now) < .seconds(1)
                self.capturedFrames += 1
                let level = VoiceLevel.normalizedRMS(frame.linearPCM16)
                if level >= 0.24 { self.lastAudibleAt = frame.capturedAt }
                if frame.sequence % 2 == 0, !self.isWorking() { LiveCompanion.shared.listen(level: Double(level)) }
                if !self.voiceDetected {
                    if frame.sequence == 250 { self.microphoneQuiet = true }
                    if level >= 0.24 {
                        if self.activeSoundFrames == 0 { self.soundOnset = frame.capturedAt }
                        self.activeSoundFrames += 1
                        if self.activeSoundFrames >= 2 {
                            self.voiceDetected = true
                            self.microphoneQuiet = false
                        }
                    } else {
                        self.activeSoundFrames = 0
                        self.soundOnset = nil
                    }
                }
                if self.quick != nil {
                    self.quick?.append(frame.linearPCM16, detected: self.voiceDetected)
                    if frame.sequence >= 750 || (self.elapsedSinceSound() ?? 0) > 1500 { self.stopQuick() }
                }
                self.meter.receive(frame)
                if let request = self.request, let format = self.format,
                   let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320),
                   let samples = buffer.int16ChannelData?[0] {
                    buffer.frameLength = 320
                    frame.linearPCM16.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: PCMFrame.byteCount))
                    request.append(buffer)
                }
                if !self.localOnly, self.cloudProvider == .google, self.connected, recent {
                    try self.sendNativeAudio(frame.linearPCM16, at: frame.capturedAt, audible: level >= 0.24)
                } else if !self.localOnly, self.cloudProvider == .openrouter, recent {
                    // Local dictation keeps the whole utterance. Send a short lead-in and
                    // drop stale cloud audio during a slow connect instead of bursting it.
                    let capacity = self.request != nil || !self.partial.isEmpty ? 50 : 850
                    if !self.connected, self.waitingAudio.count >= capacity { self.waitingAudio.removeFirst() }
                    if self.connected, self.waitingAudio.count >= max(100, capacity + 20) { throw RealtimeError.backlog }
                    self.waitingAudio.append(frame.linearPCM16)
                    if self.connected { try self.flushAudio() }
                }
            } catch { self.connectionFailed(error as? RealtimeError ?? .transport) }
        }
        mic.onError = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if self.phase == .listening, !self.automaticCommands {
                    self.connection?.cancel()
                    self.connected = false
                    self.finish()
                } else { self.stop("Microphone input changed. Restart Live to use the new device.") }
            }
        }
        meter.begin()
        if let fixtureAudio, CommandLine.arguments.contains("--realtime-hardware-test") || CommandLine.arguments.contains("--desktop-voice-fixture") || CommandLine.arguments.contains("--test-live-act") {
            fixturePlayback = Task { [weak self] in
                while !Task.isCancelled, self?.quick != nil, self?.quickReady == false {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                if CommandLine.arguments.contains("--test-native-audio") {
                    while !Task.isCancelled, self?.connected == false, self?.localOnly == false {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
                let start = ContinuousClock.now
                var sequence: UInt64 = 0
                while !Task.isCancelled, let self, self.generation == id, self.phase == .listening {
                    let offset = Int(sequence) * PCMFrame.byteCount
                    self.fixtureSpeaking = offset < fixtureAudio.count
                    var bytes = Data(fixtureAudio.dropFirst(offset).prefix(PCMFrame.byteCount))
                    bytes.append(Data(count: PCMFrame.byteCount - bytes.count))
                    self.mic.onFrame?(PCMFrame(sequence: sequence, capturedAt: .now, linearPCM16: bytes))
                    sequence += 1
                    try? await Task.sleep(until: start.advanced(by: .milliseconds(Int(sequence) * 20)), clock: .continuous)
                }
            }
            return
        }
        do { try mic.start(deviceID: inputDevice) }
        catch {
            stop("Microphone unavailable. Check your sound input and try again.")
            throw error
        }
    }

    private func beginRecognition(id: UUID) {
        guard let recognizer else { return }
        let token = UUID()
        recognitionID = token
        request?.endAudio()
        recognition?.cancel()
        let audio = SFSpeechAudioBufferRecognitionRequest()
        audio.requiresOnDeviceRecognition = true
        audio.shouldReportPartialResults = true
        audio.taskHint = automaticCommands ? .dictation : .confirmation
        audio.contextualStrings = ["Bibbles", "Find", "Click", "Scroll", "support and resistance"]
        request = audio
        recognition = recognizer.recognitionTask(with: audio) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let errorCode = (error as NSError?)?.code
            Task { @MainActor in
                guard let self, self.generation == id, self.recognitionID == token else { return }
                if self.phase == .draining, let text, !text.isEmpty {
                    self.partial = text
                    return
                }
                guard self.phase == .listening else { return }
                if let text, !text.isEmpty {
                    self.recognitionRetried = false
                    self.heard(text)
                }
                if self.automaticCommands {
                    if final {
                        if self.nativeTurn == .idle { self.submitUtterance(self.partial, restartRecognition: true) }
                    } else if let errorCode {
                        Diagnostics.log("realtime", ["localRecognitionError": errorCode])
                        if self.recognitionRetried, self.cloudProvider == .google, !self.localOnly {
                            self.request = nil
                            self.recognizer = nil
                        } else if self.recognitionRetried {
                            self.stop("Speech recognition ended. Restart Live to reconnect the microphone.")
                        } else {
                            self.recognitionRetried = true
                            self.beginRecognition(id: id)
                        }
                    }
                } else if final || errorCode != nil {
                    self.request = nil
                    self.scroll?.cancel()
                    if self.localOnly { self.finish() }
                    else if self.connected { self.status = "OpenRouter connected · early scrolling off" }
                }
            }
        }
    }

    private func submitUtterance(_ value: String, restartRecognition: Bool = false, fromNativeAudio: Bool = false) {
        guard automaticCommands, phase == .listening else { return }
        utteranceEnd?.cancel()
        earlyPress?.cancel()
        earlyPress = nil
        var task = EarlyCommand.remainingTask(value, sentScroll: sentScroll, quick: quickSent)
        if pressedLabel != nil {
            task = earlyPressAccepted ? EarlyCommand.navigationRemainder(value) : ""
            pressedLabel = nil
        } else if let prefix = EarlyCommand.navigationPrefix(task), !prefix.suffix.isEmpty {
            task = "Click " + prefix.label + " then " + prefix.suffix
        }
        let elapsed = elapsedSinceSound()
        let originalWindow = fromNativeAudio ? nativeWindow : (recognizer == nil ? window : spokenWindow)
        spokenWindow = nil
        scroll?.cancel()
        scroll = nil
        lookup?.cancel()
        proposedLabel = ""
        locatedAnchor = nil
        partial = ""
        transcript = ""
        early = EarlyCommand()
        let scrolled = sentScroll
        sentScroll = false
        quickSent = false
        if restartRecognition { beginRecognition(id: generation) }
        guard let command = LiveUtterance.command(task) else {
            if scrolled { status = "Scroll sent · Listening" }
            else if !task.isEmpty { status = "Didn’t catch a complete command · Try again" }
            return
        }
        stopQuick()
        words = value
        let focused = ScreenTaskWindow.capture()
        guard (!fromNativeAudio && originalWindow == nil) || originalWindow == focused || AgentVoiceCommand.parse(command) == .stop else {
            status = "Window changed · Repeat your command in the new window"
            return
        }
        marker.hide()
        Diagnostics.log("realtime", ["voiceDispatchMs": elapsed ?? -1, "automatic": true,
                                      "source": fromNativeAudio ? "geminiAudio" : "speech"])
        status = onCommand?(command, focused) ?? "Listening"
    }

    private func flushAudio() throws {
        guard let peer else { throw RealtimeError.transport }
        for _ in 0..<min(2, waitingAudio.count) {
            guard let packet = waitingAudio.first, try peer.sendAudioIfReady(packet) else { return }
            waitingAudio.removeFirst()
        }
    }

    private func sendNativeAudio(_ pcm: Data, at time: ContinuousClock.Instant, audible: Bool) throws {
        guard let peer else { throw RealtimeError.transport }
        switch nativeTurn {
        case .idle:
            nativePreroll.append(pcm)
            if nativePreroll.count > 8 { nativePreroll.removeFirst() }
            // An utterance that started before cloud readiness belongs to local speech.
            guard audible, partial.isEmpty else { return }
            nativeTurn = .recording
            nativeBegan = time
            nativeWindow = ScreenTaskWindow.capture()
            try peer.send(Data("voiceStart".utf8), binary: false)
            for packet in nativePreroll { try peer.send(packet) }
            nativePreroll.removeAll(keepingCapacity: true)
        case .recording:
            if lastAudibleAt.duration(to: time) >= .milliseconds(320) {
                nativeTurn = .awaiting
                try peer.send(Data("voiceEnd".utf8), binary: false)
                if CommandLine.arguments.contains("--test-native-audio") {
                    Diagnostics.log("realtime", ["nativeAudioEndedMs": elapsedSinceSound() ?? -1])
                }
                let id = generation
                nativeDeadline = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(2400))
                    guard !Task.isCancelled, let self, self.generation == id else { return }
                    if self.nativeTurn == .awaiting, LiveUtterance.command(self.partial) != nil {
                        self.nativeAudioUnavailable()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(1700))
                    guard !Task.isCancelled, self.generation == id, self.nativeTurn != .idle else { return }
                    self.nativeAudioUnavailable()
                }
            } else if let nativeBegan, nativeBegan.duration(to: time) >= .seconds(35) {
                nativeAudioUnavailable()
            } else {
                try peer.send(pcm)
            }
        case .awaiting, .delivered:
            // Never associate a delayed cloud response with a new utterance.
            if audible { nativeAudioUnavailable(finishLocalUtterance: false) }
        }
    }

    private func resetNativeTurn() {
        nativeDeadline?.cancel()
        nativeDeadline = nil
        nativeTurn = .idle
        nativeBegan = nil
        nativeWindow = nil
        nativePreroll.removeAll(keepingCapacity: true)
    }

    private func nativeAudioUnavailable(finishLocalUtterance: Bool = true) {
        reconnect = nil
        connectionFailed(.model, finishLocalUtterance: finishLocalUtterance)
    }

    private func heard(_ text: String) {
        if !text.isEmpty, firstPartialMs == nil, let elapsed = elapsedSinceSound() {
            firstPartialMs = elapsed
            Diagnostics.log("realtime", ["firstLocalPartialMs": elapsed])
        }
        if firstMarkMs != nil, !wordsAtMark.isEmpty,
           text.lowercased().hasPrefix(wordsAtMark.lowercased() + " ") {
            continuedAfterMark = true
        }
        if automaticCommands, partial.isEmpty { spokenWindow = ScreenTaskWindow.capture() }
        if text != partial { lastTextAt = .now }
        partial = text
        words = text
        if automaticCommands {
            utteranceEnd?.cancel()
            let id = generation
            let token = recognitionID
            utteranceEnd = Task { [weak self] in
                while !Task.isCancelled, let self, self.generation == id, self.recognitionID == token,
                      self.phase == .listening {
                    let quietFrom = max(self.lastAudibleAt, self.lastTextAt)
                    let settles = self.pressedLabel != nil && (EarlyCommand.navigationPrefix(self.partial)?.suffix.isEmpty ?? true)
                        ? 1200 : 500
                    let deadline = quietFrom.advanced(by: .milliseconds(settles))
                    if ContinuousClock.now < deadline {
                        try? await Task.sleep(until: deadline, clock: .continuous)
                        continue
                    }
                    if self.nativeTurn == .idle, LiveUtterance.command(self.partial) != nil || self.sentScroll {
                        self.submitUtterance(self.partial, restartRecognition: true)
                    }
                    return
                }
            }
        }
        guard !desktopVoice, !isWorking(), !(connected && cloudProvider == .google) else { return }
        if automaticCommands, pressedLabel == nil, earlyPress == nil,
           let prefix = EarlyCommand.navigationPrefix(text) {
            prepareEarlyPress(prefix.label)
        }
        let instruction = quickSent ? EarlyCommand.remainingTask(text, sentScroll: true, quick: true) : text
        if let label = EarlyCommand.target(instruction) { point(label) }
        // A partial "click" can locate a target, never authorize a press.
        if let label = ScreenDecider.namedTarget(instruction) { point(label) }
        guard !dryRun, !early.consumed else { return }
        guard EarlyCommand.direction(text) != nil else {
            scroll?.cancel()
            scroll = nil
            return
        }
        guard scroll == nil else { return }
        scroll = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.phase == .listening, self.validTarget,
                  let delta = self.early.take(self.partial), let bounds = self.bounds, let scope = self.scope else { return }
            self.postScroll(delta, bounds: bounds, scope: scope)
        }
    }

    private func prepareEarlyPress(_ label: String) {
        guard let scope, let top = NSScreen.screens.first?.frame.maxY, validTarget else { return }
        if CommandLine.arguments.contains("--test-early-nav") { Diagnostics.log("realtime", ["earlyPrefixRecognized": true]) }
        let cached = locatedAnchor.flatMap { $0.label.caseInsensitiveCompare(label) == .orderedSame ? $0 : nil }
        let token = recognitionID
        earlyPress = Task { [weak self] in
            defer {
                if self?.recognitionID == token { self?.earlyPress = nil }
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let anchor: ScreenControlAnchor?
            if let cached { anchor = cached }
            else { anchor = try? await scope.observe(matching: label).matchingControl(named: label) }
            guard let self, !Task.isCancelled else { return }
            guard let anchor, anchor.role == "AXButton",
                  ScreenSafety.blockedWord(in: anchor.label) == nil, ScreenSafety.neverWord(in: anchor.label) == nil,
                  let rect = await Task.detached(operation: { anchor.visibleFrame(primaryTop: top) }).value else {
                Diagnostics.log("realtime", ["earlyPressCheck": "target not verified"])
                return
            }
            guard !Task.isCancelled, self.validTarget, self.phase == .listening, !self.isWorking(),
                  self.pressedLabel == nil else { return }
            guard let current = EarlyCommand.navigationPrefix(self.partial),
                  current.label.caseInsensitiveCompare(label) == .orderedSame,
                  AgentVoiceCommand.parse(current.suffix) != .stop else {
                Diagnostics.log("realtime", ["earlyPressCheck": "speech revised"])
                return
            }
            self.pressedLabel = label // Even an uncertain AX outcome must never be replayed.
            let before = self.elapsedSinceSound() ?? -1
            let accepted = ScreenAX.press(anchor.element)
            self.earlyPressAccepted = accepted
            self.status = accepted ? "Navigation sent · Listening" : "Couldn’t verify the navigation press"
            Diagnostics.log("realtime", ["earlyPressMs": before, "accepted": accepted, "duringFixture": self.fixtureSpeaking])
            if accepted {
                LiveCompanion.shared.working(at: CGPoint(x: rect.midX, y: rect.midY), label: anchor.label)
            }
        }
    }

    private func stopQuick() {
        quick?.stop()
        quick = nil
        quickReady = false
    }

    private func postScroll(_ delta: Int32, bounds: CGRect, scope: WindowGuideTarget) {
        guard !dryRun, !isWorking() else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard !LiveSecurity.secureInput(), AXIsProcessTrusted(), LiveSecurity.onDisplay(center),
              let hit = ScreenControlAnchor.hitTest(center),
              let owner = FormFieldScanner.element(hit, kAXWindowAttribute),
              scope.matchesWindow(owner), validTarget,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: delta, wheel2: 0, wheel3: 0) else {
            status = "Listening · Couldn’t verify the scroll target."
            return
        }
        warmControls?.cancel()
        initialControls = nil
        locatedAnchor = nil
        lookup?.cancel()
        proposedLabel = ""
        marker.hide()
        if let top = NSScreen.screens.first?.frame.maxY {
            LiveCompanion.shared.working(at: CGPoint(x: center.x, y: top - center.y), label: "Scroll")
        }
        event.location = center
        event.post(tap: .cghidEventTap)
        self.sentScroll = true
        self.status = "Listening · One scroll sent"
    }

    private func point(_ label: String) {
        guard phase == .listening, !isWorking(), !label.isEmpty, label.count <= 80,
              label != proposedLabel, let scope, let top = NSScreen.screens.first?.frame.maxY else { return }
        proposedLabel = label
        lookup?.cancel()
        marker.hide()
        let cached = try? initialControls?.matchingControl(named: label)
        lookup = Task { [weak self] in
            var anchor = cached
            var rect = await Task.detached { cached?.visibleFrame(primaryTop: top) }.value
            if rect == nil, !Task.isCancelled, let observation = try? await scope.observe(matching: label),
               let found = try? observation.matchingControl(named: label) {
                anchor = found
                rect = await Task.detached { found.visibleFrame(primaryTop: top) }.value
            }
            guard !Task.isCancelled, let self, let rect, let anchor, self.phase == .listening,
                  self.validTarget, top == NSScreen.screens.first?.frame.maxY else { return }
            self.locatedAnchor = anchor
            let point = CGPoint(x: rect.midX, y: rect.midY)
            if self.dryRun {
                LiveCompanion.shared.preview(at: point, label: anchor.label)
            } else {
                self.marker.show(rect: rect, from: NSEvent.mouseLocation)
                _ = anchor
                LiveCompanion.shared.working(at: point, label: anchor.label)
            }
            let marked = self.dryRun ? LiveCompanion.shared.phase == .preview : self.marker.visibleBounds != nil
            if marked, self.firstMarkMs == nil, let elapsed = self.elapsedSinceSound() {
                self.firstMarkMs = elapsed
                self.firstMarkedLabel = anchor.label
                self.wordsAtMark = self.partial
                Diagnostics.log("realtime", ["firstVisibleMarkMs": elapsed])
            }
        }
    }

    func finish() {
        if automaticCommands { cancel(); return }
        guard phase == .listening else { cancel(); return }
        LiveCompanion.shared.thinking()
        if !connected {
            let id = generation
            phase = .draining
            connection?.cancel()
            peer?.close()
            endCapture()
            status = "Finishing on this Mac…"
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.generation == id else { return }
                self.saveDraft(unavailable: "No transcript yet. Try speaking again.")
            }
            return
        }
        phase = .draining
        status = "Finishing transcription…"
        endCapture()
        armTimeout(5 + waitingAudio.count / 200, error: .expired)
        let id = generation
        Task { [weak self] in
            guard let self else { return }
            do {
                while self.generation == id && !self.waitingAudio.isEmpty {
                    try self.flushAudio()
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard self.generation == id else { return }
                guard let peer = self.peer else { throw RealtimeError.transport }
                try peer.send(Data("finish".utf8), binary: false)
            } catch { if self.generation == id { self.connectionFailed(error as? RealtimeError ?? .transport) } }
        }
    }

    private func saveDraft(unavailable: String = "No speech detected.") {
        let best = [partial, transcript, words].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .max(by: { $0.count < $1.count }) ?? ""
        words = best
        draft = EarlyCommand.remainingTask(best, sentScroll: sentScroll, quick: quickSent)
        let message = sentScroll ? "Scroll sent. Review any remaining words."
            : best.isEmpty ? unavailable : dryRun ? "Review your words, then preview the task." : "Review your words, then submit to Act."
        stop(message, keepWords: true)
    }

    private func armTimeout(_ seconds: Int, error: RealtimeError) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            if self.phase == .listening { self.finish() }
            else if self.phase == .draining { self.saveDraft(unavailable: error.localizedDescription) }
            else { self.stop(error.localizedDescription) }
        }
    }

    private func endCapture() {
        resetNativeTurn()
        stopQuick()
        quickScrollEnabled = false
        warmControls?.cancel()
        warmControls = nil
        initialControls = nil
        locatedAnchor = nil
        fixturePlayback?.cancel()
        fixturePlayback = nil
        fixtureSpeaking = false
        fixtureAudio = nil
        meter.end()
        audioIngress.stop()
        mic.stop()
        mic.onFrame = nil
        request?.endAudio()
        request = nil
        if phase != .draining {
            recognition?.cancel()
            recognition = nil
            recognizer = nil
        }
        video?.cancel()
        scroll?.cancel()
        scroll = nil
        lookup?.cancel()
        earlyPress?.cancel()
        earlyPress = nil
        marker.hide()
        feed.stop()
    }

    func clear() {
        cancel()
        draft = ""
        words = ""
        status = ""
        partial = ""
        transcript = ""
    }

    func cancel() {
        if active { stop("Live stopped.") }
    }

    private func startManagedGemini(target: ScreenTaskWindow?, inputDevice: AudioDeviceID?, directKey: String? = nil,
                                    qwenKey: String? = nil, vertex: Bool = false) {
        let direct = directKey != nil || qwenKey != nil
        let brand = qwenKey != nil ? "Qwen Live" : "Gemini Live"
        // A direct Live session does the task itself; the agent isn't used.
        let actions = direct ? LiveActions() : nil
        let input = inputDevice ?? (useBuiltInMicrophone ? HardwareTestAudio.device(scope: kAudioObjectPropertyScopeInput) : nil)
        if useBuiltInMicrophone && input == nil {
            stop("Built-in microphone unavailable. Select System default and retry.")
            return
        }
        replyCaption = ""
        usingManagedGemini = true
        desktopVoice = !managedGeminiShareScreen
        targetName = desktopVoice ? "Microphone only" : (!direct ? target?.appName ?? "Selected window" : "Window in front")
        phase = .connecting
        armSafetyMonitor()
        status = "Connecting to \(brand)…"
        LiveCompanion.shared.thinking()
        let id = UUID()
        generation = id
        let adapter = GeminiLiveAdapter(mic: mic, feed: feed, marker: marker) { [weak self] event in
            guard let self, self.generation == id else { return }
            switch event {
            case .ready:
                self.connected = true
                if direct { Diagnostics.log("realtime", ["liveDirectReady": brand]) }
                self.phase = .listening
                self.status = self.desktopVoice ? "\(brand) · Mic only" : "\(brand) · Listening · Say a task"
                self.privacyStatus = self.desktopVoice ? nil : (!direct ? "Sharing this window with Gemini" : "Sharing the window in front with \(brand) · password boxes hidden")
                self.meter.begin()
                self.onActivityChanged?()
            case .caption(let text):
                self.words = String((self.words + text).suffix(2400))
                if text.hasPrefix("\n") { self.replyCaption = "" }
                self.replyCaption = String((self.replyCaption + text).suffix(2400))
                self.onCaption?()
            case .microphone(let frame):
                self.meter.receive(frame)
                if frame.sequence.isMultiple(of: 3) {
                    LiveCompanion.shared.listen(level: Double(VoiceLevel.normalizedRMS(frame.linearPCM16)))
                }
            case .screenEnded(let message):
                self.desktopVoice = true
                self.targetName = "Microphone only"
                self.privacyStatus = nil
                self.status = message + " · Mic still live"
            case .ended(let message):
                self.stop(message, keepWords: true)
            }
        }
        actions?.escapeCapture = { [weak self] on in self?.escapeCapture(on) }
        actions?.onStep = { [weak self] step in
            guard let self, self.generation == id else { return }
            self.status = "\(brand) · " + step
        }
        adapter.onAppPlan = { [weak self] text in
            guard actions == nil, let self, self.generation == id, self.automaticCommands, self.phase == .listening else { return false }
            return self.onAppPlan?(text) == true
        }
        adapter.mayPerformEarly = { [weak self] in
            guard let self else { return false }
            return self.generation == id && self.phase == .listening && !self.isWorking()
        }
        adapter.onDesktopTask = { [weak self] text, window in
            guard actions == nil, let self, self.generation == id, self.automaticCommands, self.phase == .listening,
                  !self.isWorking(), LocalMode.isOn,
                  AgentSettings.screenEnabled || AgentSettings.appsEnabled || AgentSettings.filesEnabled else { return false }
            guard let status = self.onCommand?(text, window), !status.isEmpty else { return false }
            self.status = status
            return true
        }
        managedGemini = adapter
        if (CommandLine.arguments.contains("--test-native-audio") || CommandLine.arguments.contains("--fixture-live-voice")), let fixtureAudio {
            adapter.fixtureAudio = fixtureAudio
        }
        adapter.start(window: target, share: managedGeminiShareScreen, inputDevice: input, directKey: directKey,
                      qwenKey: qwenKey, vertex: vertex, actions: actions)
        onActivityChanged?()
    }

    /// GPT-Live-1.2 listens and talks; GPT Sol (medium effort) does the task with the Live tools.
    /// Microphone and speaker go through WebRTC (the system's default devices).
    private func startGPTLive(key: String) {
        // The voice in use: GPT-Live, or Realtime Mini in a pair of the cascade that has it.
        let brand = { [weak self] in self?.gptLive?.voiceName ?? "GPT-Live" }
        let actions = LiveActions()
        replyCaption = ""
        usingManagedGemini = true
        desktopVoice = !managedGeminiShareScreen
        targetName = desktopVoice ? "Microphone only" : "Window in front"
        phase = .connecting
        // With deep sleep a Live run can last a working day: nothing is billed or sent while it sleeps.
        armSafetyMonitor(limit: LiveSleepSettings.enabled ? .seconds(8 * 3_600) : .seconds(20 * 60))
        status = "Connecting to \(brand())…"
        LiveCompanion.shared.thinking()
        let id = UUID()
        generation = id
        let adapter = GPTLiveAdapter(feed: feed) { [weak self] event in
            guard let self, self.generation == id else { return }
            switch event {
            case .ready:
                self.connected = true
                Diagnostics.log("realtime", ["liveDirectReady": brand()])
                self.phase = .listening
                self.status = self.desktopVoice ? "\(brand()) · Mic only" : "\(brand()) · Listening · Say a task"
                self.privacyStatus = self.desktopVoice ? nil : self.gptLivePrivacy(brand())
                // GPT-Live hears the mic itself (WebRTC): no mic frames come here to turn the
                // "Thinking" shown while connecting into the listening look, so it stayed on screen.
                LiveCompanion.shared.idle()
                self.onActivityChanged?()
            case .caption(let text):
                self.words = String((self.words + text).suffix(2400))
                if text.hasPrefix("\n") { self.replyCaption = "" }
                self.replyCaption = String((self.replyCaption + text).suffix(2400))
                self.onCaption?()
            case .microphone:
                break
            case .screenEnded(let message):
                self.desktopVoice = true
                self.targetName = "Microphone only"
                self.privacyStatus = nil
                self.status = message + " · Mic still live"
            case .ended(let message):
                self.stop(message, keepWords: true)
            }
        }
        actions.escapeCapture = { [weak self] on in self?.escapeCapture(on) }
        actions.onStep = { [weak self] step in
            guard let self, self.generation == id else { return }
            self.status = "\(brand()) · " + step
        }
        adapter.onRest = { [weak self] rest in
            guard let self, self.generation == id else { return }
            self.rest(rest, brand: brand())
        }
        gptLive = adapter
        adapter.start(key: key, share: managedGeminiShareScreen, actions: actions)
        if adapter.cascadeWorker != nil { status = "Connecting to \(brand())…" }
        onActivityChanged?()
    }

    /// The notch while GPT-Live sleeps, hears the user, wakes and is awake again.
    private func rest(_ rest: GPTLiveAdapter.Rest, brand: String) {
        switch rest {
        case .asleep(let hint):
            restStatus = hint.map { "Sleeping · " + $0 } ?? "Sleeping · say anything to wake Bibbles"
            privacyStatus = nil
            words = ""
            replyCaption = ""
            status = "\(brand) · Sleeping"
            LiveCompanion.shared.hide()
        case .hearing:
            restStatus = "Listening…"
            LiveCompanion.shared.idle()
        case .waking:
            restStatus = "Waking…"
            LiveCompanion.shared.thinking()
        case .awake:
            restStatus = nil
            privacyStatus = desktopVoice ? nil : gptLivePrivacy(brand)
            status = desktopVoice ? "\(brand) · Mic only" : "\(brand) · Listening · Say a task"
            LiveCompanion.shared.idle()
        }
        onActivityChanged?()
    }

    /// Who gets the window in front: GPT-Live all the time, or, in the cascade, the model that does the tasks.
    private func gptLivePrivacy(_ brand: String) -> String {
        gptLive?.cascadeWorker.map { "\($0) sees the window in front only during a task · password boxes hidden" }
            ?? "Sharing the window in front with \(brand) · password boxes hidden"
    }

    /// Permission revocation has no public notification; a low-rate timer complements
    /// immediate input/capture checks. Sleep and display changes have explicit notifications.
    private func armSafetyMonitor(limit: Duration = .seconds(20 * 60)) {
        disarmSafetyMonitor()
        let deadline = ContinuousClock.now + limit
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                // Asleep, GPT-Live sees and sends nothing: a password box doesn't stop it (it won't wake until it's done).
                let resting = self.gptLive?.isResting == true
                if ContinuousClock.now >= deadline { self.stop("Live session time limit reached. Start Live again.") }
                else if !AXIsProcessTrusted() || (!resting && LiveSecurity.secureInput()) {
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
    /// When a display really changed, GPT-Live (which reads the window in front and the screens afresh for every
    /// picture and every step) goes on too, with its controls read again; the other Live voices stop, as before.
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
            if let gptLive = self.gptLive {
                Diagnostics.log("realtime", ["displayChange": "displays", "action": "followed",
                                             "displays": now.screens.count, "before": before])
                gptLive.displaysChanged()
            } else {
                Diagnostics.log("realtime", ["displayChange": "displays", "action": "stopped",
                                             "displays": now.screens.count, "before": before])
                self.stop("Display configuration changed. Restart Live to refresh coordinates.")
            }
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
        managedGemini?.stop()
        managedGemini = nil
        gptLive?.stop()
        gptLive = nil
        usingManagedGemini = false
        generation = UUID()
        phase = .idle
        connected = false
        localOnly = false
        waitingAudio.removeAll()
        timeout?.cancel()
        connection?.cancel()
        reconnect = nil
        endCapture()
        peer?.close()
        peer = nil
        utteranceEnd?.cancel()
        utteranceEnd = nil
        desktopVoice = false
        window = nil
        scope = nil
        bounds = nil
        privacyStatus = nil
        restStatus = nil
        if !keepWords { words = "" }
        if message == "Live stopped." { LiveCompanion.shared.hide() }
        else if keepWords && (!draft.isEmpty || sentScroll) {
            LiveCompanion.shared.done(draft.isEmpty ? "Scroll sent" : "Draft ready")
        } else { LiveCompanion.shared.failed(message) }
        status = message
        onActivityChanged?()
    }
}
#endif

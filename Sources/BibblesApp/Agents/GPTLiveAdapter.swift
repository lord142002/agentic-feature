#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation
import WebRTC

/// GPT-Live's events channel. Text only; audio and the window picture are media tracks.
private final class GPTLiveChannel: NSObject, RTCDataChannelDelegate {
    let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var failed = false
    var hasFailed: Bool { lock.withLock { failed } }

    private func abort() {
        lock.withLock { failed = true }
        continuation.finish()
    }

    init(_ continuation: AsyncStream<Data>.Continuation) {
        self.continuation = continuation
    }

    func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        switch channel.readyState {
        case .open: continuation.yield(Data(#"{"type":"bibbles.channel_open"}"#.utf8))
        case .closed: abort()
        default: break
        }
    }

    func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, buffer.data.count <= 512_000 else { abort(); return }
        if case .dropped = continuation.yield(buffer.data) { abort() }
    }
}

/// One WebRTC connection straight to OpenAI: the microphone and GPT-Live's voice go through
/// WebRTC's own audio (with its echo cancelling), the window picture as a video track, and the
/// events on the "oai-events" channel. The key is only sent to api.openai.com.
@MainActor
final class GPTLivePeer {
    private let connection: RTCPeerConnection
    private let channel: RTCDataChannel
    /// None in a session that never shows the screen (the cascade's).
    private var video: (source: RTCVideoSource, capturer: RTCVideoCapturer)?
    private let delegate: GPTLiveChannel
    private var closed = false
    let events: AsyncStream<Data>
    var hasFailed: Bool { delegate.hasFailed }

    /// Why OpenAI didn't start the session.
    private(set) var refusedStatus: Int?
    private(set) var refusedBody = Data()

    init(video withVideo: Bool = true) throws {
        let factory = RealtimePeer.factory
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: constraints, delegate: nil),
              let channel = connection.dataChannel(forLabel: GPTLive.channel, configuration: RTCDataChannelConfiguration())
        else { throw RealtimeError.transport }
        self.connection = connection
        self.channel = channel
        let audio = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "microphone")
        guard connection.add(audio, streamIds: ["live"]) != nil else { throw RealtimeError.transport }
        if withVideo {
            let source = factory.videoSource(forScreenCast: true)
            video = (source, RTCVideoCapturer(delegate: source))
            let track = factory.videoTrack(with: source, trackId: "window")
            guard connection.add(track, streamIds: ["live"]) != nil else { throw RealtimeError.transport }
        }
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(withVideo ? 64 : 512))
        events = pair.stream
        delegate = GPTLiveChannel(pair.continuation)
        channel.delegate = delegate
    }

    /// The offer, once ICE has gathered (1.5 s at most). After a sleep it is made while the user is still speaking,
    /// so waking doesn't wait for it. Making it doesn't open the microphone (that happens once connected).
    func offer() async throws -> String {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer = try await connection.offer(for: constraints)
        try await connection.setLocalDescription(offer)
        for _ in 0..<75 where connection.iceGatheringState != .complete {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !closed, let sdp = connection.localDescription?.sdp else { throw RealtimeError.transport }
        return sdp
    }

    /// Sends the offer with the session settings; nil when it started, otherwise why not.
    func connect(key: String, body: [String: Any]) async throws -> String? {
        var request = URLRequest(url: GPTLive.endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try GPTLive.bodyData(body)
        return try await connect(request, answer: GPTLive.answerSDP, refusal: GPTLive.refusal)
    }

    /// Sends the offer; nil when the session started, otherwise why not.
    func connect(_ request: URLRequest, answer read: (Data) -> String?, refusal: (Int, Data) -> String) async throws -> String? {
        try Task.checkCancellation()
        guard !closed else { throw RealtimeError.transport }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, [429, 503].contains(http.statusCode),
           let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "1"),
           delay.isFinite, (0...3).contains(delay) {
            try await Task.sleep(for: .seconds(delay))
            try Task.checkCancellation()
            guard !closed else { throw RealtimeError.transport }
            (data, response) = try await session.data(for: request)
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            refusedStatus = status
            refusedBody = data
            return refusal(status, data)
        }
        guard !closed, let answer = read(data) else { return "GPT-Live sent an answer Bibbles can't read." }
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        return nil
    }

    func sendVideo(_ pixels: CVPixelBuffer) {
        guard !closed, let video else { return }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        video.source.capturer(video.capturer, didCapture: frame)
    }

    @discardableResult
    func send(_ event: [String: Any]) -> Bool {
        guard !closed, channel.readyState == .open, channel.bufferedAmount < 1_000_000,
              let data = try? JSONSerialization.data(withJSONObject: event) else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func close() {
        guard !closed else { return }
        closed = true
        delegate.continuation.finish()
        channel.delegate = nil
        channel.close()
        connection.close()
    }
}

/// Live mode with GPT-Live-1.2 as the voice and GPT Sol (medium effort) as its backend: GPT-Live
/// talks with the user and hands each Mac task to Sol, which calls the same Live tools Gemini and
/// Qwen use. Bibbles runs every call with its own executor and checks (send, buy, delete still ask).
///
/// Deep sleep (Settings → Developer → Live): after a quiet spell with no task working, the session is
/// closed, so nothing is billed or sent, and Silero VAD listens on the Mac. When the user speaks, what they
/// said is written out (any language) and a new session starts with the conversation so far and that request.
///
/// The cascade (Settings → Developer → Live cascade, off by default): MiniMax does the tasks instead of Sol, asked by
/// Bibbles itself (`LiveMiniRun`). Its other pairs have Realtime Mini hear and speak instead of GPT-Live, over the same
/// kind of connection (`LiveRealtimeFlow`), and Haiku 5.5 or GPT-6.1 Terra may do the tasks instead of MiniMax.
@MainActor
final class GPTLiveAdapter {
    /// Live between tasks, for the notch.
    enum Rest: Equatable {
        case awake
        /// No session is open; Bibbles listens on the Mac. A hint says why the last words didn't wake it.
        case asleep(hint: String?)
        /// The user is speaking while Live sleeps.
        case hearing
        /// Writing out what they said and starting a session.
        case waking
    }

    var onRest: (Rest) -> Void = { _ in }
    /// No OpenAI session is open: Live sleeps, or is waking.
    private(set) var isResting = false

    private let feed: LiveWindowFeed
    private let notify: (GeminiLiveAdapter.Event) -> Void
    private var key = ""
    private var actions: LiveActions?
    private var share = false
    private var closed = false
    private var announcedReady = false

    // One awake session.
    private var peer: GPTLivePeer?
    private var receive: Task<Void, Never>?
    private var screenTask: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var calls = GPTLiveCalls()
    private var argumentFragments = LiveToolFragments()
    private var ready = false
    /// A session is being opened and isn't ready yet.
    private var connecting = false
    private var window: ScreenTaskWindow?
    private var windowBounds: CGRect?
    private var lastFrame = 0.0
    private var captureFailures = 0
    private var lastSent = Date.distantPast
    private var lastPrepare = Date.distantPast
    private var speaking = false
    private var bill = GPTLiveBill()
    private var sessionStarted = Date()
    private var delegations = 0
    private var toolCalls = 0
    /// The backend is on a task (from its delegation to its last answer).
    private var delegationOpen = false
    private var lastWork = Date.distantPast
    /// This session started from words heard while asleep, and nobody has spoken or answered in it yet.
    private var wokeQuietly = false
    private var answered = false
    /// The cache anchor this session sent (its event id), until OpenAI refuses it.
    private var anchorID: String?

    // The whole run.
    private var backend = GPTLive.backendModel
    private var fellBack = false
    /// Where the backend reads the long tool guides: in the tools (cached), unless OpenAI refused them there.
    private var guideLayout = LiveActions.GuideLayout.fields
    /// Each session starts the backend's input with the cache anchor, unless OpenAI refused it.
    private var anchorAllowed = !UserDefaults.standard.bool(forKey: GPTLive.anchorRefusedKey)
    private var history = LiveHistory()
    private var idle = LiveIdleClock(limit: LiveSleepSettings.after)
    private var strictness = LiveWakeStrictness()
    private var sleepEnabled = false
    private var sleeper: LiveSleeper?
    private var rest = Rest.awake
    private var prewarm: (peer: GPTLivePeer, offer: Task<String, Error>)?
    private var audioWatch: Task<Void, Never>?
    private var transcribing: Task<Void, Never>?
    private var otherAudioAtOnset = false
    private var missedWakes = 0
    /// Sessions in a row that didn't start after a wake.
    private var failedWakes = 0
    private var runStarted = Date()
    private var asleepSince: Date?
    private var asleepSeconds = 0.0
    private var wakes = 0
    private var emptyWakes = 0
    private var runCost = 0.0

    // The cascade; all nil or false without it.
    private var mini: LiveMiniRun?
    /// Whether this session is the cascade's (it has no picture of the screen, and MiniMax does its tasks).
    private var miniSession = false
    private var miniStep: String?
    private var worker = LiveWorker.miniMax
    /// Who gets the window's pictures in the cascade; nil without it.
    var cascadeWorker: String? { mini == nil ? nil : worker.shortName }
    /// Realtime Mini hears and speaks in this run; `realtime` is its session.
    private var usesRealtime = false
    private var realtime: LiveRealtimeFlow?
    private var realtimeForm = LiveRealtime.Form.full
    /// What a session of it starts with after a sleep, sent once it is open.
    private var realtimeInput: [[String: Any]]?
    private var settling: Task<Void, Never>?
    /// Who the user talks to, for the notch.
    var voiceName: String { usesRealtime ? "Realtime Mini" : "GPT-Live" }
    private var web: URLSession?
    /// How long this session's MiniMax answers took, for its own line in the cost log.
    private var miniSeconds = 0.0, miniCalls = 0
    /// Why the cascade isn't on, for the notch once Live is ready.
    private var cascadeNote: String?

    /// Writing out the words heard while asleep, until the next session's cost line takes it.
    private var wakeCost = 0.0

    /// A woken session that nobody speaks in, and that answers nothing, sleeps again after this.
    static let quietWakeLimit: TimeInterval = 15
    /// A task with no sign from the backend for this long no longer keeps Live awake.
    static let silentTaskLimit: TimeInterval = 120

    init(feed: LiveWindowFeed, notify: @escaping (GeminiLiveAdapter.Event) -> Void) {
        self.feed = feed
        self.notify = notify
    }

    func start(key: String, share: Bool, actions: LiveActions) {
        self.key = key
        self.actions = actions
        self.share = share
        runStarted = Date()
        startCascade()
        sleepEnabled = LiveSleepSettings.enabled
        if sleepEnabled {
            sleeper = LiveSleeper { [weak self] event in self?.heardWhileAsleep(event) }
            if sleeper == nil {
                // No Silero model in this build: Live stays awake, as before.
                sleepEnabled = false
                Diagnostics.log("gptLive", ["sleep": "unavailable"])
            }
        }
        connect(input: nil, prepared: nil)
    }

    /// Opens a GPT-Live session: the first when Live starts; later ones when the user speaks after a sleep,
    /// with the conversation so far and what they said (`input`).
    private func connect(input: [[String: Any]]?, prepared: (peer: GPTLivePeer, offer: Task<String, Error>)?) {
        let first = !announcedReady
        ready = false
        connecting = true
        calls = GPTLiveCalls()
        argumentFragments = LiveToolFragments()
        bill = GPTLiveBill()
        anchorID = nil
        delegations = 0
        toolCalls = 0
        delegationOpen = false
        speaking = false
        answered = false
        wokeQuietly = input != nil
        window = nil
        windowBounds = nil
        lastFrame = 0
        captureFailures = 0
        lastSent = .distantPast
        miniSession = mini != nil
        realtime = miniSession && usesRealtime ? LiveRealtimeFlow() : nil
        realtime?.isStop = { AgentVoiceCommand.parse($0) == .stop }
        realtimeInput = input
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled, self?.ready == false {
                self?.fail("GPT-Live didn't answer. Check the OpenAI key and your internet, then try again.")
            }
        }
        receive = Task { [weak self] in
            guard let self else { return }
            if first {
                guard await AVCaptureDevice.requestAccess(for: .audio), !Task.isCancelled else {
                    if !Task.isCancelled { fail("Microphone access is required for GPT-Live.") }
                    return
                }
                if share && !CGPreflightScreenCaptureAccess() {
                    fail("Grant Screen Recording and Accessibility before sharing the screen with GPT-Live.")
                    return
                }
            }
            do {
                let peer = try prepared?.peer ?? GPTLivePeer(video: !miniSession)
                self.peer = peer
                let sdp: String
                if let prepared { sdp = try await prepared.offer.value } else { sdp = try await peer.offer() }
                let instructions = LiveActions.backendInstructions(layout: guideLayout)
                let tools = LiveActions.declarations(gemini: false, guided: true, layout: guideLayout)
                let body = miniSession ? GPTLive.cascadeSessionBody(sdp: sdp, input: input)
                    : GPTLive.sessionBody(sdp: sdp, instructions: instructions, tools: tools, backend: backend, input: input)
                let refused: String?
                if realtime != nil {
                    refused = try await peer.connect(LiveRealtime.request(sdp: sdp, form: realtimeForm, key: key),
                                                     answer: LiveRealtime.answerSDP, refusal: LiveRealtime.refusal)
                } else {
                    refused = try await peer.connect(key: key, body: body)
                }
                if let refusal = refused {
                    Diagnostics.log("gptLive", ["refused": true])
                    if realtime != nil || miniSession, let status = peer.refusedStatus, LiveVoice.refuses(status, peer.refusedBody) {
                        LiveVoice.isRefused = true
                        Diagnostics.log("gptLive", ["voice": "refused", "status": status])
                        peer.close()
                        self.peer = nil
                        deadline?.cancel()
                        connect(input: input, prepared: nil)
                        return
                    }
                    if realtime != nil, let status = peer.refusedStatus, ![401, 429].contains(status) {
                        leaveOutOfRealtime(status, peer.refusedBody)
                        peer.close()
                        self.peer = nil
                        deadline?.cancel()
                        connect(input: input, prepared: nil)
                        return
                    }
                    if miniSession, let status = peer.refusedStatus, ![401, 429].contains(status) {
                        // OpenAI didn't take the cascade's session: the same start as without the cascade.
                        dropCascade("start http\(status)")
                        peer.close()
                        self.peer = nil
                        deadline?.cancel()
                        connect(input: input, prepared: nil)
                        return
                    }
                    fail(refusal, permanent: true)
                    return
                }
                sessionStarted = Date()
                realtime?.writesOut = realtimeForm == .full
                if realtime != nil, realtimeForm != .full {
                    // What it refused is left out from now on.
                    UserDefaults.standard.set(realtimeForm.rawValue, forKey: LiveRealtime.formKey)
                }
                if miniSession {
                    Diagnostics.log("gptLive", ["connected": true, "voice": realtime == nil ? GPTLive.voiceModel : LiveRealtime.model,
                                                "backend": worker.model, "effort": worker.effort, "woken": input != nil, "cascade": true,
                                                "form": realtime == nil ? "live" : realtimeForm.rawValue])
                } else {
                    // The sizes the backend reads on every call: the instructions in full, the tools mostly from its cache.
                    Diagnostics.log("gptLive", ["connected": true, "voice": GPTLive.voiceModel, "backend": backend,
                                                "effort": GPTLive.effort, "woken": input != nil, "guides": guideLayout.rawValue,
                                                "anchor": anchorAllowed,
                                                "instructionsChars": instructions.count,
                                                "toolsChars": (try? GPTLive.bodyData(["tools": tools]))?.count ?? 0])
                }
                for await data in peer.events {
                    guard !Task.isCancelled, !closed else { break }
                    guard !peer.hasFailed else { fail("GPT-Live's event queue overflowed or disconnected."); break }
                    guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        fail("GPT-Live received an invalid protocol message."); break
                    }
                    handle(event)
                }
                if !Task.isCancelled && !closed { fail("GPT-Live disconnected. Check your internet, then try again.") }
            } catch {
                if !Task.isCancelled && !closed {
                    fail("GPT-Live couldn't connect. Check the OpenAI key and your internet, then try again.")
                }
            }
        }
    }

    private func handle(_ incoming: [String: Any]) {
        if realtime != nil, incoming["type"] as? String != "bibbles.channel_open" { return handleRealtime(incoming) }
        var event = incoming
        if event["type"] as? String == "response.event", var backendEvent = event["event"] as? [String: Any] {
            lastWork = Date()
            switch backendEvent["type"] as? String {
            case "response.function_call_arguments.delta":
                guard let id = (backendEvent["call_id"] ?? backendEvent["item_id"]) as? String,
                      let delta = backendEvent["delta"] as? String,
                      argumentFragments.append(id: id, delta: delta) else {
                    fail("GPT-Live tool arguments exceeded the protocol limit."); return
                }
                return
            case "response.output_item.done":
                if var item = backendEvent["item"] as? [String: Any], item["type"] as? String == "function_call",
                   let id = item["call_id"] as? String {
                    item["arguments"] = argumentFragments.complete(id: id, alias: item["id"] as? String, final: item["arguments"]) ?? NSNull()
                    backendEvent["item"] = item
                    event["event"] = backendEvent
                }
            case "response.completed", "response.done", "response.incomplete":
                // Its tokens, once per response; each call's own line shows how much came from the cache.
                if let response = backendEvent["response"] as? [String: Any] {
                    let counted = bill.responses.count
                    if bill.backend(response), bill.responses.count > counted, let tokens = bill.last {
                        Diagnostics.log("gptLive", ["call": counted + 1, "in": tokens.input, "cached": tokens.cached,
                                                    "write": tokens.cacheWrite, "out": tokens.output])
                    }
                }
            default: break
            }
        }
        switch event["type"] as? String {
        case "bibbles.channel_open":
            becomeReady()
            return
        case "bibbles.channel_closed":
            fail("GPT-Live disconnected. Check your internet, then try again.")
            return
        case "session.usage.updated", "session.closed":
            bill.session(event)
        case "session.commentary.appended", "session.thinking.appended":
            if mini?.isAboutWords(event) == true { return }
        case "error":
            if let mini {
                if mini.isAboutWords(event) { return }
                // Nothing the cascade sends may end Live, as without it nothing of it would have been sent.
                let code = (event["error"] as? [String: Any])?["code"] as? String ?? ""
                Diagnostics.log("gptLive", ["providerError": true, "code": String(code.prefix(60))])
                leaveCascade("error " + code, request: mini.openRequest)
                return
            }
            if let anchorID, GPTLive.refusesAnchor(event, anchorID: anchorID, early: delegations == 0) {
                // OpenAI didn't take the cache anchor: Live goes on without it (each session writes the tools to
                // the cache, as before).
                anchorRefused(code: (event["error"] as? [String: Any])?["code"] as? String ?? "", lasting: false)
                return
            }
        default:
            break
        }
        switch GPTLive.parse(event) {
        case .started:
            becomeReady()
        case .heard(let text):
            heard(text)
        case .said(let text):
            said(text)
        case .delegated(let id):
            delegated(id)
        case .call(let id, let name, let arguments):
            idle.touch()
            run(id: id, name: name, arguments: arguments)
        case .backendDone:
            idle.touch()
            let sends = calls.backendDone()
            // The backend's last answer (no tool runs, none to wait for): the task is over.
            if !sends.contains(.continueBackend), calls.pending == 0, !calls.responseActive { delegationOpen = false }
            deliver(sends)
        case .backendFailed(let message):
            Diagnostics.log("gptLive", ["backendFailed": true])
            if anchorID != nil, delegations == 0 {
                // A failure before any task can only be the anchor's: nothing is lost, Live goes on without it.
                anchorRefused(code: "backend", lasting: false)
                return
            }
            if anchorID != nil, GPTLive.namesCacheMark(message) {
                // The backend refused the anchor during a task: it stays in this session's input, so the session
                // ends as before, and the anchor is never sent again.
                anchorRefused(code: "backend", lasting: true)
                fail("GPT-Live's backend failed. Start Live again.")
                return
            }
            if guideLayout == .fields, GPTLive.refusesTools(code: "", message: message) {
                // OpenAI refused the tools as they were: this task is lost, but Live goes on, and the next one
                // reads the long guides from the instructions.
                calls = GPTLiveCalls()
                delegationOpen = false
                if moveGuidesToInstructions() { return }
            }
            fail("GPT-Live's backend failed. Start Live again.")
        case .error(let code, let message):
            Diagnostics.log("gptLive", ["providerError": true, "code": String(code.prefix(60))])
            if !fellBack, GPTLive.refusesBackendModel(code: code, message: message) {
                // OpenAI doesn't take this backend name: switch to the one its docs name, and say so.
                fellBack = true
                backend = GPTLive.fallbackBackendModel
                guard peer?.send(GPTLive.backendUpdate(model: backend)) == true else {
                    fail("GPT-Live could not update the backend."); return
                }
                actions?.onStep("GPT Sol 6.2 isn't available as GPT-Live's backend · using \(backend)")
            } else if guideLayout == .fields, GPTLive.refusesTools(code: code, message: message) {
                // OpenAI didn't take the backend's settings: the long guides go back in its instructions.
                guard moveGuidesToInstructions() else {
                    fail("GPT-Live could not update the backend."); return
                }
            } else {
                fail("GPT-Live reported an API error. Restart Live.")
            }
        case .closed(let reason):
            // A session's time ran out between tasks: Live sleeps instead of stopping.
            if reason == "expired", sleepEnabled, ready, !isWorking {
                sleep()
            } else {
                fail(Self.ending(reason))
            }
        case .usage, .other:
            break
        }
    }

    /// `whole`: all of what the user said, after they stopped.
    private func heard(_ text: String, whole: Bool = false) {
        guard !text.isEmpty else { return }
        idle.touch()
        wokeQuietly = false
        history.heard(text)
        // The checks of a task read the user's own words (names, folders, what to type, what may run unasked).
        actions?.hear(history.recentUserText())
        actions?.userSpoke()
        mini?.heard(text, whole: whole)
        speaking = false
        prepareWhileHearing()
    }

    /// Read the app in front while the user talks, so the first call doesn't wait.
    private func prepareWhileHearing() {
        guard Date().timeIntervalSince(lastPrepare) > 1.5 else { return }
        lastPrepare = Date()
        actions?.prepare()
    }

    private func said(_ text: String) {
        guard !text.isEmpty else { return }
        idle.touch()
        answered = true
        history.said(text)
        mini?.said(text)
        notify(.caption(speaking ? text : "\n" + text))
        speaking = true
    }

    private func delegated(_ id: String) {
        idle.touch()
        delegations += 1
        delegationOpen = mini == nil
        lastWork = Date()
        actions?.hear(history.recentUserText())
        actions?.endTurn()
        actions?.prepare()
        mini?.delegated(id)
    }

    // MARK: Realtime Mini

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func handleRealtime(_ event: [String: Any]) {
        if event["type"] as? String == "bibbles.channel_closed" {
            fail("GPT-Live disconnected. Check your internet, then try again.")
            return
        }
        let steps = realtime?.take(event, now: now) ?? []
        if event["type"] as? String == "response.done", let line = realtime?.lastAnswer, !line.isEmpty { Diagnostics.log("gptLive", line) }
        follow(steps)
    }

    private func follow(_ steps: [LiveRealtimeFlow.Step]) {
        for step in steps {
            switch step {
            case .speech:
                idle.touch()
                speaking = false
                prepareWhileHearing()
            case .heard(let text): heard(text, whole: true)
            case .said(let text): said(speaking && realtime?.beginsPiece == true ? " " + text : text)
            case .task(let id): delegated(id)
            case .settle: settle()
            case .expired:
                // The hour is over. Between tasks Live sleeps, instead of stopping.
                if sleepEnabled, ready, !isWorking { sleep() } else { fail(Self.ending("expired")) }
                return
            case .refused(let code):
                Diagnostics.log("gptLive", ["providerError": true, "code": String(code.prefix(60))])
                fail(LiveRealtime.ended(by: code), permanent: true)
                return
            case .trouble(let code):
                Diagnostics.log("gptLive", ["providerError": true, "code": String(code.prefix(60)), "goesOn": true])
            }
        }
    }

    /// Sends what can go to the voice now, and looks again shortly while something still waits (for the user or the voice to
    /// finish speaking).
    private func settle() {
        settling?.cancel()
        settling = Task { [weak self] in
            while let self, !Task.isCancelled, !self.closed, self.ready, self.realtime != nil {
                self.follow(self.realtime?.late(now: self.now) ?? [])
                for event in self.realtime?.next(now: self.now) ?? [] { self.peer?.send(event) }
                guard self.realtime?.isWaiting == true else { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// What the worker has to say goes to the voice: to GPT-Live as it is, to Realtime Mini as the task's result.
    private func tellVoice(_ event: [String: Any]) -> Bool {
        guard realtime != nil else { return peer?.send(event) == true }
        guard ready, let peer, let text = event["content"] as? String else { return false }
        let sends = realtime?.tell(text, spoken: event["type"] as? String == "session.commentary.append",
                                   moreComes: mini?.hasNewRequest == true, now: now) ?? []
        for event in sends { guard peer.send(event) else { return false } }
        settle()
        return true
    }

    /// OpenAI didn't take the session: once more without the setting it names, then with none; then GPT-Live is the voice, as
    /// in the first pair.
    private func leaveOutOfRealtime(_ status: Int, _ body: Data) {
        let next = LiveRealtime.form(after: realtimeForm, status: status, body: body)
        Diagnostics.log("gptLive", ["realtime": "refused", "status": status, "names": LiveRealtime.refused(body),
                                    "form": realtimeForm.rawValue, "next": next?.rawValue ?? "GPT-Live"])
        if let next { realtimeForm = next } else {
            usesRealtime = false
            mini?.tellsWhole = false
            cascadeNote = "Realtime Mini didn't start (\(status)) · GPT-Live 1.2 + \(worker.shortName)"
        }
    }

    private func becomeReady() {
        guard !ready, !closed else { return }
        ready = true
        connecting = false
        failedWakes = 0
        deadline?.cancel()
        sessionStarted = Date()
        // Realtime Mini's silence costs nothing: it sleeps later.
        idle = LiveIdleClock(limit: realtime == nil ? LiveSleepSettings.after : max(LiveSleepSettings.after, LiveRealtime.sleepsAfter))
        if !miniSession { sendAnchor() }
        if realtime != nil, let input = realtimeInput {
            for item in LiveRealtime.items(input) { peer?.send(item) }
            realtime?.woke()
            settle()
        }
        realtimeInput = nil
        if announcedReady {
            isResting = false
            setRest(.awake)
        } else {
            announcedReady = true
            notify(.ready)
        }
        if share && !miniSession { startScreen() }
        if miniSession {
            let note = usesRealtime ? "Cascade (test) · with \(worker.shortName) · Say a task" : "Cascade (test) · Say a task"
            actions?.onStep(cascadeNote ?? note)
        } else if let cascadeNote {
            actions?.onStep(cascadeNote)
        }
        watchIdle()
    }

    private func run(id: String, name: String, arguments: String) {
        guard let actions, !closed else { return }
        guard !id.isEmpty, id.utf8.count <= 128 else { fail("Invalid GPT-Live tool call identity."); return }
        guard calls.pending < 8 else { fail("Too many GPT-Live tool calls are pending."); return }
        guard calls.called(id) else { return }
        toolCalls += 1
        lastWork = Date()
        guard LiveActions.names.contains(name) else {
            deliver(calls.result(id, output: #"{"error":"Tool not allowed."}"#))
            return
        }
        Diagnostics.log("gptLive", ["tool": name])
        guard arguments.utf8.count <= 100_000,
              let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else {
            deliver(calls.result(id, output: #"{"error":"Malformed or incomplete tool arguments."}"#))
            return
        }
        actions.admit(id, name: name)
        let session = peer
        Task { [weak self] in
            let response = await actions.run(name, args: args, id: id)
            // A result for a session that has ended (Live stopped) goes nowhere.
            guard let self, !self.closed, self.peer === session, session != nil else { return }
            self.idle.touch()
            self.lastWork = Date()
            // The new picture goes out with the result.
            if self.screenTask != nil { self.screenTick() }
            let output = (try? JSONSerialization.data(withJSONObject: response)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            self.deliver(self.calls.result(id, output: output))
        }
    }

    private func deliver(_ sends: [GPTLiveCalls.Send]) {
        for send in sends {
            let sent: Bool
            switch send {
            case .output(let id, let output): sent = peer?.send(GPTLive.output(callID: id, output: output)) == true
            case .continueBackend: sent = peer?.send(GPTLive.continueBackend()) == true
            }
            guard sent else { fail("GPT-Live could not deliver a tool result. Restart Live."); return }
        }
    }

    /// The cache anchor (`GPTLive.cacheAnchor`) as the backend's first input item: sent as soon as the session is
    /// ready, before anything else and before the user's words reach the backend.
    private func sendAnchor() {
        guard anchorAllowed, delegations == 0 else { return }
        let anchor = GPTLive.cacheAnchor()
        guard peer?.send(anchor) == true else { return }
        anchorID = anchor["event_id"] as? String
    }

    /// OpenAI refused the cache anchor: not sent again in this run (`lasting`: nor in any run after it).
    private func anchorRefused(code: String, lasting: Bool) {
        anchorAllowed = false
        anchorID = nil
        if lasting { UserDefaults.standard.set(true, forKey: GPTLive.anchorRefusedKey) }
        Diagnostics.log("gptLive", ["anchor": "refused", "code": String(code.prefix(60)), "lasting": lasting])
    }

    /// The long tool guides go back in the backend's instructions (the layout that always worked), for this
    /// session and the ones after a sleep. False if the change couldn't be sent.
    private func moveGuidesToInstructions() -> Bool {
        guideLayout = .instructions
        let update = GPTLive.backendUpdate(instructions: LiveActions.backendInstructions(layout: .instructions),
                                           tools: LiveActions.declarations(gemini: false, guided: true, layout: .instructions))
        guard peer?.send(update) == true else { return false }
        Diagnostics.log("gptLive", ["guides": "instructions"])
        return true
    }

    /// A display was added, removed, rearranged or set to another size: the controls Live read have moved, so the
    /// next step reads them afresh. The window picture follows by itself (it checks the window in front 4 times a second).
    func displaysChanged() {
        actions?.displaysChanged()
    }

    // MARK: Sleep

    /// A task is working, or about to: Live stays awake however long it takes.
    private var isWorking: Bool {
        if calls.pending > 0 || calls.responseActive || actions?.isWorking == true || mini?.isWorking == true { return true }
        if realtime?.isBusy == true { return true }
        return delegationOpen && Date().timeIntervalSince(lastWork) < Self.silentTaskLimit
    }

    private func watchIdle() {
        idleTask?.cancel()
        guard sleepEnabled else { return }
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.ready, !self.closed else { return }
                let now = Date()
                // Woken by words that weren't for Bibbles: back to sleep soon, not after the whole quiet spell.
                let quietWake = wokeQuietly && !answered && delegations == 0
                    && now.timeIntervalSince(sessionStarted) >= Self.quietWakeLimit
                if !isWorking, quietWake || idle.mayClose(now: now, working: false) {
                    sleep()
                    return
                }
            }
        }
    }

    /// Closes the session after a quiet spell (nothing is billed or sent while asleep) and listens on the Mac.
    private func sleep() {
        guard ready, !closed, !isResting, let sleeper else { return }
        // A wake that came to nothing (no reply, no task) makes the next one need clearer speech; a task resets that.
        if wakes > 0, delegations == 0, !answered {
            strictness.cameToNothing(at: Date())
            emptyWakes += 1
        } else if delegations > 0 {
            strictness.realRequest()
        }
        endSession(reason: "sleep")
        isResting = true
        asleepSince = Date()
        do {
            try sleeper.listen(rules: rules())
        } catch {
            fail("Live couldn't open the microphone to listen while asleep. Start Live again.", permanent: true)
            return
        }
        setRest(.asleep(hint: nil))
        watchOtherAudio()
        Diagnostics.log("gptLive", ["sleep": "asleep"])
    }

    private func rules() -> LiveWakeGate.Rules {
        strictness.rules(now: Date(), otherAudioPlaying: LiveOtherAudio.playing())
    }

    private func setRest(_ state: Rest) {
        rest = state
        onRest(state)
    }

    /// While asleep: sound starting or stopping on the Mac changes how clear speech must be, and whether
    /// the user must say "Bibbles" first.
    private func watchOtherAudio() {
        audioWatch?.cancel()
        audioWatch = Task { [weak self] in
            var last: Bool?
            while !Task.isCancelled {
                guard let self, self.isResting, !self.closed else { return }
                let playing = LiveOtherAudio.playing()
                if playing != last {
                    last = playing
                    sleeper?.setRules(strictness.rules(now: Date(), otherAudioPlaying: playing))
                    if case .asleep = rest {
                        setRest(.asleep(hint: playing ? "Sound is playing · start with “Bibbles”" : nil))
                    }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func heardWhileAsleep(_ event: LiveSleeper.Event) {
        guard isResting, !closed else { return }
        switch event {
        case .began:
            otherAudioAtOnset = LiveOtherAudio.playing()
            setRest(.hearing)
        case .ended(let pcm, let speechMs):
            setRest(.waking)
            // The microphone closes until Live knows whether to wake; the next session's connection is made
            // meanwhile, so waking doesn't wait for it.
            sleeper?.stop()
            prewarmPeer()
            transcribe(pcm, speechMs: speechMs)
        case .failed(let message):
            fail(message + " Start Live again.", permanent: true)
        }
    }

    /// The next session's connection, made while what the user said is written out.
    private func prewarmPeer() {
        guard prewarm == nil, let peer = try? GPTLivePeer(video: mini == nil) else { return }
        prewarm = (peer, Task { try await peer.offer() })
    }

    private func dropPrewarm() {
        prewarm?.offer.cancel()
        prewarm?.peer.close()
        prewarm = nil
    }

    /// What the user said, written out by gpt-transcribe (the language is detected). Only this clip goes out.
    private func transcribe(_ pcm: Data, speechMs: Int) {
        let request = LiveWakeAudio.request(wav: LiveWakeAudio.wav(pcm16: pcm), key: key)
        let seconds = Double(pcm.count) / Double(SileroFramer.sampleRate * 2)
        transcribing?.cancel()
        transcribing = Task { [weak self] in
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            var text: String?
            var status = 0
            if let reply = try? await session.data(for: request) {
                status = (reply.1 as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) { text = LiveWakeAudio.transcript(reply.0) }
            }
            guard let self, !Task.isCancelled, !self.closed, self.isResting else { return }
            transcribing = nil
            wakeCost += seconds * LiveWakeAudio.pricePerMinute / 60
            decide(text, status: status, speechMs: speechMs)
        }
    }

    /// Wake for words meant for Bibbles; otherwise go on sleeping.
    private func decide(_ text: String?, status: Int, speechMs: Int) {
        guard let text else {
            dropPrewarm()
            missedWakes += 1
            Diagnostics.log("gptLive", ["wake": "notWrittenOut", "status": status])
            if status == 401 {
                fail("OpenAI rejected the key. Update the OpenAI key in Settings → Developer → API keys.", permanent: true)
                return
            }
            if missedWakes >= 3 {
                fail("Live couldn't write out what you said three times. Check your internet, then start Live again.", permanent: true)
                return
            }
            listenAgain(hint: "Couldn't catch that · say it again")
            return
        }
        missedWakes = 0
        let meaningful = LiveWakeAudio.meaningful(text)
        guard meaningful, !otherAudioAtOnset || LiveWakeAudio.namesBibbles(text) else {
            dropPrewarm()
            emptyWakes += 1
            strictness.cameToNothing(at: Date())
            Diagnostics.log("gptLive", ["wake": meaningful ? "needsName" : "noWords", "speechMs": speechMs])
            listenAgain(hint: otherAudioAtOnset ? "Sound is playing · start with “Bibbles”" : nil)
            return
        }
        // A password box is in use: Live doesn't come back (and share the screen) until it's done.
        guard !LiveSecurity.secureInput() else {
            dropPrewarm()
            listenAgain(hint: "Finish the password box, then say it again")
            return
        }
        wake(with: text)
    }

    private func listenAgain(hint: String?) {
        do {
            try sleeper?.listen(rules: rules())
        } catch {
            fail("Live couldn't open the microphone to listen while asleep. Start Live again.", permanent: true)
            return
        }
        setRest(.asleep(hint: hint))
    }

    /// A new session, with the conversation so far and what the user just said: GPT-Live answers it at once.
    private func wake(with text: String) {
        sleeper?.stop()
        audioWatch?.cancel()
        audioWatch = nil
        if let asleepSince { asleepSeconds += Date().timeIntervalSince(asleepSince) }
        asleepSince = nil
        wakes += 1
        history.add(.user, text)
        actions?.hear(history.recentUserText())
        actions?.userSpoke()
        mini?.woke(with: text)
        let input = history.sessionInput(developer: LiveWakeAudio.wakeMessage(text))
        let prepared = prewarm
        prewarm = nil
        Diagnostics.log("gptLive", ["wake": "connecting", "history": input.count - 1])
        connect(input: input, prepared: prepared)
    }

    /// Ends the awake session: its cost goes in the log and the screen stops going out. The run goes on.
    private func endSession(reason: String) {
        idleTask?.cancel()
        idleTask = nil
        deadline?.cancel()
        receive?.cancel()
        receive = nil
        screenTask?.cancel()
        screenTask = nil
        feed.stop()
        settling?.cancel()
        settling = nil
        mini?.sessionEnded()
        if ready {
            if realtime == nil { peer?.send(GPTLive.close()) }
            logSession(reason: reason)
        }
        realtime = nil
        peer?.close()
        peer = nil
        ready = false
        connecting = false
        actions?.rest()
    }

    /// One line per awake session in the cost log: seconds (audio, standby, video), the backend's tokens
    /// (cached and written to the cache apart) and writing out the words that woke it. Never what was said.
    private func logSession(reason: String) {
        let elapsed = Date().timeIntervalSince(sessionStarted)
        let video = share && !miniSession
        let backend = miniSession ? worker.name : self.backend
        let voice = realtime?.bill.cost ?? bill.voiceCost(video: video, elapsed: elapsed)
        let backendCost = bill.backendCost
        let cost = voice + backendCost + wakeCost
        runCost += cost
        let tokens = bill.backendTokens
        if miniSession {
            // Two companies, two bills: a line for each.
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live",
                                                          model: realtime == nil ? "GPT-Live 1.2 (voice)" : LiveRealtime.name + " (voice)",
                                                          inputTokens: realtime?.bill.inputTokens, outputTokens: realtime?.bill.outputTokens,
                                                          cost: voice + wakeCost,
                                                          milliseconds: Int(elapsed * 1_000)))
            if miniCalls > 0 {
                LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live", model: "\(backend) (tasks)",
                                                              inputTokens: tokens.input, outputTokens: tokens.output, cost: backendCost,
                                                              milliseconds: Int(miniSeconds * 1_000)))
            }
        } else {
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live", model: "GPT-Live 1.2 + " + backend,
                                                          inputTokens: tokens.input, outputTokens: tokens.output, cost: cost,
                                                          milliseconds: Int(elapsed * 1_000)))
        }
        miniSeconds = 0
        miniCalls = 0
        let usage = bill.summary(video: video, elapsed: elapsed, backendModel: backend, delegations: delegations, tools: toolCalls)
        Diagnostics.log("gptLive", ["session": reason, "cost": String(format: "%.4f", cost),
                                    "voiceCost": String(format: "%.4f", voice), "backendCost": String(format: "%.4f", backendCost),
                                    "wakeCost": String(format: "%.5f", wakeCost),
                                    "usage": realtime == nil ? usage : usage.replacingOccurrences(of: "GPT-Live 1.2", with: LiveRealtime.name)])
        if let realtime { Diagnostics.log("gptLive", ["realtime": realtime.bill.summary]) }
        wakeCost = 0
    }

    // MARK: The cascade

    /// Turned on in Settings, with the worker's key saved: MiniMax (or Haiku, or Terra) does this run's tasks. Otherwise nothing changes.
    private func startCascade() {
        guard LiveCascadeSettings.enabled else { return }
        let pair = LiveCascadeSettings.pair, worker = pair.worker
        guard let key = try? LocalBackend.key(worker.keySlot) else {
            cascadeNote = "Cascade off: no \(worker.keyName) key · GPT Sol 6.2"
            Diagnostics.log("gptLive", ["cascade": "off", "why": "no\(worker.keyName)Key"])
            return
        }
        self.worker = worker
        usesRealtime = pair.usesRealtime
        realtimeForm = UserDefaults.standard.string(forKey: LiveRealtime.formKey).flatMap(LiveRealtime.Form.init) ?? .full
        let system = LiveActions.standingInstructions() + worker.part
        let tools = LiveMiniWire.tools(worker.unit.worded(LiveActions.declarations(gemini: false, guided: true, layout: .fields)))
        mini = LiveMiniRun(worker: worker, system: system, tools: tools, provider: LocalBackend.privacy, session: UUID().uuidString, hooks: LiveMiniRun.Hooks(
            act: { [weak self] name, input in await self?.miniAct(name, input) ?? ["error": "Live was stopped."] },
            cancelStep: { [weak self] in
                guard let self, let id = self.miniStep else { return }
                self.actions?.cancel([id])
            },
            picture: { [weak self] in await self?.windowPicture() },
            spots: { [weak self] in self?.actions?.spots() ?? [:] },
            send: { [weak self] body, seconds, isNew in
                guard let self, !self.closed else { throw CancellationError() }
                var request: URLRequest
                switch worker {
                case .miniMax: request = try LocalBackend.openRouterRequest(path: "chat/completions", json: [:], key: key)
                case .haiku: request = try LocalBackend.anthropicRequest(body: [:], key: key)
                case .terra: request = LocalBackend.openAIResponsesRequest(key: key)
                }
                request.httpBody = body
                request.timeoutInterval = seconds
                return try await self.reply(to: request, isNew: isNew)
            },
            tell: { [weak self] event in self?.tellVoice(event) == true },
            onStep: { [weak self] step in self?.actions?.onStep(step) },
            spent: { [weak self] usage, seconds in
                self?.bill.backend(usage.response, charged: usage.cost)
                self?.miniSeconds += seconds
                self?.miniCalls += 1
            },
            shortcuts: { [weak self] in self?.actions?.shortcuts() },
            opens: { [weak self] in self?.actions?.whatToOpen(in: $0) },
            log: { Diagnostics.log("gptLive", $0) },
            today: { LiveToday.line(Date()).replacingOccurrences(of: "The time when this session started", with: "The time now") },
            isStop: { AgentVoiceCommand.parse($0) == .stop },
            working: { [weak self] working in
                guard let self, !self.closed else { return }
                self.idle.touch()
                self.lastWork = Date()
                // The window's pictures are only taken while a task needs them. The first one takes a moment to come, so one that
                // will be wanted is begun with the task.
                if !working, self.miniSession { self.feed.stop() }
                if working, self.mini?.willLook == true { self.openFeed() }
            },
            leave: { [weak self] why, request in self?.leaveCascade(why, request: request) }))
        Diagnostics.log("gptLive", ["cascade": "on", "systemChars": system.count,
                                    "toolsChars": (try? LiveMiniWire.data(tools))?.count ?? 0])
        actions?.keysFirst = true
        actions?.unit = worker.unit
        mini?.tellsWhole = usesRealtime
        mini?.warmUp()
    }

    /// Requests to the worker go over a connection that stays open for the whole run.
    /// `isNew`: the one that is open may be the reason nothing came.
    private func reply(to request: URLRequest, isNew: Bool) async throws -> LiveMiniWire.Reply {
        if isNew {
            web?.finishTasksAndInvalidate()
            web = nil
        }
        let session = web ?? URLSession(configuration: .ephemeral)
        web = session
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return LiveMiniWire.Reply(status: http?.statusCode ?? 0, data: data,
                                retryAfter: http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
    }

    /// One step of MiniMax's: the same tools, checks and limits as Sol's.
    private func miniAct(_ name: String, _ input: [String: Any]) async -> [String: Any] {
        guard let actions, !closed, ready else { return ["error": "Live was stopped."] }
        let id = "mini-" + UUID().uuidString
        if name != "get_screen" {
            toolCalls += 1
            Diagnostics.log("gptLive", ["tool": name])
        }
        miniStep = id
        actions.admit(id, name: name)
        let response = await actions.run(name, args: input, id: id)
        if miniStep == id { miniStep = nil }
        idle.touch()
        lastWork = Date()
        return response
    }

    private func openFeed() {
        guard share, ready, !closed, AXIsProcessTrusted(), !LiveSecurity.secureInput(), CGPreflightScreenCaptureAccess(),
              let front = ScreenTaskWindow.capture(panels: true), let app = NSRunningApplication(processIdentifier: front.pid), LiveSecurity.captureAllowed(app) else { return }
        feed.begin(front, protectingVideo: true, patience: 4)
    }

    /// The window in front, with password boxes hidden, only while the user shares the screen. The first one of a
    /// window takes a moment.
    private func windowPicture() async -> Data? {
        var why = "", hidden = 0
        for round in 0..<25 {
            if round > 0 { try? await Task.sleep(for: .milliseconds(100)) }
            guard share, ready, !closed, !Task.isCancelled, AXIsProcessTrusted(), !LiveSecurity.secureInput(),
                  CGPreflightScreenCaptureAccess(), let front = ScreenTaskWindow.capture(panels: true),
                  let app = NSRunningApplication(processIdentifier: front.pid), LiveSecurity.captureAllowed(app) else {
                why = ScreenTaskWindow.capture(panels: true) == nil ? "noWindow: " + ScreenTaskWindow.missing() : "notAllowed"
                break
            }
            feed.begin(front, protectingVideo: true, patience: 4)
            var marks = LivePictureMarks()
            let picture = await feed.picture(unit: worker.unit) {
                marks = actions?.marks() ?? marks
                return marks
            }
            if let jpeg = picture.jpeg {
                Diagnostics.log("gptLive", ["picture": "marks", "buttons": marks.tags.count, "clicks": marks.clicks.count])
                return jpeg
            }
            why = picture.why.rawValue
            guard picture.why == .hidden else { continue }
            // The app was too busy to say where its password boxes are, and a window that stands still sends no other frame.
            hidden += 1
            if hidden % 4 == 0 { feed.stop() }
        }
        Diagnostics.log("gptLive", ["picture": "none", "why": why])
        return nil
    }

    /// The rest of this run is as without the cascade.
    private func dropCascade(_ why: String) {
        guard let run = mini else { return }
        mini = nil
        usesRealtime = false
        run.end()
        actions?.keysFirst = false
        actions?.unit = .thousandths
        cascadeNote = "Cascade off · GPT Sol 6.2"
        Diagnostics.log("gptLive", ["cascade": "left", "why": String(why.prefix(60))])
    }

    /// Live goes on with Sol, in a new session with the conversation so far and the request that is still open.
    private func leaveCascade(_ why: String, request: String?) {
        guard mini != nil, !closed else { return }
        dropCascade(why)
        // Its session never started: the start's own error ends or repeats it.
        guard ready else { return }
        let input = history.sessionInput(developer: request.map(GPTLive.handover))
        endSession(reason: "cascadeLeft")
        isResting = true
        setRest(.waking)
        connect(input: input, prepared: nil)
    }

    // MARK: The window picture

    private func startScreen() {
        screenTask?.cancel()
        screenTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.screenTick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Follows the window in front. Only an allowed app's own window goes out, with password boxes hidden;
    /// a still picture is sent again every 2 s so the backend's sampled frames stay current.
    private func screenTick() {
        guard ready else { return }
        guard AXIsProcessTrusted(), !LiveSecurity.secureInput() else {
            fail("Live stopped during protected input or permission revocation.")
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            fail("Screen Recording permission was revoked. Restart Live.")
            return
        }
        let active = ScreenTaskWindow.capture()
        if active != window || active?.bounds() != windowBounds {
            window = active
            windowBounds = active?.bounds()
            lastFrame = 0
            if let active, let app = NSRunningApplication(processIdentifier: active.pid), LiveSecurity.captureAllowed(app) {
                feed.begin(active, protectingVideo: true)
            } else {
                feed.stop()
            }
        }
        guard let window, let app = NSRunningApplication(processIdentifier: window.pid), LiveSecurity.captureAllowed(app) else { return }
        do {
            guard let frame = try feed.currentFrame() else { return }
            captureFailures = 0
            let now = Date()
            guard frame.time > lastFrame || now.timeIntervalSince(lastSent) >= 2 else { return }
            lastFrame = frame.time
            lastSent = now
            peer?.sendVideo(frame.value)
        } catch {
            captureFailures += 1
            if captureFailures >= 3 {
                fail("Live screen capture repeatedly failed. Check permissions and restart Live.")
                return
            }
            // This window's frames couldn't be protected: none of them go out.
            feed.stop()
            self.window = nil
            windowBounds = nil
            Diagnostics.log("livePrivacy", ["state": "windowDropped"])
        }
    }

    static func ending(_ reason: String) -> String {
        switch reason {
        case "expired": return "GPT-Live's session time ran out. Tap Live to start again."
        case "content": return "GPT-Live ended the session over its content rules."
        case "connection_lost": return "GPT-Live lost the connection. Check your internet, then try again."
        case "close_requested", "remote_hangup": return "Live stopped."
        default: return "GPT-Live ended the session."
        }
    }

    /// Live stops and says why. A session that was starting after a sleep and didn't (no answer, the connection
    /// dropped) sends Live back to sleep instead, twice; a refused key, a broken microphone or model stop it.
    private func fail(_ message: String, permanent: Bool = false) {
        guard !closed else { return }
        let message = usesRealtime ? message.replacingOccurrences(of: "GPT-Live", with: voiceName) : message
        if !permanent, isResting, connecting, sleeper != nil, failedWakes < 2 {
            failedWakes += 1
            Diagnostics.log("gptLive", ["wake": "sessionFailed", "times": failedWakes])
            endSession(reason: "wakeFailed")
            asleepSince = Date()
            listenAgain(hint: "Couldn't reach \(voiceName) · say it again")
            watchOtherAudio()
            return
        }
        stop()
        notify(.ended(message))
    }

    func stop() {
        guard !closed else { return }
        transcribing?.cancel()
        transcribing = nil
        audioWatch?.cancel()
        audioWatch = nil
        dropPrewarm()
        sleeper?.stop()
        mini?.end()
        endSession(reason: "stop")
        web?.invalidateAndCancel()
        web = nil
        closed = true
        if let asleepSince { asleepSeconds += Date().timeIntervalSince(asleepSince) }
        asleepSince = nil
        if wakeCost > 0 {
            // Words written out after the last session: their own line.
            runCost += wakeCost
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live", model: LiveWakeAudio.model,
                                                          inputTokens: nil, outputTokens: nil, cost: wakeCost, milliseconds: 0))
            wakeCost = 0
        }
        Diagnostics.log("gptLive", ["ended": true, "seconds": Int(Date().timeIntervalSince(runStarted)),
                                    "asleepSeconds": Int(asleepSeconds), "wakes": wakes, "emptyWakes": emptyWakes,
                                    "cost": String(format: "%.4f", runCost), "backend": mini == nil ? backend : worker.model])
        actions?.stop()
    }
}
#endif

#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation
import WebRTC

/// The voice's events channel. Text only; audio is a media track.
private final class LiveChannel: NSObject, RTCDataChannelDelegate {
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

enum LiveTransportError: Error { case failed }

/// One WebRTC connection straight to OpenAI: the microphone and the voice go through WebRTC's own audio (with its echo
/// cancelling), and the events on the "oai-events" channel. The key is only sent to api.openai.com.
@MainActor
final class LivePeer {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    private let microphone: RTCAudioTrack
    func mute(_ muted: Bool) { microphone.isEnabled = !muted }
    /// Read the outgoing source only. No extra capture tap or retained audio.
    func inputLevel() async -> Double? {
        guard !closed, microphone.isEnabled else { return nil }
        return await withCheckedContinuation { continuation in
            connection.statistics { report in
                let source = report.statistics.values.first {
                    $0.type == "media-source" && $0.values["audioLevel"] != nil
                }
                let rms = (source?.values["audioLevel"] as? NSNumber)?.doubleValue
                continuation.resume(returning: rms)
            }
        }
    }

    private let connection: RTCPeerConnection
    private let channel: RTCDataChannel
    private let delegate: LiveChannel
    private var closed = false
    let events: AsyncStream<Data>
    var hasFailed: Bool { delegate.hasFailed }

    /// Why OpenAI didn't start the session.
    private(set) var refusedStatus: Int?
    private(set) var refusedBody = Data()

    init() throws {
        let factory = Self.factory
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: constraints, delegate: nil),
              let channel = connection.dataChannel(forLabel: LiveRealtime.channel, configuration: RTCDataChannelConfiguration())
        else { throw LiveTransportError.failed }
        self.connection = connection
        self.channel = channel
        let audio = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "microphone")
        microphone = audio
        guard connection.add(audio, streamIds: ["live"]) != nil else { throw LiveTransportError.failed }
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(512))
        events = pair.stream
        delegate = LiveChannel(pair.continuation)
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
        guard !closed, let sdp = connection.localDescription?.sdp else { throw LiveTransportError.failed }
        return sdp
    }

    /// Sends the offer; nil when the session started, otherwise why not.
    func connect(_ request: URLRequest, answer read: (Data) -> String?, refusal: (Int, Data) -> String) async throws -> String? {
        try Task.checkCancellation()
        guard !closed else { throw LiveTransportError.failed }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, [429, 503].contains(http.statusCode),
           let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "1"),
           delay.isFinite, (0...3).contains(delay) {
            try await Task.sleep(for: .seconds(delay))
            try Task.checkCancellation()
            guard !closed else { throw LiveTransportError.failed }
            (data, response) = try await session.data(for: request)
        }
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            refusedStatus = status
            refusedBody = data
            return refusal(status, data)
        }
        guard !closed, let answer = read(data) else { return "Bibbles couldn’t read the response." }
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        return nil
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

/// Live: GPT Realtime 2.1 Mini hears and speaks (`LiveRealtimeFlow`), and the selected Claude model does the tasks, asked by Bibbles itself
/// (`LiveMiniRun`). Bibbles runs every step with its own executor and checks. There is no other model to go on with: when one of
/// the two can't be reached, the user is told.
///
/// Deep sleep: after a quiet spell with no task working, the session is closed, so nothing is billed or sent, and Silero VAD
/// listens on the Mac. When the user speaks, what they said is written out (any language) and a new session starts with the
/// conversation so far and that request.
@MainActor
final class LiveAdapter {
    enum Event {
        case ready
        case caption(String)
        case ended(String)
    }

    static let voiceName = "Bibbles"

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
    private let notify: (Event) -> Void
    private var key = ""
    private var actions: LiveActions?
    private var workerKey = ""
    private var closed = false
    private var announcedReady = false

    // One awake session.
    private var peer: LivePeer?
    private var muted = false
    private var sharesWindow = true
    var onLevel: (Double?) -> Void = { _ in }
    private var meter: Task<Void, Never>?

    private func monitorInput() {
        meter?.cancel()
        guard let peer, ready, !muted else { return }
        meter = Task { [weak self, weak peer] in
            // WebRTC caches reports. Keep at most one request outstanding.
            while !Task.isCancelled, let peer, self?.peer === peer {
                let level = await peer.inputLevel()
                guard !Task.isCancelled, self?.peer === peer else { return }
                self?.onLevel(level)
                do { try await Task.sleep(for: .milliseconds(110)) }
                catch { return }
            }
        }
    }

    var onVoice: (String) -> Void = { _ in }
    var onWorking: (Bool) -> Void = { _ in }

    func mute(_ value: Bool) {
        guard !closed, value != muted else { return }
        muted = value
        peer?.mute(value)
        monitorInput()
        if isResting {
            if value {
                transcribing?.cancel()
                dropPrewarm()
                sleeper?.stop()
            } else {
                listenAgain(hint: nil)
            }
        }
    }
    private var receive: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var ready = false
    /// A session is being opened and isn't ready yet.
    private var connecting = false
    private var speaking = false
    private var spent = LiveTaskBill()
    private var bills: [String: LiveTaskBill] = [:]
    private var sessionStarted = Date()
    private var delegations = 0
    private var toolCalls = 0
    /// This session started from words heard while asleep, and nobody has spoken or answered in it yet.
    private var wokeQuietly = false
    private var answered = false
    // The whole run.
    private var history = LiveHistory()
    private var idle = LiveIdleClock(limit: LiveSleepSettings.after)
    private var strictness = LiveWakeStrictness()
    private var sleepEnabled = false
    private var sleeper: LiveSleeper?
    private var rest = Rest.awake
    private var prewarm: (peer: LivePeer, offer: Task<String, Error>)?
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

    /// the worker’s side of the run.
    private var mini: LiveMiniRun?
    private var miniStep: String?
    /// The awake session's voice.
    private var realtime: LiveRealtimeFlow?
    private var realtimeForm = LiveRealtime.Form.full
    /// What a session starts with after a sleep, sent once it is open.
    private var realtimeInput: [[String: Any]]?
    private var settling: Task<Void, Never>?
    private var web: URLSession?

    /// Writing out the words heard while asleep, until the next session's cost line takes it.
    private var wakeCost = 0.0

    /// A woken session that nobody speaks in, and that answers nothing, sleeps again after this.
    static let quietWakeLimit: TimeInterval = 15
    init(feed: LiveWindowFeed, notify: @escaping (Event) -> Void) {
        self.feed = feed
        self.notify = notify
    }

    /// `key`: OpenAI's, for the voice. `workerKey`: Anthropic's, for the tasks.
    func start(key: String, workerKey: String, actions: LiveActions, sharesWindow: Bool = true) {
        self.sharesWindow = sharesWindow
        self.key = key
        self.actions = actions
        self.workerKey = workerKey
        runStarted = Date()
        if sharesWindow { startWorker() }
        sleepEnabled = LiveSleepSettings.enabled
        if sleepEnabled {
            sleeper = LiveSleeper { [weak self] event in self?.heardWhileAsleep(event) }
            if sleeper == nil {
                // No Silero model in this build: Live stays awake, as before.
                sleepEnabled = false
                Diagnostics.log("live", ["sleep": "unavailable"])
            }
        }
        connect(input: nil, prepared: nil)
    }

    /// Opens a session: the first when Live starts; later ones when the user speaks after a sleep,
    /// with the conversation so far and what they said (`input`).
    private func connect(input: [[String: Any]]?, prepared: (peer: LivePeer, offer: Task<String, Error>)?) {
        let first = !announcedReady
        ready = false
        connecting = true
        spent = LiveTaskBill()
        bills.removeAll()
        delegations = 0
        toolCalls = 0
        speaking = false
        answered = false
        wokeQuietly = input != nil
        realtime = LiveRealtimeFlow()
        realtime?.isStop = { AgentVoiceCommand.parse($0) == .stop }
        realtimeInput = input
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled, self?.ready == false {
                self?.fail("Bibbles didn't answer. Check the OpenAI key and your internet, then try again.")
            }
        }
        receive = Task { [weak self] in
            guard let self else { return }
            if first {
                guard await AVCaptureDevice.requestAccess(for: .audio), !Task.isCancelled else {
                    if !Task.isCancelled { fail("Microphone access is required for Bibbles.") }
                    return
                }
                if sharesWindow && !CGPreflightScreenCaptureAccess() {
                    fail("Grant Screen Recording and Accessibility before sharing the screen with Bibbles.")
                    return
                }
            }
            do {
                let peer = try prepared?.peer ?? LivePeer()
                peer.mute(muted)
                self.peer = peer
                let sdp: String
                if let prepared { sdp = try await prepared.offer.value } else { sdp = try await peer.offer() }
                let refused = try await peer.connect(LiveRealtime.request(sdp: sdp, form: realtimeForm, key: key),
                                                     answer: LiveRealtime.answerSDP, refusal: LiveRealtime.refusal)
                if let refusal = refused {
                    Diagnostics.log("live", ["refused": true])
                    if let status = peer.refusedStatus, tryPlainerForm(status, peer.refusedBody) {
                        peer.close()
                        self.peer = nil
                        deadline?.cancel()
                        connect(input: input, prepared: nil)
                        return
                    }
                    // OpenAI is down for a moment: while waking, Live goes back to sleep and can be woken again.
                    fail(refusal, permanent: (peer.refusedStatus ?? 400) < 500)
                    return
                }
                sessionStarted = Date()
                realtime?.writesOut = realtimeForm == .full
                Diagnostics.log("live", ["connected": true, "voice": LiveRealtime.model, "worker": DoppioBrain.selected.rawValue,
                                         "effort": LiveHaikuWire.effort, "woken": input != nil, "form": realtimeForm.rawValue])
                for await data in peer.events {
                    guard !Task.isCancelled, !closed else { break }
                    guard !peer.hasFailed else { fail("Bibbles's event queue overflowed or disconnected."); break }
                    guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        fail("Bibbles received an invalid protocol message."); break
                    }
                    if event["type"] as? String == "bibbles.channel_open" { becomeReady() } else { handleRealtime(event) }
                }
                if !Task.isCancelled && !closed { fail("Bibbles disconnected. Check your internet, then try again.") }
            } catch {
                if !Task.isCancelled && !closed {
                    fail("Bibbles couldn't connect. Check the OpenAI key and your internet, then try again.")
                }
            }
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
        guard sharesWindow else {
            _ = tellVoice("Enable Share window before starting Doppio to use Mac tasks.", spoken: true)
            return
        }
        delegations += 1
        actions?.hear(history.recentUserText())
        mini?.delegated(id)
    }

    // MARK: Bibbles

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func handleRealtime(_ event: [String: Any]) {
        if let type = event["type"] as? String {
            onVoice(type)
            if type == "response.created" { speaking = false }
        }
        let steps = realtime?.take(event, now: now) ?? []
        if event["type"] as? String == "response.done", let line = realtime?.lastAnswer, !line.isEmpty { Diagnostics.log("live", line) }
        follow(steps)
    }

    private func follow(_ steps: [LiveRealtimeFlow.Step]) {
        for step in steps {
            switch step {
            case .speech:
                idle.touch()
                speaking = false
            case .heard(let text): heard(text, whole: true)
            case .said(let text): said(speaking && realtime?.beginsPiece == true ? " " + text : text)
            case .task(let id): delegated(id)
            case .settle: settle()
            case .expired:
                // The hour is over. Between tasks Live sleeps, instead of stopping.
                if sleepEnabled, !muted, ready, !isWorking { sleep() } else { fail(Self.ending("expired")) }
                return
            case .refused(let code):
                Diagnostics.log("live", ["providerError": true, "code": String(code.prefix(60))])
                fail(LiveRealtime.ended(by: code), permanent: true)
                return
            case .trouble(let code):
                Diagnostics.log("live", ["providerError": true, "code": String(code.prefix(60)), "goesOn": true])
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

    /// Show the result immediately and keep it in the conversation for follow-ups.
    private func tellVoice(_ text: String, spoken: Bool) -> Bool {
        guard ready, let peer, realtime != nil else { return false }
        let sends = realtime?.displayResult(text, moreComes: mini?.hasNewRequest == true, now: now) ?? []
        if spoken {
            speaking = false
            said(text)
            speaking = false
        }
        for event in sends { guard peer.send(event) else { return false } }
        settle()
        return true
    }

    /// OpenAI didn't take the session: once more without the setting it names, then with none. False: there is nothing left to
    /// leave out, or that wasn't the reason.
    private func tryPlainerForm(_ status: Int, _ body: Data) -> Bool {
        let next = LiveRealtime.form(after: realtimeForm, status: status, body: body)
        Diagnostics.log("live", ["realtime": "refused", "status": status, "names": LiveRealtime.refused(body),
                                 "form": realtimeForm.rawValue, "next": next?.rawValue ?? "none"])
        guard let next else { return false }
        realtimeForm = next
        return true
    }

    private func becomeReady() {
        guard !ready, !closed else { return }
        ready = true
        connecting = false
        failedWakes = 0
        deadline?.cancel()
        sessionStarted = Date()
        idle = LiveIdleClock(limit: max(LiveSleepSettings.after, LiveRealtime.sleepsAfter))
        if let input = realtimeInput {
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
        actions?.onStep("Say a task")
        monitorInput()
        watchIdle()
    }

    /// A display was added, removed, rearranged or set to another size: the controls Live read have moved, so the
    /// next step reads them afresh.
    func displaysChanged() {
        actions?.displaysChanged()
    }

    // MARK: Sleep

    /// A task is working, or about to: Live stays awake however long it takes.
    private var isWorking: Bool {
        actions?.isWorking == true || mini?.isWorking == true || realtime?.isBusy == true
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
                if !muted, !isWorking, quietWake || idle.mayClose(now: now, working: false) {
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
        Diagnostics.log("live", ["sleep": "asleep"])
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
        guard !muted, !closed else { return }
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
        guard prewarm == nil, let peer = try? LivePeer() else { return }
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
            Diagnostics.log("live", ["wake": "notWrittenOut", "status": status])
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
            Diagnostics.log("live", ["wake": meaningful ? "needsName" : "noWords", "speechMs": speechMs])
            listenAgain(hint: otherAudioAtOnset ? "Sound is playing · start with “Bibbles”" : nil)
            return
        }
        // A password box is in use: Live doesn't come back until it's done.
        guard !LiveSecurity.secureInput() else {
            dropPrewarm()
            listenAgain(hint: "Finish the password box, then say it again")
            return
        }
        wake(with: text)
    }

    private func listenAgain(hint: String?) {
        guard !muted, !closed else { return }
        do {
            try sleeper?.listen(rules: rules())
        } catch {
            fail("Live couldn't open the microphone to listen while asleep. Start Live again.", permanent: true)
            return
        }
        setRest(.asleep(hint: hint))
    }

    /// A new session, with the conversation so far and what the user just said: the voice answers it at once.
    private func wake(with text: String) {
        guard !muted, !closed else { return }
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
        Diagnostics.log("live", ["wake": "connecting", "history": input.count - 1])
        connect(input: input, prepared: prepared)
    }

    /// Ends the awake session: its cost goes in the log. The run goes on.
    private func endSession(reason: String) {
        meter?.cancel()
        meter = nil
        idleTask?.cancel()
        idleTask = nil
        deadline?.cancel()
        receive?.cancel()
        receive = nil
        feed.stop()
        settling?.cancel()
        settling = nil
        mini?.sessionEnded()
        if ready {
            logSession(reason: reason)
        }
        realtime = nil
        peer?.close()
        peer = nil
        ready = false
        connecting = false
        actions?.rest()
    }

    /// Two lines per awake session in the cost log, as two companies bill it: the voice (with writing out the words that woke
    /// it), and the tasks. Never what was said.
    private func logSession(reason: String) {
        let elapsed = Date().timeIntervalSince(sessionStarted)
        let voice = realtime?.bill.cost ?? 0
        let cost = voice + spent.cost + wakeCost
        runCost += cost
        LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live", model: LiveRealtime.name + " (voice)",
                                                      inputTokens: realtime?.bill.inputTokens, outputTokens: realtime?.bill.outputTokens,
                                                      cost: voice + wakeCost, milliseconds: Int(elapsed * 1_000)))
        for (name, spent) in bills {
            LocalCostLog.shared.record(LocalCostLog.Entry(date: Date(), feature: "live", model: name + " (tasks)",
                                                          inputTokens: spent.input, outputTokens: spent.output, cost: spent.cost,
                                                          milliseconds: Int(spent.seconds * 1_000)))
        }
        Diagnostics.log("live", ["session": reason, "seconds": Int(elapsed), "tasks": delegations, "tools": toolCalls,
                                 "cost": String(format: "%.4f", cost), "voiceCost": String(format: "%.4f", voice),
                                 "taskCost": String(format: "%.4f", spent.cost), "wakeCost": String(format: "%.5f", wakeCost),
                                 "answers": spent.answers, "in": spent.input, "cached": spent.cached, "out": spent.output])
        if let realtime { Diagnostics.log("live", ["realtime": realtime.bill.summary]) }
        wakeCost = 0
    }

    // MARK: Claude task worker

    /// The task worker is only created for sessions with window sharing.
    private func startWorker() {
        let key = workerKey, unit = LiveHaikuWire.unit
        let system = unit.worded(LiveActions.standingInstructions()) + LiveHaikuWire.instructions
        let tools = LiveMiniWire.tools(unit.worded(LiveActions.declarations()))
        mini = LiveMiniRun(system: system, tools: tools, hooks: LiveMiniRun.Hooks(
            act: { [weak self] name, input in await self?.miniAct(name, input) ?? ["error": "Live was stopped."] },
            cancelStep: { [weak self] in
                guard let self, let id = self.miniStep else { return }
                self.actions?.cancel([id])
            },
            picture: { [weak self] in await self?.windowPicture() },
            spots: { [weak self] in self?.actions?.spots() ?? [:] },
            send: { [weak self] body, seconds, isNew in
                guard let self, !self.closed else { throw CancellationError() }
                var request = try LocalBackend.anthropicRequest(body: [:], key: key)
                request.httpBody = body
                request.timeoutInterval = seconds
                return try await self.reply(to: request, isNew: isNew)
            },
            tell: { [weak self] text, spoken in self?.tellVoice(text, spoken: spoken) == true },
            onStep: { [weak self] step in self?.actions?.onStep(step) },
            spent: { [weak self] usage, seconds in
                self?.spent.add(usage, seconds: seconds)
                self?.bills[usage.model.name, default: LiveTaskBill()].add(usage, seconds: seconds)
            },
            shortcuts: { [weak self] in self?.actions?.shortcuts() },
            opens: { [weak self] in self?.actions?.whatToOpen(in: $0) },
            log: { Diagnostics.log("live", $0) },
            today: { LiveToday.line(Date()).replacingOccurrences(of: "The time when this session started", with: "The time now") },
            isStop: { AgentVoiceCommand.parse($0) == .stop },
            prepareWindow: { [weak self] in
                guard let self, self.ready, self.sharesWindow, !self.closed, !LiveSecurity.secureInput() else { return }
                self.actions?.prepare()
                if self.mini?.willLook == true { self.openFeed() }
            },
            working: { [weak self] working in
                guard let self, !self.closed else { return }
                self.idle.touch()
                // The window's pictures are only taken while a task needs them. The first one takes a moment to come, so one that
                // will be wanted is begun with the task.
                self.onWorking(working)
                if !working { self.feed.stop() }
            }))
        Diagnostics.log("live", ["worker": DoppioBrain.selected.rawValue, "systemChars": system.count,
                                 "toolsChars": (try? LiveMiniWire.data(tools))?.count ?? 0])
        actions?.keysFirst = true
        actions?.unit = unit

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

    /// One step of the worker’s, with all the checks and limits.
    private func miniAct(_ name: String, _ input: [String: Any]) async -> [String: Any] {
        guard let actions, !closed, ready else { return ["error": "Live was stopped."] }
        let id = "mini-" + UUID().uuidString
        if name != "get_screen" {
            toolCalls += 1
            Diagnostics.log("live", ["tool": name])
        }
        miniStep = id
        actions.admit(id, name: name)
        let response = await actions.run(name, args: input, id: id, drawingModel: mini?.taskModel)
        if miniStep == id { miniStep = nil }
        idle.touch()
        return response
    }

    private func openFeed() {
        guard ready, !closed, AXIsProcessTrusted(), !LiveSecurity.secureInput(), CGPreflightScreenCaptureAccess(),
              let front = ScreenTaskWindow.capture(panels: true), let app = NSRunningApplication(processIdentifier: front.pid), LiveSecurity.captureAllowed(app) else { return }
        feed.begin(front, protectingVideo: true, patience: 4)
    }

    /// The window in front, with password boxes hidden, only while a task needs it. The first one of a
    /// window takes a moment.
    private func windowPicture() async -> Data? {
        var why = "", hidden = 0
        for round in 0..<25 {
            if round > 0 { try? await Task.sleep(for: .milliseconds(100)) }
            guard ready, !closed, !Task.isCancelled, AXIsProcessTrusted(), !LiveSecurity.secureInput(),
                  CGPreflightScreenCaptureAccess(), let front = ScreenTaskWindow.capture(panels: true),
                  let app = NSRunningApplication(processIdentifier: front.pid), LiveSecurity.captureAllowed(app) else {
                why = ScreenTaskWindow.capture(panels: true) == nil ? "noWindow: " + ScreenTaskWindow.missing() : "notAllowed"
                break
            }
            feed.begin(front, protectingVideo: true, patience: 4)
            var marks = LivePictureMarks()
            let picture = await feed.picture(unit: LiveHaikuWire.unit) {
                marks = actions?.marks() ?? marks
                return marks
            }
            if let jpeg = picture.jpeg {
                Diagnostics.log("live", ["picture": "marks", "buttons": marks.tags.count, "clicks": marks.clicks.count])
                return jpeg
            }
            why = picture.why.rawValue
            guard picture.why == .hidden else { continue }
            // The app was too busy to say where its password boxes are, and a window that stands still sends no other frame.
            hidden += 1
            if hidden % 4 == 0 { feed.stop() }
        }
        Diagnostics.log("live", ["picture": "none", "why": why])
        return nil
    }

    static func ending(_ reason: String) -> String {
        switch reason {
        case "expired": return "Bibbles's session time ran out. Tap Live to start again."
        case "content": return "Bibbles ended the session over its content rules."
        case "connection_lost": return "Bibbles lost the connection. Check your internet, then try again."
        case "close_requested", "remote_hangup": return "Live stopped."
        default: return "Bibbles ended the session."
        }
    }

    /// Live stops and says why. A session that was starting after a sleep and didn't (no answer, the connection
    /// dropped) sends Live back to sleep instead, twice; a refused key, a broken microphone or model stop it.
    private func fail(_ message: String, permanent: Bool = false) {
        guard !closed else { return }
        if !permanent, isResting, connecting, sleeper != nil, failedWakes < 2 {
            failedWakes += 1
            Diagnostics.log("live", ["wake": "sessionFailed", "times": failedWakes])
            endSession(reason: "wakeFailed")
            asleepSince = Date()
            listenAgain(hint: "Couldn't reach \(Self.voiceName) · say it again")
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
        Diagnostics.log("live", ["ended": true, "seconds": Int(Date().timeIntervalSince(runStarted)),
                                    "asleepSeconds": Int(asleepSeconds), "wakes": wakes, "emptyWakes": emptyWakes,
                                    "cost": String(format: "%.4f", runCost), "worker": DoppioBrain.selected.rawValue])
        actions?.stop()
    }
}
#endif

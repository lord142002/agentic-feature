#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation
import WebRTC

/// GPT-Live's events channel. Text only; audio and the window picture are media tracks.
private final class GPTLiveChannel: NSObject, RTCDataChannelDelegate {
    let continuation: AsyncStream<Data>.Continuation

    init(_ continuation: AsyncStream<Data>.Continuation) {
        self.continuation = continuation
    }

    func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        switch channel.readyState {
        case .open: continuation.yield(Data(#"{"type":"bibbles.channel_open"}"#.utf8))
        case .closed: continuation.yield(Data(#"{"type":"bibbles.channel_closed"}"#.utf8))
        default: break
        }
    }

    func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, buffer.data.count <= 2_000_000 else { return }
        continuation.yield(buffer.data)
    }
}

/// One WebRTC connection straight to OpenAI: the microphone and GPT-Live's voice go through
/// WebRTC's own audio (with its echo cancelling), the window picture as a video track, and the
/// events on the "oai-events" channel. The key is only sent to api.openai.com.
@MainActor
final class GPTLivePeer {
    private let connection: RTCPeerConnection
    private let channel: RTCDataChannel
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let delegate: GPTLiveChannel
    private var closed = false
    let events: AsyncStream<Data>

    init() throws {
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
        source = factory.videoSource(forScreenCast: true)
        capturer = RTCVideoCapturer(delegate: source)
        let video = factory.videoTrack(with: source, trackId: "window")
        guard connection.add(video, streamIds: ["live"]) != nil else { throw RealtimeError.transport }
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(512))
        events = pair.stream
        delegate = GPTLiveChannel(pair.continuation)
        channel.delegate = delegate
    }

    /// Sends the offer with the session settings; nil when it started, otherwise why not.
    func connect(key: String, body: (String) -> [String: Any]) async throws -> String? {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer = try await connection.offer(for: constraints)
        try await connection.setLocalDescription(offer)
        for _ in 0..<75 where connection.iceGatheringState != .complete {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !closed, let sdp = connection.localDescription?.sdp else { throw RealtimeError.transport }
        var request = URLRequest(url: GPTLive.endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body(sdp))
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { return GPTLive.refusal(status: status, body: data) }
        guard !closed, let answer = GPTLive.answerSDP(data) else { return "GPT-Live sent an answer Bibbles can't read." }
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        return nil
    }

    func sendVideo(_ pixels: CVPixelBuffer) {
        guard !closed else { return }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        source.capturer(capturer, didCapture: frame)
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
@MainActor
final class GPTLiveAdapter {
    private let feed: LiveWindowFeed
    private let notify: (GeminiLiveAdapter.Event) -> Void
    private var peer: GPTLivePeer?
    private var actions: LiveActions?
    private var receive: Task<Void, Never>?
    private var screenTask: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var calls = GPTLiveCalls()
    private var ready = false
    private var closed = false
    private var share = false
    private var window: ScreenTaskWindow?
    private var windowBounds: CGRect?
    private var lastFrame = 0.0
    private var lastSent = Date.distantPast
    private var lastPrepare = Date.distantPast
    private var speaking = false
    private var backend = GPTLive.backendModel
    private var fellBack = false
    private var started = Date()
    private var seconds = 0.0
    private var delegations = 0
    private var toolCalls = 0

    init(feed: LiveWindowFeed, notify: @escaping (GeminiLiveAdapter.Event) -> Void) {
        self.feed = feed
        self.notify = notify
    }

    func start(key: String, share: Bool, actions: LiveActions) {
        self.actions = actions
        self.share = share
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled, self?.ready == false {
                self?.fail("GPT-Live didn't answer. Check the OpenAI key and your internet, then try again.")
            }
        }
        receive = Task { [weak self] in
            guard let self else { return }
            guard await AVCaptureDevice.requestAccess(for: .audio), !Task.isCancelled else {
                if !Task.isCancelled { fail("Microphone access is required for GPT-Live.") }
                return
            }
            if share && !CGPreflightScreenCaptureAccess() {
                fail("Grant Screen Recording and Accessibility before sharing the screen with GPT-Live.")
                return
            }
            do {
                let peer = try GPTLivePeer()
                self.peer = peer
                let tools = LiveActions.declarations(gemini: false)
                let instructions = LiveActions.instructions
                if let refusal = try await peer.connect(key: key, body: { sdp in
                    GPTLive.sessionBody(sdp: sdp, instructions: instructions, tools: tools)
                }) {
                    Diagnostics.log("gptLive", ["refused": refusal])
                    fail(refusal)
                    return
                }
                started = Date()
                Diagnostics.log("gptLive", ["connected": true, "voice": GPTLive.voiceModel, "backend": backend,
                                            "effort": GPTLive.effort])
                for await data in peer.events {
                    guard !Task.isCancelled, !closed else { break }
                    guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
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

    private func handle(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "bibbles.channel_open":
            becomeReady()
            return
        case "bibbles.channel_closed":
            fail("GPT-Live disconnected. Check your internet, then try again.")
            return
        default:
            break
        }
        switch GPTLive.parse(event) {
        case .started:
            becomeReady()
        case .heard(let text):
            guard !text.isEmpty else { return }
            speaking = false
            // Read the app in front while the user talks, so the first call doesn't wait.
            if Date().timeIntervalSince(lastPrepare) > 1.5 {
                lastPrepare = Date()
                actions?.prepare()
            }
        case .said(let text):
            guard !text.isEmpty else { return }
            notify(.caption(speaking ? text : "\n" + text))
            speaking = true
        case .delegated:
            delegations += 1
            actions?.endTurn()
            actions?.prepare()
        case .call(let id, let name, let arguments):
            run(id: id, name: name, arguments: arguments)
        case .backendDone:
            deliver(calls.backendDone())
        case .backendFailed(let message):
            Diagnostics.log("gptLive", ["backendFailed": message])
        case .error(let code, let message):
            Diagnostics.log("gptLive", ["error": code, "message": message])
            if !fellBack, GPTLive.refusesBackendModel(code: code, message: message) {
                // OpenAI doesn't take this backend name: switch to the one its docs name, and say so.
                fellBack = true
                backend = GPTLive.fallbackBackendModel
                peer?.send(GPTLive.backendUpdate(model: backend))
                actions?.onStep("GPT Sol 6.2 isn't available as GPT-Live's backend · using \(backend)")
            }
        case .closed(let reason):
            fail(Self.ending(reason))
        case .usage(let value):
            seconds = value
        case .other:
            break
        }
    }

    private func becomeReady() {
        guard !ready, !closed else { return }
        ready = true
        deadline?.cancel()
        notify(.ready)
        if share { startScreen() }
    }

    private func run(id: String, name: String, arguments: String) {
        guard let actions, !closed else { return }
        guard id.count <= 128, calls.called(id) else { return }
        toolCalls += 1
        guard LiveActions.names.contains(name) else {
            deliver(calls.result(id, output: #"{"error":"Tool not allowed."}"#))
            return
        }
        Diagnostics.log("gptLive", ["tool": name])
        actions.admit(id, name: name)
        Task { [weak self] in
            let response = await actions.run(name, args: GPTLive.arguments(arguments), id: id)
            guard let self, !self.closed else { return }
            // The new picture goes out with the result.
            if self.screenTask != nil { self.screenTick() }
            let output = (try? JSONSerialization.data(withJSONObject: response)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            self.deliver(self.calls.result(id, output: output))
        }
    }

    private func deliver(_ sends: [GPTLiveCalls.Send]) {
        for send in sends {
            switch send {
            case .output(let id, let output): peer?.send(GPTLive.output(callID: id, output: output))
            case .continueBackend: peer?.send(GPTLive.continueBackend())
            }
        }
    }

    // MARK: The window picture

    private func startScreen() {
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
        guard CGPreflightScreenCaptureAccess() else {
            screenTask?.cancel()
            screenTask = nil
            feed.stop()
            notify(.screenEnded("Screen Recording permission was revoked."))
            return
        }
        let active = ScreenTaskWindow.capture()
        if active != window || active?.bounds() != windowBounds {
            window = active
            windowBounds = active?.bounds()
            lastFrame = 0
            if let active, !ScreenApps.isNeverSwitch(active.appName) {
                feed.begin(active, protectingVideo: true)
            } else {
                feed.stop()
            }
        }
        guard let window, !ScreenApps.isNeverSwitch(window.appName) else { return }
        do {
            guard let frame = try feed.currentFrame() else { return }
            let now = Date()
            guard frame.time > lastFrame || now.timeIntervalSince(lastSent) >= 2 else { return }
            lastFrame = frame.time
            lastSent = now
            peer?.sendVideo(frame.value)
        } catch {
            // This window's frames couldn't be protected: none of them go out.
            feed.stop()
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

    private func fail(_ message: String) {
        guard !closed else { return }
        stop()
        notify(.ended(message))
    }

    func stop() {
        guard !closed else { return }
        if ready { peer?.send(GPTLive.close()) }
        closed = true
        ready = false
        Diagnostics.log("gptLive", ["ended": true, "seconds": Int(max(seconds, Date().timeIntervalSince(started))),
                                    "delegations": delegations, "tools": toolCalls, "backend": backend])
        actions?.stop()
        deadline?.cancel()
        receive?.cancel()
        screenTask?.cancel()
        feed.stop()
        peer?.close()
        peer = nil
    }
}
#endif

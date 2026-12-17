#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation
import WebRTC

struct RealtimeEvent: Decodable {
    let kind: String
    let text: String
}

enum RealtimeProvider: String {
    case openrouter, google, qwen

    var name: String {
        switch self {
        case .openrouter: return "OpenRouter"
        case .google: return "Gemini Live"
        case .qwen: return "Qwen Live"
        }
    }

    func describe(_ error: RealtimeError) -> String {
        error.localizedDescription.replacingOccurrences(of: "OpenRouter", with: name)
    }
}

enum RealtimeError: LocalizedError {
    case transport, unavailable, backlog, noVideo, expired, permission, missingKey, model, target

    case helper(Int32)

    var canReconnect: Bool {
        switch self {
        case .transport, .model, .noVideo: return true
        case .helper(let code): return [47, 48, 50].contains(code)
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .transport: return "WebRTC disconnected. Start a new live session."
        case .unavailable: return "The local WebRTC helper is missing. Rebuild the realtime preview."
        case .backlog: return "Audio fell behind. Live stopped to avoid losing words."
        case .noVideo: return "No video arrived. Check Screen Recording and keep the window visible."
        case .expired: return "Live timed out. Tap Live again to reconnect."
        case .permission: return "Allow Microphone, Accessibility and Screen Recording for Bibbles."
        case .missingKey: return "Add an OpenRouter API key in Developer → Provider keys to use OpenRouter Live."
        case .model: return "OpenRouter stopped streaming. Try connecting again."
        case .helper(let code):
            switch code {
            case 41: return "OpenRouter rejected this key. Update it in Developer → Provider keys."
            case 42: return "OpenRouter reported insufficient credits. Check the key’s spending limit."
            case 43: return "OpenRouter denied realtime access for this workspace."
            case 44: return "The selected realtime model is unavailable."
            case 45: return "OpenRouter rejected the realtime session settings."
            case 46: return "The secure connection to OpenRouter failed certificate verification."
            case 47: return "The realtime connection timed out. Try again."
            case 48: return "The network connection to OpenRouter closed."
            case 49: return "OpenRouter is rate limiting requests. Retry shortly."
            case 50: return "The OpenRouter realtime service could not connect."
            case 51: return "The local media helper encountered an unexpected error."
            default: return "The local media helper stopped (code \(code)). Rebuild the realtime preview."
            }
        case .target: return "Live stopped because the selected window changed."
        }
    }
}

private final class DataEvents: NSObject, RTCDataChannelDelegate {
    let continuation: AsyncThrowingStream<RealtimeEvent, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<RealtimeEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        if channel.readyState == .closed { continuation.finish(throwing: RealtimeError.transport) }
    }

    func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, buffer.data.count <= 16384,
              let event = try? JSONDecoder().decode(RealtimeEvent.self, from: buffer.data) else {
            continuation.finish(throwing: RealtimeError.transport)
            return
        }
        if case .dropped = continuation.yield(event) { continuation.finish(throwing: RealtimeError.backlog) }
    }
}

/// Prefer the signed, app-local helper. An unpackaged development build
/// can still use its sibling virtual environment, including test fixtures.
enum RealtimeRuntime {
    static var bundled: URL? {
        guard let path = Bundle.main.resourceURL?.appendingPathComponent("BibblesMedia/BibblesMedia"),
              FileManager.default.isExecutableFile(atPath: path.path) else { return nil }
        return path
    }

    static func launch(_ command: String, python: URL, script: URL, arguments: [String] = []) throws -> (URL, [String]) {
        if script.lastPathComponent == (command == "bridge" ? "bridge.py" : "quick_scroll.py"), let bundled {
            return (bundled, [command] + arguments)
        }
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else { throw RealtimeError.unavailable }
        return (python, ["-I", "-B", script.path] + arguments)
    }
}

/// One video track plus ordered 20 ms PCM messages. A finish marker on the
/// same channel cannot overtake audio. Only SDP and setup cross the pipes.
@MainActor
final class RealtimePeer {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    private let connection: RTCPeerConnection
    private let channel: RTCDataChannel
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let delegate: DataEvents
    private let process = Process()
    private var closed = false
    let events: AsyncThrowingStream<RealtimeEvent, Error>

    init() throws {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = Self.factory.peerConnection(with: config, constraints: constraints, delegate: nil),
              let channel = connection.dataChannel(forLabel: "bibbles", configuration: RTCDataChannelConfiguration())
        else { throw RealtimeError.transport }
        self.connection = connection
        self.channel = channel
        source = Self.factory.videoSource(forScreenCast: true)
        capturer = RTCVideoCapturer(delegate: source)
        let video = Self.factory.videoTrack(with: source, trackId: "window")
        guard connection.add(video, streamIds: ["screen"]) != nil else { throw RealtimeError.transport }
        let pair = AsyncThrowingStream<RealtimeEvent, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
        events = pair.stream
        delegate = DataEvents(pair.continuation)
        channel.delegate = delegate
    }

    func connect(python: URL, script: URL, key: String, provider: RealtimeProvider = .openrouter) async throws {
        let launch = try RealtimeRuntime.launch("bridge", python: python, script: script)
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer = try await connection.offer(for: constraints)
        try await connection.setLocalDescription(offer)
        for _ in 0..<150 where connection.iceGatheringState != .complete {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !closed, let sdp = connection.localDescription?.sdp, sdp.contains("a=candidate:") else {
            throw RealtimeError.transport
        }
        let input = Pipe()
        let output = Pipe()
        process.executableURL = launch.0
        process.arguments = launch.1
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [delegate] child in
            let code = child.terminationStatus
            delegate.continuation.finish(throwing: code == 0 ? RealtimeError.transport : RealtimeError.helper(code))
        }
        try process.run()
        let request = try JSONEncoder().encode(["sdp": sdp, "key": key, "provider": provider.rawValue]) + Data([10])
        let answer = try await Task.detached {
            try input.fileHandleForWriting.write(contentsOf: request)
            try input.fileHandleForWriting.close()
            var data = Data()
            while data.count < 128_000 {
                let chunk = output.fileHandleForReading.availableData
                guard !chunk.isEmpty else { throw RealtimeError.transport }
                data.append(chunk)
                if data.last == 10 { break }
            }
            guard let answer = try JSONDecoder().decode([String: String].self, from: data)["sdp"] else {
                throw RealtimeError.transport
            }
            return answer
        }.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
    }

    func sendVideo(_ pixels: CVPixelBuffer) {
        guard !closed else { return }
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        source.capturer(capturer, didCapture: frame)
    }

    func sendAudioIfReady(_ data: Data) throws -> Bool {
        guard !closed, channel.readyState == .open else { throw RealtimeError.transport }
        guard channel.bufferedAmount < 16_000 else { return false }
        try send(data)
        return true
    }

    func send(_ data: Data, binary: Bool = true) throws {
        guard !closed, channel.readyState == .open else { throw RealtimeError.transport }
        guard channel.bufferedAmount < 32_000,
              channel.sendData(RTCDataBuffer(data: data, isBinary: binary)) else { throw RealtimeError.backlog }
    }

    func close() {
        guard !closed else { return }
        closed = true
        delegate.continuation.finish()
        channel.delegate = nil
        channel.close()
        connection.close()
        if process.isRunning { process.terminate() }
    }
}
#endif

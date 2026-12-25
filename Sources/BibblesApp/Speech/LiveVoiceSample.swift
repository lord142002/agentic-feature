#if BIBBLES_DEVELOPER
import AVFoundation
import Foundation

/// Says a line in one of the Live voices, by the model that speaks in Live itself. Made once for each voice, then played from this Mac.
struct LiveVoiceLine {
    enum Step: Equatable { case wait, done, failed(String) }

    private(set) var pcm = Data()
    private(set) var bill = LiveRealtimeBill()

    static let url = URL(string: "wss://api.openai.com/v1/realtime?model=" + LiveRealtime.model)!

    static func setup(_ voice: LiveVoice) -> [String: Any] {
        let output: [String: Any] = ["voice": voice.rawValue, "format": ["type": "audio/pcm", "rate": 24_000] as [String: Any]]
        return ["type": "session.update",
                "session": ["type": "realtime", "output_modalities": ["audio"], "audio": ["output": output],
                            "instructions": "You read one line aloud, warm and quick, and say nothing else."] as [String: Any]]
    }

    static func say(_ line: String) -> [String: Any] {
        ["type": "response.create", "response": ["instructions": "Say exactly this: " + line]]
    }

    /// With a few Hindi words where many people speak it: a voice may be good at one and not at the other.
    static func line(region: String?) -> String {
        "Hi, I'm Bibbles. What should I do on your Mac?" + (region == "IN" ? " Boliye, kya karna hai?" : "")
    }

    mutating func take(_ event: [String: Any]) -> Step {
        switch event["type"] as? String {
        case "response.output_audio.delta":
            if let part = (event["delta"] as? String).flatMap({ Data(base64Encoded: $0) }) { pcm.append(part) }
            return .wait
        case "response.done":
            let response = event["response"] as? [String: Any] ?? [:]
            bill.response(response)
            if response["status"] as? String == "completed", !pcm.isEmpty { return .done }
            let error = (response["status_details"] as? [String: Any])?["error"] as? [String: Any]
            return .failed(error?["code"] as? String ?? "failed")
        case "error":
            return .failed((event["error"] as? [String: Any])?["code"] as? String ?? "failed")
        default:
            return .wait
        }
    }

    static func problem(_ code: String) -> String {
        if LiveRealtime.isOutOfCredit(code) { return "Your OpenAI credit has run out. Add credit on OpenAI's billing page." }
        if code == "invalid_api_key" { return "OpenAI didn't accept the key. Check it in Settings → Developer." }
        return "OpenAI couldn't make the sample. Try again."
    }
}

@MainActor
final class LiveVoiceSample: ObservableObject {
    @Published private(set) var playing: LiveVoice?
    /// Made for the first time: a second or two before it is heard.
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    private var player: AVAudioPlayer?
    private var work: Task<Void, Never>?

    func stop() {
        work?.cancel()
        player?.stop()
        playing = nil
        isLoading = false
    }

    func play(_ voice: LiveVoice) {
        stop()
        message = nil
        playing = voice
        isLoading = true
        work = Task { [weak self] in
            var problem: String?
            do {
                let audio = try await Self.audio(voice)
                guard let self, !Task.isCancelled else { return }
                let player = try AVAudioPlayer(data: audio)
                self.player = player
                self.isLoading = false
                player.play()
                try await Task.sleep(nanoseconds: UInt64((player.duration + 0.1) * 1_000_000_000))
            } catch let error as Problem {
                problem = error.text
            } catch {
                problem = "The sample couldn't be made. Check your internet, then try again."
            }
            guard let self, !Task.isCancelled else { return }
            self.playing = nil
            self.isLoading = false
            self.message = problem
        }
    }

    private struct Problem: Error { let text: String }

    private static func file(_ voice: LiveVoice) -> URL? {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("Bibbles/LiveVoices", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(voice.rawValue + ".wav")
    }

    private static func audio(_ voice: LiveVoice) async throws -> Data {
        let file = file(voice)
        if let file, let saved = try? Data(contentsOf: file), saved.count > 1_000 { return saved }
        guard let key = DeveloperKeychain.read(.openai), !key.isEmpty else { throw Problem(text: "Add your OpenAI key in Settings → Developer to hear it.") }
        var request = URLRequest(url: LiveVoiceLine.url, timeoutInterval: 15)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 4_000_000
        socket.resume()
        let limit = Task {
            try await Task.sleep(nanoseconds: 20_000_000_000)
            socket.cancel()
        }
        defer {
            limit.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            session.finishTasksAndInvalidate()
        }
        let started = Date()
        let line = LiveVoiceLine.line(region: Locale.current.region?.identifier)
        for event in [LiveVoiceLine.setup(voice), LiveVoiceLine.say(line)] {
            try await socket.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)))
        }
        var spoken = LiveVoiceLine()
        while true {
            try Task.checkCancellation()
            let data: Data
            switch try await socket.receive() {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            switch spoken.take(event) {
            case .wait: continue
            case .failed(let code): throw Problem(text: LiveVoiceLine.problem(code))
            case .done:
                LocalCostLog.shared.record(feature: "live voice sample", model: LiveRealtime.name, cost: spoken.bill.cost, started: started)
                let audio = OpenRouterSpeech.wav(fromPCM: spoken.pcm)
                if let file { try? audio.write(to: file, options: .atomic) }
                return audio
            }
        }
    }
}
#endif

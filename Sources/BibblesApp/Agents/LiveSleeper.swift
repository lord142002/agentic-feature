#if BIBBLES_DEVELOPER
import AVFoundation
import CoreAudio
import CoreML
import Foundation

/// Silero VAD v6 (MIT, snakers4/silero-vad; Core ML conversion by FluidInference, MIT) on the Mac's CPU: the
/// chance that each 32 ms of microphone audio is speech. Its LSTM state carries over from one chunk to the next.
/// Used only on one queue (LiveSleeper's).
final class SileroVAD {
    static var modelURL: URL? { Bundle.main.url(forResource: "silero-vad", withExtension: "mlmodelc") }

    private let model: MLModel
    private let audio: MLMultiArray
    private var hidden: MLMultiArray
    private var cell: MLMultiArray

    init?() {
        guard let url = Self.modelURL else { return nil }
        let configuration = MLModelConfiguration()
        // A tiny model, 31 times a second: the CPU answers at once and leaves the Neural Engine alone.
        configuration.computeUnits = .cpuOnly
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              let audio = try? MLMultiArray(shape: [NSNumber(value: 1), NSNumber(value: SileroFramer.inputCount)], dataType: .float32),
              let hidden = try? MLMultiArray(shape: [NSNumber(value: 1), NSNumber(value: 128)], dataType: .float32),
              let cell = try? MLMultiArray(shape: [NSNumber(value: 1), NSNumber(value: 128)], dataType: .float32) else { return nil }
        self.model = model
        self.audio = audio
        self.hidden = hidden
        self.cell = cell
        reset()
    }

    /// A new stretch of listening starts from silence.
    func reset() {
        for index in 0..<128 {
            hidden[index] = NSNumber(value: Float(0))
            cell[index] = NSNumber(value: Float(0))
        }
    }

    /// The chance (0–1) that this chunk is speech (576 samples: 64 of context, then 512 new); nil if Core ML failed.
    func probability(_ samples: [Float]) -> Float? {
        guard samples.count == SileroFramer.inputCount else { return nil }
        let pointer = audio.dataPointer.bindMemory(to: Float.self, capacity: samples.count)
        for (index, sample) in samples.enumerated() { pointer[index] = sample }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
                  "audio_input": MLFeatureValue(multiArray: audio),
                  "hidden_state": MLFeatureValue(multiArray: hidden),
                  "cell_state": MLFeatureValue(multiArray: cell)
              ]),
              let output = try? model.prediction(from: input),
              let speech = output.featureValue(for: "vad_output")?.multiArrayValue, speech.count > 0,
              let newHidden = output.featureValue(for: "new_hidden_state")?.multiArrayValue, newHidden.count == 128,
              let newCell = output.featureValue(for: "new_cell_state")?.multiArrayValue, newCell.count == 128 else { return nil }
        hidden = newHidden
        cell = newCell
        return speech[0].floatValue
    }
}

/// Live's ear while it sleeps: Bibbles' own microphone capture (16 kHz) through Silero VAD, all on the Mac.
/// Nothing goes anywhere until the user speaks; then what they said comes back once, to be written out.
final class LiveSleeper: @unchecked Sendable {
    enum Event {
        /// The user started speaking.
        case began
        /// They stopped: 16-bit mono PCM of what they said, with a little from just before.
        case ended(pcm16: Data, speechMs: Int)
        case failed(String)
    }

    /// Audio from just before the speech that goes with it, so the first syllable isn't cut off.
    static let preRollMs = 400
    /// The last two seconds, kept to take the pre-roll from.
    static let recentBytes = 2 * SileroFramer.sampleRate * 2

    private let queue = DispatchQueue(label: "bibbles.live.sleep", qos: .userInitiated)
    private let mic = MicrophoneCapture()
    private let vad: SileroVAD
    private let onEvent: @MainActor (Event) -> Void
    /// On the main actor.
    private var micRunning = false
    // Only on `queue`.
    private var framer = SileroFramer()
    private var gate = LiveWakeGate()
    private var recent = Data()
    private var utterance = Data()
    private var recording = false
    private var listening = false
    private var failures = 0

    /// nil when this build has no Silero model (Live then stays awake, as before).
    init?(onEvent: @escaping @MainActor (Event) -> Void) {
        guard let vad = SileroVAD() else { return nil }
        self.vad = vad
        self.onEvent = onEvent
        mic.onFrame = { [weak self] frame in
            let pcm = frame.linearPCM16
            self?.queue.async { self?.consume(pcm) }
        }
        mic.onError = { [weak self] _ in self?.report(.failed("The microphone stopped while Live was asleep.")) }
    }

    /// Starts listening for speech, or again after one, with these rules. Opens the microphone if it isn't open.
    @MainActor
    func listen(rules: LiveWakeGate.Rules) throws {
        queue.sync {
            framer.reset()
            gate = LiveWakeGate()
            gate.rules = rules
            vad.reset()
            utterance.removeAll()
            recording = false
            failures = 0
            listening = true
        }
        if !micRunning {
            try mic.start()
            micRunning = true
        }
    }

    /// Stricter or easier rules from now on (sound started or stopped playing): not in the middle of speech.
    func setRules(_ rules: LiveWakeGate.Rules) {
        queue.async { [self] in if !gate.isSpeaking { gate.rules = rules } }
    }

    /// Closes the microphone (the voice's own audio takes it when Live wakes).
    @MainActor
    func stop() {
        if micRunning {
            mic.stop()
            micRunning = false
        }
        queue.async { [self] in
            listening = false
            recording = false
            utterance.removeAll()
            recent.removeAll()
        }
    }

    private func consume(_ pcm: Data) {
        guard listening else { return }
        recent.append(pcm)
        if recent.count > Self.recentBytes { recent.removeFirst(recent.count - Self.recentBytes) }
        if recording { utterance.append(pcm) }
        for input in framer.append(pcm16: pcm) {
            guard let probability = vad.probability(input) else {
                failures += 1
                if failures >= 3 {
                    listening = false
                    report(.failed("Silero VAD stopped working."))
                }
                return
            }
            failures = 0
            switch gate.feed(probability) {
            case .none:
                break
            case .began(let leadMs):
                let bytes = min(recent.count, (leadMs + Self.preRollMs) * SileroFramer.sampleRate / 1_000 * 2)
                utterance = Data(recent.suffix(bytes))
                recording = true
                report(.began)
            case .ended(let speechMs, _):
                // Nothing more is heard until Live decides (wake, or listen again).
                recording = false
                listening = false
                let said = utterance
                utterance = Data()
                report(.ended(pcm16: said, speechMs: speechMs))
                return
            }
        }
    }

    private func report(_ event: Event) {
        let onEvent = onEvent
        Task { @MainActor in onEvent(event) }
    }
}

/// Whether another app is playing sound on the Mac (a video, a song, a call): its voices could sound like the user.
enum LiveOtherAudio {
    static func playing() -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        // Core Audio's process objects (macOS 14.2): kAudioHardwarePropertyProcessObjectList ('prs#'),
        // kAudioProcessPropertyPID ('ppid'), kAudioProcessPropertyIsRunningOutput ('piro'). By their codes, so the
        // app still builds with an older SDK; on an older macOS the default output device answers instead.
        if let processes = objects(AudioObjectID(kAudioObjectSystemObject), selector: code("prs#")), !processes.isEmpty {
            return processes.contains { process in
                guard let pid: Int32 = value(process, selector: code("ppid")), pid != own else { return false }
                let running: UInt32 = value(process, selector: code("piro")) ?? 0
                return running != 0
            }
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        let running: UInt32 = value(device, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0
        return running != 0
    }

    private static func code(_ text: String) -> AudioObjectPropertySelector {
        text.utf8.reduce(0) { ($0 << 8) | AudioObjectPropertySelector($1) }
    }

    private static func objects(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func value<T: FixedWidthInteger>(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var result: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return nil }
        return result
    }
}
#endif

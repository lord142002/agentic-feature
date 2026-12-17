import Foundation

enum SpeechToText {
    static let deepgramName = "Deepgram (Bibbles Worker)"
    private(set) static var active = deepgramName
    static var lastUsed: String?
    static var label: String { lastUsed ?? active }

    static func makeStream(configuration: BibblesConfiguration) -> TranscriptionStreaming {
        WorkerTranscriptionStream()
    }
}

/// Buffers PCM while the hotkey is held and transcribes a WAV on release.
final class WorkerTranscriptionStream: TranscriptionStreaming {
    var onUpdate: ((TranscriptionUpdate) -> Void)?
    var onError: ((Error) -> Void)?
    var finalizationTimeoutSeconds: Double { 30 }

    private let session: URLSession
    private var audio = Data()
    private var localModeAtStart: Bool?
    private var request: Task<Void, Never>?

    init(session: URLSession = .shared) { self.session = session }

    func configure(for mode: SpeechMode) { SpeechToText.lastUsed = nil }

    func connect() async throws {
        await disconnect()
        let localMode = Backends.isLocal
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if localMode { try LocalBackend.ensureTranscriptionReady() }
        #endif
        try await Backends.current.ensureReady()
        guard Backends.isLocal == localMode else { throw CancellationError() }
        localModeAtStart = localMode
    }

    func send(_ frame: PCMFrame) async throws {
        guard localModeAtStart != nil else { throw TranscriptionStreamError.disconnected }
        audio.append(frame.linearPCM16)
    }

    func finalizeUtterance() async throws {
        guard let localMode = localModeAtStart else { throw TranscriptionStreamError.disconnected }
        guard Backends.isLocal == localMode else { throw CancellationError() }
        guard !audio.isEmpty else { throw TranscriptionStreamError.noAudio }
        let wav = OpenRouterSpeech.wav(fromPCM: audio, sampleRate: PCMFrame.sampleRate)
        audio = Data()
        request = Task { [weak self] in
            guard let self else { return }
            do {
                let transcript = try await self.transcribe(wav: wav, localMode: localMode)
                try Task.checkCancellation()
                guard Backends.isLocal == localMode else { throw CancellationError() }
                SpeechToText.lastUsed = transcript.provider
                self.onUpdate?(TranscriptionUpdate(text: transcript.text, isFinal: true, completesUtterance: true))
            } catch {
                guard !Task.isCancelled else { return }
                self.onError?(error)
            }
        }
    }

    private func transcribe(wav: Data, localMode: Bool) async throws -> (text: String, provider: String) {
        guard Backends.isLocal == localMode else { throw CancellationError() }
        let language = SpeechLanguage.current.requestCode
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        if localMode { return try await LocalBackend().transcription(wav: wav, language: language, session: session) }
        #endif
        let text = try await WorkerAPI.transcribe(wav: wav, language: language, session: session, expectedLocalMode: localMode)
        return (text, SpeechToText.deepgramName)
    }

    func disconnect() async {
        request?.cancel()
        request = nil
        audio = Data()
        localModeAtStart = nil
    }
}

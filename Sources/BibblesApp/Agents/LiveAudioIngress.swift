#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

/// A single consumer and a bounded newest-first buffer between the audio tap and
/// the main actor. A busy UI must not accumulate one task for every 20 ms frame.
@MainActor
final class LiveAudioIngress {
    private var task: Task<Void, Never>?
    private var continuation: AsyncStream<PCMFrame>.Continuation?

    func start(mic: MicrophoneCapture, consume: @escaping @MainActor (PCMFrame) -> Void) {
        stop()
        let pair = AsyncStream<PCMFrame>.makeStream(bufferingPolicy: .bufferingNewest(24))
        continuation = pair.continuation
        mic.onFrame = { frame in _ = pair.continuation.yield(frame) }
        task = Task {
            for await frame in pair.stream {
                guard !Task.isCancelled else { break }
                guard frame.capturedAt.duration(to: .now) < .milliseconds(500) else { continue }
                consume(frame)
            }
        }
    }

    func stop() {
        task?.cancel()
        continuation?.finish()
        task = nil
        continuation = nil
    }
}
#endif

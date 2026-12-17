#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

/// A short, explicitly armed listening window. Only a direction can leave the decoder.
@MainActor
final class QuickScroll {
    private let process = Process()
    private let input = Pipe()
    private let queue = DispatchQueue(label: "bibbles.quick-scroll", qos: .userInitiated)
    private var task: Task<Void, Never>?
    private var preroll: [Data] = []

    func start(python: URL, command: String? = nil, receive: @escaping @MainActor (String) -> Void) throws {
        guard let script = Bundle.main.url(forResource: "quick_scroll", withExtension: "py") else {
            throw RealtimeError.unavailable
        }
        let output = Pipe()
        let launch = try RealtimeRuntime.launch("quick", python: python, script: script, arguments: command.map { [$0] } ?? [])
        process.executableURL = launch.0
        process.arguments = launch.1
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        task = Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled else { return }
                    receive(line)
                }
            } catch {}
            if !Task.isCancelled { receive("ended") }
        }
    }

    func append(_ data: Data, detected: Bool) {
        // Retain 160 ms of quiet lead-in so silence cannot end the decoder before speech starts.
        if !detected {
            if preroll.count == 8 { preroll.removeFirst() }
            preroll.append(data)
            return
        }
        let packets = preroll + [data]
        preroll.removeAll(keepingCapacity: true)
        let writer = input.fileHandleForWriting
        queue.async {
            for packet in packets { try? writer.write(contentsOf: packet) }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if process.isRunning { process.terminate() }
        let writer = input.fileHandleForWriting
        queue.async { try? writer.close() }
    }
}
#endif

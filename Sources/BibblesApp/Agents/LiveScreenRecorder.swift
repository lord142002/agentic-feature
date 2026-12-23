#if BIBBLES_DEVELOPER
import AppKit

/// Live's screen recording: the Mac's own screencapture records the main display to a .mov on the Desktop,
/// with clicks shown and, only when asked, the microphone. It stops when asked, after 30 minutes, or when Live
/// stops. Nothing leaves the Mac.
@MainActor
final class LiveScreenRecorder {
    static let shared = LiveScreenRecorder()
    static let maxSeconds = 1_800

    private var process: Process?
    private var input: Pipe?
    private var file: URL?
    private var started: Date?

    var isRecording: Bool { process?.isRunning == true }

    func start(sound: Bool) async -> [String: Any] {
        guard !isRecording else { return ["error": "A screen recording is already running. Say stop to save it."] }
        guard CGPreflightScreenCaptureAccess() else { return ["error": "Bibbles needs Screen Recording permission to record the screen."] }
        guard let desktop = FileLocation.desktop.url else { return ["error": "Couldn't find the Desktop folder."] }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = ScreenFileTools.freeURL(desktop.appendingPathComponent("Screen Recording \(formatter.string(from: Date())).mov"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -v video, -k clicks shown, -x no sound effects, -V the longest it records, -g the microphone too.
        process.arguments = ["-v", "-k", "-x", "-V", String(Self.maxSeconds)] + (sound ? ["-g"] : []) + [url.path]
        let pipe = Pipe()
        // Writing to it after screencapture has ended must not stop Bibbles.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            Diagnostics.log("live", ["recording": "notStarted"])
            return ["error": "The screen recording didn't start."]
        }
        self.process = process
        input = pipe
        file = url
        started = Date()
        // It ends at once when it can't record.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard process.isRunning else {
            clear()
            Diagnostics.log("live", ["recording": "endedAtOnce", "status": Int(process.terminationStatus)])
            return ["error": "The screen recording didn't start. Check that Bibbles has Screen Recording permission"
                    + (sound ? " and Microphone access." : ".")]
        }
        Diagnostics.log("live", ["recording": "started", "sound": sound])
        return ["ok": "Recording the screen" + (sound ? " with the microphone" : "") + " to the Desktop. Say stop to save it (30 minutes at most)."]
    }

    func stop() async -> [String: Any] {
        guard let process, let file else { return ["error": "No screen recording is running."] }
        let seconds = started.map { Int(Date().timeIntervalSince($0)) } ?? 0
        if process.isRunning {
            // screencapture stops on any key typed to it, as in Terminal; else on control-C.
            try? input?.fileHandleForWriting.write(contentsOf: Data("q\n".utf8))
            if !(await Self.wait(for: process, seconds: 4)) {
                process.interrupt()
                if !(await Self.wait(for: process, seconds: 4)) { process.terminate() }
            }
        }
        clear()
        // The movie is written out as it ends.
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
            Diagnostics.log("live", ["recording": "noFile"])
            return ["error": "The recording stopped but no file was saved."]
        }
        Diagnostics.log("live", ["recording": "saved", "seconds": seconds])
        return ["ok": "Saved the screen recording (\(seconds / 60) min \(seconds % 60) s) as “\(file.lastPathComponent)” on the Desktop.",
                "path": LiveShot.homePath(file)]
    }

    private func clear() {
        try? input?.fileHandleForWriting.close()
        process = nil
        input = nil
        file = nil
        started = nil
    }

    private static func wait(for process: Process, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 100_000_000) }
        return !process.isRunning
    }
}
#endif

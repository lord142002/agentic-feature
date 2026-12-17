import Darwin
import Foundation

/// Point-in-time input. The runner receives only these bytes on standard input.
struct JavaScriptRunInput: Equatable {
    let name: String
    let bytes: Data
    let revision: String
    let inputType: String
    let isDraft: Bool

    init?(file: LocalCodingProject.File, snapshot: WorkspaceExecutionSnapshot) {
        guard file.isRunnableJavaScript, snapshot.files.count == 1,
              let entry = snapshot.files.first, entry.path == file.relativePath else { return nil }
        name = entry.path
        bytes = entry.bytes
        revision = snapshot.revisionLabel
        isDraft = entry.isDraft
        inputType = file.id.pathExtension.lowercased() == "mjs" ? "module" : "commonjs"
    }
}

enum LocalJavaScriptRuntime {
    static let image = "node:24.23.0-bookworm-slim@sha256:f3690d9da7fcdea20facb2f14f08cbd0f6e442164d8b4bae44f11e850597b48f"
    private static let docker = URL(fileURLWithPath: "/Applications/Docker.app/Contents/Resources/bin/docker")
    private static let socket = "unix://" + NSHomeDirectory() + "/.docker/run/docker.sock"

    enum Issue: LocalizedError {
        case missingDocker
        case unavailable
        case cleanupUnconfirmed(String)

        var errorDescription: String? {
            switch self {
            case .missingDocker: return "Docker Desktop isn’t installed. This run needs Docker Desktop."
            case .unavailable: return "Couldn’t prepare the runtime. Start Docker Desktop and load the pinned Node image."
            case .cleanupUnconfirmed(let name): return "Couldn’t confirm cleanup of container \(name). Check Docker Desktop."
            }
        }
    }

    struct Result: Equatable {
        enum Ending: Equatable {
            case exited(Int32)
            case stopped
            case timedOut
        }

        let ending: Ending
        let output: String
    }

    static func createArguments(name: String, inputType: String) -> [String] {
        containerArguments(name: name, memory: "192m") + [
            "--entrypoint", "/usr/bin/timeout", image, "--kill-after=1s", "10s",
            "/usr/local/bin/node", "--input-type=" + inputType, "-"
        ]
    }

    static func devServerArguments(name: String) -> [String] {
        containerArguments(name: name, memory: "384m") + [
            "--tmpfs", "/tmp:rw,nosuid,nodev,size=64m,mode=1777",
            "--workdir", "/tmp",
            "--env", "HOME=/tmp", "--env", "HOST=127.0.0.1", "--env", "PORT=\(LocalDevServer.port)",
            "--entrypoint", "/usr/bin/timeout", image, "--kill-after=1s", "\(LocalDevServer.lifetime)s",
            "/usr/local/bin/node", "--input-type=module", "--eval", LocalDevServer.program
        ]
    }

    private static func containerArguments(name: String, memory: String) -> [String] {
        [
            "container", "create", "--name", name,
            "--interactive", "--rm", "--pull=never", "--network=none", "--read-only", "--init",
            "--cap-drop=ALL", "--security-opt=no-new-privileges=true", "--user=65534:65534",
            "--pids-limit=32", "--memory=\(memory)", "--memory-swap=\(memory)", "--cpus=0.5",
            "--ulimit", "core=0:0", "--log-driver=none", "--no-healthcheck"
        ]
    }

    static func run(_ input: JavaScriptRunInput) async throws -> Result {
        try await run(source: input.bytes, inputType: input.inputType)
    }

    static func run(_ input: LocalTypeScriptPage.Request) async throws -> Result {
        try await run(source: input.program, inputType: "module")
    }

    private static func run(source: Data, inputType: String) async throws -> Result {
        try await run(source: source, arguments: { createArguments(name: $0, inputType: inputType) }, timeout: 16)
    }

    static func runDevServer(_ input: LocalDevServer.Input, updates: AsyncStream<DevServerOutput.Update>.Continuation) async throws -> Result {
        defer { updates.finish() }
        let output = DevServerOutput(input: input)
        return try await run(source: input.payload, arguments: { devServerArguments(name: $0) },
                             timeout: TimeInterval(LocalDevServer.lifetime + 5),
                             receive: { output.append($0) }, publish: { updates.yield(output.snapshot()) })
    }

    private static func run(source: Data, arguments: @escaping @Sendable (String) -> [String], timeout: TimeInterval,
                            receive: (@Sendable (Data) -> Void)? = nil, publish: (@Sendable () -> Void)? = nil) async throws -> Result {
        guard FileManager.default.isExecutableFile(atPath: docker.path) else { throw Issue.missingDocker }
        let stop = RunStopFlag()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Swift.Result {
                        try perform(source, arguments: arguments, timeout: timeout, stop: stop, receive: receive, publish: publish)
                    })
                }
            }
        }, onCancel: { stop.cancel() })
    }

    private static func perform(_ source: Data, arguments: (String) -> [String], timeout: TimeInterval,
                                stop: RunStopFlag, receive: (@Sendable (Data) -> Void)?,
                                publish: (@Sendable () -> Void)?) throws -> Result {
        if stop.requested { return Result(ending: .stopped, output: "") }

        let scratch = try FileManager.default.url(for: .itemReplacementDirectory,
                                                   in: .userDomainMask,
                                                   appropriateFor: FileManager.default.temporaryDirectory,
                                                   create: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let inputFile = scratch.appendingPathComponent("stdin.js")
        try source.write(to: inputFile, options: .atomic)

        let name = "bibbles-js-" + UUID().uuidString.lowercased()
        let created = try command(arguments(name),
                                  config: scratch, timeout: 8, stop: nil)

        guard created.code == 0 && !created.interrupted else {
            if created.interrupted { try removeOwnedContainer(name, config: scratch) }
            throw Issue.unavailable
        }

        if stop.requested {
            try removeOwnedContainer(name, config: scratch)
            return Result(ending: .stopped, output: "")
        }

        let attached: CommandResult
        do {
            attached = try command(["container", "start", "--attach", "--interactive", name],
                                   config: scratch, timeout: timeout, stop: stop, input: inputFile,
                                   receive: receive, publish: publish)
        } catch {
            try removeOwnedContainer(name, config: scratch)
            throw error
        }
        try removeOwnedContainer(name, config: scratch)

        let ending: Result.Ending
        if stop.requested {
            ending = .stopped
        } else if attached.interrupted || (receive != nil && attached.code == 124) {
            ending = .timedOut
        } else {
            ending = .exited(attached.code)
        }
        return Result(ending: ending, output: displayOutput(attached.bytes, truncated: attached.truncated))
    }

    private static func removeOwnedContainer(_ name: String, config: URL) throws {
        let removal = try command(["container", "rm", "--force", name], config: config, timeout: 6, stop: nil)
        let missing = String(decoding: removal.bytes, as: UTF8.self).contains("No such container: " + name)
        guard !removal.interrupted, removal.code == 0 || missing else { throw Issue.cleanupUnconfirmed(name) }
    }

    private struct CommandResult {
        let code: Int32
        let interrupted: Bool
        let bytes: Data
        let truncated: Bool
    }

    private static func command(_ arguments: [String], config: URL, timeout: TimeInterval,
                                stop: RunStopFlag?, input: URL? = nil,
                                receive: (@Sendable (Data) -> Void)? = nil,
                                publish: (@Sendable () -> Void)? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = docker
        process.arguments = ["--config", config.path, "--host", socket] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": config.path, "LANG": "C"]
        process.currentDirectoryURL = config

        let stdin = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? stdin?.close() }
        process.standardInput = stdin ?? FileHandle.nullDevice

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        try? output.fileHandleForWriting.close()

        let captured = BoundedRunOutput()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { drained.leave() }
            while let bytes = try? output.fileHandleForReading.read(upToCount: 4096), !bytes.isEmpty {
                captured.append(bytes)
                receive?(bytes)
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var nextPublish = ProcessInfo.processInfo.systemUptime
        var interrupted = false
        while process.isRunning {
            let now = ProcessInfo.processInfo.systemUptime
            if stop?.requested == true || now >= deadline {
                interrupted = true
                // This PID belongs to the Docker client launched above. The
                // owned container itself is removed by exact name separately.
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                break
            }
            if let publish, now >= nextPublish {
                publish()
                nextPublish = now + 0.25
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        process.waitUntilExit()
        drained.wait()
        publish?()
        try? output.fileHandleForReading.close()
        let result = captured.snapshot()
        return CommandResult(code: process.terminationStatus, interrupted: interrupted,
                             bytes: result.0, truncated: result.1)
    }

    static func displayOutput(_ bytes: Data, truncated: Bool) -> String {
        let decoded = String(decoding: bytes, as: UTF8.self)
        let filtered = decoded.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" ||
                (scalar.properties.generalCategory != .control && scalar.properties.generalCategory != .format)
        }
        return String(String.UnicodeScalarView(filtered)) + (truncated ? "\n[Output truncated]" : "")
    }
}

private final class RunStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var requested: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private final class BoundedRunOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var truncated = false

    func append(_ bytes: Data) {
        lock.withLock {
            let remaining = 32 * 1024 - data.count
            data.append(bytes.prefix(remaining))
            if bytes.count > remaining { truncated = true }
        }
    }

    func snapshot() -> (Data, Bool) { lock.withLock { (data, truncated) } }
}

import Foundation
import XCTest
@testable import BibblesApp

final class LocalDevServerTests: XCTestCase {
    func testManifestAndOfflineRuntimeArguments() throws {
        let input = try makeInput()
        let files = try XCTUnwrap(JSONSerialization.jsonObject(with: input.payload) as? [[String: String]])
        XCTAssertEqual(files.compactMap { $0["path"] }, ["heading.mjs", "package.json", "server.mjs"])
        XCTAssertThrowsError(try makeInput(manifest: #"{"name":"no-dev-script"}"#))

        let arguments = LocalJavaScriptRuntime.devServerArguments(name: "bibbles-owned")
        for flag in ["--network=none", "--pull=never", "--user=65534:65534", "--read-only", "--rm", "--init", "PORT=4173"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        for flag in ["--mount", "--volume", "--publish", "--privileged", "--use-api-socket"] {
            XCTAssertFalse(arguments.contains { $0 == flag || $0.hasPrefix(flag + "=") }, flag)
        }
    }

    func testFramingKeepsReadinessAvailableAfterTerminalOutputLimit() throws {
        let input = try makeInput()
        let output = DevServerOutput(input: input)
        let log = try JSONSerialization.data(withJSONObject: ["log": "working\u{1b}\n" + String(repeating: "x", count: 1024)])
        for _ in 0..<40 { output.append(log + Data([10])) }
        XCTAssertNil(output.snapshot().page)

        let html = "<h1>Verified preview</h1>"
        let frame = try JSONSerialization.data(withJSONObject: ["html": Data(html.utf8).base64EncodedString()])
        output.append(frame.prefix(4))
        XCTAssertNil(output.snapshot().page)
        output.append(frame.dropFirst(4) + Data([10]))

        let update = output.snapshot()
        XCTAssertTrue(update.log.hasPrefix("working\n"))
        XCTAssertTrue(update.log.hasSuffix("[Output truncated]"))
        XCTAssertEqual(update.page, .init(id: input.id, revision: input.revision, html: html))
    }

    @MainActor
    func testRestartWaitsForCleanupAndUsesLatestUnsavedSource() async throws {
        let runtime = ControlledRuntime()
        let (workspace, root) = try await openWorkspace(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        await runtime.publishPage("First revision")
        try await waitUntil { workspace.serverPage?.html == "First revision" }
        let previousRevision = workspace.serverPage?.revision
        let source = try XCTUnwrap(workspace.localBuffers?.project.files.first { $0.relativePath == "server.mjs" })
        workspace.selectLocalFile(source)
        workspace.editLocalFile("first draft", file: source)
        workspace.restartDevServer()
        await runtime.waitForStop()
        XCTAssertTrue(workspace.isRestartingDevServer)
        XCTAssertEqual(workspace.serverPage?.revision, previousRevision)
        let startsBeforeCleanup = await runtime.inputs.count
        XCTAssertEqual(startsBeforeCleanup, 1)

        workspace.editLocalFile("latest draft", file: source)
        await runtime.finish()
        try await waitUntil { await runtime.inputs.count == 2 }
        let inputs = await runtime.inputs
        XCTAssertNotEqual(inputs[1].revision, previousRevision)
        let files = try XCTUnwrap(JSONSerialization.jsonObject(with: inputs[1].payload) as? [[String: String]])
        let sourceBytes = try XCTUnwrap(files.first { $0["path"] == "server.mjs" }?["bytes"])
        XCTAssertEqual(Data(base64Encoded: sourceBytes), Data("latest draft".utf8))
        XCTAssertEqual(try String(contentsOf: source.id, encoding: .utf8), "saved server")

        await runtime.publishPage("New revision")
        try await waitUntil { workspace.serverPage?.html == "New revision" }
        XCTAssertFalse(workspace.isRestartingDevServer)
        XCTAssertFalse(workspace.devServerNeedsRestart)
        workspace.stopLocalFile()
        await runtime.waitForStop()
        await runtime.finish()
        try await waitUntil { !workspace.isRunningLocalFile }
    }

    @MainActor
    func testStopDuringRestartPreventsReplacement() async throws {
        let runtime = ControlledRuntime()
        let (workspace, root) = try await openWorkspace(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        await runtime.publishPage("Original")
        try await waitUntil { workspace.serverPage != nil }
        let file = try XCTUnwrap(workspace.localBuffers?.selected)
        workspace.editLocalFile(#"{"scripts":{"dev":"node updated.mjs"}}"#, file: file)
        workspace.restartDevServer()
        await runtime.waitForStop()
        workspace.stopLocalFile()
        await runtime.finish()
        try await waitUntil { !workspace.isRunningLocalFile }
        XCTAssertNil(workspace.serverPage)
        XCTAssertEqual(workspace.runStatus, "Stopped.")
        let starts = await runtime.inputs.count
        XCTAssertEqual(starts, 1)
    }

    func testDockerDevServerReadinessAndStop() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BIBBLES_DOCKER_SMOKE"] == "1",
                          "Requires Docker Desktop and the pinned Node image")
        let input = try makeInput()
        let (updates, continuation) = AsyncStream<DevServerOutput.Update>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let run = Task { try await LocalJavaScriptRuntime.runDevServer(input, updates: continuation) }
        defer { run.cancel() }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 35_000_000_000)
            run.cancel()
        }
        defer { timeout.cancel() }
        var html: String?
        for await update in updates {
            if let page = update.page {
                html = page.html
                run.cancel()
                break
            }
        }
        let result = try await run.value
        XCTAssertEqual(html, "<h1>Hello from the dev server</h1>")
        XCTAssertEqual(result.ending, .stopped)
    }

    private func makeInput(manifest: String = #"{"scripts":{"dev":"node server.mjs"}}"#) throws -> LocalDevServer.Input {
        let files = [
            "package.json": manifest,
            "heading.mjs": "export const heading = 'Hello from the dev server';",
            "server.mjs": """
            import { createServer } from 'node:http';
            import { heading } from './heading.mjs';
            createServer((request, response) => {
                response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
                response.end('<h1>' + heading + '</h1>');
            }).listen(Number(process.env.PORT), process.env.HOST);
            """
        ]
        let snapshot = try WorkspaceExecutionSnapshot(files: files.map {
            .init(path: $0.key, bytes: Data($0.value.utf8), isDraft: false)
        })
        return try LocalDevServer.Input(snapshot: snapshot)
    }

    @MainActor
    private func openWorkspace(_ runtime: ControlledRuntime) async throws -> (CodingFixtureWorkspace, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try #"{"scripts":{"dev":"node server.mjs"}}"#.write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "saved server".write(to: root.appendingPathComponent("server.mjs"), atomically: true, encoding: .utf8)
        let workspace = CodingFixtureWorkspace { input, updates in try await runtime.run(input, updates: updates) }
        workspace.loadProject(at: root)
        try await waitUntil { !workspace.isOpeningProject }
        let manifest = try XCTUnwrap(workspace.localBuffers?.project.files.first(where: \.isRootPackageManifest))
        workspace.selectLocalFile(manifest)
        workspace.runDevServer()
        try await waitUntil { await runtime.inputs.count == 1 }
        return (workspace, root)
    }

    @MainActor
    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw TestIssue.timedOut }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private enum TestIssue: Error { case timedOut }

    private actor ControlledRuntime {
        private(set) var inputs: [LocalDevServer.Input] = []
        private var updates: AsyncStream<DevServerOutput.Update>.Continuation?
        private var cleanup: CheckedContinuation<Void, Never>?
        private var stopping = false

        func run(_ input: LocalDevServer.Input, updates: AsyncStream<DevServerOutput.Update>.Continuation) async throws -> LocalJavaScriptRuntime.Result {
            inputs.append(input)
            self.updates = updates
            stopping = false
            await withTaskCancellationHandler {
                await withCheckedContinuation { cleanup = $0 }
            } onCancel: {
                Task { await self.requestStop() }
            }
            return .init(ending: .stopped, output: "")
        }

        func publishPage(_ html: String) {
            guard let input = inputs.last else { return }
            updates?.yield(.init(log: "", page: .init(id: input.id, revision: input.revision, html: html)))
        }

        private func requestStop() { stopping = true }

        func waitForStop() async {
            let deadline = ContinuousClock.now + .seconds(3)
            while !stopping && ContinuousClock.now < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(stopping, "Expected the run to receive a stop request")
        }

        func finish() {
            cleanup?.resume()
            cleanup = nil
        }
    }
}

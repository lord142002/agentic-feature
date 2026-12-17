import Foundation
import XCTest
@testable import BibblesApp

final class LocalJavaScriptRuntimeTests: XCTestCase {
    func testRunFreezesTheSelectedDraftAndRevision() throws {
        let (root, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var buffers = LocalCodingBuffers(project: project)
        try buffers.select(file)
        buffers.edit("console.log('draft');", in: file)
        let input = try XCTUnwrap(JavaScriptRunInput(file: file, snapshot: buffers.executionSnapshot(selecting: [file])))
        buffers.edit("console.log('newer');", in: file)
        let newer = try XCTUnwrap(JavaScriptRunInput(file: file, snapshot: buffers.executionSnapshot(selecting: [file])))

        XCTAssertEqual(String(decoding: input.bytes, as: UTF8.self), "console.log('draft');")
        XCTAssertNotEqual(input.revision, newer.revision)
        XCTAssertEqual(input.inputType, "module")
        XCTAssertEqual(try String(contentsOf: file.id, encoding: .utf8), "console.log('saved');")
    }

    func testRunHasAnOfflineBoundaryAndNoHostMounts() {
        let arguments = LocalJavaScriptRuntime.createArguments(name: "test-owned", inputType: "module")
        for flag in ["--pull=never", "--network=none", "--user=65534:65534", "--read-only",
                     "--cap-drop=ALL", "--pids-limit=32", "--memory=192m", "--rm"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        for flag in ["--mount", "--volume", "--publish", "--env-file", "--privileged", "--use-api-socket"] {
            XCTAssertFalse(arguments.contains(flag), flag)
        }
        XCTAssertTrue(LocalJavaScriptRuntime.image.contains("@sha256:"))
        XCTAssertEqual(arguments.suffix(3), ["/usr/local/bin/node", "--input-type=module", "-"])
    }

    func testOutputRemovesTerminalControls() {
        let output = Data("hi\u{1b}[2J\u{202e}\nworld".utf8)
        XCTAssertEqual(LocalJavaScriptRuntime.displayOutput(output, truncated: true),
                       "hi[2J\nworld\n[Output truncated]")
    }

    func testDockerSmokeWithPreloadedImage() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BIBBLES_DOCKER_SMOKE"] == "1",
                          "Requires Docker Desktop and the pinned Node image")
        let (root, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var buffers = LocalCodingBuffers(project: project)
        try buffers.select(file)
        buffers.edit("""
        import { existsSync } from 'node:fs';
        import { networkInterfaces } from 'node:os';
        console.log(existsSync('/var/run/docker.sock'), Object.keys(networkInterfaces()).join(','));
        """, in: file)
        let input = try XCTUnwrap(JavaScriptRunInput(file: file, snapshot: buffers.executionSnapshot(selecting: [file])))
        let result = try await LocalJavaScriptRuntime.run(input)
        XCTAssertEqual(result.ending, .exited(0))
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "false lo")
    }

    private func fixture() throws -> (URL, LocalCodingProject, LocalCodingProject.File) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let url = root.appendingPathComponent("example.mjs")
        try "console.log('saved');".write(to: url, atomically: true, encoding: .utf8)
        let project = try LocalCodingProject(folder: root)
        let file = try XCTUnwrap(project.files.first)
        return (root, project, file)
    }
}

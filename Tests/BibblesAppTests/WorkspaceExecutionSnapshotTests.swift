import Foundation
import XCTest
@testable import BibblesApp

final class WorkspaceExecutionSnapshotTests: XCTestCase {
    func testSnapshotKeepsOnlySelectedFilesAndTracksExactDraftBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, source) in ["index.ts": "export const value = 1", "package.json": "{}", "other.ts": "// excluded"] {
            try source.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let project = try LocalCodingProject(folder: root)
        let source = try XCTUnwrap(project.files.first { $0.relativePath == "index.ts" })
        let manifest = try XCTUnwrap(project.files.first { $0.relativePath == "package.json" })
        var buffers = LocalCodingBuffers(project: project)
        try buffers.select(source)
        buffers.edit("export const value = 2", in: source)
        let snapshot = try buffers.executionSnapshot(selecting: [manifest, source])
        XCTAssertEqual(snapshot.revision, try buffers.executionSnapshot(selecting: [source, manifest]).revision)
        XCTAssertEqual(snapshot.files.map(\.path), ["index.ts", "package.json"])
        XCTAssertEqual(snapshot.files.map(\.isDraft), [true, false])
        buffers.edit("export const value = 3", in: source)
        XCTAssertNotEqual(snapshot.revision, try buffers.executionSnapshot(selecting: [manifest, source]).revision)
        XCTAssertEqual(String(decoding: snapshot.files[0].bytes, as: UTF8.self), "export const value = 2")
        XCTAssertEqual(try String(contentsOf: source.id, encoding: .utf8), "export const value = 1")

        try "external edit".write(to: source.id, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try buffers.executionSnapshot(selecting: [source, manifest]))
        XCTAssertEqual(buffers.activeDocument?.text, "export const value = 3")
    }

    func testSnapshotRejectsPathEscapesAndDuplicateFiles() {
        let inside = WorkspaceExecutionSnapshot.File(path: "src/index.ts", bytes: Data(), isDraft: false)
        for path in ["/tmp/file.ts", "../file.ts", "src/../file.ts", "src//file.ts"] {
            let invalid = WorkspaceExecutionSnapshot.File(path: path, bytes: Data(), isDraft: false)
            XCTAssertThrowsError(try WorkspaceExecutionSnapshot(files: [invalid]))
        }
        XCTAssertThrowsError(try WorkspaceExecutionSnapshot(files: [inside, inside]))
    }
}

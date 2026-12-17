import Foundation
import XCTest
@testable import BibblesApp

final class LocalCodingProjectTests: XCTestCase {
    func testSwitchingFilesKeepsDraftsAndSavesOnlyTheSelectedFile() throws {
        try withProject { root in
            let firstURL = try write("const a = 1\n", at: "a.ts", in: root)
            let secondURL = try write("const b = 2\n", at: "src/b.tsx", in: root)
            let project = try LocalCodingProject(folder: root)
            let first = try XCTUnwrap(project.files.first { $0.relativePath == "a.ts" })
            let second = try XCTUnwrap(project.files.first { $0.relativePath == "src/b.tsx" })
            var buffers = LocalCodingBuffers(project: project)

            try buffers.select(first)
            buffers.edit("const a = 7\n", in: first)
            try buffers.select(second)
            buffers.edit("stale editor callback", in: first)
            buffers.edit("const b = 8\n", in: second)
            try buffers.save()
            XCTAssertTrue(buffers.hasDrafts)
            XCTAssertEqual(try String(contentsOf: firstURL, encoding: .utf8), "const a = 1\n")
            XCTAssertEqual(try String(contentsOf: secondURL, encoding: .utf8), "const b = 8\n")

            try buffers.select(first)
            XCTAssertEqual(buffers.activeDocument?.text, "const a = 7\n")
            try buffers.save()
            buffers.edit("const a = 99\n", in: first)
            try buffers.save()
            XCTAssertEqual(try String(contentsOf: firstURL, encoding: .utf8), "const a = 99\n")
            XCTAssertFalse(buffers.hasDrafts)
        }
    }

    func testDiscoverySkipsHiddenGeneratedAndLinkedEntries() throws {
        try withProject { root in
            _ = try write("ok", at: "src/main.ts", in: root)
            _ = try write("hidden", at: ".config/hidden.ts", in: root)
            _ = try write("package", at: "node_modules/dep/index.js", in: root)
            _ = try write("large", at: "README.md", in: root)
            _ = try write(String(repeating: "a", count: LocalCodingProject.maxFileBytes + 1),
                          at: "large.ts", in: root)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked.ts"),
                                                       withDestinationURL: root.appendingPathComponent("src/main.ts"))

            let project = try LocalCodingProject(folder: root)
            XCTAssertEqual(project.files.map(\.relativePath), ["src/main.ts"])
        }
    }

    func testSaveProtectsExternalChangesAndRejectsAReplacedDirectory() throws {
        try withProject { root in
            let source = try write("first", at: "src/index.ts", in: root)
            let other = try write("outside", at: ".outside/index.ts", in: root)
            let project = try LocalCodingProject(folder: root)
            let file = try XCTUnwrap(project.files.first)
            var buffers = LocalCodingBuffers(project: project)
            try buffers.select(file)
            buffers.edit("draft", in: file)
            try "external edit".write(to: source, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try buffers.save())
            XCTAssertEqual(buffers.activeDocument?.text, "draft")
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "external edit")

            let originalDirectory = source.deletingLastPathComponent()
            try FileManager.default.moveItem(at: originalDirectory, to: root.appendingPathComponent(".original"))
            try FileManager.default.createSymbolicLink(at: originalDirectory, withDestinationURL: other.deletingLastPathComponent())
            XCTAssertThrowsError(try buffers.save())
            XCTAssertThrowsError(try project.open(file))
            XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "outside")
        }
    }

    private func withProject(_ test: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try test(root)
    }

    private func write(_ text: String, at path: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}

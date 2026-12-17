import Foundation
import XCTest
@testable import BibblesApp

final class CodingFixtureDocumentTests: XCTestCase {
    func testPatchPreservesUnsavedEditorChangesAndOnlySaveWritesToDisk() throws {
        var document = try CodingFixtureDocument.create()
        defer { try? FileManager.default.removeItem(at: document.url.deletingLastPathComponent()) }
        document.edit("// User note\n" + document.text)
        let patch = try makePatch(document)

        try document.apply(patch)
        XCTAssertTrue(document.text.hasPrefix("// User note\n"))
        XCTAssertTrue(document.text.contains("return projects.length;"))
        XCTAssertTrue(document.isDirty)
        XCTAssertEqual(try String(contentsOf: document.url, encoding: .utf8), CodingFixtureDocument.initialText)

        try document.save()
        XCTAssertEqual(try String(contentsOf: document.url, encoding: .utf8), document.text)
        XCTAssertFalse(document.isDirty)
    }

    func testStalePatchCannotOverwriteNewerBuffer() throws {
        var document = try CodingFixtureDocument.create()
        defer { try? FileManager.default.removeItem(at: document.url.deletingLastPathComponent()) }
        let patch = try makePatch(document)
        let newerText = document.text + "\n// New edit"
        document.edit(newerText)

        XCTAssertThrowsError(try document.apply(patch)) {
            XCTAssertEqual($0 as? CodingFixtureDocument.Issue, .stalePatch)
        }
        XCTAssertEqual(document.text, newerText)
    }

    func testExternalChangeBlocksPatchAndSaveWhileKeepingDraft() throws {
        var document = try CodingFixtureDocument.create()
        defer { try? FileManager.default.removeItem(at: document.url.deletingLastPathComponent()) }
        let draft = document.text + "\n// Draft"
        document.edit(draft)
        let patch = try makePatch(document)
        let external = "// External change"
        try external.write(to: document.url, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try document.apply(patch)) {
            XCTAssertEqual($0 as? CodingFixtureDocument.Issue, .diskConflict)
        }
        XCTAssertThrowsError(try document.save()) {
            XCTAssertEqual($0 as? CodingFixtureDocument.Issue, .diskConflict)
        }
        XCTAssertEqual(document.text, draft)
        XCTAssertEqual(try String(contentsOf: document.url, encoding: .utf8), external)
    }

    private func makePatch(_ document: CodingFixtureDocument) throws -> CodingFixtureDocument.Patch {
        try XCTUnwrap(CodingFixtureDocument.Patch(snapshot: document.snapshot,
                                                 original: "return projects.length - 1;",
                                                 replacement: "return projects.length;"))
    }
}

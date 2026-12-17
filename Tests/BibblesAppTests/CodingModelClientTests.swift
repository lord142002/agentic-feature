import Foundation
import XCTest
@testable import BibblesApp

final class CodingModelClientTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/private-project-path/projects.ts")

    func testOnlySyntheticContextIsSentAndPatchUsesOriginalRevision() async throws {
        let snapshot = CodingFixtureDocument.Snapshot(url: url, revision: 7, text: CodingFixtureDocument.initialText)
        let patch = try await CodingModelClient.propose(goal: "Fix the project total", snapshot: snapshot) { messages, limit in
            XCTAssertEqual(limit, 600)
            XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
            let content = try XCTUnwrap(messages.last?["content"])
            XCTAssertFalse(content.contains(self.url.path))
            let payload = try JSONDecoder().decode([String: String].self, from: Data(content.utf8))
            XCTAssertEqual(payload, ["goal": "Fix the project total", "filename": "projects.ts",
                                     "source": CodingFixtureDocument.initialText])
            return #"{"version":1,"action":"replace","original":"return projects.length - 1;","replacement":"return projects.length;"}"#
        }
        let edit = try XCTUnwrap(patch)
        XCTAssertEqual(edit.url, url)
        XCTAssertEqual(edit.expectedRevision, 7)
        XCTAssertEqual(edit.replacement, "return projects.length;")
    }

    func testEditingSampleBlocksTransport() async {
        let snapshot = CodingFixtureDocument.Snapshot(
            url: url, revision: 8, text: CodingFixtureDocument.initialText + "// user work"
        )
        do {
            _ = try await CodingModelClient.propose(goal: "Fix the project total", snapshot: snapshot) { _, _ in
                XCTFail("Modified editor content must never trigger transport")
                return ""
            }
            XCTFail("Expected privacy guard")
        } catch {
            XCTAssertEqual(error as? CodingModelClient.Issue, .modifiedSample)
        }
    }

    func testResponseCannotChangeScopeOrProposeUnknownActions() {
        let snapshot = CodingFixtureDocument.Snapshot(url: url, revision: 0, text: CodingFixtureDocument.initialText)
        let invalid = [
            #"{"version":1,"action":"replace","original":"projects.length - 1","replacement":"0","path":"other.ts"}"#,
            #"{"version":1,"action":"terminal.run","command":"npm test"}"#,
            #"{"version":true,"action":"no_change"}"#,
            #"{"version":1,"action":"replace","original":"projects","replacement":"items"}"#,
            #"{"version":1,"action":"replace","original":"missing anchor","replacement":"0"}"#
        ]
        for response in invalid {
            XCTAssertThrowsError(try CodingModelClient.parse(response, snapshot: snapshot), response)
        }
        XCTAssertNil(try CodingModelClient.parse(#"{"version":1,"action":"no_change"}"#, snapshot: snapshot))
    }
}

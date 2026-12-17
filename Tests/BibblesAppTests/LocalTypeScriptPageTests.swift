import Foundation
import XCTest
@testable import BibblesApp

final class LocalTypeScriptPageTests: XCTestCase {
    func testOnlyOneCompleteSuccessfulResponseBecomesAPreview() throws {
        let request = try fixture()
        let html = "<h1>Fieldnote</h1>"
        let frame = "BIBBLES_PAGE_\(request.id.uuidString):" + Data(html.utf8).base64EncodedString()
        let (page, logs) = try request.parse(.init(ending: .exited(0), output: "Rendered\n" + frame))
        XCTAssertEqual(page.html, html)
        XCTAssertEqual(page.revision, request.revision)
        XCTAssertEqual(logs, "Rendered")
        for result in [
            LocalJavaScriptRuntime.Result(ending: .stopped, output: frame),
            .init(ending: .exited(1), output: frame),
            .init(ending: .exited(0), output: frame + "\n" + frame),
            .init(ending: .exited(0), output: "unframed HTML")
        ] {
            XCTAssertThrowsError(try request.parse(result))
        }
    }

    func testOnlyStandalonePageEntriesAreAccepted() throws {
        let snapshot = try WorkspaceExecutionSnapshot(files: [
            .init(path: "projects.ts", bytes: Data("export const n = 1".utf8), isDraft: false)
        ])
        XCTAssertThrowsError(try LocalTypeScriptPage.Request(snapshot: snapshot))
    }

    func testLiveDockerRender() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BIBBLES_DOCKER_SMOKE"] == "1",
                          "Requires Docker Desktop and the pinned Node image")
        let request = try fixture()
        let result = try await LocalJavaScriptRuntime.run(request)
        let (page, _) = try request.parse(result)
        XCTAssertEqual(page.html, "<h1>Projects: 3</h1>")
    }

    private func fixture() throws -> LocalTypeScriptPage.Request {
        let code = """
        export function render(): string {
          const total: number = 3;
          return '<h1>Projects: ' + total + '</h1>';
        }
        """
        return try LocalTypeScriptPage.Request(snapshot: WorkspaceExecutionSnapshot(files: [
            .init(path: "page.mts", bytes: Data(code.utf8), isDraft: true)
        ]))
    }
}

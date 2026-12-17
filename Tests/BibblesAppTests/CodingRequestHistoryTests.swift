import Foundation
import XCTest
@testable import BibblesApp

final class CodingRequestHistoryTests: XCTestCase {
    func testProjectDraftAndHistoryStayOutOfSampleScope() throws {
        let project = CodingRequestHistory.Scope.project(URL(fileURLWithPath: "/test/Fieldnote"))
        var history = CodingRequestHistory()
        history.setDraft("  Fix the local form  ", in: project)
        history.setDraft("Fix the sample", in: .sample)

        let request = try XCTUnwrap(history.preparedRequest(in: project))
        XCTAssertEqual(request, "Fix the local form")
        history.record(request, in: project)
        XCTAssertEqual(history.draft(in: project), "")
        XCTAssertEqual(history.requests(in: project).map(\.text), ["Fix the local form"])
        XCTAssertEqual(history.preparedRequest(in: .sample), "Fix the sample")
        XCTAssertTrue(history.requests(in: .sample).isEmpty)

        history.forget(project)
        XCTAssertTrue(history.requests(in: project).isEmpty)
        XCTAssertEqual(history.draft(in: .sample), "Fix the sample")
    }

    func testUnassignedAndOversizedRequestsCannotBeSubmitted() {
        var history = CodingRequestHistory()
        history.setDraft("Build a project", in: .noProject)
        history.setDraft(String(repeating: "é", count: 501), in: .sample)
        XCTAssertNil(history.preparedRequest(in: .noProject))
        XCTAssertNil(history.preparedRequest(in: .sample))
    }
}

#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
@testable import BibblesApp

final class ScreenResearchNoteTests: XCTestCase {
    private let source = WebSearchSource(title: "Club results", url: URL(string: "https://example.com/results?a=1&b=2")!)

    func testTableTargetsNotesAndRequiresRequestedRows() throws {
        let task = try XCTUnwrap(ScreenResearchNote("Create a table on Notes app of the last 5 football matches of Real Madrid"))
        let header = ["Opponent", "Score"]
        let rows = [header] + (1...5).map { ["Team \($0)", "2–1"] }
        let spec = ScreenTableSpec(title: "Club <Results>", rows: rows, app: "Excel", sources: ["made up"])
        let plan = ScreenPlan(summary: "Latest results", steps: [.makeTable(spec)])
        XCTAssertNil(task.deliverable(plan, sources: []))
        XCTAssertNil(task.deliverable(.init(summary: "", steps: [.makeTable(.init(title: "Incomplete", rows: [header]))]),
                                      sources: [source]))
        let steps = try XCTUnwrap(task.deliverable(plan, sources: [source])).steps
        guard case .makeTable(let prepared) = try XCTUnwrap(steps.first) else {
            return XCTFail("Expected a Notes table")
        }
        XCTAssertEqual(ScreenTable.target(preferred: prepared.app, hasExcel: true, hasNumbers: true), .notes)
        XCTAssertEqual(prepared.sources, [source.url.absoluteString])
        let html = ScreenTable.notesHTML(prepared)
        XCTAssertTrue(ScreenTable.matchesNotesTable(html, rows: 6))
        XCTAssertTrue(html.contains("Club &lt;Results&gt;"))
        XCTAssertTrue(html.contains(#"href="https://example.com/results?a=1&amp;b=2""#))
    }

    func testRankedListRequiresSequentialEntriesAndKeepsSources() throws {
        let task = try XCTUnwrap(ScreenResearchNote("Create a list of the top 10 richest CEOs"))
        let rankings = (1...10).map { "\($0). Executive \($0)" }.joined(separator: "\n")
        let plan = ScreenPlan(summary: "Ranking", steps: [.newNote("Ranked CEOs\nAs of 16 Dec\n" + rankings)])
        XCTAssertNil(task.deliverable(.init(summary: "", steps: [.newNote("Ranked CEOs\n1. Here")]), sources: [source]))
        let result = try XCTUnwrap(task.deliverable(plan, sources: [source]))
        guard case .newNote(let note) = try XCTUnwrap(result.steps.first) else { return XCTFail("Expected a note") }
        XCTAssertTrue(note.contains("10. Executive 10"))
        XCTAssertTrue(note.contains(source.url.absoluteString))
        XCTAssertNil(ScreenResearchNote("Create a list of the top 10 richest CEOs in Excel"))
        XCTAssertNil(ScreenResearchNote("Create a list of the top 10 names from this document"))
        XCTAssertNil(ScreenResearchNote("Who are the top 10 richest CEOs?"))
    }
}
#endif

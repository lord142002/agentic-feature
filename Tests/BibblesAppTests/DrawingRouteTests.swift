import XCTest
@testable import BibblesApp

final class DrawingRouteTests: XCTestCase {
    func testChartLevelsBypassCreativeSketchAndPlanner() {
        for request in ["draw immediate support and resistance", "/draw support and resistance on a trading chart",
                        "Can you mark the nearest support level?", "plot S&R", "Highlight resistance on this chart"] {
            XCTAssertTrue(ScreenQuestionKind.isDrawing(request), request)
            XCTAssertFalse(ScreenSketch.isRequested(request), request)
            XCTAssertEqual(ScreenQuestionKind.classify(request), .chartAnalysis)
            XCTAssertEqual(IntentRouter().route(transcript: request, mode: .command), .screen(question: request))
            XCTAssertEqual(IntentRouter().route(transcript: request, mode: .dictation), .dictate)
        }
        XCTAssertFalse(ScreenQuestionKind.requestsLevels("Find customer support"))
        XCTAssertFalse(ScreenQuestionKind.requestsLevels("Find resistance bands online"))
        XCTAssertTrue(ScreenQuestionKind.isDrawing("Draw a sailboat"))
        XCTAssertTrue(ScreenQuestionKind.isDrawing("Draw a house"))
        XCTAssertFalse(ScreenQuestionKind.isDrawing("Open Notes"))
    }

    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
    func testDrawingRequestUsesSonnetAndNoDesktopTools() throws {
        let body = MessagesVisionProvider.requestBody(model: ClaudeAPI.chartModel, question: "Draw support and resistance",
            imageData: Data([1,2,3]), ocr: [], pointerInImage: nil, kind: .chartAnalysis)
        let request = try LocalBackend.drawingRequest(body: body, key: "test-only")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "anthropic/claude-sonnet-5.5")
        XCTAssertEqual(json["max_tokens"] as? Int, 1024)
        XCTAssertEqual((json["provider"] as? [String: String])?["data_collection"], "deny")
        XCTAssertNil(json["tools"])
        XCTAssertNil(json["plugins"])
    }

    func testRepeatedPlanStopsOnlyWhenObservationAlsoRepeats() {
        var guardrail = ScreenRepetitionGuard()
        func check(_ step: String, page: String = "fixed") -> Bool {
            guardrail.repeats(app: "Demo", controls: ["Target"], page: page, steps: [step])
        }
        XCTAssertFalse(check("A"))
        XCTAssertFalse(check("A"))
        XCTAssertTrue(check("A"))
        for i in 0...8 { XCTAssertFalse(check("A", page: String(i))) }
        for step in ["A","B","A","B"] { XCTAssertFalse(check(step)) }
        XCTAssertTrue(check("A"))
    }
    #endif
}

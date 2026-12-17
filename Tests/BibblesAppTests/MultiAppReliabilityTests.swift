#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
@testable import BibblesApp

final class MultiAppReliabilityTests: XCTestCase {
    func testLocalTransferNeedsOneCompleteRecordAndAnExplicitScratchDestination() throws {
        let request = "Read the project and transfer code. Switch to the already-open TextEdit scratch document and write exactly one line in the format Project: <project> | Code: <transfer code>. Leave it open."
        let transfer = try XCTUnwrap(ExplicitDocumentTransfer(request))
        let record = "Project: Echo. Transfer code: RIVER-417."
        XCTAssertEqual(transfer.output(from: [record, record]), "Project: Echo | Code: RIVER-417")
        XCTAssertNil(transfer.output(from: ["Project: Echo", "Transfer code: RIVER-417"]))
        XCTAssertNil(transfer.output(from: [record, "Project: Maple. Transfer code: FROST-84."]))
        XCTAssertNil(ExplicitDocumentTransfer(request.replacingOccurrences(of: "TextEdit", with: "Mail")))
        XCTAssertNil(ExplicitDocumentTransfer(request + " Send it."))
        XCTAssertNil(ExplicitDocumentTransfer(request.replacingOccurrences(of: ". Switch", with: ". Do not switch")))
    }

    func testTerraLeadsTheLivePlannerRoutes() {
        let terra = ModelCatalog.gpt61Terra
        let sonnet = ModelCatalog.sonnet55OpenRouter
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: nil), [terra, sonnet])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: terra.id), [terra, sonnet])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: "unknown"), [terra, sonnet])
    }

    func testDirectScreenPlanningFallsBackAcrossProvidersAndSkipsMissingKeys() {
        let direct = ModelCatalog.sonnet55
        let terra = ModelCatalog.gpt61Terra
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: nil, directAnthropic: true), [terra, direct])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: direct.id, directAnthropic: true), [direct, terra])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: terra.id, directAnthropic: true, openRouter: false), [direct])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: nil, directGoogle: true), [terra, ModelCatalog.gemini38FlashDirect])
        XCTAssertEqual(ModelCatalog.liveScreenModels(preferred: nil, directAnthropic: true, directGoogle: true), [terra, ModelCatalog.gemini38FlashDirect])
        XCTAssertTrue(ModelCatalog.liveScreenModels(preferred: nil, openRouter: false).isEmpty)
    }

    func testGoogleScreenPlannerReadsOnlyCompletedAnswerAndIncludesThinkingUsage() throws {
        let response = Data(#"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"thought":true,"text":"discard"},{"text":"{}"}]}}],"usageMetadata":{"promptTokenCount":20,"candidatesTokenCount":5,"thoughtsTokenCount":4}}"#.utf8)
        let reply = try XCTUnwrap(AgentPlanner.googleReply(response))
        XCTAssertEqual(reply.text, "{}")
        XCTAssertEqual(reply.usage.input, 20)
        XCTAssertEqual(reply.usage.output, 9)
        XCTAssertNil(AgentPlanner.googleReply(Data(String(decoding: response, as: UTF8.self).replacingOccurrences(of: "STOP", with: "MAX_TOKENS").utf8)))
    }

    func testTwentyScoredCasesHaveUniqueAnswersAndBalancedPerturbations() {
        let cases = Array(MultiAppReliabilityCase.suite.dropFirst(4))
        XCTAssertEqual(cases.count, 20)
        XCTAssertEqual(Set(cases.map(\.output)).count, 20)
        let counts = Dictionary(grouping: cases, by: { $0.change.rawValue }).mapValues(\.count)
        XCTAssertEqual(counts, ["none": 5, "resize": 5, "replacement": 5, "resizeAndReplacement": 5])
        for fixture in cases {
            XCTAssertTrue(fixture.options.contains(fixture.answer))
            XCTAssertFalse(fixture.request.contains(fixture.output))
            XCTAssertEqual(fixture.html.components(separatedBy: "data-correct='true'").count, 2)
        }
    }
}
#endif

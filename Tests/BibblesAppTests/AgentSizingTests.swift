#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class AgentSizingTests: XCTestCase {
    private func reply(_ choice: String, _ probability: Double) -> Data {
        try! JSONSerialization.data(withJSONObject: ["answers": ["size": ["choice": choice,
                                                                          "probabilities": [choice: probability]]]])
    }

    func testEachSizeHasItsModelAndStepsUp() {
        XCTAssertEqual(AgentSize.small.models.map(\.id), [ModelCatalog.haiku55.id, ModelCatalog.gpt61Terra.id])
        XCTAssertEqual(AgentSize.medium.models.map(\.id), [ModelCatalog.gpt61Terra.id, ModelCatalog.sonnet55.id])
        XCTAssertEqual(AgentSize.hard.models.first?.id, ModelCatalog.sonnet55.id)
        XCTAssertEqual(AgentSize.thinking, "medium")
    }

    func testJevsSizeIsUsedWhenSureAndGoesUpWhenNot() {
        let sure = AgentSizer.parse(reply("small", 0.9))
        XCTAssertEqual(sure?.size, .small)
        XCTAssertEqual(sure?.logLabel, "small (Jev 90%)")
        let unsure = AgentSizer.parse(reply("small", 0.4))
        XCTAssertEqual(unsure?.size, .medium)
        XCTAssertEqual(unsure?.logLabel, "medium (Jev said small 40%: one size up)")
        XCTAssertEqual(AgentSizing(size: .medium, source: "default (no answer)").logLabel, "medium (default (no answer))")
        XCTAssertEqual(AgentSizer.parse(reply("hard", 0.3))?.size, .hard)
        XCTAssertNil(AgentSizer.parse(reply("huge", 0.9)))
        XCTAssertNil(AgentSizer.parse(Data("nope".utf8)))
    }

    func testJevIsAskedOneQuestionWithTheThreeSizes() {
        let body = AgentSizer.body(text: "send a mail to myself")
        let size = (body["questions"] as? [String: Any])?["size"] as? [String: Any]
        XCTAssertEqual((size?["criteria"] as? [String: String])?.keys.sorted(), ["hard", "medium", "small"])
        XCTAssertEqual(body["model"] as? String, ModelCatalog.jev.id)
    }

    func testTheModelNoteNamesModelAndSize() {
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.haiku55, size: .small, backup: false), "Haiku 5.5 · small task")
        XCTAssertEqual(AgentSizing.note(model: ModelCatalog.gpt61Terra, size: .small, backup: true),
                       "GPT-6.1 Terra · small task (stepped up)")
    }

    func testMediumThinkingIsSentToEveryProvider() throws {
        let terra = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt61Terra, system: "S", user: "U",
                                                                       effort: "medium"))
        XCTAssertEqual((terra["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
        let sonnet = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.sonnet55, system: "S", user: "U",
                                                                        careful: false, effort: "medium"))
        XCTAssertEqual((sonnet["output_config"] as? [String: Any])?["effort"] as? String, "medium")
    }
}
#endif

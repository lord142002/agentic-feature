#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// 21 Dec: big tables (100 countries, 100 phones) had every row written twice, the second time at the
/// planner's output price, and a search answer was cut at 900 tokens. The planner now writes the columns
/// and rows_from; the light model writes the rows once, straight into the sheet.
final class ScreenTableFillTests: XCTestCase {
    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        DeveloperKeychain.testOverride = [.openrouter: "test-openrouter-key"]
    }

    override func tearDown() {
        StubURLProtocol.reset()
        DeveloperKeychain.testOverride = nil
        super.tearDown()
    }

    private func step(_ json: String) -> ScreenStep? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        return ScreenPlanParser.step(from: object)
    }

    func testABigTableAsksForColumnsAndWhereTheRowsComeFrom() {
        guard case .makeTable(let spec)? = step(#"{"action":"make_table","title":"Countries and Their Currencies","columns":["Country","Currency","Code"],"rows_from":"known","query":"every UN member state","count":193}"#) else {
            return XCTFail("a make_table step")
        }
        XCTAssertEqual(spec.rows, [["Country", "Currency", "Code"]], "only the header until the rows come")
        XCTAssertEqual(spec.fill, ScreenTableFill(source: .known, query: "every UN member state",
                                                  columns: ["Country", "Currency", "Code"], count: 193))
        // The strict format (Sol): the whole step as text in table_json, every other field null. At most 200 rows.
        guard case .makeTable(let strict)? = step(#"{"action":"make_table","name":null,"query":null,"table_json":"{\"title\":\"Phones\",\"columns\":[\"Phone\",\"Price\"],\"rows_from\":\"web\",\"query\":\"phones under 50000\",\"count\":500}"}"#) else {
            return XCTFail("a strict make_table step")
        }
        XCTAssertEqual(strict.title, "Phones")
        XCTAssertEqual(strict.fill?.source, .web)
        XCTAssertEqual(strict.fill?.count, 200)
        // Rows the planner already wrote are used as they are, also when the strict format sends them as text.
        guard case .makeTable(let written)? = step(#"{"action":"make_table","title":"T","rows":[["A","B"],["1","2"]],"rows_from":"web"}"#),
              case .makeTable(let asText)? = step(#"{"action":"make_table","table_json":"{\"title\":\"T\",\"rows\":[[\"A\",\"B\"],[\"1\",\"2\"]],\"sources\":[\"x.com\"]}"}"#) else {
            return XCTFail("tables with rows")
        }
        XCTAssertNil(written.fill)
        XCTAssertEqual(asText.rows, [["A", "B"], ["1", "2"]])
        XCTAssertEqual(asText.sources, ["x.com"])
        // "Every country": all of them, never a number the planner picked (21 Dec: it picked 150 and the list
        // stopped partway through the alphabet).
        guard case .makeTable(let every)? = step(#"{"action":"make_table","title":"Countries","columns":["Country","Currency"],"rows_from":"known","count":"all"}"#),
              let all = every.fill else {
            return XCTFail("an every-row table")
        }
        XCTAssertTrue(all.all)
        XCTAssertEqual(all.count, ScreenTable.maxRows)
        XCTAssertTrue(ScreenTableFill.system(all, today: "Monday").contains("Write every row that matches"))
        XCTAssertFalse(ScreenTableFill.system(all, today: "Monday").contains("Write 200 rows"), "no padding to 200")
        // Where the rows come from, but no columns: not a step.
        XCTAssertNil(step(#"{"action":"make_table","title":"T","rows_from":"web"}"#))
        XCTAssertNil(step(#"{"action":"make_table","title":"T"}"#))
    }

    func testTheStrictFormatAndThePromptKnowAboutIt() {
        let strict = ScreenPlanParser.strictSchema
        let steps = ((strict["properties"] as? [String: Any])?["steps"] as? [String: Any])?["items"] as? [String: Any]
        XCTAssertNotNil((steps?["properties"] as? [String: Any])?["table_json"], "Sol can send a table")
        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(prompt.contains("\"rows_from\": \"web\""))
        XCTAssertTrue(prompt.contains("table_json"))
    }

    func testTheRowsReplyIsReadExactly() {
        let reply = """
        Here are the rows:
        ```
        | Phone | Price | Chip |
        |---|---|---|
        | **POCO X8 Pro Max** | ₹49,899 | Dimensity 9500s |
        | OnePlus Nord 6 | ₹47,883 |
        Tecno Pova 8\t₹49,999\tDimensity 7400\textra
        ```
        SOURCES | 91mobiles.com, Amazon.in
        """
        let filled = ScreenTableFill.parse(reply, columns: ["Phone", "Price", "Chip"], count: 5)
        XCTAssertEqual(filled.rows, [["POCO X8 Pro Max", "₹49,899", "Dimensity 9500s"], ["OnePlus Nord 6", "₹47,883", ""],
                                     ["Tecno Pova 8", "₹49,999", "Dimensity 7400"]])
        XCTAssertEqual(filled.sources, ["91mobiles.com", "Amazon.in"])
        XCTAssertEqual(ScreenTableFill.parse("a | 1\nb | 2\nc | 3", columns: ["X", "Y"], count: 2).rows.count, 2)
        // Out of room: the row it was writing is left out.
        XCTAssertEqual(ScreenTableFill.parse("a | 1\nb | 2\nc | ", columns: ["X", "Y"], count: 10, cut: true).rows, [["a", "1"], ["b", "2"]])
    }

    func testRoomGrowsWithTheRowsAsked() {
        XCTAssertEqual(ScreenTableFill.tokenLimit(count: 5, columns: 5), 600, "a short table stays quick")
        XCTAssertEqual(ScreenTableFill.tokenLimit(count: 100, columns: 3), 3_800)
        XCTAssertEqual(ScreenTableFill.tokenLimit(count: 200, columns: 6), 8_000, "never more than 8,000")
    }

    func testTheRowsAreWrittenOnceByTheLightModelWithoutThinking() async throws {
        let session = StubURLProtocol.session()
        StubURLProtocol.reply = { _ in
            .init(body: Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"Real Madrid | 5–0\nBarcelona | 2–1\nSOURCES | espn.com"}}],"usage":{"prompt_tokens":3000,"completion_tokens":40,"cost":0.0071}}"#.utf8))
        }
        LocalCostLog.shared.clear()
        let fill = ScreenTableFill(source: .web, query: "last results", columns: ["Team", "Score"], count: 2)
        guard case .success(let filled) = await ScreenTableFill.rows(for: fill, session: session) else { return XCTFail("rows") }
        XCTAssertEqual(filled.rows, [["Real Madrid", "5–0"], ["Barcelona", "2–1"]])
        XCTAssertEqual(filled.sources, ["espn.com"])
        let body = StubURLProtocol.json(of: try XCTUnwrap(StubURLProtocol.requests.first))
        XCTAssertEqual(body["model"] as? String, "deepseek/deepseek-v4.1-flash")
        XCTAssertEqual(body["max_tokens"] as? Int, ScreenTableFill.tokenLimit(count: 2, columns: 2))
        XCTAssertEqual((body["plugins"] as? [[String: Any]])?.first?["id"] as? String, "web")
        XCTAssertEqual((body["reasoning"] as? [String: Any])?["enabled"] as? Bool, false)
        // The cost log has OpenRouter's own figure: it includes the web search.
        XCTAssertEqual(LocalCostLog.shared.entries.last?.feature, "table rows (web)")
        XCTAssertEqual(LocalCostLog.shared.entries.last?.cost ?? 0, 0.0071, accuracy: 0.000001)
        // The usual log entry reads OpenRouter's own figure too (a search logged $0.0006 and cost $0.007).
        LocalCostLog.shared.record(feature: "search", model: "deepseek/deepseek-v4.1-flash",
                                   reply: Data(#"{"usage":{"prompt_tokens":2477,"completion_tokens":498,"cost":0.0072}}"#.utf8), started: Date())
        XCTAssertEqual(LocalCostLog.shared.entries.last?.cost ?? 0, 0.0072, accuracy: 0.000001)
        // Rows from what's known: no web search, still no thinking.
        StubURLProtocol.reset()
        StubURLProtocol.reply = { _ in .init(body: Data(#"{"choices":[{"message":{"content":"India | Indian rupee"}}]}"#.utf8)) }
        let known = ScreenTableFill(source: .known, query: "countries", columns: ["Country", "Currency"], count: 1)
        guard case .success = await ScreenTableFill.rows(for: known, session: session) else { return XCTFail("known rows") }
        let knownBody = StubURLProtocol.json(of: try XCTUnwrap(StubURLProtocol.requests.first))
        XCTAssertNil(knownBody["plugins"])
        XCTAssertEqual((knownBody["reasoning"] as? [String: Any])?["enabled"] as? Bool, false)
    }
}
#endif

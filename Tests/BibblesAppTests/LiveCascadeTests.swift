#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Live's cascade: MiniMax alone does the tasks.
@MainActor
final class LiveCascadeTests: XCTestCase {
    // MARK: What MiniMax is told

    func testMiniMaxsInstructionsNeverChange() {
        // A date (or a time) would keep them from being read from the cache.
        XCTAssertFalse((LiveActions.standingInstructions() + LiveMiniWire.part).contains("Today is"))
        XCTAssertEqual(LiveActions.backendInstructions(), LiveActions.standingInstructions() + LiveToday.line(Date()))
    }

    func testMiniMaxsRequestThinksLittleAndNeverLeavesPrivacyOut() throws {
        let tools = LiveMiniWire.tools(LiveActions.declarations(gemini: false, guided: true))
        func body() -> [String: Any] {
            LiveMiniWire.body(system: "s", tools: tools, messages: [LiveMiniWire.user("x")], provider: ["data_collection": "deny"], session: "1")
        }
        XCTAssertEqual(try LiveMiniWire.data(body()), try LiveMiniWire.data(body()))
        XCTAssertEqual((body()["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        let provider = try XCTUnwrap(body()["provider"] as? [String: Any])
        XCTAssertEqual(provider["data_collection"] as? String, "deny")
        XCTAssertNotNil(provider["order"])
        XCTAssertEqual((body()["messages"] as? [[String: Any]])?.first?["role"] as? String, "system")
    }

    func testAnAnswerGoesBackWithItsThinkingAndItsCalls() throws {
        let call: [String: Any] = ["id": "a", "function": ["name": "click", "arguments": "{broken"]]
        let message: [String: Any] = ["role": "assistant", "content": NSNull(), "reasoning": "hm", "tool_calls": [call]]
        let answer = try XCTUnwrap(LiveMiniWire.answer(["choices": [["finish_reason": "tool_calls", "message": message]]]))
        XCTAssertEqual(answer.calls.count, 1)
        XCTAssertNil(answer.calls.first?.input)
        XCTAssertEqual(answer.message["reasoning"] as? String, "hm")
        let sent = try XCTUnwrap((answer.message["tool_calls"] as? [[String: Any]])?.first?["function"] as? [String: Any])
        XCTAssertEqual(sent["arguments"] as? String, "{}")
        // OpenRouter reports a host's failure inside a 200.
        XCTAssertEqual(LiveMiniWire.status(200, ["error": ["code": 503]]), 503)
    }

    func testTheWordsSinceTheLastTaskAreTakenOnce() {
        var words = LiveSpokenWords()
        words.add("Done.", isUser: false)
        XCTAssertNil(words.take())
        words.add("Notes ", isUser: true)
        words.add("kholo", isUser: true)
        words.add("On it", isUser: false)
        XCTAssertEqual(words.take(), "Notes kholo")
        XCTAssertFalse(words.hasUser)
    }

    func testLongAnswersGoInPartsGPTLiveTakes() {
        let long = Array(repeating: "नमस्ते", count: 200).joined(separator: " ")
        let parts = LiveMiniRun.parts(long)
        XCTAssertTrue(parts.count > 1)
        XCTAssertTrue(parts.allSatisfy { LiveHistory.estimatedTokens($0) <= 500 })
        XCTAssertEqual(LiveMiniRun.parts("ok"), ["ok"])
    }

    private func mini(_ answers: [[String: Any]], act: @escaping (String) -> Void = { _ in }, tell: @escaping ([String: Any]) -> Void,
                      leave: @escaping (String, String?) -> Void = { _, _ in }) -> LiveMiniRun {
        var answers = answers
        var timing = LiveMiniRun.Timing()
        timing.quiet = 0.02
        timing.retry = 0.01
        return LiveMiniRun(system: "s", tools: LiveMiniWire.tools([["name": "click", "parameters": ["type": "object"]]]), provider: [:], session: "1",
                           hooks: .init(act: { name, _ in act(name); return name == "get_screen" ? ["controls": "c1"] : ["ok": "Clicked"] },
                                        cancelStep: {}, picture: { nil },
                                        send: { _, _ in
                                            if answers.isEmpty { return .init(status: 402, data: Data()) }
                                            let answer: [String: Any] = ["choices": [["finish_reason": "stop", "message": answers.removeFirst()]]]
                                            return .init(status: 200, data: try JSONSerialization.data(withJSONObject: answer))
                                        },
                                        tell: { tell($0); return true }, onStep: { _ in }, spent: { _ in }, log: { _ in }, today: { "Today is Friday." },
                                        isStop: { $0 == "stop" }, working: { _ in }, leave: leave), timing: timing)
    }

    private func finish(_ run: LiveMiniRun) async {
        for _ in 0..<200 where run.isWorking { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testMiniMaxDoesTheStepAndGPTLiveSaysTheAnswer() async {
        var steps: [String] = [], told: [[String: Any]] = []
        let call: [String: Any] = ["id": "a", "type": "function", "function": ["name": "click", "arguments": "{}"]]
        let run = mini([["content": NSNull(), "tool_calls": [call]], ["content": "Ho gaya."]], act: { steps.append($0) }, tell: { told.append($0) })
        run.heard("save karo")
        run.delegated("d1")
        await finish(run)
        XCTAssertEqual(steps, ["get_screen", "click"])
        XCTAssertEqual(told.map { $0["content"] as? String ?? "" }, ["Ho gaya."])
        XCTAssertEqual(told.first?["delegation_id"] as? String, "d1")
    }

    func testWithoutCreditSolGetsTheOpenRequest() async {
        var left: [String?] = []
        let run = mini([], tell: { _ in }, leave: { left = [$0, $1] })
        run.heard("save karo")
        run.delegated("d1")
        await finish(run)
        XCTAssertEqual(left, ["http402", "save karo"])
    }

    // MARK: Is it stuck?

    func testAResultSaysWhetherTheStepIsStuck() {
        func sign(_ error: String) -> LiveStuck.Sign { LiveStuck.sign("click", ["error": error]) }
        XCTAssertEqual(sign("couldn't press Save"), .stuck)
        XCTAssertEqual(sign("The requested field did not receive focus. Check the screen before typing."), .stuck)
        XCTAssertEqual(sign("Control c1 is gone. Here is the current list: use one of these ids."), .fixable)
        XCTAssertEqual(sign("Finder didn't come to the front. Try open_app once more."), .fixable)
        XCTAssertEqual(sign("you stopped before “Send”"), .usersOwn)
        XCTAssertEqual(sign("needs_user: this is a CAPTCHA. Ask the user to solve it."), .usersOwn)
        XCTAssertEqual(sign("Bibbles never presses “Pay”. Tell the user to do it themselves."), .usersOwn)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked", "appeared": "c9"]), .moved)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Click sent.", "verified": false, "changes": "none visible"]), .quiet)
        XCTAssertEqual(LiveStuck.sign("press_keys", ["ok": "Pressed cmd+c", "changes": "none visible"]), .neutral)
    }

    func testTheLoopGuardsStopShowsItIsStuckAndTheStepLimitIsTheUsers() {
        var guarding = LiveLoopGuard()
        var stopped: String?
        for _ in 0..<LiveLoopGuard.quietLimit { stopped = guarding.record(changedScreen: false, failed: false) }
        XCTAssertEqual(LiveStuck.sign("click", ["error": stopped ?? ""]), .stuck)
        guarding.reset()
        XCTAssertNil(guarding.stopped)
        stopped = guarding.record(changedScreen: true, failed: false, steps: LiveLoopGuard.actionLimit)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked", "stop": stopped ?? ""]), .usersOwn)
    }

    func testAnErrorIsAboutTheWordsItNames() {
        let refusal: [String: Any] = ["type": "error", "error": ["client_event_id": "e1", "message": "no such delegation"]]
        XCTAssertEqual(GPTLive.refusedWords(refusal, waiting: ["e1"]), "e1")
        XCTAssertNil(GPTLive.refusedWords(refusal, waiting: ["e2"]))
        XCTAssertNil(GPTLive.refusedWords(["type": "error", "error": ["type": "server_error", "message": "oops"]], waiting: ["e2"]))
    }

    // MARK: Cost

    func testMiniMaxCostsWhatOpenRouterSaysElseItsListPrice() {
        let tokens: [String: Any] = ["prompt_tokens": 10_000, "prompt_tokens_details": ["cached_tokens": 8_000], "completion_tokens": 100]
        let listed = LiveMiniUsage(tokens)
        XCTAssertEqual(listed.cost, 0.000_48, accuracy: 0.000_001)
        let charged = LiveMiniUsage(tokens.merging(["cost": 0.0002]) { $1 })
        XCTAssertEqual(charged.cost, 0.0002, accuracy: 0.000_001)
        var bill = GPTLiveBill()
        bill.backend(charged.response, charged: charged.cost)
        bill.backend(charged.response, charged: charged.cost)
        XCTAssertEqual(bill.backendCost, 0.0004, accuracy: 0.000_001)
        XCTAssertEqual(bill.backendTokens.input, 20_000)
        XCTAssertEqual(bill.backendTokens.cached, 16_000)
    }
}
#endif

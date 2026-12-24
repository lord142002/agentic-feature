#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Live's cascade: MiniMax does the tasks, Sonnet the steps it gets stuck on.
@MainActor
final class LiveCascadeTests: XCTestCase {
    private let failed: [String: Any] = ["error": "couldn't press Save"]
    private let worked: [String: Any] = ["ok": "Clicked", "appeared": "c9"]
    private let quiet: [String: Any] = ["ok": "Click sent.", "verified": false, "changes": "none visible"]

    // MARK: What MiniMax is told

    func testMiniMaxIsToldToAskForHelpAndItsInstructionsNeverChange() {
        // The rule the cascade replaces must stay word for word in Live's own rules.
        XCTAssertTrue(LiveActions.backendInstructions().contains(LiveCascade.usualRule))
        let told = LiveCascade.instructions(LiveActions.standingInstructions(), helper: true)
        XCTAssertTrue(told.contains(LiveCascade.cascadeRule))
        XCTAssertFalse(told.contains(LiveCascade.usualRule))
        // A date (or a time) would keep them from being read from the cache.
        XCTAssertFalse(told.contains("Today is"))
        XCTAssertEqual(LiveActions.backendInstructions(), LiveActions.standingInstructions() + LiveToday.line(Date()))
        XCTAssertEqual(LiveCascade.instructions("rules", helper: false), "rules")
    }

    func testMiniMaxsRequestThinksLittleAndNeverLeavesPrivacyOut() throws {
        let tools = LiveMiniWire.tools(LiveActions.declarations(gemini: false, guided: true) + [LiveCascade.helpDeclaration])
        func body() -> [String: Any] {
            LiveMiniWire.body(system: "s", tools: tools, messages: [LiveMiniWire.user("x")], provider: ["data_collection": "deny"], session: "1")
        }
        XCTAssertEqual(try LiveHelpWire.data(body()), try LiveHelpWire.data(body()))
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
                                        isStop: { $0 == "stop" }, working: { _ in }, leave: leave), help: nil, timing: timing)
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
        XCTAssertEqual(sign("couldn't press Save"), .stuck(.failed))
        XCTAssertEqual(sign("The requested field did not receive focus. Check the screen before typing."), .stuck(.failed))
        XCTAssertEqual(sign("Control c1 is gone. Here is the current list: use one of these ids."), .fixable)
        XCTAssertEqual(sign("Finder didn't come to the front. Try open_app once more."), .fixable)
        XCTAssertEqual(sign("you stopped before “Send”"), .usersOwn)
        XCTAssertEqual(sign("needs_user: this is a CAPTCHA. Ask the user to solve it."), .usersOwn)
        XCTAssertEqual(sign("Bibbles never presses “Pay”. Tell the user to do it themselves."), .usersOwn)
        XCTAssertEqual(LiveStuck.sign("click", worked), .moved)
        XCTAssertEqual(LiveStuck.sign("click", quiet), .quiet)
        XCTAssertEqual(LiveStuck.sign("press_keys", ["ok": "Pressed cmd+c", "changes": "none visible"]), .neutral)
    }

    func testTheLoopGuardsStopBringsHelpAndTheStepLimitDoesNot() {
        var guarding = LiveLoopGuard()
        var stopped: String?
        for _ in 0..<LiveLoopGuard.quietLimit { stopped = guarding.record(changedScreen: false, failed: false) }
        XCTAssertEqual(LiveStuck.sign("click", ["error": stopped ?? ""]), .stuck(.loop))
        guarding.reset()
        XCTAssertNil(guarding.stopped)
        stopped = guarding.record(changedScreen: true, failed: false, steps: LiveLoopGuard.actionLimit)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked", "stop": stopped ?? ""]), .usersOwn)
    }

    // MARK: When help comes

    func testHelpComesAtOnceTwiceARequestAtMost() {
        var policy = LiveHelpPolicy()
        policy.newRequest()
        XCTAssertEqual(policy.ran("click", input: ["id": "c1"], response: failed), .init(reason: .failed, scope: .step))
        XCTAssertNil(policy.ran("click", input: ["id": "c2"], response: worked))
        XCTAssertEqual(policy.ran("click", input: ["id": "c3"], response: failed), .init(reason: .failed, scope: .rest))
        XCTAssertNil(policy.ran("click", input: ["id": "c4"], response: failed))
        policy.newRequest()
        XCTAssertNotNil(policy.ran("click", input: ["id": "c1"], response: failed))
    }

    func testAQuietClickGivesMiniMaxOneMoreTry() {
        var policy = LiveHelpPolicy()
        policy.newRequest()
        XCTAssertNil(policy.ran("click", input: ["id": "c1"], response: quiet))
        XCTAssertEqual(policy.ran("click", input: ["id": "c2"], response: quiet), .init(reason: .again, scope: .step))
        policy.newRequest()
        XCTAssertNil(policy.ran("click", input: ["id": "c1"], response: quiet))
        XCTAssertEqual(policy.ran("click", input: ["id": "c1"], response: quiet), .init(reason: .repeated, scope: .step))
    }

    func testNoHelpWhereOnlyTheUserCanGoOnOrAfterTheHelperCouldnt() {
        var policy = LiveHelpPolicy()
        policy.newRequest()
        XCTAssertNil(policy.ran("click", input: ["id": "c1"], response: ["error": "you stopped before “Send”"]))
        guard case .no = policy.asked() else { return XCTFail("the user said no") }
        policy.newRequest()
        guard case .no = policy.asked() else { return XCTFail("nothing was tried") }
        XCTAssertNotNil(policy.ran("click", input: ["id": "c1"], response: failed))
        policy.ended(.cannot("no such button"), request: policy.request)
        XCTAssertNil(policy.ran("click", input: ["id": "c2"], response: failed))
    }

    // MARK: Sonnet's side

    func testTheRequestIsTheSameBytesEachTimeAndHasBothCacheMarks() throws {
        let tools = LiveHelpWire.tools(LiveActions.declarations(gemini: false, guided: true))
        XCTAssertFalse(tools.contains { LiveHelpWire.leftOut.contains($0["name"] as? String ?? "") })
        func body() -> [String: Any] {
            LiveHelpWire.body(model: "m", effort: "medium", tools: tools, messages: [["role": "user", "content": "x"]])
        }
        XCTAssertEqual(try LiveHelpWire.data(body()), try LiveHelpWire.data(body()))
        XCTAssertNotNil(body()["cache_control"])
        XCTAssertNotNil((body()["system"] as? [[String: Any]])?.first?["cache_control"])
        XCTAssertNil(body()["temperature"])
    }

    func testAResultWithAPictureIsNeverMarkedAsAnError() {
        XCTAssertEqual(LiveHelpWire.result("t1", failed, picture: nil)["is_error"] as? Bool, true)
        let pictured = LiveHelpWire.result("t1", failed, picture: Data([1]))
        XCTAssertNil(pictured["is_error"])
        XCTAssertEqual((pictured["content"] as? [[String: Any]])?.count, 2)
    }

    func testTheHelpersLastWord() {
        XCTAssertEqual(LiveHelpWire.verdict("DONE. The note is saved.", didSomething: true), .done("The note is saved."))
        XCTAssertEqual(LiveHelpWire.verdict("**PART** The name is missing.", didSomething: true), .part("The name is missing."))
        XCTAssertEqual(LiveHelpWire.verdict("CANNOT: it needs a password.", didSomething: false), .cannot("it needs a password."))
        XCTAssertEqual(LiveHelpWire.verdict("I don't see it.", didSomething: false), .cannot("I don't see it."))
    }

    private func reply(_ stop: String, _ block: [String: Any]) throws -> LiveHelper.Reply {
        let data = try JSONSerialization.data(withJSONObject: ["stop_reason": stop, "content": [block], "usage": ["input_tokens": 5]])
        return .init(status: 200, data: data)
    }

    private func cascade(_ replies: [LiveHelper.Reply], act: @escaping (String) -> Void = { _ in }) -> LiveCascadeRun {
        var replies = replies
        let result = worked
        let run = LiveCascadeRun(model: "m", effort: "medium", tools: [["name": "click"], ["name": "get_screen"]], hooks: .init(
            act: { name, _ in act(name); return name == "get_screen" ? ["app": "Notes", "controls": "c1"] : result },
            freshStart: {}, picture: { nil },
            send: { _, _ in
                if replies.isEmpty { throw CancellationError() }
                return replies.removeFirst()
            },
            said: { "save the note" }, today: { "Today is Friday." }, isStop: { $0 == "stop" },
            onStep: { _ in }, spent: { _ in 0 }, ended: { _ in }, log: { _ in }))
        run.newRequest()
        return run
    }

    func testSonnetDoesTheStuckStepAndMiniMaxGoesOn() async throws {
        var steps: [String] = []
        let run = cascade([try reply("tool_use", ["type": "tool_use", "id": "t1", "name": "click", "input": ["id": "c2"]]),
                           try reply("end_turn", ["type": "text", "text": "DONE. The note is saved."])], act: { steps.append($0) })
        let result = await run.result("click", input: ["id": "c1"], response: failed)
        XCTAssertEqual(result["helper"] as? String, "The note is saved.")
        XCTAssertNil(result["error"])
        XCTAssertEqual(result["controls"] as? String, "c1")
        XCTAssertEqual(steps, ["get_screen", "click", "get_screen"])
    }

    func testAStepThatWorkedNeverReachesSonnet() async {
        var steps: [String] = []
        let result = await cascade([], act: { steps.append($0) }).result("click", input: ["id": "c1"], response: worked)
        XCTAssertEqual(result.count, worked.count)
        XCTAssertTrue(steps.isEmpty)
    }

    func testARefusedKeyEndsTheHelpAndLeavesTheResultAsItWas() async {
        let run = cascade([.init(status: 401, data: Data())])
        let result = await run.result("click", input: ["id": "c1"], response: failed)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result["error"] as? String, "couldn't press Save")
        XCTAssertTrue(run.isOff)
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

#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Live's cascade: Terra does the tasks, Sonnet the steps Terra gets stuck on.
@MainActor
final class LiveCascadeTests: XCTestCase {
    private let failed: [String: Any] = ["error": "couldn't press Save"]
    private let worked: [String: Any] = ["ok": "Clicked", "appeared": "c9"]
    private let quiet: [String: Any] = ["ok": "Click sent.", "verified": false, "changes": "none visible"]

    // MARK: What Terra is told

    func testTerraIsToldToAskForHelpAndItsInstructionsNeverChange() {
        // The rule the cascade replaces must stay word for word in Live's own rules.
        XCTAssertTrue(LiveActions.backendInstructions().contains(LiveCascade.usualRule))
        let told = LiveCascade.instructions(LiveActions.standingInstructions())
        XCTAssertTrue(told.contains(LiveCascade.cascadeRule))
        XCTAssertFalse(told.contains(LiveCascade.usualRule))
        // A date (or a time) would keep them from being read from the cache.
        XCTAssertFalse(told.contains("Today is"))
        XCTAssertEqual(LiveActions.backendInstructions(), LiveActions.standingInstructions() + LiveToday.line(Date()))
    }

    func testTheDateGoesInOnItsOwnWithoutACacheMark() throws {
        let item = try XCTUnwrap(LiveCascade.dateItem("Today is Friday.")["item"] as? [String: Any])
        let content = try XCTUnwrap((item["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(content["text"] as? String, "Today is Friday.")
        XCTAssertNil(content["prompt_cache_breakpoint"])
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

    func testAQuietClickGivesTerraOneMoreTry() {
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

    private func cascade(_ replies: [LiveHelper.Reply], leave: @escaping (String) -> Void = { _ in },
                         act: @escaping (String) -> Void = { _ in }) -> LiveCascadeRun {
        var replies = replies
        let result = worked
        let run = LiveCascadeRun(model: "m", effort: "medium", tools: [["name": "click"], ["name": "get_screen"]], hooks: .init(
            act: { name, _ in act(name); return name == "get_screen" ? ["app": "Notes", "controls": "c1"] : result },
            freshStart: {}, picture: { nil },
            send: { _, _ in
                if replies.isEmpty { throw CancellationError() }
                return replies.removeFirst()
            },
            said: { "save the note" }, today: { "Today is Friday." }, isStop: { $0 == "stop" }, tell: { _ in true },
            onStep: { _ in }, spent: { _, _ in 0 }, log: { _ in }, leave: leave))
        run.newRequest(calls: 0, cost: 0)
        return run
    }

    func testSonnetDoesTheStuckStepAndTerraGoesOn() async throws {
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

    func testARefusedKeyLeavesTheCascadeAndTheResultAsItWas() async {
        var left: [String] = []
        let run = cascade([.init(status: 401, data: Data())], leave: { left.append($0) })
        let result = await run.result("click", input: ["id": "c1"], response: failed)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result["error"] as? String, "couldn't press Save")
        XCTAssertEqual(left, ["help http401"])
    }

    func testWordsOpenAIRefusesNeverEndTheTask() {
        let refusal: [String: Any] = ["type": "error", "error": ["client_event_id": "e1", "message": "needs client delegation"]]
        XCTAssertTrue(LiveCascade.refusesCommentary(refusal, id: "e1", waiting: true))
        XCTAssertFalse(LiveCascade.refusesCommentary(refusal, id: "e2", waiting: true))
        XCTAssertFalse(LiveCascade.refusesCommentary(refusal, id: nil, waiting: false))
    }

    func testOnceTheCascadeIsLeftOnlyTheChangeToSolCanStillFailLive() {
        func isSols(_ error: [String: Any]) -> Bool { LiveCascade.isAboutSol(["type": "error", "error": error], update: "sol") }
        XCTAssertTrue(isSols(["client_event_id": "sol", "message": "no"]))
        XCTAssertFalse(isSols(["client_event_id": "date", "code": "responses_validation_failed", "message": "no"]))
        XCTAssertFalse(isSols(["code": "invalid_value", "message": "no"]))
    }

    // MARK: Cost

    func testEachResponseHasItsOwnModelsPrice() {
        func response(_ id: String) -> [String: Any] {
            ["id": id, "usage": ["input_tokens": 1_000, "input_tokens_details": ["cached_tokens": 500, "cache_write_tokens": 100],
                                 "output_tokens": 20] as [String: Any]]
        }
        var bill = GPTLiveBill()
        bill.backend(response("sol"))
        XCTAssertEqual(bill.backendCost, 0.0013, accuracy: 0.000_001)
        bill.rates = .terra
        bill.backend(response("terra"))
        XCTAssertEqual(bill.backendCost, 0.0013 + 0.000_65, accuracy: 0.000_001)
    }
}
#endif

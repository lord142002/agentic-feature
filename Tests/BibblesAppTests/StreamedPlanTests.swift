#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class StreamedPlanTests: XCTestCase {
    // MARK: Parser

    private func steps(_ events: [StreamedPlanParser.Event]) -> [String] {
        events.compactMap { event in
            if case .step(_, let json) = event { return StreamedPlanParser.object(json)?["action"] as? String }
            return nil
        }
    }

    func testStepSplitAcrossChunksIsGivenWhenItCloses() {
        var parser = StreamedPlanParser(limit: 20)
        XCTAssertEqual(parser.feed(#"{"summary":"Open it","steps":[{"action":"cli"#), [])
        XCTAssertEqual(parser.feed(#"ck","x":10,"y":"#), [])
        let events = parser.feed(#"20},"#)
        XCTAssertEqual(steps(events), ["click"])
        XCTAssertEqual(events.first, .step(index: 0, json: #"{"action":"click","x":10,"y":20}"#))
    }

    func testSeveralStepsInOneChunkComeInOrder() {
        var parser = StreamedPlanParser(limit: 20)
        let events = parser.feed(#"{"steps":[{"action":"key","keys":"cmd+n"},{"action":"type","text":"hello"},{"action":"wait","ms":500}],"done":true}"#)
        XCTAssertEqual(steps(events), ["key", "type", "wait"])
        XCTAssertTrue(parser.stepsClosed)
    }

    func testBadElementIsReportedOnceAndSkipped() {
        var parser = StreamedPlanParser(limit: 20)
        var events = parser.feed(#"{"steps":["Click the blue button", {"action":"key","keys":"return"}"#)
        events += parser.feed("]}")
        XCTAssertEqual(events, [.unreadable(index: 0), .step(index: 1, json: #"{"action":"key","keys":"return"}"#)])
    }

    func testUnfinishedLastStepIsNeverGiven() {
        var parser = StreamedPlanParser(limit: 20)
        let events = parser.feed(#"{"steps":[{"action":"wait","ms":100},{"action":"type","text":"hal"#)
        XCTAssertEqual(steps(events), ["wait"])
        XCTAssertFalse(parser.stepsClosed)
    }

    func testFieldsAfterTheStepsAndBracesInsideText() {
        var parser = StreamedPlanParser(limit: 20)
        let events = parser.feed(#"{"answer":"a [list] {x}","steps":[{"action":"type","text":"a } ] { [ \" ,"}],"summary":"steps: [1]","done":false}"#)
        XCTAssertEqual(steps(events), ["type"])
        XCTAssertTrue(parser.stepsClosed)
        // A "steps" key later on is not read again.
        XCTAssertEqual(parser.feed(#"{"steps":[{"action":"key"}]}"#), [])
    }

    func testReplyStartingAtItsFirstKeyAndTextBeforeThePlan() {
        var prefilled = StreamedPlanParser(limit: 20)
        XCTAssertEqual(steps(prefilled.feed(#""summary":"x","steps":[{"action":"wait"}]}"#)), ["wait"])
        var fenced = StreamedPlanParser(limit: 20)
        XCTAssertEqual(steps(fenced.feed("```json\n" + #"{"steps":[{"action":"wait"}]}"# + "\n```")), ["wait"])
    }

    func testRepliesWithoutAStepsListFallBackToTheWholeReply() {
        for reply in ["I can't see the app.", #"{"summary":"nothing","done":true}"#, #"{"steps":"[{\"action\":\"wait\"}]"}"#,
                      #"{"actions":[{"action":"wait"}]}"#] {
            var parser = StreamedPlanParser(limit: 20)
            XCTAssertEqual(parser.feed(reply), [], reply)
        }
    }

    func testStepLimitStillApplies() {
        var parser = StreamedPlanParser(limit: 2)
        let events = parser.feed(#"{"steps":[{"action":"wait"},{"action":"wait"},{"action":"wait"}]}"#)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(parser.overLimit)
    }

    // MARK: What may run early

    func testRoundReleasesInOrderAndStopsAtAStepThatAsksFirst() {
        var round = StreamedRound()
        XCTAssertEqual(round.release(.init(lines: ["Click Search"], asksFirst: [false])), 0..<1)
        XCTAssertEqual(round.release(.init(lines: ["Click Search", "Type hello", "Press Send"], asksFirst: [false, false, true])), 1..<2)
        XCTAssertEqual(round.held, "“Press Send” asks you first")
        XCTAssertEqual(round.release(.init(lines: ["Click Search", "Type hello", "Press Send", "Wait"], asksFirst: [false, false, true, false])),
                       2..<2)
    }

    func testRoundHoldsWhenAStepIsDroppedOrThePlanChanges() {
        var dropped = StreamedRound()
        XCTAssertEqual(dropped.release(.init(lines: ["Click A"], asksFirst: [false], problem: "Bibbles never presses “Delete”")), 0..<1)
        XCTAssertEqual(dropped.release(.init(lines: ["Click A", "Click B"], asksFirst: [false, false])), 1..<1)
        var changed = StreamedRound()
        _ = changed.release(.init(lines: ["Click A"], asksFirst: [false]))
        XCTAssertEqual(changed.release(.init(lines: ["Click Z", "Click B"], asksFirst: [false, false])), 1..<1)
        XCTAssertEqual(changed.held, "the plan changed under the steps that ran")
    }

    // MARK: Pipeline

    /// A stand-in validator: "never" is dropped (and, as today, nothing after a dropped step is kept);
    /// "send" asks first; every other step becomes one action named like it.
    private static func check(_ elements: [Any]) -> (check: StreamedRound.Check, actions: [String]) {
        var lines: [String] = []
        var asks: [Bool] = []
        var problem: String?
        for element in elements {
            guard problem == nil else { break }
            let name = (element as? [String: Any])?["action"] as? String ?? ""
            if name == "never" { problem = "Bibbles never presses “Delete”"; continue }
            lines.append(name)
            asks.append(name == "send")
        }
        return (.init(lines: lines, asksFirst: asks, problem: problem), lines)
    }

    @MainActor
    private func consume(_ pipeline: StreamedPipeline<String>, into ran: @escaping (String) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            for await action in pipeline.actions {
                guard pipeline.mayRun else { break }
                ran(action)
                await Task.yield()
            }
        }
    }

    @MainActor
    func testFirstStepRunsBeforeTheReplyEnds() async {
        var ran: [String] = []
        var cancelled = false
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: { cancelled = true })
        let first = expectation(description: "First streamed action consumed")
        let consumer = consume(pipeline) { action in
            ran.append(action)
            if ran.count == 1 { first.fulfill() }
        }
        pipeline.add(["action": "click"])
        await fulfillment(of: [first], timeout: 2)
        XCTAssertEqual(ran, ["click"], "the first step ran while the reply was still streaming")
        pipeline.add(["action": "type"])
        pipeline.replyEnded(lines: ["click", "type"], actions: ["click", "type"])
        await consumer.value
        XCTAssertEqual(ran, ["click", "type"])
        XCTAssertFalse(cancelled)
    }

    @MainActor
    func testNeverPressStepStopsThePipelineAndNothingAfterItRuns() async {
        var ran: [String] = []
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: {})
        let first = expectation(description: "First streamed action consumed")
        let consumer = consume(pipeline) { action in
            ran.append(action)
            if ran.count == 1 { first.fulfill() }
        }
        pipeline.add(["action": "click"])
        pipeline.add(["action": "never"])
        pipeline.add(["action": "type"])
        await fulfillment(of: [first], timeout: 2)
        XCTAssertEqual(ran, ["click"])
        // The whole reply, checked as today, keeps nothing after the dropped step.
        let whole = Self.check([["action": "click"], ["action": "never"], ["action": "type"]])
        pipeline.replyEnded(lines: whole.check.lines, actions: whole.actions)
        await consumer.value
        XCTAssertEqual(ran, ["click"])
    }

    @MainActor
    func testStepThatAsksFirstWaitsForTheWholeReply() async {
        var ran: [String] = []
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: {})
        let first = expectation(description: "First streamed action consumed")
        let consumer = consume(pipeline) { action in
            ran.append(action)
            if ran.count == 1 { first.fulfill() }
        }
        pipeline.add(["action": "type"])
        pipeline.add(["action": "send"])
        pipeline.add(["action": "wait"])
        await fulfillment(of: [first], timeout: 2)
        XCTAssertEqual(ran, ["type"], "Send waits until every step is in (the preview shows them all)")
        XCTAssertEqual(pipeline.held, "“send” asks you first")
        pipeline.replyEnded(lines: ["type", "send", "wait"], actions: ["type", "send", "wait"])
        await consumer.value
        XCTAssertEqual(ran, ["type", "send", "wait"], "then they run as today (the executor asks before Send)")
        XCTAssertTrue(pipeline.replyIn)
    }

    @MainActor
    func testChangedPlanAtTheEndStopsInsteadOfRunningTheRest() async {
        var ran: [String] = []
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: {})
        let first = expectation(description: "First streamed action consumed")
        let consumer = consume(pipeline) { action in
            ran.append(action)
            if ran.count == 1 { first.fulfill() }
        }
        pipeline.add(["action": "click"])
        await fulfillment(of: [first], timeout: 2)
        pipeline.replyEnded(lines: ["scroll", "type"], actions: ["scroll", "type"])
        await consumer.value
        XCTAssertEqual(ran, ["click"])
        XCTAssertEqual(pipeline.end, .stopped("the plan changed under the steps that ran"))
        XCTAssertFalse(pipeline.replyIn)
    }

    @MainActor
    func testFailedStepCancelsTheStream() async {
        var cancelled = false
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: { cancelled = true })
        pipeline.add(["action": "click"])
        pipeline.executorEnded()
        XCTAssertTrue(cancelled)
        XCTAssertEqual(pipeline.end, .stopped("a step didn't go as planned"))
        pipeline.add(["action": "type"])
        XCTAssertEqual(pipeline.releasedActions, ["click"])
    }

    @MainActor
    func testEscapeCancelsTheStreamAndTheQueue() async {
        var ran: [String] = []
        var cancelled = false
        let pipeline = StreamedPipeline<String>(check: Self.check, cancelStream: { cancelled = true })
        // Three steps arrive before the executor takes any.
        pipeline.add(["action": "a"])
        pipeline.add(["action": "b"])
        pipeline.add(["action": "c"])
        pipeline.stop("Stopped")
        let consumer = consume(pipeline) { ran.append($0) }
        await consumer.value
        XCTAssertEqual(ran, [], "queued steps never run after a stop")
        XCTAssertTrue(cancelled)
        pipeline.replyEnded(lines: ["a", "b", "c"], actions: ["a", "b", "c"])
        XCTAssertEqual(ran, [])
    }
}
#endif

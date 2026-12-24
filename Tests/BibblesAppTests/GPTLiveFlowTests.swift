#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class GPTLiveFlowTests: XCTestCase {
    func testTheSessionUsesGPTLiveWithSolAtMediumEffort() throws {
        let tool: [String: Any] = ["type": "function", "name": "click", "description": "Click.",
                                   "parameters": ["type": "object", "properties": [:], "required": []]]
        let body = GPTLive.sessionBody(sdp: "v=0", instructions: "rules", tools: [tool])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
        let session = try XCTUnwrap(body["session"] as? [String: Any])
        XCTAssertEqual(session["model"] as? String, "gpt-live-1.2")
        let delegation = try XCTUnwrap(session["delegation"] as? [String: Any])
        XCTAssertEqual(delegation["type"] as? String, "responses")
        let responses = try XCTUnwrap(delegation["responses"] as? [String: Any])
        XCTAssertEqual(responses["model"] as? String, "gpt-6.2-sol")
        XCTAssertEqual((responses["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertEqual((responses["tools"] as? [[String: Any]])?.first?["name"] as? String, "click")
        XCTAssertEqual(responses["instructions"] as? String, "rules")
        let transport = try XCTUnwrap(body["transport"] as? [String: Any])
        XCTAssertEqual(transport["type"] as? String, "webrtc")
        XCTAssertEqual(transport["sdp"] as? String, "v=0")
    }

    func testTheBackendChangesWithItsInstructionsAndToolsInOneEvent() throws {
        let update = GPTLive.backendUpdate(model: "m", instructions: "rules", tools: [["name": "click"]])
        XCTAssertEqual(update["type"] as? String, "session.update")
        let delegation = try XCTUnwrap((update["session"] as? [String: Any])?["delegation"] as? [String: Any])
        XCTAssertEqual(delegation["type"] as? String, "responses")
        let responses = try XCTUnwrap(delegation["responses"] as? [String: Any])
        XCTAssertEqual(Set(responses.keys), ["model", "instructions", "tools"])
        XCTAssertEqual(responses["model"] as? String, "m")
    }

    func testTheAnswerSDPIsReadFromTheReply() {
        let reply = Data(#"{"session":{"id":"live_1"},"transport":{"type":"webrtc","sdp":"v=0\r\no=- 1"}}"#.utf8)
        XCTAssertEqual(GPTLive.answerSDP(reply), "v=0\r\no=- 1")
        XCTAssertNil(GPTLive.answerSDP(Data(#"{"error":{"message":"no"}}"#.utf8)))
    }

    func testABackendFunctionCallIsReadFromItsEnvelope() {
        let event: [String: Any] = ["type": "response.event", "delegation_id": "d1", "event_id": "e1",
                                    "event": ["type": "response.output_item.done",
                                              "item": ["type": "function_call", "call_id": "call_1", "name": "open_app",
                                                       "arguments": #"{"name":"Notes"}"#]]]
        XCTAssertEqual(GPTLive.parse(event), .call(id: "call_1", name: "open_app", arguments: #"{"name":"Notes"}"#))
        XCTAssertEqual(GPTLive.arguments(#"{"name":"Notes"}"#)["name"] as? String, "Notes")
        let done: [String: Any] = ["type": "response.event", "event": ["type": "response.completed", "response": ["output": []]]]
        XCTAssertEqual(GPTLive.parse(done), .backendDone)
        let message: [String: Any] = ["type": "response.event",
                                      "event": ["type": "response.output_item.done", "item": ["type": "message"]]]
        XCTAssertEqual(GPTLive.parse(message), .other("backend.response.output_item.done"))
    }

    func testTranscriptsErrorsAndTheEnd() {
        XCTAssertEqual(GPTLive.parse(["type": "session.input_transcript.delta", "delta": "open notes"]), .heard("open notes"))
        XCTAssertEqual(GPTLive.parse(["type": "session.output_transcript.delta", "delta": "Done."]), .said("Done."))
        XCTAssertEqual(GPTLive.parse(["type": "error", "error": ["code": "responses_validation_failed", "message": "Unknown model"]]),
                       .error(code: "responses_validation_failed", message: "Unknown model"))
        XCTAssertTrue(GPTLive.refusesBackendModel(code: "responses_validation_failed", message: "Unknown model gpt-6.2-sol"))
        XCTAssertFalse(GPTLive.refusesBackendModel(code: "unknown_parameter", message: "model"))
        XCTAssertEqual(GPTLive.parse(["type": "session.closed", "reason": "expired"]), .closed(reason: "expired"))
    }

    func testResultsGoBackInCallOrderThenTheBackendGoesOn() {
        var calls = GPTLiveCalls()
        XCTAssertTrue(calls.called("a"))
        XCTAssertTrue(calls.called("b"))
        XCTAssertFalse(calls.called("a"))
        // b finishes first, while the response is still open: nothing goes yet.
        XCTAssertEqual(calls.result("b", output: "B"), [])
        XCTAssertEqual(calls.backendDone(), [])
        XCTAssertEqual(calls.result("a", output: "A"), [.output(id: "a", output: "A"), .output(id: "b", output: "B"), .continueBackend])
        XCTAssertEqual(calls.pending, 0)
    }

    func testAResultAfterTheResponseEndedGoesAtOnce() {
        var calls = GPTLiveCalls()
        _ = calls.called("a")
        XCTAssertEqual(calls.backendDone(), [])
        XCTAssertEqual(calls.result("a", output: "A"), [.output(id: "a", output: "A"), .continueBackend])
        // The next response's call starts its own round.
        _ = calls.called("c")
        XCTAssertEqual(calls.result("c", output: "C"), [])
        XCTAssertEqual(calls.backendDone(), [.output(id: "c", output: "C"), .continueBackend])
        XCTAssertEqual(calls.result("zz", output: "?"), [])
        XCTAssertEqual(calls.backendDone(), [])
    }
}
#endif

#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Realtime Mini as the cascade's voice: the session it is asked for, and when a result is told.
final class LiveRealtimeFlowTests: XCTestCase {
    private func call(_ id: String, _ words: String = "save karo") -> [String: Any] {
        ["type": "response.output_item.done", "item": ["type": "function_call", "call_id": id, "name": LiveRealtime.tool,
                                                       "arguments": "{\"request\":\"\(words)\"}"]]
    }

    /// The user said something, and the voice handed over a task.
    private func asked(_ flow: inout LiveRealtimeFlow, _ id: String, written: Bool = true) -> [LiveRealtimeFlow.Step] {
        _ = flow.take(["type": "input_audio_buffer.speech_started"], now: 0)
        _ = flow.take(["type": "input_audio_buffer.speech_stopped"], now: 1)
        _ = flow.take(["type": "input_audio_buffer.committed", "item_id": "u" + id], now: 1)
        if written {
            _ = flow.take(["type": "conversation.item.input_audio_transcription.completed", "item_id": "u" + id, "transcript": "save karo"], now: 1.2)
        }
        _ = flow.take(["type": "response.created"], now: 1.3)
        let steps = flow.take(call(id), now: 1.5)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 1.6)
        return steps
    }

    private func isCreate(_ event: [String: Any]) -> Bool { event["type"] as? String == "response.create" }

    func testTheRequestCarriesTheOfferTheSettingsAndTheKeyInItsHeader() throws {
        let request = try LiveRealtime.request(sdp: "v=0", form: .full, key: "k", boundary: "b")
        XCTAssertEqual(request.url?.host, "api.openai.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"sdp\"") && body.contains("v=0") && body.hasSuffix("--b--\r\n"))
        XCTAssertFalse(body.contains("Bearer"))
    }

    func testARefusedSettingIsLeftOut() {
        func next(_ form: LiveRealtime.Form, _ status: Int, _ words: String) -> LiveRealtime.Form? {
            LiveRealtime.form(after: form, status: status, body: Data(words.utf8))
        }
        XCTAssertEqual(next(.full, 400, "input.transcription isn't supported"), .noTranscript)
        XCTAssertEqual(next(.full, 400, "truncation"), .plain)
        XCTAssertEqual(next(.noTranscript, 422, ""), .plain)
        XCTAssertNil(next(.plain, 400, ""))
        XCTAssertNil(next(.full, 403, "transcription"))
        let input = (LiveRealtime.session(.noTranscript)["audio"] as? [String: Any])?["input"] as? [String: Any]
        XCTAssertNotNil(input?["turn_detection"])
        XCTAssertNil(input?["transcription"])
    }

    func testAResultAnswersItsCallAndIsToldOnceNobodySpeaks() {
        var flow = LiveRealtimeFlow()
        XCTAssertEqual(asked(&flow, "a"), [.task(id: "a")])
        _ = flow.take(["type": "input_audio_buffer.speech_started"], now: 3)
        let sends = flow.tell("Saved.", spoken: true, moreComes: false, now: 4)
        XCTAssertEqual((sends.first?["item"] as? [String: Any])?["call_id"] as? String, "a")
        XCTAssertTrue(flow.next(now: 4).isEmpty, "the user is speaking")
        _ = flow.take(["type": "input_audio_buffer.speech_stopped"], now: 5)
        XCTAssertTrue(flow.next(now: 5.5).isEmpty, "the voice answers that by itself")
        XCTAssertEqual(flow.next(now: 7.5).filter(isCreate).count, 1)
        XCTAssertTrue(flow.next(now: 8).isEmpty, "one answer at a time")
        _ = flow.take(["type": "response.created"], now: 8)
        _ = flow.take(["type": "response.output_audio_transcript.delta", "delta": "Ho gaya"], now: 8.2)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 8.5)
        XCTAssertFalse(flow.isWaiting)
        XCTAssertTrue(flow.next(now: 60).isEmpty, "told once")
        // One that comes while another answer is being made is told after it.
        _ = flow.take(["type": "response.created"], now: 61)
        _ = flow.tell("Sent.", spoken: true, moreComes: false, now: 62)
        XCTAssertTrue(flow.next(now: 62).isEmpty)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 63)
        XCTAssertEqual(flow.next(now: 63).filter(isCreate).count, 1)
    }

    func testTheSameWordsAreNotDoneTwice() {
        var flow = LiveRealtimeFlow()
        _ = asked(&flow, "a")
        _ = flow.take(["type": "response.created"], now: 3)
        XCTAssertEqual(flow.take(call("b"), now: 3), [.settle])
        XCTAssertEqual(flow.pending, ["a"])
        XCTAssertEqual(flow.next(now: 3).count, 1, "the call still gets its answer")
    }

    func testATaskWaitsAMomentForTheWrittenWords() {
        var flow = LiveRealtimeFlow()
        XCTAssertEqual(asked(&flow, "a", written: false), [.settle])
        XCTAssertEqual(flow.late(now: 1.8), [])
        XCTAssertEqual(flow.late(now: 2.2), [.heard("save karo "), .task(id: "a")])
        XCTAssertEqual(flow.take(["type": "conversation.item.input_audio_transcription.completed", "item_id": "ua", "transcript": "Save karo."], now: 3), [],
                       "they are its words already")
        var silent = LiveRealtimeFlow()
        silent.writesOut = false
        _ = asked(&silent, "a", written: false)
        XCTAssertEqual(silent.late(now: 1.5), [.heard("save karo "), .task(id: "a")])
    }

    func testOnlyTheKeyTheCreditAndTheHourEndIt() {
        var flow = LiveRealtimeFlow()
        func error(_ code: String) -> [LiveRealtimeFlow.Step] { flow.take(["type": "error", "error": ["code": code]], now: 0) }
        XCTAssertEqual(error("session_expired"), [.expired])
        XCTAssertEqual(error("insufficient_quota"), [.refused(code: "insufficient_quota")])
        XCTAssertEqual(error("conversation_already_has_active_response"), [.trouble(code: "conversation_already_has_active_response"), .settle])
    }

    func testEveryKindOfTokenHasItsPrice() {
        var bill = LiveRealtimeBill()
        bill.response(["usage": ["input_token_details": ["audio_tokens": 400, "text_tokens": 600, "cached_tokens_details": ["audio_tokens": 200, "text_tokens": 500]],
                                 "output_token_details": ["audio_tokens": 40, "text_tokens": 20]]])
        XCTAssertEqual(bill.cost, 0.002_998, accuracy: 0.000_000_1)
        XCTAssertEqual(bill.inputTokens, 1_000)
        XCTAssertEqual(LiveRealtimeBill().cost, 0, accuracy: 0)
    }
}
#endif

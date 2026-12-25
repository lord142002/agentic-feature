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

    /// Whether this tells the session to answer by itself or not; nil: it is something else.
    private func answers(_ event: [String: Any]) -> Bool? {
        guard event["type"] as? String == "session.update", let session = event["session"] as? [String: Any], session["type"] as? String == "realtime",
              let turns = ((session["audio"] as? [String: Any])?["input"] as? [String: Any])?["turn_detection"] as? [String: Any],
              turns["type"] as? String == "semantic_vad", turns["interrupt_response"] as? Bool == true else { return nil }
        return turns["create_response"] as? Bool
    }

    /// Someone makes a sound while a task runs. `text`: what was written out of it; nil: nothing came.
    private func sound(_ flow: inout LiveRealtimeFlow, _ id: String, _ text: String?, at time: Double) -> [LiveRealtimeFlow.Step] {
        _ = flow.take(["type": "input_audio_buffer.speech_started"], now: time)
        _ = flow.take(["type": "input_audio_buffer.speech_stopped"], now: time + 0.5)
        let steps = flow.take(["type": "input_audio_buffer.committed", "item_id": id], now: time + 0.5)
        guard let text else { return steps }
        return flow.take(["type": "conversation.item.input_audio_transcription.completed", "item_id": id, "transcript": text], now: time + 0.9)
    }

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
        XCTAssertEqual(asked(&flow, "a"), [.task(id: "a"), .settle])
        XCTAssertEqual(flow.next(now: 2).count, 1, "it rests while the task runs")
        _ = flow.take(["type": "input_audio_buffer.speech_started"], now: 3)
        let sends = flow.tell("Saved.", spoken: true, moreComes: false, now: 4)
        XCTAssertEqual(answers(sends[0]), true, "it answers by itself again")
        XCTAssertEqual((sends.last?["item"] as? [String: Any])?["call_id"] as? String, "a")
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

    /// 25 Dec: "it's still processing" seven times in three minutes, each one paid for.
    func testItKeepsStillWhileATaskRuns() {
        var flow = LiveRealtimeFlow()
        flow.isStop = { $0 == "Ruko" }
        XCTAssertEqual(asked(&flow, "a"), [.task(id: "a"), .settle])
        XCTAssertTrue(flow.rests)
        XCTAssertEqual(flow.next(now: 2).map(answers), [false])
        // A cough, a chair: nothing is written out of it, and nothing is said.
        XCTAssertEqual(sound(&flow, "s1", "", at: 3), [])
        XCTAssertTrue(flow.next(now: 9).isEmpty)
        XCTAssertEqual(sound(&flow, "s2", "...", at: 10), [.heard("... ")])
        XCTAssertTrue(flow.next(now: 19).isEmpty)
        // "Stop" is the task's: its result says so.
        XCTAssertEqual(sound(&flow, "s3", "Ruko", at: 20), [.heard("Ruko ")])
        XCTAssertTrue(flow.next(now: 29).isEmpty)
        // Words: it is asked at once, with a word on what runs. One answer settles it, also a silent one.
        XCTAssertEqual(sound(&flow, "s4", "Aur Safari bhi kholo", at: 30), [.heard("Aur Safari bhi kholo "), .settle])
        let sends = flow.next(now: 31)
        XCTAssertEqual(sends.count, 2)
        XCTAssertEqual(sends.filter(isCreate).count, 1)
        _ = flow.take(["type": "response.created"], now: 31.2)
        _ = flow.take(["type": "response.output_item.done", "item": ["type": "function_call", "call_id": "w", "name": LiveRealtime.quiet, "arguments": "{}"]], now: 31.4)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 31.5)
        XCTAssertEqual(flow.next(now: 32).filter(isCreate).count, 0)
        XCTAssertFalse(flow.isBusy)
        // Its result: it answers by itself again, and tells it.
        XCTAssertEqual(flow.tell("Done.", spoken: true, moreComes: false, now: 40).compactMap(answers), [true])
        XCTAssertFalse(flow.rests)
        XCTAssertEqual(flow.next(now: 40).filter(isCreate).count, 1)
    }

    func testItNeverStaysSilentToWords() {
        // Nothing is written out of it in time: it is asked, to be safe.
        var flow = LiveRealtimeFlow()
        _ = asked(&flow, "a")
        _ = flow.next(now: 2)
        XCTAssertEqual(sound(&flow, "s", nil, at: 3), [.settle])
        XCTAssertTrue(flow.isWaiting)
        XCTAssertTrue(flow.next(now: 5).isEmpty)
        XCTAssertEqual(flow.next(now: 6.6).filter(isCreate).count, 1)
        // The task is over, but the session doesn't answer by itself (the setting came late, or was lost): it is asked.
        flow = LiveRealtimeFlow()
        _ = asked(&flow, "a")
        _ = flow.next(now: 2)
        _ = flow.tell("Done.", spoken: false, moreComes: false, now: 3)
        _ = sound(&flow, "s", "Time kya hua hai", at: 4)
        XCTAssertTrue(flow.next(now: 5).isEmpty, "it answers by itself")
        XCTAssertEqual(flow.next(now: 7.1).filter(isCreate).count, 1)
        // It does: nothing is asked for.
        _ = flow.take(["type": "response.created"], now: 7.2)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 8)
        _ = sound(&flow, "t", "Aur", at: 10)
        _ = flow.take(["type": "response.created"], now: 10.6)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 11)
        XCTAssertTrue(flow.next(now: 30).isEmpty)
    }

    func testASessionThatDoesNotTakeTheSettingGoesOnAsItBegan() {
        var flow = LiveRealtimeFlow()
        _ = asked(&flow, "a")
        let update = flow.next(now: 2)[0]
        XCTAssertEqual(flow.take(["type": "error", "error": ["code": "invalid_value", "event_id": update["event_id"] ?? ""]], now: 2.2), [.trouble(code: "invalid_value")])
        XCTAssertFalse(flow.rests)
        XCTAssertTrue(flow.tell("Done.", spoken: true, moreComes: false, now: 3).compactMap(answers).isEmpty)
        _ = flow.next(now: 3)
        XCTAssertEqual(asked(&flow, "b"), [.task(id: "b")], "not tried again")
        // One that writes nothing out can't tell words from noise: it isn't told to rest.
        flow = LiveRealtimeFlow()
        flow.writesOut = false
        _ = asked(&flow, "a", written: false)
        XCTAssertEqual(flow.late(now: 1.5).last, .task(id: "a"))
        XCTAssertFalse(flow.rests)
    }

    func testTheSameWordsAreNotDoneTwice() {
        var flow = LiveRealtimeFlow()
        _ = asked(&flow, "a")
        _ = flow.next(now: 2)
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

    /// 25 Dec: the credit ran out, and Live went on without a word.
    func testNoCreditEndsLiveWithThatReason() {
        for code in ["credit_balance_exhausted", "insufficient_quota"] {
            var flow = LiveRealtimeFlow()
            XCTAssertEqual(flow.take(["type": "error", "error": ["code": code]], now: 1), [.refused(code: code)])
            XCTAssertTrue(LiveRealtime.ended(by: code).contains("credit has run out"))
        }
        XCTAssertFalse(LiveRealtime.ended(by: "invalid_api_key").contains("credit has run out"))
    }

    func testTheLogSaysWhetherAnAnswerKnewAResult() {
        var flow = LiveRealtimeFlow()
        _ = flow.take(["type": "response.created"], now: 1)
        _ = flow.take(["type": "response.output_audio_transcript.delta", "delta": "Haan"], now: 1)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 2)
        XCTAssertEqual(flow.lastAnswer["knows"] as? Bool, false)
        XCTAssertEqual(flow.lastAnswer["letters"] as? Int, 4)
        XCTAssertFalse("\(flow.lastAnswer)".contains("Haan"))
    }

    func testEachResultSaysHowItIsToBeSaid() {
        XCTAssertTrue(LiveRealtime.how("Listo.").contains("not a word more"))
        XCTAssertFalse(LiveRealtime.how("There are three flights from Delhi to Goa today.").contains("not a word more"))
        for text in ["Listo.", "There are three flights from Delhi to Goa today."] { XCTAssertTrue(LiveRealtime.how(text).contains("language of the user's latest words")) }
    }

    func testTheVoiceIsTheChosenOne() throws {
        let before = UserDefaults.standard.string(forKey: LiveVoice.key)
        defer {
            UserDefaults.standard.set(before, forKey: LiveVoice.key)
            LiveVoice.isRefused = false
        }
        func realtime() -> String? { ((LiveRealtime.session(.plain)["audio"] as? [String: Any])?["output"] as? [String: Any])?["voice"] as? String }
        func live() -> [String: Any]? { (GPTLive.cascadeSessionBody(sdp: "v=0")["session"] as? [String: Any])?["audio"] as? [String: Any] }
        UserDefaults.standard.removeObject(forKey: LiveVoice.key)
        XCTAssertEqual(realtime(), "marin")
        XCTAssertNil(live())
        UserDefaults.standard.set("cedar", forKey: LiveVoice.key)
        XCTAssertEqual(realtime(), "cedar")
        XCTAssertEqual((live()?["output"] as? [String: Any])?["voice"] as? String, "cedar")
        XCTAssertTrue(LiveVoice.refuses(400, Data("Invalid value for audio.output.voice".utf8)))
        XCTAssertFalse(LiveVoice.refuses(400, Data("Unknown tool".utf8)))
        // Refused: the default speaks, and the same reason isn't tried again.
        LiveVoice.isRefused = true
        XCTAssertEqual(realtime(), "marin")
        XCTAssertFalse(LiveVoice.refuses(400, Data("voice".utf8)))
    }

    /// What is said while a task runs is passed on or left alone, never answered aloud (25 Dec: "One moment", "Please wait").
    func testWordsDuringATaskGetNoSpokenFiller() {
        func words(_ flow: inout LiveRealtimeFlow) -> [String: Any]? {
            _ = flow.take(["type": "input_audio_buffer.committed", "item_id": "u1"], now: 1)
            _ = flow.take(["type": "conversation.item.input_audio_transcription.completed", "item_id": "u1", "transcript": "Open Notes"], now: 1)
            _ = flow.take(["type": "response.created"], now: 1)
            _ = flow.take(["type": "response.output_item.done", "item": ["type": "function_call", "name": LiveRealtime.tool, "call_id": "c1", "arguments": "{\"request\":\"Open Notes\"}"]], now: 1)
            _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 2)
            _ = flow.next(now: 2)
            _ = flow.take(["type": "input_audio_buffer.committed", "item_id": "u2"], now: 5)
            _ = flow.take(["type": "conversation.item.input_audio_transcription.completed", "item_id": "u2", "transcript": "haan theek hai"], now: 5)
            return flow.next(now: 5).last { $0["type"] as? String == "response.create" }
        }
        var flow = LiveRealtimeFlow()
        let first = words(&flow), asked = first?["response"] as? [String: Any]
        XCTAssertEqual(asked?["tool_choice"] as? String, "required")
        XCTAssertEqual(asked?["output_modalities"] as? [String], ["text"])
        // The voice doesn't take it: asked again in the plain way.
        _ = flow.take(["type": "error", "error": ["code": "invalid_value", "event_id": first?["event_id"] as? String ?? ""]], now: 5.1)
        let again = flow.next(now: 7).last { $0["type"] as? String == "response.create" }
        XCTAssertNotNil(again)
        XCTAssertNil(again?["response"])
        // The result itself is spoken.
        _ = flow.take(["type": "response.created"], now: 7)
        _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 7.5)
        _ = flow.tell("Done.", spoken: true, moreComes: false, now: 8)
        let result = flow.next(now: 8).last { $0["type"] as? String == "response.create" }
        XCTAssertNotNil(result)
        XCTAssertNil(result?["response"])
    }

    /// 25 Dec: "On it.On it." came as one answer, and "On it." after the table was there.
    func testOnItIsOnePieceAndNotSaidOnceTheResultIsThere() {
        func begun() -> LiveRealtimeFlow {
            var flow = LiveRealtimeFlow()
            _ = flow.take(["type": "response.created"], now: 1)
            _ = flow.take(["type": "input_audio_buffer.speech_started"], now: 1)
            _ = flow.take(["type": "input_audio_buffer.speech_stopped"], now: 1)
            _ = flow.take(["type": "response.output_item.done", "item": ["type": "function_call", "name": LiveRealtime.tool, "call_id": "c1", "arguments": "{}"]], now: 1)
            _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 2)
            XCTAssertFalse(flow.tell(LiveMiniRun.onIt, spoken: true, moreComes: false, now: 6).isEmpty)
            XCTAssertTrue(flow.next(now: 6).contains { $0["type"] as? String == "response.create" })
            return flow
        }
        func cancels(_ sends: [[String: Any]]) -> Int { sends.filter { $0["type"] as? String == "response.cancel" }.count }
        func creates(_ sends: [[String: Any]]) -> Int { sends.filter { $0["type"] as? String == "response.create" }.count }
        let delta: (String) -> [String: Any] = { ["type": "response.output_audio_transcript.delta", "item_id": $0, "content_index": 0, "delta": "On it."] }

        var twice = begun()
        _ = twice.take(["type": "response.created"], now: 6)
        XCTAssertEqual(twice.take(delta("a"), now: 6), [.said("On it.")])
        XCTAssertEqual(twice.take(["type": "response.output_item.added", "item": ["type": "message", "id": "b"]], now: 6), [.settle])
        XCTAssertEqual(cancels(twice.next(now: 6)), 1)
        XCTAssertEqual(twice.take(delta("b"), now: 6), [], "never shown a second time")
        XCTAssertEqual(cancels(twice.next(now: 6)), 0, "stopped once")

        // The result comes while it is being made: only the result is told.
        var late = begun()
        _ = late.take(["type": "response.created"], now: 6)
        XCTAssertEqual(cancels(late.tell("Table made.", spoken: true, moreComes: false, now: 6.2)), 1)
        _ = late.take(["type": "response.done", "response": ["status": "cancelled"]], now: 6.3)
        XCTAssertEqual(creates(late.next(now: 6.4)), 1)

        // The result comes before it began: the answer that was asked for earlier doesn't know the result, so it is still told.
        var early = begun()
        _ = early.tell("Table made.", spoken: true, moreComes: false, now: 6.1)
        _ = early.take(["type": "response.created"], now: 6.2)
        _ = early.take(delta("a"), now: 6.3)
        _ = early.take(["type": "response.done", "response": ["status": "completed"]], now: 6.4)
        XCTAssertEqual(creates(early.next(now: 6.5)), 1)

        // A result in two pieces is told whole.
        var whole = begun()
        _ = whole.take(["type": "response.created"], now: 6)
        _ = whole.take(delta("a"), now: 6)
        _ = whole.take(["type": "response.done", "response": ["status": "completed"]], now: 6.1)
        _ = whole.tell("Two things.", spoken: true, moreComes: false, now: 7)
        _ = whole.next(now: 7)
        _ = whole.take(["type": "response.created"], now: 7)
        XCTAssertEqual(whole.take(delta("c"), now: 7), [.said("On it.")])
        XCTAssertTrue(whole.beginsPiece)
        XCTAssertEqual(whole.take(["type": "response.output_item.added", "item": ["type": "message", "id": "d"]], now: 7), [])
        XCTAssertEqual(whole.take(delta("d"), now: 7), [.said("On it.")])
    }

    func testOnItIsNotSaidTwice() {
        for spoke in [true, false] {
            var flow = LiveRealtimeFlow()
            _ = flow.take(["type": "input_audio_buffer.speech_started"], now: 1)
            _ = flow.take(["type": "input_audio_buffer.speech_stopped"], now: 1)
            _ = flow.take(["type": "response.created"], now: 1)
            if spoke { _ = flow.take(["type": "response.output_audio_transcript.delta", "delta": "On it."], now: 1) }
            _ = flow.take(["type": "response.output_item.done", "item": ["type": "function_call", "name": LiveRealtime.tool, "call_id": "c1", "arguments": "{}"]], now: 1)
            _ = flow.take(["type": "response.done", "response": ["status": "completed"]], now: 2)
            XCTAssertEqual(flow.tell(LiveMiniRun.onIt, spoken: true, moreComes: false, now: 6).isEmpty, spoke)
        }
    }
}
#endif

import XCTest
@testable import BibblesApp

@MainActor
final class DesktopAgentTests: XCTestCase {
    private final class FakeWindow {
        var page = 1
        var filled = false
        var focused = true
        var duplicate = false
        var losesWriteResponse = false
        var appliesWrite = true
        var calls: [DesktopDemoControl] = []
        var observed: [UUID] = []

        var driver: DesktopAgent.Driver {
            .init(observe: {
                guard self.focused else { throw DesktopAgentError.targetChanged }
                let id = UUID()
                self.observed.append(id)
                let kind: DesktopDemoControl = self.page == 1 ? .next : .demoField
                let label = self.page == 1 ? "Next" : "Demo field"
                let control = DesktopAgentObservation.Control(ref: UUID(), operation: kind,
                    role: self.page == 1 ? "button" : "text field", label: label,
                    state: self.page == 1 ? "enabled" : self.filled ? "matches" : "empty")
                var controls = [control]
                if self.duplicate {
                    controls.append(.init(ref: UUID(), operation: kind, role: "button", label: label, state: "enabled"))
                }
                return .init(id: id, controls: controls, page: self.page, fieldMatches: self.filled)
            }, perform: { control, observation, value in
                guard self.focused, self.observed.last == observation.id else { throw DesktopAgentError.targetChanged }
                self.calls.append(control.operation)
                if control.operation == .next { self.page = 2 }
                else {
                    if self.appliesWrite { self.filled = value == DesktopAgentRequest.demoText }
                    if self.losesWriteResponse { return .uncertain }
                }
                return .acknowledged
            })
        }
    }

    private func step(_ observation: DesktopAgentObservation) -> DesktopAgentStep {
        if observation.fieldMatches { return .finish }
        let ref = observation.controls[0].ref
        return observation.page == 1 ? .press(observation.id, ref)
            : .setText(observation.id, ref, DesktopAgentRequest.demoText)
    }

    func testRoutesExplicitActionAndLeavesGuideAlone() {
        XCTAssertEqual(DesktopAgentRequest.goal(in: "Do it with Bibbles, run the demo."), "run the demo.")
        XCTAssertEqual(DesktopAgentRequest.goal(in: "/do"), "")
        XCTAssertEqual(DesktopWorkflow(goal: "textedit here"), .textEdit)
        XCTAssertTrue(DesktopAgentRequest.usesSelectedTextEdit("Use this TextEdit window."))
        XCTAssertFalse(DesktopAgentRequest.usesSelectedTextEdit("TextEdit"))
        XCTAssertNil(DesktopAgentRequest.goal(in: "Show me where the Next button is"))
        XCTAssertNil(DesktopAgentRequest.goal(in: "Where is the demo field?"))
    }

    func testStrictToolDecodingBindsNumberToCurrentObservationAndRejectsUnknownFields() throws {
        let observation = try FakeWindow().driver.observe()
        let id = observation.id.uuidString
        XCTAssertEqual(try DesktopAgentStep.decode(#"{"operation":"wait"}"#, for: observation), .wait)
        XCTAssertEqual(try DesktopAgentStep.decode("{\"operation\":\"press\",\"observation\":\"\(id)\",\"number\":1}", for: observation),
                       .press(observation.id, observation.controls[0].ref))
        for invalid in [
            #"{"operation":"finish","text":"done"}"#,
            #"{"operation":"click","x":"10","y":"20"}"#,
            "{\"operation\":\"press\",\"observation\":\"\(id)\",\"number\":true}",
            "{\"operation\":\"press\",\"observation\":\"\(id)\",\"number\":1.5}",
            "{\"operation\":\"press\",\"observation\":\"\(id)\",\"number\":2}",
            "{\"operation\":\"set_text\",\"observation\":\"\(id)\",\"number\":1}",
            "{\"operation\":\"press\",\"observation\":\"\(id)\",\"number\":1,\"text\":\"other\"}"
        ] {
            XCTAssertThrowsError(try DesktopAgentStep.decode(invalid, for: observation))
        }
        let stale = "{\"operation\":\"press\",\"observation\":\"\(UUID())\",\"number\":1}"
        XCTAssertThrowsError(try DesktopAgentStep.decode(stale, for: observation)) {
            XCTAssertEqual($0 as? DesktopAgentError, .targetChanged)
        }
    }

    func testLivePlannerReceivesOnlyVerifiedProgressAndFinishesWithoutAnotherRequest() async throws {
        let window = FakeWindow()
        var requests = 0
        var observations: [UUID] = []
        let agent = DesktopAgent(driver: window.driver, plan: { observation in
            try await DesktopAgent.modelStep(observation, workflow: .chrome) { messages in
                requests += 1
                let input = try XCTUnwrap(messages.last?["content"])
                XCTAssertFalse(input.contains(observation.controls[0].ref.uuidString))
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
                let actions = try XCTUnwrap(object["verifiedActions"] as? [String])
                XCTAssertEqual(actions, requests == 1 ? [] : ["next"])
                observations.append(observation.id)
                let operation = requests == 1 ? "press" : "set_text"
                return "{\"operation\":\"\(operation)\",\"observation\":\"\(observation.id)\",\"number\":1}"
            }
        }, workflow: .chrome)
        try await agent.run(approved: true) { _ in }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(Set(observations).count, 2)
        XCTAssertEqual(window.calls, [.next, .demoField])
        XCTAssertTrue(window.filled)
    }

    #if !BIBBLES_DISTRIBUTION
    func testLocalModeBuildsDirectRequestAndRejectsFailedOrTruncatedReplies() throws {
        let messages = [["role": "user", "content": "practice observation"]]
        let request = try LocalScreenPlanner.request(messages: messages, key: "test-key")
        XCTAssertEqual(request.url?.host, "openrouter.ai")
        XCTAssertEqual(request.url?.path, "/api/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "openai/gpt-5-mini")
        XCTAssertEqual(body["messages"] as? [[String: String]], messages)

        let complete = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"{}"}}]}"#.utf8)
        XCTAssertEqual(try LocalScreenPlanner.decode(complete, status: 200), "{}")
        XCTAssertThrowsError(try LocalScreenPlanner.decode(complete, status: 401))
        let truncated = Data(#"{"choices":[{"finish_reason":"length","message":{"content":"{}"}}]}"#.utf8)
        XCTAssertThrowsError(try LocalScreenPlanner.decode(truncated, status: 200))
    }
    #endif

    func testTwoActionsAreVerifiedAndFinishChecksFreshState() async throws {
        let window = FakeWindow()
        var updates: [DesktopAgent.Update] = []
        try await DesktopAgent(driver: window.driver, plan: step).run(approved: true) { updates.append($0) }
        XCTAssertEqual(window.calls, [.next, .demoField])
        XCTAssertTrue(window.filled)
        XCTAssertEqual(Set(window.observed).count, 6)
        XCTAssertTrue(updates.contains(.verified(.next)))
        XCTAssertTrue(updates.contains(.verified(.demoField)))
    }

    func testExpiredSignInContinuesFromVerifiedProgressOnce() async throws {
        let window = FakeWindow()
        var requests = 0
        var switches = 0
        let plan = DesktopAgent.practicePlanner(workflow: .chrome, model: { observation in
            requests += 1
            guard observation.page == 1 else { throw WorkerError.signInRequired }
            return self.step(observation)
        }, didSwitchToLocal: { switches += 1 })
        try await DesktopAgent(driver: window.driver, plan: plan, workflow: .chrome).run(approved: true) { _ in }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(switches, 1)
        XCTAssertEqual(window.calls, [.next, .demoField])
        XCTAssertTrue(window.filled)
    }

    func testLocalFallbackRejectsAmbiguityAndDoesNotMaskInvalidModelOutput() async {
        let window = FakeWindow()
        let invalid = DesktopAgent.practicePlanner(workflow: .demo, model: { _ in
            throw DesktopAgentError.invalidStep
        }, didSwitchToLocal: { XCTFail("Invalid model output must stop the run.") })
        await expectFailure(.invalidStep, DesktopAgent(driver: window.driver, plan: invalid))
        window.duplicate = true
        let expired = DesktopAgent.practicePlanner(workflow: .demo, model: { _ in
            throw WorkerError.signInRequired
        }, didSwitchToLocal: {})
        await expectFailure(.targetChanged, DesktopAgent(driver: window.driver, plan: expired))
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testStopBeforeLateSignInFailurePreventsFallbackAndDispatch() async {
        let window = FakeWindow()
        let waiting = expectation(description: "Model holds sign-in failure")
        var pending: CheckedContinuation<DesktopAgentStep, Error>?
        let plan = DesktopAgent.practicePlanner(workflow: .demo, model: { _ in
            try await withCheckedThrowingContinuation {
                pending = $0
                waiting.fulfill()
            }
        }, didSwitchToLocal: { XCTFail("A canceled workflow must not switch to local steps.") })
        let task = Task { try await DesktopAgent(driver: window.driver, plan: plan).run(approved: true) { _ in } }
        await fulfillment(of: [waiting], timeout: 2)
        task.cancel()
        pending?.resume(throwing: WorkerError.signInRequired)
        do {
            try await task.value
            XCTFail("Stopped")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testStaleRefAndExpiredObservationNeverDispatch() async {
        let window = FakeWindow()
        var tick: TimeInterval = 0
        for expire in [false, true] {
            let observationsBefore = window.observed.count
            let agent = DesktopAgent(driver: window.driver, plan: { observation in
                if expire { tick += 13 }
                return .press(expire ? observation.id : UUID(), observation.controls[0].ref)
            }, now: { tick })
            await expectFailure(expire ? .observationExpired : .targetChanged, agent)
            XCTAssertEqual(window.observed.count - observationsBefore, expire ? 2 : 1)
        }
        await expectFailure(.targetChanged, DesktopAgent(driver: window.driver, plan: { observation in
            .press(observation.id, UUID())
        }))
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testSlowPlanRefreshesBeforeDispatchAndPreservesVerifiedProgress() async throws {
        let window = FakeWindow()
        var tick: TimeInterval = 0
        var planning: [DesktopAgentObservation] = []
        let agent = DesktopAgent(driver: window.driver, plan: { observation in
            planning.append(observation)
            if planning.count == 2 { tick += 13 }
            if planning.count == 3 { XCTAssertEqual(window.calls, [.next]) }
            return self.step(observation)
        }, now: { tick })

        try await agent.run(approved: true) { _ in }
        XCTAssertEqual(window.calls, [.next, .demoField])
        XCTAssertEqual(planning.count, 4)
        XCTAssertNotEqual(planning[1].id, planning[2].id)
        XCTAssertEqual(planning[2].verifiedActions, [.next])
        XCTAssertEqual(planning[3].verifiedActions, [.next, .demoField])
    }

    func testDuplicateLabelsAndFocusChangeNeverDispatch() async {
        let window = FakeWindow()
        window.duplicate = true
        await expectFailure(.targetChanged, DesktopAgent(driver: window.driver, plan: step))
        window.duplicate = false
        await expectFailure(.targetChanged, DesktopAgent(driver: window.driver, plan: { observation in
            window.focused = false
            return self.step(observation)
        }))
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testDeclineDoesNotObserveOrDispatch() async {
        let window = FakeWindow()
        do {
            try await DesktopAgent(driver: window.driver, plan: step).run(approved: false) { _ in }
            XCTFail("Declined")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(window.observed.isEmpty)
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testStopDiscardsLateReplyAfterAnAction() async {
        let window = FakeWindow()
        let waiting = expectation(description: "Model holds second step")
        var continuation: CheckedContinuation<DesktopAgentStep, Never>?
        var pending: DesktopAgentStep?
        let agent = DesktopAgent(driver: window.driver, plan: { observation in
            let step = self.step(observation)
            guard observation.page == 2 else { return step }
            return await withCheckedContinuation {
                continuation = $0
                pending = step
                waiting.fulfill()
            }
        })
        let task = Task { try await agent.run(approved: true) { _ in } }
        await fulfillment(of: [waiting], timeout: 2)
        task.cancel()
        if let pending { continuation?.resume(returning: pending) }
        do {
            try await task.value
            XCTFail("Stopped")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(window.calls, [.next])
    }

    func testUncertainWriteUsesReadbackWithoutReplaying() async throws {
        let window = FakeWindow()
        window.losesWriteResponse = true
        try await DesktopAgent(driver: window.driver, plan: step).run(approved: true) { _ in }
        XCTAssertEqual(window.calls, [.next, .demoField])

        let failed = FakeWindow()
        failed.losesWriteResponse = true
        failed.appliesWrite = false
        await expectFailure(.uncertain, DesktopAgent(driver: failed.driver, plan: step))
        XCTAssertEqual(failed.calls, [.next, .demoField])
    }

    func testEarlyFinishIsRejected() async {
        let window = FakeWindow()
        await expectFailure(.noProgress, DesktopAgent(driver: window.driver, plan: { _ in .finish }))
        XCTAssertTrue(window.calls.isEmpty)
    }

    func testTextEditRequiresFillThenSelectionAndReadsBothBack() async throws {
        var filled = false
        var selected = false
        var performed: [DesktopDemoControl] = []
        let driver = DesktopAgent.Driver(observe: {
            let control = DesktopAgentObservation.Control(ref: UUID(), operation: filled ? .selectText : .demoField,
                role: "text area", label: "Scratch document", state: filled ? "matches" : "empty")
            return .init(id: UUID(), controls: [control], page: 2,
                         fieldMatches: filled, selectionMatches: selected)
        }, perform: { control, _, value in
            performed.append(control.operation)
            switch control.operation {
            case .demoField: filled = value == DesktopAgentRequest.demoText
            case .selectText: selected = true
            case .next: XCTFail("TextEdit must not dispatch a press")
            }
            return .acknowledged
        })
        let earlySelection = DesktopAgent(driver: driver, plan: {
            .selectText($0.id, $0.controls[0].ref)
        }, workflow: .textEdit)
        await expectFailure(.targetChanged, earlySelection)
        XCTAssertTrue(performed.isEmpty)

        let agent = DesktopAgent(driver: driver, plan: { snapshot in
            try DesktopAgent.localPracticeStep(snapshot, workflow: .textEdit)
        }, workflow: .textEdit)
        let stopped = Task {
            try await agent.run(approved: true) { update in
                if update == .verified(.demoField) { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            try await stopped.value
            XCTFail("The stopped run must not select the text")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(performed, [.demoField])

        filled = false
        performed.removeAll()
        try await agent.run(approved: true) { _ in }
        XCTAssertEqual(performed, [.demoField, .selectText])
        XCTAssertTrue(selected)
    }

    func testChromeWorkflowVerifiesBothStepsAndRejectsStaleTab() async throws {
        var page = 1
        var valueMatches = false
        var tabID = UUID()
        var boundTab = tabID
        var calls: [DesktopDemoControl] = []
        let driver = DesktopAgent.Driver(observe: {
            guard tabID == boundTab else { throw DesktopAgentError.targetChanged }
            let kind: DesktopDemoControl = page == 1 ? .next : .demoField
            let control = DesktopAgentObservation.Control(ref: UUID(), operation: kind,
                role: page == 1 ? "button" : "text field", label: page == 1 ? "Next" : "Practice field",
                state: page == 1 ? "enabled" : valueMatches ? "matches" : "empty")
            return .init(id: UUID(), controls: [control], page: page, fieldMatches: valueMatches)
        }, perform: { control, _, value in
            guard tabID == boundTab else { throw DesktopAgentError.targetChanged }
            calls.append(control.operation)
            if control.operation == .next { page = 2 }
            if control.operation == .demoField { valueMatches = value == DesktopAgentRequest.demoText }
            return .acknowledged
        })
        let plan: DesktopAgent.Planner = { observation in
            if observation.fieldMatches { return .finish }
            let control = observation.controls[0]
            if control.operation == .next { return .press(observation.id, control.ref) }
            return .setText(observation.id, control.ref, DesktopAgentRequest.demoText)
        }
        try await DesktopAgent(driver: driver, plan: plan, workflow: .chrome).run(approved: true) { _ in }
        XCTAssertEqual(calls, [.next, .demoField])
        XCTAssertTrue(valueMatches)

        page = 1
        valueMatches = false
        calls.removeAll()
        boundTab = tabID
        let agent = DesktopAgent(driver: driver, plan: { observation in
            tabID = UUID()
            return .press(observation.id, observation.controls[0].ref)
        }, workflow: .chrome)
        await expectFailure(.targetChanged, agent)
        XCTAssertTrue(calls.isEmpty)
    }

    private func expectFailure(_ expected: DesktopAgentError, _ agent: DesktopAgent,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await agent.run(approved: true) { _ in }
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch { XCTAssertEqual(error as? DesktopAgentError, expected, file: file, line: line) }
    }
}

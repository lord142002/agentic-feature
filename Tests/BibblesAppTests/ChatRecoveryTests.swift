import XCTest
@testable import BibblesApp

@MainActor
private final class ControlledReplyProvider: ChatReplyProviding {
    var calls = 0
    var contexts: [ChatConversation] = []
    var delta: ((String) -> Void)?
    private var waiting: CheckedContinuation<ChatReply, Error>?
    func reply(to conversation: ChatConversation, prompt: String,
               onDelta: @escaping (String) -> Void) async throws -> ChatReply {
        calls += 1
        contexts.append(conversation)
        delta = onDelta
        // Intentionally ignores cancellation: verifies late-callback guards.
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }
    func fail(_ error: Error) { waiting?.resume(throwing: error); waiting = nil }
    func finish(_ text: String) {
        waiting?.resume(returning: ChatReply(text: text, sources: [], model: "test")); waiting = nil
    }
}

@MainActor
final class ChatRecoveryTests: XCTestCase {
    private func makeStore(_ provider: ControlledReplyProvider) throws -> (ChatConversationStore, UserDefaults, String) {
        let suite = "BibblesRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (ChatConversationStore(userID: .some(nil), defaults: defaults, replyProvider: provider), defaults, suite)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !predicate() {
            if Date() > deadline { XCTFail("Recovery state did not settle"); return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testPartialAnswerSurvivesFailureAndRelaunchWithoutAutomaticRetry() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        var callbackCanRetry = false
        store.onFailure = { [weak store] _ in callbackCanRetry = store?.canRetryLast ?? false }
        store.send("Explain the tradeoffs in this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.delta?("A useful beginning")
        provider.fail(URLError(.networkConnectionLost))
        try await waitUntil { !store.isSending }
        XCTAssertEqual(store.selectedConversation?.messages.last?.text, "A useful beginning")
        XCTAssertEqual(store.selectedConversation?.messages.last?.delivery, .interrupted)
        XCTAssertEqual(store.retainedPartialAnswer, "A useful beginning")
        XCTAssertEqual(provider.calls, 1)
        XCTAssertTrue(store.canRetryLast)
        XCTAssertTrue(callbackCanRetry, "The floating card must see a settled, retryable request")
        let restored = ChatConversationStore(userID: .some(nil), defaults: defaults)
        XCTAssertEqual(restored.selectedConversation?.messages.last?.delivery, .interrupted)
        XCTAssertFalse(restored.canRetryLast, "Relaunch must not invent a replayable request")
    }

    func testDraftKeepsItsLabelWhenStreamingRetryingAndRestoringHistory() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Draft an email", draftOnly: true)
        try await waitUntil { provider.calls == 1 }
        provider.delta?("Hello")
        XCTAssertEqual(store.selectedConversation?.messages.last?.text, "Draft\n\nHello")
        provider.fail(WorkerError.incompleteResponse)
        try await waitUntil { !store.isSending }
        XCTAssertTrue(store.retryLast())
        try await waitUntil { provider.calls == 2 }
        provider.finish("Hello again")
        try await waitUntil { !store.isSending }
        let restored = ChatConversationStore(userID: .some(nil), defaults: defaults)
        XCTAssertEqual(restored.selectedConversation?.messages.last?.text, "Draft\n\nHello again")
    }

    func testCommandProgressRecoversInItsOriginalConversationWithoutReplay() throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = try XCTUnwrap(store.selectedID)
        let reply = try XCTUnwrap(store.recordExchange(
            userText: "Run two actions", assistantText: "Planning actions…", activeCommand: true
        ))
        store.createConversation()
        store.updateCommand(reply, text: "First action finished.\nStep 2 of 2 · Running create reminder", isActive: true)
        XCTAssertTrue(store.selectedConversation?.messages.isEmpty == true)

        let restored = ChatConversationStore(userID: .some(nil), defaults: defaults, replyProvider: provider)
        let checkpoint = try XCTUnwrap(restored.conversations.first { $0.id == original }?.messages.last)
        XCTAssertEqual(checkpoint.delivery, .interrupted)
        XCTAssertNil(checkpoint.activeCommand)
        XCTAssertTrue(checkpoint.text.contains("First action finished."))
        XCTAssertTrue(checkpoint.text.contains("Check any action shown as running"))
        XCTAssertFalse(restored.canRetryLast)
        XCTAssertEqual(provider.calls, 0)
    }

    func testManualRetryHasNoDuplicateQuestionOrPartialAnswerInModelContext() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.delta?("Incomplete first attempt")
        provider.fail(WorkerError.incompleteResponse)
        try await waitUntil { !store.isSending }
        XCTAssertTrue(store.retryLast())
        try await waitUntil { provider.calls == 2 }
        XCTAssertEqual(provider.contexts.last?.messages.filter { $0.role == .user }.count, 1)
        XCTAssertFalse(provider.contexts.last?.messages.contains { $0.delivery != nil } ?? true)
        provider.finish("Complete answer")
        try await waitUntil { !store.isSending }
        XCTAssertEqual(store.selectedConversation?.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(store.selectedConversation?.messages.last?.text, "Complete answer")
        XCTAssertFalse(store.canRetryLast)
    }

    func testEscapePreservesPartialAndLateCallbacksCannotResurrectIt() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.delta?("Already visible")
        store.cancel(showStatus: false)
        provider.delta?("Must not replace saved text")
        provider.finish("Must not appear")
        await Task.yield()
        XCTAssertEqual(store.selectedConversation?.messages.last?.text, "Already visible")
        XCTAssertEqual(store.selectedConversation?.messages.last?.delivery, .stopped)
        XCTAssertNil(store.statusMessage)
        XCTAssertNil(store.statusIssue)
        XCTAssertFalse(store.isSending)
    }

    func testFailureBeforeAnyTextRemovesOnlyEmptyPlaceholder() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.fail(NSError(domain: "SDK-private", code: 123, userInfo: [NSLocalizedDescriptionKey: "secret raw error"]))
        try await waitUntil { !store.isSending }
        XCTAssertEqual(store.selectedConversation?.messages.count, 1)
        XCTAssertFalse(store.statusMessage?.contains("secret") ?? true)
        XCTAssertNil(store.retainedPartialAnswer)
    }

    func testAccountSwitchDropsLateFailureAndNeverExposesOldPartial() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.delta?("Private old-account text")
        store.switchAccount(to: "new-account")
        provider.delta?("Late old-account text")
        provider.fail(URLError(.timedOut))
        await Task.yield()
        XCTAssertFalse(store.conversations.flatMap(\.messages).contains { $0.text.contains("old-account") })
        XCTAssertNil(store.statusIssue)
        XCTAssertNil(store.retainedPartialAnswer)
        XCTAssertFalse(store.canRetryLast)
    }

    func testRetryNeverTargetsAnotherConversationOrAttachmentFailure() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.fail(WorkerError.server)
        try await waitUntil { !store.isSending }
        let original = store.selectedID
        store.createConversation()
        XCTAssertFalse(store.retryLast())
        store.selectedID = original
        XCTAssertTrue(store.canRetryLast)
        store.reportFailure(ChatDocumentError.empty, operation: .attachment)
        XCTAssertFalse(store.retryLast())
        XCTAssertEqual(provider.calls, 1)
    }

    func testOldMessagesDecodeWithoutDeliveryMetadata() throws {
        let old = #"{"id":"AAAAAAAA-1111-4111-8111-111111111111","role":"assistant","text":"Saved answer","createdAt":0}"#
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Data(old.utf8))
        XCTAssertNil(decoded.delivery)
        XCTAssertEqual(decoded.text, "Saved answer")
    }

    func testURLCancellationIsStoppedAndDoesNotTriggerFailureOverlay() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        var failures = 0
        store.onFailure = { _ in failures += 1 }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.delta?("Saved beginning")
        provider.fail(URLError(.cancelled))
        try await waitUntil { !store.isSending }
        XCTAssertEqual(store.statusIssue?.kind, .stopped)
        XCTAssertEqual(store.selectedConversation?.messages.last?.delivery, .stopped)
        XCTAssertEqual(failures, 0)
    }

    func testLocalAnswerClearsOldFailureWithoutReplayingIt() async throws {
        let provider = ControlledReplyProvider()
        let (store, defaults, suite) = try makeStore(provider)
        defer { defaults.removePersistentDomain(forName: suite) }
        store.send("Explain this architecture")
        try await waitUntil { provider.calls == 1 }
        provider.fail(WorkerError.server)
        try await waitUntil { !store.isSending }
        store.send("What time is it?")
        XCTAssertNil(store.statusIssue)
        XCTAssertFalse(store.canRetryLast)
        XCTAssertEqual(provider.calls, 1)
    }
}

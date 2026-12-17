import XCTest
@testable import BibblesApp

@MainActor
final class ResearchStoreTests: XCTestCase {
    private let report = ResearchJob.Report(text: "A sourced report.",
                                            sources: [WebSearchSource(title: "Evidence", url: URL(string: "https://example.com/report")!)])

    func testResearchRequestRequiresAnExplicitGoalRoute() {
        XCTAssertEqual(ResearchRequest.goal(in: "/research Swift release history"), "Swift release history")
        XCTAssertEqual(ResearchRequest.goal(in: "Could you research drought-resistant trees?"), "drought-resistant trees?")
        XCTAssertEqual(ResearchRequest.goal(in: "/research"), "")
        XCTAssertNil(ResearchRequest.goal(in: "What does research say about this?"))
        XCTAssertNil(ResearchRequest.goal(in: "Research shows this can work"))
        XCTAssertNil(ResearchRequest.goal(in: "Researcher qualifications"))
        XCTAssertNil(ResearchRequest.goal(in: "/research/notes.md"))
    }

    func testResearchFinishesInItsOwnConversationWithoutForegroundCallbacks() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var release: CheckedContinuation<Void, Never>?
        let provider = PausedResearchChat()
        let store = ChatConversationStore(userID: "alice", defaults: defaults, replyProvider: provider, researchRunner: {
            goal, owner, stage, evidence in
            XCTAssertEqual(goal, "Compare public transit systems")
            XCTAssertEqual(owner, "alice")
            stage(.searching)
            await withCheckedContinuation { release = $0 }
            evidence(self.report)
            return self.report
        })
        let foregroundID = try XCTUnwrap(store.selectedID)
        let jobID = try store.startResearch("Compare public transit systems", selectConversation: false)
        try await waitUntil { release != nil }
        XCTAssertEqual(store.selectedID, foregroundID)
        XCTAssertFalse(store.isSending)
        XCTAssertTrue(store.isResearching)
        XCTAssertThrowsError(try store.startResearch("Another question", selectConversation: false))

        var foregroundCallbacks = 0
        store.onAssistantReply = { _, _ in foregroundCallbacks += 1 }
        store.send("Explain how transit funding works")
        try await waitUntil { provider.waiting != nil }
        XCTAssertTrue(store.isSending)
        release?.resume()
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(foregroundCallbacks, 0)
        XCTAssertTrue(store.isSending)
        XCTAssertEqual(store.selectedID, foregroundID)
        XCTAssertEqual(message(jobID, in: store)?.research?.phase, .completed)
        XCTAssertEqual(message(jobID, in: store)?.sources, report.sources)

        provider.finish()
        try await waitUntil { !store.isSending }
        XCTAssertEqual(foregroundCallbacks, 1)
        XCTAssertEqual(store.selectedConversation?.messages.last?.text, "A foreground answer")
        XCTAssertEqual(store.conversations.first(where: { $0.messages.contains { $0.id == jobID } })?.messages.count, 2)
    }

    func testStopDiscardsLateCallbacksAndDoesNotStopANewerJob() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var releases: [String: CheckedContinuation<Void, Never>] = [:]
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { goal, _, stage, evidence in
            await withCheckedContinuation { releases[goal] = $0 }
            stage(.searching)
            evidence(self.report)
            return self.report
        })
        let first = try store.startResearch("First topic", selectConversation: false)
        try await waitUntil { releases["First topic"] != nil }
        store.stopResearch(first)
        let second = try store.startResearch("Second topic", selectConversation: false)
        try await waitUntil { releases["Second topic"] != nil }
        store.stopResearch(first)
        releases.removeValue(forKey: "First topic")?.resume()
        releases.removeValue(forKey: "Second topic")?.resume()
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(message(first, in: store)?.research?.phase, .stopped)
        XCTAssertNil(message(first, in: store)?.sources)
        XCTAssertEqual(message(second, in: store)?.research?.phase, .completed)
    }

    func testAccountChangeAndDeletionRejectLateResults() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var releases: [String: CheckedContinuation<Void, Never>] = [:]
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, owner, _, evidence in
            await withCheckedContinuation { releases[owner] = $0 }
            evidence(self.report)
            return self.report
        })
        let aliceJob = try store.startResearch("Alice’s public topic", selectConversation: true)
        try await waitUntil { releases["alice"] != nil }
        store.switchAccount(to: "bob")
        XCTAssertNil(message(aliceJob, in: store))
        let bobJob = try store.startResearch("Bob’s public topic", selectConversation: true)
        try await waitUntil { releases["bob"] != nil }
        store.deleteConversation(try XCTUnwrap(store.selectedID))
        releases.removeValue(forKey: "alice")?.resume()
        releases.removeValue(forKey: "bob")?.resume()
        XCTAssertFalse(store.isResearching)
        XCTAssertNil(message(bobJob, in: store))
        store.switchAccount(to: "alice")
        XCTAssertEqual(message(aliceJob, in: store)?.research?.phase, .interrupted)
        XCTAssertNil(message(aliceJob, in: store)?.sources)
    }

    func testRelaunchFinishesSavedEvidenceWithoutDispatchingAnotherSearch() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var release: CheckedContinuation<Void, Never>?
        let initial = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, stage, evidence in
            stage(.checkingSources)
            evidence(self.report)
            await withCheckedContinuation { release = $0 }
            return self.report
        })
        let jobID = try initial.startResearch("Public report", selectConversation: true)
        try await waitUntil { release != nil }
        XCTAssertEqual(message(jobID, in: initial)?.research?.phase, .checkingSources)
        XCTAssertNil(message(jobID, in: initial)?.sources)
        let history = try XCTUnwrap(defaults.data(forKey: ChatConversationStore.storageKey(for: "alice")))
        XCTAssertFalse(String(decoding: history, as: UTF8.self).contains("A sourced report."))
        XCTAssertTrue(message(jobID, in: initial)?.research?.hasEvidence == true)
        // Read the persisted snapshot as a fresh process would.
        let restored = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, _ in
            XCTFail("Finishing a saved candidate should never dispatch a search")
            return self.report
        })
        XCTAssertEqual(message(jobID, in: restored)?.research?.phase, .interrupted)
        XCTAssertFalse(restored.isResearching)
        initial.interruptResearch()
        release?.resume()

        try restored.resumeResearch(jobID)
        try await waitUntil { !restored.isResearching }
        XCTAssertEqual(message(jobID, in: restored)?.research?.phase, .completed)
        XCTAssertEqual(message(jobID, in: restored)?.sources, report.sources)
    }

    func testUncitedAnswerFailsClosedAndCanBeSearchedAgain() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var searches = 0
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, evidence in
            searches += 1
            let result = searches == 1 ? ResearchJob.Report(text: "A fluent but unsourced answer.", sources: []) : self.report
            evidence(result)
            return result
        })
        let id = try store.startResearch("A research request", selectConversation: true)
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(searches, 1)
        XCTAssertEqual(message(id, in: store)?.research?.phase, .failed)
        XCTAssertEqual(message(id, in: store)?.research?.resumeTitle, "Search again")
        XCTAssertNil(message(id, in: store)?.research?.candidate)
        XCTAssertFalse(message(id, in: store)?.text.contains("fluent") ?? true)

        try store.resumeResearch(id)
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(searches, 2)
        XCTAssertEqual(message(id, in: store)?.research?.phase, .completed)
        XCTAssertEqual(message(id, in: store)?.sources, report.sources)
    }

    func testCorrectionInvalidatesOldEvidenceAndReinjectsBriefAfterRestart() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var release: CheckedContinuation<Void, Never>?
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, evidence in
            evidence(self.report)
            await withCheckedContinuation { release = $0 }
            return self.report
        })
        let id = try store.startResearch("Compare transit systems", selectConversation: true)
        try await waitUntil { release != nil }
        try store.reviseResearch(id, brief: "Compare only overnight bus service")
        release?.resume()
        await Task.yield()
        XCTAssertFalse(store.isResearching)
        XCTAssertNil(message(id, in: store)?.research?.candidate)
        XCTAssertNil(message(id, in: store)?.sources)
        var searches = 0
        let restored = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { question, _, _, _ in
            searches += 1
            XCTAssertEqual(question, "Compare only overnight bus service")
            return self.report
        })
        XCTAssertEqual(searches, 0)
        try restored.resumeResearch(id)
        try await waitUntil { !restored.isResearching }
        XCTAssertEqual(searches, 1)
        XCTAssertEqual(message(id, in: restored)?.research?.effectiveGoal, "Compare only overnight bus service")
        XCTAssertEqual(message(id, in: restored)?.research?.phase, .completed)
    }

    func testMissingSavedEvidenceRequiresExplicitNewSearch() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var run: CheckedContinuation<Void, Never>?
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, evidence in
            evidence(self.report)
            await withCheckedContinuation { run = $0 }
            return self.report
        })
        let id = try store.startResearch("Read this", selectConversation: true)
        try await waitUntil { run != nil }
        store.interruptResearch()
        run?.resume()
        let evidenceKey = ChatConversationStore.storageKey(for: "alice") + ".research." + id.uuidString
        defaults.set(Data("corrupted".utf8), forKey: evidenceKey)
        let restored = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, _ in
            XCTFail("Finish report must never fall through to search")
            return self.report
        })
        try restored.resumeResearch(id)
        try await waitUntil { !restored.isResearching }
        XCTAssertEqual(message(id, in: restored)?.research?.resumeTitle, "Search again")
        XCTAssertNil(defaults.data(forKey: evidenceKey))
    }

    func testUnresponsiveSearchReleasesSlotAndDiscardsLateEvidence() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var release: CheckedContinuation<Void, Never>?
        var requests = 0
        var firstReturned = false
        let lateReport = ResearchJob.Report(text: "An obsolete result.", sources: report.sources)
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchIdleTimeout: .milliseconds(100),
                                          researchRunner: { _, _, stage, evidence in
            requests += 1
            stage(.searching)
            if requests == 1 {
                await withCheckedContinuation { release = $0 }
                evidence(lateReport)
                firstReturned = true
                return lateReport
            }
            return self.report
        })
        let id = try store.startResearch("Compare transit systems", selectConversation: true)
        try await waitUntil { release != nil }
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(message(id, in: store)?.research?.phase, .interrupted)
        XCTAssertEqual(message(id, in: store)?.research?.resumeTitle, "Search again")

        try store.resumeResearch(id)
        release?.resume()
        try await waitUntil { firstReturned && !store.isResearching }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(message(id, in: store)?.research?.phase, .completed)
        XCTAssertEqual(message(id, in: store)?.text, report.text)
        XCTAssertEqual(message(id, in: store)?.sources, report.sources)
    }

    func testTimeoutAfterEvidenceCanFinishLocallyAfterRelaunch() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, stage, evidence in
            stage(.searching)
            evidence(self.report)
            stage(.searching)
            throw URLError(.timedOut)
        })
        let id = try store.startResearch("Compare transit systems", selectConversation: true)
        try await waitUntil { !store.isResearching }
        XCTAssertEqual(message(id, in: store)?.research?.phase, .interrupted)
        XCTAssertEqual(message(id, in: store)?.research?.resumeTitle, "Finish report")

        let restored = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, _, _ in
            XCTFail("Finishing a saved report should never dispatch another search.")
            return self.report
        })
        try restored.resumeResearch(id)
        try await waitUntil { !restored.isResearching }
        XCTAssertEqual(message(id, in: restored)?.research?.phase, .completed)
        XCTAssertEqual(message(id, in: restored)?.sources, report.sources)
    }

    func testInvalidEvidenceCannotOfferFinishReportAfterTimeout() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let invalidReports = [
            ResearchJob.Report(text: report.text, sources: []),
            ResearchJob.Report(text: report.text, sources: report.sources, stopReason: "max_tokens")
        ]
        var nextReport = 0
        let store = ChatConversationStore(userID: "alice", defaults: defaults, researchRunner: { _, _, stage, evidence in
            stage(.searching)
            evidence(invalidReports[nextReport])
            nextReport += 1
            throw URLError(.timedOut)
        })
        for expectedRequests in 1...invalidReports.count {
            let id = try store.startResearch("Compare transit systems", selectConversation: true)
            try await waitUntil { !store.isResearching }
            XCTAssertEqual(nextReport, expectedRequests)
            XCTAssertEqual(message(id, in: store)?.research?.phase, .interrupted)
            XCTAssertEqual(message(id, in: store)?.research?.resumeTitle, "Search again")
            let evidenceKey = ChatConversationStore.storageKey(for: "alice") + ".research." + id.uuidString
            XCTAssertNil(defaults.data(forKey: evidenceKey))
        }
    }

    private func testDefaults() throws -> (UserDefaults, String) {
        let name = "BibblesResearchTests.\(UUID())"
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    private func message(_ id: UUID, in store: ChatConversationStore) -> ChatMessage? {
        store.conversations.lazy.flatMap(\.messages).first { $0.id == id }
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !predicate() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for research state")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

@MainActor private final class PausedResearchChat: ChatReplyProviding {
    var waiting: CheckedContinuation<ChatReply, Error>?

    func reply(to conversation: ChatConversation, prompt: String,
               onDelta: @escaping (String) -> Void) async throws -> ChatReply {
        try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func finish() {
        waiting?.resume(returning: ChatReply(text: "A foreground answer", sources: [], model: "test"))
        waiting = nil
    }
}

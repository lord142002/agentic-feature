import XCTest
@testable import BibblesApp

final class TaskHistoryTests: XCTestCase {
    private func conversation(_ pairs: [(String, String, Date)]) -> ChatConversation {
        var conversation = ChatConversation(title: pairs.first?.0 ?? "Chat")
        for (question, answer, date) in pairs {
            conversation.messages.append(ChatMessage(role: .user, text: question, createdAt: date))
            conversation.messages.append(ChatMessage(role: .assistant, text: answer, createdAt: date))
        }
        return conversation
    }

    func testItemsListEveryFinishedTaskNewestFirst() {
        let now = Date()
        let first = conversation([("who is akbar", "A Mughal emperor.", now.addingTimeInterval(-3_600)),
                                  ("open safari", "Opened Safari.", now.addingTimeInterval(-60))])
        let second = conversation([("fix this code", "Fixed 2 errors.", now.addingTimeInterval(-600))])
        let items = TaskHistory.items(from: [first, second])
        XCTAssertEqual(items.map(\.question), ["open safari", "fix this code", "who is akbar"])
        XCTAssertEqual(items.first?.conversationID, first.id)
    }

    func testActiveCommandShowsCurrentStepAndKeepsEarlierResults() throws {
        var chat = conversation([("open Safari and add a reminder",
                                  "Opened Safari.\nStep 2 of 2 · Waiting for approval", Date())])
        chat.messages[1].activeCommand = true
        let item = try XCTUnwrap(TaskHistory.items(from: [chat]).first)
        XCTAssertEqual(item.action, .stopCommand(chat.messages[1].id))
        XCTAssertTrue(item.isActive)
        XCTAssertEqual(item.kind, .action)
        XCTAssertEqual(item.answerPreview, "Step 2 of 2 · Waiting for approval")
        XCTAssertTrue(item.answer.contains("Opened Safari."))
    }

    func testBackgroundResearchRemainsVisibleAfterNewChats() throws {
        let now = Date()
        let newer = (0..<81).map { _ in conversation([("What is Bibbles?", "A Mac agent.", now)]) }
        var research = conversation([("Compare file formats", "Looking for sources…", now.addingTimeInterval(-60))])
        research.messages[1].research = ResearchCheckpoint(goal: "Compare file formats", phase: .searching)
        let item = try XCTUnwrap(TaskHistory.items(from: newer + [research], limit: 1).first)
        XCTAssertEqual(item.kind, .research)
        XCTAssertEqual(item.conversationID, research.id)
        XCTAssertEqual(item.action, .stopResearch(research.messages[1].id))
        XCTAssertTrue(item.isActive)
    }

    func testInterruptedResearchOffersAnExplicitNewSearch() throws {
        var research = conversation([("Compare file formats", "Search was interrupted.", Date())])
        research.messages[1].research = ResearchCheckpoint(goal: "Compare file formats", phase: .interrupted)
        let item = try XCTUnwrap(TaskHistory.items(from: [research]).first)
        XCTAssertEqual(item.kind, .research)
        XCTAssertEqual(item.action, .resumeResearch(research.messages[1].id, title: "Search again"))
        XCTAssertFalse(item.isActive)
    }

    func testCompletedResearchShowsItsSourceCount() throws {
        var research = conversation([("Compare file formats", "Here are the tradeoffs.", Date())])
        research.messages[1].research = ResearchCheckpoint(goal: "Compare file formats", phase: .completed)
        research.messages[1].sources = [
            WebSearchSource(title: "Format standards", url: try XCTUnwrap(URL(string: "https://example.org/formats")))
        ]
        let item = try XCTUnwrap(TaskHistory.items(from: [research]).first)
        XCTAssertEqual(item.kind, .research)
        XCTAssertEqual(item.sourceCount, 1)
        XCTAssertNil(item.action)
    }

    func testUnansweredQuestionsAreLeftOut() {
        var chat = ChatConversation()
        chat.messages.append(ChatMessage(role: .user, text: "still thinking"))
        chat.messages.append(ChatMessage(role: .assistant, text: "  "))
        chat.messages.append(ChatMessage(role: .user, text: "no reply yet"))
        XCTAssertTrue(TaskHistory.items(from: [chat]).isEmpty)
    }

    func testKindsMatchWhatBibblesDid() {
        XCTAssertEqual(TaskHistory.kind(question: "fix this code", hasSources: false), .fix)
        XCTAssertEqual(TaskHistory.kind(question: "write a leave mail to my manager", hasSources: false), .write)
        XCTAssertEqual(TaskHistory.kind(question: "open safari", hasSources: false), .action)
        XCTAssertEqual(TaskHistory.kind(question: "where is the compose button on my screen", hasSources: false), .screen)
        XCTAssertEqual(TaskHistory.kind(question: "who won the match", hasSources: true), .search)
        XCTAssertEqual(TaskHistory.kind(question: "what is photosynthesis", hasSources: false), .ask)
    }

    func testTimeLabels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 14))!
        XCTAssertEqual(TaskHistory.timeLabel(for: now.addingTimeInterval(-86_400), now: now, calendar: calendar), "Yesterday")
        let old = calendar.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 9))!
        XCTAssertTrue(TaskHistory.timeLabel(for: old, now: now, calendar: calendar).contains("2026"))
        XCTAssertFalse(TaskHistory.timeLabel(for: now.addingTimeInterval(-600), now: now, calendar: calendar).isEmpty)
    }

    func testPreviewIsOneCleanLine() {
        XCTAssertEqual(TaskHistory.preview("**Done.**\n\nOpened `Safari`"), "Done. Opened Safari")
    }
}

final class TaskFollowUpTests: XCTestCase {
    func testNewTasksAreNotFollowUps() {
        XCTAssertFalse(TaskHistory.isFollowUp("Seeing on my screen"))
        XCTAssertFalse(TaskHistory.isFollowUp("Find the immediate resistance and support of this chart"))
        XCTAssertFalse(TaskHistory.isFollowUp("where is the compose button"))
    }

    func testFollowUpsContinueTheTask() {
        XCTAssertTrue(TaskHistory.isFollowUp("and the other one?"))
        XCTAssertTrue(TaskHistory.isFollowUp("explain more"))
        XCTAssertTrue(TaskHistory.isFollowUp("Make it shorter"))
        XCTAssertTrue(TaskHistory.isFollowUp("aur batao"))
    }
}

final class UsageMeterTests: XCTestCase {
    func testCountsPerMonthAndResets() {
        let defaults = UserDefaults(suiteName: "UsageMeterTests-\(UUID().uuidString)")!
        let meter = UsageMeter(defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let october = calendar.date(from: DateComponents(year: 2026, month: 10, day: 5))!
        let november = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        meter.recordAsk(at: october)
        meter.recordAsk(at: october)
        meter.recordDeepTask(at: october)
        XCTAssertEqual(meter.asks(in: october), 2)
        XCTAssertEqual(meter.deepTasks(in: october), 1)
        XCTAssertEqual(meter.asks(in: november), 0)
        XCTAssertEqual(UsageMeter.resetDate(after: october, calendar: calendar),
                       calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
    }
}

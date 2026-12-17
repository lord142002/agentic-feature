import XCTest
@testable import BibblesApp

final class CollaboratorTaskFollowUpTests: XCTestCase {
    private let mail = "send a mail to myself saying hello"

    func testDoingItAgainIsTheLastTask() {
        for text in ["can u do this again", "do it again", "again", "send it again", "phir se karo", "repeat",
                     "can you do it one more time please"] {
            XCTAssertEqual(TaskFollowUp.request(for: text, lastTask: mail), mail, text)
        }
    }

    func testAChangeIsKept() {
        let request = TaskFollowUp.request(for: "same for John", lastTask: mail)
        XCTAssertEqual(request, mail + " (do it again, with this change: same for John)")
    }

    func testNewRequestsAndQuestionsAreLeftAlone() {
        for text in ["open safari again", "close it again", "explain that again", "say it again",
                     "what is the weather", "now post it on instagram"] {
            XCTAssertNil(TaskFollowUp.request(for: text, lastTask: mail), text)
        }
        XCTAssertNil(TaskFollowUp.request(for: "do it again", lastTask: nil))
    }

    func testTheLastTaskComesFromTheChat() {
        let card = AgentTaskCard.fromSummary(question: mail, summary: "Sent “hello” to you in Gmail.")
        let messages = [ChatMessage(role: .user, text: "hi"), ChatMessage(role: .assistant, text: "Hello!"),
                        ChatMessage(role: .user, text: mail),
                        ChatMessage(role: .assistant, text: "Sent “hello” to you in Gmail.", agentCard: card),
                        ChatMessage(role: .user, text: "thanks"), ChatMessage(role: .assistant, text: "Any time.")]
        XCTAssertEqual(ChatConversationStore.lastTask(in: messages), mail)
        XCTAssertNil(ChatConversationStore.lastTask(in: Array(messages.prefix(2))))
        XCTAssertTrue(ChatConversationStore.taskNote(card).contains("really happened") || card.status != .done)
    }
}

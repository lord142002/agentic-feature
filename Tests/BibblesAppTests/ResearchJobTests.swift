import XCTest
@testable import BibblesApp

final class ResearchJobTests: XCTestCase {
    @MainActor
    func testResearchMakesOneOwnerBoundRequestAndStagesCandidate() async throws {
        let source = WebSearchSource(title: "Example", url: try XCTUnwrap(URL(string: "https://example.com/report")))
        let candidate = ResearchJob.Report(text: "  A sourced finding.  ", sources: [source], stopReason: "end_turn")
        var stages: [ResearchJob.Stage] = []
        var collected: [ResearchJob.Report] = []
        var requests = 0
        let report = try await ResearchJob.run(
            goal: "  Study public transport.  ",
            ownerID: "owner-a",
            onStage: { stages.append($0) },
            onEvidence: {
                XCTAssertEqual(stages.last, .checkingSources)
                collected.append($0)
            },
            search: { ownerID, messages, budget in
                requests += 1
                XCTAssertEqual(ownerID, "owner-a")
                XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
                XCTAssertEqual(messages.last?["content"], "Study public transport.")
                XCTAssertTrue(messages.first?["content"]?.contains("public web") ?? false)
                XCTAssertEqual(budget, 2_048)
                return ChatStreamResult(text: candidate.text, sources: candidate.sources, stopReason: candidate.stopReason)
            }
        )
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(stages, [.preparing, .searching, .checkingSources])
        XCTAssertEqual(collected, [candidate])
        let restored = try JSONDecoder().decode(ResearchJob.Report.self, from: JSONEncoder().encode(candidate))
        XCTAssertEqual(try ResearchJob.validate(restored), report)
        XCTAssertEqual(report.text, "A sourced finding.")
        XCTAssertEqual(report.sources, [source])
    }

    func testSourceLinksComeFromMetadataAndMustUseHTTPSWithoutCredentials() throws {
        let urls = try [
            "https://example.com/report",
            "https://example.com/report",
            "http://example.com/insecure",
            "https://user:password@example.com/credentials"
        ].map { try XCTUnwrap(URL(string: $0)) }
        let sources = urls.map { WebSearchSource(title: "  ", url: $0) }
        let text = "Research mentions https://invented.example/"

        let verified = try ResearchJob.validate(.init(text: text, sources: sources))
        XCTAssertEqual(verified.sources, [WebSearchSource(title: "example.com", url: urls[0])])
        XCTAssertThrowsError(try ResearchJob.validate(.init(text: text, sources: []))) { error in
            XCTAssertEqual(error as? ResearchJob.Failure, .noSources)
        }
        XCTAssertThrowsError(try ResearchJob.validate(.init(text: text, sources: sources, stopReason: "max_tokens"))) { error in
            XCTAssertEqual(error as? ResearchJob.Failure, .incompleteReport)
        }
    }

    @MainActor
    func testCancellationBeforeDispatchMakesNoRequest() async {
        let task = Task { @MainActor in
            try await ResearchJob.run(
                goal: "Study public transport.",
                ownerID: "owner-a",
                onStage: { stage in
                    if stage == .searching { withUnsafeCurrentTask { $0?.cancel() } }
                },
                onEvidence: { _ in XCTFail("Cancelled research cannot publish a candidate") },
                search: { _, _, _ in
                    XCTFail("Cancelled research cannot dispatch a request")
                    throw URLError(.cancelled)
                }
            )
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    @MainActor
    func testResearchDoesNotReplayAFailedRequest() async {
        var requests = 0
        do {
            _ = try await ResearchJob.run(
                goal: "Study public transport.",
                ownerID: "owner-a",
                onStage: { _ in },
                onEvidence: { _ in XCTFail("Failed search cannot publish a candidate") },
                search: { _, _, _ in
                    requests += 1
                    throw URLError(.timedOut)
                }
            )
            XCTFail("Expected transport error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(requests, 1)
    }
}

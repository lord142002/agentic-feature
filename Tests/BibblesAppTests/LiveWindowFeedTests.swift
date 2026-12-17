#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
@testable import BibblesApp

final class LiveWindowFeedTests: XCTestCase {
    func testOnlyNewestCompleteObservationSurvivesBurst() {
        var frames = LatestWindowFrame<Int>()
        XCTAssertNil(frames.read(since: 0, now: 0))
        for index in 1...1000 { frames.offer(index, at: Double(index)) }
        frames.offer(1, at: 900)
        frames.offer(2, at: .nan)
        frames.offer(3, at: .infinity)
        XCTAssertEqual(frames.read(since: 999, now: 1000.25), 1000)
    }

    func testRejectsPreActionExpiredAndFutureSamples() {
        var frames = LatestWindowFrame<String>()
        frames.offer("old", at: 10)
        XCTAssertNil(frames.read(since: 10.01, now: 10.02))
        XCTAssertNil(frames.read(since: 9, now: 10.251))
        XCTAssertNil(frames.read(since: 9, now: 9.99))
        frames.offer("fresh", at: 10.5)
        XCTAssertEqual(frames.read(since: 10.5, now: 10.51), "fresh")
    }

    @MainActor
    func testTeachCannotDispatchActionsEvenForExecutableText() {
        let entry = AgentTaskEntry()
        var taught: [String] = []
        var acted: [String] = []
        entry.onTeach = { taught.append($0) }
        entry.onTask = { acted.append($0) }
        entry.teaching = true
        entry.submit("Send")
        entry.submit("open Safari")
        XCTAssertEqual(taught, ["Send", "open Safari"])
        XCTAssertTrue(acted.isEmpty)
        entry.teaching = false
        entry.submit("open Safari")
        XCTAssertEqual(acted, ["open Safari"])
    }
}
#endif

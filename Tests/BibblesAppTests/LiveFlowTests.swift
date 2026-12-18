#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class LiveFlowTests: XCTestCase {
    // MARK: Task timing

    func testTaskMetricsSummarizeTurnsActionsAndTimes() {
        let start = Date(timeIntervalSince1970: 1000)
        var metrics = LiveTaskMetrics()
        XCTAssertTrue(metrics.isEmpty)
        metrics.heard(at: start)
        metrics.heard(at: start.addingTimeInterval(1)) // later words don't move the start
        metrics.modelTurn()
        metrics.tool("get_screen", started: start.addingTimeInterval(0.9), milliseconds: 40)
        metrics.modelTurn()
        metrics.tool("click", started: start.addingTimeInterval(1.84), milliseconds: 420)
        metrics.modelTurn()
        metrics.tool("act", started: start.addingTimeInterval(2.5), milliseconds: 900, steps: 3)
        metrics.modelTurn()
        XCTAssertEqual(metrics.summary(now: start.addingTimeInterval(5.2)),
                       "4 turns · 4 actions · 1 reads · 1.0 turns/action · first action 1840 ms · steps 40/420/900 ms · total 5200 ms")
        let fields = metrics.fields(now: start.addingTimeInterval(5.2))
        XCTAssertEqual(fields["firstActionMs"] as? Int, 1840)
        XCTAssertEqual(fields["totalMs"] as? Int, 5200)
        XCTAssertEqual(fields["actions"] as? Int, 4)
    }

    func testTaskWithoutActionsHasNoRatio() {
        var metrics = LiveTaskMetrics()
        metrics.modelTurn()
        XCTAssertEqual(metrics.summary(now: Date()), "1 turns · 0 actions")
    }
}
#endif

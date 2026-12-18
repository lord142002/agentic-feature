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

    // MARK: Control cache ids

    func testIdsStayStableWhileTheElementExists() {
        var ids = LiveControlIDs<String>()
        XCTAssertEqual(ids.assign(["reply", "send", "search"]), ["c1", "c2", "c3"])
        // A refresh that adds, drops and reorders controls keeps the ids of the ones still there.
        XCTAssertEqual(ids.assign(["search", "attach", "reply"]), ["c3", "c4", "c1"])
        XCTAssertEqual(ids.key(for: "c1"), "reply")
        XCTAssertEqual(ids.key(for: "c3"), "search")
    }

    func testStaleIdsNeverPointAtAnotherElement() {
        var ids = LiveControlIDs<String>()
        _ = ids.assign(["reply", "send"])
        _ = ids.assign(["reply"])
        XCTAssertNil(ids.key(for: "c2"), "a gone element's id is unknown, not reused")
        // A new element gets a fresh id, never the old one.
        XCTAssertEqual(ids.assign(["reply", "archive"]), ["c1", "c3"])
        XCTAssertNil(ids.key(for: "c2"))
    }

    func testAnotherAppStartsWithNoKnownIds() {
        var ids = LiveControlIDs<String>()
        _ = ids.assign(["reply", "send"])
        ids.reset()
        XCTAssertNil(ids.key(for: "c1"))
        XCTAssertEqual(ids.assign(["new"]), ["c3"], "ids from the other app are never handed out again")
    }

    func testRepeatedElementKeepsOneId() {
        var ids = LiveControlIDs<String>()
        XCTAssertEqual(ids.assign(["a", "a", "b"]), ["c1", "c1", "c2"])
    }

    func testScreenLinesAreShort() {
        XCTAssertEqual(LiveScreenLines.line(id: "c3", role: "AXButton", title: " Reply ", isOn: nil), "c3 button \"Reply\"")
        XCTAssertEqual(LiveScreenLines.line(id: "c4", role: "AXCheckBox", title: "Bold", isOn: true), "c4 toggle \"Bold\" on")
        XCTAssertEqual(LiveScreenLines.line(id: "c5", role: "AXSearchField", title: "", isOn: nil), "c5 textbox")
        XCTAssertNil(LiveScreenLines.listingKey(role: "AXButton", title: "  ", isText: false))
        XCTAssertEqual(LiveScreenLines.listingKey(role: "AXSearchField", title: "", isText: true), "textbox|")
    }
}
#endif

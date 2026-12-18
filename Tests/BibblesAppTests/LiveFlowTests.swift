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

    // MARK: What an action changed

    func testDeltaListsAppearedChangedAndGoneControls() {
        let before = LiveScreenState(app: "Notes", window: "Notes", focused: nil,
                                     lines: ["c1 button \"New Note\"", "c2 toggle \"Bold\" off", "c3 button \"Share\""])
        let after = LiveScreenState(app: "Notes", window: "Notes", focused: "c4 textbox \"Title\"", popups: ["sheet \"Share\""],
                                    lines: ["c1 button \"New Note\"", "c2 toggle \"Bold\" on", "c4 textbox \"Title\""])
        let delta = LiveScreenDelta.make(before: before, after: after)
        XCTAssertEqual(delta["appeared"] as? String, "c4 textbox \"Title\"")
        XCTAssertEqual(delta["changed"] as? String, "c2 toggle \"Bold\" on")
        XCTAssertEqual(delta["gone"] as? String, "c3")
        XCTAssertEqual(delta["focused"] as? String, "c4 textbox \"Title\"")
        XCTAssertEqual(delta["new_popups"] as? String, "sheet \"Share\"")
        XCTAssertNil(delta["app"])
        XCTAssertNil(delta["window"])
        XCTAssertNil(delta["changes"])
    }

    func testDeltaSaysWhenNothingVisibleChanged() {
        let state = LiveScreenState(app: "Notes", window: "Notes", focused: nil, lines: ["c1 button \"New Note\""])
        XCTAssertEqual(LiveScreenDelta.make(before: state, after: state)["changes"] as? String, "none visible")
    }

    func testDeltaInAnotherAppGivesTheShortScreen() {
        let before = LiveScreenState(app: "Finder", window: "Desktop", focused: nil, lines: ["c1 button \"Back\""])
        let lines = (1...25).map { "c\($0 + 10) button \"B\($0)\"" }
        let after = LiveScreenState(app: "Safari", window: "Start Page", focused: "c11 textbox", lines: lines)
        let delta = LiveScreenDelta.make(before: before, after: after)
        XCTAssertEqual(delta["app"] as? String, "Safari")
        XCTAssertEqual(delta["window"] as? String, "Start Page")
        let screen = delta["screen"] as? String ?? ""
        XCTAssertEqual(screen.split(separator: "\n").count, LiveScreenDelta.limit + 1)
        XCTAssertTrue(screen.hasSuffix("(+5 more: call get_screen for all)"))
        XCTAssertNil(delta["gone"])
    }

    func testDeltaCapsLongLists() {
        let before = LiveScreenState(app: "Safari", window: "w", focused: nil, lines: [])
        let after = LiveScreenState(app: "Safari", window: "w", focused: nil, lines: (1...30).map { "c\($0) link \"L\($0)\"" })
        let appeared = LiveScreenDelta.make(before: before, after: after)["appeared"] as? String ?? ""
        XCTAssertEqual(appeared.split(separator: "\n").count, 21)
    }

    func testSettleWaitsForQuietButNeverPastTheLimit() {
        let start = Date(timeIntervalSince1970: 0)
        // Always at least the quiet time after the action started.
        XCTAssertFalse(LiveSettle.isSettled(now: start.addingTimeInterval(0.1), started: start, lastChange: .distantPast))
        XCTAssertTrue(LiveSettle.isSettled(now: start.addingTimeInterval(0.16), started: start, lastChange: .distantPast))
        // Notifications keep it waiting...
        XCTAssertFalse(LiveSettle.isSettled(now: start.addingTimeInterval(0.5), started: start, lastChange: start.addingTimeInterval(0.4)))
        XCTAssertTrue(LiveSettle.isSettled(now: start.addingTimeInterval(0.56), started: start, lastChange: start.addingTimeInterval(0.4)))
        // ...but never more than a second.
        XCTAssertTrue(LiveSettle.isSettled(now: start.addingTimeInterval(1), started: start, lastChange: start.addingTimeInterval(0.99)))
    }
}
#endif

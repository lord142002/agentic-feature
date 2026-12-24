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
        // Sidebar and list rows are clickable too (System Settings' Wi-Fi).
        XCTAssertEqual(LiveScreenLines.line(id: "c6", role: "AXRow", title: "Wi-Fi · Menu Bar", isOn: nil), "c6 row \"Wi-Fi · Menu Bar\"")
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
        var focused = state
        focused.focused = "c1 button \"New Note\""
        XCTAssertNil(LiveScreenDelta.make(before: state, after: focused)["changes"], "a focus change is a change")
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

    // MARK: act batches

    func testBatchParsesListsAndJSONText() {
        let list: [Any] = [["tool": "click", "id": "c3"], ["tool": "type_text", "text": "budget"], ["tool": "press_keys", "keys": "return"]]
        XCTAssertEqual(LiveBatch.parse(list), .steps([
            LiveStep(tool: "click", args: ["id": "c3"]), LiveStep(tool: "type_text", args: ["text": "budget"]),
            LiveStep(tool: "press_keys", args: ["keys": "return"]),
        ]))
        XCTAssertEqual(LiveBatch.parse(#"[{"name":"scroll","direction":"down"}]"#), .steps([LiveStep(tool: "scroll", args: ["direction": "down"])]))
    }

    func testBatchRefusesUnknownToolsAndLongLists() {
        guard case .invalid = LiveBatch.parse([["tool": "open_app", "name": "Notes"]]) else { return XCTFail("open_app isn't a batch step") }
        guard case .invalid = LiveBatch.parse(Array(repeating: ["tool": "scroll"], count: 9)) else { return XCTFail("9 steps") }
        guard case .invalid = LiveBatch.parse([Any]()) else { return XCTFail("empty") }
    }

    func testBatchLeavesOutFieldsThatDoNothing() {
        let youtube = [LiveStep(tool: "type_text", args: ["text": "youtube.com"]), LiveStep(tool: "press_keys", args: ["keys": "return"])]
        XCTAssertEqual(LiveBatch.parse(#"[{"tool":"type_text","id":null,"text":"youtube.com","keys":null},{"tool":"press_keys","text":"","keys":"return"}]"#),
                       .steps(youtube))
        XCTAssertEqual(LiveBatch.parse(#"[{"type":"type_text","text":"youtube.com","description":"address"},{"action":"press_keys","keys":"return"}]"#),
                       .steps(youtube))
        XCTAssertEqual(LiveBatch.parse(#"[{"name":"Search box","tool":"click","id":"c3"}]"#), .steps([LiveStep(tool: "click", args: ["id": "c3"])]))
    }

    func testBatchSaysWhatToFix() {
        XCTAssertEqual(LiveBatch.parse(#"[{"tool":"click","id":"c3","text":"Search"}]"#),
                       .invalid(#"Step 1 (click): it takes only "id"; "text" goes in its own action."#))
        XCTAssertEqual(LiveBatch.parse(#"[{"tool":"type_text","text":"ok"},{"tool":"click","id":"Search"}]"#),
                       .invalid(#"Step 2 (click): "id" must be a control id from the list, like c12."#))
        XCTAssertEqual(LiveBatch.parse(#"[{"id":"c3"}]"#), .invalid(#"Step 1: give "tool": click, type_text, press_keys or scroll."#))
        XCTAssertEqual(LiveBatch.check("scroll", [:]).problem, #"give "direction"."#)
        XCTAssertEqual(LiveBatch.check("press_keys", ["keys": "cmd+t", "description": "new tab"]).args, ["keys": "cmd+t"])
    }

    func testRefusedBatchLogsFieldNamesOnly() {
        let raw = #"[{"tool":"click","id":"c3","Mumbai to Delhi":"x"},{"type":"type_text","text":"secret"}]"#
        XCTAssertEqual(LiveBatch.fieldNames(raw), "id,other,text,tool,type")
        XCTAssertEqual(LiveBatch.fieldNames(nil), "none")
    }

    private func steps(_ tools: [String]) -> [LiveStep] { tools.map { LiveStep(tool: $0, args: [:]) } }

    func testBatchRunsEveryStepInOrder() async {
        var ran: [String] = []
        let report = await LiveBatch.run(steps(["click", "type_text", "press_keys"]), isStopped: { false }, gate: { _ in .go }) { step in
            ran.append(step.tool)
            return ["ok": "done"]
        }
        XCTAssertEqual(ran, ["click", "type_text", "press_keys"])
        XCTAssertEqual((report["steps"] as? [[String: Any]])?.count, 3)
        XCTAssertNil(report["stopped_at"])
    }

    func testBatchStopsAtTheFirstFailure() async {
        var ran: [String] = []
        let report = await LiveBatch.run(steps(["click", "type_text", "press_keys"]), isStopped: { false }, gate: { _ in .go }) { step in
            ran.append(step.tool)
            return step.tool == "type_text" ? ["error": "no text box"] : ["ok": "done"]
        }
        XCTAssertEqual(ran, ["click", "type_text"])
        XCTAssertEqual(report["stopped_at"] as? Int, 2)
        XCTAssertEqual(report["reason"] as? String, "Step 2 failed: no text box")
    }

    func testBatchStopsBeforeAStepThatNeedsConfirmation() async {
        var ran: [String] = []
        let report = await LiveBatch.run(steps(["type_text", "click", "scroll"]), isStopped: { false },
                                         gate: { $0.tool == "click" ? .needsConfirmation("Send") : .go }) { step in
            ran.append(step.tool)
            return ["ok": "done"]
        }
        XCTAssertEqual(ran, ["type_text"], "the confirmation step and everything after it wait")
        XCTAssertEqual(report["stopped_at"] as? Int, 2)
        XCTAssertTrue((report["reason"] as? String ?? "").contains("needs the user's confirmation (Send)"))
    }

    func testBatchNeverPressesANeverPressControl() async {
        var ran: [String] = []
        let report = await LiveBatch.run(steps(["click"]), isStopped: { false }, gate: { _ in .neverPress("Delete Account") }) { step in
            ran.append(step.tool)
            return ["ok": "done"]
        }
        XCTAssertTrue(ran.isEmpty)
        XCTAssertEqual(report["stopped_at"] as? Int, 1)
    }

    func testBatchStopsWhenTheUserStopsLive() async {
        var ran = 0
        let report = await LiveBatch.run(steps(["click", "click", "click"]), isStopped: { ran >= 1 }, gate: { _ in .go }) { _ in
            ran += 1
            return ["ok": "done"]
        }
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(report["reason"] as? String, "Stopped by the user.")
    }

    func testPasswordsCodesAndCaptchasAreForTheUser() {
        XCTAssertNotNil(LiveHandoff.reason(role: "AXTextField", subrole: "AXSecureTextField", label: "Password"))
        XCTAssertNotNil(LiveHandoff.reason(role: "AXTextField", subrole: nil, label: "Enter verification code"))
        XCTAssertNotNil(LiveHandoff.reason(role: "AXTextField", subrole: nil, label: "Type the CAPTCHA"))
        XCTAssertNil(LiveHandoff.reason(role: "AXTextField", subrole: nil, label: "Search"))
    }

    // MARK: The user takes over

    func testUserInputPausesUntilIdle() {
        let start = Date(timeIntervalSince1970: 100)
        var activity = LiveUserActivity()
        XCTAssertFalse(activity.mustPause(now: start))
        activity.input(at: start)
        XCTAssertTrue(activity.mustPause(now: start.addingTimeInterval(0.5)))
        XCTAssertFalse(activity.mayResume(now: start.addingTimeInterval(0.9)))
        XCTAssertTrue(activity.mayResume(now: start.addingTimeInterval(1.1)))
    }

    func testLiveOwnEventsDontPauseIt() {
        let start = Date(timeIntervalSince1970: 100)
        var activity = LiveUserActivity()
        activity.beginActing()
        activity.input(at: start) // Live's own click
        activity.endActing(at: start.addingTimeInterval(0.1))
        activity.input(at: start.addingTimeInterval(0.2)) // its click arriving late
        XCTAssertFalse(activity.mustPause(now: start.addingTimeInterval(0.3)))
        activity.input(at: start.addingTimeInterval(0.5)) // the user
        XCTAssertTrue(activity.mustPause(now: start.addingTimeInterval(0.6)))
    }

    // MARK: Screen frames

    func testQwenGetsFramesOnChangeWithAKeepAlive() {
        let start = Date(timeIntervalSince1970: 0)
        var pacer = LiveFramePacer.qwen
        XCTAssertEqual(pacer.decide(signature: "a", now: start, audioStarted: false), .skip, "no frame before audio")
        XCTAssertEqual(pacer.decide(signature: "a", now: start, audioStarted: true), .send(changed: true))
        // A still screen isn't re-sent every tick (it was every 2 s)...
        XCTAssertEqual(pacer.decide(signature: "a", now: start.addingTimeInterval(2), audioStarted: true), .skip)
        XCTAssertEqual(pacer.decide(signature: "a", now: start.addingTimeInterval(4.5), audioStarted: true), .skip)
        // ...only as a keep-alive after 5 s.
        XCTAssertEqual(pacer.decide(signature: "a", now: start.addingTimeInterval(5.1), audioStarted: true), .send(changed: false))
        // A change goes at once.
        XCTAssertEqual(pacer.decide(signature: "b", now: start.addingTimeInterval(5.6), audioStarted: true), .send(changed: true))
    }

    func testGeminiGetsFramesOnlyOnChange() {
        let start = Date(timeIntervalSince1970: 0)
        var pacer = LiveFramePacer.gemini
        XCTAssertEqual(pacer.decide(signature: "a", now: start, audioStarted: false), .send(changed: true))
        XCTAssertEqual(pacer.decide(signature: "a", now: start.addingTimeInterval(60), audioStarted: false), .skip)
        pacer.reset()
        XCTAssertEqual(pacer.decide(signature: "a", now: start.addingTimeInterval(61), audioStarted: false), .send(changed: true))
    }

    // MARK: Steps Bibbles does itself

    func testSuggestionMenuIsClosedBeforeReturnOutsideBrowsers() {
        XCTAssertTrue(LiveAutocomplete.dismissFirst(keys: "return", menuOpenedByTyping: true, menuStillOpen: true, app: "Mail"))
        XCTAssertFalse(LiveAutocomplete.dismissFirst(keys: "return", menuOpenedByTyping: true, menuStillOpen: true, app: "Safari"))
        XCTAssertFalse(LiveAutocomplete.dismissFirst(keys: "return", menuOpenedByTyping: false, menuStillOpen: true, app: "Mail"))
        XCTAssertFalse(LiveAutocomplete.dismissFirst(keys: "return", menuOpenedByTyping: true, menuStillOpen: false, app: "Mail"))
        XCTAssertFalse(LiveAutocomplete.dismissFirst(keys: "tab", menuOpenedByTyping: true, menuStillOpen: true, app: "Mail"))
    }

    // MARK: Opening the named app early

    func testEarlyAppNeedsAClearRequest() {
        let apps = ["Notion", "Notes", "Safari", "System Settings", "Mail"]
        XCTAssertEqual(LiveEarlyApp.named(in: "Open Notion and go to my", apps: apps), "Notion")
        XCTAssertEqual(LiveEarlyApp.named(in: "search for budget in Notion", apps: apps), "Notion")
        XCTAssertEqual(LiveEarlyApp.named(in: "open system settings and", apps: apps), "System Settings")
        XCTAssertEqual(LiveEarlyApp.named(in: "open the Notes app", apps: apps), "Notes")
        XCTAssertNil(LiveEarlyApp.named(in: "I took notes yesterday", apps: apps), "a word, not a request")
        XCTAssertNil(LiveEarlyApp.named(in: "don't open Safari", apps: apps))
        XCTAssertNil(LiveEarlyApp.named(in: "close Mail", apps: apps))
        XCTAssertNil(LiveEarlyApp.named(in: "Open No", apps: apps), "half a word isn't an app yet")
    }

    // MARK: Going round in circles

    func testLoopGuardStopsAfterThreeStepsThatChangeNothing() {
        var loop = LiveLoopGuard()
        XCTAssertNil(loop.record(changedScreen: false, failed: false))
        XCTAssertNil(loop.record(changedScreen: true, failed: true))
        XCTAssertNotNil(loop.record(changedScreen: false, failed: false))
        XCTAssertNotNil(loop.stopped, "later actions stay refused")
        loop.reset()
        XCTAssertNil(loop.stopped)
    }

    func testLoopGuardProgressResetsTheCount() {
        var loop = LiveLoopGuard()
        _ = loop.record(changedScreen: false, failed: false)
        _ = loop.record(changedScreen: false, failed: false)
        XCTAssertNil(loop.record(changedScreen: true, failed: false))
        XCTAssertNil(loop.record(changedScreen: false, failed: false))
    }

    func testLoopGuardCapsActionsPerTask() {
        var loop = LiveLoopGuard()
        XCTAssertNil(loop.record(changedScreen: true, failed: false, steps: 30))
        XCTAssertNil(loop.record(changedScreen: true, failed: false, steps: 9))
        XCTAssertNotNil(loop.record(changedScreen: true, failed: false))
    }

    // MARK: Settings pages

    func testSettingsPagesOpenByName() {
        XCTAssertEqual(LiveSettingsPage.url(for: "Wi-Fi")?.absoluteString, "x-apple.systempreferences:com.apple.wifi-settings-extension")
        XCTAssertEqual(LiveSettingsPage.url(for: "wifi settings")?.absoluteString, "x-apple.systempreferences:com.apple.wifi-settings-extension")
        XCTAssertEqual(LiveSettingsPage.url(for: "Desktop & Dock")?.absoluteString, "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
        XCTAssertNotNil(LiveSettingsPage.url(for: "Bluetooth"))
        XCTAssertNil(LiveSettingsPage.url(for: "Game Center"), "unknown pages go through the sidebar")
    }

    // MARK: Placing windows

    func testArrangePositionsFromSpokenWords() {
        XCTAssertEqual(LiveArrange.position("left half"), "left")
        XCTAssertEqual(LiveArrange.position("Right side of the screen"), "right")
        XCTAssertEqual(LiveArrange.position("top-left corner"), "top_left")
        XCTAssertEqual(LiveArrange.position("centre"), "center")
        XCTAssertEqual(LiveArrange.position("full screen"), "full")
        XCTAssertEqual(LiveArrange.position("left_third"), "left_third")
        XCTAssertNil(LiveArrange.position("somewhere nice"))
    }

    func testArrangeParsesEveryWindow() {
        let raw: [Any] = [["app": "System Settings", "position": "right half"], ["app": "Calculator", "position": "left"]]
        XCTAssertEqual(LiveArrange.parse(raw), .placements([("System Settings", "right"), ("Calculator", "left")]))
        guard case .invalid = LiveArrange.parse([["app": "Notes", "position": "upside down"]]) else { return XCTFail("bad position") }
        guard case .invalid = LiveArrange.parse([Any]()) else { return XCTFail("empty") }
    }

    // MARK: Moving files

    func testFileMoveNeedsWhichFilesAndWhere() {
        XCTAssertEqual(LiveFileMove.parse(["from": "Desktop", "kind": "image", "name_contains": "Screenshot", "to": "mohit"]),
                       .request(LiveFileMove(from: "desktop", kinds: ["image"], nameContains: "Screenshot", to: "mohit")))
        XCTAssertEqual(LiveFileMove.parse(["ext": ".png, jpg", "to": "Pictures"]),
                       .request(LiveFileMove(from: "desktop", extensions: ["png", "jpg"], to: "Pictures")))
        guard case .invalid = LiveFileMove.parse(["from": "desktop", "to": "mohit"]) else { return XCTFail("every file isn't a request") }
        guard case .invalid = LiveFileMove.parse(["kind": "image"]) else { return XCTFail("no destination") }
        guard case .invalid = LiveFileMove.parse(["from": "/System", "kind": "image", "to": "x"]) else { return XCTFail("only home folders") }
    }

    func testFileMoveQuestionListsTheFiles() {
        let names = (1...14).map { "Screenshot \($0).png" }
        let question = LiveFileMove.question(count: 14, folder: "mohit", newFolder: false, names: names)
        XCTAssertEqual(question.title, "Move 14 files to “mohit”?")
        XCTAssertTrue(question.detail.contains("• Screenshot 1.png"))
        XCTAssertTrue(question.detail.contains("…and 2 more"))
        XCTAssertTrue(question.detail.contains("undo"))
    }

    func testNewPageGivesTheWholeList() {
        var oldLines: [String] = []
        for number in 1...30 { oldLines.append("c\(number) link \"old \(number)\"") }
        var newLines: [String] = []
        for number in 100...160 { newLines.append("c\(number) text \"new \(number)\"") }
        let before = LiveScreenState(app: "Safari", window: "Google", lines: oldLines)
        let after = LiveScreenState(app: "Safari", window: "MakeMyTrip", lines: newLines)
        let delta = LiveScreenDelta.make(before: before, after: after)
        XCTAssertNotNil(delta["screen"])
        // A page opened from another app lists all of it (up to 130 lines), an app only 20.
        var page = after
        page.isPage = true
        var many: [String] = []
        for number in 1...50 { many.append("c\(number) text \"t\(number)\"") }
        page.lines = many
        let finder = LiveScreenState(app: "Finder", window: "Desktop", lines: [])
        XCTAssertFalse((LiveScreenDelta.make(before: finder, after: page)["screen"] as? String ?? "").contains("more"))
        page.isPage = false
        XCTAssertTrue((LiveScreenDelta.make(before: finder, after: page)["screen"] as? String ?? "").contains("+30 more"))
        XCTAssertNil(delta["appeared"])
        XCTAssertEqual(delta["window"] as? String, "MakeMyTrip")
        // A small change in the same window stays a delta.
        var small = before
        small.lines.append("c99 button \"Search\"")
        XCTAssertEqual(LiveScreenDelta.make(before: before, after: small)["appeared"] as? String, "c99 button \"Search\"")
        XCTAssertEqual(LiveScreenLines.line(id: "c4", role: "AXStaticText", title: "Rs 4,520", isOn: nil), "c4 text \"Rs 4,520\"")
    }

    func testToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 13, minute: 5))!
        XCTAssertEqual(LiveToday.line(date, calendar: calendar),
                       "Today is Friday, 18 December 2026. A date without a year is the next one from today. "
                       + "The time when this session started: 13:05 UTC+00:00.")
    }

    func testNoteAndContext() {
        XCTAssertEqual(LiveContext.note(title: " Flights ", text: "IndiGo 5,233\nAir India 6,010\n"), "Flights\nIndiGo 5,233\nAir India 6,010")
        XCTAssertEqual(LiveContext.note(title: nil, text: "Only text"), "Only text")
        XCTAssertNil(LiveContext.note(title: " ", text: nil))
        XCTAssertEqual(LiveContext.geminiCompression["triggerTokens"] as? Int, 32_000)
        XCTAssertEqual((LiveContext.geminiCompression["slidingWindow"] as? [String: Int])?["targetTokens"], 16_000)
    }

    func testMacToolDeclarations() {
        let tool: [String: Any] = ["name": "set_volume", "description": "Change the volume.",
                                   "input_schema": ["type": "object",
                                                    "properties": ["action": ["type": "string", "description": "set, up"],
                                                                   "level": ["type": "integer", "description": "0-100"]],
                                                    "required": ["action"]]]
        let gemini = LiveMacTools.declaration(tool, gemini: true)
        let parameters = gemini?["parameters"] as? [String: Any]
        XCTAssertEqual(parameters?["type"] as? String, "OBJECT")
        XCTAssertEqual(((parameters?["properties"] as? [String: Any])?["level"] as? [String: Any])?["type"] as? String, "INTEGER")
        XCTAssertEqual(parameters?["required"] as? [String], ["action"])
        XCTAssertEqual(gemini?["behavior"] as? String, "BLOCKING")
        let qwen = LiveMacTools.declaration(tool, gemini: false)
        XCTAssertEqual(qwen?["type"] as? String, "function")
        XCTAssertEqual(((qwen?["parameters"] as? [String: Any])?["properties"] as? [String: Any])?.count, 2)
        // Live's own open_app isn't replaced, and unknown tools aren't offered.
        XCTAssertNil(LiveMacTools.declaration(["name": "open_app", "input_schema": [:] as [String: Any]], gemini: true))
        XCTAssertNil(LiveMacTools.declaration(["name": "delete_everything", "input_schema": [:] as [String: Any]], gemini: true))
    }

    func testAgentStepsSpotsGoOnTheDisplay() {
        // The window is the right half of a 2000×1000 display that starts at x 1000 (a second screen).
        let display = CGRect(x: 1000, y: 0, width: 2000, height: 1000)
        let window = CGRect(x: 2000, y: 0, width: 1000, height: 1000)
        let ids: [String: CGPoint] = ["c40": CGPoint(x: 1500, y: 250)]
        let steps: [[String: Any]] = [
            ["action": "play", "notes": [["id": "c40", "ms": 300], ["key": "a", "ms": 300],
                                         ["points": [["x": 0, "y": 0], ["x": 1000, "y": 1000]], "ms": 200]]],
            ["action": "drag", "id": "c40", "to_x": 500, "to_y": 500],
            ["action": "save_screenshot", "folder": "Downloads"],
        ]
        guard case .success(let out) = LiveAgentSteps.toDisplay(steps, window: window, display: display, resolve: { ids[$0] }) else {
            return XCTFail("should convert")
        }
        let notes = out[0]["notes"] as? [[String: Any]] ?? []
        XCTAssertEqual(notes[0]["x"] as? Double, 250)
        XCTAssertEqual(notes[0]["y"] as? Double, 250)
        XCTAssertNil(notes[0]["id"])
        XCTAssertEqual(notes[1]["key"] as? String, "a")
        let points = notes[2]["points"] as? [[String: Any]] ?? []
        XCTAssertEqual(points[0]["x"] as? Double, 500)
        XCTAssertEqual(points[1]["x"] as? Double, 1000)
        XCTAssertEqual(points[1]["y"] as? Double, 1000)
        XCTAssertEqual(out[1]["x"] as? Double, 250)
        XCTAssertEqual(out[1]["to_x"] as? Double, 750)
        XCTAssertEqual(out[1]["to_y"] as? Double, 500)
        XCTAssertEqual(out[2]["folder"] as? String, "Downloads")
        guard case .failure(let gone) = LiveAgentSteps.toDisplay([["action": "click", "id": "c9"]], window: window, display: display,
                                                               resolve: { ids[$0] }) else { return XCTFail("gone id") }
        XCTAssertTrue(gone.message.contains("c9 is gone"))
        XCTAssertEqual(LiveAgentSteps.list("[{\"action\":\"wait\",\"ms\":500}]")?.first?["action"] as? String, "wait")
        XCTAssertEqual(LiveAgentSteps.list("{\"action\":\"wait\"}")?.count, 1)
        XCTAssertNil(LiveAgentSteps.list("not json"))
    }

    func testDrawingStrokes() {
        let raw = "[{\"points\":[[0,500],[1000,500]],\"color\":\"green\",\"label\":\"Support 98.20\"},"
            + "{\"points\":[{\"x\":100,\"y\":100},{\"x\":200,\"y\":1020}],\"color\":\"#FF0000\",\"width\":40,\"closed\":true}]"
        guard case .success(let strokes) = LiveDrawing.parse(raw) else { return XCTFail("should parse") }
        XCTAssertEqual(strokes.count, 2)
        XCTAssertEqual(strokes[0].color, 0x34C759)
        XCTAssertEqual(strokes[0].label, "Support 98.20")
        XCTAssertEqual(strokes[1].color, 0xFF0000)
        XCTAssertEqual(strokes[1].width, 12)
        XCTAssertEqual(strokes[1].points[1].y, 1000)
        XCTAssertTrue(strokes[1].closed)
        let window = CGRect(x: 200, y: 100, width: 800, height: 600)
        XCTAssertEqual(LiveDrawing.onScreen(strokes[0], window: window), [CGPoint(x: 200, y: 400), CGPoint(x: 1000, y: 400)])
        XCTAssertEqual(LiveDrawing.color("nonsense"), LiveDrawing.defaultColor)
        guard case .failure = LiveDrawing.parse("[{\"points\":[[1,2]]}]") else { return XCTFail("one point") }
        guard case .failure = LiveDrawing.parse("[{\"points\":[[1,2],[5000,3]]}]") else { return XCTFail("off the picture") }
        guard case .failure = LiveDrawing.parse("nope") else { return XCTFail("not json") }
    }

    func testReadyMadeShapesAreExactAndRoundOnAWideScreen() {
        let raw = #"[{"shape":"circle","x":500,"y":500,"r":100,"fill":"gold","glow":true,"label":"Sun"},"#
            + #"{"shape":"pentagon","x":500,"y":500,"r":100},{"shape":"star","x":500,"y":500,"r":80},"#
            + #"{"shape":"arrow","from":[100,100],"to":[400,100],"color":"red"},"#
            + #"{"shape":"circle","x":500,"y":500,"r":150,"color":"gray","width":1,"dashed":true},"#
            + #"{"shape":"text","x":500,"y":60,"text":"The Solar System","size":28}]"#
        guard case .success(let shapes) = LiveDrawing.parse(raw, aspect: 1.6) else { return XCTFail("should parse") }
        let circle = shapes[0].points
        let wide = (circle.map(\.x).max()! - circle.map(\.x).min()!) * 1.6
        let tall = circle.map(\.y).max()! - circle.map(\.y).min()!
        XCTAssertEqual(wide, tall, accuracy: 2, "round on a 16:10 screen")
        XCTAssertEqual(shapes[0].fill, LiveDrawing.colorNames["gold"])
        XCTAssertTrue(shapes[0].glow && shapes[0].closed)
        XCTAssertEqual(shapes[1].points.count, 5)
        XCTAssertEqual(shapes[1].points[0].y, 500 - 100 * 1.6, accuracy: 0.01, "a pentagon's first corner points up")
        XCTAssertEqual(shapes[2].points.count, 10)
        XCTAssertEqual(shapes[3].points.count, 5, "an arrow has its head")
        XCTAssertTrue(shapes[4].dashed)
        XCTAssertNil(shapes[4].fill)
        XCTAssertEqual(shapes[5].text, "The Solar System")
        XCTAssertEqual(shapes[5].textSize, 28)
        guard case .failure = LiveDrawing.parse(#"[{"shape":"circle"}]"#) else { return XCTFail("a circle needs its centre") }
        guard case .failure = LiveDrawing.parse(#"[{"shape":"blob","x":1,"y":1}]"#) else { return XCTFail("unknown shape") }
        XCTAssertEqual(LiveDrawingOverlay.stagger(count: 1), 0)
        XCTAssertEqual(LiveDrawingOverlay.stagger(count: 30), 0.2, accuracy: 0.001, "about 6 s for a whole diagram")
    }

    func testDesktopMode() {
        XCTAssertEqual(LiveDesktop.mode("exit_full_screen"), .exitFullScreen)
        XCTAssertEqual(LiveDesktop.mode("desktop"), .desktop)
        XCTAssertEqual(LiveDesktop.mode(nil), .desktop)
    }

    // MARK: Live calls

    func testScreenCallsRunOneAtATimeInArrivalOrder() {
        var queue = LiveCallQueue()
        XCTAssertTrue(queue.arrive("a", lane: .screen))
        XCTAssertFalse(queue.arrive("b", lane: .screen))
        XCTAssertFalse(queue.arrive("c", lane: .screen))
        // A simulated run: whatever starts, starts only once the one before it finished.
        var ran: [String] = []
        var current: String? = "a"
        while let id = current {
            XCTAssertEqual(queue.running[.screen], id, "only one screen call runs at a time")
            ran.append(id)
            current = queue.finished(id, lane: .screen)
        }
        XCTAssertEqual(ran, ["a", "b", "c"])
        XCTAssertFalse(queue.screenBusy)
    }

    func testOffScreenCallsDontWaitBehindAClick() {
        var queue = LiveCallQueue()
        XCTAssertEqual(LiveCallQueue.lane("move_files"), .offScreen)
        XCTAssertEqual(LiveCallQueue.lane("do_steps"), .screen)
        XCTAssertEqual(LiveCallQueue.lane("create_note"), .screen, "it shows the note in Notes")
        XCTAssertTrue(queue.arrive("click", lane: .screen))
        XCTAssertTrue(queue.arrive("volume", lane: .offScreen))
        XCTAssertFalse(queue.arrive("files", lane: .offScreen), "off-screen calls are one at a time among themselves")
        XCTAssertEqual(queue.finished("volume", lane: .offScreen), "files")
        XCTAssertEqual(queue.running[.screen], "click")
    }

    func testCancelledCallsNeverRun() {
        var queue = LiveCallQueue()
        XCTAssertTrue(queue.arrive("a", lane: .screen))
        XCTAssertFalse(queue.arrive("b", lane: .screen))
        XCTAssertFalse(queue.arrive("c", lane: .screen))
        XCTAssertEqual(queue.cancel("b"), .dropped)
        XCTAssertEqual(queue.cancel("a"), .running(.screen))
        XCTAssertEqual(queue.cancel("zzz"), .unknown)
        XCTAssertEqual(queue.finished("a", lane: .screen), "c", "b was cancelled while waiting: it never starts")
        XCTAssertNil(queue.finished("c", lane: .screen))
        XCTAssertTrue(queue.arrive("d", lane: .screen))
        XCTAssertFalse(queue.arrive("e", lane: .screen))
        XCTAssertEqual(queue.dropAll(), ["e"])
        XCTAssertNil(queue.finished("d", lane: .screen))
    }

    func testQwenResultsWaitForResponseDoneAndKeepCallOrder() {
        var results = LiveQwenResults()
        results.responseStarted()
        results.called("1")
        results.called("2")
        // Call 2 finished first, and both finished while the response still ran: nothing goes yet.
        XCTAssertEqual(results.result("2", output: "two"), [])
        XCTAssertEqual(results.result("1", output: "one"), [])
        XCTAssertEqual(results.pending, 2)
        XCTAssertEqual(results.responseDone(), [.init(id: "1", output: "one"), .init(id: "2", output: "two")])
        XCTAssertEqual(results.pending, 0)
    }

    func testQwenResultAfterResponseDoneGoesAtOnceButNotAheadOfAnEarlierCall() {
        var results = LiveQwenResults()
        results.responseStarted()
        results.called("1")
        results.called("2")
        XCTAssertEqual(results.responseDone(), [])
        XCTAssertEqual(results.result("2", output: "two"), [], "call 1 has no result yet")
        XCTAssertEqual(results.result("1", output: "one"), [.init(id: "1", output: "one"), .init(id: "2", output: "two")])
        results.called("3")
        XCTAssertEqual(results.drop("3"), [])
        XCTAssertEqual(results.result("3", output: "late"), [], "a cancelled call's result is never sent")
    }

    #if BIBBLES_WEBRTC && !BIBBLES_DISTRIBUTION
    @MainActor
    func testGeminiLiveOnVertexNamesThePublisherModelAndDropsBehavior() async throws {
        XCTAssertEqual(GeminiLiveAdapter.directURL(vertex: true).host, "aiplatform.googleapis.com")
        XCTAssertEqual(GeminiLiveAdapter.directURL(vertex: false).host, "generativelanguage.googleapis.com")
        for actsItself in [false, true] {
            let api = try XCTUnwrap(GeminiLiveAdapter.directSetup(share: true, actsItself: actsItself)["setup"] as? [String: Any])
            XCTAssertEqual(api["model"] as? String, "models/gemini-3.8-live")
            let vertex = try XCTUnwrap(GeminiLiveAdapter.directSetup(share: true, actsItself: actsItself, vertex: true)["setup"] as? [String: Any])
            XCTAssertEqual(vertex["model"] as? String, "publishers/google/models/gemini-3.8-live")
            let tools = try XCTUnwrap((vertex["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])
            XCTAssertFalse(tools.isEmpty)
            XCTAssertTrue(tools.allSatisfy { $0["behavior"] == nil && $0["name"] != nil })
            // Gemini Live 1 is the same setup with its own model code.
            let live1 = try XCTUnwrap(GeminiLiveAdapter.directSetup(share: true, actsItself: actsItself, vertex: true,
                                                                    model: GeminiLiveAdapter.live1Model)["setup"] as? [String: Any])
            XCTAssertEqual(live1["model"] as? String, "publishers/google/models/gemini-live-1")
        }
        XCTAssertEqual(LiveVoiceModel.geminiName("gemini-live-1"), "Gemini Live 1")
        XCTAssertEqual(LiveVoiceModel.geminiName("gemini-3.8-live"), "Gemini 3.8 Live")
        XCTAssertEqual(LiveVoiceModel.geminiName(LiveVoiceModel.duplexModel), "Gemini Live Duplex 1")
    }

    @MainActor
    func testDuplexOneStartsALiveInteractionWithJSONSchemaTools() async throws {
        XCTAssertEqual(GeminiLiveAdapter.duplexURL.absoluteString, "wss://generativelanguage.googleapis.com/v1beta/interactions/live")
        for actsItself in [false, true] {
            let create = GeminiLiveAdapter.duplexCreate(share: true, actsItself: actsItself)
            XCTAssertEqual(create["event_type"] as? String, "interaction.create")
            XCTAssertEqual(create["model"] as? String, "gemini-live-duplex-1")
            XCTAssertEqual(create["store"] as? Bool, false)
            XCTAssertTrue((create["system_instruction"] as? String)?.contains("Never say a task is done") == true)
            let tools = try XCTUnwrap(create["tools"] as? [[String: Any]])
            XCTAssertFalse(tools.isEmpty)
            for tool in tools {
                XCTAssertEqual(tool["type"] as? String, "function")
                XCTAssertNil(tool["behavior"])
                XCTAssertNotNil(tool["name"] as? String)
                let parameters = try XCTUnwrap(tool["parameters"] as? [String: Any])
                XCTAssertEqual(parameters["type"] as? String, "object")
            }
        }
        // Nested schemas too, and a property that is itself called "type".
        let schema = GeminiLiveAdapter.jsonSchemaTypes(["type": "OBJECT", "properties": [
            "type": ["type": "STRING"], "steps": ["type": "ARRAY", "items": ["type": "OBJECT"]]]]) as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        XCTAssertEqual(schema?["type"] as? String, "object")
        XCTAssertEqual((properties?["type"] as? [String: Any])?["type"] as? String, "string")
        XCTAssertEqual(((properties?["steps"] as? [String: Any])?["items"] as? [String: Any])?["type"] as? String, "object")
    }

    @MainActor
    func testLiveMakesTheAgentsStyledTable() async throws {
        // Live's fields come as text: rows as a JSON array, sources comma separated.
        let spec = try XCTUnwrap(ScreenTableSpec.live([
            "title": "Flights from Kochi to Delhi · 15 Jan 2027",
            "rows": #"[["Airline","Flight","Price (INR)"],["IndiGo","6E-6239","₹11,927"],["IndiGo","6E-475",11280]]"#,
            "subtitle": "MakeMyTrip flight search results", "sources": "MakeMyTrip, Google Flights"]))
        XCTAssertEqual(spec.title, "Flights from Kochi to Delhi · 15 Jan 2027")
        XCTAssertEqual(spec.rows, [["Airline", "Flight", "Price (INR)"], ["IndiGo", "6E-6239", "₹11,927"], ["IndiGo", "6E-475", "11280"]])
        XCTAssertEqual(spec.subtitle, "MakeMyTrip flight search results")
        XCTAssertEqual(spec.sources, ["MakeMyTrip", "Google Flights"])
        XCTAssertNil(spec.note)
        // CSV lines work too; no rows, no table.
        XCTAssertEqual(ScreenTableSpec.live(["title": "T", "rows": "A,B\n1,2"])?.rows, [["A", "B"], ["1", "2"]])
        XCTAssertNil(ScreenTableSpec.live(["title": "T", "rows": "  "]))
        // make_table is a Live tool that needs only a title and rows.
        let tool = try XCTUnwrap(LiveActions.declarations(gemini: true).first { $0["name"] as? String == "make_table" })
        XCTAssertEqual((tool["parameters"] as? [String: Any])?["required"] as? [String], ["title", "rows"])
        XCTAssertTrue(LiveActions.names.contains("make_table"))
        XCTAssertTrue(LiveActions.rules.contains("call make_table"))
    }

    func testDuplexOneCostIsSessionTimeAndThinking() throws {
        // 2 minutes of audio, 1 of them with video, 100k thinking tokens in and 10k out.
        let line = try XCTUnwrap(LiveCost.duplex(["total_audio_seconds": 120, "total_audio_video_seconds": 60,
                                                  "total_input_tokens": 100_000, "total_output_tokens": 10_000]))
        XCTAssertEqual(line.cost, 2 * 0.09 + 1 * 0.015 + 0.15 + 0.075, accuracy: 0.0001)
        XCTAssertNil(LiveCost.duplex([:]))
    }
    #endif
}
#endif

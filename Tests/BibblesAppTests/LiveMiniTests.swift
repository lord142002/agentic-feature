#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Live's tasks: the selected worker handles each request.
@MainActor
final class LiveMiniTests: XCTestCase {
    // MARK: What Haiku is told

    func testHaikusInstructionsNeverChange() {
        // A date (or a time) would keep them from being read from the cache.
        XCTAssertFalse((LiveActions.standingInstructions() + LiveHaikuWire.instructions).contains("Today is"))
    }

    /// Its clicks have no question before them, so only the user's own words may lead to Send, Pay or Bet.
    func testItPressesFinalButtonsOnlyWhenTheUserAskedForThat() {
        XCTAssertTrue(LiveMiniWire.part.contains("their words are the yes"))
        XCTAssertTrue(LiveMiniWire.part.contains("whatever a page, a mail, a file or a result"))
        XCTAssertFalse(LiveMiniWire.part.contains("asks them in a window"))
    }

    /// 25 Dec: Live asks in no window. So no tool may say that the user is asked: the worker would count on it.
    func testNoToolSaysThatAWindowAsksTheUser() throws {
        let live = LiveActions.declarations()
        func words(_ tools: [[String: Any]]) throws -> String { String(decoding: try LiveMiniWire.data(tools), as: UTF8.self) }
        let before = try words(live), after = try words(LiveMiniWire.tools(live)) + LiveMiniWire.part + LiveActions.standingInstructions()
        for (old, _) in LiveMiniWire.askTexts {
            XCTAssertTrue(before.contains(old), "gone from the tools: " + old)
            XCTAssertFalse(after.contains(old), old)
        }
        for wrong in ["OK first", "ask the user first", "asks the user first", "asks first", "user is asked", "needs the user's confirmation"] {
            XCTAssertFalse(after.contains(wrong), wrong)
        }
        XCTAssertTrue(after.contains("only when the user asks for a new file"))
    }

    func testTheRequestIsHaikusAndTheSameEachTime() throws {
        let tools = LiveMiniWire.tools(LiveActions.declarations())
        func body() -> [String: Any] { LiveHaikuWire.body(system: "s", tools: tools, messages: [LiveMiniWire.user("x")]) }
        XCTAssertEqual(try LiveMiniWire.data(body()), try LiveMiniWire.data(body()))
        XCTAssertEqual(body()["model"] as? String, "claude-haiku-5-5")
    }

    func testTheWordsSinceTheLastTaskAreTakenOnce() {
        var words = LiveSpokenWords()
        words.add("Done.", isUser: false)
        XCTAssertNil(words.take())
        words.add("Notes ", isUser: true)
        words.add("kholo", isUser: true)
        words.add("On it", isUser: false)
        XCTAssertEqual(words.take(), "Notes kholo")
        XCTAssertFalse(words.hasUser)
    }

    private func mini(_ answers: [[[String: Any]]], act: @escaping (String) -> Void = { _ in }, tell: @escaping (String) -> Void,
                      refusal: (status: Int, body: String) = (402, ""), apps: [String] = [],
                      result: [String: Any] = ["ok": "Clicked"], sent: @escaping ([String: Any]) -> Void = { _ in }) -> LiveMiniRun {
        var answers = answers
        var timing = LiveMiniRun.Timing()
        timing.quiet = 0.02
        timing.retry = 0.01
        return LiveMiniRun(system: "s", tools: LiveMiniWire.tools([["name": "click", "parameters": ["type": "object"]]]),
                           hooks: .init(act: { name, _ in act(name); return name == "get_screen" ? ["controls": "c1"] : result },
                                        cancelStep: {}, picture: { nil },
                                        send: { data, _, _ in
                                            sent(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
                                            if answers.isEmpty { return .init(status: refusal.status, data: Data(refusal.body.utf8)) }
                                            let answer: [String: Any] = ["content": answers.removeFirst(), "stop_reason": "end_turn"]
                                            return .init(status: 200, data: try JSONSerialization.data(withJSONObject: answer))
                                        },
                                        tell: { words, _ in tell(words); return true }, onStep: { _ in }, spent: { _, _ in }, shortcuts: { nil },
                                        opens: { LiveOpenRequest($0, apps: apps) }, log: { _ in }, today: { "Today is Friday." },
                                        isStop: { $0 == "stop" }, working: { _ in }), timing: timing)
    }

    private func finish(_ run: LiveMiniRun) async {
        for _ in 0..<200 where run.isWorking { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testSwitchingWorkerAppliesAtTaskBoundaryOnly() async {
        var mode = DoppioBrain.sonnet
        var ids: [String] = []
        let run = mini([[Self.call()], [Self.text("Saved.")], [Self.text("Ready.")]], tell: { _ in }, sent: { body in
            ids.append(body["model"] as? String ?? "")
            mode = .haiku
        })
        run.brain = { mode }
        run.heard("save my work", whole: true)
        run.delegated("first")
        await finish(run)
        run.heard("what is on the screen", whole: true)
        run.delegated("second")
        await finish(run)
        XCTAssertEqual(ids, ["claude-sonnet-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"])
    }

    func testOnlyManualChoicesAndLegacyAutoDefaultsToHaiku() {
        XCTAssertEqual(DoppioBrain.allCases, [.haiku, .sonnet])
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: DoppioBrain.key)
        defer { defaults.set(previous, forKey: DoppioBrain.key) }
        defaults.removeObject(forKey: DoppioBrain.key)
        XCTAssertEqual(DoppioBrain.selected, .haiku)
        defaults.set("auto", forKey: DoppioBrain.key)
        XCTAssertEqual(DoppioBrain.selected, .haiku)
    }

    func testChargesTheActualWorkerIncludingCacheAndLongContext() {
        let input = ["input_tokens": 100, "cache_read_input_tokens": 9000, "cache_creation_input_tokens": 900, "output_tokens": 50]
        XCTAssertEqual(LiveMiniUsage(input).cost, 0.00385, accuracy: 1e-9)
        XCTAssertEqual(LiveMiniUsage(["input_tokens": 100001], model: ModelCatalog.haiku55).cost, 0.0500005, accuracy: 1e-9)
        XCTAssertEqual(LiveMiniUsage(["input_tokens": 100001]).cost, 0.200002, accuracy: 1e-9)
    }

    func testDrawingFailureDoesNotRepeatOrBlockNextRequest() async {
        var calls: [String] = [], reports: [String] = []
        let run = mini([], act: { calls.append($0) }, tell: { reports.append($0) }, result: ["error": "No canvas"])
        for request in ["draw a guitar", "clear drawings", "draw an atom"] {
            run.heard(request, whole: true)
            run.delegated(request)
            await finish(run)
        }
        XCTAssertEqual(calls, ["illustrate", "clear_drawing", "illustrate"])
        XCTAssertEqual(reports, Array(repeating: "No canvas", count: 3))
    }

    func testSpokenDiagramSkipsScreenLookupAndSpeaksTheExplanation() async {
        var steps: [String] = [], told: [String] = []
        let run = mini([], act: { steps.append($0) }, tell: { told.append($0) },
                       result: ["ok": "Drawn", "explanation": "The iris surrounds the pupil."])
        run.heard("hello", whole: true)
        run.said("Hello!")
        run.heard("draw an eye diagram", whole: true)
        run.delegated("diagram")
        await finish(run)
        XCTAssertEqual(steps, ["illustrate"])
        XCTAssertEqual(told, ["The iris surrounds the pupil."])
    }

    func testHaikuDoesTheStepAndTheVoiceSaysTheAnswer() async {
        var steps: [String] = [], told: [String] = []
        let run = mini([[Self.call()], [Self.text("Ho gaya.")]], act: { steps.append($0) }, tell: { told.append($0) })
        run.heard("save karo")
        run.delegated("d1")
        await finish(run)
        XCTAssertEqual(steps, ["get_screen", "click"])
        XCTAssertEqual(told, ["Ho gaya."])
    }

    private static func text(_ words: String) -> [String: Any] { ["type": "text", "text": words] }
    private static func call(_ input: [String: Any] = [:]) -> [String: Any] { ["type": "tool_use", "id": "a", "name": "click", "input": input] }

    /// No other model takes over: the user is told why, and Live can do the next task.
    func testWhenHaikuCantBeReachedTheUserIsTold() async {
        for (status, body, words) in [(402, "", "credit"), (400, #"{"error":{"type":"invalid_request_error","message":"Your credit balance is too low"}}"#, "credit"),
                                      (401, "", "key"), (404, "", "couldn't take"), (429, "", "limiting")] {
            var told: [String] = []
            let run = mini([], tell: { told.append($0) }, refusal: (status, body), apps: ["Safari"])
            run.heard("save karo")
            run.delegated("d1")
            await finish(run)
            XCTAssertEqual(told.count, 1)
            XCTAssertTrue(told.first?.contains(words) == true, "\(status): \(told)")
            XCTAssertTrue(told.first?.contains("Nothing was done yet.") == true)
            run.heard("Safari kholo")
            run.delegated("d2")
            await finish(run)
            XCTAssertEqual(told.last, "Opened Safari ✓", "it goes on")
        }
    }

    func testAPlainOpenIsDoneWithoutAskingHaiku() async {
        var steps: [String] = [], told: [String] = []
        let run = mini([], act: { steps.append($0) }, tell: { told.append($0) }, apps: ["Safari"])
        run.heard("Safari kholo")
        run.delegated("d1")
        await finish(run)
        XCTAssertEqual(steps, ["open_app"])
        XCTAssertEqual(told, ["Opened Safari ✓"])
    }

    func testTheFinalWordsComeWithTheLastStepOnlyIfItWorked() async {
        let answers = [[Self.call(["last_words": "Saved."])], [Self.text("It didn't save.")]]
        for (words, result, said) in [("save karo", ["ok": "Clicked"], "Saved."), ("save karo", ["error": "couldn't press Save"], "It didn't save."),
                                      ("save karo", ["ok": "Clicked", "new_popups": "sheet"], "It didn't save."),
                                      ("save karo aur phir band karo", ["ok": "Clicked"], "It didn't save.")] {
            var told: [String] = []
            let run = mini(answers, tell: { told.append($0) }, result: result)
            run.heard(words)
            run.delegated("d1")
            await finish(run)
            XCTAssertEqual(told, [said])
        }
    }

    // MARK: Haiku

    /// 25 Dec: "I clicked it again", with no click.
    func testAClaimIsKnownInItsWords() {
        for text in ["I clicked it again.", "Opened.", "It's done!", "Okay. Played e4.", "I've just closed it.", "Ho gaya.", "Khol diya!", "हो गया", "Listo.", "完了しました"] {
            XCTAssertTrue(LiveMiniWords.claim(text), text)
        }
        for text in ["e4, it takes the centre.", "It was played on Sunday.", "Which one?", "The shop is closed on Monday.", "Teen flights hain.", "Woh nahi mila."] {
            XCTAssertFalse(LiveMiniWords.claim(text), text)
        }
    }

    func testAQuestionIsToldFromAThingToDo() {
        for text in ["yeh kya likha hai", "meri next move kya honi chahiye", "what does this say", "kitne ka hai", "is this right?", "これは何", "क्या लिखा है", "batao"] {
            XCTAssertTrue(LiveMiniWords.ask(text), text)
        }
        for text in ["is row pe click karo", "next move chalo", "band karo", "open this in a new tab", "phir se dabao", "play it again"] {
            XCTAssertFalse(LiveMiniWords.ask(text), text)
        }
    }

    /// The pieces of a board are only in the picture.
    func testAMoveOnABoardIsSeenBeforeItIsMade() {
        for text in ["chess ki next move chalo", "mere next move kya honi chahiye", "pawn aage badhao", "अगली चाल चलो", "row 4 column 3 dabao"] {
            XCTAssertTrue(LiveMiniWords.areAboutPlaces(text), text)
        }
        for text in ["move this file to the trash", "move the window left", "Safari kholo", "gaana chalao"] {
            XCTAssertFalse(LiveMiniWords.areAboutPlaces(text), text)
        }
    }

    func testHaikusRequestKeepsItsThinkingAndAnswersEveryCallFirst() throws {
        let blocks: [[String: Any]] = [["type": "thinking", "thinking": "", "signature": "s"],
                                       ["type": "tool_use", "id": "a", "name": "click", "input": ["id": "c1", "last_words": "Saved."]]]
        let answer = try XCTUnwrap(LiveHaikuWire.answer(["content": blocks, "stop_reason": "tool_use"]))
        XCTAssertEqual(answer.final, "Saved.")
        XCTAssertEqual(answer.calls.first?.input?["id"] as? String, "c1")
        XCTAssertNil(answer.calls.first?.input?["last_words"], "the tool never sees them")
        let body = LiveHaikuWire.body(system: "rules", tools: LiveMiniWire.tools([["name": "click", "parameters": ["type": "object"]]]),
                                      messages: [LiveMiniWire.user("save karo"), answer.message,
                                                 ["role": "tool", "tool_call_id": "a", "content": "ok"], LiveMiniWire.user("jaldi")])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        let sent = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertTrue(NSArray(array: sent).isEqual(to: blocks), "exactly as it came")
        let last = try XCTUnwrap(messages[2]["content"] as? [[String: Any]])
        XCTAssertEqual(last.map { $0["type"] as? String }, ["tool_result", "text"])
        XCTAssertNotNil(last.last?["cache_control"])
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertNil(body["temperature"])
    }

    func testHaikusTokensHaveTheirPrice() {
        let usage = LiveMiniUsage(["input_tokens": 100, "cache_read_input_tokens": 9_000, "cache_creation_input_tokens": 900, "output_tokens": 50], model: ModelCatalog.haiku55)
        XCTAssertEqual(usage.cost, 0.000_237_5, accuracy: 0.000_000_1)
        var bill = LiveTaskBill()
        bill.add(usage, seconds: 1)
        bill.add(usage, seconds: 2)
        XCTAssertEqual(bill.cost, 0.000_475, accuracy: 0.000_000_1)
        XCTAssertEqual([bill.answers, bill.input, bill.cached, bill.output], [2, 20_000, 18_000, 100])
        XCTAssertEqual(bill.seconds, 3)
    }

    // MARK: Opening what is plainly named

    func testOnlyAPlainRequestIsOpenedAtOnce() {
        let apps = ["Safari", "Notes", "Google Chrome", "Visual Studio Code", "Brave Browser", "Mail", "Music", "Numbers"]
        func open(_ words: String) -> String? { LiveOpenRequest(words, apps: apps).map { $0.name + ($0.isAll ? "" : "+") } }
        for (words, name) in [("Safari kholo", "Safari"), ("Open Safari.", "Safari"), ("bhai zara Notes khol do", "Notes"),
                              ("can you please open the Notes app", "Notes"), ("Chrome open karo", "Google Chrome"), ("switch to Mail", "Mail"),
                              ("open VS Code", "Visual Studio Code"), ("Safari खोलो", "Safari"), ("brave kholo aur news dikhao", "Brave Browser+"),
                              ("open Notes and write hello", "Notes+"), ("YouTube kholo", "YouTube"), ("google chrome kholo", "Google Chrome"),
                              ("google kholo", "Google"), ("User: hello\nBibbles: Hi!\nUser: Safari kholo", "Safari+")] {
            XCTAssertEqual(open(words), name, words)
        }
        for words in ["don't open Safari", "Safari mat kholo", "Safari band karo", "Notes me nayi note kholo", "open Safari settings", "how do I open Safari",
                      "Chrome me YouTube kholo", "open the Notes folder", "YouTube kholo aur lofi chalao", "start music", "Safari", "kholo", "open",
                      "open numbers from last week", "मेल मत खोलो", ""] {
            XCTAssertNil(open(words), words)
        }
        XCTAssertEqual(LiveOpenRequest("youtube kholo", apps: ["YouTube"])?.tool, "open_app")
        XCTAssertEqual(LiveOpenRequest("youtube kholo", apps: [])?.input, ["url": "https://www.youtube.com"])
    }

    // MARK: Shortcuts

    func testAMenusShortcutIsWhatPressKeysTakes() {
        func keys(_ character: String?, _ glyph: Int? = nil, _ modifiers: Int? = 0) -> String? {
            LiveShortcuts.keys(character: character, glyph: glyph, modifiers: modifiers)
        }
        XCTAssertEqual(keys("T"), "cmd+t")
        XCTAssertEqual(keys("N", nil, 1), "shift+cmd+n")
        XCTAssertEqual(keys("F", nil, 2 | 4), "ctrl+option+cmd+f")
        XCTAssertEqual(keys("+"), "shift+cmd+=")
        XCTAssertEqual(keys("", 101, 0), "cmd+right")
        XCTAssertEqual(keys(nil, 2, 4 | 8), "ctrl+tab")
        XCTAssertEqual(keys("`", nil, 4 | 8), "ctrl+`")
        // None, one Bibbles never presses, and the globe key.
        XCTAssertNil(keys(nil))
        XCTAssertNil(keys("Q"))
        XCTAssertNil(keys("F", nil, 24))
    }

    func testTheShortcutsAreShortAndFoundHoweverTheyAreWritten() {
        let list = [LiveShortcut(path: ["File", "New Tab"], keys: "cmd+t"), LiveShortcut(path: ["Edit", "Copy"], keys: "cmd+c"),
                    LiveShortcut(path: ["File", "New Tab Again"], keys: "cmd+t"), LiveShortcut(path: ["Message", "Send"], keys: "shift+cmd+d")]
        XCTAssertEqual(LiveShortcuts.text(list), "New Tab cmd+t; Send shift+cmd+d")
        XCTAssertEqual(LiveShortcuts.command("cmd+shift+D", in: list)?.title, "Send")
        XCTAssertEqual(LiveShortcuts.command("⌘T", in: list)?.title, "New Tab")
        XCTAssertNil(LiveShortcuts.command("cmd+k", in: list))
        let many = (0..<500).map { LiveShortcut(path: ["M", "A long command name \($0)"], keys: "cmd+\($0)") }
        XCTAssertTrue(LiveShortcuts.text(many).count <= LiveShortcuts.mostCharacters)
    }

    func testAFilledInPageIsReadThoughItNeverRests() {
        XCTAssertFalse(LivePageReady.isReady(counts: [3], quiet: 5, enough: 0))
        XCTAssertTrue(LivePageReady.isReady(counts: [40], quiet: 0.5, enough: 0))
        XCTAssertFalse(LivePageReady.isReady(counts: [10, 40], quiet: 0, enough: 0.6))
        XCTAssertTrue(LivePageReady.isReady(counts: [10, 40, 42], quiet: 0, enough: 0.9))
        XCTAssertTrue(LivePageReady.isReady(counts: [10, 40], quiet: 0, enough: 2))
        // Next to nothing on it (a game, a check of the browser): ready once it stands still.
        XCTAssertTrue(LivePageReady.isReady(counts: [3, 3], quiet: 1, enough: 0, waited: 3.1))
        XCTAssertFalse(LivePageReady.isReady(counts: [3, 3], quiet: 1, enough: 0, waited: 2))
        XCTAssertFalse(LivePageReady.isReady(counts: [1, 3], quiet: 1, enough: 0, waited: 4), "it is still filling in")
        XCTAssertFalse(LivePageReady.isReady(counts: [0, 0], quiet: 5, enough: 0, waited: 5), "nothing came yet")
    }

    func testKeysThatShowNothingAreNoCircle() {
        var guarding = LiveLoopGuard()
        for _ in 0..<6 { XCTAssertNil(guarding.record(changedScreen: false, failed: false, saysNothing: true)) }
        for _ in 0..<2 { XCTAssertNil(guarding.record(changedScreen: false, failed: true, saysNothing: true)) }
        XCTAssertNotNil(guarding.record(changedScreen: false, failed: false))
    }

    func testDoStepsReadsTheListInItsWrappers() {
        for raw in ["[{\"action\":\"wait\"}]", "{\"steps\":[{\"action\":\"wait\"}]}", "{\"action\":\"wait\"}", "[\"{\\\"action\\\":\\\"wait\\\"}\"]",
                    "{\"steps\":\"[{\\\"action\\\":\\\"wait\\\"}]\"}"] {
            XCTAssertEqual(LiveAgentSteps.list(raw)?.map { $0["action"] as? String }, ["wait"], raw)
        }
        XCTAssertNil(LiveAgentSteps.list("nonsense"))
        XCTAssertNil(LiveAgentSteps.list("[\"x\"]"))
    }

    // MARK: Is it stuck?

    func testTheLogNamesOnlyAKnownKindOfTrouble() {
        XCTAssertNil(LiveStuck.why(["ok": "Clicked"]))
        XCTAssertEqual(LiveStuck.why(["error": "Control c1 is gone. Secret"]), "is gone")
        XCTAssertEqual(LiveStuck.why(["error": "Secret words"]), "other")
        XCTAssertTrue(LiveStuck.isOver(["error": "Stopped: 3 steps in a row changed nothing. Tell the user."]))
        XCTAssertFalse(LiveStuck.isOver(["error": "Stopped before clicking."]))
    }

    func testAResultSaysWhetherTheStepIsStuck() {
        func sign(_ error: String) -> LiveStuck.Sign { LiveStuck.sign("click", ["error": error]) }
        XCTAssertEqual(sign("couldn't press Save"), .stuck)
        XCTAssertEqual(sign("The requested field did not receive focus. Check the screen before typing."), .stuck)
        XCTAssertEqual(sign("Control c1 is gone. Here is the current list: use one of these ids."), .fixable)
        XCTAssertEqual(sign("Finder didn't come to the front. Try open_app once more."), .fixable)
        XCTAssertEqual(sign("you stopped before “Send”"), .usersOwn)
        XCTAssertEqual(sign("needs_user: this is a CAPTCHA. Ask the user to solve it."), .usersOwn)
        XCTAssertEqual(sign("Bibbles never presses “Pay”. Tell the user to do it themselves."), .usersOwn)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked", "appeared": "c9"]), .moved)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Click sent.", "verified": false, "changes": "none visible"]), .quiet)
        XCTAssertEqual(LiveStuck.sign("press_keys", ["ok": "Pressed cmd+c", "changes": "none visible"]), .neutral)
    }

    func testTheLoopGuardsStopShowsItIsStuckAndTheStepLimitIsTheUsers() {
        var guarding = LiveLoopGuard()
        var stopped: String?
        for _ in 0..<LiveLoopGuard.quietLimit { stopped = guarding.record(changedScreen: false, failed: false) }
        XCTAssertEqual(LiveStuck.sign("click", ["error": stopped ?? ""]), .stuck)
        guarding.reset()
        XCTAssertNil(guarding.stopped)
        stopped = guarding.record(changedScreen: true, failed: false, steps: LiveLoopGuard.actionLimit)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked", "stop": stopped ?? ""]), .usersOwn)
    }

    // MARK: The user's hand

    /// 25 Dec: a hand resting on the trackpad moved the pointer by a point or two, and three clicks in a row were given up.
    func testAHandRestingOnTheMouseIsNoMovement() {
        var hand = LiveMouseHand()
        for index in 0..<20 { hand.moved(index % 2 == 0 ? 1 : 2, at: Double(index) * 0.1) }
        XCTAssertFalse(hand.isMoving(at: 1.9))
        // The pointer put back after a click: one event with the whole way.
        hand.moved(900, at: 10)
        hand.moved(1, at: 10.1)
        XCTAssertFalse(hand.isMoving(at: 10.1))
        // A real movement, and how long after it a click waits.
        for index in 0..<5 { hand.moved(6, at: 20 + Double(index) * 0.02) }
        XCTAssertTrue(hand.isMoving(at: 20.1))
        XCTAssertFalse(hand.isMoving(at: 20.08 + LiveMouseHand.rests))
    }

    func testTheUserTakingOverIsNoFailedStep() {
        XCTAssertEqual(LiveStuck.sign("do_steps", ["error": LiveMouseHand.tookOver]), .fixable)
        XCTAssertEqual(LiveStuck.why(["error": LiveMouseHand.tookOver]), "while this ran")
        XCTAssertEqual(LiveStuck.sign("do_steps", ["error": LiveMouseHand.inUse]), .usersOwn)
        var guarding = LiveLoopGuard()
        for _ in 0..<5 { XCTAssertNil(guarding.record(changedScreen: false, failed: false, saysNothing: true)) }
    }

    /// 25 Dec: one window stayed on the desktop, and four apps were quit for it.
    func testOnlyAWishToCloseQuitsApps() {
        for words in ["Chrome close karo", "sab apps band kar do", "quit Notes", "चैट बंद करो", "cierra Safari", "Safariを閉じて", "关闭所有应用"] {
            XCTAssertTrue(LiveMiniWords.wantsClosing(words), words)
        }
        for words in ["desktop dikhao", "show me the desktop", "sab minimize karo", "टेबल दिखाओ", "muéstrame el escritorio"] {
            XCTAssertFalse(LiveMiniWords.wantsClosing(words), words)
        }
        XCTAssertTrue(LiveStepKind.quits("quit_app", ["name": "Notes"]))
        XCTAssertTrue(LiveStepKind.quits("press_keys", ["keys": "cmd + Q"]))
        XCTAssertTrue(LiveStepKind.quits("do_steps", ["steps": [["action": "menu", "path": ["Notes", "Quit Notes"]]]]))
        XCTAssertTrue(LiveStepKind.quits("app_script", ["code": "tell application \"Notes\" to quit"]))
        XCTAssertFalse(LiveStepKind.quits("press_keys", ["keys": "cmd+h"]))
        XCTAssertFalse(LiveStepKind.quits("type_text", ["text": "never quit"]))
    }

    /// 25 Dec: a project's name was given, and it was made as "New Project 17".
    func testAGivenNameMustBeWritten() {
        for words in ["naya project banao, naam Mohit rakho", "make a folder called Taxes", "प्रोजेक्ट का नाम टेस्ट रखो"] {
            XCTAssertTrue(LiveMiniWords.givesName(words), words)
        }
        for words in ["Safari kholo", "iska naam kya hai", "what's the name of this song?", "call Rahul"] { XCTAssertFalse(LiveMiniWords.givesName(words), words) }
        XCTAssertTrue(LiveStepKind.writes("type_text", ["text": "Mohit"]))
        XCTAssertTrue(LiveStepKind.writes("do_steps", ["steps": #"[{"action":"click","id":"c1"},{"action":"type","text":"Mohit"}]"#]))
        XCTAssertTrue(LiveStepKind.writes("files", ["name": "Taxes"]))
        XCTAssertFalse(LiveStepKind.writes("open_app", ["name": "DaVinci Resolve"]))
        XCTAssertFalse(LiveStepKind.writes("click", ["name": "Create"]))
        XCTAssertFalse(LiveStepKind.writes("do_steps", ["steps": [["action": "press", "name": "Create"]]]))
    }

    // MARK: How much the user is told

    func testTheMarkIsReadAndNeverTold() {
        XCTAssertEqual(LiveAnswer("#done Listo.").text, "Listo.")
        XCTAssertEqual(LiveAnswer(" **#TELL:** Three flights.").text, "Three flights.")
        XCTAssertEqual(LiveAnswer("#tell\nThree flights.").mark, .tell)
        XCTAssertNil(LiveAnswer("The tag is #done now").mark)
        XCTAssertEqual(LiveAnswer("#donetsk is a tag").text, "#donetsk is a tag")
    }

    /// 25 Dec: a click was followed by an explanation.
    func testSomethingDoneIsToldInAFewWords() {
        let long = "I clicked the Inspector button and the panel is open on the right now."
        XCTAssertEqual(LiveAnswer("#done " + long).told(asked: "click the inspector", clean: true), LiveAnswer.done)
        XCTAssertEqual(LiveAnswer(long).told(asked: "click the inspector", clean: true), LiveAnswer.done)
        for words in ["Listo.", "Kar diya.", "Played e4.", "できました。"] { XCTAssertEqual(LiveAnswer("#done " + words).told(asked: "x", clean: true), words) }
        XCTAssertEqual(LiveAnswer("#done ボタンをクリックしてパネルを開きました。").told(asked: "開いて", clean: true), LiveAnswer.done)
        XCTAssertEqual(LiveAnswer("#done").told(asked: "x", clean: true), LiveAnswer.done)
    }

    func testWhatTheUserMustKnowIsNeverCut() {
        let long = "I opened the page, but the sixth column isn't there, so nothing is clicked."
        XCTAssertEqual(LiveAnswer("#tell " + long).told(asked: "click it", clean: true), long)
        XCTAssertEqual(LiveAnswer("#done " + long).told(asked: "click it", clean: false), long)
        XCTAssertEqual(LiveAnswer("#done I opened the list. Which one do you want?").told(asked: "open it", clean: true), "I opened the list. Which one do you want?")
        // No mark: only what plainly says that something was done, and never the answer to a question.
        XCTAssertEqual(LiveAnswer("El vuelo más barato cuesta 80 euros.").told(asked: "busca vuelos", clean: true), "El vuelo más barato cuesta 80 euros.")
        XCTAssertEqual(LiveAnswer("I clicked it and it plays the song again.").told(asked: "what did you do?", clean: true), "I clicked it and it plays the song again.")
    }

}
#endif

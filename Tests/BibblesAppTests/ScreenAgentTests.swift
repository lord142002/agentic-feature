#if BIBBLES_DEVELOPER
import AppKit
import ApplicationServices
import XCTest
@testable import BibblesApp

/// No real app is touched: snapshots and fields are made up here.
final class ScreenAgentTests: XCTestCase {
    private let me: MyDetails = {
        var details = MyDetails()
        details.firstName = "Mohit"
        details.lastName = "Singh"
        details.email = "mohit@example.com"
        details.phone = "+91 98765 43210"
        details.city = "Delhi"
        details.country = "India"
        return details
    }()

    override func tearDown() {
        AgentSettings.screenTestOverride = nil
        AgentSettings.testOverride = nil
        MyDetailsStore.testOverride = nil
        super.tearDown()
    }

    private func field(_ id: Int, _ label: String, value: String = "") -> FormField {
        FormField(id: id, element: AXUIElementCreateApplication(getpid()), role: "AXTextField", label: label, value: value, hasCursor: false)
    }

    private func snapshot(fields: [FormField] = [], controls: [ScreenControl] = [],
                          menus: [(path: [String], enabled: Bool)] = []) -> ScreenSnapshot {
        ScreenSnapshot(appName: "Test", menus: menus, controls: controls, fields: fields)
    }

    // MARK: My details

    func testLabelsMatchDetailsInManyLanguages() {
        let cases: [(String, MyDetails.Key?)] = [
            ("Email address", .email), ("E-Mail", .email), ("Correo electrónico", .email), ("メールアドレス", .email),
            ("First name", .firstName), ("Vorname", .firstName), ("Prénom", .firstName),
            ("Last name", .lastName), ("Nachname", .lastName), ("Apellidos", .lastName),
            ("Full name", .fullName), ("Name", .fullName), ("お名前", .fullName), ("氏名", .fullName),
            ("Phone number", .phone), ("Mobile", .phone), ("Teléfono", .phone),
            ("ZIP code", .postalCode), ("PIN code", .postalCode), ("Postleitzahl", .postalCode),
            ("City", .city), ("Country", .country), ("Company name", .company), ("Street address", .street),
            ("Username", nil), ("Password", nil), ("Confirm password", nil), ("Card number", nil), ("CVV", nil),
            ("Name on card", nil), ("One-time code", nil), ("PIN", nil), ("Date of birth", nil), ("Passport number", nil)
        ]
        for (label, expected) in cases {
            XCTAssertEqual(MyDetailsMatcher.key(forLabel: label), expected, label)
        }
    }

    @MainActor
    func testDetailsFillIsPlannedOnTheMacWithoutAI() {
        let fields = [field(1, "First name"), field(2, "Last name"), field(3, "Email"), field(4, "Password"),
                      field(5, "Phone", value: "already typed"), field(6, "Username"), field(7, "Email confirmation")]
        let plan = ScreenPlanValidator.detailsPlan(fields: fields, details: me)
        XCTAssertEqual(plan.steps, [.fill(field: "First name", value: "{{firstName}}"), .fill(field: "Last name", value: "{{lastName}}"),
                                    .fill(field: "Email", value: "{{email}}")],
                       "no password, no username, fields that already have text are kept, each detail once")
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(fields: fields), request: "fill this with my details", details: me)
        XCTAssertEqual(preview.fills, 3)
        XCTAssertEqual(preview.lines.map(\.text), ["Type “Mohit” into “First name”", "Type “Singh” into “Last name”",
                                                  "Type “mohit@example.com” into “Email”"])
    }

    func testTheAIOnlySeesPlaceholdersNeverValues() {
        let described = snapshot(fields: [field(1, "Email", value: "secret@old.com")]).describe(details: me)
        XCTAssertFalse(described.contains("mohit@example.com"))
        XCTAssertFalse(described.contains("secret@old.com"), "field contents are never sent")
        XCTAssertFalse(described.contains("Mohit"))
        XCTAssertTrue(described.contains("{{email}}"))
        XCTAssertTrue(described.contains("[has text]"))
        XCTAssertFalse(ScreenAgentPrompt.system(replyLanguage: "").contains("mohit"))
    }

    func testOnlySavedDetailsOrSpokenWordsAreTyped() {
        let request = ToolGateText.fold("fill the form, my nickname is Mo")
        XCTAssertEqual(try ScreenPlanValidator.resolve("{{fullName}}", details: me, request: request).get(), "Mohit Singh")
        XCTAssertEqual(try ScreenPlanValidator.resolve("Mo", details: me, request: request).get(), "Mo")
        XCTAssertThrowsError(try ScreenPlanValidator.resolve("Invented Street 5", details: me, request: request).get())
        XCTAssertThrowsError(try ScreenPlanValidator.resolve("{{website}}", details: me, request: request).get(), "no website saved")
        XCTAssertThrowsError(try ScreenPlanValidator.resolve("{{password}}", details: me, request: request).get())
    }

    func testDetailsAreStoredOnlyInTheKeychainStoreAndTrimmedOnSave() {
        MyDetailsStore.testOverride = .some(nil)
        var typed = MyDetails()
        typed.set(.street, "12 Park Street ")
        typed.set(.fullName, "Mohit Singh")
        XCTAssertTrue(MyDetailsStore.save(typed))
        let loaded = MyDetailsStore.load()
        XCTAssertEqual(loaded.street, "12 Park Street")
        XCTAssertEqual(loaded.firstName, "Mohit")
        XCTAssertEqual(loaded.lastName, "Singh")
        var card = MyDetails()
        card.firstName = "Other"
        card.email = "card@example.com"
        let merged = loaded.merged(with: card)
        XCTAssertEqual(merged.firstName, "Mohit", "what you typed wins")
        XCTAssertEqual(merged.email, "card@example.com", "empty fields come from the Contacts card")
        let everything = UserDefaults.standard.dictionaryRepresentation().map { "\($0.value)" }.joined()
        XCTAssertFalse(everything.contains("12 Park Street"))
    }

    // MARK: Plans

    func testParsesScreenPlans() throws {
        let text = #"{"summary":"Export","steps":[{"action":"menu","path":["File","Export as PDF…"]},{"action":"press","target":"Save"},{"action":"fill","field":"Email","value":"{{email}}"},{"action":"toggle","target":"Remember me","on":false},{"action":"choose","target":"Country","option":"India"},{"action":"mac","tool":"set_dark_mode","input":{"mode":"on"}},{"action":"run","target":"rm"},{"action":"mac","tool":"lock_screen"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertTrue(parsed.isValid)
        XCTAssertEqual(parsed.plan?.steps.count, 6)
        XCTAssertEqual(parsed.dropped.map(\.index), [6, 7], "unknown actions and Mac tools outside the list are dropped")
        XCTAssertEqual(parsed.plan?.steps.last, .mac(AgentToolCall(name: "set_dark_mode", input: ["mode": .string("on")])))
        XCTAssertEqual(ScreenPlanParser.parse("```json\n" + text + "\n```").plan, parsed.plan)
        XCTAssertFalse(ScreenPlanParser.parse("sorry").isValid)
    }

    @MainActor
    func testExportAsPDFPlan() {
        let menus: [(path: [String], enabled: Bool)] = [(["File", "Export as PDF..."], true), (["File", "Print…"], true), (["Edit", "Delete"], true)]
        let plan = ScreenPlan(summary: "", steps: [.menu(["File", "Export as PDF…"]), .press("Save"), .menu(["Edit", "Delete"])])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(menus: menus), request: "click export and save it as a pdf", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Choose File ▸ Export as PDF...", "Press “Save”", "Choose Edit ▸ Delete (asks you first)"],
                       "“…” and “...” match; Save in the sheet the menu opens is allowed; Delete asks first")
        XCTAssertTrue(preview.dropped.isEmpty)
        XCTAssertFalse(preview.lines[0].undoable)
        XCTAssertTrue(preview.lines[2].asksFirst)
        XCTAssertTrue(preview.needsApproval)
    }

    @MainActor
    func testFinalButtonsAskFirstAndSomeAreNeverPressed() {
        let finals = ["Sign up", "Submit", "Send", "Pay now", "Buy", "Place order", "Registrieren", "Enviar", "S'inscrire", "送信"]
        let nevers = ["Empty Trash", "Delete Account", "Log Out", "Shut Down"]
        let controls = (finals + nevers).map { ScreenControl(role: "AXButton", title: $0, isOn: nil, options: []) }
        let plan = ScreenPlan(summary: "", steps: controls.map { .press($0.title) })
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(controls: controls), request: "sign me up", details: me)
        XCTAssertEqual(preview.actions.count, finals.count)
        XCTAssertTrue(preview.lines.allSatisfy(\.asksFirst), "every final action asks first")
        XCTAssertEqual(preview.dropped.count, nevers.count, "these are never pressed, even when asked")
        XCTAssertNil(ScreenSafety.blockedWord(in: "Save"))
        XCTAssertNil(ScreenSafety.blockedWord(in: "Export"))
        XCTAssertNil(ScreenSafety.blockedWord(in: "Next"))
        XCTAssertNotNil(ScreenSafety.neverWord(in: "Empty Trash"))
        XCTAssertNil(ScreenSafety.neverWord(in: "Send"))
        for bet in ["BET", "Place Bet", "Bet ₹45.00", "Cash Out 58.50 USDT", "बेट"] {
            XCTAssertNotNil(ScreenSafety.blockedWord(in: bet), bet)
            XCTAssertNil(ScreenSafety.neverWord(in: bet), bet)
        }
        for other in ["Bet Amount", "Alphabet", "Bets", "My Bets", "Stakeholders", "45"] { XCTAssertNil(ScreenSafety.blockedWord(in: other), other) }
    }

    // MARK: Clicks, typing, keys, music

    func testParsesActSteps() {
        let text = #"{"summary":"play","done":false,"steps":[{"action":"click","x":500,"y":250,"label":"Search"},{"action":"type","text":"hello"},{"action":"key","keys":"cmd+l"},{"action":"key","keys":"cmd+q"},{"action":"play","notes":[{"x":100,"y":900,"ms":300},{"key":"a","ms":50},{"x":2000,"y":1,"ms":300}]},{"action":"wait","ms":99999},{"action":"click","x":-5,"y":10}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.done, false)
        XCTAssertEqual(parsed.plan?.steps, [
            .click(x: 0.5, y: 0.25, label: "Search", final: false),
            .type("hello"),
            .key("cmd+l", final: false),
            .play([ScreenNote(x: 0.1, y: 0.9, ms: 300), ScreenNote(key: "a", ms: 50)]),
            .wait(5_000)
        ], "cmd+q is never pressed; points outside 0…1000 are dropped; times are clamped")
        XCTAssertEqual(parsed.dropped.map(\.index), [3, 6])
    }

    // MARK: Plan format (Gmail "not a step")

    func testSafeSlipsAreAcceptedAndSentencesExplained() {
        let text = #"{"summary":"reply","done":false,"steps":["Click Reply",{"type":"click","x":640,"y":980,"label":"Reply"},{"action":"tap","coordinate":[100,200]},{"action":"hotkey","key":"cmd+l"},{"action":"type_text","value":"Please block my account."},{"action":"open_url","url":"https://example.com"},{"x":1,"y":2},{"action":"fly"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [
            .click(x: 0.64, y: 0.98, label: "Reply", final: false),
            .click(x: 0.1, y: 0.2, label: "", final: false),
            .key("cmd+l", final: false),
            .type("Please block my account."),
            .mac(AgentToolCall(name: "open_website", input: ["url": .string("https://example.com")]))
        ])
        XCTAssertEqual(parsed.dropped.map(\.index), [0, 6, 7])
        XCTAssertTrue(parsed.dropped[0].reason.hasPrefix("the planner wrote a sentence, not a step"))
        XCTAssertTrue(parsed.dropped[1].reason.hasPrefix("a step without an action (it had: x, y)"))
        XCTAssertEqual(parsed.dropped[2].reason, "“fly” isn't something Bibbles can do")
    }

    func testOnlyPointerAndKeyStepsTakeControl() {
        XCTAssertTrue(ScreenAction.click(.zero, label: "OK", final: false).takesControl)
        XCTAssertTrue(ScreenAction.type("hello").takesControl)
        XCTAssertTrue(ScreenAction.key("return", final: false).takesControl)
        XCTAssertFalse(ScreenAction.draw(ScreenDrawing()).takesControl)
        XCTAssertFalse(ScreenAction.wait(300).takesControl)
        XCTAssertFalse(ScreenAction.remember("x").takesControl)
        XCTAssertFalse(ScreenAction.lookUp("weather").takesControl)
    }

    func testOpeningAnAppOrWebsiteIsNeverBlockedByAProtectedAppInFront() {
        // A task started over Terminal (protected: no clicks or keys there) can still open what it needs.
        XCTAssertTrue(LiveSecurity.restricted(bundleID: "com.apple.Terminal", name: "Terminal"))
        XCTAssertTrue(ScreenAction.mac(AgentToolCall(name: "open_website", input: ["url": .string("https://example.com")])).sendsNoInput)
        XCTAssertTrue(ScreenAction.mac(AgentToolCall(name: "open_app", input: ["name": .string("Microsoft Excel")])).sendsNoInput)
        XCTAssertTrue(ScreenAction.mailto(URL(string: "mailto:a@example.com")!).sendsNoInput)
        XCTAssertTrue(ScreenAction.draw(ScreenDrawing()).sendsNoInput)
        // Clicks, typing and keys still go to the app in front: still blocked there.
        XCTAssertFalse(ScreenAction.click(.zero, label: "OK", final: false).sendsNoInput)
        XCTAssertFalse(ScreenAction.type("hello").sendsNoInput)
        XCTAssertFalse(ScreenAction.key("return", final: false).sendsNoInput)
        // The planner is told to start somewhere else.
        XCTAssertTrue(ScreenQuickPlan.protectedAppNote("Terminal").contains("open_website"))
    }

    @MainActor
    func testClearingTheDrawingNeedsNoAI() async {
        for text in ["clear the drawing", "erase the drawing please", "Remove the drawings", "hatao drawing", "bibbles wipe the sketch"] {
            XCTAssertTrue(ScreenQuickPlan.isClearDrawing(text), text)
            guard let plan = ScreenQuickPlan.plan(for: text), case .draw(let json)? = plan.steps.first else { return XCTFail(text) }
            XCTAssertEqual(json, "")
            XCTAssertTrue(plan.done)
        }
        for text in ["draw a circle and remove the square", "delete the drawing.png file", "clear the cells in column B",
                     "draw the solar system"] {
            XCTAssertFalse(ScreenQuickPlan.isClearDrawing(text), text)
        }
    }

    func testTheAgentCanDrawAndTakeTheDrawingAway() {
        let plan = ScreenPlanParser.parse(#"{"summary":"Draw the solar system","done":true,"answer":"The Sun is in the middle…","steps":[{"action":"draw","shapes":[{"shape":"circle","x":500,"y":500,"r":40,"fill":"gold"}]},{"action":"clear_drawing"}]}"#).plan
        guard case .draw(let json)? = plan?.steps.first else { return XCTFail("a draw step") }
        XCTAssertTrue(json.contains("\"shape\":\"circle\""))
        XCTAssertEqual(plan?.steps.last, .draw(""))
        let strict = ScreenPlanParser.parse(#"{"summary":"s","done":true,"steps":[{"action":"draw","shapes_json":"[{\"shape\":\"pentagon\",\"x\":500,\"y\":500,\"r\":80}]"}]}"#).plan
        XCTAssertEqual(strict?.steps, [.draw(#"[{"shape":"pentagon","x":500,"y":500,"r":80}]"#)])
        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(prompt.contains("draws an illustration, a diagram or marks"))
    }

    func testStrictModeNullsAreIgnored() {
        let text = #"{"summary":"","done":true,"steps":[{"action":"click","x":500,"y":500,"label":null,"final":null,"path":null,"target":null,"field":null,"value":null,"on":null,"option":null,"tool":null,"input":null,"folder":null,"name":null,"to_x":null,"to_y":null,"text":null,"keys":null,"ms":null,"notes":null}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(text).plan?.steps, [.click(x: 0.5, y: 0.5, label: "", final: false)])
    }

    func testStrictFormatListsEveryField() {
        func check(_ object: [String: Any], path: String) {
            if let properties = object["properties"] as? [String: Any] {
                XCTAssertEqual(object["additionalProperties"] as? Bool, false, path)
                XCTAssertEqual(Set(object["required"] as? [String] ?? []), Set(properties.keys), "\(path): every field required (null when unused)")
                for (key, value) in properties { if let child = value as? [String: Any] { check(child, path: path + "." + key) } }
            }
            if let items = object["items"] as? [String: Any] { check(items, path: path + "[]") }
            for option in object["anyOf"] as? [[String: Any]] ?? [] { check(option, path: path + "?") }
        }
        check(ScreenPlanParser.strictSchema, path: "plan")
    }

    func testPlannerAsksOpenAIStrictlyAndGeminiWithoutAFormat() throws {
        DeveloperKeychain.testOverride = [.openrouter: "or"]
        defer { DeveloperKeychain.testOverride = nil }
        let gpt = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt5Mini, system: "S", user: "U",
                                                                    strictSchema: ScreenPlanParser.strictSchema))
        let format = gpt["response_format"] as? [String: Any]
        XCTAssertEqual((format?["json_schema"] as? [String: Any])?["strict"] as? Bool, true)
        let gemini = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gemini38Flash, system: "S", user: "U",
                                                                       strictSchema: ScreenPlanParser.strictSchema))
        XCTAssertNil(gemini["response_format"], "Gemini rejected the loose format, so it gets none")
    }

    func testEmptyRepliesSayWhy() {
        let thinking = Data(#"{"content":[{"type":"thinking","thinking":"…"}],"stop_reason":"max_tokens"}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(thinking, provider: "Anthropic"),
                       .provider(name: "Anthropic", status: 200, problem: "ran out of room before answering (it spent it thinking)"))
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(Data("{}".utf8), provider: "OpenRouter"), .invalidResponse("OpenRouter"))
    }

    /// 21 Dec: Gemini 4 Hydrogen through OpenRouter, "unreadable reply". Whatever the reply held, the card says why.
    func testOpenRouterRepliesWithoutAPlanSayWhy() {
        let upstream = Data(#"{"choices":[{"finish_reason":"error","error":{"code":429,"message":"Resource exhausted.\nTry later."},"message":{"content":null}}]}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(upstream, provider: "OpenRouter"),
                       .provider(name: "OpenRouter", status: 429, problem: "Resource exhausted. Try later."))
        let topError = Data(#"{"error":{"code":502,"message":"Provider returned error"}}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(topError, provider: "OpenRouter"),
                       .provider(name: "OpenRouter", status: 502, problem: "Provider returned error"))
        let thoughtOnly = Data(#"{"choices":[{"finish_reason":"stop","native_finish_reason":"STOP","message":{"content":"","reasoning":"I should click…"}}]}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(thoughtOnly, provider: "OpenRouter"),
                       .provider(name: "OpenRouter", status: 200, problem: "only thought, and sent no plan"))
        let malformed = Data(#"{"choices":[{"finish_reason":"stop","native_finish_reason":"MALFORMED_FUNCTION_CALL","message":{"content":null}}]}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(malformed, provider: "OpenRouter"),
                       .provider(name: "OpenRouter", status: 200, problem: LocalBackendError.calledAFunction))
        // 21 Dec, Figma: finish "error" with Gemini's MALFORMED_FUNCTION_CALL. Tried once more, told there are no functions.
        let figma = Data(#"{"choices":[{"finish_reason":"error","native_finish_reason":"MALFORMED_FUNCTION_CALL","message":{"content":""}}]}"#.utf8)
        let called = AgentPlanner.emptyReplyProblem(figma, provider: "OpenRouter")
        XCTAssertTrue(called.calledAFunction)
        XCTAssertTrue(called.worthOneMoreTry)
        XCTAssertFalse(called.providerBusy)
        XCTAssertEqual(called.errorDescription, "OpenRouter: tried to call a function instead of writing its plan.")
        XCTAssertTrue(AgentPlanner.noFunctionsNote.contains("There are no functions to call"))
        // Only thought: the retry says so too (and thinks at the stuck level, like any stuck look, in any app).
        XCTAssertTrue(AgentPlanner.noPlanNote.contains("only thinking, with no plan"))
        XCTAssertEqual(AgentSize.stuckThinking, "medium")
        let maxTokens = Data(#"{"choices":[{"finish_reason":"stop","native_finish_reason":"MAX_TOKENS","message":{"content":null}}]}"#.utf8)
        XCTAssertEqual(AgentPlanner.emptyReplyProblem(maxTokens, provider: "OpenRouter"),
                       .provider(name: "OpenRouter", status: 200, problem: "ran out of room before answering (it spent it thinking)"))
        // The developer log gets the reply's shape, never its text.
        let shape = AgentPlanner.replyShape(try? JSONSerialization.jsonObject(with: thoughtOnly) as? [String: Any], bytes: 99, provider: "OpenRouter")
        XCTAssertEqual(shape["content"] as? String, "text(0)")
        XCTAssertEqual(shape["reasoning"] as? String, "text(15)")
        XCTAssertEqual(shape["native"] as? String, "STOP")
        XCTAssertFalse(shape.values.contains { ($0 as? String)?.contains("click") ?? false }, "no reply text in the log")
        // Busy or failed on the provider's side: tried once more. A missing key or a refusal: not.
        XCTAssertTrue(LocalBackendError.provider(name: "OpenRouter", status: 429, problem: "x").providerBusy)
        XCTAssertTrue(LocalBackendError.provider(name: "OpenRouter", status: 502, problem: "x").providerBusy)
        XCTAssertFalse(LocalBackendError.provider(name: "OpenRouter", status: 402, problem: "x").providerBusy)
        XCTAssertFalse(LocalBackendError.provider(name: "OpenRouter", status: 200, problem: "x").providerBusy)
        XCTAssertFalse(LocalBackendError.invalidResponse("OpenRouter").providerBusy)
        // Only thought, no plan: tried once more too. The card doesn't say "refused" for a 200 reply.
        let onlyThought = LocalBackendError.provider(name: "OpenRouter", status: 200, problem: LocalBackendError.onlyThought)
        XCTAssertTrue(onlyThought.worthOneMoreTry)
        XCTAssertFalse(onlyThought.providerBusy)
        XCTAssertTrue(LocalBackendError.provider(name: "OpenRouter", status: 502, problem: "x").worthOneMoreTry)
        XCTAssertFalse(LocalBackendError.provider(name: "OpenRouter", status: 200, problem: "declined to answer").worthOneMoreTry)
        XCTAssertFalse(LocalBackendError.provider(name: "OpenRouter", status: 402, problem: "x").worthOneMoreTry)
        XCTAssertEqual(onlyThought.errorDescription, "OpenRouter: only thought, and sent no plan.")
        XCTAssertEqual(LocalBackendError.provider(name: "OpenRouter", status: 402, problem: "out of credit").errorDescription,
                       "OpenRouter refused the request (out of credit, http 402).")
    }

    func testAnAnswerSentAsPartsIsRead() {
        let parts = Data(#"{"choices":[{"message":{"content":[{"type":"text","text":"{\"steps\":"},{"type":"text","text":"[]}"}]}}]}"#.utf8)
        XCTAssertEqual(ClaudeAPI.responseText(from: parts), #"{"steps":[]}"#)
        XCTAssertEqual(ClaudeAPI.responseText(from: Data(#"{"choices":[{"message":{"content":"{}"}}]}"#.utf8)), "{}")
        XCTAssertNil(ClaudeAPI.responseText(from: Data(#"{"choices":[{"message":{"content":null}}]}"#.utf8)))
    }

    // MARK: Gmail reply fixes

    func testAMissingDetailLeavesOutOnlyThatPart() {
        var noName = me
        noName.firstName = ""
        noName.lastName = ""
        let (text, missing) = ScreenPlanValidator.typing("Please block my account.\n\nThanks,\n{{fullName}}", details: noName)
        XCTAssertEqual(text, "Please block my account.\n\nThanks,")
        XCTAssertEqual(missing, ["Full name"])
        XCTAssertEqual(ScreenPlanValidator.typing("Hi, I'm {{firstName}}, email {{email}}", details: me).text,
                       "Hi, I'm Mohit, email mohit@example.com")
        XCTAssertEqual(ScreenPlanValidator.typing("My password is {{password}}", details: me).text, "My password is",
                       "unknown placeholders are never filled")
    }

    /// 22 Dec: Bibbles asked "Click “done”?" before a checkmark that only finishes an edit. A spot's label is
    /// the planner's guess at a name: the click carries only the planner's own "final", and the real name under
    /// the point is checked when clicking (the label still counts for a nameless icon). The preview stays careful.
    @MainActor
    func testASpotsLabelIsCheckedAgainstTheRealNameWhenClicking() {
        var screen = snapshot()
        screen.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let plan = ScreenPlan(summary: "", steps: [.click(x: 0.5, y: 0.5, label: "Apply", final: false)])
        let preview = ScreenPlanValidator.preview(plan, snapshot: screen, request: "add a title", details: me)
        guard case .click(_, let label, let final)? = preview.actions.first else { return XCTFail("click") }
        XCTAssertEqual(label, "Apply")
        XCTAssertFalse(final, "only the planner's own final travels; the label is checked against the real name")
        XCTAssertTrue(preview.lines.first?.asksFirst == true, "the preview still says it may ask")
        let marked = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.click(x: 0.4, y: 0.9, label: "", final: true)]),
                                                 snapshot: screen, request: "reply and send", details: me)
        guard case .click(_, _, let send)? = marked.actions.first else { return XCTFail("click") }
        XCTAssertTrue(send, "a step the planner marked final always asks")
        let system = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(system.contains("Not final: a step that only finishes or changes what is being edited in the app"))
        XCTAssertTrue(system.contains("Done, a checkmark"))
    }

    @MainActor
    func testSendIsDroppedWhenAnEarlierStepWasSkipped() {
        var screen = snapshot()
        screen.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let plan = ScreenPlan(summary: "", steps: [.fill(field: "Nickname", value: "Mo"),          // no such field: skipped
                                                   .click(x: 0.4, y: 0.9, label: "Send", final: true)])
        let preview = ScreenPlanValidator.preview(plan, snapshot: screen, request: "reply and send", details: me)
        XCTAssertTrue(preview.lines.isEmpty)
        XCTAssertEqual(preview.dropped.map(\.index), [0, 1])
        XCTAssertTrue(preview.dropped[1].reason.contains("an earlier step was skipped"))

        // After a click that may open a box, a box that isn't there yet means "look again", not "skip".
        let later = ScreenPlan(summary: "", steps: [.click(x: 0.3, y: 0.9, label: "Reply", final: false),
                                                    .fill(field: "Nickname", value: "Mo"),
                                                    .click(x: 0.4, y: 0.9, label: "Send", final: true)])
        let looked = ScreenPlanValidator.preview(later, snapshot: screen, request: "reply and send", details: me)
        XCTAssertEqual(looked.lines.map(\.text), ["Click “Reply”"])
        XCTAssertTrue(looked.dropped.isEmpty)
        XCTAssertTrue(looked.looksAgain, "Send is planned again once the reply box is open")

        let typed = ScreenPlan(summary: "", steps: [.click(x: 0.3, y: 0.9, label: "Reply", final: false),
                                                    .type("Please block my account. {{fullName}}"),
                                                    .click(x: 0.4, y: 0.9, label: "Send", final: true)])
        var noName = me
        noName.firstName = ""
        noName.lastName = ""
        let kept = ScreenPlanValidator.preview(typed, snapshot: screen, request: "reply and send", details: noName)
        XCTAssertEqual(kept.lines.map(\.text), ["Click “Reply”", "Type “Please block my account.”", "Click “Send” (asks you first)"],
                       "a left-out name is a note, not a skipped step, so Send stays (and still asks first)")
        XCTAssertEqual(kept.notes.count, 1)
        XCTAssertTrue(kept.dropped.isEmpty)
    }

    func testARunningAppIsKnownThoughItRunsFromAnotherFolder() {
        let listed = URL(fileURLWithPath: "/Applications/Safari.app")
        let running = URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        XCTAssertTrue(ScreenApps.sameApp(running, id: "com.apple.Safari", as: listed, id: "com.apple.Safari"))
        XCTAssertTrue(ScreenApps.sameApp(listed, id: nil, as: listed, id: nil))
        XCTAssertFalse(ScreenApps.sameApp(URL(fileURLWithPath: "/Applications/Xcode-beta.app"), id: "com.apple.dt.Xcode",
                                          as: URL(fileURLWithPath: "/Applications/Xcode.app"), id: "com.apple.dt.Xcode"))
        XCTAssertFalse(ScreenApps.sameApp(nil, id: "a", as: listed, id: "a"))
        XCTAssertFalse(ScreenApps.sameApp(running, id: nil, as: listed, id: nil))
    }

    func testKeysAndShortcuts() {
        XCTAssertEqual(ScreenKeys.parse("return")?.code, 36)
        XCTAssertEqual(ScreenKeys.parse("cmd+L")?.flags, .maskCommand)
        XCTAssertEqual(ScreenKeys.parse("cmd+shift+d")?.flags, [.maskCommand, .maskShift])
        XCTAssertNil(ScreenKeys.parse("cmd+q"))
        XCTAssertNil(ScreenKeys.parse("hyper+a"))
        XCTAssertNil(ScreenKeys.parse("f13"))
    }

    func testScreenshotPointsBecomeScreenPoints() {
        // A 1000×800 display at the origin, main display 800 tall.
        let point = ScreenGeometry.globalPoint(x: 0.25, y: 0.5, displayFrame: CGRect(x: 0, y: 0, width: 1_000, height: 800),
                                               primaryHeight: 800)
        XCTAssertEqual(point, CGPoint(x: 250, y: 400))
        let top = ScreenGeometry.globalPoint(x: 0, y: 0, displayFrame: CGRect(x: 0, y: 0, width: 1_000, height: 800), primaryHeight: 800)
        XCTAssertEqual(top, CGPoint(x: 0, y: 0), "top-left of the screenshot is top-left of the screen")
    }

    func testParsesChordsHoldsStrumsAndDrags() {
        let text = #"{"summary":"","steps":[{"action":"play","notes":[{"keys":["a","j"],"ms":250},{"key":"d","ms":0},{"key":"f","ms":500,"hold":900},{"x":400,"y":300,"to":{"x":400,"y":620},"ms":500,"hold":180},{"points":[{"x":100,"y":100},{"x":200,"y":100}],"ms":300},{"keys":["cmd+q"],"ms":100}]},{"action":"drag","x":200,"y":500,"to_x":600,"to_y":500,"label":"Volume"}]}"#
        let steps = ScreenPlanParser.parse(text).plan?.steps
        guard case .play(let notes)? = steps?.first else { return XCTFail("play") }
        XCTAssertEqual(notes.count, 5, "a note with only a forbidden key is dropped")
        XCTAssertEqual(notes[0].allKeys, ["a", "j"])
        XCTAssertEqual(notes[1].ms, 0, "0 ms = together with the next note")
        XCTAssertEqual(notes[2].hold, 900)
        XCTAssertEqual(notes[3].to, ScreenPoint(x: 0.4, y: 0.62))
        XCTAssertEqual(notes[4].allPoints.count, 2)
        XCTAssertEqual(steps?.last, .drag(x: 0.2, y: 0.5, toX: 0.6, toY: 0.5, label: "Volume", final: false))
    }

    func testTimelineKeepsChordsTogetherHoldsLongAndStrums() {
        let a = CGPoint(x: 10, y: 10), b = CGPoint(x: 50, y: 10), top = CGPoint(x: 0, y: 0), bottom = CGPoint(x: 0, y: 100)
        let timeline = ScreenPlayback.timeline([
            ScreenPlayNote(keys: ["a", "j"], ms: 250),            // chord at 0
            ScreenPlayNote(keys: ["d"], ms: 500, hold: 900),       // held over the next notes
            ScreenPlayNote(keys: ["d"], ms: 200),                  // pressed again while held: released first
            ScreenPlayNote(points: [a, b], ms: 300),               // two clicks "together"
            ScreenPlayNote(points: [top], ms: 400, hold: 150, to: bottom)  // strum
        ])
        func times(_ event: ScreenPlayback.Event) -> [Int] { timeline.filter { $0.event == event }.map(\.time) }
        XCTAssertEqual(times(.keyDown("a")), [0])
        XCTAssertEqual(times(.keyDown("j")), [0], "chords are pressed together")
        XCTAssertEqual(times(.keyDown("d")), [250, 750])
        XCTAssertEqual(times(.keyUp("d")).first, 750, "a held key is released before it's pressed again")
        XCTAssertEqual(times(.mouseDown(a)), [950])
        XCTAssertEqual(times(.mouseDown(b)), [978], "one pointer: clicks together land a few ms apart")
        XCTAssertEqual(times(.mouseDown(top)), [1250])
        XCTAssertEqual(times(.mouseUp(bottom)), [1400])
        XCTAssertGreaterThan(timeline.filter { if case .mouseDrag = $0.event { return true } else { return false } }.count, 3)
        XCTAssertEqual(timeline.map(\.time), timeline.map(\.time).sorted(), "one timeline, in order")
        let downs = timeline.filter { if case .keyDown = $0.event { return true } else { return false } }.count
        let ups = timeline.filter { if case .keyUp = $0.event { return true } else { return false } }.count
        XCTAssertEqual(downs, ups, "every key is released")
    }

    @MainActor
    func testDragAndChordPreview() {
        var withScreenshot = snapshot()
        withScreenshot.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let plan = ScreenPlan(summary: "", steps: [
            .play([ScreenNote(ms: 250, keys: ["a", "j"]), ScreenNote(x: 0.4, y: 0.3, ms: 400, hold: 150, to: ScreenPoint(x: 0.4, y: 0.6))]),
            .drag(x: 0.2, y: 0.5, toX: 0.6, toY: 0.5, label: "Volume", final: false),
            .drag(x: 0.2, y: 0.5, toX: 0.6, toY: 0.5, label: "Empty Trash", final: false)
        ])
        let preview = ScreenPlanValidator.preview(plan, snapshot: withScreenshot, request: "play and turn it up", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Play 2 notes with chords and strums (about 1 s)", "Drag “Volume”"])
        XCTAssertEqual(preview.dropped.count, 1, "never-pressed things can't be dragged either")
        let noScreen = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.drag(x: 0, y: 0, toX: 1, toY: 1, label: "", final: false)]),
                                                   snapshot: snapshot(), request: "", details: me)
        XCTAssertTrue(noScreen.isEmpty)
    }

    @MainActor
    func testPianoMailAndMessagesPlans() {
        var withScreenshot = snapshot()
        withScreenshot.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let piano = ScreenPlan(summary: "", steps: [.play([ScreenNote(x: 0.1, y: 0.9, ms: 500), ScreenNote(x: 0.2, y: 0.9, ms: 500)])])
        let played = ScreenPlanValidator.preview(piano, snapshot: withScreenshot, request: "play a happy tune", details: me)
        XCTAssertEqual(played.lines.map(\.text), ["Play 2 notes (about 1 s)"])
        XCTAssertFalse(played.needsApproval, "clicks alone run straight on")
        let noScreenshot = ScreenPlanValidator.preview(piano, snapshot: snapshot(), request: "play", details: me)
        XCTAssertTrue(noScreenshot.isEmpty, "no clicking without Screen Recording")

        let mail = ScreenPlan(summary: "", steps: [.click(x: 0.5, y: 0.5, label: "Message body", final: false),
                                                   .type("Hi Sam, I'll join at 5."),
                                                   .key("cmd+shift+d", final: true)])
        let written = ScreenPlanValidator.preview(mail, snapshot: withScreenshot, request: "reply I'll join at 5 and send", details: me)
        XCTAssertEqual(written.lines.map(\.text), ["Click “Message body”", "Type “Hi Sam, I'll join at 5.”", "Press cmd+shift+d (asks you first)"])
        XCTAssertTrue(written.needsApproval)

        let messages = ScreenSnapshot(appName: "Messages", menus: [], controls: [], fields: [], screenFrame: CGRect(x: 0, y: 0, width: 10, height: 10))
        let sent = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.type("On my way"), .key("return", final: false)]),
                                               snapshot: messages, request: "tell Sam on my way", details: me)
        XCTAssertTrue(sent.lines[1].asksFirst, "Return sends in Messages, so it asks first")
    }

    @MainActor
    func testUnknownTargetsAndNeverFillFieldsAreDropped() {
        let fields = [field(1, "Email"), field(2, "Card number")]
        let controls = [ScreenControl(role: "AXCheckBox", title: "Remember me", isOn: true, options: []),
                        ScreenControl(role: "AXPopUpButton", title: "Country", isOn: nil, options: ["India", "Germany"])]
        let plan = ScreenPlan(summary: "", steps: [
            .press("Save"),                                   // no menu before it, not on screen
            .fill(field: "Card number", value: "4111"),       // never filled
            .fill(field: "Nickname", value: "Mo"),            // no such field
            .toggle("Remember me", on: false),
            .choose("Country", option: "India"),              // a saved detail
            .choose("Country", option: "France")              // not said, not saved
        ])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(fields: fields, controls: controls),
                                                  request: "untick remember me and pick my country", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Turn off “Remember me”", "Choose “India” in “Country”"])
        XCTAssertEqual(preview.dropped.map(\.index), [0, 1, 2, 5])
    }

    @MainActor
    func testAnOptionReadFromThePopUpIsTheWayToDoTheTask() {
        // Excel's New Formatting Rule: the rule type is picked from a pop-up the user never named.
        let rule = ScreenControl(role: "AXPopUpButton", title: "Only format top or bottom ranked values", isOn: nil,
                                 options: ["Format all cells based on their values", "Format only cells that contain",
                                           "Only format top or bottom ranked values"])
        let unread = ScreenControl(role: "AXPopUpButton", title: "Format with", isOn: nil, options: [])
        let plan = ScreenPlan(summary: "", steps: [
            .choose("Only format top or bottom ranked values", option: "Format only cells that contain"),
            .choose("Format with", option: "Green Fill with Dark Green Text")
        ])
        let request = "apply conditional formatting to the gst column, green above 50 and red below 50"
        let inExcel = ScreenPlanValidator.preview(plan, snapshot: snapshot(controls: [rule, unread]), request: request, details: me)
        XCTAssertEqual(inExcel.lines.map(\.text), ["Choose “Format only cells that contain” in “Only format top or bottom ranked values”",
                                                   "Choose “Green Fill with Dark Green Text” in “Format with”"])
        XCTAssertTrue(inExcel.dropped.isEmpty)

        // On a web page an option nobody can check still needs the user's words (orders, payments, shipping).
        var page = snapshot(controls: [rule, unread])
        page.isBrowser = true
        let onPage = ScreenPlanValidator.preview(plan, snapshot: page, request: request, details: me)
        XCTAssertEqual(onPage.lines.count, 1, "the listed option is fine, the unread one isn't")

        // A listed option with a final-action word asks first.
        let action = ScreenControl(role: "AXPopUpButton", title: "Action", isOn: nil, options: ["Keep", "Submit"])
        let risky = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.choose("Action", option: "Submit")]),
                                                snapshot: snapshot(controls: [action]), request: "finish it", details: me)
        XCTAssertEqual(risky.lines.first?.asksFirst, true)
    }

    @MainActor
    func testDarkModeIsAMacActionAndCanBeUndone() {
        let plan = ScreenPlan(summary: "", steps: [.mac(AgentToolCall(name: "set_dark_mode", input: ["mode": .string("on")]))])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "go to settings and turn on dark mode", details: me)
        XCTAssertEqual(preview.actions.count, 1)
        XCTAssertTrue(preview.lines[0].undoable)
    }

    // MARK: Save where the user says

    func testParsesSaveSteps() {
        let parsed = ScreenPlanParser.parse(#"{"summary":"","steps":[{"action":"menu","path":["File","Export as PDF…"]},{"action":"save","folder":"Desktop","name":"holi final"},{"action":"save"}]}"#)
        XCTAssertEqual(parsed.plan?.steps, [.menu(["File", "Export as PDF…"]), .save(folder: "Desktop", name: "holi final"),
                                            .save(folder: nil, name: nil)])
    }

    func testSaveFoldersStayInsideTheHomeFolder() throws {
        let desktop = try XCTUnwrap(FileLocation.desktop.url)
        XCTAssertEqual(try ScreenSaveLocation.resolve("Desktop", request: "").get().url.path, desktop.standardizedFileURL.path)
        XCTAssertEqual(try ScreenSaveLocation.resolve("Schreibtisch", request: "").get().url.path, desktop.standardizedFileURL.path)
        XCTAssertEqual(ScreenSaveLocation.display(desktop), "Desktop")
        let missing = "Bibbles Test \(UUID().uuidString.prefix(6))"
        XCTAssertThrowsError(try ScreenSaveLocation.resolve("Desktop/\(missing)", request: "save it on the desktop").get(),
                             "a missing folder is only created when the user asks for a new folder")
        let created = try ScreenSaveLocation.resolve("Desktop/\(missing)", request: ToolGateText.fold("save it in a new folder on the desktop")).get()
        XCTAssertTrue(created.create)
        XCTAssertFalse(FileManager.default.fileExists(atPath: created.url.path), "nothing is created before Start")
        for unsafe in ["/etc", "/System/Library", "~/Library/Preferences", "Desktop/../../etc", "Desktop/.secret"] {
            XCTAssertThrowsError(try ScreenSaveLocation.resolve(unsafe, request: "new folder").get(), unsafe)
        }
    }

    @MainActor
    func testSaveNeedsASheetAndOnlyNamesTheUserSaid() {
        let menus: [(path: [String], enabled: Bool)] = [(["File", "Export as PDF…"], true)]
        let plan = ScreenPlan(summary: "", steps: [.save(folder: "Desktop", name: nil),
                                                   .menu(["File", "Export as PDF…"]),
                                                   .save(folder: "Desktop", name: "holi final"),
                                                   .save(folder: nil, name: "invented name")])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(menus: menus),
                                                  request: "export this to pdf, save it on the desktop as holi final", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Choose File ▸ Export as PDF…", "Save as “holi final” in Desktop"])
        XCTAssertEqual(preview.dropped.map(\.index), [0, 3])
        XCTAssertFalse(preview.lines[1].undoable)
    }

    func testFindsTheFileASheetJustSaved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BibblesSaved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = Date()
        let old = folder.appendingPathComponent("holi6.pdf")
        try Data("x".utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: started.addingTimeInterval(-3_600)], ofItemAtPath: old.path)
        try Data("x".utf8).write(to: folder.appendingPathComponent("holi7.pdf"))
        XCTAssertEqual(ScreenSavedFile.locate(name: "holi7", folders: [folder], since: started)?.lastPathComponent, "holi7.pdf")
        XCTAssertNil(ScreenSavedFile.locate(name: "holi6", folders: [folder], since: started), "an old file is not the one just saved")
    }

    // MARK: Detection and routing

    func testDetection() {
        XCTAssertTrue(ScreenAgentDetector.isDetailsFill("Fill in this sign-up form with my details"))
        XCTAssertTrue(ScreenAgentDetector.isDetailsFill("Rellena este formulario con mis datos"))
        XCTAssertTrue(ScreenAgentDetector.isDetailsFill("Füll das Formular mit meinen Daten aus"))
        XCTAssertTrue(ScreenAgentDetector.isDetailsFill("ye form meri details se bhar do"))
        XCTAssertFalse(ScreenAgentDetector.isDetailsFill("what are my details on this page"))
        XCTAssertTrue(ScreenAgentDetector.mightBeAction("Click Export and save it as a PDF"))
        XCTAssertTrue(ScreenAgentDetector.mightBeAction("Go to Settings and turn on dark mode"))
        XCTAssertFalse(ScreenAgentDetector.mightBeAction("what is this chart"))
        for command in ["export this holi7 image file to pdf", "Please export it as a PDF", "Click Save", "can you turn off dark mode",
                        "Exportiere das als PDF", "Exporta esto a PDF", "isko pdf mein export kar do"] {
            XCTAssertTrue(ScreenAgentDetector.isDirectCommand(command), command)
        }
        for question in ["how do I export this as a PDF?", "how do I export this", "where is the Export button",
                         "what does export do", "Clean up my Downloads folder"] {
            XCTAssertFalse(ScreenAgentDetector.isDirectCommand(question), question)
        }
    }

    func testALetterGoesOnADocumentsPageWholeEvenInWPS() {
        XCTAssertTrue(ScreenAX.isDocumentApp("com.kingsoft.wpsoffice.mac"))
        XCTAssertTrue(ScreenAX.isDocumentApp("org.libreoffice.script"))
        XCTAssertTrue(ScreenAX.isDocumentApp("com.microsoft.Word"))
        XCTAssertFalse(ScreenAX.isDocumentApp("com.apple.Safari"))
        XCTAssertFalse(ScreenAX.isDocumentApp(nil))
        let letter = "My love,\n\nEvery morning with you feels like the first page of a story I never want to finish."
        XCTAssertTrue(ScreenAX.pastesOntoPage(letter, bundleID: "com.kingsoft.wpsoffice.mac"))
        XCTAssertTrue(ScreenAX.pastesOntoPage(letter, bundleID: "com.microsoft.Word"))
        XCTAssertFalse(ScreenAX.pastesOntoPage("12", bundleID: "com.microsoft.Excel"))
        XCTAssertFalse(ScreenAX.pastesOntoPage(letter, bundleID: "com.microsoft.Excel"))
        XCTAssertFalse(ScreenAX.pastesOntoPage("Hi", bundleID: "com.microsoft.Word"))
        XCTAssertFalse(ScreenAX.pastesOntoPage(letter, bundleID: "com.apple.Safari"))
        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(prompt.contains("WPS Writer") && prompt.contains("never type into those"))
    }

    func testRoutingOnlyWhileTheToggleIsOn() {
        AgentSettings.screenTestOverride = false
        AgentSettings.testOverride = false
        XCTAssertNil(HybridRouter.accept(RouterResult(route: .agentScreen, confidence: 0.95)))
        XCTAssertFalse(RouterPrompt.system.contains("agent_screen"))
        AgentSettings.screenTestOverride = true
        XCTAssertEqual(HybridRouter.accept(RouterResult(route: .agentScreen, confidence: 0.95)), .agentScreen)
        XCTAssertTrue(RouterPrompt.system.contains("agent_screen"))
        XCTAssertEqual(HybridRouter.keywordVerdict(for: "Click Export and save it as a PDF", flags: RouterFlags()),
                       .unclear("agents on: router decides"))
        // However it's phrased, the router decides; only trivial requests skip it.
        XCTAssertEqual(HybridRouter.keywordVerdict(for: "hey bibbles if you don't mind can you please export this holi7 image to pdf",
                                                   flags: RouterFlags()), .unclear("agents on: router decides"))
        if case .unclear = HybridRouter.keywordVerdict(for: "thanks", flags: RouterFlags()) { XCTFail("greetings skip the router") }
        if case .unclear = HybridRouter.keywordVerdict(for: "what time is it", flags: RouterFlags()) { XCTFail("the time is local") }
        AgentSettings.testOverride = true
        XCTAssertTrue(RouterPrompt.system.contains("agent_files") && RouterPrompt.system.contains("agent_screen"))
    }

    // MARK: Scroll, other apps, files, quick plans, voice

    @MainActor
    func testNewMessageWindowIsLookedAtBeforeFillingIt() {
        // Mail's main window: no To box yet. The plan opens New Message, then fills it.
        let menus: [(path: [String], enabled: Bool)] = [(["File", "New Message"], true)]
        let plan = ScreenPlan(summary: "", steps: [.menu(["File", "New Message"]), .wait(1_500),
                                                   .fill(field: "Email", value: "soham@gmail.com"),
                                                   .type("Total: £600.00"), .key("cmd+return", final: true)], done: true)
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(menus: menus),
                                                  request: "email the total to soham@gmail.com", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Choose File ▸ New Message", "Wait 1.5 s"])
        XCTAssertTrue(preview.dropped.isEmpty, "nothing is skipped: the rest waits for the new window")
        XCTAssertTrue(preview.looksAgain)

        // In the new window, "Email" finds the To box.
        let compose = snapshot(fields: [field(1, "To:"), field(2, "Subject:")])
        let filled = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.fill(field: "Email", value: "soham@gmail.com")]),
                                                 snapshot: compose, request: "email the total to soham@gmail.com", details: me)
        XCTAssertEqual(filled.lines.map(\.text), ["Type “soham@gmail.com” into “To:”"])
    }

    @MainActor
    func testComposeEmailPutsEachPartInItsBox() {
        let text = #"{"summary":"","done":true,"steps":[{"action":"compose_email","recipients":"mohit55599@gmail.com, boss@x.com","subject":"Invoice total","body":"Hi Mohit,\n\nHow are you?\n\nTotal: £600.00"}]}"#
        guard case .composeEmail(let recipients, let subject, let body)? = ScreenPlanParser.parse(text).plan?.steps.first else {
            return XCTFail("compose_email")
        }
        XCTAssertEqual(recipients, "mohit55599@gmail.com, boss@x.com")
        XCTAssertEqual(subject, "Invoice total")
        XCTAssertEqual(body, "Hi Mohit,\n\nHow are you?\n\nTotal: £600.00")

        let messageBox = FormField(id: 4, element: AXUIElementCreateApplication(getpid()), role: "AXWebArea", label: "Message body",
                                   value: "", hasCursor: false)
        let compose = snapshot(fields: [field(1, "To:"), field(2, "Cc:"), field(3, "Subject:"), messageBox])
        let request = "take the total from this image and open apple mail to email it to \"mohit55599@gmail.com\" and greet Mohit"
        let preview = ScreenPlanValidator.preview(ScreenPlanParser.parse(text).plan!, snapshot: compose, request: request, details: me)
        guard case .composeEmail(let parts)? = preview.actions.first else { return XCTFail("one email step") }
        XCTAssertEqual(parts.map(\.field.id), [1, 3, 4], "To, Subject and the message, never Cc")
        XCTAssertEqual(parts.map(\.text).first, "mohit55599@gmail.com", "only the address the user said")
        XCTAssertTrue(preview.notes.contains { $0.contains("boss@x.com") })
        XCTAssertTrue(preview.needsApproval, "the user sees the email before it is written")

        // The plan left the address out, and Mail's To box has no label: the address
        // written in the request goes into the first box above Subject.
        let unlabeled = snapshot(fields: [field(1, ""), field(2, "Cc:"), field(3, "Subject:"), messageBox])
        let curly = "take the total from this image and open apple mail to email it to \"mohit55599@gmail.com” and greet Mohit"
        let noTo = ScreenPlan(summary: "", steps: [.composeEmail(recipients: nil, subject: "Invoice", body: "Hi Mohit")])
        let filled = ScreenPlanValidator.preview(noTo, snapshot: unlabeled, request: curly, details: me)
        guard case .composeEmail(let boxes)? = filled.actions.first else { return XCTFail("one email step") }
        XCTAssertEqual(boxes.map(\.field.id), [1, 3, 4])
        XCTAssertEqual(boxes.first?.text, "mohit55599@gmail.com")

        // Spoken addresses count as said.
        XCTAssertTrue(MailCompose.userSaid("sam.k@work.com", in: "email sam dot k at work dot com"))
        XCTAssertFalse(MailCompose.userSaid("sam@evil.com", in: "email sam at work dot com"))

        // No compose window yet, right after File ▸ New Message: look again instead of skipping.
        let menus: [(path: [String], enabled: Bool)] = [(["File", "New Message"], true)]
        let opening = ScreenPlan(summary: "", steps: [.menu(["File", "New Message"]),
                                                      .composeEmail(recipients: "mohit55599@gmail.com", subject: "Hi", body: "Hello")])
        let first = ScreenPlanValidator.preview(opening, snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertEqual(first.lines.map(\.text), ["Choose File ▸ New Message"])
        XCTAssertTrue(first.looksAgain)
        XCTAssertTrue(first.dropped.isEmpty)
    }

    @MainActor
    func testEmailFromAnyAppOpensAFilledNewMessage() {
        // In Preview, with no email window: one step opens a new message with every part filled in.
        let request = "take the total from this image and open apple mail to email it to \"mohit55599@gmail.com” and greet Mohit"
        let plan = ScreenPlan(summary: "", steps: [.remember("Total: £600.00"),
                                                   .composeEmail(recipients: nil, subject: "Invoice — £600.00", body: "Hi Mohit,\nHow are you?")])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: request, details: me)
        guard case .mailto(let url)? = preview.actions.last else { return XCTFail("a filled new message") }
        let link = url.absoluteString
        XCTAssertTrue(link.hasPrefix("mailto:mohit55599@gmail.com?subject=Invoice%20"), link)
        XCTAssertTrue(link.contains("body=Hi%20Mohit%2C%0D%0AHow%20are%20you%3F"), link)
        XCTAssertFalse(link.contains("+"))
        XCTAssertTrue(preview.lines.last?.text.hasPrefix("New email in your mail app — To: mohit55599@gmail.com") == true)
        XCTAssertTrue(preview.needsApproval)
        XCTAssertTrue(ScreenAction.mailto(url).changesApp)

        // switch_app with no name: the app named in the request.
        XCTAssertEqual(ScreenPlanParser.parse(#"{"summary":"","steps":[{"action":"switch_app"}]}"#).plan?.steps, [.switchApp("")])
        XCTAssertEqual(ScreenApps.mentioned(in: request, among: ["Preview", "Mail", "Messages", "Terminal"]), "Mail")
        XCTAssertNil(ScreenApps.mentioned(in: "send this by email", among: ["Mail", "Notes"]), "\"email\" is not the Mail app")
        XCTAssertNil(ScreenApps.mentioned(in: "open terminal", among: ["Terminal"]))
    }

    @MainActor
    func testMailBoxesAreFilledByName() {
        // Slips seen in Mail: "type" into a named box, and switch_app with the name in another field.
        let text = #"{"summary":"","done":false,"steps":[{"action":"type","field":"Subject:","text":"Invoice total"},{"action":"switch_app","label":"Mail"},{"action":"type","label":"To:"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [.fill(field: "Subject:", value: "Invoice total"), .switchApp("Mail")])
        XCTAssertTrue(parsed.dropped.first?.reason.contains("(it had: label)") == true, "the reason says what the step had")

        let compose = snapshot(fields: [field(1, "To:"), field(2, "Cc:"), field(3, "Subject:")])
        let request = "take the total from this invoice and email it to soham@gmail.com"
        let plan = ScreenPlan(summary: "", steps: [.fill(field: "To:", value: "soham@gmail.com"),
                                                   .fill(field: "Subject:", value: "Invoice total: £600.00"),
                                                   .fill(field: "Cc:", value: "boss@company.com")])
        let preview = ScreenPlanValidator.preview(plan, snapshot: compose, request: request, details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Type “soham@gmail.com” into “To:”", "Type “Invoice total: £600.00” into “Subject:”"],
                       "a subject may be new text in an email")
        XCTAssertEqual(preview.dropped.map(\.index), [2], "recipients are only addresses the user said")

        // Outside an email window, fields still take only the user's words.
        let form = snapshot(fields: [field(1, "Name"), field(2, "Company")])
        let strict = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.fill(field: "Company", value: "Acme Ltd")]),
                                                 snapshot: form, request: "fill this form", details: me)
        XCTAssertTrue(strict.actions.isEmpty)
    }

    @MainActor
    func testParsesNewSteps() {
        let text = #"{"summary":"x","done":false,"steps":[{"action":"scroll","direction":"down","amount":4},{"action":"scroll_up"},{"action":"remember","text":"Total: ₹4,250"},{"action":"attach","name":"resume","folder":"Downloads"},{"action":"open_file","file":"holi7"},{"action":"switch_app","app":"Mail"},{"action":"scroll","direction":"sideways"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [
            .scroll(direction: "down", amount: 4, x: nil, y: nil),
            .scroll(direction: "up", amount: 3, x: nil, y: nil),
            .remember("Total: ₹4,250"),
            .attach(name: "resume", folder: "Downloads"),
            .openFile(name: "holi7", folder: nil),
            .switchApp("Mail")
        ])
        XCTAssertEqual(parsed.dropped.map(\.index), [6], "an unknown scroll direction is dropped")
        XCTAssertEqual(parsed.plan?.done, false)
    }

    @MainActor
    func testRememberAndScrollPreview() {
        let plan = ScreenPlan(summary: "", steps: [.remember("Total: 42"), .scroll(direction: "down", amount: 2, x: nil, y: nil)])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "email the total", details: MyDetails())
        XCTAssertEqual(preview.lines.map(\.text), ["Remember: Total: 42", "Scroll down"])
        guard case .scroll(let at, let dx, let dy)? = preview.actions.last else { return XCTFail("scroll") }
        XCTAssertNil(at)
        XCTAssertEqual(dx, 0)
        XCTAssertLessThan(dy, 0, "down scrolls with a negative wheel value")
        XCTAssertFalse(preview.needsApproval, "remembering and scrolling run without asking")
    }

    @MainActor
    func testSwitchingAppsEndsTheRoundAndNeverOpensTerminal() {
        let blocked = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.switchApp("Terminal")]), snapshot: snapshot(),
                                                  request: "open terminal", details: MyDetails())
        XCTAssertTrue(blocked.actions.isEmpty)
        XCTAssertTrue(ScreenApps.isNeverSwitch("Terminal.app"))
        XCTAssertTrue(ScreenApps.isNeverSwitch("the iTerm2 app"))
        XCTAssertFalse(ScreenApps.isNeverSwitch("Mail"))
        XCTAssertEqual(ScreenApps.cleaned("Google Chrome app"), "google chrome")
        XCTAssertTrue(ScreenAction.switchApp(ScreenAppTarget(name: "Mail", bundleURL: nil, processID: nil)).changesApp)
        XCTAssertTrue(ScreenAction.openFile(URL(fileURLWithPath: "/tmp/a.pdf")).changesApp)
        XCTAssertFalse(ScreenAction.wait(100).changesApp)
    }

    @MainActor
    func testFileWordsMustBeWordsTheUserSaid() {
        XCTAssertEqual(ScreenFileFinder.words("my latest Resume_2026.pdf"), ["resume", "2026", "pdf"])
        let invented = ScreenFileFinder.find(name: "passwords", folder: "Downloads", request: ToolGateText.fold("attach my resume"),
                                             opening: false)
        guard case .failure(let problem) = invented else { return XCTFail("a name the user didn't say is refused") }
        XCTAssertTrue(problem.reason.contains("passwords"))
        let nothing = ScreenFileFinder.find(name: "latest file", folder: nil, request: "attach the latest file", opening: false)
        guard case .failure = nothing else { return XCTFail("no words and no folder: ask which file") }
    }

    @MainActor
    func testQuickPlansNeedNoAI() {
        XCTAssertEqual(ScreenQuickPlan.target(of: "Please open YouTube.com"), "youtube.com")
        XCTAssertEqual(ScreenQuickPlan.webAddress("youtube.com"), "https://youtube.com")
        XCTAssertEqual(ScreenQuickPlan.webAddress("apple.com/in website"), "https://apple.com/in")
        XCTAssertNil(ScreenQuickPlan.webAddress("google chrome"))
        XCTAssertEqual(ScreenQuickPlan.target(of: "hey bibbles can you launch Safari"), "safari")
        XCTAssertNil(ScreenQuickPlan.target(of: "open Mail and write to Sam"), "more than opening goes to the planner")
        XCTAssertNil(ScreenQuickPlan.target(of: "open this file"))
        XCTAssertNil(ScreenQuickPlan.target(of: "export this to pdf"))
        let web = ScreenQuickPlan.plan(for: "open youtube.com")
        XCTAssertEqual(web?.steps, [.mac(AgentToolCall(name: "open_website", input: ["url": .string("https://youtube.com")]))])

        XCTAssertTrue(ScreenQuickPlan.isOpenRequest("open the holi7 file in Downloads and export it to PDF"))
        XCTAssertTrue(ScreenQuickPlan.isOpenRequest("please open Mail and write to Soham"))
        XCTAssertFalse(ScreenQuickPlan.isOpenRequest("open this link"), "\"this\" needs the screen")
        XCTAssertFalse(ScreenQuickPlan.isOpenRequest("start a happy song on the piano"))
        XCTAssertFalse(ScreenQuickPlan.isOpenRequest("export this to pdf"))
    }

    @MainActor
    func testVoiceCommands() {
        for text in ["Stop", "stop!", "Bibbles, stop", "cancel", "ruko", "Stopp"] {
            XCTAssertEqual(AgentVoiceCommand.parse(text), .stop, text)
        }
        for text in ["continue", "Go ahead.", "yes, do it", "carry on please", "weiter", "chalo"] {
            XCTAssertEqual(AgentVoiceCommand.parse(text), .proceed, text)
        }
        for text in ["stop the music", "continue writing the mail to Sam", "start a timer for 5 minutes", "what time is it"] {
            XCTAssertNil(AgentVoiceCommand.parse(text), text)
        }
    }

    @MainActor
    func testSpokenResultIsShort() {
        let long = "Saved holi7.pdf in Desktop. Filled 3 fields. Did 4 steps in 2 parts. Stopped: the Send button wasn't there anymore after the page changed."
        let spoken = AgentSpeech.short(long, limit: 60)
        XCTAssertTrue(long.hasPrefix(spoken))
        XCTAssertLessThanOrEqual(spoken.count, 60)
        XCTAssertEqual(AgentSpeech.short("Done."), "Done.")
    }

    func testAnAnswerIsSpokenInFull() {
        let answer = "Latest comment, from rahul_22: \"Bhai kya photo hai, where was this taken? Looks amazing!\" Posted 2 hours ago on your 15 Dec post."
        XCTAssertEqual(AgentSpeech.answer(answer), answer)
        let oneLongSentence = String(repeating: "word ", count: 120)
        let spoken = AgentSpeech.answer(oneLongSentence)
        XCTAssertTrue(spoken.hasSuffix("The rest is in the notch."))
        XCTAssertFalse(AgentSpeech.short(oneLongSentence, limit: 23).hasSuffix("wo"))
    }

    @MainActor
    func testScreenshotPositionsRoundTrip() {
        let frame = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let point = ScreenGeometry.globalPoint(x: 0.25, y: 0.75, displayFrame: frame, primaryHeight: 900)
        let back = ScreenGeometry.screenshotPoint(of: point, displayFrame: frame, primaryHeight: 900)
        XCTAssertEqual(back?.x, 250)
        XCTAssertEqual(back?.y, 750)
        XCTAssertNil(ScreenGeometry.screenshotPoint(of: CGPoint(x: 5_000, y: 10), displayFrame: frame, primaryHeight: 900))

        var described = ScreenSnapshot(appName: "Chrome", menus: [], controls: [
            ScreenControl(role: "AXButton", title: "Reply", isOn: nil, options: [], center: point),
            ScreenControl(role: "AXButton", title: "Load more", isOn: nil, options: [], center: CGPoint(x: 700, y: 2_000))
        ], fields: [], screenFrame: frame)
        described.primaryHeight = 900
        let text = described.describe(details: MyDetails())
        XCTAssertTrue(text.contains("button: Reply @ 250,750"))
        XCTAssertTrue(text.contains("button: Load more\n") || text.hasSuffix("button: Load more"), "off screen: no position")
    }

    // MARK: - Verify result enum

    func testVerifyResultCases() {
        XCTAssertNotEqual(ScreenVerifyResult.confirmed, ScreenVerifyResult.suspectedNoop)
        XCTAssertNotEqual(ScreenVerifyResult.confirmed, ScreenVerifyResult.unverifiable)
        XCTAssertNotEqual(ScreenVerifyResult.suspectedNoop, ScreenVerifyResult.unverifiable)
    }

    // MARK: - ScreenAction kindName

    func testActionKindNames() {
        XCTAssertEqual(ScreenAction.press("OK").kindName, "press")
        XCTAssertEqual(ScreenAction.menu(["File", "Save"]).kindName, "menu")
        let f = FormField(id: 1, element: AXUIElementCreateApplication(getpid()), role: "AXTextField", label: "Name", value: "", hasCursor: false)
        XCTAssertEqual(ScreenAction.fill(field: f, text: "hi").kindName, "fill")
        XCTAssertEqual(ScreenAction.click(.zero, label: "x", final: false).kindName, "click")
        XCTAssertEqual(ScreenAction.type("hello").kindName, "type")
        XCTAssertEqual(ScreenAction.key("return", final: false).kindName, "key")
        XCTAssertEqual(ScreenAction.wait(500).kindName, "wait")
        XCTAssertEqual(ScreenAction.scroll(at: nil, dx: 0, dy: 1).kindName, "scroll")
        XCTAssertEqual(ScreenAction.remember("note").kindName, "remember")
    }

    // MARK: - ScreenRunResult tracks verified/unverified

    func testRunResultTracksVerification() {
        var r = ScreenRunResult()
        XCTAssertEqual(r.verified, 0)
        XCTAssertEqual(r.unverified, 0)
        r.verified += 3
        r.unverified += 1
        XCTAssertEqual(r.verified, 3)
        XCTAssertEqual(r.unverified, 1)
    }

    // MARK: - Step budget cap

    @MainActor
    func testATaskHasRoomToFinish() {
        // Steps cost nothing, looks do: a task built in an app (any app) has 120 steps over 25 looks.
        XCTAssertEqual(ScreenAgentSession.maxTotalSteps, 120)
        XCTAssertEqual(ScreenAgentSession.maxRounds, 25)
        // Only what the user asked for: no extra parts.
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("The plan holds only what the user asked for"))
        // 22 Dec: when another model checks after done, no look only to confirm (one paid look each task).
        let checkedAfter = ScreenAgentPrompt.user(request: "Make a project", snapshot: "Resolve", checkedAfter: true)
        XCTAssertTrue(checkedAfter.contains(ScreenAgentPrompt.checkedAfterNote))
        XCTAssertTrue(checkedAfter.hasSuffix(ScreenAgentPrompt.onlyWhatWasAsked + "\n") || checkedAfter.hasSuffix(ScreenAgentPrompt.onlyWhatWasAsked),
                      "the reminder stays last")
        XCTAssertFalse(ScreenAgentPrompt.user(request: "Make a project", snapshot: "Resolve").contains("AFTER DONE"))
        // 22 Dec: a split asked at 12 s was made at 12.8 s because the timer read "00:12".
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("EXACT NUMBERS: when the request gives an exact amount"))
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("PANEL BUTTONS: a button that opens a panel"))
        // 22 Dec, DaVinci Resolve: 19 looks typing "200" into a speed box that needed a double-click.
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("NUMBER BOXES: in video, audio, 3D and design apps"))
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains(#""double":true"#))
        // 22 Dec, DaVinci Resolve's Import window: a click two rows off imported a screenshot instead of the video.
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("FILE WINDOWS: the Mac's own window for choosing a file"))
        XCTAssertTrue(ScreenAX.openTitles.contains("import"), "an Import window's button chooses the file too")
        XCTAssertEqual(ScreenAgentSession.maxLooksPerPart, 6)
        let stuck = ScreenAgentSession.stuckLine(String(repeating: "change the speed ", count: 10))
        XCTAssertTrue(stuck.hasPrefix(ScreenAgentSession.stuckPrefix))
        XCTAssertTrue(stuck.contains("look_up"))
        XCTAssertLessThan(stuck.count, 160, "history lines are cut at 160")
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("Never answer done on a rounded readout alone."))
    }

    // MARK: - Stall guard threshold

    @MainActor
    func testStallThresholdIs3() {
        XCTAssertEqual(ScreenExecutor.stallThreshold, 3)
    }

    // MARK: - Blocked keys

    func testBlockedKeyCombosAreRejected() {
        XCTAssertNil(ScreenKeys.parse("cmd+q"))
        XCTAssertNil(ScreenKeys.parse("cmd+option+escape"))
        XCTAssertNil(ScreenKeys.parse("cmd+shift+q"))
        XCTAssertNil(ScreenKeys.parse("cmd+delete"))
        XCTAssertNotNil(ScreenKeys.parse("cmd+s"))
        XCTAssertNotNil(ScreenKeys.parse("return"))
    }

    // MARK: - Numbered items

    func testDescriptionNumbersControlsThenFields() {
        let screen = snapshot(fields: [field(10, "Email")],
                              controls: [ScreenControl(role: "AXButton", title: "Reply", isOn: nil, options: []),
                                         ScreenControl(role: "AXCheckBox", title: "Remember me", isOn: true, options: [])])
        let text = screen.describe(details: me)
        XCTAssertTrue(text.contains("[1] button: Reply"))
        XCTAssertTrue(text.contains("[2] checkbox: Remember me"))
        XCTAssertTrue(text.contains("[3] field: Email"))
        guard case .control(let first)? = screen.item(1) else { return XCTFail("item 1") }
        XCTAssertEqual(first.title, "Reply")
        guard case .field(let box)? = screen.item(3) else { return XCTFail("item 3") }
        XCTAssertEqual(box.id, 10)
        XCTAssertNil(screen.item(0))
        XCTAssertNil(screen.item(4))
    }

    func testParsesClickByNumber() {
        let text = #"{"summary":"","steps":[{"action":"click","element":7,"label":"Reply","x":null,"y":null},{"action":"click","element":3,"x":100,"y":200,"label":"Send","final":true},{"action":"click","element":0,"x":500,"y":500}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(text).plan?.steps, [
            .clickItem(7, label: "Reply", final: false),
            .clickItem(3, label: "Send", final: true),
            .click(x: 0.5, y: 0.5, label: "", final: false)
        ], "a number wins over x/y; 0 is not a number")
    }

    @MainActor
    func testTheNextPressAfterOpeningSomethingWaitsForItByNameInTheSameLook() {
        // 21 Dec, Figma: 8 of 18 looks ran one click each (open a panel, look, press its button, look…).
        var screen = snapshot(controls: [ScreenControl(role: "AXButton", title: "Assets", isOn: nil, options: [],
                                                       center: CGPoint(x: 40, y: 40))])
        screen.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let plan = ScreenPlan(summary: "", steps: [.clickItem(1, label: "Assets", final: false), .press("Create component"),
                                                   .press("Add variant"), .press("Publish")], done: true)
        let preview = ScreenPlanValidator.preview(plan, snapshot: screen, request: "make it a component with a variant", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Click “Assets”", "Press “Create component”", "Press “Add variant”"],
                       "the next presses run in the same look, by their exact names, once they show")
        XCTAssertEqual(preview.actions.dropFirst().map(\.kindName), ["pressWhenShown", "pressWhenShown"])
        XCTAssertTrue(preview.looksAgain, "a third one in a row is a chain of guesses: Bibbles looks again first")
        XCTAssertTrue(preview.dropped.isEmpty)

        // Nothing opened before it: a button that isn't on screen is still skipped.
        let alone = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.press("Create component")]), snapshot: screen,
                                                request: "make it a component", details: me)
        XCTAssertTrue(alone.lines.isEmpty)
        XCTAssertEqual(alone.dropped.map(\.index), [0])

        // Safety is the same as for any press: never-pressed words are dropped, final ones ask first.
        let risky = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.clickItem(1, label: "Assets", final: false),
                                                                               .press("Send")]),
                                                snapshot: screen, request: "send it", details: me)
        XCTAssertEqual(risky.lines.last?.text, "Press “Send” (asks you first)")
        XCTAssertTrue(risky.lines.last?.asksFirst ?? false)
        XCTAssertEqual(ScreenAction.pressWhenShown("Send").kindName, "pressWhenShown")

        // Not shown: it didn't run, and the next look is told so (not counted as a failure).
        var result = ScreenRunResult()
        result.notShown = "Add variant"
        result.looksAgain = true
        XCTAssertEqual(result.failed, 0)
        XCTAssertNil(result.firstError)

        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(prompt.contains("as soon as it shows, in the same look, and looks again if it doesn't"))
        XCTAssertTrue(prompt.contains("never a guess, a date, or an option in a list or dropdown"))
    }

    @MainActor
    func testClickByNumberUsesTheRealItem() {
        let reply = CGPoint(x: 300, y: 400)
        var screen = snapshot(fields: [field(10, "Message body"), field(11, "Notes")],
                              controls: [ScreenControl(role: "AXButton", title: "Reply", isOn: nil, options: [], center: reply),
                                         ScreenControl(role: "AXButton", title: "Delete Account", isOn: nil, options: [], center: .zero),
                                         ScreenControl(role: "AXButton", title: "Send", isOn: nil, options: [], center: CGPoint(x: 9, y: 9)),
                                         ScreenControl(role: "AXButton", title: "Help", isOn: nil, options: [])])
        screen.fieldCenters = [10: CGPoint(x: 50, y: 60)]
        let plan = ScreenPlan(summary: "", steps: [.clickItem(1, label: "wrong name", final: false), .clickItem(2, label: "", final: false),
                                                   .clickItem(4, label: "", final: false), .clickItem(5, label: "", final: false),
                                                   .clickItem(6, label: "", final: false), .clickItem(99, label: "", final: false)])
        let preview = ScreenPlanValidator.preview(plan, snapshot: screen, request: "reply", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Click “Reply”", "Press “Help”", "Click “Message body”"],
                       "the item's real name is used, not the plan's label")
        guard case .click(let point, let label, _)? = preview.actions.first else { return XCTFail("click") }
        XCTAssertEqual(point, reply)
        XCTAssertEqual(label, "Reply")
        XCTAssertEqual(preview.dropped.map(\.index), [1, 4], "never pressed, field off screen")
        XCTAssertTrue(preview.looksAgain, "an unknown number after a click: the screen may have changed, look again")
        let unknown = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.clickItem(99, label: "", final: false)]),
                                                  snapshot: screen, request: "reply", details: me)
        XCTAssertEqual(unknown.dropped.map(\.reason), ["there's no item 99 on screen"])

        let send = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.clickItem(3, label: "", final: false)]),
                                               snapshot: screen, request: "reply and send", details: me)
        XCTAssertTrue(send.lines.first?.asksFirst == true, "Send asks first even when the plan didn't say final")
    }

    // MARK: - Shorter history for long tasks

    func testLongHistoryIsShortenedButFactsAreKept() {
        XCTAssertEqual(ScreenAgentPrompt.compactHistory([]), "nothing yet")
        XCTAssertEqual(ScreenAgentPrompt.compactHistory(["Click “Reply”", "Press return"]), "Click “Reply”; Press return")

        var history = (1...10).map { "Click “Row \($0)”" } + ["Remember: Total: £600.00"] + (1...5).map { _ in "Scroll down" }
        history += (1...12).map { "Press \($0 % 2 == 0 ? "tab" : "return")" }
        let text = ScreenAgentPrompt.compactHistory(history)
        XCTAssertTrue(text.hasPrefix("earlier 15 steps (10× Click, 5× Scroll)"), text)
        XCTAssertTrue(text.contains("Remember: Total: £600.00"), "remembered facts are never shortened away")
        XCTAssertFalse(text.contains("Row 3"))
        XCTAssertEqual(text.components(separatedBy: "; ").filter { $0.hasPrefix("Press") }.count, 12, "the latest 12 steps in full")

        let long = String(repeating: "a", count: 500)
        XCTAssertLessThan(ScreenAgentPrompt.compactHistory(["Type “\(long)”"]).count, 200)
    }

    // MARK: - Task memory

    private func withMemory(_ body: () throws -> Void) rethrows {
        let suite = "BibblesTests.memory.\(UUID().uuidString)"
        let previous = ScreenPlanMemory.defaults
        ScreenPlanMemory.defaults = UserDefaults(suiteName: suite)!
        defer {
            ScreenPlanMemory.defaults.removePersistentDomain(forName: suite)
            ScreenPlanMemory.defaults = previous
        }
        try body()
    }

    func testAPlanThatWorkedIsReusedForTheSameRequestInTheSameApp() {
        withMemory {
            let plan = ScreenPlan(summary: "Dark mode on", steps: [
                .menu(["File", "Export as PDF…"]), .press("Save"), .toggle("Remember me", on: false),
                .choose("Country", option: "India"), .fill(field: "Email", value: "{{email}}"), .key("cmd+s", final: false),
                .save(folder: "Desktop", name: nil), .wait(500),
                .mac(AgentToolCall(name: "set_volume", input: ["action": .string("set"), "level": .number(40)]))
            ])
            let request = "Export this to PDF on my Desktop, country India"
            XCTAssertTrue(ScreenPlanMemory.remember(plan, app: "com.apple.Preview", request: request))
            XCTAssertEqual(ScreenPlanMemory.recall(app: "com.apple.Preview", request: "  export this to pdf on my desktop,   country india "),
                           ScreenPlan(summary: "Dark mode on", steps: plan.steps), "same words, any case or spacing")
            XCTAssertNil(ScreenPlanMemory.recall(app: "com.apple.TextEdit", request: request), "only in the same app")
            XCTAssertNil(ScreenPlanMemory.recall(app: "com.apple.Preview", request: "export this to PNG"))

            ScreenPlanMemory.forget(app: "com.apple.Preview", request: request)
            XCTAssertNil(ScreenPlanMemory.recall(app: "com.apple.Preview", request: request), "a plan that failed is forgotten")
        }
    }

    func testOnlySafeNameBasedPlansAreRemembered() {
        withMemory {
            let request = "reply to sam with hello and send it"
            let unsafe: [ScreenStep] = [
                .type("hello"), .click(x: 0.5, y: 0.5, label: "Reply", final: false), .clickItem(3, label: "Reply", final: false),
                .fill(field: "Name", value: "Mohit Singh"), .fill(field: "Name", value: "{{firstName}} Singh"),
                .key("return", final: true), .press("Send"), .choose("Country", option: "Germany"),
                .composeEmail(recipients: "sam@x.com", subject: nil, body: "hello"), .remember("Total: 5"),
                .mac(AgentToolCall(name: "open_website", input: ["url": .string("https://example.com")])),
                .scroll(direction: "down", amount: 3, x: nil, y: nil), .switchApp("Mail")
            ]
            for step in unsafe {
                XCTAssertFalse(ScreenPlanMemory.remember(ScreenPlan(summary: "", steps: [.menu(["Edit", "Copy"]), step]),
                                                         app: "com.apple.mail", request: request), "\(step)")
            }
            XCTAssertFalse(ScreenPlanMemory.remember(ScreenPlan(summary: "", steps: [.menu(["Edit", "Copy"])], done: false),
                                                     app: "com.apple.mail", request: request), "only plans that finished the task")
            XCTAssertTrue(ScreenPlanMemory.entries().isEmpty)

            XCTAssertTrue(ScreenPlanMemory.remember(ScreenPlan(summary: "", steps: [.fill(field: "Name", value: "{{firstName}} {{lastName}}")]),
                                                    app: "com.apple.Safari", request: "fill my name"))
            let stored = ScreenPlanMemory.entries().map { $0.key + $0.plan }.joined()
            XCTAssertFalse(stored.contains("fill my name"), "the request is stored only as a hash")
            XCTAssertFalse(stored.contains("Mohit"))
        }
    }

    func testTaskMemoryKeepsOnlyTheLatestPlans() {
        withMemory {
            for number in 0..<(ScreenPlanMemory.limit + 5) {
                ScreenPlanMemory.remember(ScreenPlan(summary: "", steps: [.press("Next")]), app: "com.apple.Safari", request: "task \(number)")
            }
            XCTAssertEqual(ScreenPlanMemory.entries().count, ScreenPlanMemory.limit)
            XCTAssertNotNil(ScreenPlanMemory.recall(app: "com.apple.Safari", request: "task \(ScreenPlanMemory.limit + 4)"))
            XCTAssertNil(ScreenPlanMemory.recall(app: "com.apple.Safari", request: "task 0"), "the oldest are dropped")
        }
    }

    // MARK: Shortcuts (the Notes "cmd+n" bug)

    func testShortcutsAreReadInAnySpellingAndQuitStaysBlocked() {
        for spelling in ["cmd+n", "Cmd+N", "⌘N", "command-n", "cmd n", "Command+N"] {
            XCTAssertEqual(ScreenKeys.parse(spelling)?.code, 45, spelling)
            XCTAssertEqual(ScreenKeys.parse(spelling)?.flags, .maskCommand, spelling)
        }
        XCTAssertEqual(ScreenKeys.parse("ctrl-shift-tab")?.flags, [.maskControl, .maskShift])
        XCTAssertEqual(ScreenKeys.parse("cmd+-")?.code, 27, "the minus key itself")
        for blocked in ["command+q", "Command-Q", "⌘Q", "cmd+backspace", "cmd+option+esc"] {
            XCTAssertNil(ScreenKeys.parse(blocked), blocked)
        }
    }

    func testAMisplacedShortcutIsRecovered() {
        let text = #"{"summary":"note","steps":[{"action":"key","notes":[{"keys":["cmd","n"],"ms":0}],"path":[]},"#
            + #"{"action":"key","path":["cmd","shift","n"]},{"action":"key","keys":["cmd","l"]},{"action":"key","keys":"cmd+q"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [.key("cmd+n", final: false), .key("cmd+shift+n", final: false), .key("cmd+l", final: false)])
        XCTAssertEqual(parsed.dropped.map(\.index), [3])
        XCTAssertEqual(parsed.dropped.first?.reason, "“cmd+q” is never pressed (it quits or forces something)")
    }

    @MainActor
    func testNothingIsTypedAfterASkippedStep() {
        // A skipped step before typing: the text would land in the wrong place (the note already open).
        let plan = ScreenPlan(summary: "", steps: [.fill(field: "Nickname", value: "Mo"),   // no such field: skipped
                                                   .type("1. Kerala vs Punjab"), .key("return", final: false)])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "write the matches in a new note", details: me)
        XCTAssertTrue(preview.lines.isEmpty)
        XCTAssertEqual(preview.dropped.map(\.index), [0, 1], "stops at the first step after the skipped one")
        XCTAssertTrue(preview.dropped[1].reason.contains("an earlier step was skipped"))
        XCTAssertTrue(preview.looksAgain, "and looks again instead of going on")
        // An unreadable step the parser dropped counts too; a sentence describing the next step doesn't.
        let unreadable = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.type("hello")]), snapshot: snapshot(),
                                                     request: "type hello", details: me,
                                                     dropped: [AgentDroppedStep(index: 0, reason: "“key” is missing an allowed key")])
        XCTAssertTrue(unreadable.lines.isEmpty)
        let sentence = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.type("hello")]), snapshot: snapshot(),
                                                   request: "type hello", details: me,
                                                   dropped: [AgentDroppedStep(index: 0, reason: "the planner wrote a sentence, not a step: “Type hello”")])
        XCTAssertEqual(sentence.lines.count, 1)
    }

    @MainActor
    func testStepsAfterOpeningAWebsiteWaitForTheNewWindow() {
        // "open sofascore on Safari and write the matches in a new note": cmd+n must not run while Safari is in front.
        let plan = ScreenPlan(summary: "", steps: [.mac(AgentToolCall(name: "open_website", input: ["url": .string("https://www.sofascore.com")])),
                                                   .key("cmd+n", final: false), .type("Kerala vs Punjab")], done: true)
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "open sofascore and write the matches in a new note",
                                                  details: me)
        XCTAssertEqual(preview.actions.count, 1, "only the website opens in this part")
        XCTAssertEqual(preview.lines.count, 1)
        XCTAssertTrue(preview.looksAgain, "Bibbles looks at the new window before planning the rest")
        XCTAssertTrue(preview.dropped.isEmpty, "nothing is skipped, only left for the next part")
    }

    // MARK: Collecting several things (the sofascore "5th match" bug)

    func testCoordinatesWrittenTogetherAreSplit() {
        let text = #"{"summary":"x","steps":[{"action":"click","x":[500,250],"label":"Upcoming"},"#
            + #"{"action":"click","x":"(120, 900)","label":"More"},{"action":"click","x":300,"label":"Lost y"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [.click(x: 0.5, y: 0.25, label: "Upcoming", final: false),
                                            .click(x: 0.12, y: 0.9, label: "More", final: false)])
        XCTAssertEqual(parsed.dropped.map(\.index), [2], "a single x with no y is still dropped")
    }

    @MainActor
    func testPlaceholderTextIsNotTyped() {
        XCTAssertEqual(ScreenPlanValidator.unreadPlaceholder(in: "4. Lokomotiva — (next match visible below)"), "visible below")
        XCTAssertEqual(ScreenPlanValidator.unreadPlaceholder(in: "5. (Not visible yet)"), "(not visible")
        for ordinary in ["1. Atalanta vs Genoa — 23:00 (Serie A, Italy)", "Venue TBD, see below", "Let's meet (next Monday)"] {
            XCTAssertNil(ScreenPlanValidator.unreadPlaceholder(in: ordinary), ordinary)
        }
        let plan = ScreenPlan(summary: "", steps: [.type("1. Atalanta vs Genoa\n2. (next match visible below)")])
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "write the next 5 matches", details: me)
        XCTAssertTrue(preview.lines.isEmpty)
        XCTAssertTrue(preview.dropped.first?.reason.contains("scroll to read it") == true)
    }

    // MARK: New note (Notes without switching apps)

    func testNewNoteStepsAreRead() {
        let text = #"{"summary":"x","steps":[{"action":"new_note","text":"Next 5 matches\n1. Atalanta vs Genoa"},"#
            + #"{"action":"create_note","body":"Shopping"},{"action":"new_note"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [.newNote("Next 5 matches\n1. Atalanta vs Genoa"), .newNote("Shopping")])
        XCTAssertEqual(parsed.dropped.first?.reason, "“new_note” is missing the note's text")
    }

    @MainActor
    func testNewNoteIsCheckedLikeTyping() {
        let good = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.newNote("Next 5 matches\n1. Atalanta vs Genoa")]),
                                               snapshot: snapshot(), request: "write them in a new note", details: me)
        XCTAssertEqual(good.lines.map(\.text), ["New note in Notes: “Next 5 matches · 1. Atalanta vs Genoa”"])
        let unread = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.newNote("5. (next match visible below)")]),
                                                 snapshot: snapshot(), request: "write them in a new note", details: me)
        XCTAssertTrue(unread.lines.isEmpty, "a placeholder is never written into a note")
    }

    func testBrowserPageItemsBecomeExactlyPlacedControls() throws {
        let json = #"{"w":1000,"h":700,"items":[{"k":"day","t":"Mon Dec 28 2026","x":100,"y":50,"w":40,"h":20,"c":false},"#
            + #"{"k":"weird","t":"IndiGo 6E 5123 ₹ 3,450","x":0,"y":200,"w":1000,"h":60,"c":null},{"k":"link","t":"  ","x":0,"y":0,"w":5,"h":5}],"#
            + #""text":"From\nMumbai"}"#
        let page = try XCTUnwrap(BrowserPage.parse(json))
        XCTAssertEqual(page.items.map(\.kind), ["day", "item"], "unknown kinds become items; nameless ones are left out")
        XCTAssertEqual(page.text, "From\nMumbai")
        // A page zoomed to 125%: 1000 CSS px shown in 1250 points, the page starting 100 points down.
        let controls = page.controls(in: CGRect(x: 0, y: 100, width: 1250, height: 875))
        XCTAssertEqual(controls.first?.center, CGPoint(x: 150, y: 175))
        XCTAssertEqual(controls.first?.role, "web:day")
        XCTAssertEqual(controls.first?.isOn, false)
        XCTAssertEqual(ScreenAX.kind("web:day"), "page day")
        XCTAssertNil(BrowserPage.parse("not json"))
    }

    func testThePageReplacesWhatAccessibilitySawInsideIt() throws {
        let page = try XCTUnwrap(BrowserPage.parse(#"{"w":1000,"h":700,"items":[{"k":"button","t":"Search","x":10,"y":10,"w":80,"h":20}],"text":"Search"}"#))
        var shot = snapshot(controls: [ScreenControl(role: "AXButton", title: "Back", isOn: nil, options: [], center: CGPoint(x: 20, y: 40)),
                                       ScreenControl(role: "AXLink", title: "Search", isOn: nil, options: [], center: CGPoint(x: 50, y: 120)),
                                       ScreenControl(role: "AXLink", title: "Far below", isOn: nil, options: [], center: nil)])
        shot.usePage(page, webArea: CGRect(x: 0, y: 100, width: 1000, height: 700))
        XCTAssertEqual(shot.controls.map(\.title), ["Search", "Back", "Far below"])
        XCTAssertEqual(shot.controls.first?.role, "web:button")
        XCTAssertTrue(shot.describe(details: me).contains("Visible page text (read by the browser, exact):\nSearch"))
    }

    @MainActor
    func testPageItemsAreClickedAtTheirSpot() throws {
        var shot = snapshot()
        shot.controls = [ScreenControl(role: "web:day", title: "Mon Dec 28 2026", isOn: nil, options: [], center: CGPoint(x: 150, y: 175))]
        let preview = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.clickItem(1, label: "Mon Dec 28 2026", final: false)]),
                                                  snapshot: shot, request: "flights on 28 dec", details: me)
        guard case .click(let point, let label, _)? = preview.actions.first else { return XCTFail("click") }
        XCTAssertEqual(point, CGPoint(x: 150, y: 175))
        XCTAssertEqual(label, "", "a page item is clicked at its spot, never searched for by name")
    }

    func testTheRequestCarriesTodaysDate() {
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current, year: 2026, month: 12, day: 15, hour: 12).date!
        XCTAssertTrue(ScreenAgentPrompt.user(request: "flights on 28 dec", snapshot: "S", today: date).contains("Today: Tuesday 15 December 2026"))
    }

    func testFileStepsAreRead() {
        let text = #"{"summary":"x","done":false,"steps":[{"action":"list_files","folder":"Downloads","kind":"pdf"},"#
            + #"{"action":"read_file","name":"Invoice.pdf","folder":"Downloads"},{"action":"mkdir","name":"Invoices","folder":"Desktop"},"#
            + #"{"action":"copy_files","files":["a.pdf","b.pdf"],"to":"Desktop/Invoices"},{"action":"move","files":"c.pdf","to":"Desktop"},"#
            + #"{"action":"rename","name":"IMG_1.jpg","new_name":"Goa.jpg"},{"action":"convert_images","files":["a.heic"],"to":"jpg","max_size":1600},"#
            + #"{"action":"write_file","name":"Plan.md","text":"Plan: day 1"},{"action":"calc","expression":"2+2"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(text).plan?.steps, [
            .file(.listFiles(folder: "Downloads", kind: "pdf")),
            .file(.readFile(name: "Invoice.pdf", folder: "Downloads")),
            .file(.makeFolder(name: "Invoices", folder: "Desktop")),
            .file(.moveFiles(names: ["a.pdf", "b.pdf"], folder: nil, to: "Desktop/Invoices", copy: true)),
            .file(.moveFiles(names: ["c.pdf"], folder: nil, to: "Desktop", copy: false)),
            .file(.renameFile(name: "IMG_1.jpg", folder: nil, newName: "Goa.jpg")),
            .file(.convertImages(names: ["a.heic"], folder: nil, format: "jpg", maxSize: 1600)),
            .file(.writeFile(name: "Plan.md", folder: nil, text: "Plan: day 1")),
            .file(.calculate("2+2"))
        ])
        let steps = (ScreenPlanParser.strictSchema["properties"] as? [String: Any])?["steps"] as? [String: Any]
        let stepFields = (steps?["items"] as? [String: Any])?["properties"] as? [String: Any]
        XCTAssertNotNil(stepFields?["new_name"])
        XCTAssertNotNil(stepFields?["files"])
    }

    func testATextFileIsWrittenAndOpenedInOneLook() {
        let poem = URL(fileURLWithPath: "/Users/me/Desktop/poem 2.txt")
        let planned = [(asked: "poem.txt", url: poem)]
        XCTAssertEqual(ScreenPlanValidator.plannedWrite("poem.txt", in: planned), poem)
        XCTAssertEqual(ScreenPlanValidator.plannedWrite("Poem", in: planned), poem)
        XCTAssertNil(ScreenPlanValidator.plannedWrite("letter.txt", in: planned))
        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(ScreenGuide.files.text.contains("Never open TextEdit to type it there"))
        XCTAssertTrue(prompt.contains(#"set_brightness {"action":"set|up|down","level":0-100}"#))
    }

    @MainActor
    func testStepsThatGiveDataEndTheAnswer() {
        // A sum and a web search may go together; the table that needs them waits for the next look.
        let plan = ScreenPlan(summary: "", steps: [.file(.calculate("4250 * 3")), .lookUp("GST rate India"),
                                                   .makeTable(ScreenTableSpec(title: "T", rows: [["a"]]))], done: true)
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "total with gst in a table", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Calculate 4250 * 3", "Look up on the web: “GST rate India”"])
        XCTAssertTrue(preview.looksAgain)
        XCTAssertFalse(preview.needsApproval)
        XCTAssertTrue(preview.actions.allSatisfy(\.isOffScreen))
        // A sum Bibbles can't work out is skipped, with why.
        let bad = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.file(.calculate("18% of the total"))]),
                                              snapshot: snapshot(), request: "x", details: me)
        XCTAssertTrue(bad.isEmpty)
        XCTAssertEqual(bad.dropped.first?.reason, "Bibbles couldn't work out “18% of the total”")
    }

    func testExactSums() {
        XCTAssertEqual(ScreenCalculator.evaluate("(4250 * 3) * 1.18").map(ScreenCalculator.format), "15045")
        XCTAssertEqual(ScreenCalculator.evaluate("₹4,250 + 750"), 5_000)
        XCTAssertEqual(ScreenCalculator.evaluate("200 * 18%"), 36)
        XCTAssertEqual(ScreenCalculator.evaluate("7 × 6 ÷ 2 − 1"), 20)
        XCTAssertNil(ScreenCalculator.evaluate("1/0"))
        XCTAssertNil(ScreenCalculator.evaluate("2 +"))
        XCTAssertNil(ScreenCalculator.evaluate("18% of the total"))
        XCTAssertEqual(ScreenCalculator.format(1.0 / 3), "0.333333")
    }

    func testFileResultsAreKeptForTheNextLook() {
        let text = "Text of “Invoice.pdf”: " + String(repeating: "a", count: 5_000)
        let history = (0..<20).map { "Press “Next” \($0)" }
        let compact = ScreenAgentPrompt.compactHistory([text, "Calculated: 2+2 = 4"] + history)
        XCTAssertTrue(compact.contains(text))
        XCTAssertTrue(compact.contains("Calculated: 2+2 = 4"))
    }

    func testTheTaskPlanIsRead() {
        let text = #"{"summary":"x","checklist":["Open MakeMyTrip in Safari"," Search Mumbai to Pune ",""],"working_on":1,"done":false,"steps":[]}"#
        let plan = ScreenPlanParser.parse(text).plan
        XCTAssertEqual(plan?.checklist, ["Open MakeMyTrip in Safari", "Search Mumbai to Pune"])
        XCTAssertEqual(plan?.workingOn, 1)
        // Items as objects, a numbered string, the number as text; strict mode's nulls read as nothing.
        XCTAssertEqual(ScreenPlanParser.checklist(from: [["step": "Open"], ["title": "Search"]]), ["Open", "Search"])
        XCTAssertEqual(ScreenPlanParser.checklist(from: "1. Open\n2) Search\n- Read"), ["Open", "Search", "Read"])
        XCTAssertEqual(ScreenPlanParser.parse(#"{"summary":"x","working_on":"2","steps":[]}"#).plan?.workingOn, 2)
        let none = ScreenPlanParser.parse(#"{"summary":"x","checklist":null,"working_on":null,"steps":[]}"#).plan
        XCTAssertEqual(none?.checklist, [])
        XCTAssertNil(none?.workingOn)
        XCTAssertNotNil((ScreenPlanParser.strictSchema["properties"] as? [String: Any])?["checklist"])
        XCTAssertEqual((ScreenPlanParser.strictSchema["required"] as? [String])?.contains("working_on"), true)
    }

    func testTheTaskPlanIsTickedOff() {
        var list = ScreenChecklist()
        var first = ScreenPlan(summary: "", steps: [], done: false)
        first.checklist = ["Open MakeMyTrip", "Search flights", "Read 5 flights", "Make the table"]
        first.workingOn = 1
        list.update(with: first)
        XCTAssertEqual((0..<4).map(list.state(of:)), [.now, .waiting, .waiting, .waiting])
        // Later answers only move the mark; the list stays.
        var later = ScreenPlan(summary: "", steps: [], done: false)
        later.workingOn = 3
        list.update(with: later)
        XCTAssertEqual((0..<4).map(list.state(of:)), [.done, .done, .now, .waiting])
        XCTAssertEqual(list.doneCount, 2)
        XCTAssertEqual(list.forPlanner, "1. [done] Open MakeMyTrip; 2. [done] Search flights; 3. [now] Read 5 flights; 4. [to do] Make the table")
        // A number past the end stays on the last item; a one-item list isn't a plan.
        later.workingOn = 9
        list.update(with: later)
        XCTAssertEqual(list.state(of: 3), .now)
        later.checklist = ["Only one"]
        list.update(with: later)
        XCTAssertEqual(list.items.count, 4)
        // Stopped: the current item went wrong.
        var stopped = list
        stopped.stop()
        XCTAssertEqual(stopped.state(of: 3), .failed)
        XCTAssertTrue(stopped.forPlanner.contains("4. [went wrong] Make the table"))
        // Finished: all ticked.
        list.complete()
        XCTAssertEqual((0..<4).map(list.state(of:)), [.done, .done, .done, .done])
        XCTAssertEqual(list.doneCount, 4)
        // A new list (the plan changed) starts again from its first item.
        var changed = ScreenPlan(summary: "", steps: [], done: false)
        changed.checklist = ["Open Google Flights", "Search", "Make the table"]
        var redo = ScreenChecklist()
        redo.update(with: first)
        redo.update(with: changed)
        XCTAssertEqual(redo.items.first, "Open Google Flights")
        XCTAssertEqual(redo.state(of: 0), .now)
    }

    func testThePlannerSeesTheTaskPlan() {
        XCTAssertTrue(ScreenAgentPrompt.user(request: "r", snapshot: "S").contains("Task plan: none yet"))
        var list = ScreenChecklist()
        var plan = ScreenPlan(summary: "", steps: [], done: false)
        plan.checklist = ["Open", "Search"]
        plan.workingOn = 2
        list.update(with: plan)
        XCTAssertTrue(ScreenAgentPrompt.user(request: "r", snapshot: "S", checklist: list)
            .contains("Task plan: 1. [done] Open; 2. [now] Search"))
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("\"checklist\""))
    }

    func testLookUpAndMakeTableStepsAreRead() {
        let text = #"{"summary":"x","done":false,"steps":[{"action":"web_search","query":"Real Madrid last 5 matches"},"#
            + #"{"action":"make_table","title":"Real Madrid","app":"Excel","rows":[["Date","Score",""],["13 Dec 2026","5–0"]],"#
            + #""subtitle":"All competitions","sources":["ESPN","LaLiga.com"]}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(text).plan?.steps, [.lookUp("Real Madrid last 5 matches"),
                                                                 .makeTable(ScreenTableSpec(title: "Real Madrid", rows: [["Date", "Score"], ["13 Dec 2026", "5–0"]],
                                                                                            app: "Excel", subtitle: "All competitions",
                                                                                            sources: ["ESPN", "LaLiga.com"]))])
    }

    @MainActor
    func testNothingIsPlannedAfterALookUp() {
        let plan = ScreenPlan(summary: "", steps: [.lookUp("Real Madrid last 5 matches"),
                                                   .makeTable(ScreenTableSpec(title: "T", rows: [["a"]]))], done: true)
        let preview = ScreenPlanValidator.preview(plan, snapshot: snapshot(), request: "table of real madrid matches", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Look up on the web: “Real Madrid last 5 matches”"])
        XCTAssertTrue(preview.looksAgain, "the table is made on the next look, with what was found")
    }

    func testTablesFromEveryShapeThePlannerWrites() {
        XCTAssertEqual(ScreenTable.rows(from: [["Date", "Score"], ["9 Dec", 4]] as [Any]), [["Date", "Score"], ["9 Dec", "4"]])
        XCTAssertEqual(ScreenTable.rows(from: [["Date": "13 Dec", "Score": "5–0"], ["Date": "9 Dec", "Opp": "Arsenal"]] as [Any]),
                       [["Date", "Score", "Opp"], ["13 Dec", "5–0", ""], ["9 Dec", "", "Arsenal"]])
        XCTAssertEqual(ScreenTable.rows(from: "Date, Score\n13 Dec, 5-0\n\n"), [["Date", "Score"], ["13 Dec", "5-0"]])
        XCTAssertEqual(ScreenTable.rows(from: [["a"]] as [Any], header: ["H1", "H2"] as [Any]), [["H1", "H2"], ["a", ""]])
        XCTAssertEqual([1, 6, 26, 27].map(ScreenTable.columnLetters), ["A", "F", "Z", "AA"])
        XCTAssertTrue(ScreenTable.excelScript(ScreenTableSpec(title: "T", rows: [["Date", "Score"], ["13 Dec", "5–0"]]))
            .contains(#"set value of range "A5:B6" of theSheet to {{"DATE", "SCORE"}, {"13 Dec", "5–0"}}"#))
        XCTAssertEqual(ScreenTable.target(preferred: nil, hasExcel: true, hasNumbers: true), .excel)
        XCTAssertEqual(ScreenTable.target(preferred: "Numbers", hasExcel: true, hasNumbers: true), .numbers)
        XCTAssertEqual(ScreenTable.target(preferred: "Excel", hasExcel: false, hasNumbers: false), .csv)
        XCTAssertEqual(ScreenTable.csv([["a,b", "c"]]), "\"a,b\",c\n")
    }

    /// 25 Dec: a new sheet was added for a table, and the table came in another file.
    func testATableGoesInTheEmptySheetInFront() {
        let spec = ScreenTableSpec(title: "T", rows: [["A"], ["1"]])
        let new = ScreenTable.excelScript(spec), here = ScreenTable.excelScript(spec, here: true)
        XCTAssertTrue(new.contains("make new workbook"))
        XCTAssertTrue(new.contains("set name of theSheet"))
        XCTAssertFalse(here.contains("make new workbook"))
        XCTAssertTrue(here.contains("set theSheet to active sheet\n"))
        XCTAssertFalse(here.contains("set name of theSheet"), "the user's sheet keeps its name")
        XCTAssertTrue(ScreenTable.numbersScript(spec).contains("make new document"))
        XCTAssertFalse(ScreenTable.numbersScript(spec, here: true).contains("make new document"))
    }

    func testEachColumnIsStyledByWhatItHolds() {
        XCTAssertEqual(ScreenTable.kind(header: "Result", values: ["W", "L", "D"]), .status)
        XCTAssertEqual(ScreenTable.kind(header: "Status", values: ["Paid", "Unpaid", ""]), .status)
        XCTAssertEqual(ScreenTable.kind(header: "Date", values: ["13 Dec 2026", "9 Dec 2026"]), .date)
        XCTAssertEqual(ScreenTable.kind(header: "Price", values: ["₹ 3,450", "₹12,999", "4.5%"]), .number)
        XCTAssertEqual(ScreenTable.kind(header: "Score", values: ["5–0", "4–2"]), .short)
        XCTAssertEqual(ScreenTable.kind(header: "Opponent", values: ["Osasuna", "Athletic Club"]), .text)
        XCTAssertEqual(ScreenTable.sheetName("Real Madrid: last 5 [all]"), "Real Madrid  last 5  all")
        // 21 Dec: Flipkart ratings ("3.9") showed as "3 Jan 1900". Ratings and decimals are numbers; sizes are text.
        XCTAssertEqual(ScreenTable.kind(header: "Rating", values: ["3.9", "4.2", "N/A", "4.2", "4.2"]), .number)
        XCTAssertNotEqual(ScreenTable.kind(header: "Display", values: ["15.6 inch", "15.6 inch", "14 inch", "16 inch", "14 inch"]), .date)
        for date in ["13 Dec", "Dec 13, 2026", "13/12/2026", "2026-12-13", "1 Sept 2026"] { XCTAssertTrue(ScreenTable.isDate(date), date) }
        for value in ["3.9", "6.94", "14 inch", "8 GB", "5–0"] { XCTAssertFalse(ScreenTable.isDate(value), value) }
    }

    /// 21 Dec: "…in Numbers" was made in Excel. The user's own words decide.
    func testNumbersIsUsedWhenTheUserAsksForIt() {
        for request in ["Make a table of the first 50 elements in Numbers", "use the Numbers app", "numbers mein table bana do"] {
            XCTAssertTrue(ScreenTable.asksForNumbers(request), request)
        }
        for request in ["Make a table of phone numbers", "make a table with numbers", "Make an Excel table"] {
            XCTAssertFalse(ScreenTable.asksForNumbers(request), request)
        }
    }

    func testTheDateIsShownOnceUnderTheTitle() {
        let date = Date(timeIntervalSince1970: 1_797_811_200)
        let today = ScreenTable.shortDate(date)
        let script = ScreenTable.excelScript(ScreenTableSpec(title: "T", rows: [["A"], ["1"]], subtitle: "Sorted by price · " + today), today: date)
        XCTAssertEqual(script.components(separatedBy: today).count - 1, 1, "the planner's subtitle already has today's date")
    }

    func testTheSheetIsLaidOutWithTitleTableAndFooter() {
        let spec = ScreenTableSpec(title: "Real Madrid – Last 5", rows: [["Date", "Result"], ["13 Dec 2026", "W"], ["9 Dec 2026", "L"]],
                                   subtitle: "All competitions", note: "Score shows Real Madrid's goals first.", sources: ["ESPN"])
        let layout = ScreenTable.Layout(spec: spec)
        XCTAssertEqual(layout.lastData, 7)
        XCTAssertEqual(layout.noteRow, 9)
        XCTAssertEqual(layout.sourcesRow, 10)
        let date = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current, year: 2026, month: 12, day: 15, hour: 12).date!
        let script = ScreenTable.excelScript(spec, today: date)
        XCTAssertTrue(script.contains(#"set value of range "A2" of theSheet to "All competitions  ·  Made by Bibbles  ·  15 Dec 2026""#))
        XCTAssertTrue(script.contains(#"set value of range "A10" of theSheet to "Sources: ESPN""#))
        XCTAssertTrue(script.contains(#"set color of interior object of range "B6" of theSheet to {225, 246, 235}"#), "a win is green")
        XCTAssertTrue(script.contains(#"set color of interior object of range "B7" of theSheet to {253, 231, 236}"#), "a loss is red")
        // Every bit of styling is optional: if Excel refuses one, the table is still made.
        XCTAssertEqual(script.components(separatedBy: "try\n").count, script.components(separatedBy: "end try").count)
    }

    func testWhatTheWebFoundIsKeptInFull() {
        let found = "Found on the web for “Real Madrid”: " + String(repeating: "13 Dec RMA 5-0 OSA; ", count: 40)
        let history = [found] + (1...14).map { "Click “Step \($0)”" }
        XCTAssertTrue(ScreenAgentPrompt.compactHistory(history).contains(String(found.prefix(600))))
    }

    func testCopyToNoteStepsAreRead() {
        let text = #"{"summary":"x","steps":[{"action":"copy_to_note","title":"df data"},"#
            + #"{"action":"export_to_note","select_all":false},{"action":"copy_to_note","title":"  "}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(text).plan?.steps, [.copyToNote(title: "df data", selectAll: true),
                                                                 .copyToNote(title: nil, selectAll: false),
                                                                 .copyToNote(title: nil, selectAll: true)])
    }

    @MainActor
    func testCopyToNoteIsPreviewed() {
        let preview = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.copyToNote(title: "df data", selectAll: true)]),
                                                  snapshot: snapshot(), request: "export the df sheet to notes", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Copy everything into a new note: “df data”"])
    }

    func testCopiedSpreadsheetBecomesNoteText() {
        XCTAssertEqual(ScreenCopiedText.note(title: nil, copied: "Name\tAge\t\r\nAsha\t31\t\r\n\r\n", appName: "Microsoft Excel"),
                       "Copied from Microsoft Excel\nName | Age\nAsha | 31")
        XCTAssertEqual(ScreenCopiedText.note(title: "df", copied: "Hello\n  world  ", appName: nil), "df\nHello\nworld")
        XCTAssertNil(ScreenCopiedText.note(title: nil, copied: " \n\t\n", appName: "Excel"))
        let long = ScreenCopiedText.note(title: "df", copied: String(repeating: "a", count: ScreenCopiedText.maxCharacters + 10), appName: nil)
        XCTAssertTrue(long?.hasSuffix("(cut at \(ScreenCopiedText.maxCharacters) characters)") ?? false)
    }

    func testNoteHTMLAndAppleScriptEscaping() {
        XCTAssertEqual(ScreenExecutor.noteHTML("Matches\n1. A <vs> B & C\n\nEnd"),
                       "<div><b>Matches</b></div><div>1. A &lt;vs&gt; B &amp; C</div><div><br></div><div>End</div>")
        XCTAssertEqual(ScreenExecutor.appleScriptString(#"say "hi" \ bye"#), #"say \"hi\" \\ bye"#)
    }

    func testSearchBoxesMayAddAWordOrADate() {
        let request = ToolGateText.fold("open makemytrip on safari and search for flight from delhi to pune on 16dec and write the first 5 flights on notes")
        for value in ["New Delhi", "Pune, India", "16 Dec 2026", "Tue, 16 Dec", "DEL - New Delhi"] {
            XCTAssertTrue(ScreenPlanValidator.isCloseToRequest(value, request: request), value)
        }
        for value in ["John Smith", "Mumbai", "9876543210", "4111 1111 1111 1111", "hunter2"] {
            XCTAssertFalse(ScreenPlanValidator.isCloseToRequest(value, request: request), value)
        }
        XCTAssertEqual(ScreenPlanValidator.searchWords("16dec, 2026"), ["16", "dec", "2026"])
        if case .failure = ScreenPlanValidator.resolve("New Delhi", details: MyDetails(), request: request,
                                                        closeWordsAllowed: true) {
            XCTFail("a search box may add a word")
        }
        if case .success = ScreenPlanValidator.resolve("New Delhi", details: MyDetails(), request: request) {
            XCTFail("other fields stay strict")
        }
    }

    func testSearchSuggestionsMatchThePlaceOnly() {
        XCTAssertEqual(ScreenSuggestion.score("New Delhi, India", typed: "NEW DELHI"), 2)
        XCTAssertEqual(ScreenSuggestion.score("New Delhi, India", typed: "Delhi"), 1)
        XCTAssertEqual(ScreenSuggestion.score("Pune (PNQ)", typed: "pune"), 2)
        XCTAssertEqual(ScreenSuggestion.score("Delhi - Indira Gandhi International", typed: "delhi"), 2)
        // A longer search would change what the user asked for.
        XCTAssertNil(ScreenSuggestion.score("new delhi weather", typed: "new delhi"))
        XCTAssertNil(ScreenSuggestion.score("Pune to Bangalore Flights, Fares", typed: "pune"))
        XCTAssertNil(ScreenSuggestion.score("Punekar Hotels", typed: "pune"))
        XCTAssertNil(ScreenSuggestion.score("Jaipur, India", typed: "new delhi"))

        let box = CGRect(x: 175, y: 95, width: 220, height: 30)
        XCTAssertTrue(ScreenSuggestion.isNear(CGRect(x: 180, y: 150, width: 200, height: 24), box: box))
        XCTAssertFalse(ScreenSuggestion.isNear(CGRect(x: 180, y: 40, width: 200, height: 24), box: box))
        XCTAssertFalse(ScreenSuggestion.isNear(CGRect(x: 900, y: 150, width: 200, height: 24), box: box))
        XCTAssertFalse(ScreenSuggestion.isNear(CGRect(x: 180, y: 700, width: 200, height: 24), box: box))

        XCTAssertTrue(ScreenSuggestion.worthPicking("New Delhi"))
        XCTAssertTrue(ScreenSuggestion.worthPicking("Pune"))
        // A number, a cell or range, or a formula has no list to pick from: no wait for one.
        for typed in ["50000", "-1.5%", "$1,200", "D2:D7", "$A$1", "Sheet2!D2:D7", "=SUM(A1:A9)", "AB12"] {
            XCTAssertFalse(ScreenSuggestion.worthPicking(typed), typed)
        }
        XCTAssertFalse(ScreenSuggestion.worthPicking("bob@example.com"))
        XCTAssertFalse(ScreenSuggestion.worthPicking("Hi Bob,\nsee you soon"))
    }

    func testBrowsersSendOnlyUsefulMenus() {
        let menus: [(path: [String], enabled: Bool)] = [
            (["Safari", "About Safari"], true), (["File", "New Tab"], true), (["File", "Open Location…"], true),
            (["Edit", "Find", "Find…"], true), (["Window", "Merge All Windows"], true), (["View", "Reload Page"], true),
        ]
        XCTAssertEqual(ScreenSnapshot.browserMenus(menus).map { $0.path.last ?? "" },
                       ["New Tab", "Open Location…", "Find…", "Reload Page"])
        var snapshot = ScreenSnapshot(appName: "Safari", menus: menus, controls: [], fields: [])
        XCTAssertTrue(snapshot.describe(details: MyDetails()).contains("About Safari"))
        snapshot.isBrowser = true
        XCTAssertFalse(snapshot.describe(details: MyDetails()).contains("About Safari"))
    }

    /// 22 Dec: the menu bar as one line per menu (DaVinci Resolve's was about 3,000 tokens a look), and the items the
    /// task names shown when the menu bar is longer than what is described.
    func testMenusAreOneLinePerMenuWithTheNamedItemsFirst() {
        let menus: [(path: [String], enabled: Bool)] = [
            (["Edit", "Undo"], true), (["Edit", "Paste"], false), (["Edit", "Find", "Find…"], true), (["Edit", "Find", "Find Next"], true),
            (["Edit", "Select All"], true), (["Clip", "Clip Color", "Orange"], true), (["Clip", "Change Clip Speed…"], true),
        ]
        XCTAssertEqual(ScreenMenuLines.lines(menus, limit: 250), [
            "Edit: Undo | Paste (greyed) | Find ▸ (Find… | Find Next) | Select All",
            "Clip: Clip Color ▸ Orange | Change Clip Speed…",
        ])
        let words = ScreenMenuLines.words("set the clip speed to 150% and zoom to 1.2")
        XCTAssertTrue(words.contains("speed") && words.contains("clip") && !words.contains("set") && !words.contains("150"))
        XCTAssertEqual(ScreenMenuLines.lines(menus, words: words, limit: 1), ["Clip: Change Clip Speed…"],
                       "past the limit: the item the task's words name most")
        XCTAssertEqual(ScreenMenuLines.lines(menus, words: words, limit: 3), ["Edit: Undo", "Clip: Clip Color ▸ Orange | Change Clip Speed…"],
                       "the named items, then the first ones, in menu bar order")
        var snapshot = ScreenSnapshot(appName: "DaVinci Resolve", menus: menus, controls: [], fields: [])
        snapshot.menuLimit = 1
        snapshot.menuWords = words
        let text = snapshot.describe(details: MyDetails())
        XCTAssertTrue(text.contains("Menus (part of a long menu bar"))
        XCTAssertTrue(text.contains("Clip: Change Clip Speed…"))
        XCTAssertEqual(ScreenMenuLines.cleaned(["File", "Import ▸ (Media…", "Paste (greyed)"]), ["File", "Import", "Media…", "Paste"])
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("\"Menus\" lists one menu per line"))
    }

    /// A menu item written under another menu, a greyed one after the click that selects its item, and one past the
    /// part of a long menu bar that was read (22 Dec, asked for: commands before panels and drags).
    @MainActor
    func testAMenuCommandIsFoundByItsName() {
        let menus: [(path: [String], enabled: Bool)] = [
            (["Edit", "Change Clip Speed…"], true), (["Clip", "Change Clip Speed…"], true),
            (["Timeline", "Append to End of Timeline"], false), (["File", "Import", "Media…"], true),
        ]
        let request = "put the clip on the timeline and set its speed to 150"
        let plan = ScreenPlan(summary: "", steps: [.menu(["Clip", "Change Clip Speed..."]), .menu(["File", "Media…"])])
        let found = ScreenPlanValidator.preview(plan, snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertEqual(found.lines.map(\.text), ["Choose Clip ▸ Change Clip Speed…", "Choose File ▸ Import ▸ Media…"],
                       "“...” and “…” match; a level left out")
        let moved = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.menu(["Media…"])]), snapshot: snapshot(menus: menus),
                                                request: request, details: me)
        XCTAssertEqual(moved.lines.map(\.text), ["Choose File ▸ Import ▸ Media…"], "the only item with that name")
        let both = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.menu(["View", "Change Clip Speed…"])]),
                                               snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertTrue(both.lines.isEmpty, "two items with that name, under other menus: not guessed")
        let greyed = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.menu(["Timeline", "Append to End of Timeline"])]),
                                                 snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertEqual(greyed.dropped.first?.reason, "“Append to End of Timeline” is greyed out right now")
        let selected = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.key("cmd+a", final: false),
                                                                                  .menu(["Timeline", "Append to End of Timeline"])]),
                                                   snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertEqual(selected.lines.last?.text, "Choose Timeline ▸ Append to End of Timeline", "the step before may select its item")
        var cut = snapshot(menus: menus)
        cut.menusCut = true
        let unread = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.menu(["Fusion", "Reset Composition"])]),
                                                 snapshot: cut, request: request, details: me)
        XCTAssertEqual(unread.lines.map(\.text), ["Choose Fusion ▸ Reset Composition"], "looked for when it runs")
        XCTAssertTrue(ScreenStepRecovery.recovers("couldn't find Fusion ▸ Reset Composition in the menus", stoppedByUser: false,
                                                  inARow: ScreenStepRecovery.maxInARow), "not there: like a skipped step")
        XCTAssertFalse(ScreenStepRecovery.countsInARow("couldn't find Fusion ▸ Reset Composition in the menus"))
        XCTAssertTrue(ScreenStepRecovery.countsInARow("couldn't choose Reset Composition"))
        let unknown = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.menu(["Fusion", "Reset Composition"])]),
                                                  snapshot: snapshot(menus: menus), request: request, details: me)
        XCTAssertTrue(unknown.lines.isEmpty)
    }

    /// 22 Dec: the first look of two DaVinci Resolve tasks couldn't be used (a paid look asked again).
    func testOpeningAnAppWrittenAsItsOwnActionIsRead() {
        let text = #"{"summary":"","done":false,"steps":[{"action":"open_app","name":"DaVinci Resolve"},"#
            + #"{"action":"mac","tool":"open_app","name":"Mail"},{"action":"navigate","url":"https://example.com"},"#
            + #"{"action":"attach","path":"~/Desktop/Videos/test files.mov"}]}"#
        let parsed = ScreenPlanParser.parse(text)
        XCTAssertEqual(parsed.plan?.steps, [
            .mac(AgentToolCall(name: "open_app", input: ["name": .string("DaVinci Resolve")])),
            .mac(AgentToolCall(name: "open_app", input: ["name": .string("Mail")])),
            .mac(AgentToolCall(name: "open_website", input: ["url": .string("https://example.com")])),
            .attach(name: "test files.mov", folder: "Desktop"),
        ])
        XCTAssertTrue(parsed.dropped.isEmpty)
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["action": "fly"])), "unknownAction")
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: "I will click Save")), "sentence")
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["action": "attach"])), "missing:attach")
        // A step without an action: the fields it had, by name from Bibbles' own list only.
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["target": "Save"])), "noAction:target")
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["x": 500, "y": 200, "label": "Volume"] as [String: Any])),
                       "noAction:label+x+y")
        // Any other name: a short code of it, never the name (22 Dec: "noAction:other" said nothing).
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["my secret words": 1, "keys": "cmd+a"] as [String: Any])),
                       "noAction:keys+other#59b8")
        XCTAssertEqual(ScreenPlanParser.nameCode("my secret words"), "59b8")
        XCTAssertEqual(ScreenPlanParser.nameCode("x"), "5087")
        // An action written as a field, and the new names.
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["drag": ["from": 1] as [String: Any]] as [String: Any])),
                       "noAction:drag")
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: ["reasoning": "r", "selector": "s"])),
                       "noAction:reasoning+selector")
        XCTAssertEqual(ScreenPlanParser.reasonKind(ScreenPlanParser.problem(with: [String: Any]())), "noAction")
    }

    /// 22 Dec: "test files" kept the files guide (~590 tokens) in all 23 looks of a DaVinci Resolve task, and an
    /// Import window brought the email guide and a look asked again.
    func testAGuideNoStepUsesLeavesTheMessages() {
        XCTAssertNil(ScreenGuide.guide(for: .attach(name: "test files", folder: "Desktop")))
        XCTAssertEqual(ScreenGuide.wanted(request: "import the test files from the desktop"), [.files])
        let parts = ["Import the test files", "Put the clip on the timeline", "Set the speed to 150%"]
        XCTAssertFalse(ScreenGuide.leaving(partsLeft: parts).contains(.files), "a part still to do names files")
        XCTAssertTrue(ScreenGuide.leaving(partsLeft: Array(parts.dropFirst())).contains(.files))
        XCTAssertTrue(ScreenGuide.leaving(partsLeft: []).isEmpty, "no task plan: every guide stays")
        XCTAssertFalse(ScreenGuide.leaving(partsLeft: ["Email the total to Sam"]).contains(.email))
        var use = ScreenGuideUse<ScreenGuide>()
        let request: Set<ScreenGuide> = [.files, .email]
        let leaving = ScreenGuide.leaving(partsLeft: Array(parts.dropFirst()))
        var shown: [Set<ScreenGuide>] = []
        for round in 1...6 {
            shown.append(use.guides(round: round, request: request, app: round >= 3 ? [.office] : [], leaving: leaving))
            if round == 2 { use.used([.files], round: 2) }
        }
        XCTAssertEqual(shown[0], [.files, .email])
        XCTAssertEqual(shown[4], [.files, .email, .office], "used in look 2: still in look 5")
        XCTAssertEqual(shown[5], [.email, .office], "unused for 3 looks: gone; the app's and the email guide stay")
        var checklist = ScreenChecklist()
        checklist.update(with: ScreenPlan(summary: "", steps: [], checklist: parts, workingOn: 2))
        XCTAssertEqual(checklist.partsLeft, Array(parts.dropFirst()))
    }

    func testClaudeKeepsTheInstructionsCached() throws {
        DeveloperKeychain.testOverride = [.openrouter: "or", .anthropic: "an"]
        defer { DeveloperKeychain.testOverride = nil }
        let gpt = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt5Mini, system: "S", user: "U"))
        let marked = (gpt["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]
        XCTAssertEqual(marked?.first?["text"] as? String, "S")
        XCTAssertNotNil(marked?.first?["cache_control"], "every model's instructions are marked, by default")
        let claude = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.haiku55, system: "S", user: "U"))
        let system = claude["system"] as? [[String: Any]]
        XCTAssertEqual(system?.first?["text"] as? String, "S")
        XCTAssertNotNil(system?.first?["cache_control"])
    }

    func testGeminiGetsTheInstructionsFirstTheMarkThenWhatChangesTheScreenshotLast() throws {
        DeveloperKeychain.testOverride = [.openrouter: "or"]
        defer { DeveloperKeychain.testOverride = nil; AgentPlanner.explicitCacheRefused = [] }
        // 22 Dec: 0 of 40 Gemini Helium looks read the cache with the mark on a system message.
        for model in [ModelCatalog.geminiHelium, ModelCatalog.gemini4Hydrogen] {
            let body = StubURLProtocol.json(of: try AgentPlanner.request(model: model, system: "S", user: "U look 7",
                                                                       image: Data([1, 2, 3])))
            let messages = body["messages"] as? [[String: Any]]
            XCTAssertEqual(messages?.count, 1, model.id)
            XCTAssertEqual(messages?.first?["role"] as? String, "user")
            let parts = messages?.first?["content"] as? [[String: Any]]
            XCTAssertEqual(parts?.count, 3)
            XCTAssertEqual(parts?[0]["text"] as? String, "S", "the same on every look: first")
            XCTAssertNotNil(parts?[0]["cache_control"], "the mark right after it")
            XCTAssertEqual(parts?[1]["text"] as? String, "U look 7")
            XCTAssertNil(parts?[1]["cache_control"], "what changes is never before the mark")
            XCTAssertEqual(parts?[2]["type"] as? String, "image_url", "the screenshot last")
        }
        // No screenshot: the instructions, then the text.
        let plain = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.geminiHelium, system: "S", user: "U"))
        XCTAssertEqual(((plain["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])?.count, 2)
        // Other models keep the instructions as a system message.
        let gpt = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt5Mini, system: "S", user: "U"))
        XCTAssertEqual((gpt["messages"] as? [[String: Any]])?.first?["role"] as? String, "system")
        // Refused once (http 400): the system message again, unmarked.
        AgentPlanner.explicitCacheRefused = [ModelCatalog.geminiHelium.id]
        let unmarked = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.geminiHelium, system: "S", user: "U"))
        XCTAssertEqual((unmarked["messages"] as? [[String: Any]])?.first?["content"] as? String, "S")
    }

    func testTheMarkGoesAfterTheRequestAndTheScreenshotLast() throws {
        defer { DeveloperKeychain.testOverride = nil; AgentPlanner.explicitCacheRefused = [] }
        // Before the mark, nothing may change between looks: the instructions, then the request and the date.
        let user = ScreenAgentPrompt.user(request: "Set the speed to 150%", snapshot: "Resolve", history: ["Click “Speed”"])
        let split = AgentPlanner.splitAtChangingPart(user)
        XCTAssertTrue(split.stable?.hasPrefix("User request: <<<Set the speed to 150%>>>") == true)
        XCTAssertTrue(split.stable?.contains("Today: ") == true)
        XCTAssertFalse(split.stable?.contains("Already done") == true, "the steps change on every look: after the mark")
        XCTAssertTrue(split.changing.hasPrefix("Task plan:"))
        XCTAssertFalse(split.whole.contains(AgentPlanner.changingPartStarts))
        let later = ScreenAgentPrompt.user(request: "Set the speed to 150%", snapshot: "Resolve 2",
                                           history: ["Click “Speed”", "Type “150”"])
        XCTAssertEqual(AgentPlanner.splitAtChangingPart(later).stable, split.stable, "a later look: the same up to the mark")
        XCTAssertNil(AgentPlanner.splitAtChangingPart("U").stable)
        let image = Data([1, 2, 3])
        func parts(_ body: [String: Any], last: Bool = true) -> [[String: Any]] {
            let messages = body["messages"] as? [[String: Any]] ?? []
            return (last ? messages.last : messages.first)?["content"] as? [[String: Any]] ?? []
        }
        func types(_ parts: [[String: Any]]) -> [String] { parts.map { $0["type"] as? String ?? "" } }

        DeveloperKeychain.testOverride = [.openrouter: "or", .anthropic: "an"]
        for model in [ModelCatalog.gpt5Mini, ModelCatalog.haiku55, ModelCatalog.geminiHelium] {
            let raw = String(data: try AgentPlanner.request(model: model, system: "S", user: user, image: image).httpBody ?? Data(),
                             encoding: .utf8) ?? ""
            XCTAssertFalse(raw.contains("\\u001e") || raw.contains(AgentPlanner.changingPartStarts), model.id + ": the split isn't sent")
        }
        // Claude's own door: marked instructions, then the request (marked), what changes, the screenshot last.
        let claude = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.haiku55, system: "S", user: user,
                                                                     image: image))
        let claudeParts = parts(claude)
        XCTAssertEqual(types(claudeParts), ["text", "text", "image"])
        XCTAssertEqual(claudeParts.first?["text"] as? String, split.stable)
        XCTAssertNotNil(claudeParts.first?["cache_control"])
        XCTAssertNil(claudeParts[1]["cache_control"], "what changes is never before a mark")
        XCTAssertNotNil((claude["system"] as? [[String: Any]])?.first?["cache_control"])
        // Through OpenRouter: the same, the instructions a marked system message.
        let gpt = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt5Mini, system: "S", user: user, image: image))
        XCTAssertNotNil(parts(gpt, last: false).first?["cache_control"])
        XCTAssertEqual(types(parts(gpt)), ["text", "text", "image_url"])
        XCTAssertNotNil(parts(gpt).first?["cache_control"])
        XCTAssertNil(parts(gpt)[1]["cache_control"])
        // Gemini (only its last mark counts): the instructions, the request with the mark, what changes, the screenshot.
        let gemini = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.geminiHelium, system: "S", user: user,
                                                                     image: image))
        let geminiParts = parts(gemini)
        XCTAssertEqual(types(geminiParts), ["text", "text", "text", "image_url"])
        XCTAssertEqual(geminiParts.first?["text"] as? String, "S")
        XCTAssertNil(geminiParts.first?["cache_control"])
        XCTAssertEqual(geminiParts[1]["text"] as? String, split.stable)
        XCTAssertNotNil(geminiParts[1]["cache_control"])
        XCTAssertEqual(geminiParts[2]["text"] as? String, split.changing)
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.geminiHelium, system: "S", user: user), "request")
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.gpt5Mini, system: "S", user: user), "system+request")
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.haiku55, system: "S", user: "U"), "system")

        // OpenAI's own door, GPT-6: caching by hand (22 Dec: left alone, the whole prompt was written at 1.25x on every
        // look and never read). With the marks off: no mark, so nothing is written; plain input.
        DeveloperKeychain.testOverride = [.openai: "oa"]
        XCTAssertTrue(AgentPlanner.openAIMarks, "on: with plain JSON, OpenAI reads the marked start back")
        AgentPlanner.openAIMarks = false
        let unmarkedSol = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt62Sol, system: "S", user: user,
                                                                          image: image))
        XCTAssertEqual((unmarkedSol["prompt_cache_options"] as? [String: Any])?["mode"] as? String, "explicit")
        XCTAssertEqual((unmarkedSol["messages"] as? [[String: Any]])?.first?["content"] as? String, "S")
        XCTAssertEqual(types(parts(unmarkedSol)), ["text", "image_url"])
        XCTAssertEqual(parts(unmarkedSol).first?["text"] as? String, split.whole)
        XCTAssertFalse(String(data: try JSONSerialization.data(withJSONObject: unmarkedSol), encoding: .utf8)!
            .contains("prompt_cache_breakpoint"))
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.gpt62Sol, system: "S", user: user), "explicit:none")
        XCTAssertEqual((unmarkedSol["response_format"] as? [String: Any])?["type"] as? String, "json_schema",
                       "no mark: the schema stays")
        // Marks on: the instructions marked, the request marked, what changes after, the screenshot last.
        AgentPlanner.openAIMarks = true
        let sol = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt62Sol, system: "S", user: user, image: image))
        XCTAssertEqual((sol["prompt_cache_options"] as? [String: Any])?["mode"] as? String, "explicit")
        XCTAssertEqual(sol["prompt_cache_key"] as? String, AgentPlanner.openAICacheKey("S"))
        XCTAssertNotEqual(AgentPlanner.openAICacheKey("S"), AgentPlanner.openAICacheKey("S2"))
        XCTAssertFalse(AgentPlanner.openAICacheKey("S").contains("S"), "a hash, never the text")
        let solSystem = parts(sol, last: false)
        XCTAssertEqual(solSystem.first?["text"] as? String, "S")
        XCTAssertEqual((solSystem.first?["prompt_cache_breakpoint"] as? [String: Any])?["mode"] as? String, "explicit")
        XCTAssertEqual(types(parts(sol)), ["text", "text", "image_url"], "the screenshot last")
        XCTAssertEqual(parts(sol)[0]["text"] as? String, split.stable)
        XCTAssertNotNil(parts(sol)[0]["prompt_cache_breakpoint"])
        XCTAssertEqual(parts(sol)[1]["text"] as? String, split.changing)
        XCTAssertNil(parts(sol)[1]["prompt_cache_breakpoint"], "what changes is never written")
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.gpt62Sol, system: "S", user: user), "explicit:system+request")
        // 22 Dec, the cache test: with a JSON schema OpenAI never read its cache; with plain JSON it read the marked start.
        XCTAssertEqual((sol["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        let screenPlan = StubURLProtocol.json(of: try AgentPlanner.request(
            model: ModelCatalog.gpt61Terra, system: ScreenAgentPrompt.system(replyLanguage: ""), user: user,
            schema: ScreenPlanParser.schema, schemaName: "screen_plan", strictSchema: ScreenPlanParser.strictSchema, image: image))
        XCTAssertEqual((screenPlan["response_format"] as? [String: Any])?["type"] as? String, "json_object",
                       "the screen agent's instructions describe the JSON")
        // OpenAI's JSON mode needs the word JSON in the messages: without it, the schema stays.
        XCTAssertFalse(AgentPlanner.openAIPlainJSON(ModelCatalog.gpt62Sol, system: "Plan the steps.", user: "U"))
        XCTAssertTrue(AgentPlanner.openAIPlainJSON(ModelCatalog.gpt62Sol, system: "Answer in JSON.", user: "U"))
        // Another agent's message (no split): the instructions marked.
        let plainSol = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt61Terra, system: "S", user: "U"))
        XCTAssertNotNil(parts(plainSol, last: false).first?["prompt_cache_breakpoint"])
        XCTAssertEqual(types(parts(plainSol)), ["text"])
        // An older OpenAI model has no such mode: as before.
        let mini = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt5Mini, system: "S", user: user, image: image))
        XCTAssertNil(mini["prompt_cache_options"])
        XCTAssertEqual((mini["messages"] as? [[String: Any]])?.first?["content"] as? String, "S")
        XCTAssertEqual(types(parts(mini)), ["text", "image_url"])
        XCTAssertEqual(parts(mini).first?["text"] as? String, split.whole)
        // OpenAI refused the fields once (http 400): asked again without them, and left alone from then on.
        AgentPlanner.explicitCacheRefused = [ModelCatalog.gpt62Sol.id]
        let refused = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gpt62Sol, system: "S", user: user,
                                                                      image: image))
        XCTAssertNil(refused["prompt_cache_options"])
        XCTAssertEqual(types(parts(refused)), ["text", "image_url"])
        XCTAssertEqual(parts(refused).first?["text"] as? String, split.whole)
        XCTAssertEqual(AgentPlanner.markPlace(ModelCatalog.gpt62Sol, system: "S", user: user), "auto+key")
    }

    func testTheOpenAICacheTestMarksLikeALookAndChangesOnlyTheEnd() throws {
        let model = ModelCatalog.gpt6Luna
        let text = OpenAICacheProbe.instructions("run1", way: "text")
        XCTAssertGreaterThan(text.count, 9_000, "over OpenAI's 1,024-token least, with room")
        func json(_ body: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: body, options: .sortedKeys), encoding: .utf8)!
        }
        func body(_ way: String, _ number: Int) -> [String: Any] {
            OpenAICacheProbe.body(way: way, model: model, instructions: text, call: number,
                                  picture: way.hasPrefix("picture") ? OpenAICacheProbe.picture(look: number) : nil)
        }
        for way in OpenAICacheProbe.ways {
            XCTAssertEqual(json(body(way, 1)), json(body(way, 2)), way + ": the second call is the same request")
            XCTAssertNotEqual(json(body(way, 1)), json(body(way, 3)), way + ": the third changes only after the marks")
            XCTAssertEqual((body(way, 1)["prompt_cache_options"] as? [String: Any])?["mode"] as? String, "explicit")
        }
        let picture = try XCTUnwrap(OpenAICacheProbe.picture(look: 1))
        XCTAssertNotEqual(picture, OpenAICacheProbe.picture(look: 3), "look 3 has another picture")
        // A screenshot after the marks, in the same message; or in a message of its own, last.
        let same = body("picture", 1)["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(same.count, 2)
        XCTAssertEqual(((same.last?["content"] as? [[String: Any]])?.last?["type"]) as? String, "image_url")
        let apart = body("pictureApart", 1)["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(apart.count, 3)
        XCTAssertEqual((apart.last?["content"] as? [[String: Any]])?.map { $0["type"] as? String ?? "" }, ["image_url"])
        XCTAssertNil(body("text", 1)["response_format"])
        XCTAssertEqual(((body("format", 1)["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["strict"] as? Bool,
                       true)
        XCTAssertEqual(((body("formatLoose", 1)["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["strict"] as? Bool,
                       false)
        XCTAssertEqual((body("jsonObject", 1)["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        // OpenAI's JSON mode refuses a request that doesn't say JSON.
        XCTAssertTrue(OpenAICacheProbe.instructions("run1", way: "jsonObject").contains("JSON"))
        XCTAssertEqual(OpenAICacheProbe.ways, ["text", "format", "formatLoose", "jsonObject"])
        let calls = [OpenAICacheProbe.Call(way: "text", number: 2, read: 3232, wrote: 0, problem: nil),
                     OpenAICacheProbe.Call(way: "text", number: 3, read: 3232, wrote: 0, problem: nil),
                     OpenAICacheProbe.Call(way: "picture", number: 2, read: 4000, wrote: 0, problem: nil),
                     OpenAICacheProbe.Call(way: "picture", number: 3, read: 0, wrote: 3232, problem: nil)]
        let summary = OpenAICacheProbe.summary(calls, model: model)
        XCTAssertTrue(summary.contains("text: reads the marked start"))
        XCTAssertTrue(summary.contains("picture: reads only a whole repeat"))
        XCTAssertFalse(summary.contains("format"), "only the ways that ran")
    }

    func testTheCacheLogHasWritesAsWellAsReads() {
        // A write can cost more than the input it saves: both go to the log, nested ones by a dotted name.
        let openAI: [String: Any] = ["prompt_tokens": 9000,
                                     "prompt_tokens_details": ["cached_tokens": 0, "cache_write_tokens": 6000,
                                                               "cache_write_tokens_details": ["ttl_30m_tokens": 6000]]]
        XCTAssertEqual(ChatStreamParser.cacheFields(inUsage: openAI),
                       ["cached_tokens": 0, "cache_write_tokens": 6000, "cache_write_tokens_details.ttl_30m_tokens": 6000])
        let claude: [String: Any] = ["input_tokens": 50, "cache_read_input_tokens": 5000, "cache_creation_input_tokens": 120,
                                     "cache_creation": ["ephemeral_5m_input_tokens": 120]]
        XCTAssertEqual(ChatStreamParser.cacheFields(inUsage: claude),
                       ["cache_read_input_tokens": 5000, "cache_creation_input_tokens": 120,
                        "cache_creation.ephemeral_5m_input_tokens": 120])
        let reply = Data(#"{"cache_discount":-0.002,"usage":{"prompt_tokens_details":{"cached_tokens":0,"cache_write_tokens":6000}}}"#.utf8)
        XCTAssertEqual(ChatStreamParser.cacheFields(inReply: reply)["cache_discount"], -0.002, "below zero: the write cost more")
        XCTAssertEqual(ChatStreamParser.cacheFields(inReply: reply)["cache_write_tokens"], 6000)
        // Claude's stream gives its usage inside "message".
        let start = #"{"type":"message_start","message":{"usage":{"cache_read_input_tokens":5000}}}"#
        XCTAssertEqual(ChatStreamParser.cacheFields(from: start)["cache_read_input_tokens"], 5000)
    }

    func testRoutineLooksThinkLess() throws {
        func effort(_ model: ModelChoice, careful: Bool) throws -> String? {
            let body = StubURLProtocol.json(of: try AgentPlanner.request(model: model, system: "S", user: "U", careful: careful))
            return ((body["output_config"] ?? body["reasoning"]) as? [String: Any])?["effort"] as? String
        }
        XCTAssertEqual(try effort(ModelCatalog.sonnet55, careful: true), "medium")
        XCTAssertEqual(try effort(ModelCatalog.sonnet55, careful: false), "low")
        XCTAssertEqual(try effort(ModelCatalog.gpt5Mini, careful: true), "low")
        XCTAssertEqual(try effort(ModelCatalog.gpt5Mini, careful: false), "minimal")
        XCTAssertEqual(try effort(ModelCatalog.gemini38Flash, careful: false), "low", "only OpenAI models have a minimal level")
    }

    func testPlansWithSmallSlipsAreStillRead() {
        // Prose after the object.
        let prose = ScreenPlanParser.parse(#"{"summary":"Open","done":true,"steps":[{"action":"wait","ms":500}]} This waits {briefly}."#)
        XCTAssertTrue(prose.isValid)
        XCTAssertEqual(prose.plan?.steps.count, 1)
        // "actions" for "steps".
        XCTAssertEqual(ScreenPlanParser.parse(#"{"summary":"s","actions":[{"action":"wait","ms":500}]}"#).plan?.steps.count, 1)
        // Nothing to do yet: wait, then look again.
        let loading = ScreenPlanParser.parse(#"{"summary":"Page still loading","done":false}"#)
        XCTAssertTrue(loading.isValid)
        if case .wait = loading.plan?.steps.first {} else { XCTFail("expected a wait") }
        XCTAssertEqual(loading.plan?.done, false)
        // Finished with no steps given stays an error, as before.
        XCTAssertFalse(ScreenPlanParser.parse(#"{"summary":"s","done":true}"#).isValid)
    }

    func testNoteTextWithRawLineBreaksIsRead() {
        let raw = "{\"summary\":\"Note\",\"done\":true,\"steps\":[{\"action\":\"new_note\",\"text\":\"Flights\n1. IndiGo 6E 2134\t06:00\"}]}"
        let parsed = ScreenPlanParser.parse(raw)
        XCTAssertTrue(parsed.isValid)
        if case .newNote(let text) = parsed.plan?.steps.first {
            XCTAssertEqual(text, "Flights\n1. IndiGo 6E 2134\t06:00")
        } else {
            XCTFail("expected a new note")
        }
    }

    func testBrowsersListOnlyAFewOffScreenLinks() {
        var controls: [ScreenControl] = []
        for index in 0..<40 {
            var control = ScreenControl(role: "AXLink", title: "Link \(index)", isOn: nil, options: [])
            // The first 5 are on screen, the rest further down the page.
            control.center = index < 5 ? CGPoint(x: 100, y: 100 + CGFloat(index) * 20) : nil
            controls.append(control)
        }
        var snapshot = ScreenSnapshot(appName: "Safari", menus: [], controls: controls, fields: [],
                                      screenFrame: CGRect(x: 0, y: 0, width: 1000, height: 800), primaryHeight: 800)
        XCTAssertEqual(snapshot.shownControls.count, 40)
        snapshot.isBrowser = true
        XCTAssertEqual(snapshot.shownControls.count, 5 + ScreenSnapshot.describedOffScreenInBrowser)
        // Numbers in the description and in plans point at the same items.
        if case .control(let control) = snapshot.item(6) { XCTAssertEqual(control.title, "Link 5") } else { XCTFail() }
        XCTAssertNil(snapshot.item(5 + ScreenSnapshot.describedOffScreenInBrowser + 1))
    }

    func testStreamedLooksKeepTheRealCostAndOneRoutingSession() async throws {
        let lines = [#"data: {"provider":"Google AI Studio","choices":[{"delta":{"content":"{}"}}]}"#,
                     #"data: {"provider":"Google AI Studio","choices":[],"usage":{"prompt_tokens":13000,"completion_tokens":900,"cost":0.0123,"prompt_tokens_details":{"cached_tokens":9800}}}"#,
                     "data: [DONE]"]
        let stream = AsyncStream<String> { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        _ = try await WorkerAPI.collectStream(stream) { _ in }
        XCTAssertEqual(WorkerAPI.lastCost, 0.0123)
        XCTAssertEqual(WorkerAPI.lastCachedTokens, 9800)
        // 22 Dec: 2 of 14 looks read the cache; the host of each look shows why.
        XCTAssertEqual(WorkerAPI.lastProvider, "Google AI Studio")
        XCTAssertEqual(LocalCostLog.providerNote(WorkerAPI.lastProvider), " via Google AI Studio")
        XCTAssertEqual(LocalCostLog.providerNote(nil), "")
        XCTAssertEqual(LocalCostLog.provider(in: Data(#"{"provider":"Google Vertex","choices":[]}"#.utf8)), "Google Vertex")
        XCTAssertNil(LocalCostLog.provider(in: Data(#"{"choices":[]}"#.utf8)))
        // 22 Dec: 0 of 7 looks read the cache on one host: every cache number OpenRouter gives goes to the log.
        let usage: [String: Any] = ["prompt_tokens": 13000, "cache_discount": 0.004,
                                    "prompt_tokens_details": ["cached_tokens": 5777, "cache_write_tokens": 0]]
        XCTAssertEqual(ChatStreamParser.cacheFields(inUsage: usage),
                       ["cache_discount": 0.004, "cached_tokens": 5777, "cache_write_tokens": 0])
        XCTAssertEqual(WorkerAPI.lastCacheFields["cached_tokens"], 9800)
        XCTAssertEqual(AgentPlanner.stableHash("same instructions"), AgentPlanner.stableHash("same instructions"))
        XCTAssertNotEqual(AgentPlanner.stableHash("same instructions"), AgentPlanner.stableHash("same instructions."))
        XCTAssertEqual(LocalCostLog.cachedNote(9800), " (9800 cached)")
        XCTAssertEqual(LocalCostLog.cachedNote(0), "")
        XCTAssertEqual(LocalCostLog.cachedNote(nil), "")
        let reply = Data(#"{"choices":[],"usage":{"prompt_tokens":13000,"prompt_tokens_details":{"cached_tokens":9000}}}"#.utf8)
        XCTAssertEqual(LocalCostLog.cachedTokens(in: reply), 9000)
        // Every OpenRouter look carries the same routing session, so it goes to the host whose cache holds the instructions.
        DeveloperKeychain.testOverride = [.openrouter: "or"]
        defer { DeveloperKeychain.testOverride = nil }
        let first = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gemini4Hydrogen, system: "S", user: "U"))
        let second = StubURLProtocol.json(of: try AgentPlanner.request(model: ModelCatalog.gemini4Hydrogen, system: "S", user: "V",
                                                                      stream: true))
        XCTAssertEqual(first["session_id"] as? String, AgentPlanner.routingSession)
        XCTAssertEqual(second["session_id"] as? String, AgentPlanner.routingSession)
        XCTAssertFalse(AgentPlanner.routingSession.isEmpty)
    }

    func testEveryModelsInstructionsAreMarkedForTheCacheByDefault() async throws {
        // Models change over time and will be chosen on the server: no list of models decides the mark.
        DeveloperKeychain.testOverride = [.openrouter: "or"]
        StubURLProtocol.reset()
        AgentPlanner.explicitCacheRefused = []
        defer {
            DeveloperKeychain.testOverride = nil
            StubURLProtocol.reset()
            AgentPlanner.explicitCacheRefused = []
        }
        let long = String(repeating: "Rule. ", count: 4_000)
        func system(_ model: ModelChoice, _ text: String) throws -> Any? {
            let body = StubURLProtocol.json(of: try AgentPlanner.request(model: model, system: text, user: "U"))
            return (body["messages"] as? [[String: Any]])?.first?["content"]
        }
        for model in [ModelCatalog.gemini4Hydrogen, ModelCatalog.gpt5Mini, ModelCatalog.haiku55] {
            XCTAssertTrue(AgentPlanner.marksCache(long, for: model), model.id)
        }
        let marked = try system(ModelCatalog.gemini4Hydrogen, long) as? [[String: Any]]
        XCTAssertEqual(marked?.first?["text"] as? String, long)
        XCTAssertNotNil(marked?.first?["cache_control"], "the same instructions on every look: cached, at a fraction of the price")
        let short = try system(ModelCatalog.gemini4Hydrogen, "S") as? [[String: Any]]
        XCTAssertNotNil(short?.first?["cache_control"], "short ones too: a provider that can't cache them ignores the mark")
        // A provider that refuses the mark: asked once more without it, and unmarked from then on.
        StubURLProtocol.reply = { request in
            let content = (StubURLProtocol.json(of: request)["messages"] as? [[String: Any]])?.first?["content"]
            return content is String
                ? .init(body: Data(#"{"choices":[{"message":{"content":"{\"done\":true}"}}]}"#.utf8))
                : .init(status: 400, body: Data(#"{"error":{"message":"cache_control is not supported"}}"#.utf8))
        }
        let reply = try await AgentPlanner.ask(model: ModelCatalog.gemini4Hydrogen, system: long, user: "U", backup: false,
                                               session: StubURLProtocol.session())
        XCTAssertEqual(reply.text, #"{"done":true}"#)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertTrue(AgentPlanner.explicitCacheRefused.contains(ModelCatalog.gemini4Hydrogen.id))
        XCTAssertEqual(try system(ModelCatalog.gemini4Hydrogen, long) as? String, long)
        XCTAssertTrue(AgentPlanner.marksCache(long, for: ModelCatalog.haiku55), "only the model that refused goes unmarked")
        // A 400 that isn't about the mark: it fails without it too, and the mark stays.
        AgentPlanner.explicitCacheRefused = []
        StubURLProtocol.reply = { _ in .init(status: 400, body: Data(#"{"error":{"message":"bad image"}}"#.utf8)) }
        do {
            _ = try await AgentPlanner.ask(model: ModelCatalog.gemini4Hydrogen, system: long, user: "U", backup: false,
                                           session: StubURLProtocol.session())
            XCTFail("a 400 either way is thrown")
        } catch {}
        XCTAssertTrue(AgentPlanner.explicitCacheRefused.isEmpty)
    }

    func testOnlyWhatWasAskedIsBuilt() {
        // 21 Dec: Gemini added a "Welcome back" title and rounded corners to a login screen nobody asked for.
        let user = ScreenAgentPrompt.user(request: "make a login screen", snapshot: "S")
        XCTAssertTrue(user.hasSuffix(ScreenAgentPrompt.onlyWhatWasAsked), "the reminder comes last, after the screen")
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("never add a title, heading, welcome line"))
        XCTAssertTrue(ScreenAgentSession.checkLine.contains("never add one now"))
        XCTAssertFalse(ScreenAgentSession.checkLine.contains("heading, column"), "a heading isn't something the check asks for")
    }

    func testKimiK3IsAScreenAgentChoiceWithItsRealCost() {
        XCTAssertTrue(ModelCatalog.choices(for: .screenAgent).contains(ModelCatalog.kimiK3))
        XCTAssertEqual(ModelCatalog.kimiK3.id, "moonshotai/kimi-k3")
        XCTAssertEqual(ModelCatalog.kimiK3.provider, .openrouter)
        // Its price depends on the host: OpenRouter's own cost wins over the listed price.
        let data = Data(#"{"choices":[],"usage":{"prompt_tokens":3000,"completion_tokens":200,"cost":0.0021}}"#.utf8)
        XCTAssertEqual(AgentPlannerReply.reportedCost(in: data), 0.0021)
        let reply = AgentPlannerReply(text: "{}", model: ModelCatalog.kimiK3, milliseconds: 1, inputTokens: 3000,
                                      outputTokens: 200, usedBackup: false, reportedCost: 0.0021)
        XCTAssertEqual(reply.estimatedCost, 0.0021)
        let listed = AgentPlannerReply(text: "{}", model: ModelCatalog.kimiK3, milliseconds: 1, inputTokens: 1_000_000,
                                       outputTokens: 0, usedBackup: false)
        XCTAssertEqual(listed.estimatedCost ?? 0, 1.50, accuracy: 0.0001)
    }

    @MainActor
    func testCalendarDaysAreClickedAtTheirSpot() {
        let day = CGPoint(x: 640, y: 420)
        let screen = snapshot(fields: [],
                              controls: [ScreenControl(role: "AXCell", title: "Wed Dec 16 2026", isOn: nil, options: [], center: day),
                                         ScreenControl(role: "AXButton", title: "Search", isOn: nil, options: [], center: .zero)])
        XCTAssertTrue(screen.describe(details: me).contains("cell: Wed Dec 16 2026"))
        let preview = ScreenPlanValidator.preview(ScreenPlan(summary: "", steps: [.clickItem(1, label: "", final: false)]),
                                                  snapshot: screen, request: "flights on 16 dec", details: me)
        XCTAssertEqual(preview.lines.map(\.text), ["Click “Wed Dec 16 2026”"])
        guard case .click(let point, let label, _)? = preview.actions.first else { return XCTFail("click") }
        XCTAssertEqual(point, day)
        XCTAssertEqual(label, "", "clicked at its spot, never searched by name")
    }

    func testOnlyPlacesWithDetailsArePickedFromAListThatWasAlreadyOpen() {
        XCTAssertTrue(ScreenSuggestion.isPlaceWithDetails("Pune, India", typed: "pune"))
        XCTAssertTrue(ScreenSuggestion.isPlaceWithDetails("New Delhi, India", typed: "New Delhi"))
        XCTAssertFalse(ScreenSuggestion.isPlaceWithDetails("Pune", typed: "pune"), "a bare word on the page")
        XCTAssertFalse(ScreenSuggestion.isPlaceWithDetails("Mumbai, India", typed: "pune"))
        XCTAssertEqual(ScreenAX.kind("AXCell"), "cell")
    }

    @MainActor
    func testNothingRunsAfterASkippedStep() {
        // "Mumbai" couldn't be typed: clicking Search would search with the old city.
        var screen = snapshot()
        screen.screenFrame = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let plan = ScreenPlan(summary: "", steps: [.click(x: 0.2, y: 0.2, label: "From", final: false)])
        let typed = ScreenPlanValidator.preview(plan, snapshot: screen, request: "mumbai to pune", details: me,
                                                dropped: [AgentDroppedStep(index: 1, reason: "“type” is missing text")])
        XCTAssertEqual(typed.lines.count, 1, "the step before the skipped one runs")
        let after = ScreenPlan(summary: "", steps: [.click(x: 0.2, y: 0.2, label: "From", final: false),
                                                    .click(x: 0.8, y: 0.2, label: "SEARCH", final: false)])
        let preview = ScreenPlanValidator.preview(after, snapshot: screen, request: "mumbai to pune", details: me,
                                                  dropped: [AgentDroppedStep(index: 1, reason: "“type” is missing text")])
        XCTAssertEqual(preview.lines.map(\.text).count, 1, "Search is not pressed after the skipped typing")
        XCTAssertTrue(preview.looksAgain)
    }

    func testTextWrittenUnderNotesIsRecovered() {
        let typed = ScreenPlanParser.parse(#"{"summary":"","steps":[{"action":"type","label":"From","notes":"Mumbai"}]}"#)
        XCTAssertEqual(typed.plan?.steps, [.type("Mumbai")])
        let note = ScreenPlanParser.parse(#"{"summary":"","steps":[{"action":"type","label":"Notes","notes":["1. Air India 06:15","2. IndiGo 07:40"]}]}"#)
        XCTAssertEqual(note.plan?.steps, [.newNote("1. Air India 06:15\n2. IndiGo 07:40")])
        // Music notes stay music notes.
        XCTAssertNil(ScreenPlanParser.writtenText([["key": "a", "ms": 300]]))
    }

    // MARK: Result card

    func testThePlannerNamesTheTask() {
        let plan = ScreenPlanParser.parse(#"{"summary":"Look up","title":"Chelsea – last 5 matches table","steps":[{"action":"look_up","query":"Chelsea last 5"}]}"#).plan
        XCTAssertEqual(plan?.title, "Chelsea – last 5 matches table")
        XCTAssertNil(ScreenPlanParser.parse(#"{"summary":"x","title":null,"steps":[]}"#).plan?.title)
    }

    func testEachPlanStepKeepsItsTime() {
        var list = ScreenChecklist()
        var plan = ScreenPlan(summary: "", steps: [], done: false)
        plan.checklist = ["Look up the matches", "Make the table"]
        plan.workingOn = 1
        let start = Date(timeIntervalSince1970: 0)
        list.update(with: plan, at: Date(timeIntervalSince1970: 2))
        plan.checklist = []
        plan.workingOn = 2
        list.update(with: plan, at: Date(timeIntervalSince1970: 9))
        list.complete(at: Date(timeIntervalSince1970: 38))
        XCTAssertEqual(list.seconds(of: 0, since: start), 9)
        XCTAssertEqual(list.seconds(of: 1, since: start), 29)
    }

    func testTheResultCountsStatusWords() {
        let table = AgentTaskCard.Table(title: "Chelsea", rows: [["Date", "Opponent", "Result"], ["12 Dec", "City", "D"],
                                                                 ["5 Dec", "Liverpool", "W"], ["2 Dec", "Palace", "W"],
                                                                 ["27 Nov", "Forest", "L"], ["21 Nov", "Leeds", "L"]])
        XCTAssertEqual(AgentTaskCard.tally(table), "2 W · 1 D · 2 L")
        XCTAssertNil(AgentTaskCard.tally(AgentTaskCard.Table(title: "x", rows: [["Name", "Company"], ["a", "Apple"], ["b", "Google"]])))
        XCTAssertEqual(AgentTaskCard.duration(80), "1 min 20 s")
    }

    func testOldRepliesStillLoad() throws {
        let card = AgentTaskCard(title: "Chelsea table", headline: "Made it", status: .done, app: "Excel", seconds: 38, stepCount: 2)
        let message = ChatMessage(role: .assistant, text: "Made it", agentCard: card)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.agentCard, card)
        XCTAssertEqual(card.meta, "Excel · 2 steps · 38 s")
        let legacy = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"assistant","text":"Hi","createdAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(legacy.utf8)).agentCard)
    }

    func testOldAgentRepliesGetCards() {
        var chat = ChatConversation(title: "open excel and create a table of last 5 matches chelsea".prefix(42).description)
        chat.messages = [ChatMessage(role: .user, text: "open excel and create a table of last 5 matches chelsea"),
                         ChatMessage(role: .assistant, text: "Did 2 steps in 2 parts: Look up on the web: “Chelsea” → Make a table “Chelsea – Last 5 Matches” (6 rows × 5 columns)."),
                         ChatMessage(role: .user, text: "what is this"),
                         ChatMessage(role: .assistant, text: "Your screen shows Excel.")]
        var list = [chat]
        XCTAssertTrue(ChatConversationStore.addMissingCards(to: &list))
        let card = list[0].messages[1].agentCard
        XCTAssertEqual(card?.headline, "Made “Chelsea – Last 5 Matches” in Excel")
        XCTAssertEqual(card?.status, .done)
        XCTAssertEqual(card?.stepCount, 2)
        XCTAssertEqual(list[0].title, "Chelsea – Last 5 Matches")
        XCTAssertNil(list[0].messages[3].agentCard, "plain answers stay answers")
        XCTAssertFalse(ChatConversationStore.addMissingCards(to: &list), "done once")
        XCTAssertEqual(AgentTaskCard.fromSummary(question: "x", summary: "Cancelled. Nothing was changed.").status, .cancelled)
    }

    func testShowTableCanMakeTheSheetAgain() {
        let rows = [["Date", "Opponent", "Result"], ["12 Dec", "City", "D"], ["5 Dec", "Liverpool", "W"]]
        let recipe = AgentTaskCard.TableRecipe(title: "Chelsea – Last 5 Matches", rows: rows, app: "Excel", subtitle: "All competitions")
        let card = AgentTaskCard(title: "t", headline: "h", status: .done, table: .init(title: "Chelsea – Last 5 Matches", rows: rows),
                                 recipe: recipe)
        XCTAssertEqual(card.tableToRebuild, recipe)
        // Older cards: the preview is enough when it holds every row, not when rows were cut.
        let old = AgentTaskCard(title: "t", headline: "h", status: .done, table: .init(title: "x", rows: rows))
        XCTAssertEqual(old.tableToRebuild?.rows, rows)
        let cut = AgentTaskCard(title: "t", headline: "h", status: .done,
                                table: .init(title: "x", rows: [["h"]] + (1...10).map { ["\($0)"] }))
        XCTAssertNil(cut.tableToRebuild)
        XCTAssertTrue(ScreenTableReopen.excelFindScript(title: recipe.title).contains("Chelsea – Last 5 Matches"))
        XCTAssertNil(ScreenTableReopen.pick(["/tmp/nothing-here.xlsx", "/Users/me/.Trash/Book8.xlsx"]))
    }

    // MARK: The user's turn (codes, CAPTCHAs…)

    func testThePlannerHandsTheCodeToTheUser() {
        let raw = #"{"summary":"Waiting for the code","done":false,"needs_user":{"kind":"code","ask":"Enter the 6-digit code sent to your email","then":"Click Verify"},"steps":[]}"#
        let plan = ScreenPlanParser.parse(raw).plan
        XCTAssertEqual(plan?.needsUser?.kind, .code)
        XCTAssertEqual(plan?.needsUser?.then, "Click Verify")
        XCTAssertEqual(plan?.needsUser?.userStep, "Enter the code (you)")
        XCTAssertTrue(plan?.needsUser?.acceptsSpokenCode == true)
        XCTAssertNil(ScreenPlanParser.parse(#"{"summary":"x","needs_user":null,"steps":[]}"#).plan?.needsUser)
        XCTAssertEqual(ScreenHandoff.from("Solve the captcha")?.kind, .captcha)
        XCTAssertFalse(ScreenHandoff.from("Solve the captcha")!.acceptsSpokenCode)
    }

    @MainActor
    func testWhenStuckBibblesAsksInTheNotchInsteadOfStopping() {
        // 23 Dec, DaVinci Resolve: 13 looks on "Create the opening card", then "Reached the 34-round limit" with six parts
        // left. Now the user is asked how to go on: a hint in the box, Keep trying, or Skip this part (Stop is the button).
        let stuck = ScreenHandoff.stuck(part: "Create the opening card", tries: 12, app: "DaVinci Resolve")
        XCTAssertEqual(stuck.kind, .question)
        XCTAssertTrue(stuck.takesAnswer)
        XCTAssertEqual(stuck.ask, "I'm stuck on “Create the opening card” after 12 tries in DaVinci Resolve. Tell me how to do it, or pick one:")
        XCTAssertEqual(stuck.options, [ScreenHandoff.keepTrying, ScreenHandoff.skipPart])
        XCTAssertLessThanOrEqual(ScreenHandoff.stuck(part: String(repeating: "a long part ", count: 40), tries: 9, app: nil).ask.count,
                                 ScreenHandoff.questionLimit)
        XCTAssertEqual(ScreenHandoff.stuck(part: nil, tries: 25, app: "Figma").options, [ScreenHandoff.keepTrying])
        let long = ScreenHandoff.long(looks: 80, partsLeft: 2)
        XCTAssertEqual(long.ask, "This task is long: 80 looks so far, 2 parts to go. Keep going, or tell me what to do:")
        XCTAssertEqual(long.options, [ScreenHandoff.keepGoing])
        XCTAssertTrue(ScreenHandoff.isSkip("Skip this part"))
        XCTAssertTrue(ScreenHandoff.isSkip(" skip this part. "))
        XCTAssertFalse(ScreenHandoff.isSkip("Keep trying"))
        XCTAssertFalse(ScreenHandoff.isSkip("don't skip this part"))
        // Skip: the part reads "(skipped)" and the next one is worked on; the planner sees it as done.
        var plan = ScreenPlan(summary: "", steps: [])
        plan.checklist = ["Create the project", "Create the opening card", "Edit video part A"]
        plan.workingOn = 2
        var checklist = ScreenChecklist()
        checklist.update(with: plan)
        checklist.skip(1)
        XCTAssertEqual(checklist.current, 2)
        XCTAssertEqual(checklist.items[1], "Create the opening card (skipped)")
        XCTAssertEqual(checklist.state(of: 1), .done)
        XCTAssertEqual(checklist.state(of: 2), .now)
        XCTAssertTrue(checklist.forPlanner.contains("2. [done] Create the opening card (skipped); 3. [now] Edit video part A"))
        checklist.skip(1)
        XCTAssertEqual(checklist.items[1], "Create the opening card (skipped)", "skipped once")
        // When stuck, the planner may look up how the app does it (a general question, never the user's details).
        let line = ScreenAgentSession.stuckLine("Create the opening card")
        XCTAssertTrue(line.contains("look_up how this app does it"))
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("Also when you don't know how this app does something"))
        XCTAssertEqual(ScreenAgentSession.looksAfterHelp, 8)
    }

    /// 22 Dec, DaVinci Resolve on Terra: the planner got only the first 600 characters of a 2,900-character request,
    /// asked for the rest under "other", and the notch had only "Done, continue". Now the request goes whole, and a
    /// question shows with a box: its answer goes to the next looks after the cache mark, so the cached start stays.
    func testAQuestionIsAskedInTheNotchAndItsAnswerKeepsTheCache() {
        let raw = #"{"summary":"Need the card text","done":false,"needs_user":{"kind":"question","ask":"Which text goes on the three title cards?","then":null,"options":["Bibbles / 2026 / AI","You choose"]},"steps":[]}"#
        let plan = ScreenPlanParser.parse(raw).plan
        XCTAssertEqual(plan?.needsUser?.kind, .question)
        XCTAssertEqual(plan?.needsUser?.options, ["Bibbles / 2026 / AI", "You choose"])
        XCTAssertTrue(plan?.needsUser?.takesAnswer == true)
        XCTAssertFalse(plan?.needsUser?.acceptsSpokenCode == true)
        XCTAssertEqual(plan?.needsUser?.userStep, "Answer Bibbles' question (you)")
        // Written the way a tool would be called.
        let tool = ScreenPlanParser.parse(#"{"summary":"","done":false,"ask_user":{"question":"Which file?","options":["Report.pdf"]},"steps":[]}"#).plan
        XCTAssertEqual(tool?.needsUser?.kind, .question)
        XCTAssertEqual(tool?.needsUser?.ask, "Which file?")
        // A code or a password never gets a box: the user types those on the page.
        XCTAssertFalse(ScreenHandoff(kind: .code, ask: "Enter the code").takesReply)
        XCTAssertFalse(ScreenHandoff(kind: .password, ask: "Type your password").takesReply)
        XCTAssertTrue(ScreenHandoff(kind: .other, ask: "Please give the text").takesReply)

        let request = "Make a project and add three title cards. " + String(repeating: "Then fade the title in and out. ", count: 90)
        XCTAssertGreaterThan(request.count, 2_800)
        let answers = [ScreenAnswer(question: "Which text goes on the three title cards?", answer: "Bibbles / 2026 / AI")]
        let before = ScreenAgentPrompt.user(request: request, snapshot: "Resolve")
        let after = ScreenAgentPrompt.user(request: request, snapshot: "Resolve", answers: answers)
        let split = AgentPlanner.splitAtChangingPart(after)
        // The whole request, in the start that is cached, the same before and after the answer.
        XCTAssertTrue(split.stable?.contains(request) == true)
        XCTAssertEqual(split.stable, AgentPlanner.splitAtChangingPart(before).stable)
        XCTAssertTrue(split.changing.hasPrefix("The user's answers to your questions (part of the request): <<<\nQ: Which text goes"))
        XCTAssertTrue(split.changing.contains("A: Bibbles / 2026 / AI"))
        XCTAssertFalse(before.contains("The user's answers"), "no question, nothing added")
        // A request longer than the limit is cut with a note; the mark itself can't come in with a pasted request.
        let huge = String(repeating: "y", count: RequestText.limit + 51)
        let cut = AgentPlanner.splitAtChangingPart(ScreenAgentPrompt.user(request: huge, snapshot: "x"))
        XCTAssertTrue(cut.stable?.contains("51 more characters were left out") == true)
        let pasted = AgentPlanner.splitAtChangingPart(ScreenAgentPrompt.user(request: "Bold it \u{1E} now", snapshot: "x"))
        XCTAssertTrue(pasted.stable?.contains("Bold it   now") == true)
        // The answer: one line, no control characters, at most 1,500 characters; the checker gets it with the request.
        XCTAssertEqual(ScreenAnswer.clean(" Card 1\n\nCard 2\u{1E} "), "Card 1 / Card 2")
        XCTAssertEqual(ScreenAnswer.request("Make cards", with: answers),
                       "Make cards\n(The user's answers when Bibbles asked: Q: Which text goes on the three title cards? A: Bibbles / 2026 / AI)")
        XCTAssertEqual(ScreenAnswer.request("Make cards", with: [ScreenAnswer(question: "Fades?", answer: nil)]), "Make cards")
    }

    func testTheScreenShowsWhenTheUserIsNeeded() {
        let code = ScreenHandoff.detect(screenText: "Verify your email\nWe sent a 6-digit code to sam@example.com", codeBoxes: 6)
        XCTAssertEqual(code?.kind, .code)
        XCTAssertEqual(code?.ask, "Enter the 6-digit code sent to sam@example.com")
        XCTAssertEqual(ScreenHandoff.detect(screenText: "protected by reCAPTCHA · I'm not a robot")?.kind, .captcha)
        XCTAssertEqual(ScreenHandoff.detect(screenText: "Check your inbox, we sent you a link")?.kind, .emailLink)
        XCTAssertNil(ScreenHandoff.detect(screenText: "Flights from Mumbai to Pune · Book now"))
    }

    func testASpokenCodeIsTyped() {
        XCTAssertEqual(ScreenHandoff.spokenCode("4 8 2 9 1 5"), "482915")
        XCTAssertEqual(ScreenHandoff.spokenCode("the code is four eight two nine one five"), "482915")
        XCTAssertEqual(ScreenHandoff.spokenCode("it's double five three one two zero"), "553120")
        XCTAssertEqual(ScreenHandoff.spokenCode("char aath do nau ek paanch"), "482915")
        XCTAssertNil(ScreenHandoff.spokenCode("continue"))
        XCTAssertNil(ScreenHandoff.spokenCode("open excel and make 5 tables"))
        XCTAssertNil(ScreenHandoff.spokenCode("12"))
        XCTAssertEqual(ScreenHandoff(kind: .code, ask: "Enter the 6-digit code sent to a@b.com").expectedLength, 6)
        XCTAssertNil(ScreenHandoff(kind: .code, ask: "Enter the code they sent you").expectedLength)
    }

    func testTheUsersStepIsMarkedInThePlan() {
        var list = ScreenChecklist()
        var plan = ScreenPlan(summary: "", steps: [], done: false)
        plan.checklist = ["Open the site", "Fill the form", "Press Sign up"]
        plan.workingOn = 3
        let start = Date(timeIntervalSince1970: 0)
        list.update(with: plan, at: start)
        list.addUserStep("Enter the code (you)", at: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(list.userStepIndex, 3)
        XCTAssertEqual(list.state(of: 2), .done)
        XCTAssertEqual(list.state(of: 3), .now)
        list.finishUserStep(at: Date(timeIntervalSince1970: 40))
        XCTAssertEqual(list.state(of: 3), .done)
        XCTAssertEqual(list.seconds(of: 3, since: start), 30)
        XCTAssertEqual(list.items.last, "Verify and finish")
    }

    func testAQuestionGetsAnAnswerReadFromTheScreen() {
        let raw = #"{"summary":"Checked the favorites","done":true,"answer":"Your favorites: hello and Meeting Notes.","steps":[]}"#
        XCTAssertEqual(ScreenPlanParser.parse(raw).plan?.answer, "Your favorites: hello and Meeting Notes.")
        XCTAssertNil(ScreenPlanParser.parse(#"{"summary":"x","answer":null,"steps":[]}"#).plan?.answer)
        XCTAssertEqual((ScreenPlanParser.strictSchema["required"] as? [String])?.contains("answer"), true)
        let system = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(system.contains("\"answer\""))
        XCTAssertTrue(system.contains("press escape before return"))
        XCTAssertTrue(ScreenAgentSession.checkLine.hasPrefix("CHECK before finishing"))
        // What the user named must be recognisable as it: labelled, not a plain shape (any app; Figma, 21 Dec).
        XCTAssertTrue(ScreenAgentSession.checkLine.contains("a plain shape or an empty box isn't it yet"))
        XCTAssertTrue(system.contains("A plain shape or an empty box is not that thing yet."))
    }

    func testOfficeAppsGoOneStepAtATime() {
        XCTAssertTrue(ScreenOneStep.applies(bundleID: "com.microsoft.Excel", isBrowser: false, controls: 200))
        XCTAssertTrue(ScreenOneStep.applies(bundleID: "com.example.canvas", isBrowser: false, controls: 3))
        XCTAssertFalse(ScreenOneStep.applies(bundleID: "com.apple.Notes", isBrowser: false, controls: 60))
        XCTAssertFalse(ScreenOneStep.applies(bundleID: "com.google.Chrome", isBrowser: true, controls: 2))
        // Decided on every look for the app in front. 22 Dec: typed from Terminal (0 controls), the whole DaVinci
        // Resolve task (95 controls) went one step per look. Once on in an app, it stays on until 20 controls.
        XCTAssertFalse(ScreenOneStep.applies(bundleID: "com.google.Chrome", isBrowser: true, controls: 2, wasOn: true))
        XCTAssertTrue(ScreenOneStep.applies(bundleID: "com.example.video", isBrowser: false, controls: 15, wasOn: true))
        XCTAssertFalse(ScreenOneStep.applies(bundleID: "com.example.video", isBrowser: false, controls: 15))
        var on = false, lastApp: String?, looks: [String] = []
        for (app, controls) in [("Terminal", 0), ("Resolve", 15), ("Resolve", 4), ("Resolve", 15), ("Resolve", 95),
                                ("Resolve", 8), ("Resolve", 5), ("Resolve", 95)] {
            let next = ScreenOneStep.decide(wasOn: on, lastApp: lastApp, app: app, bundleID: app, isBrowser: false, controls: controls)
            looks.append("\(app) \(controls): " + (next.on ? "on" : "off") + (next.changed ? " changed" : "")
                         + (next.otherApp ? " otherApp" : ""))
            on = next.on
            if next.on { lastApp = app }
        }
        XCTAssertEqual(looks, ["Terminal 0: on changed otherApp", "Resolve 15: off changed", "Resolve 4: on changed otherApp",
                               "Resolve 15: on", "Resolve 95: off changed", "Resolve 8: off", "Resolve 5: on changed",
                               "Resolve 95: off changed"])
        // Each look worked one step at a time adds one to the 25-look limit, up to 40. Once a part is ticked, the next
        // part gets 12 looks from there (up to 80), and each look that only waits for a running job adds one (up to 10).
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: nil, oneStepLooks: 0), 25)
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: nil, oneStepLooks: 1), 26)
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: nil, oneStepLooks: 30), 40)
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 5, oneStepLooks: 0), 25, "an early tick doesn't lower it")
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 22, oneStepLooks: 4), 34, "22 Dec: it fell to 29 at round 31")
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 35, oneStepLooks: 0), 47, "23 Dec: 40 stopped a nine-part task")
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 75, oneStepLooks: 0), 80)
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 22, oneStepLooks: 4, waitLooks: 3), 37)
        XCTAssertEqual(ScreenAgentSession.lookLimit(lastTickRound: 35, oneStepLooks: 0, waitLooks: 30), 57)
        // The time limit the same way: 10 minutes, then 5 from the last ticked part, up to 30 (work time only).
        XCTAssertEqual(ScreenAgentSession.timeLimit(lastTickAfter: nil), 600)
        XCTAssertEqual(ScreenAgentSession.timeLimit(lastTickAfter: 60), 600)
        XCTAssertEqual(ScreenAgentSession.timeLimit(lastTickAfter: 500), 800)
        XCTAssertEqual(ScreenAgentSession.timeLimit(lastTickAfter: 1_700), 1_800)
        // Never lower than the rule before (40 within 8 looks of a tick) while that let a task go on.
        for tick in 1...39 {
            for round in tick...min(39, tick + 8) {
                XCTAssertGreaterThan(ScreenAgentSession.lookLimit(lastTickRound: tick, oneStepLooks: 0), round)
            }
        }
        // A number box is one move even one step per look: double-click, select all, type, Return (or OK).
        let speed: [ScreenStep] = [.doubleClick(x: 0.5, y: 0.4, label: "Speed"), .key("cmd+a", final: false), .type("150"),
                                   .key("return", final: false), .click(x: 0.1, y: 0.1, label: "Home", final: false)]
        XCTAssertEqual(ScreenOneStep.typingLength(speed), 4)
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: speed)).steps, Array(speed.prefix(4)))
        let zoom: [ScreenStep] = [.click(x: 0.5, y: 0.4, label: "Zoom", final: false), .key("⌘A", final: false), .type("1.2"),
                                  .press("OK")]
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: zoom)).steps, zoom)
        XCTAssertTrue(ScreenStep.press("Done").finishesTyping)
        XCTAssertFalse(ScreenStep.press("Format").finishesTyping)
        // A dialog's own button for what was typed (22 Dec: “Change” after a duration waited a look of its own).
        let duration: [ScreenStep] = [.click(x: 0.52, y: 0.48, label: "Duration", final: false), .key("cmd+a", final: false),
                                      .type("00:00:03:00"), .press("Change")]
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: duration)).steps, duration)
        XCTAssertTrue(["Change", "Save", "Create", "Rename", "Next", "Search"].allSatisfy { ScreenStep.press($0).finishesTyping })
        XCTAssertTrue(ScreenStep.key("tab", final: false).finishesTyping)
        XCTAssertFalse(ScreenStep.key("cmd+shift+a", final: false).selectsAll)
        // A click that sends isn't a box: it stays a step of its own.
        let send: [ScreenStep] = [.click(x: 0.5, y: 0.4, label: "Send", final: true), .key("cmd+a", final: false), .type("x")]
        XCTAssertEqual(ScreenOneStep.typingLength(send), 0)
        XCTAssertTrue(ScreenOneStep.note.contains("a number box → double-click it, select all (cmd+a), type the number, press return"))
        // At most two steps from one look (type 50, then OK); the rest is planned from the next screenshot.
        let plan = ScreenPlan(summary: "Format", steps: [.click(x: 0.1, y: 0.2, label: "Home", final: false),
                                                         .click(x: 0.3, y: 0.4, label: "Conditional Formatting", final: false),
                                                         .click(x: 0.3, y: 0.45, label: "Highlight Cells Rules", final: false)])
        let one = ScreenOneStep.first(of: plan)
        XCTAssertEqual(one.steps.count, ScreenOneStep.maxStepsPerLook)
        XCTAssertEqual(one.steps.count, 2)
        XCTAssertFalse(one.done)
        let typeThenOK = ScreenPlan(summary: "I'll enter 50 and click OK.",
                                    steps: [.type("50"), .click(x: 0.6, y: 0.5, label: "OK", final: false)])
        XCTAssertEqual(ScreenOneStep.first(of: typeThenOK).steps, typeThenOK.steps)
        // Click a box, type, then Return or OK: one look (the Name Box, a value box that needs a click first).
        let nameBox: [ScreenStep] = [.click(x: 0.02, y: 0.12, label: "Name Box", final: false), .type("D2:D7"),
                                     .key("return", final: false)]
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: nameBox)).steps, nameBox)
        let valueThenOK: [ScreenStep] = [.click(x: 0.5, y: 0.4, label: "value", final: false), .type("50000"),
                                         .click(x: 0.6, y: 0.5, label: "OK…", final: false), .click(x: 0.1, y: 0.1, label: "Home", final: false)]
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: valueThenOK)).steps, Array(valueThenOK.prefix(3)))
        // Only a key or a dialog button that takes the value joins: a click on something else waits for the next look.
        let typeThenFormat: [ScreenStep] = [.click(x: 0.5, y: 0.4, label: "value", final: false), .type("50000"),
                                            .click(x: 0.4, y: 0.5, label: "Format with", final: false)]
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: typeThenFormat)).steps.count, 2)
        XCTAssertTrue(ScreenStep.key("Enter", final: false).finishesTyping)
        XCTAssertFalse(ScreenStep.key("escape", final: false).finishesTyping)
        let finished = ScreenPlan(summary: "Done", steps: [])
        XCTAssertTrue(ScreenOneStep.first(of: finished).done)
        // The same click again (it would close the menu the first one opened): wait and look once.
        let conditional = ScreenStep.click(x: 0.624, y: 0.142, label: "Conditional Formatting", final: false)
        let again = ScreenPlan(summary: "", steps: [.click(x: 0.627, y: 0.139, label: "Conditional Formatting", final: false)])
        let held = ScreenOneStep.holdingRepeatedClick(again, lastStep: conditional)
        XCTAssertEqual(held?.steps, [.wait(1_000)])
        XCTAssertEqual(held?.done, false)
        XCTAssertNil(ScreenOneStep.holdingRepeatedClick(again, lastStep: .wait(1_000)))
        // The menu's first item opens just under that label: clicking it is the next step, not a repeat.
        let highlight = ScreenPlan(summary: "", steps: [.click(x: 0.625, y: 0.152, label: "Highlight Cells Rules…", final: false)])
        XCTAssertNil(ScreenOneStep.holdingRepeatedClick(highlight, lastStep: conditional))
        let greaterThan = ScreenPlan(summary: "", steps: [.click(x: 0.80, y: 0.152, label: "Greater Than…", final: false)])
        XCTAssertNil(ScreenOneStep.holdingRepeatedClick(greaterThan, lastStep: highlight.steps[0]))
    }

    func testBibblesPointerFliesQuickly() {
        let from = CGPoint(x: 100, y: 100)
        XCTAssertEqual(AgentPointerController.flightDuration(from: nil, to: from), 0)
        XCTAssertEqual(AgentPointerController.flightDuration(from: from, to: from), 0)
        XCTAssertEqual(AgentPointerController.flightDuration(from: from, to: CGPoint(x: 120, y: 100)), 0.06, accuracy: 0.001)
        let across = AgentPointerController.flightDuration(from: from, to: CGPoint(x: 1_400, y: 800))
        XCTAssertGreaterThan(across, 0.3)
        XCTAssertLessThanOrEqual(across, 0.34)
    }

    func testStepsAreSaidOnlyWhileBibblesWorks() {
        XCTAssertTrue(AgentNarration.speaks(during: .looking))
        XCTAssertTrue(AgentNarration.speaks(during: .running(done: 0, total: 1)))
        XCTAssertFalse(AgentNarration.speaks(during: .preview))
        XCTAssertFalse(AgentNarration.speaks(during: .done))
    }

    func testAClickThatMissedTheMenuItemGoesToTheItem() {
        // Luna's click landed on "Format as Table" while it meant "Greater Than…" in the open menu.
        XCTAssertTrue(ScreenClickSnap.missed(label: "Greater Than…", underneath: "Format as Table"))
        let items: [(title: String, frame: CGRect)] = [
            ("Greater Than...", CGRect(x: 1_120, y: 140, width: 160, height: 22)),
            ("Less Than...", CGRect(x: 1_120, y: 162, width: 160, height: 22))
        ]
        let missed = CGPoint(x: 820, y: 160)
        XCTAssertEqual(ScreenClickSnap.target(label: "Greater Than…", point: missed, items: items), CGPoint(x: 1_200, y: 151))
    }

    func testAClickIsLeftAloneWhenBibblesIsNotSure() {
        // On target, or nothing readable underneath: no change.
        XCTAssertFalse(ScreenClickSnap.missed(label: "Greater Than…", underneath: "Greater Than..."))
        XCTAssertFalse(ScreenClickSnap.missed(label: "Greater Than…", underneath: ""))
        XCTAssertFalse(ScreenClickSnap.missed(label: "", underneath: "Format as Table"))
        XCTAssertFalse(ScreenClickSnap.missed(label: "Highlight Cells Rules", underneath: "Highlight Cells Rules ▸"))
        let point = CGPoint(x: 820, y: 160)
        let item = CGRect(x: 1_120, y: 140, width: 160, height: 22)
        // Two items with that name, or none.
        XCTAssertNil(ScreenClickSnap.target(label: "OK", point: point,
                                            items: [("OK", item), ("OK", item.offsetBy(dx: 0, dy: 200))]))
        XCTAssertNil(ScreenClickSnap.target(label: "Greater Than…", point: point, items: [("Between...", item)]))
        // The same item listed twice still counts as one.
        XCTAssertNotNil(ScreenClickSnap.target(label: "Greater Than…", point: point,
                                               items: [("Greater Than…", item), ("Greater Than…", item)]))
        // Far across the screen, or already inside the item.
        XCTAssertNil(ScreenClickSnap.target(label: "Greater Than…", point: CGPoint(x: 100, y: 800), items: [("Greater Than…", item)]))
        XCTAssertNil(ScreenClickSnap.target(label: "Greater Than…", point: CGPoint(x: 1_130, y: 150), items: [("Greater Than…", item)]))
        // Only part of the name: never.
        XCTAssertNil(ScreenClickSnap.target(label: "Greater", point: point, items: [("Greater Than…", item)]))
    }

    func testTheEdgeFrameIsOneShapeWithRoundCorners() {
        let screen = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let strips = AgentEdgeFrame.strips(in: screen)
        XCTAssertEqual(strips.count, 4)
        // The sides hold the corners, which are no bigger than a side strip is wide (plus the curve's last bit at the top and bottom).
        XCTAssertEqual(strips[0].height, screen.height)
        XCTAssertGreaterThanOrEqual(AgentEdgeFrame.depth + AgentEdgeFrame.topDepth, AgentEdgeFrame.cornerRadius)
        // The strips meet edge to edge and never overlap.
        XCTAssertEqual(strips[2].minX, strips[0].maxX)
        XCTAssertEqual(strips[2].maxX, strips[1].minX)
        XCTAssertEqual(strips[3].maxY, screen.maxY)
        for (index, strip) in strips.enumerated() {
            for other in strips[(index + 1)...] { XCTAssertTrue(strip.intersection(other).isEmpty || strip.intersection(other).width == 0) }
        }
        // Thin at the top, by the menu bar.
        XCTAssertLessThanOrEqual(strips[3].height, 10)
        // Brightest at the edge, faint where the top strip stops (no visible step where the strips meet), gone at the depth.
        XCTAssertGreaterThan(AgentEdgeFrame.glow(at: 0), 0.5)
        XCTAssertLessThan(AgentEdgeFrame.glow(at: AgentEdgeFrame.topDepth), 0.06)
        XCTAssertEqual(AgentEdgeFrame.glow(at: AgentEdgeFrame.depth), 0)
        XCTAssertGreaterThan(AgentEdgeFrame.glow(at: 2), AgentEdgeFrame.glow(at: 6))
    }

    func testTheSoundWaveMovesOnlyWhileBibblesSpeaks() {
        for index in AgentWaveShape.heights.indices {
            for time in stride(from: 0.0, to: 3.0, by: 0.37) {
                let speaking = AgentWaveShape.level(index, time: time, speaking: true)
                let quiet = AgentWaveShape.level(index, time: time, speaking: false)
                XCTAssertTrue((0...1).contains(speaking))
                XCTAssertLessThanOrEqual(quiet, AgentWaveShape.heights[index] * 0.49)
            }
        }
        // Tallest in the middle.
        XCTAssertEqual(AgentWaveShape.heights.max(), 1)
        XCTAssertLessThan(AgentWaveShape.heights.first ?? 1, 0.3)
    }

    func testOnlyClicksOnTheSameSpotRepeat() {
        // Points are 0…1: two clicks far apart are never "the same click" (they all used to look alike).
        let topLeft = ScreenStep.click(x: 0.10, y: 0.10, label: "", final: false)
        let bottomRight = ScreenStep.click(x: 0.90, y: 0.90, label: "", final: false)
        XCTAssertFalse(topLeft.repeats(bottomRight))
        XCTAssertNotEqual(topLeft.repeatKey, bottomRight.repeatKey)
        XCTAssertTrue(topLeft.repeats(.click(x: 0.105, y: 0.095, label: "OK", final: false)))
        XCTAssertFalse(topLeft.repeats(.click(x: 0.10, y: 0.13, label: "", final: false)))
        XCTAssertTrue(ScreenStep.clickItem(4, label: "Bold", final: false).repeats(.clickItem(4, label: "", final: false)))
        XCTAssertTrue(ScreenStep.same([topLeft, .key("return", final: false)], [topLeft, .key("return", final: false)]))
        XCTAssertFalse(ScreenStep.same([topLeft], [bottomRight]))
        XCTAssertFalse(ScreenStep.same([topLeft], [topLeft, topLeft]))
        // 23 Dec, DaVinci Resolve: the same panel scrolled down and up for four looks, a few points apart each time.
        let down = ScreenStep.scroll(direction: "down", amount: 5, x: 0.52, y: 0.61)
        XCTAssertTrue(down.repeats(.scroll(direction: "down", amount: 3, x: 0.55, y: 0.64)), "the amount doesn't matter")
        XCTAssertFalse(down.repeats(.scroll(direction: "up", amount: 5, x: 0.52, y: 0.61)))
        XCTAssertFalse(down.repeats(.scroll(direction: "down", amount: 5, x: 0.52, y: 0.75)), "another panel")
        XCTAssertFalse(down.repeats(.scroll(direction: "down", amount: 5, x: nil, y: nil)))
        XCTAssertTrue(ScreenStep.scroll(direction: "up", amount: 2, x: nil, y: nil).repeats(.scroll(direction: "up", amount: 9, x: nil, y: nil)))
        // No scripts in these apps: a script is skipped for the screen step after it, or Bibbles looks again.
        let script = ScreenStep.script(.run(app: "Microsoft Excel", code: "get name of active sheet", about: "read"))
        let mixed = ScreenOneStep.first(of: ScreenPlan(summary: "", steps: [script, .click(x: 1, y: 2, label: "Home", final: false)]))
        XCTAssertEqual(mixed.steps, [.click(x: 1, y: 2, label: "Home", final: false)])
        XCTAssertFalse(mixed.done)
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: [script])).steps, [.wait(300)])
    }

    /// 22 Dec, DaVinci Resolve: the window and its Change Clip Duration dialog in turn, the same steps on each, three
    /// times over (rounds 23 to 28) until the look limit. The check against the last look alone never saw it.
    func testALoopOverTwoScreensIsCaught() {
        let window = "DaVinci Resolve – Edit; timeline: Text (5 s) selected"
        let dialog = "Change Clip Duration – Duration 00:00:05:00 – Change, Cancel"
        let open: [ScreenStep] = [.click(x: 0.30, y: 0.62, label: "Text", final: false), .key("cmd+d", final: false)]
        let set: [ScreenStep] = [.click(x: 0.52, y: 0.48, label: "Duration", final: false), .key("cmd+a", final: false),
                                 .type("00:00:03:00"), .press("Change")]
        var seen: [(steps: [ScreenStep], screen: String, round: Int)] = []
        XCTAssertNil(ScreenAgentSession.loopStart(steps: open, screen: window, seen: seen))
        seen.append((open, window, 23))
        XCTAssertNil(ScreenAgentSession.loopStart(steps: set, screen: dialog, seen: seen))
        seen.append((set, dialog, 24))
        // Back on the window, the same steps: a loop from round 23 (a click a hair off is the same click).
        XCTAssertEqual(ScreenAgentSession.loopStart(steps: open, screen: window, seen: seen), 23)
        let nudged: [ScreenStep] = [.click(x: 0.304, y: 0.617, label: "Text", final: false), .key("cmd+d", final: false)]
        XCTAssertEqual(ScreenAgentSession.loopStart(steps: nudged, screen: window, seen: seen), 23)
        // The latest such look counts.
        seen.append((open, window, 25))
        XCTAssertEqual(ScreenAgentSession.loopStart(steps: open, screen: window, seen: seen), 25)
        // The screen changed (the title is 3 s now), or other steps on it: no loop.
        XCTAssertNil(ScreenAgentSession.loopStart(steps: open, screen: window.replacingOccurrences(of: "5 s", with: "3 s"), seen: seen))
        let returnInstead: [ScreenStep] = [.click(x: 0.52, y: 0.48, label: "Duration", final: false), .key("cmd+a", final: false),
                                           .type("00:00:03:00"), .key("return", final: false)]
        XCTAssertNil(ScreenAgentSession.loopStart(steps: returnInstead, screen: dialog, seen: seen))
        let line = ScreenAgentSession.loopLine(looksAgo: 2, steps: ["click “Text”", "press cmd+d"])
        XCTAssertTrue(line.hasPrefix("LOOP: 2 looks ago you were on this same screen"))
        XCTAssertTrue(line.contains("(click “Text”, press cmd+d)"))
        XCTAssertTrue(line.contains("press return after typing into a box"))
        XCTAssertEqual(ScreenAgentSession.seenLooksKept, 16)
    }

    /// A look that only waits while a job runs (a render, an export, a download) is watched for free, and never a repeat.
    func testAJobUnderWayIsWatchedNotTakenForARepeat() {
        // 22 Dec, DaVinci Resolve: 9 of 10 parts done and the render running; its second "wait" look was taken for a
        // repeat and the limit fell from 40 to 29, so the task stopped while the file rendered.
        XCTAssertTrue(ScreenStep.onlyWaits([.wait(3_000)]))
        XCTAssertTrue(ScreenStep.onlyWaits([.wait(1_000), .wait(2_000)]))
        XCTAssertFalse(ScreenStep.onlyWaits([]))
        XCTAssertFalse(ScreenStep.onlyWaits([.press("Render All"), .wait(3_000)]))
        // The next look first watches the screen only when every step ran and the last one was a wait.
        XCTAssertEqual(ScreenAgentSession.endsWithWait([.wait(3_000)], done: 1, wentWrong: false), true)
        XCTAssertEqual(ScreenAgentSession.endsWithWait([.press("Render All"), .wait(3_000)], done: 2, wentWrong: false), false)
        XCTAssertNil(ScreenAgentSession.endsWithWait([.press("Render All"), .wait(3_000)], done: 1, wentWrong: false))
        XCTAssertNil(ScreenAgentSession.endsWithWait([.wait(3_000)], done: 1, wentWrong: true))
        XCTAssertNil(ScreenAgentSession.endsWithWait([.wait(3_000), .press("OK")], done: 2, wentWrong: false))
        XCTAssertNil(ScreenAgentSession.endsWithWait([], done: 0, wentWrong: false))
        // Settled: still long enough since the last change (4 s while a job runs, 1.6 s after other steps); a screen
        // that never changed while a job runs, once 6 s have passed.
        XCTAssertTrue(ScreenAgentSession.settled(sinceChange: 4.2, changed: true, elapsed: 20, waitOnly: true))
        XCTAssertFalse(ScreenAgentSession.settled(sinceChange: 3.4, changed: true, elapsed: 30, waitOnly: true))
        XCTAssertFalse(ScreenAgentSession.settled(sinceChange: 5.1, changed: false, elapsed: 5.1, waitOnly: true))
        XCTAssertTrue(ScreenAgentSession.settled(sinceChange: 6.8, changed: false, elapsed: 6.8, waitOnly: true))
        XCTAssertTrue(ScreenAgentSession.settled(sinceChange: 1.7, changed: false, elapsed: 1.7, waitOnly: false))
        XCTAssertTrue(ScreenAgentSession.settled(sinceChange: 1.7, changed: true, elapsed: 3.4, waitOnly: false))
        XCTAssertFalse(ScreenAgentSession.settled(sinceChange: 0.9, changed: true, elapsed: 3.4, waitOnly: false))
        XCTAssertEqual(ScreenAgentSession.jobWaitLimit, 60)
        XCTAssertLessThan(ScreenAgentSession.pageWaitLimit, ScreenAgentSession.jobWaitLimit)
        XCTAssertEqual(ScreenAgentSession.watchedArea.minY, 0.04, accuracy: 0.001, "the menu bar's clock is left out")
        // What the planner is told: no screen text, and nothing after a page that loaded at once.
        XCTAssertEqual(ScreenAgentSession.waitedLine(ms: 14_200, changed: true, settled: true, waitOnly: true),
                       "Waited 14 s while the screen changed, until it stopped changing")
        XCTAssertEqual(ScreenAgentSession.waitedLine(ms: 60_000, changed: true, settled: false, waitOnly: true),
                       "Waited 60 s and the screen was still changing (it may still be working: wait again if it shows progress)")
        XCTAssertEqual(ScreenAgentSession.waitedLine(ms: 6_400, changed: false, settled: true, waitOnly: true),
                       "Waited 6 s and the screen didn't change")
        XCTAssertNil(ScreenAgentSession.waitedLine(ms: 1_700, changed: true, settled: true, waitOnly: false))
        XCTAssertNil(ScreenAgentSession.waitedLine(ms: 1_700, changed: false, settled: true, waitOnly: false))
        XCTAssertNotNil(ScreenAgentSession.waitedLine(ms: 12_000, changed: true, settled: true, waitOnly: false))
        // The planner ends with a wait after starting a job, and while it runs.
        let system = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(system.contains("After starting a job (a render, an export, an upload, a download, an install)"))
        XCTAssertTrue(system.contains("or for a job: a render, an export, a download"))
    }

    /// A value typed where the app said nothing about the keyboard: left before a button only when it is one line.
    func testAOneLineValueIsLeftBeforeAButton() {
        XCTAssertTrue(ScreenTypedCheck.isOneLineValue("00:00:03:00"))
        XCTAssertTrue(ScreenTypedCheck.isOneLineValue(" Bibbles Test 2026 "))
        XCTAssertFalse(ScreenTypedCheck.isOneLineValue("Hi Rahul,\nSee you at 5."))
        XCTAssertFalse(ScreenTypedCheck.isOneLineValue("   "))
        XCTAssertFalse(ScreenTypedCheck.isOneLineValue(String(repeating: "a", count: 61)))
        XCTAssertEqual(ScreenAX.oneLineRoles, ["AXTextField", "AXComboBox"])
        // The task plan: one part for each thing named, up to 10.
        XCTAssertEqual(ScreenChecklist.maxItems, 10)
        XCTAssertEqual(ScreenChecklist.cleaned((1...12).map { "Part \($0)" }).count, 10)
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("one for each thing the user named"))
    }

    /// A text box that says "not focused" after a click on it: typing may follow, unless the app names another place in
    /// the same window (DaVinci Resolve's new project window said no while the cursor was in the box).
    func testAClickedBoxIsTypedIntoWhenTheAppDoesNotSayWhereTheKeyboardIs() {
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: true, named: .other(sameWindow: true)), .ready)
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: nil, named: .other(sameWindow: true)), .ready, "no answer: the typing asks the app")
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: false, named: .theBox), .ready)
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: false, named: .nothing), .unsaid)
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: false, named: .other(sameWindow: false)), .unsaid)
        XCTAssertEqual(ScreenBoxFocus.answer(boxSays: false, named: .other(sameWindow: true)), .elsewhere, "nothing is typed")
        XCTAssertTrue(ScreenAX.itemRowRoles.isSuperset(of: ["AXRow", "AXCell", "AXOutline"]), "a file's name in a list isn't a box to type in")
        // What the box shows after the typing.
        XCTAssertEqual(ScreenBoxFocus.shown(typed: "My  Film", value: "my film"), .typed)
        XCTAssertEqual(ScreenBoxFocus.shown(typed: "5000", value: "5,000.00"), .typed)
        XCTAssertEqual(ScreenBoxFocus.shown(typed: "My Film", value: "Untitled Project 1"), .different)
        XCTAssertEqual(ScreenBoxFocus.shown(typed: "My Film", value: ""), .different)
        XCTAssertEqual(ScreenBoxFocus.shown(typed: "My Film", value: nil), .unread)
    }

    func testAMenuWayThatWorkedRunsAgainInOneLook() {
        let conditional = ScreenStep.click(x: 0.598, y: 0.072, label: "Conditional Formatting", final: false)
        let highlight = ScreenStep.click(x: 0.61, y: 0.14, label: "Highlight Cells Rules", final: false)
        let contains = ScreenStep.click(x: 0.83, y: 0.29, label: "Text that Contains…", final: false)
        var known: [ScreenStep] = []
        for step in [conditional, highlight, contains, .type("France"), conditional] { ScreenOneStep.remember(step, in: &known) }
        XCTAssertEqual(known, [conditional, highlight, contains])
        // The same three clicks again (copied from the list, a hair off): one look, then the window is filled next look.
        let again: [ScreenStep] = [.click(x: 0.599, y: 0.071, label: "Conditional Formatting", final: false), highlight,
                                   .click(x: 0.831, y: 0.29, label: "Text that Contains...", final: false), .type("Great Britain")]
        XCTAssertEqual(ScreenOneStep.replayLength(again, earlierClicks: known), 3)
        let one = ScreenOneStep.first(of: ScreenPlan(summary: "", steps: again), earlierClicks: known)
        XCTAssertEqual(one.steps, Array(again.prefix(3)))
        XCTAssertFalse(one.done)
        // Nothing known yet: two steps at most, as before.
        XCTAssertEqual(ScreenOneStep.first(of: ScreenPlan(summary: "", steps: again)).steps.count, 2)
        // A click somewhere new, or with another name, ends the replay there.
        let elsewhere: [ScreenStep] = [conditional, .click(x: 0.7, y: 0.4, label: "Highlight Cells Rules", final: false), contains]
        XCTAssertEqual(ScreenOneStep.replayLength(elsewhere, earlierClicks: known), 1)
        let renamed: [ScreenStep] = [conditional, .click(x: 0.61, y: 0.14, label: "Top/Bottom Rules", final: false)]
        XCTAssertEqual(ScreenOneStep.replayLength(renamed, earlierClicks: known), 1)
        XCTAssertEqual(ScreenOneStep.replayLength([.click(x: 0.598, y: 0.072, label: "", final: false), highlight], earlierClicks: known), 0)
        // Never more than four in one look.
        XCTAssertEqual(ScreenOneStep.replayLength(Array(repeating: conditional, count: 6), earlierClicks: known),
                       ScreenOneStep.maxReplayedClicks)
        // The planner reads where they were, from 0 to 1000.
        let told = ScreenOneStep.knownClicks(known)
        XCTAssertTrue(told.contains("“Conditional Formatting” 598,72"))
        XCTAssertTrue(told.contains("“Text that Contains…” 830,290"))
        XCTAssertEqual(ScreenOneStep.knownClicks([]), "")
    }

    func testAFailedStepIsTriedAnotherWay() {
        XCTAssertTrue(ScreenStepRecovery.recovers("couldn't choose “Classic”", stoppedByUser: false, inARow: 0))
        // Figma, 21 Dec: a click that didn't go through is looked at again, in every round.
        XCTAssertTrue(ScreenStepRecovery.recovers("The click target changed. Inspect the current screen.", stoppedByUser: false, inARow: 0))
        XCTAssertTrue(ScreenStepRecovery.recovers(ScreenOneStep.notThereLine("Highlight Cells Rules"), stoppedByUser: false, inARow: 1))
        // At most two in a row, never after Stop, a "no", a never-pressed button or a limit.
        XCTAssertFalse(ScreenStepRecovery.recovers("couldn't choose “Classic”", stoppedByUser: false, inARow: ScreenStepRecovery.maxInARow))
        XCTAssertFalse(ScreenStepRecovery.recovers("couldn't choose “Classic”", stoppedByUser: true, inARow: 0))
        XCTAssertFalse(ScreenStepRecovery.recovers("you stopped before “Send”", stoppedByUser: false, inARow: 0))
        XCTAssertFalse(ScreenStepRecovery.recovers("“Delete” is never pressed by Bibbles", stoppedByUser: false, inARow: 0))
        XCTAssertFalse(ScreenStepRecovery.recovers("reached the 60-step limit", stoppedByUser: false, inARow: 0))
        XCTAssertFalse(ScreenStepRecovery.recovers(nil, stoppedByUser: false, inARow: 0))
        let line = ScreenStepRecovery.line(step: "Choose “Classic” in “Style”", problem: "couldn't choose “Classic”")
        XCTAssertTrue(line.hasPrefix(ScreenStepRecovery.prefix))
        XCTAssertTrue(line.contains("Choose “Classic” in “Style” (couldn't choose “Classic”)"))
        // A replayed item counts as there only when its name is read under the point.
        XCTAssertTrue(ScreenClickSnap.lands(label: "Text that Contains…", underneath: "Text that Contains..."))
        XCTAssertFalse(ScreenClickSnap.lands(label: "Text that Contains…", underneath: ""))
        XCTAssertFalse(ScreenClickSnap.lands(label: "Text that Contains…", underneath: "Format as Table"))
        // The prompt knows Excel has no blue preset and how to get one.
        XCTAssertTrue(ScreenAgentPrompt.excelColours.contains("Custom Format…"))
        XCTAssertTrue(ScreenGuide.office.text.contains("Fill tab"))
    }

    func testScriptStepsAreRead() {
        let raw = #"{"summary":"Read the sheet","done":false,"steps":[{"action":"applescript","app":"Microsoft Excel","about":"Read the header row","code":"tell application \"Microsoft Excel\" to get value of row 1 of used range of active sheet"},{"action":"script_terms","app":"Microsoft Excel","query":"format condition"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(raw).plan?.steps, [
            .script(.run(app: "Microsoft Excel",
                         code: #"tell application "Microsoft Excel" to get value of row 1 of used range of active sheet"#,
                         about: "Read the header row")),
            .script(.terms(app: "Microsoft Excel", query: "format condition"))
        ])
        XCTAssertTrue(ScreenPlanParser.parse(raw).plan?.steps.allSatisfy(\.worksWithoutScreen) == true)
        XCTAssertNil(ScreenPlanParser.step(from: ["action": "script", "app": "Excel"]))
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("READ IT BACK"))
        let system = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(ScreenGuide.office.text.contains("Highlight Cells Rules ▸ Greater Than…"))
        XCTAssertTrue(ScreenGuide.office.text.contains("Name Box"))
        XCTAssertTrue(system.contains("CLEAR THE WAY FIRST"))
    }

    func testConnectedAppStepsAreRead() {
        let raw = #"{"summary":"Find Notion actions","done":false,"steps":[{"action":"find_app_action","app":"Notion","query":"create page"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(raw).plan?.steps, [.findAppAction(app: "Notion", query: "create page")])
        let run = #"{"summary":"Make the page","done":false,"steps":[{"action":"app_action","app_tool":"notion_create_notion_page","arguments_json":"{\"title\":\"Plan\"}"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(run).plan?.steps, [.appAction(tool: "NOTION_CREATE_NOTION_PAGE", arguments: #"{"title":"Plan"}"#)])
        let object = #"{"summary":"x","done":false,"steps":[{"action":"app_action","app_tool":"GMAIL_SEND_EMAIL","arguments":{"to":"a@b.com"}}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(object).plan?.steps, [.appAction(tool: "GMAIL_SEND_EMAIL", arguments: #"{"to":"a@b.com"}"#)])
        let bad = #"{"summary":"x","done":false,"steps":[{"action":"app_action","app_tool":"rm -rf"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(bad).plan?.steps ?? [], [])
        let strict = ScreenPlanParser.strictSchema
        XCTAssertTrue(String(describing: strict).contains("arguments_json"))
        XCTAssertEqual(ScreenAgentPrompt.connectedApps([]), "")
        XCTAssertTrue(ScreenAgentPrompt.connectedApps([ConnectedApp.named("notion")!]).contains("find_app_action"))
    }

    func testConnectedAppsKnowTheirTools() {
        XCTAssertEqual(ConnectedApp.owner(ofTool: "GOOGLECALENDAR_CREATE_EVENT")?.slug, "googlecalendar")
        XCTAssertEqual(ConnectedApp.owner(ofTool: "GOOGLEDOCS_CREATE_DOCUMENT")?.slug, "googledocs")
        XCTAssertNil(ConnectedApp.owner(ofTool: "DROPBOX_UPLOAD"))
        XCTAssertTrue(ConnectedApp.asksFirst("GMAIL_SEND_EMAIL"))
        XCTAssertTrue(ConnectedApp.asksFirst("NOTION_ARCHIVE_NOTION_PAGE"))
        XCTAssertFalse(ConnectedApp.asksFirst("NOTION_CREATE_NOTION_PAGE"))
        XCTAssertEqual(ScreenPlanValidator.toolTitle("NOTION_CREATE_NOTION_PAGE", app: ConnectedApp.named("notion")), "create notion page")
    }

    func testComposioRepliesAreRead() {
        let link: [String: Any] = ["redirect_url": "https://connect.composio.dev/link/x", "connected_account_id": "ca_1"]
        XCTAssertEqual(Composio.link(in: link)?.account, "ca_1")
        XCTAssertNil(Composio.link(in: ["redirect_url": "http://evil.test", "connected_account_id": "ca_1"]))
        let accounts: [String: Any] = ["items": [
            ["id": "ca_1", "status": "ACTIVE", "toolkit": ["slug": "notion"]],
            ["id": "ca_2", "status": "INITIATED", "toolkit": ["slug": "gmail"]],
        ]]
        XCTAssertEqual(Composio.activeAccounts(in: accounts), ["notion": "ca_1"])
        let tools: [String: Any] = ["items": [[
            "slug": "NOTION_CREATE_NOTION_PAGE", "description": "Creates a page",
            "input_parameters": ["required": ["parent_id"], "properties": ["title": ["type": "string"], "parent_id": ["type": "string"]]],
        ]]]
        XCTAssertEqual(Composio.toolLines(in: tools),
                       ["NOTION_CREATE_NOTION_PAGE: Creates a page · arguments: parent_id (string, required), title (string)"])
        if case .failure(let problem) = Composio.result(in: ["successful": false, "error": "no access"]) {
            XCTAssertEqual(problem.message, "no access")
        } else { XCTFail("a failed tool must fail") }
        if case .success(let text) = Composio.result(in: ["successful": true, "data": ["id": "p1"]]) {
            XCTAssertEqual(text, #"{"id":"p1"}"#)
        } else { XCTFail("a good tool must succeed") }
        let invalid: [String: Any] = ["error": ["message": "Invalid request data provided",
                                                "errors": [["path": ["arguments", "parent_id"], "message": "Required"]]]]
        XCTAssertEqual(Composio.problem(status: 400, object: invalid).message, "Invalid request data provided · arguments.parent_id: Required")
        let guide = Composio.argumentGuide(in: ["input_parameters": ["required": ["parent_id"], "properties": [
            "parent_id": ["type": "string", "description": "The parent page"],
            "children": ["type": "array", "items": ["type": "object", "properties": ["content": [:], "type": [:]]]]]]])
        XCTAssertEqual(guide, "- parent_id (string, required): The parent page\n- children (array of {content, type}): ")
        let search: [String: Any] = ["successful": true, "data": ["response_data": ["results": [
            ["object": "page", "id": "p1", "parent": ["type": "database_id", "database_id": "db1"],
             "properties": ["Name": ["type": "title", "title": [["plain_text": "Mohit"]]]]],
            ["object": "page", "id": "p2", "parent": ["type": "workspace", "workspace": true], "title": [["plain_text": "Home"]]],
        ]]]]
        if case .success(let text) = Composio.result(in: search) {
            XCTAssertEqual(text, "2 results:\npage · “Mohit” · id p1 · a row in a database (db1): can't hold new pages\n"
                + "page · “Home” · id p2 · top level · CAN hold new pages")
        } else { XCTFail("a search must list its results") }
        XCTAssertEqual(Composio.resultLink(in: ["data": ["url": "https://www.notion.so/Plan-1"]])?.host, "www.notion.so")
        XCTAssertNil(Composio.resultLink(in: ["data": ["url": "javascript:alert(1)"]]))
        XCTAssertEqual(ConnectedApp.named("notion")?.macApp, "notion.id")
        let mail: [String: Any] = ["successful": true, "data": ["messages": [[
            "messageId": "m1", "threadId": "t1", "sender": "Asha <asha@x.com>", "messageTimestamp": "2026-12-15T09:00:00Z",
            "subject": "Invoice", "labelIds": ["UNREAD"], "preview": ["body": "Please pay\n by Friday"]]]]]
        if case .success(let text) = Composio.result(in: mail) {
            XCTAssertEqual(text, "1 result:\nemail · from Asha <asha@x.com> · 2026-12-15T09:00:00Z · “Invoice” · Please pay by Friday · unread · id m1 · thread t1")
        } else { XCTFail("emails must be listed") }
        XCTAssertNil(Composio.arguments(from: "not json"))
        XCTAssertEqual(Composio.arguments(from: nil)?.isEmpty, true)
        let request = DeveloperKeyTester.request(for: .composio, key: "test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test")
        XCTAssertEqual(request.url?.host, "backend.composio.dev")
    }

    func testAScreenshotIsSavedByBibblesNotTheShortcutKeys() {
        let box = #"{"summary":"Save the astronaut","done":true,"steps":[{"action":"save_screenshot","x":270,"y":340,"to_x":420,"to_y":520,"name":"Astronaut","folder":"Desktop"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(box).plan?.steps,
                       [.saveScreenshot(x: 0.27, y: 0.34, toX: 0.42, toY: 0.52, name: "Astronaut", folder: "Desktop")])
        let whole = #"{"summary":"x","done":true,"steps":[{"action":"take_screenshot"}]}"#
        XCTAssertEqual(ScreenPlanParser.parse(whole).plan?.steps,
                       [.saveScreenshot(x: nil, y: nil, toX: nil, toY: nil, name: nil, folder: nil)])
        XCTAssertTrue(ScreenGuide.screenshot.text.contains("never press cmd+shift+3, 4 or 5"))
    }

    func testAnActionIsFoundWhateverTheWording() {
        let tools: [String: Any] = ["items": [
            ["slug": "GMAIL_ADD_LABEL_TO_EMAIL", "description": "Adds a label to an email message"],
            ["slug": "GMAIL_CREATE_EMAIL_DRAFT", "description": "Creates a Gmail email draft"],
            ["slug": "GMAIL_FETCH_EMAILS", "description": "Fetches a list of email messages, filtering by query (is:unread)"],
            ["slug": "GMAIL_SEND_EMAIL", "description": "Sends an email"],
        ]]
        XCTAssertEqual(Composio.ranked(tools, for: "list unread inbox messages").first?["slug"] as? String, "GMAIL_FETCH_EMAILS")
        XCTAssertEqual(Composio.ranked(tools, for: "write a draft").first?["slug"] as? String, "GMAIL_CREATE_EMAIL_DRAFT")
        XCTAssertEqual(Composio.ranked(tools, for: "zzz").count, 4)
    }

    func testFilesFromTheMacAreUploadedSafely() {
        let tool: [String: Any] = ["input_parameters": ["properties": [
            "image_file": ["type": "object", "properties": ["name": [:], "s3key": [:], "mimetype": [:]]],
            "child_image_files": ["type": "array", "items": ["type": "object", "properties": ["s3key": [:]]]],
            "caption": ["type": "string"]]]]
        XCTAssertEqual(Composio.fileArguments(in: tool), ["image_file": false, "child_image_files": true])
        let lines = Composio.toolLines(in: ["items": [["slug": "INSTAGRAM_CREATE_MEDIA_CONTAINER"].merging(tool) { a, _ in a }]])
        XCTAssertTrue(lines.first?.contains("image_file (FILE: give a path on the Mac") == true)
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("Never use it for work Bibbles can do itself"))
        let home = URL(fileURLWithPath: "/Users/m")
        XCTAssertEqual(Composio.fileURL("~/Desktop/insta.png", home: home)?.path, "/Users/m/Desktop/insta.png")
        XCTAssertNil(Composio.fileURL("/Users/m/Library/Keychains/login", home: home))
        XCTAssertNil(Composio.fileURL("/Users/m/.ssh/id_rsa", home: home))
        XCTAssertNil(Composio.fileURL("/etc/passwd", home: home))
        XCTAssertNil(Composio.fileURL("/Users/m/../other/x", home: home))
        XCTAssertNil(Composio.localPath(["name": "x.png", "s3key": "k"]))
        XCTAssertEqual(Composio.uploadTarget(in: ["key": "k2", "type": "existing"])?.key, "k2")
        XCTAssertNil(Composio.instagramCanvas(width: 1080, height: 1080))
        XCTAssertEqual(Composio.instagramCanvas(width: 1000, height: 2000)?.width, 1440)
        XCTAssertEqual(Composio.instagramCanvas(width: 1000, height: 2000)?.height, 1800)
        let square = NSImage(size: NSSize(width: 20, height: 40), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        let png = NSBitmapImageRep(data: square.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let jpeg = ConnectedAppsStore.instagramPhoto(png)
        XCTAssertEqual(jpeg?.prefix(2), Data([0xFF, 0xD8]))
    }

    func testRequestsForAConnectedAppGoThere() {
        let apps = ["notion", "gmail"].compactMap { ConnectedApp.named($0) }
        func names(_ text: String) -> [String] { ConnectedAppRouting.apps(for: text, among: apps).map(\.name) }
        XCTAssertEqual(names("draft a mail to Asha saying I'm late"), ["Gmail"])
        XCTAssertEqual(names("send a mail to myself"), ["Gmail"])
        XCTAssertEqual(names("mujhe ek mail likho boss ko"), ["Gmail"])
        XCTAssertEqual(names("put my last 3 email subjects in my Notion page"), ["Notion", "Gmail"])
        XCTAssertEqual(names("write an email in Apple Mail to Sam"), [])
        XCTAssertEqual(names("how does email work"), [])
        XCTAssertEqual(names("open Safari"), [])
        XCTAssertEqual(ConnectedAppRouting.apps(for: "send a mail to myself", among: []).count, 0)
        let withInstagram = apps + [ConnectedApp.named("instagram")!]
        XCTAssertEqual(ConnectedAppRouting.apps(for: "post this photo on insta", among: withInstagram).map(\.name), ["Instagram"])
        XCTAssertEqual(ConnectedAppRouting.apps(for: "reply to the comments on my last Instagram post", among: withInstagram).map(\.name), ["Instagram"])
        XCTAssertTrue(ConnectedApp.asksFirst("INSTAGRAM_CREATE_MEDIA_CONTAINER") == false)
        XCTAssertTrue(ConnectedApp.asksFirst("INSTAGRAM_PUBLISH_MEDIA"))
        XCTAssertTrue(ScreenAgentPrompt.connectedApps(apps, request: "draft a mail to Sam").contains("THIS REQUEST IS FOR GMAIL"))
        XCTAssertFalse(ScreenAgentPrompt.connectedApps(apps, request: "open Safari").contains("THIS REQUEST"))
    }

    func testAWaitingCardSaysItNeedsYou() throws {
        var card = AgentTaskCard.fromSummary(question: "sign me up", summary: "Filled 4 fields.", app: "Safari", bundleID: nil)
        card.status = .waiting
        let data = try JSONEncoder().encode(card)
        XCTAssertEqual(try JSONDecoder().decode(AgentTaskCard.self, from: data).status, .waiting)
        XCTAssertEqual(AgentTaskCard.Status.waiting.label, "Needs you")
        XCTAssertEqual(AgentTaskCard.Status.handedOver.label, "Your turn")
    }

    func testConnectedAppTasksSkipTheScreen() {
        let apps = ConnectedApp.all
        XCTAssertTrue(ConnectedAppRouting.isAPIOnly("find the latest comment on my insta latest post", among: apps))
        XCTAssertTrue(ConnectedAppRouting.isAPIOnly("make a notion page called Launch Checklist with 5 to-dos", among: apps))
        XCTAssertTrue(ConnectedAppRouting.isAPIOnly("send a mail to myself saying hello", among: apps))
        XCTAssertFalse(ConnectedAppRouting.isAPIOnly("summarize this email", among: apps))
        XCTAssertFalse(ConnectedAppRouting.isAPIOnly("open instagram website and like the latest post", among: apps))
        XCTAssertFalse(ConnectedAppRouting.isAPIOnly("reply to the latest email from rahul in apple mail", among: apps))
        XCTAssertFalse(ConnectedAppRouting.isAPIOnly("send a mail to myself", among: []))
        XCTAssertTrue(ScreenStep.appAction(tool: "GMAIL_SEND_EMAIL", arguments: "{}").worksWithoutScreen)
        XCTAssertFalse(ScreenStep.type("hello").worksWithoutScreen)
    }

    @MainActor
    func testOnlySignInOrSubmitStepsWaitForACodePage() {
        let point = CGPoint(x: 10, y: 10)
        XCTAssertTrue(ScreenAgentSession.mayLeadToUserStep([.click(point, label: "Sign in", final: false)]))
        XCTAssertTrue(ScreenAgentSession.mayLeadToUserStep([.click(point, label: "Buy now", final: true)]))
        XCTAssertTrue(ScreenAgentSession.mayLeadToUserStep([.type("rahul"), .key("return", final: false)]))
        XCTAssertFalse(ScreenAgentSession.mayLeadToUserStep([.click(point, label: "Search box", final: false), .type("lofi music")]))
        XCTAssertFalse(ScreenAgentSession.mayLeadToUserStep([.press("Bold")]))
    }
}
#endif

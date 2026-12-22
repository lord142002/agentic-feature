#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// verifyTask: no real screen or model; pixels, boxes and answers are made up here.
final class ScreenVerifierTests: XCTestCase {
    private func pixels(_ values: [UInt8], columns: Int = 96, rows: Int = 62) -> ScreenPixels {
        ScreenPixels(columns: columns, rows: rows, values: values, sourceWidth: 1_512)
    }

    /// The Settings switch and the old `defaults write … bibbles.dev.verifyTask` use the same key; on by default.
    func testTheCheckIsOnUnlessTurnedOffInSettings() {
        XCTAssertEqual(ScreenVerifier.key, "bibbles.dev.verifyTask")
        let saved = UserDefaults.standard.object(forKey: ScreenVerifier.key)
        defer { UserDefaults.standard.set(saved, forKey: ScreenVerifier.key) }
        UserDefaults.standard.removeObject(forKey: ScreenVerifier.key)
        XCTAssertTrue(ScreenVerifier.isOn)
        UserDefaults.standard.set(false, forKey: ScreenVerifier.key)
        XCTAssertFalse(ScreenVerifier.isOn)
    }

    func testWhatTheTaskChangedIsFoundByComparingTheScreenBeforeAndAfter() {
        let columns = 96, rows = 62
        let before = [UInt8](repeating: 200, count: columns * rows)
        var after = before
        // Three cards in a row, two blocks apart: one result.
        for card in 0..<3 { for row in 20...35 { for column in (30 + card * 13)...(40 + card * 13) { after[row * columns + column] = 255 } } }
        after[5 * columns + 90] = 0   // a caret blinking somewhere else
        let box = ScreenPixels.changedBox(before: pixels(before), after: pixels(after))
        XCTAssertEqual(Double(box?.minX ?? 0), 30.0 / 96, accuracy: 0.001)
        XCTAssertEqual(Double(box?.maxX ?? 0), 67.0 / 96, accuracy: 0.001, "the three cards are one box")
        XCTAssertEqual(Double(box?.minY ?? 0), 20.0 / 62, accuracy: 0.001)
        XCTAssertNil(ScreenPixels.changedBox(before: pixels(before), after: pixels(before)), "nothing changed")
        var lone = before
        lone[5 * columns + 90] = 0
        XCTAssertNil(ScreenPixels.changedBox(before: pixels(before), after: pixels(lone)), "one block alone is noise")
        let inWindow = ScreenPixels.changedBox(before: pixels(before), after: pixels(after),
                                               within: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertGreaterThanOrEqual(Double(inWindow?.minX ?? 0), 0.5, "only inside the app's window")
        XCTAssertNil(ScreenPixels.changedBox(before: pixels(before), after: pixels([1, 2], columns: 2, rows: 1)),
                     "two looks of different screens aren't compared")
    }

    func testThePlannersBoxAndTheChangedPartAreOneCropWhenCloseAndTwoWhenFar() {
        let planner = CGRect(x: 0.30, y: 0.30, width: 0.40, height: 0.30)
        XCTAssertEqual(ScreenVerifier.cropBoxes(planner: planner,
                                                changed: CGRect(x: 0.32, y: 0.32, width: 0.36, height: 0.28)).count, 1)
        let small = CGRect(x: 0.40, y: 0.30, width: 0.15, height: 0.15)
        XCTAssertEqual(ScreenVerifier.cropBoxes(planner: small, changed: CGRect(x: 0.02, y: 0.85, width: 0.06, height: 0.06)).count,
                       2, "one big box over both would make everything small again")
        XCTAssertTrue(ScreenVerifier.cropBoxes(planner: CGRect(x: 0, y: 0, width: 0.9, height: 0.9), changed: nil).isEmpty,
                      "a crop of most of the screen is the screen")
        XCTAssertTrue(ScreenVerifier.cropBoxes(planner: CGRect(x: 0.5, y: 0.5, width: 0.002, height: 0.3), changed: nil).isEmpty)
        XCTAssertTrue(ScreenVerifier.cropBoxes(planner: nil, changed: nil).isEmpty, "no box: the whole screen, sharp")
        let crop = ScreenVerifier.cropBoxes(planner: small, changed: nil)[0]
        XCTAssertLessThan(crop.minX, small.minX)
        XCTAssertGreaterThan(crop.maxX, small.maxX, "a margin keeps what is at the edge")
        XCTAssertEqual(ScreenVerifier.normalized(appKit: CGRect(x: 100, y: 100, width: 800, height: 500),
                                                 in: CGRect(x: 0, y: 0, width: 1_000, height: 1_000)),
                       CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.5), "a window measured from the top")
    }

    func testThePlannerSaysWhereTheResultIsWhenItIsDone() {
        let parsed = ScreenPlanParser.parse(#"{"summary":"Done","done":true,"steps":[],"result_box":{"x":120,"y":200,"to_x":420,"to_y":520}}"#)
        let box = parsed.plan?.resultBox
        XCTAssertEqual(Double(box?.minX ?? 0), 0.12, accuracy: 0.0001)
        XCTAssertEqual(Double(box?.maxY ?? 0), 0.52, accuracy: 0.0001)
        XCTAssertNil(ScreenPlanParser.parse(#"{"summary":"x","steps":[],"result_box":null}"#).plan?.resultBox)
        XCTAssertNotNil(ScreenPlanParser.resultBox(from: [420, 520, 120, 200]), "corners in any order")
        XCTAssertNil(ScreenPlanParser.resultBox(from: ["x": 10, "y": 10, "to_x": 10, "to_y": 900]), "no width: no box")
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("\"result_box\""))
        let strict = ScreenPlanParser.strictSchema["required"] as? [String]
        XCTAssertTrue(strict?.contains("result_box") ?? false, "OpenAI's strict format lists every field")
    }

    func testTheCheckersAnswerIsReadPartByPart() {
        let reply = #"""
        {"items":[{"ask":"grey circle","status":"fail","missing":"ovals","fix":"make width and height equal"},
        {"ask":"Basic","status":"pass","missing":"x","fix":"y"},{"ask":"auto layout","status":"cant_see","missing":"","fix":""},
        {"ask":"","status":"pass"}]}
        """#
        let verdict = ScreenVerifier.verdict(from: reply)
        XCTAssertEqual(verdict?.items.count, 3, "a part with no name is left out")
        XCTAssertEqual(verdict?.failed.map(\.ask), ["grey circle"])
        XCTAssertEqual(verdict?.unseen.count, 1)
        XCTAssertEqual(verdict?.items[1].fix, "", "a pass has nothing to fix")
        XCTAssertEqual(verdict?.passes, false)
        XCTAssertNil(ScreenVerifier.verdict(from: "Looks good!"))
        XCTAssertEqual(ScreenVerifier.status("Can't see"), .cantSee)
        XCTAssertEqual(ScreenVerifier.status(true), .pass)
    }

    func testNothingIsFixedByItselfInATaskThatSendsPaysDeletesOrPosts() {
        for request in ["Send this email to Rahul", "rahul ko report bhej do", "इसे डिलीट कर दो", "pay the electricity bill",
                        "post it on Instagram", "submit the form"] {
            XCTAssertTrue(ScreenVerifier.forbidsAutoFix(request), request)
        }
        for request in ["In Figma, create a frame named Pricing with three cards", "present the table nicely",
                        "mitali's birthday card in Canva"] {
            XCTAssertFalse(ScreenVerifier.forbidsAutoFix(request), request)
        }
    }

    func testATaskThatDeletesStillFixesAPartThatDeletesNothing() {
        func item(_ ask: String, _ fix: String) -> ScreenVerifier.Item {
            ScreenVerifier.Item(ask: ask, status: .fail, missing: "", fix: fix)
        }
        // 22 Dec, DaVinci Resolve: "…delete the middle part…, then add a title": the title started late.
        XCTAssertTrue(ScreenVerifier.mayFixSafely([item("add a text title saying Bibbles Demo for the first 5 seconds",
                                                        "Start the title on the first frame of the clip")]))
        XCTAssertFalse(ScreenVerifier.mayFixSafely([item("delete the middle part", "Select the middle clip and press Delete")]))
        XCTAssertFalse(ScreenVerifier.mayFixSafely([item("send the email to Rahul", "Click Send")]))
        XCTAssertFalse(ScreenVerifier.mayFixSafely([]))
        let point = CGPoint(x: 10, y: 10)
        var preview = ScreenPreview()
        preview.actions = [.drag(from: point, to: point, label: "title clip", final: false), .key("delete", final: false),
                           .click(point, label: "Send", final: false), .click(point, label: "Done", final: true),
                           .key("cmd+shift+backspace", final: false), .type("Bibbles Demo"), .menu(["Edit", "Delete"]),
                           .key("cmd+z", final: false)]
        preview.lines = (0..<8).map { .init(id: $0, text: "step \($0)", undoable: true) }
        let safe = ScreenVerifier.safeFix(preview)
        XCTAssertEqual(safe.lines.map(\.text), ["step 0", "step 5", "step 7"])
        XCTAssertEqual(safe.dropped.count, 5)
        XCTAssertTrue(safe.dropped.allSatisfy { $0.reason.contains("deleted again") })
        let findings = ScreenVerifier.findings([item("a title", "move it to the start")], safe: true)
        XCTAssertTrue(findings.top.contains(ScreenVerifier.safeFixLine))
        XCTAssertTrue(findings.full.hasSuffix(ScreenVerifier.safeFixLine))
        XCTAssertFalse(ScreenVerifier.findings([item("a title", "move it")]).full.contains(ScreenVerifier.safeFixLine))
    }

    func testAButtonThatPutTheScreenBackIsNotPressedAThirdTime() {
        let plain = ScreenPixels(columns: 20, rows: 10, values: [UInt8](repeating: 40, count: 200), sourceWidth: 1_512)
        var opened = [UInt8](repeating: 40, count: 200)
        for row in 0..<6 { for column in 0..<6 { opened[row * 20 + column] = 200 } }
        let panel = ScreenPixels(columns: 20, rows: 10, values: opened, sourceWidth: 1_512)
        // 22 Dec, DaVinci Resolve: the Titles button, pressed again and again.
        let titles = ScreenToggles.Press(name: "Titles", point: CGPoint(x: 120, y: 40))
        let again = ScreenToggles.Press(name: "Titles panel button", point: CGPoint(x: 126, y: 44))
        XCTAssertTrue(ScreenToggles.same(titles, again))
        XCTAssertFalse(ScreenToggles.same(titles, ScreenToggles.Press(name: "Effects", point: CGPoint(x: 300, y: 40))))
        let looks = [ScreenToggles.Look(pixels: plain, presses: [titles]), ScreenToggles.Look(pixels: panel, presses: [again])]
        XCTAssertEqual(ScreenToggles.toggle(looks: looks, now: plain), again)
        XCTAssertNil(ScreenToggles.toggle(looks: looks, now: panel), "still open: not on/off")
        XCTAssertNil(ScreenToggles.toggle(looks: [ScreenToggles.Look(pixels: plain, presses: [titles]),
                                                  ScreenToggles.Look(pixels: plain, presses: [again])], now: plain),
                     "the first press changed nothing")
        var preview = ScreenPreview()
        preview.actions = [.click(CGPoint(x: 118, y: 41), label: "Titles", final: false), .menu(["Workspace", "Effects"])]
        preview.lines = (0..<2).map { .init(id: $0, text: "step \($0)", undoable: true) }
        let kept = ScreenToggles.withoutToggles(preview, toggles: [again])
        XCTAssertEqual(kept.lines.map(\.text), ["step 1"])
        XCTAssertTrue(kept.dropped.first?.reason.contains("menu bar") == true)
        XCTAssertLessThan(ScreenToggles.line(again).count, 160)
        XCTAssertTrue(ScreenToggles.screenNote([again]).contains("Don't press it again"))
        XCTAssertEqual(ScreenToggles.screenNote([]), "")
    }

    func testTheSameGapComingBackEndsTheFixes() {
        func gap(_ ask: String) -> ScreenVerifier.Item { ScreenVerifier.Item(ask: ask, status: .fail, missing: "", fix: "") }
        XCTAssertTrue(ScreenVerifier.nothingFixed(before: [gap("grey circle at the top")], now: [gap("the grey circle at top of card")]))
        XCTAssertFalse(ScreenVerifier.nothingFixed(before: [gap("grey circle at the top")], now: [gap("button text centred")]),
                       "the circle was fixed: another part is a new gap")
        XCTAssertFalse(ScreenVerifier.nothingFixed(before: [], now: [gap("button text centred")]))
        XCTAssertEqual(ScreenVerifier.maxFixPasses, 2)
        XCTAssertEqual(ScreenVerifier.maxChecks, 4, "the first, one after each fix, one after looking closer")
        let block = ScreenVerifier.fixBlock([ScreenVerifier.Item(ask: "grey circle", status: .fail, missing: "ovals", fix: "make w = h")])
        XCTAssertTrue(block.hasPrefix(ScreenVerifier.fixPrefix))
        XCTAssertTrue(block.contains("1) Fix: make w = h. Wrong now: ovals. (Part of the request: grey circle)"))
        XCTAssertTrue(block.contains("don't start again"))
    }

    /// 22 Dec: a split asked at 12 s was made at 12.8 s; the timer read "00:12", the checker couldn't see the clip
    /// lengths, and the card said Done. Can't see is not a pass: the checker says what would show it.
    func testAPartTheCheckerCantSeeSaysWhatWouldShowIt() throws {
        let reply = """
        {"items":[{"ask":"split at 12 s","status":"cant_see","missing":"the timer only shows 00:12","fix":"","to_see":"select the middle clip and read its length"},
        {"ask":"last part first","status":"pass","missing":"","fix":"","to_see":"ignored"},
        {"ask":"a fade in the sound","status":"cant_see","missing":"","fix":"","to_see":""}]}
        """
        let verdict = try XCTUnwrap(ScreenVerifier.verdict(from: reply))
        XCTAssertEqual(verdict.unseen.map(\.toSee), ["select the middle clip and read its length", ""])
        XCTAssertEqual(verdict.items[1].toSee, "", "only a part it can't see has one")
        XCTAssertTrue(verdict.passes, "nothing wrong yet: the session looks closer before it says Done")
        let schema = try XCTUnwrap(ScreenVerifier.strictSchema["properties"] as? [String: Any])
        let item = try XCTUnwrap(((schema["items"] as? [String: Any])?["items"]) as? [String: Any])
        XCTAssertEqual(item["required"] as? [String], ["ask", "fix", "missing", "status", "to_see"])
        XCTAssertTrue(ScreenVerifier.instruction.contains("EXACT NUMBERS"))
        XCTAssertTrue(ScreenVerifier.instruction.contains("a timer showing \"00:12\" can be anywhere from 12.0 to 12.99"))
    }

    func testLookingCloserOnlyMakesThePartsShow() {
        let unseen = [ScreenVerifier.Item(ask: "split at 12 s", status: .cantSee, missing: "", fix: "",
                                          toSee: "select the middle clip and read its length")]
        let findings = ScreenVerifier.lookCloserFindings(unseen)
        XCTAssertTrue(findings.top.hasPrefix("LOOK ONLY, CHANGE NOTHING"))
        XCTAssertTrue(findings.full.hasPrefix(ScreenVerifier.lookPrefix))
        XCTAssertTrue(findings.full.contains("1) Show: select the middle clip and read its length (Part of the request: split at 12 s)"))
        XCTAssertTrue(findings.full.contains("don't fix it"))
        XCTAssertLessThan(ScreenVerifier.lookCloserLine(2).count, 160, "a line of \"Already done\" is cut at 160")
        XCTAssertEqual(ScreenVerifier.unseenHeadline(1), "Done, but 1 part couldn't be checked")
        XCTAssertEqual(ScreenVerifier.maxLookCloser, 1)
        XCTAssertEqual(ScreenVerifier.maxLooksToSee, 1, "one look to make it show, then the check")
        XCTAssertTrue(ScreenVerifier.instruction.contains("HOW IT WAS DONE is judged by its result"),
                      "22 Dec: \"from the Desktop\" can't be seen in an editor; the clip in the project can")

        let point = CGPoint(x: 10, y: 10)
        let actions: [ScreenAction] = [.click(point, label: "middle clip", final: false), .click(point, label: "Delete", final: false),
                                       .menu(["Window", "Show Inspector"]), .menu(["Edit", "Split Clip"]),
                                       .key("cmd+=", final: false), .key("right", final: false), .type("12"),
                                       .drag(from: point, to: point, label: "clip", final: false),
                                       .scroll(at: nil, dx: 0, dy: 3), .press("Trim"), .press("Clip Info"),
                                       .click(point, label: "Done", final: true)]
        var preview = ScreenPreview()
        preview.actions = actions
        preview.lines = actions.indices.map { ScreenPreview.Line(id: $0, text: "step \($0)", undoable: false) }
        let looked = ScreenVerifier.lookOnly(preview)
        XCTAssertEqual(looked.lines.map(\.text), ["step 0", "step 2", "step 4", "step 8", "step 10"],
                       "select, open the inspector, zoom, scroll, open info: nothing that changes the work")
        XCTAssertEqual(looked.actions.count, looked.lines.count)
        XCTAssertEqual(looked.lines.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertEqual(looked.dropped.count, 7)
        XCTAssertTrue(looked.dropped.allSatisfy { $0.reason.contains("only looking now") })
    }

    /// The action comes first in each part, so it is the last thing to go if a line is ever cut.
    func testEachPartStartsWithTheFix() {
        let item = ScreenVerifier.Item(ask: "a title that says Bibbles Test", status: .fail,
                                       missing: "the lines above and below still read Title Text Here.",
                                       fix: "delete the two placeholder lines that read Title Text Here.")
        XCTAssertEqual(ScreenVerifier.fixItem(1, item), "1) Fix: delete the two placeholder lines that read Title Text Here. "
                       + "Wrong now: the lines above and below still read Title Text Here. (Part of the request: a title that says Bibbles Test)")
        XCTAssertEqual(ScreenVerifier.fixItem(2, ScreenVerifier.Item(ask: "title at the start", status: .fail, missing: "it starts at 0.3 s", fix: "")),
                       "2) Make this right: title at the start. Wrong now: it starts at 0.3 s.")
        XCTAssertTrue(ScreenVerifier.instruction.contains("start with the verb"))
        XCTAssertTrue(ScreenVerifier.instruction.contains("Never a goal"))
    }

    /// 22 Dec: the findings went in "Already done", cut at 160 characters, so the planner never read what to fix.
    func testThePlannerReadsTheWholeFindingsOnEveryLookOfTheFix() {
        let missing = "The title on the timeline reads TITLE TEXT HERE, not Bibbles Test; the lines above and below still hold the placeholder"
        let fix = "Click the title in the viewer, select each placeholder line and delete it, so only Bibbles Test is left"
        let found = ScreenVerifier.findings([ScreenVerifier.Item(ask: "add a title that says Bibbles Test", status: .fail,
                                                                 missing: missing, fix: fix)])
        let block = found.full
        let checkedLine = ScreenVerifier.checkedLine(1)
        let user = ScreenAgentPrompt.user(request: "r", snapshot: "S", history: ["Click “Titles”", checkedLine], checked: found)
        // Right after the request and the date, which stay before the cache mark (the same on every look of a task).
        XCTAssertTrue(user.hasPrefix("User request: "))
        XCTAssertTrue(user.contains("\n" + AgentPlanner.changingPartStarts + found.top + "\n"), "first after the request")
        XCTAssertTrue(found.top.contains("1 part still wrong"))
        XCTAssertTrue(user.contains(missing), "what is wrong, word for word")
        XCTAssertTrue(user.contains(fix), "how to fix it, word for word")
        XCTAssertTrue(user.contains("Answer done:true only when the screenshot shows every one of them fixed."))
        let screenEnd = user.range(of: "</screen>")!.upperBound
        let findings = user.range(of: block)!
        XCTAssertTrue(findings.lowerBound > screenEnd, "after the screen, near the end where it's read best")
        XCTAssertTrue(user.hasSuffix(ScreenAgentPrompt.onlyWhatWasAsked))
        XCTAssertLessThan(checkedLine.count, 160, "the history's own line isn't cut")
        XCTAssertTrue(user.contains(checkedLine))
        XCTAssertFalse(ScreenAgentPrompt.user(request: "r", snapshot: "S").contains(ScreenVerifier.fixPrefix))
    }

    func testTheScreensTextGoesChangedFirstAndCutShort() {
        let text = ScreenVerifier.trimmedText(now: "Layers\nPricing\nBasic\nLayers\nPro", before: "Layers\nPages")
        XCTAssertTrue(text.hasPrefix("Changed or new since the task began:\nPricing\nBasic\nPro\nThe rest of the screen:\nLayers"))
        let long = (0..<2_000).map { "line \($0) with some words" }.joined(separator: "\n")
        let cut = ScreenVerifier.trimmedText(now: long, before: nil)
        XCTAssertLessThanOrEqual(cut.count, ScreenVerifier.maxScreenText + 20)
        XCTAssertTrue(cut.hasSuffix("… (cut short)"))
    }

    func testTheInstructionsComeFirstAndEachPictureAfterItsLine() throws {
        DeveloperKeychain.testOverride = [.openrouter: "or", .anthropic: "an"]
        defer { DeveloperKeychain.testOverride = nil }
        let pictures = [ScreenVerifier.Picture(label: "Picture 1: a CROP", jpeg: Data([1])),
                        ScreenVerifier.Picture(label: "Picture 2: the WHOLE screen", jpeg: Data([2]))]
        // A checker on the Anthropic key (none is set now, but any can be): the instruction cached, word for word.
        let anthropic = ScreenVerifier.Checker(model: ModelCatalog.haiku55, thinking: "none")
        let claude = StubURLProtocol.json(of: try ScreenVerifier.urlRequest(anthropic, request: "Make a card",
                                                                           pictures: pictures, screenText: "Pricing"))
        let system = claude["system"] as? [[String: Any]]
        XCTAssertEqual(system?.first?["text"] as? String, ScreenVerifier.instruction, "word for word the same every time")
        XCTAssertEqual((claude["thinking"] as? [String: Any])?["type"] as? String, "disabled", "no thinking when asked for none")
        let content = ((claude["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
        XCTAssertEqual(content.map { $0["type"] as? String ?? "" }, ["text", "text", "image", "text", "image", "text"])
        XCTAssertEqual(content[1]["text"] as? String, "Picture 1: a CROP", "each picture comes after its line")
        XCTAssertTrue((content[0]["text"] as? String ?? "").contains("Make a card"))

        func effort(_ checker: ScreenVerifier.Checker) throws -> String? {
            let body = StubURLProtocol.json(of: try ScreenVerifier.urlRequest(checker, request: "x", pictures: pictures, screenText: ""))
            XCTAssertNotNil(body["response_format"])
            return (body["reasoning"] as? [String: Any])?["effort"] as? String
        }
        // 22 Dec: the thinking checker decides; the no-thinking one that wrongly failed finished tasks is out.
        XCTAssertEqual(ScreenVerifier.deciding.model.id, ModelCatalog.gpt62Sol.id)
        XCTAssertEqual(try effort(ScreenVerifier.deciding), "low", "it can't stop thinking: its least")
        XCTAssertTrue(AgentPlanner.mustThink.contains(ScreenVerifier.deciding.model.id))
        XCTAssertEqual(ScreenVerifier.compared.map(\.model.id), [ModelCatalog.gpt6Luna.id], "for the log only")
        XCTAssertEqual(try effort(ScreenVerifier.compared[0]), "none")
        XCTAssertFalse(([ScreenVerifier.deciding] + ScreenVerifier.compared).contains { $0.model.id == ModelCatalog.haiku55.id })
    }

    func testACropSaysWhichPartOfTheScreenItIs() {
        let label = ScreenVerifier.cropLabel(number: 1, box: CGRect(x: 0.38, y: 0.28, width: 0.19, height: 0.19), zoom: 3.94,
                                             another: false)
        XCTAssertTrue(label.hasPrefix("Picture 1: a CROP of the part of the screen"))
        XCTAssertTrue(label.contains("from 38% to 57% across and 28% to 47% down"))
        XCTAssertTrue(label.contains("about 3.9 times bigger"))
    }
}
#endif

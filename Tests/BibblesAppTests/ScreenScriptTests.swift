#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class ScreenScriptTests: XCTestCase {
    let excel = ["Microsoft Excel", "com.microsoft.Excel"]

    func testAReadingScriptRunsWithoutAsking() {
        let code = """
        tell application "Microsoft Excel"
            -- header row first
            get value of range "A1:F1" of active sheet
        end tell
        """
        XCTAssertEqual(ScreenScriptGuard.check(code, allowed: excel), .runs(changes: false, asksFirst: false))
    }

    func testAFormattingScriptChangesButDoesntAsk() {
        let code = """
        tell application "Microsoft Excel"
            set theRange to range "D6:D24" of active sheet
            set color of interior object of theRange to {198, 239, 206}
        end tell
        """
        XCTAssertEqual(ScreenScriptGuard.check(code, allowed: excel), .runs(changes: true, asksFirst: false))
    }

    func testSavingOrSendingAsksFirst() {
        XCTAssertEqual(ScreenScriptGuard.check(#"tell application "Microsoft Excel" to save active workbook"#, allowed: excel),
                       .runs(changes: true, asksFirst: true))
        let mail = #"tell application "Mail" to send (make new outgoing message with properties {subject:"Hi"})"#
        XCTAssertEqual(ScreenScriptGuard.check(mail, allowed: ["Mail"]), .runs(changes: true, asksFirst: true))
    }

    func testWordsInsideStringsAndCommentsDontCount() {
        let code = """
        tell application "Microsoft Excel"
            (* never quit (* nested *) here *)
            get value of cell "A1" -- "do shell script" in a comment
            return "send delete quit password"
        end tell
        """
        XCTAssertEqual(ScreenScriptGuard.check(code, allowed: excel), .runs(changes: false, asksFirst: false))
    }

    func testOtherAppsShellAndKeysAreBlocked() {
        XCTAssertEqual(ScreenScriptGuard.check(#"tell application "Microsoft Excel" to do shell script "ls""#, allowed: excel),
                       .blocked("“do shell script” is never run in a script"))
        guard case .blocked = ScreenScriptGuard.check(#"tell application "System Events" to keystroke "a""#, allowed: excel) else {
            return XCTFail("System Events must be blocked")
        }
        guard case .blocked = ScreenScriptGuard.check(#"tell application "Safari" to get URL of document 1"#, allowed: excel) else {
            return XCTFail("another app must be blocked")
        }
        guard case .blocked = ScreenScriptGuard.check(#"tell app "Microsoft Excel" to «event aevtquit»"#, allowed: excel) else {
            return XCTFail("raw codes must be blocked")
        }
        guard case .blocked = ScreenScriptGuard.check(#"tell application "Microsoft Excel" to quit"#, allowed: excel) else {
            return XCTFail("quit must be blocked")
        }
        guard case .blocked = ScreenScriptGuard.check(#"tell application "Finder" to get name of every file"#, allowed: ["Finder"]) else {
            return XCTFail("Finder is never scripted")
        }
        for sneaky in ["set x to \"System Events\"\ntell application x to get name", "get the clipboard",
                       #"tell application "Microsoft Excel" to read file "secret.txt""#,
                       #"tell application "Microsoft Excel" to set c to the clipboard"#] {
            guard case .blocked = ScreenScriptGuard.check(sneaky, allowed: excel) else { return XCTFail(sneaky) }
        }
        XCTAssertEqual(ScreenScriptGuard.check(#"tell application id "com.microsoft.Excel" to get name of active sheet"#, allowed: excel),
                       .runs(changes: false, asksFirst: false))
    }

    func testScriptableAppsAreReadFromInfoPlist() {
        XCTAssertTrue(ScreenScriptableApps.isScriptable(info: ["NSAppleScriptEnabled": true]))
        XCTAssertTrue(ScreenScriptableApps.isScriptable(info: ["NSAppleScriptEnabled": "YES"]))
        XCTAssertTrue(ScreenScriptableApps.isScriptable(info: ["OSAScriptingDefinition": "Excel.sdef"]))
        XCTAssertFalse(ScreenScriptableApps.isScriptable(info: ["CFBundleName": "Calculator"]))
    }

    func testTheDictionaryIsCutToWhatMatches() {
        let sdef = """
        <?xml version="1.0" encoding="UTF-8"?>
        <dictionary title="Excel">
          <suite name="Excel Suite" code="XCel">
            <class name="format condition" code="X1" description="Represents a conditional format.">
              <property name="format condition type" code="p1" type="type"/>
              <property name="condition operator" code="p2" type="op"/>
              <property name="formula1" code="p3" type="text"/>
            </class>
            <command name="autofit" code="X2" description="Changes the width of columns.">
              <direct-parameter type="range"/>
            </command>
            <enumeration name="condition operator" code="e1">
              <enumerator name="operator greater" code="g1"/>
              <enumerator name="operator less" code="l1"/>
            </enumeration>
          </suite>
        </dictionary>
        """
        let entries = ScreenScriptTerms.entries(fromSdef: Data(sdef.utf8))
        XCTAssertEqual(entries.count, 3)
        let summary = ScreenScriptTerms.summary(entries, query: "conditional format condition")
        XCTAssertTrue(summary.hasPrefix("class “format condition”"), summary)
        XCTAssertTrue(summary.contains("formula1"))
        XCTAssertTrue(summary.contains("operator greater"))
        XCTAssertFalse(summary.contains("autofit"))
        XCTAssertTrue(ScreenScriptTerms.summary(entries, query: "").contains("autofit"))
    }

    func testFailuresAreSaidPlainly() {
        XCTAssertTrue(ScreenScriptOutcome.problem("execution error: Not authorized to send Apple events to Microsoft Excel. (-1743)",
                                                  app: "Microsoft Excel").contains("screen steps"))
        XCTAssertEqual(ScreenScriptOutcome.result("  \n"), "(no result)")
    }

    func testTypedValuesAreReadBack() {
        XCTAssertNil(ScreenTypedCheck.problem(typed: "50", shown: "50"))
        XCTAssertNil(ScreenTypedCheck.problem(typed: "50", shown: "50.00"))
        XCTAssertNotNil(ScreenTypedCheck.problem(typed: "50", shown: "0"))
        XCTAssertNotNil(ScreenTypedCheck.problem(typed: "50", shown: "500"))
        XCTAssertTrue(ScreenTypedCheck.problem(typed: "50", shown: "")?.contains("shows nothing") == true)
        XCTAssertNil(ScreenTypedCheck.problem(typed: "Hello Sam", shown: "Hi there. Hello Sam"))
        XCTAssertNotNil(ScreenTypedCheck.problem(typed: "Budget 2027", shown: "Budget 20"))
        XCTAssertNil(ScreenTypedCheck.problem(typed: "line one\nline two", shown: ""))
        // 22 Dec, DaVinci Resolve: "200" after one click on a number box went nowhere, 19 looks.
        XCTAssertTrue(ScreenTypedCheck.problem(typed: "200", shown: "100.00")?.contains("double-click") == true)
        XCTAssertFalse(ScreenTypedCheck.problem(typed: "Budget 2027", shown: "Budget 20")?.contains("double-click") == true)
        XCTAssertTrue(ScreenTypedCheck.blindNote(typed: "200")?.contains("\"double\": true") == true)
        XCTAssertNotNil(ScreenTypedCheck.blindNote(typed: "-6"))
        XCTAssertNotNil(ScreenTypedCheck.blindNote(typed: "200%"))
        XCTAssertNil(ScreenTypedCheck.blindNote(typed: "Hello"))
        XCTAssertEqual(ScreenPlanParser.step(from: ScreenPlanParser.normalized(
            ["action": "click", "x": 500, "y": 300, "label": "Speed", "double": true])),
                       .doubleClick(x: 0.5, y: 0.3, label: "Speed"))
        XCTAssertEqual(ScreenPlanParser.step(from: ScreenPlanParser.normalized(
            ["action": "double_click", "x": 500, "y": 300, "label": "Speed"])),
                       .doubleClick(x: 0.5, y: 0.3, label: "Speed"))
        XCTAssertEqual(ScreenPlanParser.step(from: ScreenPlanParser.normalized(
            ["action": "click", "x": 500, "y": 300, "label": "Speed"])),
                       .click(x: 0.5, y: 0.3, label: "Speed", final: false))
    }

    /// 22 Dec, DaVinci Resolve: a number box read back after Return is the app's own word that the value is set.
    func testANumberBoxReadBackAfterReturnSaysTheValueIsSet() {
        XCTAssertTrue(ScreenReadBack.applies(typed: "150"))
        XCTAssertTrue(ScreenReadBack.applies(typed: "-6"))
        XCTAssertFalse(ScreenReadBack.applies(typed: "google.com"))
        XCTAssertFalse(ScreenReadBack.applies(typed: "best laptops"))
        XCTAssertTrue(ScreenReadBack.kept(typed: "150", shown: "150.00"))
        XCTAssertTrue(ScreenReadBack.kept(typed: "1.2", shown: "1.200"))
        XCTAssertFalse(ScreenReadBack.kept(typed: "150", shown: "100.00"))
        XCTAssertFalse(ScreenReadBack.kept(typed: "150", shown: ""))
        let line = ScreenReadBack.line(typed: "150", shown: "150.00", box: "")
        XCTAssertEqual(line, "Read back from the app: typed “150” and pressed Return; the box now shows “150.00”")
        XCTAssertTrue(ScreenAgentPrompt.isData(line))
        XCTAssertTrue(ScreenAgentPrompt.compactHistory(Array(repeating: "Click “X”", count: 20) + [line]).contains("150.00"))
        XCTAssertTrue(ScreenReadBack.forChecker([line]).contains("Values the app itself reported"))
        XCTAssertEqual(ScreenReadBack.forChecker([]), "")
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("READ BACK: a line \"Read back from the app: …\""))
        XCTAssertTrue(ScreenVerifier.instruction.contains("READ BACK: values listed under"))
    }


    /// 22 Dec, DaVinci Resolve: a quick drag didn't land a clip on the timeline. Now: hold, a small first move,
    /// a pause, the way across, a pause over the target, ending exactly where the model said.
    func testADragMovesLikeAPerson() {
        let from = CGPoint(x: 100, y: 500), to = CGPoint(x: 700, y: 500)
        let path = ScreenDragPath.points(from: from, to: to)
        XCTAssertEqual(path.last?.point, to)
        XCTAssertLessThanOrEqual(path[2].point.x - from.x, 8)
        XCTAssertGreaterThanOrEqual(path[2].pause, 150_000_000)
        XCTAssertGreaterThanOrEqual(path[path.count - 1].pause, 200_000_000)
        let total = path.reduce(UInt64(0)) { $0 + $1.pause } + ScreenDragPath.holdNanoseconds
        XCTAssertGreaterThan(total, 1_000_000_000)
        XCTAssertLessThan(total, 2_500_000_000)
        XCTAssertTrue(zip(path, path.dropFirst()).allSatisfy { abs($1.point.x - $0.point.x) <= 13 })
        XCTAssertEqual(ScreenDragPath.points(from: from, to: from).map(\.point), [from])
        let prompt = ScreenAgentPrompt.system(replyLanguage: "")
        XCTAssertTrue(prompt.contains("COMMANDS FIRST, like an expert"))
        XCTAssertTrue(prompt.contains("to put an item in place (a clip onto a timeline"))
        XCTAssertTrue(prompt.contains("Bibbles drags slowly, like a person"))
    }

}
#endif

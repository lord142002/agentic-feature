#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import XCTest
@testable import BibblesApp

final class ScreenDeciderTests: XCTestCase {
    func testBrowserCommandsAreBoundToKnownBrowsers() {
        for phrase in ["Open a new tab", "go back", "next tab", "please zoom in.", "find on page"] {
            guard case .instant(let plan) = ScreenDecider.decide(phrase, bundleID: "com.google.Chrome"),
                  case let .key(key, false) = plan.steps.first else { return XCTFail(phrase) }
            XCTAssertNotNil(ScreenKeys.parse(key))
            for app in [nil, "com.apple.dt.Xcode", "com.apple.Terminal", "com.evil.Chrome"] {
                XCTAssertEqual(ScreenDecider.decide(phrase, bundleID: app), .planner)
            }
        }
    }

    func testCompoundsNegationAndChordsNeverTakeShortcut() {
        for phrase in ["don't click next", "click Next and buy it", "click Go if the build passes",
                       "go back then stop", "scroll up, then click", "press enter", "press command+r",
                       "click here", "press Next\nSend", "scroll left until you see a graph"] {
            XCTAssertEqual(ScreenDecider.decide(phrase, bundleID: "com.apple.Safari"), .planner, phrase)
        }
        XCTAssertEqual(ScreenDecider.decide("Please click the Next button.", bundleID: nil), .named("Next"))
        XCTAssertEqual(ScreenDecider.decide("Scroll right", bundleID: nil),
                       .instant(.init(summary: "Scroll Right", steps: [.scroll(direction: "right", amount: 1, x: nil, y: nil)])))
    }

    func testExplicitClickAndFillKeepsLiteralInput() {
        XCTAssertEqual(ScreenDecider.decide("Click Next and fill the Practice field with Lavender notebook.", bundleID: nil),
            .clickAndFill(button: "Next", field: "Practice field", value: "Lavender notebook"))
        XCTAssertEqual(ScreenDecider.decide("Click Next and fill the field with text then click Submit", bundleID: nil),
            .planner)
    }

    func testSensitiveLiveLabelsAndKeyboardActivation() {
        for label in ["Sell", "Sell all", "CLOSE POSITION", "Liquidate", "Deploy now", "Merge PR", "Transmit",
                      "Ｓｅｌｌ", "Se\u{200B}ll", "De\u{200D}ploy", "Sign in", "Place trade"] {
            XCTAssertNotNil(ScreenSafety.blockedWord(in: label), label)
            XCTAssertTrue(ScreenDecider.sensitiveKey("return", focusedTitle: label, appName: "Browser"))
        }
        XCTAssertTrue(ScreenDecider.sensitiveKey("return", focusedTitle: "", appName: "Terminal"))
        XCTAssertFalse(ScreenDecider.sensitiveKey("cmd+f", focusedTitle: "Sell", appName: "Safari"))
        XCTAssertNil(ScreenSafety.blockedWord(in: "Seller information"))
        XCTAssertNil(ScreenSafety.blockedWord(in: "Deployment history"))
    }

    func testCrosshairNeedsOneTargetInsideSelectedWindow() {
        let control = ScreenControl(role: "AXButton", title: "Next", isOn: nil, options: [], center: CGPoint(x: -150, y: 80))
        let frame = CGRect(x: -300, y: 10, width: 280, height: 200)
        var snapshot = ScreenSnapshot(appName: "Practice", menus: [], controls: [control], fields: [])
        XCTAssertEqual(DryRunTarget.resolve(.press("Next"), snapshot: snapshot, bounds: frame)?.point, control.center)
        snapshot.controls.append(control)
        XCTAssertNil(DryRunTarget.resolve(.press("Next"), snapshot: snapshot, bounds: frame))
        XCTAssertNil(DryRunTarget.resolve(.click(.zero, label: "", final: false), snapshot: snapshot, bounds: frame))
        XCTAssertNil(DryRunTarget.resolve(.click(CGPoint(x: CGFloat.nan, y: 75), label: "Next", final: false), snapshot: snapshot, bounds: frame))
        XCTAssertNil(DryRunTarget.resolve(.key("cmd+t", final: false), snapshot: snapshot, bounds: frame))
        XCTAssertNil(DryRunTarget.resolve(.newNote("Test"), snapshot: snapshot, bounds: frame))
    }

    @MainActor
    func testDryRunHasNoActOrTeachRoute() {
        let entry = AgentTaskEntry()
        var seen: [String] = []
        entry.onTeach = { _ in XCTFail("teach") }
        entry.onTask = { _ in XCTFail("act") }
        entry.onPreview = { seen.append($0) }
        #if BIBBLES_WEBRTC
        entry.realtime.quickScrollEnabled = true
        #endif
        entry.mode = .dryRun
        for phrase in ["Click Sell", "open Safari", "rename all files", "continue"] { entry.submit(phrase) }
        XCTAssertEqual(seen.count, 4)
        #if BIBBLES_WEBRTC
        XCTAssertFalse(entry.realtime.quickScrollEnabled)
        #endif
    }

    @MainActor
    func testDryRunNeverResearchesOrWrites() async {
        let task = ScreenAgentSession(text: "Create a list of the top 10 richest CEOs in Apple Notes", app: nil,
                                      inserter: FocusedTextInserter(), mode: .dryRun)
        task.onExecutionStart = { XCTFail("Dry run created input authority") }
        task.start()
        for _ in 0..<50 where task.isActive { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(task.phase, .done)
        XCTAssertTrue(task.preview.isEmpty)
        XCTAssertTrue(task.resultSummary.contains("No search"))
        XCTAssertFalse(task.handle(.proceed))
        task.confirm()
        XCTAssertEqual(task.phase, .done)
        XCTAssertFalse(task.canUndo)
    }

    func testReviewCannotDecodeAnActionOrUnexpectedField() {
        XCTAssertEqual(WindowReview.parse(#"{"observation":"A","interpretation":"B","next":"C"}"#), "A\n\nB\n\nC")
        XCTAssertNil(WindowReview.parse(#"{"steps":[{"action":"press","title":"Sell"}]}"#))
        XCTAssertNil(WindowReview.parse(#"{"observation":"A","interpretation":"B","next":"C","action":"press"}"#))
        XCTAssertNil(WindowReview.parse(#"{"observation":"A","interpretation":"B","next":" "}"#))
        for review in WindowReview.allCases { XCTAssertFalse(ScreenRunMode.review(review).canExecute) }
    }

    func testUnknownClocksStayUnknown() {
        let a = Date(timeIntervalSinceReferenceDate: 100)
        let b = a.addingTimeInterval(0.1), c = b.addingTimeInterval(0.8), d = c.addingTimeInterval(0.05)
        let sample = PlannerTransferMetrics.Sample(fetch: a, uploaded: b, firstByte: c, received: d)
        XCTAssertEqual(sample?.providerWait, 800)
        XCTAssertEqual(sample?.transport, 150)
        XCTAssertNil(PlannerTransferMetrics.Sample(fetch: a, uploaded: nil, firstByte: c, received: d))
        XCTAssertNil(PlannerTransferMetrics.Sample(fetch: b, uploaded: a, firstByte: c, received: d))
    }
}
#endif

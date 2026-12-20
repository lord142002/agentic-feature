#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// AppleScript first, the screen fast: no real app or script is touched here.
final class ScreenScriptDepthTests: XCTestCase {
    private var saved: UserDefaults!

    override func setUp() {
        saved = ScreenScriptDepth.defaults
        ScreenScriptDepth.defaults = UserDefaults(suiteName: "ScreenScriptDepthTests-\(UUID().uuidString)")!
    }

    override func tearDown() { ScreenScriptDepth.defaults = saved }

    private func entry(_ name: String, _ kind: ScreenScriptTerms.Entry.Kind = .command) -> ScreenScriptTerms.Entry {
        ScreenScriptTerms.Entry(kind: kind, name: name, about: "", parts: [])
    }

    func testOpenAndQuitOnlyIsBasicRealWordsAreRich() {
        let basic = ["open", "close", "quit", "print", "save"].map { entry($0) } + [entry("application", .class), entry("window", .class)]
        XCTAssertEqual(ScreenScriptDepth.depth(of: basic), .basic)
        XCTAssertEqual(ScreenScriptDepth.depth(of: basic + [entry("saving options", .enumeration)]), .basic, "enumerations don't count")
        let excel = basic + [entry("range", .class), entry("worksheet", .class), entry("calculate")]
        XCTAssertEqual(ScreenScriptDepth.depth(of: excel), .rich)
    }

    func testTheDepthIsRememberedPerAppVersion() {
        XCTAssertNil(ScreenScriptDepth.cached(bundleID: "com.adobe.PremierePro", version: "25.1"))
        ScreenScriptDepth.remember(.basic, bundleID: "com.adobe.PremierePro", version: "25.1")
        XCTAssertEqual(ScreenScriptDepth.cached(bundleID: "com.adobe.PremierePro", version: "25.1"), .basic)
        XCTAssertNil(ScreenScriptDepth.cached(bundleID: "com.adobe.PremierePro", version: "26.0"), "a new version is read again")
    }

    func testQuickScriptsStopSoonerThanSlowOnes() {
        XCTAssertEqual(ScreenScriptTiming.timeout(for: "tell application \"Microsoft Excel\" to get value of range \"A1\""), 10)
        XCTAssertEqual(ScreenScriptTiming.timeout(for: "tell application \"Keynote\" to export front document to f"), 30)
        XCTAssertEqual(ScreenScriptTiming.timeout(for: "repeat with i from 1 to 500\nend repeat"), 30)
    }

    func testATimeoutOrASecondFailureGoesStraightToTheScreen() {
        XCTAssertTrue(ScreenScriptOutcome.next("execution error: Excel got an error: Can’t get range (-1728)", failures: 1, max: 2).contains("Fix it once"))
        XCTAssertTrue(ScreenScriptOutcome.next("AppleEvent timed out. (-1712)", failures: 1, max: 2).contains("screen steps now"))
        XCTAssertTrue(ScreenScriptOutcome.next("Not authorized to send Apple events (-1743)", failures: 1, max: 2).contains("screen steps now"))
        XCTAssertTrue(ScreenScriptOutcome.next("Can’t get range (-1728)", failures: 2, max: 2).contains("screen steps now"))
    }

    func testATaskStopsAtItsSpendingLimitUnlessItIsFinishing() {
        XCTAssertFalse(ScreenCostLimit.stops(spent: 0.10, limit: 0.20, finishing: false))
        XCTAssertTrue(ScreenCostLimit.stops(spent: 0.21, limit: 0.20, finishing: false))
        XCTAssertFalse(ScreenCostLimit.stops(spent: 0.21, limit: 0.20, finishing: true), "the answer that finishes still runs")
        XCTAssertTrue(ScreenCostLimit.reason(spent: 0.213).contains("$0.21"))
    }
}
#endif

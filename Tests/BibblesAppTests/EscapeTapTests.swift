#if BIBBLES_DEVELOPER
import CoreGraphics
import XCTest
@testable import BibblesApp

/// 23 Dec, asked for: Esc stops any Bibbles task at once, wherever it is pressed (a request typed or said wrong can be
/// stopped halfway). While a task works the user's Esc is Bibbles' (the app in front never gets it); Bibbles' own
/// Escape, ⌘⌥Esc and every other key go through.
final class EscapeTapTests: XCTestCase {
    private typealias Rule = EscapeRule

    func testIdleEscIsTheApps() {
        var rule = Rule()
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: false), .pass)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: false), .pass)
    }

    func testEscWhileATaskWorksStopsItAndTheWholePressIsTaken() {
        var rule = Rule()
        rule.armed = true
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: false), .stop)
        XCTAssertTrue(rule.holding)
        XCTAssertEqual(rule.event(down: true, isRepeat: true, withCommandKeys: false), .take)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: false), .take)
        XCTAssertFalse(rule.holding)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: false), .pass)
        // A second Esc (the task is still stopping) stops again.
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: false), .stop)
    }

    func testThePressThatStoppedTheTaskIsTakenEvenOnceItStopped() {
        var rule = Rule()
        rule.armed = true
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: false), .stop)
        rule.armed = false
        XCTAssertEqual(rule.event(down: true, isRepeat: true, withCommandKeys: false), .take)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: false), .take)
        // The next press is the app's again.
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: false), .pass)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: false), .pass)
    }

    func testForceQuitAndOtherShortcutsAreAlwaysTheSystems() {
        var rule = Rule()
        rule.armed = true
        XCTAssertEqual(rule.event(down: true, isRepeat: false, withCommandKeys: true), .pass)
        XCTAssertFalse(rule.holding)
        XCTAssertEqual(rule.event(down: false, isRepeat: false, withCommandKeys: true), .pass)
        // Held from before the task: its repeats aren't a new press.
        XCTAssertEqual(rule.event(down: true, isRepeat: true, withCommandKeys: false), .pass)
    }

    func testBibblesOwnEscapeIsMarked() throws {
        XCTAssertEqual(ScreenAX.postedMarker, BibblesEvents.marker)
        let own = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        own.setIntegerValueField(.eventSourceUserData, value: BibblesEvents.marker)
        XCTAssertTrue(BibblesEvents.isOwn(own))
        let user = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        user.setIntegerValueField(.eventSourceUserData, value: 0)
        user.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        try XCTSkipIf(user.getIntegerValueField(.eventSourceUnixProcessID) != 0, "this macOS keeps the sender's process")
        XCTAssertFalse(BibblesEvents.isOwn(user))
    }

    @MainActor
    func testAClosedTaskNoLongerTakesEsc() {
        let files = FilesAgentSession(text: "move my screenshots to a folder")
        XCTAssertTrue(files.escapeStops)
        files.cancel()
        XCTAssertFalse(files.escapeStops)
        let apps = AppsAgentSession(text: "quit Notes")
        XCTAssertTrue(apps.escapeStops)
        apps.cancel()
        XCTAssertFalse(apps.escapeStops)
    }
}
#endif

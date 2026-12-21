#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class LiveSecurityTests: XCTestCase {
    func testBlockedShortcutsAreCanonical() {
        XCTAssertNil(ScreenKeys.parse("option+cmd+escape"))
        XCTAssertNil(ScreenKeys.parse("command+spacebar"))
        XCTAssertNil(ScreenKeys.parse("cmd+cmd+l"))
        XCTAssertNil(ScreenKeys.parse("shift+cmd+delete"))
        XCTAssertNotNil(ScreenKeys.parse("cmd+l"))
    }

    func testActionArgumentsAreStrict() {
        XCTAssertNotNil(LiveBatch.validated("click", ["id": "c19"]))
        XCTAssertNil(LiveBatch.validated("click", ["id": "c19", "x": 10]))
        XCTAssertNil(LiveBatch.validated("click", ["id": 19]))
        XCTAssertNil(LiveBatch.validated("scroll", ["direction": "sideways"]))
        XCTAssertNil(LiveBatch.validated("press_keys", ["keys": "option+cmd+escape"]))
        XCTAssertNil(LiveBatch.validated("type_text", ["text": "abc\u{0000}"]))
    }

    func testBundleIdentityAndSensitiveWindow() {
        XCTAssertTrue(LiveSecurity.restricted(bundleID: "com.apple.Terminal", name: "Renamed"))
        XCTAssertFalse(LiveSecurity.restricted(bundleID: "com.apple.systempreferences", name: "System Settings"))
        XCTAssertFalse(LiveSecurity.restricted(bundleID: "com.apple.systemsettings", name: "System Settings"))
        XCTAssertTrue(LiveSecurity.sensitiveTitle("Bank account sign in"))
        XCTAssertFalse(LiveSecurity.restricted(bundleID: "com.apple.TextEdit", name: "TextEdit"))
    }

    func testBudgetCannotBeExceededByOneBatch() {
        var budget = LiveSecurity.Budget()
        let now = ContinuousClock.now
        _ = budget.heard(at: now)
        XCTAssertNil(budget.reserve(8, now: now))
        XCTAssertNotNil(budget.reserve(5, now: now))
        XCTAssertNil(budget.reserve(4, now: now))
        XCTAssertNotNil(budget.reserve(1, now: now))
        XCTAssertFalse(budget.heard(at: now + .milliseconds(500)))
        XCTAssertTrue(budget.heard(at: now + .seconds(3)))
        XCTAssertNil(budget.reserve(1, now: now + .seconds(3)))
    }

    func testARequestGetsFortyActionsSpreadOverTime() {
        var budget = LiveSecurity.Budget()
        let now = ContinuousClock.now
        _ = budget.heard(at: now)
        for second in 0..<4 {
            XCTAssertNil(budget.reserve(10, now: now + .seconds(second * 2)), "a form or a table needs more than 12")
        }
        XCTAssertNotNil(budget.reserve(1, now: now + .seconds(10)), "the 41st action waits for the user")
        XCTAssertTrue(budget.heard(at: now + .seconds(13)))
        XCTAssertNil(budget.reserve(10, now: now + .seconds(13)), "the next spoken request starts fresh")
    }

    @MainActor
    func testAudioIngressDropsOldFramesWhenConsumerIsBusy() async throws {
        let mic = MicrophoneCapture()
        let ingress = LiveAudioIngress()
        var sequences: [UInt64] = []
        let received = expectation(description: "Newest 24 frames consumed")
        received.expectedFulfillmentCount = 24
        ingress.start(mic: mic) { frame in
            sequences.append(frame.sequence)
            received.fulfill()
        }
        for sequence in 0..<40 {
            mic.onFrame?(PCMFrame(sequence: UInt64(sequence), capturedAt: .now, linearPCM16: Data(count: PCMFrame.byteCount)))
        }
        await fulfillment(of: [received], timeout: 2)
        ingress.stop()
        XCTAssertEqual(sequences, Array(16..<40).map(UInt64.init))
    }

    func testToolFragmentsAreBoundedAndOnlyCompletedArgumentsAreUsed() throws {
        var buffer = LiveToolFragments()
        XCTAssertTrue(buffer.append(id: "item-1", delta: #"{"di"#))
        XCTAssertTrue(buffer.append(id: "item-1", delta: #"rection":"up"}"#))
        let final = try XCTUnwrap(buffer.complete(id: "call-1", alias: "item-1", final: nil) as? String)
        XCTAssertEqual(GPTLive.arguments(final)["direction"] as? String, "up")
        XCTAssertNil(buffer.complete(id: "item-1", alias: nil, final: nil))
        XCTAssertFalse(buffer.append(id: "large", delta: String(repeating: "x", count: LiveToolFragments.maxBytes + 1)))
        for index in 0..<LiveToolFragments.maxCalls {
            XCTAssertTrue(buffer.append(id: "item-\(index)", delta: "{"))
        }
        XCTAssertFalse(buffer.append(id: "overflow", delta: "{"))
    }

    func testGeometryClampsToDisplay() {
        let frame = CGRect(x: -800, y: 0, width: 800, height: 600)
        let point = ScreenGeometry.globalPoint(x: 10, y: -4, displayFrame: frame, primaryHeight: 600)
        XCTAssertEqual(point.x, -0.5)
        XCTAssertEqual(point.y, 0)
    }
}
#endif

#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import XCTest
@testable import BibblesApp

final class LiveCompanionTests: XCTestCase {
    func testTargetNeverMovesToMakeRoomForItsCaption() {
        for screen in [CGRect(x: -1680, y: 275, width: 1680, height: 1050),
                       CGRect(x: 130, y: -900, width: 1440, height: 900)] {
            for x in [screen.minX, screen.midX + 0.5, screen.maxX - 1] {
                for y in [screen.minY, screen.midY + 0.25, screen.maxY - 1] {
                    let target = CGPoint(x: x, y: y)
                    let layout = LiveCompanionLayout(point: target, screen: screen, width: 310, targeted: true)
                    XCTAssertEqual(layout.frame.minX + layout.hotspot.x, x)
                    XCTAssertEqual(layout.frame.minY + layout.hotspot.y, y)
                    let caption = layout.badge.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY)
                    XCTAssertTrue(screen.contains(caption))
                    XCTAssertFalse(caption.insetBy(dx: -18, dy: -18).contains(target))
                    let home = LiveCompanionLayout.rest(near: target, in: screen)
                    XCTAssertTrue(screen.contains(home))
                    XCTAssertGreaterThan(hypot(home.x - x, home.y - y), 30)
                }
            }
        }
    }

    func testFlightHasAnExactBoundedLanding() {
        let from = CGPoint(x: -2210, y: -85), to = CGPoint(x: 1430.5, y: 665.25)
        XCTAssertEqual(LiveCompanionLayout.flight(from: from, to: to, progress: 0), from)
        XCTAssertEqual(LiveCompanionLayout.flight(from: from, to: to, progress: 1), to)
        XCTAssertEqual(LiveCompanionLayout.flight(from: from, to: to, progress: 1.8), to)
        XCTAssertLessThanOrEqual(LiveCompanionLayout.flightTime(from: from, to: to), 0.13)
        XCTAssertEqual(LiveCompanionLayout.flightTime(from: to, to: to), 0)
    }

    func testVoiceRespondsToRealSamplesAndSettles() {
        let raised = LiveCompanionLayout.smoothed(0, input: 1.5)
        XCTAssertGreaterThan(raised, 0.5)
        XCTAssertLessThan(raised, 1)
        XCTAssertEqual(LiveCompanionLayout.smoothed(0, input: .nan), 0)
        XCTAssertEqual(LiveCompanionLayout.smoothed(0, input: -0.8), 0)
        let quiet = (0..<30).reduce(raised) { value, _ in LiveCompanionLayout.smoothed(value, input: 0) }
        XCTAssertLessThan(quiet, 0.001)
    }

    func testPauseStaysPutAndErrorsAreFinite() {
        XCTAssertFalse(LiveCompanion.Phase.paused.followsPointer)
        XCTAssertNil(LiveCompanion.Phase.paused.lifetime)
        XCTAssertTrue(LiveCompanion.Phase.idle.followsPointer)
        XCTAssertTrue(LiveCompanion.Phase.listening.followsPointer)
        XCTAssertNotNil(LiveCompanion.Phase.done.lifetime)
        XCTAssertNotNil(LiveCompanion.Phase.preview.lifetime)
        XCTAssertNotNil(LiveCompanion.Phase.failed.lifetime)
        XCTAssertEqual(LiveCompanionLayout.shake(at: 0.035, reduced: true), 0)
        XCTAssertGreaterThan(LiveCompanionLayout.shake(at: 0.035, reduced: false), 0)
        XCTAssertEqual(LiveCompanionLayout.shake(at: 0.29, reduced: false), 0)
        XCTAssertEqual(LiveCompanionLayout.caption("  Can’t\n   reach the window. ", fallback: ""), "Can’t reach the window.")
        XCTAssertEqual(LiveCompanionLayout.caption("", fallback: "Paused"), "Paused")
    }
}
#endif

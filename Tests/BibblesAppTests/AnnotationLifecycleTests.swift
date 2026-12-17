import AppKit
import XCTest
@testable import BibblesApp

final class AnnotationLifecycleTests: XCTestCase {
    func testScrollDiscardsInFlightGeometryAndExtendsSettleTime() {
        var tracking = ControlHighlightTracking()
        let rect = CGRect(x: -750, y: 80, width: 100, height: 24)
        let display = CGRect(x: -800, y: 0, width: 800, height: 600)
        let oldRevision = tracking.revision
        tracking.scrolled(at: 10)
        tracking.scrolled(at: 10.06)
        XCTAssertGreaterThan(tracking.delay(now: 10.09), 0)
        XCTAssertEqual(tracking.accept(.visible(rect), revision: oldRevision, display: display), .discard)
        XCTAssertEqual(tracking.accept(.invalid, revision: oldRevision, display: display), .discard)
        XCTAssertEqual(tracking.delay(now: 10.15), 0)
        XCTAssertEqual(tracking.accept(.visible(rect), revision: tracking.revision, display: display), .show(rect))
    }

    func testCurrentClippingHidesWhileLostIdentityEndsTracking() {
        let tracking = ControlHighlightTracking()
        let display = CGRect(x: 0, y: 0, width: 600, height: 400)
        let crossing = CGRect(x: 570, y: 50, width: 60, height: 25)
        let visible = crossing.offsetBy(dx: -40, dy: 0)
        XCTAssertEqual(tracking.accept(.hidden, revision: tracking.revision, display: display), .hide)
        XCTAssertEqual(tracking.accept(.visible(crossing), revision: tracking.revision, display: display), .hide)
        XCTAssertEqual(tracking.accept(.visible(visible), revision: tracking.revision, display: display), .show(visible))
        XCTAssertEqual(tracking.accept(.invalid, revision: tracking.revision, display: display), .end)
    }

    @MainActor
    func testEndingWalkthroughPreservesTheLocalCanvasAndUndoHistory() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("A window-server session is required") }
        let controller = TargetHighlightController()
        defer { controller.hide() }
        let point = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        XCTAssertTrue(controller.draw(.circle, at: point))
        controller.endWalkthrough()
        XCTAssertTrue(controller.hasDrawing)
        XCTAssertTrue(controller.canUndoDrawing)
        XCTAssertTrue(controller.undoDrawing())
        XCTAssertFalse(controller.hasDrawing)
    }

    @MainActor
    func testDisplayChangesInvalidatePendingWalkthroughAsWellAsVisibleMarks() async {
        let controller = TargetHighlightController()
        var invalidations = 0
        controller.onDisplayChange = { invalidations += 1 }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Notification handling is dispatched back onto the UI actor.
        for _ in 0..<20 where invalidations == 0 { await Task.yield() }
        XCTAssertEqual(invalidations, 1)
        XCTAssertFalse(controller.hasDrawing)
        XCTAssertFalse(controller.isShowingWalkthrough)
    }
}

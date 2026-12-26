import AppKit
import XCTest
@testable import BibblesApp

final class NotchVisibilityTests: XCTestCase {
    func testNotchAndExpandedPanelShareSafeTopCenter() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let notch = CGRect(x: 656, y: 944, width: 200, height: 38)
        for width in [200.0, 252, 456] {
            let frame = NotchGeometry.islandFrame(screenFrame: screen, visibleFrame: visible,
                                                  notch: notch, width: width, height: 300)
            XCTAssertEqual(frame.maxY, notch.minY)
            XCTAssertEqual(frame.midX, notch.midX)
            XCTAssertFalse(frame.intersects(notch))
        }
    }

    func testExternalDisplayUsesItsOwnCoordinatesAndAvailableHeight() {
        let screen = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
        let visible = CGRect(x: -1920, y: 140, width: 1920, height: 1010)
        let frame = NotchGeometry.islandFrame(screenFrame: screen, visibleFrame: visible,
                                              notch: nil, width: 456, height: 2000)
        XCTAssertEqual(frame.midX, screen.midX)
        XCTAssertLessThanOrEqual(frame.maxY, visible.maxY)
        XCTAssertEqual(frame.minY, visible.minY)
    }

    func testPhysicalEdgeAnchorIsFlushForCompactAndExpandedIsland() {
        let screen = CGRect(x: 1440, y: 100, width: 1512, height: 982)
        let visible = CGRect(x: 1440, y: 100, width: 1512, height: 944)
        let notch = CGRect(x: 2096, y: 1044, width: 200, height: 38)
        for width in [200.0, 456] {
            let frame = NotchGeometry.edgeFrame(screenFrame: screen, visibleFrame: visible,
                                                notch: notch, width: width, height: 340)
            XCTAssertEqual(frame.maxY, screen.maxY)
            XCTAssertEqual(frame.midX, notch.midX)
        }
        XCTAssertEqual(NotchGeometry.edgeFrame(screenFrame: screen, visibleFrame: visible,
                                               notch: nil, width: 156, height: 26).maxY, screen.maxY)
    }

    func testLensExcludesCameraAndTransparentCorners() {
        let size = NotchGeometry.BarMode.idle.size
        for inset in [CGFloat(0), 32, 38, 48] {
            let frame = CGRect(origin: CGPoint(x: -840, y: 1080 - inset - size.height), size: size)
            XCTAssertTrue(NotchGeometry.containsPointer(CGPoint(x: frame.midX, y: frame.midY), in: frame))
            XCTAssertFalse(NotchGeometry.containsPointer(CGPoint(x: frame.midX, y: frame.maxY + 1), in: frame))
            XCTAssertFalse(NotchGeometry.containsPointer(CGPoint(x: frame.minX + 1, y: frame.maxY - 1), in: frame))
        }
    }

    func testDesktopAndFullScreenVisibility() {
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                       fullScreen: false, appHasKeyWindow: false, interactionActive: false))
        XCTAssertFalse(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                        fullScreen: true, appHasKeyWindow: false, interactionActive: false))
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                       fullScreen: true, appHasKeyWindow: true, interactionActive: false))
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                       fullScreen: true, appHasKeyWindow: false, interactionActive: true))
    }

    func testSpaceTransitionAndDisabledNotchRemainHidden() {
        XCTAssertFalse(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: true,
                                                        fullScreen: false, appHasKeyWindow: true, interactionActive: false))
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: true,
                                                       fullScreen: true, appHasKeyWindow: false, interactionActive: true))
        XCTAssertFalse(NotchVisibilityPolicy.shouldShow(enabled: false, checkingSpace: false,
                                                        fullScreen: false, appHasKeyWindow: true, interactionActive: true))
        XCTAssertFalse(NotchGeometry.everySpace.contains(.fullScreenAuxiliary))
    }
}

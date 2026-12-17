import AppKit
import XCTest
@testable import BibblesApp

final class NotchVisibilityTests: XCTestCase {
    func testNotchlessDisplayUsesEarlierTopEdgePlacement() {
        let display = CGRect(x: -1440, y: 80, width: 1440, height: 900)
        let idle = NotchGeometry.barFrame(display: display, hardwareNotch: nil, menuBarHeight: 30)
        let active = NotchGeometry.barFrame(display: display, hardwareNotch: nil, menuBarHeight: 30,
                                            wing: NotchGeometry.activeWing)
        XCTAssertEqual(idle, CGRect(x: -830, y: 946, width: 220, height: 34))
        XCTAssertEqual(active, CGRect(x: -885, y: 946, width: 330, height: 34))
    }

    func testHardwareNotchControlsPlacementOnAnOffsetDisplay() {
        let display = CGRect(x: 1440, y: 100, width: 1512, height: 982)
        let notch = CGRect(x: 2105, y: 1045, width: 180, height: 37)
        let bar = NotchGeometry.barFrame(display: display, hardwareNotch: notch, menuBarHeight: 24)
        XCTAssertEqual(bar, CGRect(x: 2059, y: 1041, width: 272, height: 41))
        XCTAssertEqual(bar.midX, notch.midX)
    }

    func testIdleNotchCanJoinDesktopAndFullScreenSpaces() {
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false, interactionActive: false))
        XCTAssertTrue(NotchGeometry.everySpace.contains(.canJoinAllSpaces))
        XCTAssertTrue(NotchGeometry.everySpace.contains(.fullScreenAuxiliary))
    }

    func testSpaceTransitionAndDisabledNotchRemainHidden() {
        XCTAssertFalse(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: true, interactionActive: false))
        XCTAssertTrue(NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: true, interactionActive: true))
        XCTAssertFalse(NotchVisibilityPolicy.shouldShow(enabled: false, checkingSpace: false, interactionActive: true))
    }
}

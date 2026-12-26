#if BIBBLES_DEVELOPER
import XCTest
import SwiftUI
import Combine
@testable import BibblesApp

final class NotchDesignTests: XCTestCase {
    @MainActor
    func testDoppioSignalAndReset() async {
        let meter = DoppioMeter()
        meter.update(0.002, speech: false)
        XCTAssertEqual(meter.level, 0)
        meter.update(0.04, speech: true)
        let quiet = meter.level
        meter.update(0.8, speech: true)
        XCTAssertGreaterThan(meter.level, quiet)
        XCTAssertLessThanOrEqual(meter.level, 1)
        for _ in 0..<12 { meter.update(0, speech: false) }
        XCTAssertEqual(meter.level, 0)
        meter.update(nil, speech: true)
        XCTAssertGreaterThan(meter.level, 0)
        meter.update(.nan, speech: false)
        XCTAssertTrue(meter.level.isFinite)
        meter.reset()
        XCTAssertEqual(meter.level, 0)
    }

    #if !BIBBLES_DISTRIBUTION
    func testCompanionHaloFitsAtDisplayEdges() {
        let screen = CGRect(x: -1440, y: 200, width: 1440, height: 900)
        for x in [screen.minX, screen.maxX - 1] {
            for y in [screen.minY, screen.maxY - 1] {
                let point = LiveCompanionLayout.rest(near: CGPoint(x: x, y: y), in: screen)
                let layout = LiveCompanionLayout(point: point, screen: screen, width: 18, targeted: false)
                let halo = CGRect(x: layout.badge.midX - 18.5, y: layout.badge.midY - 18,
                                  width: 37, height: 36)
                XCTAssertTrue(CGRect(origin: .zero, size: layout.frame.size).contains(halo))
                XCTAssertTrue(screen.contains(halo.offsetBy(dx: layout.frame.minX, dy: layout.frame.minY)))
            }
        }
    }
    #endif

    func testActivityHitRegionUsesAppKitCoordinates() {
        let frame = CGRect(origin: CGPoint(x: -300, y: 800), size: NotchGeometry.BarMode.activity.size)
        XCTAssertTrue(NotchGeometry.containsPointer(CGPoint(x: frame.midX, y: frame.midY), in: frame, activity: true))
        XCTAssertTrue(NotchGeometry.containsPointer(CGPoint(x: frame.minX + 5, y: frame.maxY - 1), in: frame, activity: true))
        XCTAssertFalse(NotchGeometry.containsPointer(CGPoint(x: frame.minX + 5, y: frame.minY + 1), in: frame, activity: true))
    }

    func testLensMorphStaysCenteredAndClearsCamera() {
        let tab = NotchGeometry.BarMode.idle.size
        let bounds = CGRect(x: 0, y: 0, width: 408, height: 274)
        for inset in [CGFloat(0), 28, 32, 38, 48] {
            var previous: CGFloat = 0
            for frame in 0...60 {
                let shape = NotchExpansionShape(progress: CGFloat(frame) / 60, cameraInset: inset,
                                                bridgeWidth: 156, bridgeHeight: max(30, inset))
                let path = shape.path(in: bounds)
                let box = path.boundingRect
                XCTAssertGreaterThanOrEqual(box.width, previous)
                XCTAssertEqual(box.midX, bounds.midX, accuracy: 0.001)
                XCTAssertTrue(bounds.contains(box))
                XCTAssertFalse(path.contains(CGPoint(x: 1, y: 1)))
                if frame == 0 {
                    XCTAssertEqual(box.size, tab)
                    XCTAssertEqual(box.minY, inset)
                    XCTAssertFalse(path.contains(CGPoint(x: box.minX + 1, y: box.minY + 1)))
                }
                if frame == 60 { XCTAssertEqual(box, bounds) }
                previous = box.width
            }
        }
    }

    func testHardwareShapeIncludesShouldersAndExcludesTransparentCorners() {
        let rect = CGRect(x: 0, y: 0, width: 456, height: 320)
        let attached = HardwareNotchShape(attached: true).path(in: rect)
        XCTAssertTrue(attached.contains(CGPoint(x: 228, y: 4)))
        XCTAssertTrue(attached.contains(CGPoint(x: 228, y: 318)))
        XCTAssertFalse(attached.contains(CGPoint(x: 2, y: 318)))
        XCTAssertFalse(attached.contains(CGPoint(x: 2, y: 100)))
        let capsule = HardwareNotchShape(attached: false).path(in: rect)
        XCTAssertFalse(capsule.contains(CGPoint(x: 1, y: 1)))
        XCTAssertTrue(capsule.contains(CGPoint(x: 228, y: 160)))
    }

    func testExpandedBridgeLeavesMenuBarWingsOutsideSilhouette() {
        let rect = CGRect(x: 0, y: 0, width: 456, height: 338)
        let path = HardwareNotchShape(attached: true, bridgeWidth: 200, bridgeHeight: 38).path(in: rect)
        XCTAssertTrue(path.contains(CGPoint(x: 228, y: 4)))
        XCTAssertFalse(path.contains(CGPoint(x: 20, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 435, y: 20)))
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 80)))
    }

    @MainActor
    func testModeGeometryAndExpansion() {
        let state = NotchShellState()
        #if BIBBLES_WEBRTC
        XCTAssertEqual(state.mode, .doppio)
        #else
        XCTAssertEqual(state.mode, .assistant)
        #endif
        state.mode = .assistant
        let assistant = state.contentHeight
        state.mode = .espresso
        XCTAssertGreaterThan(state.contentHeight, assistant)
        state.mode = .doppio
        let compact = state.contentHeight
        state.expanded = true
        XCTAssertEqual(state.contentHeight - compact, 130)
    }

    @MainActor
    func testEspressoAcceptsAnotherTaskAfterStop() {
        _ = NSApplication.shared
        let island = AgentIslandController()
        let first = ScreenAgentSession(text: "Test stop", app: nil, inserter: FocusedTextInserter())
        island.follow(first)
        XCTAssertFalse(island.canStartAnotherTask)
        first.stop()
        XCTAssertEqual(first.phase, .done)
        XCTAssertTrue(island.canStartAnotherTask)
        island.tuckForWorkspace()
        let second = ScreenAgentSession(text: "Another task", app: nil, inserter: FocusedTextInserter())
        island.follow(second)
        XCTAssertTrue(island.session === second)
        XCTAssertFalse(island.canStartAnotherTask)
        second.stop()
        XCTAssertTrue(island.canStartAnotherTask)
        island.tuckForWorkspace()
    }

    @MainActor
    func testEspressoInputReceivesTerminalPhaseChange() async {
        _ = NSApplication.shared
        let island = AgentIslandController()
        let session = ScreenAgentSession(text: "Cancel task", app: nil, inserter: FocusedTextInserter())
        island.follow(session)
        let refreshed = expectation(description: "Espresso submission becomes enabled after stop")
        let observation = island.objectWillChange.sink { _ in
            if island.canStartAnotherTask { refreshed.fulfill() }
        }
        refreshed.assertForOverFulfill = false
        session.cancel()
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertTrue(island.canStartAnotherTask)
        observation.cancel()
        island.tuckForWorkspace()
    }

    @MainActor
    func testPreviewTransitionsAndCancellation() async {
        let demo = NotchDesignDemo()
        demo.ask("gravity")
        XCTAssertTrue(demo.answering)
        demo.stopAnswer()
        XCTAssertFalse(demo.answering)
        demo.startEspresso("Organise files")
        XCTAssertTrue(demo.running)
        XCTAssertEqual(demo.steps.first?.state, .active)
        demo.stopEspresso()
        XCTAssertFalse(demo.running)
        XCTAssertEqual(demo.steps.first?.state, .failed)
        demo.toggleDoppio()
        XCTAssertEqual(demo.doppio, .connecting)
        demo.pauseDoppio()
        XCTAssertEqual(demo.doppio, .paused)
        demo.toggleDoppio()
        XCTAssertEqual(demo.doppio, .connecting)
        demo.toggleDoppio()
        XCTAssertEqual(demo.doppio, .idle)
    }
}
#endif

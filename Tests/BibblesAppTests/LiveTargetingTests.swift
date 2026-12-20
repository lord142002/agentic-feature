#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class LiveTargetingTests: XCTestCase {
    let window = CGRect(x: -1200, y: 100, width: 1000, height: 500)
    let button = CGRect(x: -800, y: 300, width: 100, height: 30)

    func testHitTestingPrefersCenterAndAvoidsCoveredAreas() {
        XCTAssertEqual(LiveTargeting.point(in: button) { _ in true }, CGPoint(x: -750, y: 315))
        XCTAssertEqual(LiveTargeting.point(in: button) { $0.x > -740 }, CGPoint(x: -718, y: 315))
        XCTAssertNil(LiveTargeting.point(in: button) { _ in false })
        XCTAssertNil(LiveTargeting.point(in: .null) { _ in true })
    }

    func testAnchorsUseDisplayOriginAndClipToWindow() throws {
        for kind in ["highlight", "underline", "callout", "ellipse", "arrow"] {
            let item = try XCTUnwrap(LiveDrawing.anchored(["shape": kind], frame: button, window: window))
            let stroke = try XCTUnwrap(LiveDrawing.parse([item], aspect: 2).get().first)
            let points = LiveDrawing.onScreen(stroke, window: window)
            XCTAssertEqual(stroke.highlight, kind == "highlight")
            if kind == "underline" { XCTAssertEqual(points.first, CGPoint(x: -804, y: 334)) }
            if kind == "arrow" { XCTAssertEqual(points[1], CGPoint(x: -696, y: 315)) }
            if kind == "callout" { XCTAssertEqual(points[2], CGPoint(x: -696, y: 334)) }
        }
        XCTAssertNil(LiveDrawing.anchored([:], frame: button.offsetBy(dx: 1200, dy: 0), window: window))
    }

    func testLabelsAvoidPreviousLabelsAndEdges() {
        let bounds = CGRect(x: 0, y: 0, width: 450, height: 300)
        let box = CGRect(x: 0, y: 240, width: 90, height: 30)
        let size = CGSize(width: 130, height: 20)
        let first = LiveDrawing.labelFrame(around: box, size: size, in: bounds, avoiding: [])
        let second = LiveDrawing.labelFrame(around: box, size: size, in: bounds, avoiding: [first])
        XCTAssertTrue(bounds.contains(first) && bounds.contains(second))
        XCTAssertFalse(first.intersects(second))
        XCTAssertFalse(first.intersects(box) || second.intersects(box))
    }
}
#endif

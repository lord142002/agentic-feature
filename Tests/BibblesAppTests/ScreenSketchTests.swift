import AppKit
import XCTest
@testable import BibblesApp

final class ScreenSketchTests: XCTestCase {
    private let drawing = #"{"strokes":[{"tone":"teal","points":[{"x":0,"y":0},{"x":1,"y":1}]},{"tone":"amber","points":[{"x":1,"y":0},{"x":0,"y":1}]}]}"#

    func testCreativeRequestRoutesToScreenAndKeepsOtherIntents() {
        for text in ["Draw a hummingbird", "Could you sketch a lighthouse?", "/draw a fox"] {
            XCTAssertTrue(ScreenSketch.isRequested(text))
            XCTAssertEqual(IntentRouter().route(transcript: text, mode: .command), .screen(question: text))
            XCTAssertEqual(IntentRouter().route(transcript: text, mode: .dictation), .dictate)
        }
        XCTAssertEqual(SimpleDrawingCommand.parse("/draw a star"), .star)
        for text in ["Draw a circle", "Draw an arrow to Export", "Sketch this chart", "How do I draw a fox?", "/draw "] {
            XCTAssertFalse(ScreenSketch.isRequested(text))
        }
    }

    func testComposerAndSpokenDrawingRequestsUseLocalRenderer() {
        for (request, expected) in [("/draw draw a star", SimpleDrawingCommand.star),
                                    ("/draw could you please sketch a house?", .house),
                                    ("Draw something", .star), ("Doodle a small red circle", .circle)] {
            XCTAssertEqual(IntentRouter().route(transcript: request, mode: .command), .screen(question: request))
            XCTAssertEqual(SimpleDrawingCommand.parse(request), expected)
        }
        XCTAssertNil(SimpleDrawingCommand.parse("Draw something around this button"))
    }

    func testCompactSketchCoordinatesAndDrawingRecovery() throws {
        let sketch = #"{"strokes":[{"tone":"teal","points":[[0,0],[0.5,1],[1,0]]}]}"#
        let scene = try ScreenSketch.decode(sketch)
        XCTAssertEqual(scene.strokes.first?.points.last, ExplanationPoint(x: 1, y: 0))
        for invalid in ["[1]", "[1,0,0]", "[1,2]"] {
            XCTAssertThrowsError(try ScreenSketch.decode(sketch.replacingOccurrences(of: "[1,0]", with: invalid)))
        }
        for error in [ScreenSketch.SketchError.invalidDrawing, .displayChanged] {
            XCTAssertEqual(UserFacingIssue.present(error, operation: .drawing).message, error.localizedDescription)
        }
        XCTAssertEqual(UserFacingIssue.present(WorkerError.server, operation: .drawing).title, "Drawing service unavailable")
        XCTAssertEqual(UserFacingIssue.present(WorkerError.signInRequired, operation: .drawing).action, .signIn)
    }

    func testPlanValidationAndPlacementOnDisplayLeftOfMain() throws {
        let frame = CGRect(x: -1600, y: -160, width: 1600, height: 900)
        let marks = try ScreenSketch.decode(drawing).marks(near: frame.origin, in: frame)
        let points = try XCTUnwrap(marks.first?.points)
        XCTAssertGreaterThan(points[0].y, points[1].y)
        XCTAssertTrue(points.allSatisfy(frame.contains))
        for invalid in [drawing.replacingOccurrences(of: "teal", with: "unknown"),
                        drawing.replacingOccurrences(of: "\"x\":0", with: "\"x\":-1"),
                        #"{"strokes":[]}"#, #"{"strokes":[{"tone":"teal","points":[{"x":0,"y":0},{"x":0,"y":0}]}]}"#] {
            XCTAssertThrowsError(try ScreenSketch.decode(invalid))
        }
    }

    func testPreciseCurvePaletteAndSize() throws {
        let scene = try ScreenSketch.decode(##"{"aspectRatio":2,"strokes":[{"color":"#00CC44","width":1.25,"cubic":true,"points":[{"x":0,"y":1},{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1}]}]}"##)
        let frame = CGRect(x: -800, y: 0, width: 800, height: 600)
        let mark = try XCTUnwrap(scene.marks(near: CGPoint(x: -400, y: 300), in: frame, request: "Draw it 240 pt wide").first)
        let path = try XCTUnwrap(mark.outline)
        var pathTypes: [CGPathElementType] = []
        path.applyWithBlock { pathTypes.append($0.pointee.type) }
        XCTAssertEqual(pathTypes, [.moveToPoint, .addCurveToPoint])
        XCTAssertEqual(path.boundingBoxOfPath.width, 240, accuracy: 0.01)
        XCTAssertEqual(path.boundingBoxOfPath.height, 90, accuracy: 0.01)
        XCTAssertEqual(mark.lineWidth, 1.25)
        XCTAssertEqual(try XCTUnwrap(mark.ink).greenComponent, 0.8, accuracy: 0.001)
        XCTAssertEqual(SimpleDrawingCommand.parse("Draw a small green circle step by step"), .circle)
        XCTAssertEqual(DoodleTone.requested(in: "Draw a small green circle"), .green)
    }

    @MainActor func testSketchRendersAndUndoesAsOneDrawing() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Requires a display") }
        let controller = TargetHighlightController()
        defer { controller.hide() }
        let point = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        XCTAssertTrue(controller.draw(.star, at: point))
        let previous = controller.visibleBounds
        XCTAssertTrue(controller.draw(try ScreenSketch.decode(drawing), near: point, on: screen))
        XCTAssertNotEqual(previous, controller.visibleBounds)
        XCTAssertTrue(controller.undoDrawing())
        XCTAssertEqual(controller.visibleBounds, previous)
        XCTAssertTrue(controller.undoDrawing())
        XCTAssertFalse(controller.hasDrawing)
    }
}

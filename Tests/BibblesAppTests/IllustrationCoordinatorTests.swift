#if BIBBLES_DEVELOPER
import AppKit
import XCTest
@testable import BibblesApp

final class IllustrationCoordinatorTests: XCTestCase {
    @MainActor
    func testBothShortcutSequencesRouteToTheSameTransparentCanvas() async throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(NSScreen.screens.first)
        let pointer = CGPoint(x: display.frame.midX, y: display.frame.midY)
        let coordinator = IllustrationCoordinator(overlay: LiveDrawingOverlay()) { _, _, _ in
            XCTFail("Simple shapes should stay local")
            throw CancellationError()
        }
        defer { coordinator.clear() }
        var keys = HotkeyInterpreter()
        for i in 0..<8 {
            let t = Double(i)
            if i.isMultiple(of: 2) {
                XCTAssertEqual(keys.consume([.control, .option], at: t), [.pushToTalkBegan])
                XCTAssertEqual(keys.consume([], at: t + 0.5), [.pushToTalkEnded])
            } else {
                for offset in [0.0, 0.2] {
                    XCTAssertTrue(keys.consume(.control, at: t + offset).isEmpty)
                    XCTAssertEqual(keys.consume([], at: t + offset + 0.1), offset == 0 ? [] : [.typedInputRequested])
                }
            }
            let request = i.isMultiple(of: 2) ? "Draw a red circle." : "draw a blue triangle"
            XCTAssertNotEqual(IntentRouter().route(transcript: request, mode: .command), .dictate)
            XCTAssertEqual(IllustrationIntent.classify(request), .basic)
            let result = try await coordinator.illustrate(request, near: pointer)
            XCTAssertGreaterThan(result.pieces, 0)
            XCTAssertTrue(coordinator.hasIllustration)
            XCTAssertTrue(coordinator.undo())
            XCTAssertFalse(coordinator.hasIllustration)
        }
    }

    @MainActor
    func testPrimitiveGoesThroughSharedCanvasWithoutModel() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let overlay = LiveDrawingOverlay()
        let coordinator = IllustrationCoordinator(overlay: overlay) { _, _, _ in
            XCTFail("An exact geometric primitive must not contact a model")
            throw CancellationError()
        }
        defer { coordinator.clear() }
        let result = try await coordinator.illustrate("draw a red circle", near: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        XCTAssertEqual(result.pieces, 1)
        XCTAssertTrue(coordinator.hasIllustration)
        XCTAssertTrue(coordinator.undo())
        XCTAssertFalse(coordinator.hasIllustration)
    }

    @MainActor
    func testStagesAndRevisionAreOneUndoGroup() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let pointer = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        let a = IllustrationStep(narration: "First part.", sceneJSON: #"{"shape":"scene","viewBox":[1000,600],"items":[{"shape":"circle","x":300,"y":300,"r":80}]}"#)
        let b = IllustrationStep(narration: "Second part.", sceneJSON: #"{"shape":"scene","viewBox":[1000,600],"items":[{"shape":"circle","x":700,"y":300,"r":80}]}"#)
        let overlay = LiveDrawingOverlay()
        var revisions = 0
        let coordinator = IllustrationCoordinator(overlay: overlay) { _, previous, stage in
            if let previous {
                XCTAssertEqual(previous.steps, [a, b])
                revisions += 1
                stage(b)
                return IllustrationPlan(title: "Revised", steps: [b], warnings: [])
            }
            stage(a)
            stage(b)
            return IllustrationPlan(title: "Original", steps: [a, b], warnings: [])
        }
        defer { coordinator.clear() }
        var narration: [String] = []
        let first = try await coordinator.illustrate("Draw two cells", near: pointer) { narration.append($0) }
        XCTAssertEqual(first.pieces, 2)
        XCTAssertEqual(narration, [a.narration, b.narration])
        let revision = try await coordinator.illustrate("remove one cell", near: pointer, revise: true)
        XCTAssertEqual(revision.pieces, 1)
        XCTAssertEqual(revisions, 1)
        XCTAssertTrue(coordinator.undo())
        XCTAssertTrue(overlay.isEmpty)
    }

    @MainActor
    func testInterruptedStreamKeepsValidatedGeometry() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let overlay = LiveDrawingOverlay()
        let coordinator = IllustrationCoordinator(overlay: overlay) { _, _, stage in
            stage(IllustrationStep(narration: "Visible part.", sceneJSON: #"[{"shape":"circle","x":500,"y":500,"r":40}]"#))
            throw URLError(.networkConnectionLost)
        }
        defer { coordinator.clear() }
        let result = try await coordinator.illustrate("draw a cell", near: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        XCTAssertEqual(result.pieces, 1)
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(coordinator.hasIllustration)
    }
}
#endif

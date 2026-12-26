import XCTest
@testable import BibblesApp

final class IllustrationIntentTests: XCTestCase {
    func testGeneratedIllustrationsBypassScreenAgent() {
        for request in ["Draw an eye diagram", "Can you draw a guitar?", "draw a funny dragon", "draw a guitar on this screen", "draw a diagram to explain the mole concept", "Bibbles, please sketch the periodic table on my screen", "Explain how the human eye works", "Explain the mole concept", "Explain Pythagoras' theorem", "Teach me about an atom", "Explain fractions visually", "make me a comic"] {
            XCTAssertEqual(IllustrationIntent.classify(request), .create, request)
        }
    }

    func testGroundedActionsAndOtherRequestsStaySeparate() {
        for request in ["draw a circle around this button", "draw an arrow to Export", "highlight the visible text", "annotate this chart"] {
            XCTAssertEqual(IllustrationIntent.classify(request), .annotation, request)
        }
        for request in ["Explain the atom without a diagram", "Explain gravity in words only", "How do I draw a circle?", "draw conclusions from my report", "draw a chart in Excel", "open Illustrator", "explain this screen", "write an essay about an atom", "show me where the export button is", "what's the weather today?"] {
            XCTAssertEqual(IllustrationIntent.classify(request), .none, request)
        }
    }

    func testLocalCommandsAndRevision() {
        XCTAssertEqual(IllustrationIntent.classify("draw a blue circle"), .basic)
        XCTAssertEqual(IllustrationIntent.classify("draw a house"), .create)
        XCTAssertEqual(IllustrationIntent.classify("clear the drawing"), .clear)
        XCTAssertEqual(IllustrationIntent.classify("undo drawing"), .undo)
        XCTAssertEqual(IllustrationIntent.classify("undo the last drawing"), .undo)
        XCTAssertEqual(IllustrationIntent.classify("add more labels", hasIllustration: true), .revise)
        XCTAssertEqual(IllustrationIntent.classify("make it bigger", hasIllustration: true), .revise)
        XCTAssertEqual(IllustrationIntent.classify("edit this diagram", hasIllustration: true), .revise)
        XCTAssertEqual(IllustrationIntent.classify("revise the guitar drawing into a vertical guitar", hasIllustration: true), .revise)
        XCTAssertEqual(IllustrationIntent.classify("add more labels"), .none)
        XCTAssertEqual(IllustrationIntent.classify("add a calendar event", hasIllustration: true), .none)
        XCTAssertEqual(IllustrationIntent.classify("make this button bigger", hasIllustration: true), .none)
    }
}

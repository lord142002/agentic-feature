import XCTest
@testable import BibblesApp

final class GuideTests: XCTestCase {
    func testHowToQuestionsBecomeOnScreenGuides() {
        let router = IntentRouter()
        let question = "How do I export this as PDF?"
        XCTAssertEqual(ScreenQuestionKind.classify(question.lowercased()), .howTo)
        XCTAssertEqual(router.route(transcript: question, mode: .command), .screen(question: question))
        XCTAssertEqual(router.route(transcript: "How do I change my wallpaper on Mac", mode: .command),
                       .screen(question: "How do I change my wallpaper on Mac"))
        // General how-to questions stay in chat.
        XCTAssertEqual(router.route(transcript: "How do I make pasta", mode: .command), .chat(message: "How do I make pasta"))
    }

    func testParsesStepsAndSnapsVisibleControlsOnly() throws {
        let ocr = [OCRObservation(text: "File", confidence: 1, normalizedRect: NormalizedRect(x: 0.05, y: 0.01, width: 0.02, height: 0.015))]
        let json = #"{"answer":"1. Open File 2. Export","confidence":0.9,"steps":[{"title":"Open the File menu","explanation":"Click File at the top-left.","ocrId":1},{"title":"Choose Export as PDF","explanation":"Click Export as PDF…"}]}"#
        let data = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": json]]])
        let answer = try MessagesVisionProvider.parseResponse(data, model: "test", ocr: ocr, question: "how do i export this as pdf", kind: .howTo)
        XCTAssertEqual(answer.guideSteps.count, 2)
        XCTAssertEqual(answer.guideSteps[0].target, MessagesVisionProvider.padded(ocr[0].normalizedRect))
        XCTAssertNil(answer.guideSteps[1].target)
        XCTAssertTrue(answer.annotations.isEmpty)
    }

    func testADialogInFrontIsTheWindowOnlyWhenAsked() {
        let main = CGRect(x: 0, y: 30, width: 1400, height: 800), dialog = CGRect(x: 400, y: 300, width: 500, height: 200)
        let surfaces = [ScreenTaskWindow.Surface(id: 9, pid: 5, layer: 101, bounds: dialog),
                        ScreenTaskWindow.Surface(id: 2, pid: 5, layer: 8, bounds: dialog),
                        ScreenTaskWindow.Surface(id: 1, pid: 5, layer: 0, bounds: main)]
        func found(_ frame: CGRect?, _ surfaces: [ScreenTaskWindow.Surface], panels: Bool) -> CGWindowID? {
            ScreenTaskWindow.selectedSurface(pid: 5, in: surfaces, focusedFrame: frame, panels: panels)?.id
        }
        XCTAssertNil(found(dialog, surfaces, panels: false))
        XCTAssertEqual(found(dialog, surfaces, panels: true), 2)
        XCTAssertEqual(found(main, surfaces, panels: true), 1)
        XCTAssertEqual(found(nil, surfaces, panels: true), 1)
        // The file window that macOS draws for the app; another app's dialog never.
        let file = [ScreenTaskWindow.Surface(id: 7, pid: 6, layer: 8, bounds: dialog),
                    ScreenTaskWindow.Surface(id: 3, pid: 88, layer: 0, bounds: dialog, isFilePanel: true)] + surfaces.suffix(1)
        XCTAssertEqual(found(dialog, file, panels: true), 3)
        XCTAssertNil(found(dialog, file, panels: false))
    }
}

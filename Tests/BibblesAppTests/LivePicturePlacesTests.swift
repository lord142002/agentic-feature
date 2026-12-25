#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Places on the window's picture: in the worker's own unit, exactly where they were meant, and never on a picture that is out of date.
@MainActor
final class LivePicturePlacesTests: XCTestCase {
    private let window = CGRect(x: 0, y: 25, width: 1_440, height: 900)
    /// A chess board on the 1280x800 picture of that window, as the worker reads it there, with White at the bottom.
    private let board: [String: Any] = ["x": 320, "y": 80, "to_x": 960, "to_y": 720, "rows": "8 7 6 5 4 3 2 1", "columns": "a b c d e f g h"]

    // MARK: Pixels

    func testThePictureIsNoLargerThanClaudeSeesIt() {
        for size in [CGSize(width: 1_440, height: 900), CGSize(width: 2_560, height: 1_440), CGSize(width: 700, height: 1_300), CGSize(width: 1_000, height: 1_000),
                     CGSize(width: 300, height: 200), CGSize(width: 1_728, height: 1_080)] {
            let shown = LivePictureUnit.size(of: size)
            let patches = (Double(shown.width) / 28).rounded(.up) * (Double(shown.height) / 28).rounded(.up)
            XCTAssertTrue(patches <= 1_568 && max(shown.width, shown.height) <= 1_280, "\(size) \(shown)")
            XCTAssertEqual(Double(shown.width / shown.height), Double(size.width / size.height), accuracy: 0.02)
        }
        XCTAssertEqual(LivePictureUnit.size(of: CGSize(width: 1_440, height: 900)), CGSize(width: 1_280, height: 800))
        XCTAssertEqual(LivePictureUnit.size(of: .zero), CGSize(width: 1, height: 1))
    }

    /// 25 Dec: pixels taken for thousandths put e2-e4 on g4 and g5.
    func testAMoveInPixelsLandsOnItsTiles() throws {
        let steps: [[String: Any]] = [["action": "click", "grid": board, "row": "2", "column": "e"], ["action": "click", "row": "4", "column": "e"]]
        let placed = try LiveGrid.spots(LivePictureUnit.pixels.steps(steps, window: window.size))
        for (step, pixel) in zip(placed, [CGPoint(x: 680, y: 600), CGPoint(x: 680, y: 440)]) {
            XCTAssertEqual(LiveGrid.number(step["x"]) ?? 0, Double(pixel.x) / 1.28, accuracy: 0.01)
            XCTAssertEqual(LiveGrid.number(step["y"]) ?? 0, Double(pixel.y) / 0.8, accuracy: 0.01)
        }
    }

    func testAPlaceOutsideThePictureIsRefused() throws {
        for step in [["x": 1_400, "y": 100], ["x": 100, "y": 900], ["to": ["x": 1_500, "y": 10]]] as [[String: Any]] {
            XCTAssertThrowsError(try LivePictureUnit.pixels.steps([step], window: window.size), "\(step)")
        }
        let same = try LivePictureUnit.thousandths.steps([["x": 1_400, "y": 100]], window: window.size)
        XCTAssertEqual(same[0]["x"] as? Int, 1_400)
        let drag = try LivePictureUnit.pixels.steps([["action": "drag", "x": 640, "y": 400, "to": ["x": 1_280, "y": "800"]]], window: window.size)[0]
        XCTAssertEqual(LiveGrid.number(drag["x"]) ?? 0, 500, accuracy: 0.01)
        XCTAssertEqual(LiveGrid.number((drag["to"] as? [String: Any])?["y"]) ?? 0, 1_000, accuracy: 0.01)
    }

    func testADrawingKeepsItsShapeInPixels() {
        let unit = LivePictureUnit.pixels
        let circle = unit.shapes([["shape": "circle", "cx": 640, "cy": 400, "r": 64]], window: window.size)[0]
        XCTAssertEqual(circle["cx"] as? Double, 500)
        XCTAssertEqual(circle["cy"] as? Double, 500)
        XCTAssertEqual(circle["r"] as? Double, 50)
        let line = unit.shapes([["shape": "line", "points": [[0, 0], [1_280, 800]]]], window: window.size)[0]
        XCTAssertEqual((line["points"] as? [[Double]])?[1] ?? [], [1_000, 1_000])
        // A scene has a canvas of its own.
        let scene = unit.shapes([["shape": "scene", "x": 640]], window: window.size)[0]
        XCTAssertEqual(scene["x"] as? Int, 640)
    }

    /// Every way to name an arrow's two ends in pixels, in a window that isn't at the display's corner.
    func testAnArrowInPixelsIsOverTheWindowWhereverItStands() throws {
        let window = CGRect(x: 300, y: 120, width: 1_280, height: 800)
        let grid: [String: Any] = ["x": 200, "y": 40, "to_x": 840, "to_y": 680, "rows": ["8", "7", "6", "5", "4", "3", "2", "1"],
                                   "columns": ["a", "b", "c", "d", "e", "f", "g", "h"]]
        // The middles of e2 and e4 on the picture: 560, 560 and 560, 400.
        let ways: [[String: Any]] = [
            ["shape": "arrow", "from": [560, 560], "to": [560, 400]],
            ["shape": "arrow", "from": ["x": 560, "y": 560], "to": ["x": 560, "y": 400]],
            ["shape": "arrow", "from": ["x": 520, "y": 520, "w": 80, "h": 80], "to": ["x": 520, "y": 360, "to_x": 600, "to_y": 440]],
            ["shape": "arrow", "grid": grid, "from": ["row": "2", "column": "e"], "to": ["row": "4", "column": "e"]],
            ["shape": "arrow", "from": ["grid": grid, "row": "2", "column": "e"], "to": ["row": "4", "column": "e"]],
            ["shape": "arrow", "from": ["row": "2", "column": "e"], "to": ["grid": grid, "row": "4", "column": "e"]]
        ]
        for way in ways {
            let pointer = try LivePointer.make(LivePictureUnit.pixels.shapes([way], window: window.size), window: window) { _ in .zero }[0]
            let from = try XCTUnwrap(pointer.from).middle, to = pointer.to.middle
            XCTAssertEqual([from.x, from.y, to.x, to.y].map { Int($0.rounded()) }, [860, 680, 860, 520], "\(way)")
        }
    }

    func testACircleIsAsLargeAsItIsSaid() throws {
        let window = CGRect(x: 100, y: 50, width: 1_000, height: 500)
        let sizes: [([String: Any], [Int])] = [
            (["r": 40], [80, 80]), (["radius": 40], [80, 80]), (["w": 80], [80, 80]), (["size": 80], [80, 80]), ([:], [60, 60]),
            (["rx": 40, "ry": 20], [80, 40]), (["w": 80, "h": 40], [80, 40])
        ]
        for (size, wanted) in sizes {
            let item = size.merging(["shape": "circle", "cx": 500, "cy": 500]) { $1 }
            let place = try LivePointer.make([item], window: window) { _ in .zero }[0].to
            XCTAssertEqual([place.frame.width, place.frame.height, place.middle.x, place.middle.y].map { Int($0.rounded()) }, wanted + [600, 300], "\(size)")
        }
    }

    func testHaikuIsToldOfPixelsAndOfNothingElse() throws {
        let live = LiveActions.standingInstructions() + LiveMiniWire.part
            + String(decoding: try LiveMiniWire.data(LiveMiniWire.tools(LiveActions.declarations(gemini: false, guided: true, layout: .fields))), as: UTF8.self)
        for phrase in LivePictureUnit.phrases {
            // JSON escapes the quotes of a description.
            let escaped = phrase.thousandths.replacingOccurrences(of: "\"", with: "\\\"")
            XCTAssertTrue(live.contains(phrase.thousandths) || live.contains(escaped), "gone from the tools: " + phrase.thousandths)
        }
        let told = LivePictureUnit.pixels.worded(LiveMiniWire.part)
        XCTAssertFalse(told.contains("1000"))
        XCTAssertTrue(told.contains("its size comes with it"))
        let tools = LivePictureUnit.pixels.worded(LiveActions.declarations(gemini: false, guided: true, layout: .fields))
        let words = String(decoding: try JSONSerialization.data(withJSONObject: tools), as: UTF8.self)
        for wrong in ["0 to 1000", "0-1000", "0–1000"] { XCTAssertFalse(words.contains(wrong), wrong) }
        XCTAssertEqual(LivePictureUnit.thousandths.worded(LiveMiniWire.part), LiveMiniWire.part)
        XCTAssertTrue(LiveWorker.haiku.part.contains("counted from its top left corner"))
        XCTAssertTrue(LiveWorker.miniMax.part.contains("from 0 to 1000"))
    }

    func testAPictureSaysItsOwnSize() {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 1, 0xFF, 0xC4, 0, 3, 9, 0xFF, 0xC2, 0, 17, 8, 3, 0x20, 5, 0, 3, 0, 0])
        XCTAssertEqual(LivePictureUnit.pixels.sizeLine(jpeg), "The picture is the window in front, 1280x800 pixels.")
        XCTAssertNil(LivePictureUnit.thousandths.sizeLine(jpeg))
        for broken in [Data(), Data([1, 2, 3]), jpeg.prefix(18), Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0])] { XCTAssertNil(LivePictureUnit.pixels.sizeLine(broken)) }
    }

    // MARK: A picture that is out of date

    func testNothingIsDoneAtOldPlaces() {
        let now = Date()
        let picture = LiveShownPicture(pid: 1, size: CGSize(width: 1_000, height: 700), at: now)
        let same = CGSize(width: 1_001, height: 700)
        XCTAssertNil(picture.problem(window: same, touched: now.addingTimeInterval(-3), scrolled: nil))
        XCTAssertNil(picture.problem(window: same, touched: .distantPast, scrolled: now.addingTimeInterval(-1)))
        let problems = [picture.problem(window: CGSize(width: 1_200, height: 700), touched: .distantPast, scrolled: nil),
                        picture.problem(window: same, touched: now.addingTimeInterval(1), scrolled: nil),
                        picture.problem(window: same, touched: .distantPast, scrolled: now.addingTimeInterval(1))]
        for problem in problems { XCTAssertTrue(LiveShownPicture.isOld(["error": problem ?? ""])) }
        XCTAssertFalse(LiveShownPicture.isOld(["error": "There is no row 9."]))
        XCTAssertFalse(LiveShownPicture.isOld(["ok": "Did it"]))
    }

    func testWhatMovesThePage() {
        for step in [["action": "scroll", "dy": 5], ["keys": "pagedown"], ["action": "key", "key": "cmd+end"], ["keys": "Page Down"], ["keys": "space"]] as [[String: Any]] {
            XCTAssertTrue(LiveShownPicture.scrolls(step), "\(step)")
        }
        for step in [["action": "click", "x": 5], ["keys": "cmd+s"], ["keys": "backspace"], ["key": "return"], [:]] as [[String: Any]] {
            XCTAssertFalse(LiveShownPicture.scrolls(step), "\(step)")
        }
    }

    // MARK: Which tab

    func testAnEmptyTabIsKnownInEveryBrowser() {
        for address in ["", "  ", "Search or enter website name", "about:blank", "chrome://newtab/", "favorites://", "edge://newtab"] {
            XCTAssertTrue(LiveTab.isEmpty(address: address, placeholder: "Search or enter website name", page: nil), address)
        }
        XCTAssertTrue(LiveTab.isEmpty(address: "", placeholder: nil, page: "https://www.google.com/_/chrome/newtab?ie=UTF-8"))
        XCTAssertTrue(LiveTab.isEmpty(address: "", placeholder: nil, page: "safari-resource:/start.html"))
        // A page is there, or nobody knows.
        XCTAssertFalse(LiveTab.isEmpty(address: "chess.com", placeholder: nil, page: nil))
        XCTAssertFalse(LiveTab.isEmpty(address: "", placeholder: nil, page: "https://www.chess.com/play"))
        XCTAssertFalse(LiveTab.isEmpty(address: nil, placeholder: nil, page: nil))
    }

    func testWhichTabTheUserMeans() {
        XCTAssertEqual(LiveTab.wish("this"), .this)
        XCTAssertEqual(LiveTab.wish("the current one"), .this)
        XCTAssertEqual(LiveTab.wish("new"), .new)
        XCTAssertEqual(LiveTab.wish(nil), .any)
        XCTAssertEqual(LiveTab.wish("x"), .any)
        XCTAssertTrue(LiveTab.shows("cloudbet9.com", "https://www.cloudbet9.com/"))
        XCTAssertFalse(LiveTab.shows("cloudbet9.com/login", "https://cloudbet9.com"))
    }

    // MARK: Pointing something out

    private func point(_ shapes: [[String: Any]], _ frames: [String: CGRect] = [:]) throws -> [LivePointer] {
        try LivePointer.make(LivePictureUnit.pixels.shapes(shapes, window: window.size), window: window) { id in
            guard let frame = frames[id] else { throw LiveStepProblem("There is no \(id).") }
            return frame
        }
    }

    func testAnArrowGoesFromTileToTile() throws {
        let one = try point([["shape": "arrow", "grid": board, "from": ["row": "2", "column": "e"], "to": ["row": "4", "column": "e"], "label": "e4"]])[0]
        // 80 pixels of the picture are 90 points of the window.
        XCTAssertEqual(one.from?.frame.integral, CGRect(x: 720, y: 25 + 630, width: 90, height: 90))
        XCTAssertEqual(one.to.frame.integral, CGRect(x: 720, y: 25 + 450, width: 90, height: 90))
        XCTAssertEqual(one.label, "e4")
        let arrow = try XCTUnwrap(one.arrow)
        XCTAssertTrue(one.from?.frame.contains(arrow.from) == true && one.to.frame.contains(arrow.to))
        XCTAssertEqual(Double(arrow.from.x), Double(arrow.to.x), accuracy: 0.01)
        XCTAssertTrue(arrow.from.y > arrow.to.y)
    }

    func testAnArrowToAButtonLeavesItsWordsFree() throws {
        let button = CGRect(x: 900, y: 500, width: 160, height: 40)
        for shape in [["shape": "arrow", "to": "c7"], ["shape": "arrow", "to": ["id": "c7"]], ["shape": "arrow", "from": [100, 700], "to": "c7"]] as [[String: Any]] {
            let one = try point([shape], ["c7": button])[0]
            XCTAssertEqual(one.to.frame, button)
            let arrow = try XCTUnwrap(one.arrow)
            XCTAssertFalse(button.contains(arrow.to), "\(shape)")
            XCTAssertTrue(window.contains(arrow.from) && button.insetBy(dx: -12, dy: -12).contains(arrow.to), "\(shape)")
        }
        XCTAssertTrue(try point([["shape": "highlight", "id": "c7"]], ["c7": button])[0].arrow == nil)
    }

    func testNothingIsDrawnAtAGuess() {
        XCTAssertThrowsError(try point([["shape": "arrow", "to": "c99"]]))
        XCTAssertThrowsError(try point([["shape": "arrow", "label": "e4"]]))
        XCTAssertThrowsError(try point([["shape": "highlight", "row": "2", "column": "e"]]))
        XCTAssertThrowsError(try point([["shape": "arrow", "grid": board, "from": ["row": "2", "column": "e"], "to": ["row": "9", "column": "e"]]]))
        XCTAssertThrowsError(try point([["shape": "circle", "cx": 3_000, "cy": 100, "r": 20]]))
        XCTAssertThrowsError(try point(Array(repeating: ["shape": "circle", "cx": 300, "cy": 100, "r": 20], count: 13)))
    }

    func testAMarkedPlaceIsWhereItWasGiven() throws {
        let box = try point([["shape": "highlight", "x": 128, "y": 80, "w": 256, "h": 160]])[0]
        XCTAssertEqual(box.to.frame.integral, CGRect(x: 144, y: 115, width: 288, height: 180))
        let ring = try point([["shape": "circle", "cx": 640, "cy": 400, "r": 64]])[0]
        XCTAssertTrue(ring.isRound && ring.from == nil)
        XCTAssertEqual(Double(ring.to.frame.width), Double(ring.to.frame.height), accuracy: 0.01)
        XCTAssertEqual(ring.to.middle, CGPoint(x: 720, y: 475))
    }

    func testTheArrowGrowsSmoothly() throws {
        let arrow = LivePointer.Arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 210, y: 10), width: 14)
        var last = -Double.infinity
        for step in 0...20 {
            let outline = arrow.outline(grown: Double(step) / 20)
            XCTAssertEqual(outline.count, 7)
            XCTAssertTrue(Double(outline[3].x) > last)
            last = Double(outline[3].x)
        }
        XCTAssertEqual(arrow.outline()[3], arrow.to)
        // The head is wider than the shaft.
        XCTAssertTrue(abs(arrow.outline()[2].y - 10) > 2 * abs(arrow.outline()[1].y - 10))
    }

    func testWhatPointsAndWhatIsADrawing() {
        XCTAssertTrue(LivePointer.isOne(["shape": "arrow"]))
        XCTAssertTrue(LivePointer.isOne(["id": "c1"]))
        XCTAssertFalse(LivePointer.isOne(["shape": "circle", "fill": "red"]))
        XCTAssertFalse(LivePointer.isOne(["shape": "line"]))
        XCTAssertFalse(LivePointer.isOne(["shape": "scene"]))
        XCTAssertTrue(LivePointer.useThePicture([["shape": "arrow", "from": [1, 2], "to": [3, 4]]]))
        XCTAssertFalse(LivePointer.useThePicture([["shape": "arrow", "to": "c1"]]))
        XCTAssertFalse(LivePointer.useThePicture([["shape": "highlight", "id": "c1"]]))
    }

    func testADragsEndsInEveryForm() throws {
        func drag(_ step: [String: Any]) throws -> [String: Any] {
            try LiveGrid.spots([LiveGrid.plain(step)])[0]
        }
        var step = try drag(["action": "drag_and_drop", "from": "c12", "to": "c30"])
        XCTAssertEqual(step["action"] as? String, "drag")
        XCTAssertEqual(step["id"] as? String, "c12")
        XCTAssertEqual(step["to_id"] as? String, "c30")
        step = try drag(["action": "drag", "from": ["id": "c12"], "to": ["x": 500, "y": 800]])
        XCTAssertEqual(step["id"] as? String, "c12")
        XCTAssertEqual(LiveGrid.number(step["to_x"]), 500)
        XCTAssertEqual(LiveGrid.number(step["to_y"]), 800)
        XCTAssertNil(step["to"])
        step = try drag(["action": "drag", "from": [10, 20], "to": "30, 40"])
        XCTAssertEqual(LiveGrid.number(step["x"]), 10)
        XCTAssertEqual(LiveGrid.number(step["to_y"]), 40)
        // As it was always written.
        step = try drag(["action": "drag", "x": 1, "y": 2, "to_x": 3, "to_y": 4])
        XCTAssertEqual(LiveGrid.number(step["x"]), 1)
        XCTAssertEqual(LiveGrid.number(step["to_x"]), 3)
    }

    func testADragFromOneSquareToAnother() throws {
        let grid: [String: Any] = ["x": 0, "y": 0, "to_x": 800, "to_y": 800, "rows": 8, "columns": 8]
        let given = LiveGrid.plain(["action": "drag", "grid": grid, "from": ["row": 7, "column": 5], "to": ["row": 5, "column": 5]])
        XCTAssertEqual(LiveGrid.way(given), "grid")
        let step = try LiveGrid.spots([given])[0]
        XCTAssertEqual(LiveGrid.number(step["x"]), 450)
        XCTAssertEqual(LiveGrid.number(step["y"]), 650)
        XCTAssertEqual(LiveGrid.number(step["to_y"]), 450)
        XCTAssertNil(step["grid"])
        XCTAssertThrowsError(try LiveGrid.spots([["action": "drag", "from": ["row": 1, "column": 1], "to_x": 1, "to_y": 1]]))
    }

    func testAToolsNameAsAStep() {
        XCTAssertEqual(LiveGrid.plain(["action": "press_keys", "keys": "cmd+a"])["action"] as? String, "key")
        XCTAssertEqual(LiveGrid.plain(["action": "click", "id": "c1", "from": "x"])["from"] as? String, "x")
    }

    func testAClickIntoABoxNeedsNoLook() {
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked Name", "changes": "none visible"]), .quiet)
        XCTAssertEqual(LiveStuck.sign("click", ["ok": "Clicked Name", "changes": "none visible", "cursor": "in it"]), .neutral)
        XCTAssertEqual(LiveStuck.sign("click", ["error": "couldn't press Name", "cursor": "in it"]), .stuck)
    }

    func testHowAndWhereAreShown() {
        for text in ["Fade in kaise karu?", "where is the inspector", "Inspector kahan hai", "फेड कैसे करूं", "どこにある"] {
            XCTAssertTrue(LiveMiniWords.howOrWhere(text), text)
        }
        for text in ["how many tabs are open", "Safari kholo", "Delhi select karo", "how much is it"] {
            XCTAssertFalse(LiveMiniWords.howOrWhere(text), text)
        }
        XCTAssertTrue(LiveMiniWords.wantsOpen("open meet my trip"))
        XCTAssertFalse(LiveMiniWords.wantsOpen("what is open here"))
        XCTAssertFalse(LiveMiniWords.wantsOpen("woh wala dabao"))
    }

    // MARK: The picture is the window

    /// 25 Dec: a strip 89 points high joined on above a full-screen window; the frame then holds 1311 of 1440 points across.
    func testAFrameWithMoreThanTheWindowIsNoPictureOfIt() {
        let size = CGSize(width: 1_440, height: 900)
        XCTAssertFalse(LiveFeedShape.fits(content: CGRect(x: 0, y: 0, width: 1_311, height: 900), window: size))
        for content in [CGRect(x: 0, y: 0, width: 1_440, height: 900), CGRect(x: 0, y: 0, width: 2_000, height: 1_250), CGRect(x: 0, y: 0, width: 1_000, height: 624)] {
            XCTAssertTrue(LiveFeedShape.fits(content: content, window: size), "\(content)")
        }
        XCTAssertTrue(LiveFeedShape.fits(content: nil, window: size))
    }

    func testFullScreenIsTakenFromTheDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1_512, height: 982)
        XCTAssertTrue(LiveFeedShape.fills(display, display: display))
        XCTAssertTrue(LiveFeedShape.fills(CGRect(x: 0, y: 38, width: 1_512, height: 944), display: display))
        XCTAssertFalse(LiveFeedShape.fills(CGRect(x: 0, y: 0, width: 756, height: 982), display: display))
        XCTAssertFalse(LiveFeedShape.isInside(CGRect(x: 1_000, y: 0, width: 800, height: 600), display: display))
        XCTAssertTrue(LiveFeedShape.isStrip(CGRect(x: 0, y: 0, width: 1_512, height: 89), of: display))
        for other in [display, CGRect(x: 400, y: 300, width: 600, height: 300), CGRect(x: 0, y: 900, width: 1_512, height: 82)] {
            XCTAssertFalse(LiveFeedShape.isStrip(other, of: display), "\(other)")
        }
    }

    // MARK: What a click by its place hit

    func testAClickOnSomethingElseIsSaid() {
        func told(_ name: String, _ meant: String) -> [String: Any] {
            var response: [String: Any] = ["ok": "Done"]
            LiveLanding.tell([LiveLanding(name: name, meant: meant)], in: &response)
            return response
        }
        XCTAssertNotNil(told("Ships from Amazon", "Add to cart")["missed"])
        XCTAssertNotNil(told("Cart", "Add to cart")["landed_on"])
        XCTAssertNil(told("Add to Cart", "Add to cart")["landed_on"])
        XCTAssertNil(told("Add to cart: headphones", "Add to cart")["landed_on"])
        XCTAssertNil(told("कार्ट में डालें", "कार्ट में डालें")["landed_on"])
        XCTAssertNil(told(LiveLanding.box, "Search")["missed"])
        XCTAssertNotNil(told(LiveLanding.box, "Add to cart")["landed_on"])
        XCTAssertNotNil(told("Photos", "")["landed_on"])
        XCTAssertNil(told("Photos", "")["missed"])
        XCTAssertEqual(LiveStuck.sign("do_steps", told("Ships from Amazon", "Add to cart")), .quiet)
    }

    func testAButtonThatBuysIsNotHitByMistake() {
        func refusal(_ name: String, _ meant: String) -> String? {
            LiveLanding.refusal(name: name, meant: meant) { $0.lowercased().contains("buy") }
        }
        XCTAssertNotNil(refusal("Buy Now", "Add to cart"))
        XCTAssertNotNil(refusal("Buy Now", ""))
        XCTAssertNil(refusal("Buy Now", "buy now"))
        XCTAssertNil(refusal("Add to cart", "Add to cart"))
    }

    func testALongPageKeepsItsButtons() {
        let texts = Array(repeating: true, count: 150), buttons = Array(repeating: false, count: 60)
        let kept = LivePageCut.kept(texts + buttons, limit: 110)
        XCTAssertEqual(kept.count, 110)
        XCTAssertEqual(kept.filter { $0 >= 150 }.count, 60)
        XCTAssertEqual(kept, kept.sorted())
        XCTAssertEqual(LivePageCut.kept(buttons + buttons + buttons + texts, limit: 110).filter { $0 >= 180 }.count, 40)
        XCTAssertEqual(LivePageCut.kept(texts, limit: 110), Array(0..<110))
        XCTAssertEqual(LivePageCut.kept(buttons, limit: 110).count, 60)
    }
}
#endif

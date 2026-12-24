#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// What Live checks for itself: windows on the screen, tiles by their place, addresses as they are said.
final class LiveScreenChecksTests: XCTestCase {
    func testOnlyWindowsAPersonCanSeeCount() {
        func window(_ owner: Int, layer: Int = 0, alpha: Double = 1, width: Double = 800, height: Double = 600) -> [String: Any] {
            ["kCGWindowOwnerPID": owner, "kCGWindowLayer": layer, "kCGWindowAlpha": alpha, "kCGWindowBounds": ["X": 0, "Y": 0, "Width": width, "Height": height]]
        }
        let list = [window(1, layer: 25), window(2, alpha: 0), window(3, width: 40, height: 40), window(4), window(5), window(4)]
        XCTAssertEqual(LiveWindows.owners(list), [4, 5])
        XCTAssertEqual(LiveWindows.owners([]), [])
    }

    func testMissionControlAndTheDesktopAreNoApps() {
        XCTAssertEqual(LiveWindows.view(named: "Mission Control.app"), .missionControl)
        XCTAssertEqual(LiveWindows.view(named: "Launchpad"), .apps)
        XCTAssertEqual(LiveWindows.view(named: " Home Screen "), .desktop)
        XCTAssertNil(LiveWindows.view(named: "Safari"))
        XCTAssertTrue(LiveWindows.isHelper(["LSUIElement": "1"]))
        XCTAssertTrue(LiveWindows.isHelper(["LSBackgroundOnly": true]))
        XCTAssertFalse(LiveWindows.isHelper(["LSUIElement": false]))
        XCTAssertFalse(LiveWindows.isHelper(nil))
    }

    // MARK: Tiles

    private func board(rows: Int, columns: Int, size: CGFloat = 60, gap: CGFloat = 8) -> [CGRect] {
        (0..<rows * columns).map { CGRect(x: 300 + CGFloat($0 % columns) * (size + gap), y: 200 + CGFloat($0 / columns) * (size + gap), width: size, height: size) }
    }

    func testANamelessTileIsKnownByItsPlace() {
        let tiles = board(rows: 5, columns: 5)
        // Listed in any order, among other things.
        let frames = [CGRect(x: 0, y: 0, width: 80, height: 30)] + tiles.reversed()
        let places = LiveGrid.places(frames, nameless: Set(1...25))
        XCTAssertEqual(places.count, 25)
        XCTAssertNil(places[0])
        // The fourth of the fourth row is the 19th tile.
        XCTAssertEqual(places[1 + 24 - 18]?.words, "row 4, column 4 of 5x5")
    }

    func testATurnedTileKeepsTheOthersPlaces() {
        // One has a name now (it was opened), one is gone.
        var tiles = board(rows: 5, columns: 5)
        tiles.remove(at: 7)
        let places = LiveGrid.places(tiles, nameless: Set(tiles.indices).subtracting([0]))
        XCTAssertEqual(places[0]?.words, "row 1, column 1 of 5x5")
        XCTAssertEqual(places[23]?.words, "row 5, column 5 of 5x5")
    }

    func testRowsScrolledOutOfViewCount() {
        let tiles = board(rows: 8, columns: 4)
        let places = LiveGrid.places(Array(tiles[8...]), nameless: Set(0..<24), beyond: Array(tiles[..<8]))
        XCTAssertEqual(places[0]?.words, "row 3, column 1 of 8x4")
    }

    func testAToolbarOrACalendarIsNoGridOfTiles() {
        XCTAssertTrue(LiveGrid.places(board(rows: 1, columns: 9), nameless: Set(0..<9)).isEmpty)
        XCTAssertTrue(LiveGrid.places(board(rows: 5, columns: 7), nameless: []).isEmpty)
        XCTAssertTrue(LiveGrid.places(board(rows: 12, columns: 12), nameless: Set(0..<144)).isEmpty, "too many for the list")
    }

    func testAClickByRowAndColumnIsTheMiddleOfTheTile() throws {
        let step: [String: Any] = ["action": "click", "label": "tile", "grid": ["x": 300, "y": 200, "to_x": 700, "to_y": 600, "rows": 5, "columns": 5],
                                   "row": 4, "column": "4"]
        let spot = try LiveGrid.spot(step)
        XCTAssertEqual(spot["x"] as? Double ?? 0, 580, accuracy: 0.001)
        XCTAssertEqual(spot["y"] as? Double ?? 0, 480, accuracy: 0.001)
        XCTAssertNil(spot["label"])
        XCTAssertEqual(spot["action"] as? String, "click")
        XCTAssertThrowsError(try LiveGrid.spot(step.merging(["row": 6]) { $1 }))
        XCTAssertThrowsError(try LiveGrid.spot(["action": "click", "grid": ["rows": 5], "row": 1, "column": 1]))
        XCTAssertEqual(try LiveGrid.spot(["action": "click", "x": 5, "y": 6])["x"] as? Int, 5)
    }

    // MARK: Addresses

    func testASpokenAddressIsWrittenOut() {
        XCTAssertEqual(LiveSpokenAddress.written("cloud bet nine dot com"), "cloudbetnine.com")
        XCTAssertEqual(LiveSpokenAddress.written("my dash shop dot co dot in slash offers"), "my-shop.co.in/offers")
        XCTAssertNil(LiveSpokenAddress.written("cheap flights to Delhi"))
        XCTAssertNil(LiveSpokenAddress.written("example.com"))
        XCTAssertNil(LiveSpokenAddress.written("dot com"))
        XCTAssertEqual(LiveSpokenAddress.spellings("cloudbetnine.com"), ["cloudbet9.com"])
        XCTAssertEqual(LiveSpokenAddress.spellings("www.studio54.com").first, "www.studio5four.com")
        XCTAssertEqual(LiveSpokenAddress.spellings("apple.com"), [])
        XCTAssertEqual(LiveSpokenAddress.moved(URL(string: "https://a9.com/x?y=1")!, to: "anine.com")?.absoluteString, "https://anine.com/x?y=1")
    }
}
#endif

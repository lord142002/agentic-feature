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

    // MARK: Places on the picture

    func testAControlsPlaceIsItsMiddleOnTheWindowsPicture() {
        let window = CGRect(x: 100, y: 50, width: 1_000, height: 500)
        let spots = LiveSpots.make([("c1", CGPoint(x: 600, y: 175)), ("c2", CGPoint(x: 100, y: 550)), ("c3", CGPoint(x: 90, y: 60)),
                                    ("c4", CGPoint(x: 600, y: 4_000)), ("c5", nil)], in: window)
        XCTAssertEqual(spots, ["c1": "500,250", "c2": "0,1000"], "scrolled away, or behind the window's edge: none")
        XCTAssertTrue(LiveSpots.make([("c1", .zero)], in: .zero).isEmpty)
    }

    func testAListSaysWhereEachControlIs() {
        let spots = ["c1": "10,20", "c12": "500,250", "n1": "1,1"]
        var response: [String: Any] = ["ok": "Clicked", "controls": "c1 button \"Save\" on\nc12 text \"c1 of 3\"\nc2 link \"Home\"\n(+4 more: call get_screen for all)",
                                       "appeared": "c12 button \"OK\"", "gone": "c1,c9", "app": "c1"]
        LiveSpots.add(spots, to: &response)
        XCTAssertEqual(response["controls"] as? String,
                       "c1 button \"Save\" on @10,20\nc12 text \"c1 of 3\" @500,250\nc2 link \"Home\"\n(+4 more: call get_screen for all)")
        XCTAssertEqual(response["appeared"] as? String, "c12 button \"OK\" @500,250")
        XCTAssertEqual(response["gone"] as? String, "c1,c9")
        XCTAssertEqual(response["app"] as? String, "c1")
        XCTAssertTrue(LiveSpots.hasList(response))
        XCTAssertFalse(LiveSpots.hasList(["appeared": "c1 button"]))
        XCTAssertEqual(LiveSpots.line(["c12": "5,6", "c9": "3,4"]), "On it now: c9 @3,4, c12 @5,6")
        XCTAssertNil(LiveSpots.line([:]))
    }

    func testOnlyThePartOfAPageInItsWindowIsSeen() {
        // Safari: the page's whole length, scrolled by 1,800.
        let page = CGRect(x: 0, y: -1_720, width: 1_280, height: 5_000), scroll = CGRect(x: 0, y: 80, width: 1_280, height: 720)
        let window = CGRect(x: 0, y: 0, width: 1_280, height: 800)
        XCTAssertEqual(LiveSpots.seen(of: page, within: [scroll, window]), scroll)
        XCTAssertEqual(LiveSpots.seen(of: page, within: [nil, window]), CGRect(x: 0, y: 0, width: 1_280, height: 800))
        // Nothing known, or nothing that makes sense: as the page says.
        XCTAssertEqual(LiveSpots.seen(of: page, within: [nil, .zero]), page)
        XCTAssertEqual(LiveSpots.seen(of: page, within: [CGRect(x: 5_000, y: 0, width: 10, height: 10)]), page)
    }

    // MARK: Buttons without a name

    func testAnIconIsKnownByWhatItIsCalledInTheCode() {
        for name in ["commonModal__close", "btn-close", "closeButton", "mfp-close", "icon_dismiss", "ModalCloseIcon"] {
            XCTAssertEqual(LiveIcons.name(from: ["css-1x2y", name]), "close", name)
        }
        XCTAssertEqual(LiveIcons.name(from: ["menu-item-delete"]), "delete")
        XCTAssertEqual(LiveIcons.name(from: ["header__search-icon"]), "search")
        XCTAssertEqual(LiveIcons.name(from: ["kebab"]), "more")
        for name in ["disclosure", "enclosed", "_NS:92", "css-1x2y", "backdrop", "", "displayed"] { XCTAssertNil(LiveIcons.name(from: [name]), name) }
        XCTAssertTrue(LiveIcons.isUnnamed("close (icon)") && LiveIcons.isUnnamed("(no name)") && !LiveIcons.isUnnamed("Close"))
        XCTAssertEqual(LiveIcons.shown("close (icon)"), "close")
        XCTAssertEqual(LiveIcons.shown("(no name)"), "a button")
        XCTAssertEqual(LiveIcons.shown("Save"), "Save")
    }

    func testAPictureInABoxInAButtonIsOneIcon() {
        var icons = LiveIconList<String>()
        let small = CGRect(x: 10, y: 10, width: 20, height: 20), large = CGRect(x: 5, y: 5, width: 40, height: 40)
        icons.add("picture", role: "AXImage", frame: small, since: 0)
        icons.add("button", role: "AXButton", frame: large, since: 0)
        icons.add("box", role: "AXGroup", frame: large, since: 0)
        XCTAssertEqual(icons.count, 1)
        let shown = icons.listed(besides: [], name: { _ in "" }, called: { $0 == "box" ? ["trash"] : [] }, takesClicks: { _ in false })
        XCTAssertEqual(shown.map(\.icon.key), ["button"])
        XCTAssertEqual(shown.map(\.title), ["delete (icon)"])
        // A box around two of them is none.
        icons.add("other", role: "AXImage", frame: small, since: 1)
        icons.add("both", role: "AXGroup", frame: large, since: 0)
        XCTAssertEqual(icons.all.map(\.key), ["button", "other"])
    }

    func testOnlyIconsThatAreWorthItAreListed() {
        var icons = LiveIconList<Int>()
        for index in 0..<70 { icons.add(index, role: "AXGroup", frame: CGRect(x: index * 30, y: 0, width: 20, height: 20), since: index) }
        icons.add(70, role: "AXImage", frame: CGRect(x: 0, y: 100, width: 20, height: 20), since: 70)
        // The one on top (last on the page) is always asked about; a cross counts though it doesn't say that it takes clicks.
        let shown = icons.listed(besides: [], name: { _ in "" }, called: { $0 == 70 ? ["close"] : ["heart"] }, takesClicks: { $0 < 70 })
        XCTAssertEqual(shown.first?.title, "close (icon)")
        XCTAssertEqual(shown.count, LiveIcons.mostNamed)
        // What takes no click is an ornament; many without any name are a pattern; tiles are listed by their place.
        XCTAssertTrue(icons.listed(besides: [], name: { _ in "" }, called: { _ in ["heart"] }, takesClicks: { _ in false }).isEmpty)
        XCTAssertTrue(icons.listed(besides: [], name: { _ in "" }, called: { _ in [] }, takesClicks: { _ in true }).isEmpty)
        XCTAssertEqual(icons.listed(besides: [CGRect(x: 0, y: 0, width: 3_000, height: 50)], name: { _ in "" }, called: { _ in [] }, takesClicks: { _ in true }).map(\.title), ["(no name)"])
        // Named for screen readers: by that name.
        XCTAssertEqual(icons.listed(besides: [], name: { $0 == 70 ? "Close dialog" : "" }, called: { _ in [] }, takesClicks: { $0 == 70 }).map(\.title), ["Close dialog"])
    }

    func testTheSizeOfAnIcon() {
        XCTAssertTrue(LiveIcons.canBe(CGRect(x: 0, y: 0, width: 24, height: 24), role: "AXGroup"))
        XCTAssertFalse(LiveIcons.canBe(CGRect(x: 0, y: 0, width: 200, height: 40), role: "AXGroup"))
        XCTAssertTrue(LiveIcons.canBe(CGRect(x: 0, y: 0, width: 200, height: 40), role: "AXButton"))
        XCTAssertFalse(LiveIcons.canBe(CGRect(x: 0, y: 0, width: 4, height: 24), role: "AXButton"))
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

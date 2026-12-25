#if BIBBLES_DEVELOPER
import Foundation

// What Live checks for itself instead of taking a step's word for it: whether a window is really on the screen, where a
// nameless tile is in its grid, and which web address was meant. Kept free of AppKit so it can be tested on its own.

/// The windows on the screen, as the Mac's window server lists them (24 Dec: "the desktop is showing" was said while
/// Safari was still in front, and "Safari is open" while it had no window).
enum LiveWindows {
    /// Whose windows a person can see now, front to back. Tiny and see-through ones, and the ones above or below ordinary
    /// windows (the menu bar, the Dock, widgets), don't count.
    static func owners(_ list: [[String: Any]]) -> [Int32] {
        var owners: [Int32] = []
        for window in list {
            guard (window["kCGWindowLayer"] as? NSNumber)?.intValue == 0,
                  let owner = (window["kCGWindowOwnerPID"] as? NSNumber)?.int32Value, !owners.contains(owner),
                  (window["kCGWindowAlpha"] as? NSNumber)?.doubleValue ?? 1 > 0.05,
                  let bounds = window["kCGWindowBounds"] as? [String: Any],
                  let width = (bounds["Width"] as? NSNumber)?.doubleValue, let height = (bounds["Height"] as? NSNumber)?.doubleValue,
                  width >= 100, height >= 60 else { continue }
            owners.append(owner)
        }
        return owners
    }

    /// Asked for like an app, but a view of the whole Mac: it never is the app in front (opening Mission Control waited
    /// 25 s for that).
    static func view(named name: String) -> LiveDesktop? {
        var name = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for end in [".app", " app"] where name.hasSuffix(end) { name = String(name.dropLast(end.count)) }
        switch name {
        case "mission control": return .missionControl
        case "launchpad", "apps": return .apps
        case "desktop", "the desktop", "home screen", "homescreen": return .desktop
        default: return nil
        }
    }

    /// An app that lives in the menu bar or works unseen, from its Info.plist: it may never have a window in front.
    static func isHelper(_ info: [String: Any]?) -> Bool {
        ["LSUIElement", "LSBackgroundOnly"].contains { key in
            switch info?[key] {
            case let value as String: return ["1", "yes", "true"].contains(value.lowercased())
            case let value as NSNumber: return value.boolValue
            default: return false
            }
        }
    }
}

/// An app's name as speech recognition heard it, against the apps on this Mac.
enum LiveAppNames {
    /// In Latin letters, without accents: a name written in another script ("दाविंची") is compared by its sound.
    static func latin(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: { !$0.isASCII && $0.properties.isAlphabetic }) else { return name }
        return name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
    }

    /// `best`: the one app that is most likely meant, close to it and clearly closer than any other. `close`: the ones that sound like it.
    static func near(_ name: String, in apps: [String]) -> (best: String?, close: [String]) {
        let wanted = sound(name)
        guard wanted.count >= 4 else { return (nil, []) }
        var scored: [(name: String, far: Double)] = []
        for app in Set(apps) {
            let far = spoken(app).map { distance(wanted, $0) }.min() ?? 1
            if far <= 0.4 { scored.append((app, far)) }
        }
        scored.sort { ($0.far, $0.name) < ($1.far, $1.name) }
        let close = scored.prefix(3).map(\.name)
        guard let first = scored.first, first.far <= (wanted.count >= 8 ? 0.25 : 0.2),
              scored.count < 2 || scored[1].far - first.far >= 0.15 else { return (nil, close) }
        return (first.name, close)
    }

    /// How people say it: in full, its first words, or one longer word of it.
    private static func spoken(_ app: String) -> [[Character]] {
        let words = app.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return [] }
        let starts = (1...words.count).map { sound(words[..<$0].joined()) }
        return (starts + words.map(sound)).filter { $0.count >= 4 }
    }

    /// Letters that are heard alike become one.
    private static func sound(_ name: String) -> [Character] {
        var text = name.lowercased()
        for (heard, letter) in [("ph", "f"), ("ck", "k"), ("ch", "c"), ("sh", "s"), ("w", "v"), ("q", "k"), ("z", "s"), ("y", "i")] {
            text = text.replacingOccurrences(of: heard, with: letter)
        }
        var letters: [Character] = []
        for letter in text where letter.isLetter || letter.isNumber {
            if letters.last != letter { letters.append(letter) }
        }
        return letters
    }

    /// How many letters differ, as a part of the longer name: 0 the same, 1 nothing alike.
    private static func distance(_ a: [Character], _ b: [Character]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count {
                let change = corner + (a[i - 1] == b[j - 1] ? 0 : 1)
                corner = row[j]
                row[j] = min(change, min(row[j], row[j - 1]) + 1)
            }
        }
        return Double(row[b.count]) / Double(max(a.count, b.count))
    }
}

/// An attach step that is to choose a folder, not a file: which one.
enum LiveFolderStep {
    static func folder(_ step: [String: Any]) -> String? {
        guard (step["action"] as? String)?.lowercased() == "attach", (step["choose"] as? String)?.lowercased() == "folder" else { return nil }
        return [step["folder"], step["name"], step["path"]].compactMap { $0 as? String }.first { !$0.isEmpty }
    }
}

/// Tiles, boxes and pictures that stand in rows and columns and have no names (a game's board, a seat plan): people name
/// them by their place, so Bibbles does too.
enum LiveGrid {
    struct Place: Equatable {
        let row: Int, column: Int, rows: Int, columns: Int
        var words: String { "row \(row), column \(column) of \(rows)x\(columns)" }
    }

    static let fewest = 6
    /// More of them would crowd everything else out of the list: such a grid is clicked by its place on the picture.
    static let mostShown = 60

    static func canBeCell(_ frame: CGRect) -> Bool {
        (12...260).contains(frame.width) && (12...260).contains(frame.height) && (0.4...2.5).contains(frame.width / frame.height)
    }

    /// The place of each of the `shown` frames that stands in a grid, by its position in the list. `nameless`: those with
    /// nothing to call them by; a grid without one (a calendar) needs no places. `beyond`: things that are scrolled out of
    /// view, so the first row in view isn't taken for the first row.
    static func places(_ shown: [CGRect], nameless: Set<Int>, beyond: [CGRect] = []) -> [Int: Place] {
        guard nameless.count > 1 else { return [:] }
        let all = shown + beyond.prefix(300)
        var places: [Int: Place] = [:]
        var left = Set(all.indices.filter { canBeCell(all[$0]) })
        while let start = left.min() {
            left.remove(start)
            // Everything of its size that is next to it, or next to one that is.
            var group = [start], open = [start]
            while let one = open.popLast() {
                let near = left.filter { areNeighbours(all[one], all[$0]) }
                left.subtract(near)
                group += near
                open += near
            }
            let inView = group.filter { $0 < shown.count }
            guard group.count >= fewest, inView.contains(where: nameless.contains), inView.count <= mostShown else { continue }
            let rows = lines(group.map { all[$0].midY }, apart: all[start].height / 2)
            let columns = lines(group.map { all[$0].midX }, apart: all[start].width / 2)
            guard rows.count >= 2, columns.count >= 2, group.count * 10 >= rows.count * columns.count * 6 else { continue }
            var taken = Set<Int>()
            let found = group.map { index -> (Int, Place) in
                let row = nearest(all[index].midY, in: rows), column = nearest(all[index].midX, in: columns)
                taken.insert(row * 1_000 + column)
                return (index, Place(row: row + 1, column: column + 1, rows: rows.count, columns: columns.count))
            }
            // Two things in one place: it isn't a plain grid.
            guard taken.count == group.count else { continue }
            for (index, place) in found where index < shown.count { places[index] = place }
        }
        return places
    }

    private static func areNeighbours(_ a: CGRect, _ b: CGRect) -> Bool {
        guard abs(a.width - b.width) <= max(3, a.width * 0.12), abs(a.height - b.height) <= max(3, a.height * 0.12) else { return false }
        let across = abs(a.midX - b.midX) / a.width, down = abs(a.midY - b.midY) / a.height
        return (down < 0.3 && (0.8...1.9).contains(across)) || (across < 0.3 && (0.8...1.9).contains(down))
    }

    /// The middles of the rows (or columns).
    private static func lines(_ middles: [CGFloat], apart: CGFloat) -> [CGFloat] {
        var lines: [[CGFloat]] = []
        for middle in middles.sorted() {
            if let last = lines.last?.last, middle - last <= apart { lines[lines.count - 1].append(middle) } else { lines.append([middle]) }
        }
        return lines.map { $0.reduce(0, +) / CGFloat($0.count) }
    }

    private static func nearest(_ middle: CGFloat, in lines: [CGFloat]) -> Int {
        lines.indices.min { abs(lines[$0] - middle) < abs(lines[$1] - middle) } ?? 0
    }

    /// Rows or columns as the model gives them: how many there are, or the labels at the grid's edge in the order the picture
    /// shows them ("1 2 3 4", ["h","g","f"], "a-h").
    enum Lines: Equatable {
        case count(Int), labels([String])

        var count: Int { switch self { case .count(let count): return count; case .labels(let labels): return labels.count } }

        init?(_ value: Any?) {
            if let list = value as? [Any] {
                let labels = list.map { "\($0)".trimmingCharacters(in: .whitespaces) }
                guard !labels.isEmpty, !labels.contains("") else { return nil }
                self = .labels(labels)
                return
            }
            // "123" is three labels in one word: no picture shows that many rows apart.
            if let number = LiveGrid.number(value), (1...200).contains(number), number < 100 || !(value is String) {
                self = .count(Int(number))
                return
            }
            guard let text = value as? String else { return nil }
            let parts = text.split { $0.isWhitespace || $0 == "," || $0 == "|" }.map(String.init)
            if parts.count > 1 { self = .labels(parts); return }
            guard let labels = parts.first.flatMap(Self.range) else { return nil }
            self = .labels(labels)
        }

        /// "a-h", "8-1"; or the labels in one word, as they stand on a board's edge ("hgfedcba").
        private static func range(_ text: String) -> [String]? {
            let ends = text.split(whereSeparator: { "-–—:".contains($0) }).map(String.init)
            if ends.count == 2 {
                if let from = Int(ends[0]), let to = Int(ends[1]), abs(to - from) < 200 {
                    return stride(from: from, through: to, by: from <= to ? 1 : -1).map(String.init)
                }
                guard ends[0].count == 1, ends[1].count == 1, let from = ends[0].lowercased().unicodeScalars.first?.value,
                      let to = ends[1].lowercased().unicodeScalars.first?.value, abs(Int(to) - Int(from)) < 40 else { return nil }
                let labels = stride(from: Int(from), through: Int(to), by: from <= to ? 1 : -1).compactMap { UnicodeScalar(UInt32($0)).map { String(Character($0)) } }
                return labels.count > 1 ? labels : nil
            }
            let letters = text.map(String.init)
            return letters.count > 1 && (text.allSatisfy(\.isLetter) || text.allSatisfy(\.isNumber)) && Set(letters).count == letters.count ? letters : nil
        }

        /// Which one is meant, from 1. A label that is there is that one, also when it is a number ("row 5" of a board turned
        /// round is the one marked 5, not the fifth).
        func place(of value: Any?) -> Int? {
            if case .labels(let labels) = self {
                let wanted = LiveGrid.number(value).map { $0 == $0.rounded() ? "\(Int($0))" : "\($0)" }
                    ?? (value as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
                return labels.firstIndex { $0.caseInsensitiveCompare(wanted) == .orderedSame }.map { $0 + 1 }
            }
            return LiveGrid.number(value).flatMap { $0 >= 1 && $0 <= Double(count) ? Int($0) : nil }
        }

        func says(_ kind: String) -> String {
            switch self {
            case .count(let count): return "\(count) \(kind)s"
            case .labels(let labels): return "the \(kind)s " + labels.prefix(40).joined(separator: " ")
            }
        }
    }

    static func number(_ value: Any?) -> Double? {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    /// The names of Live's own tools and other plain words for a step, as do_steps has them.
    private static let names = ["press_keys": "key", "keys": "key", "send_keys": "key", "press_shortcut": "key", "drag_and_drop": "drag",
                                "drag_to": "drag", "dragdrop": "drag", "click_id": "click", "click_at": "click", "open_file_here": "attach",
                                "choose_file": "attach", "select_file": "attach", "wait_for": "wait"]

    /// A step in the words the steps are read in. A drag's two ends may be an id, a pair of numbers or a place of their own, in
    /// "from" and "to" (25 Dec: three tries for one drag). An end given by row and column is worked out in `spots`.
    static func plain(_ step: [String: Any]) -> [String: Any] {
        var step = step
        if let name = (step["action"] as? String)?.lowercased(), let known = names[name] { step["action"] = known }
        guard (step["action"] as? String)?.lowercased() == "drag" else { return step }
        for (ends, id, x, y) in [(["from", "start", "source"], "id", "x", "y"), (["to", "end", "destination", "target"], "to_id", "to_x", "to_y")] {
            if id == "id", let given = step.removeValue(forKey: "from_id") { step["id"] = given }
            if id == "id", let fromX = step["from_x"], let fromY = step["from_y"] { (step["x"], step["y"]) = (fromX, fromY) }
            for end in ends {
                guard let value = step[end] else { continue }
                if let text = value as? String {
                    let pair = text.split(separator: ",").compactMap { number(String($0)) }
                    if pair.count == 2 { (step[x], step[y]) = (pair[0], pair[1]) } else { step[id] = text.trimmingCharacters(in: .whitespaces) }
                } else if let pair = value as? [Any], pair.count == 2, let first = number(pair[0]), let second = number(pair[1]) {
                    (step[x], step[y]) = (first, second)
                } else if let place = value as? [String: Any] {
                    if place["row"] != nil {
                        step[end] = nil
                        step[id == "id" ? "from" : "to"] = place
                        continue
                    }
                    if let given = place["id"] { step[id] = given } else { (step[x], step[y]) = (place["x"], place["y"]) }
                } else { continue }
                step[end] = nil
            }
        }
        return step
    }

    /// A drag with an end given by its row and column: that end's middle.
    private static func drag(_ step: [String: Any]) throws -> [String: Any] {
        var step = step
        for (end, x, y) in [("from", "x", "y"), ("to", "to_x", "to_y")] {
            guard let place = step[end] as? [String: Any], let row = place["row"], let column = place["column"] else { continue }
            guard let grid = place["grid"] as? [String: Any] ?? step["grid"] as? [String: Any] else { throw incomplete }
            let tile = try cell(grid, row: row, column: column, nothing: "dragged")
            step[x] = Double(tile.midX)
            step[y] = Double(tile.midY)
            step[end] = nil
        }
        step["grid"] = nil
        return step
    }

    /// The steps with every click by its place in a grid turned into a spot. A step after one with a grid may give only its row and
    /// column: the same grid is meant.
    static func spots(_ steps: [[String: Any]]) throws -> [[String: Any]] {
        var last: [String: Any]?
        return try steps.map { step in
            var step = step
            if step["action"] as? String == "drag" { return try drag(step) }
            if let grid = step["grid"] as? [String: Any] ?? (step["rows"] != nil && step["to_x"] != nil ? step : nil) { last = grid } else if
                let last, step["row"] != nil, step["column"] != nil, step["id"] == nil, step["x"] == nil { step["grid"] = last }
            return try spot(step)
        }
    }

    /// A click by its place in a grid that is only seen in the picture: {"grid":{"x":…,"y":…,"to_x":…,"to_y":…,"rows":5,
    /// "columns":5},"row":4,"column":4}, or with the labels at its edges. The model gives the grid's edges and its lines; Bibbles
    /// works out the middle of the tile, which a model gets wrong (24 Dec; 25 Dec a chess square one off, twice). Any other step
    /// comes back as it is.
    static func spot(_ step: [String: Any]) throws -> [String: Any] {
        let grid = step["grid"] as? [String: Any] ?? step
        let isCell = step["row"] != nil && step["column"] != nil && step["action"] as? String == "click" && step["id"] == nil && step["x"] == nil
        guard step["grid"] != nil || isCell || (step["row"] != nil && step["rows"] != nil) else { return step }
        guard let givenRow = step["row"] ?? grid["row"], let givenColumn = step["column"] ?? grid["column"] else { throw incomplete }
        let tile = try cell(grid, row: givenRow, column: givenColumn, nothing: "clicked")
        var spot = step
        // A label would have Bibbles look for a control of that name instead.
        for key in ["grid", "rows", "columns", "row", "column", "to_x", "to_y", "label"] { spot[key] = nil }
        spot["x"] = Double(tile.midX)
        spot["y"] = Double(tile.midY)
        return spot
    }

    private static let incomplete = LiveStepProblem("For a grid give x, y, to_x, to_y (its outer edges, 0-1000 on the picture), rows, columns, row and column.")

    /// A tile of a grid, from the grid's outer edges and its lines. `nothing`: what wasn't done when there is no such tile.
    static func cell(_ grid: [String: Any], row givenRow: Any, column givenColumn: Any, nothing: String) throws -> CGRect {
        guard let x = number(grid["x"]), let y = number(grid["y"]), let toX = number(grid["to_x"]), let toY = number(grid["to_y"]),
              let rows = Lines(grid["rows"]), let columns = Lines(grid["columns"]),
              toX > x, toY > y, rows.count <= 200, columns.count <= 200 else { throw incomplete }
        guard let row = rows.place(of: givenRow), let column = columns.place(of: givenColumn) else {
            throw LiveStepProblem("There is no row \(givenRow), column \(givenColumn): this grid has \(rows.says("row")) and \(columns.says("column")). "
                                  + "Nothing was \(nothing): tell the user, and ask which one they mean.")
        }
        let width = (toX - x) / Double(columns.count), height = (toY - y) / Double(rows.count)
        return CGRect(x: x + width * Double(column - 1), y: y + height * Double(row - 1), width: width, height: height)
    }

    /// How a step says where it clicks, for the developer log.
    static func way(_ step: [String: Any]) -> String? {
        if step["grid"] != nil || step["row"] != nil { return "grid" }
        if ["from", "to"].contains(where: { (step[$0] as? [String: Any])?["row"] != nil }) { return "grid" }
        if step["id"] != nil { return "id" }
        guard step["x"] != nil else { return nil }
        return (step["label"] as? String)?.isEmpty == false ? "xyName" : "xy"
    }
}

/// What Bibbles writes on the window's picture for the worker: the ids of buttons on the buttons themselves (the user's idea,
/// 25 Dec), and where its last clicks by place landed, so one that missed is seen and put right.
struct LivePictureMarks: Equatable {
    struct Tag: Equatable {
        let id: String
        /// The button on the picture, from 0 to 1, from the top left.
        let frame: CGRect
    }

    var tags: [Tag] = []
    /// From 0 to 1, from the top left, in the order they were made.
    var clicks: [CGPoint] = []
    /// The middles of all listed controls, which no number may cover.
    var middles: [CGPoint] = []
    /// The buttons near the numbered ones that get no number: one written on them would be taken for theirs.
    var others: [CGRect] = []

    static let most = 45
    /// With so few controls, each one gets its number.
    static let few = 30

    /// Which of the listed ones get their number: first those that a name alone doesn't tell apart (a picture without a name, a
    /// tile, the same name twice), and the others only where they are few: numbers all over a page would hide it.
    static func numbered(_ items: [(id: String, title: String, role: String)]) -> [String] {
        let items = items.filter { $0.role != "AXStaticText" }
        var times: [String: Int] = [:]
        for item in items { times[item.title.lowercased(), default: 0] += 1 }
        let unclear = items.filter { LiveIcons.isUnnamed($0.title) || $0.title.isEmpty || $0.title.contains(", column ") || times[$0.title.lowercased(), default: 0] > 1 }
        let ids = Set(unclear.map(\.id))
        let rest = items.count <= few ? items.filter { !ids.contains($0.id) } : []
        return (unclear + rest).prefix(most).map(\.id)
    }

    /// The clicks as rings to draw: those on the same spot share one.
    static func rings(_ clicks: [CGPoint], in picture: CGSize) -> [(middle: CGPoint, name: String)] {
        var rings: [(middle: CGPoint, name: String)] = []
        for (index, click) in clicks.suffix(6).enumerated() where (0...1).contains(click.x) && (0...1).contains(click.y) {
            let middle = CGPoint(x: click.x * picture.width, y: click.y * picture.height)
            if let same = rings.firstIndex(where: { hypot($0.middle.x - middle.x, $0.middle.y - middle.y) < 8 }) { rings[same].name += ",\(index + 1)" }
            else { rings.append((middle, "\(index + 1)")) }
        }
        return rings
    }

    /// Where each number is written, in pixels from the top left: beside its button, or in its corner when it is a big one; never
    /// over another number, another button or its own middle. One that finds no room is left out: the list still has it.
    func places(in picture: CGSize, size: (String) -> CGSize) -> [(id: String, box: CGRect)] {
        let whole = CGRect(origin: .zero, size: picture)
        func pixels(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX * picture.width, y: frame.minY * picture.height, width: frame.width * picture.width, height: frame.height * picture.height)
        }
        let frames = tags.map { pixels($0.frame) } + others.map(pixels)
        let centers = middles.map { CGPoint(x: $0.x * picture.width, y: $0.y * picture.height) }
        var taken: [(id: String, box: CGRect)] = []
        for (index, tag) in tags.enumerated() {
            let own = frames[index], size = size(tag.id)
            guard whole.intersects(own) else { continue }
            let beside = [CGPoint(x: own.minX, y: own.minY - size.height), CGPoint(x: own.minX, y: own.maxY),
                          CGPoint(x: own.minX - size.width, y: own.midY - size.height / 2),
                          CGPoint(x: own.maxX, y: own.midY - size.height / 2)].map { CGRect(origin: $0, size: size) }
            let corner = own.width >= size.width * 2 && own.height >= size.height * 2 ? [CGRect(origin: own.origin, size: size)] : []
            // A row or a card around it is no other button.
            let near = frames.enumerated().filter { $0.offset != index && !$0.element.contains(CGPoint(x: own.midX, y: own.midY)) }.map(\.element)
            let free = (corner + beside).first { box in
                whole.contains(box) && !taken.contains { $0.box.intersects(box) } && !centers.contains(where: box.contains)
                    && !near.contains { $0.intersects(box.insetBy(dx: 1, dy: 1)) }
            }
            if let free { taken.append((tag.id, free)) }
        }
        return taken
    }
}

/// The things of a tile's size met while a window or page is read, and what they are called by their place.
struct LiveTiles<Key> {
    static var roles: Set<String> { ["AXButton", "AXLink", "AXCell", "AXImage", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXGroup"] }

    struct Tile { let key: Key, role: String, words: String, frame: CGRect }

    private var frames: [CGRect] = []
    private var tiles: [(listed: Int?, key: Key?, role: String)] = []
    private var without: Set<Int> = []
    private var outside: [CGRect] = []

    /// One with a name, at `listed` in the list.
    mutating func named(_ listed: Int, _ frame: CGRect) {
        guard LiveGrid.canBeCell(frame) else { return }
        frames.append(frame)
        tiles.append((listed, nil, ""))
    }

    /// One without a name. `enabled`: it can be clicked, and nothing in it names it; else it only counts for the places.
    mutating func nameless(_ key: Key, role: String, _ frame: CGRect, enabled: Bool) {
        guard LiveGrid.canBeCell(frame) else { return }
        if enabled { without.insert(frames.count) }
        frames.append(frame)
        tiles.append((nil, key, role))
    }

    /// Something that is scrolled out of view.
    mutating func beyond(_ frame: CGRect) {
        if outside.count < 300, LiveGrid.canBeCell(frame) { outside.append(frame) }
    }

    func places() -> (named: [(Int, String)], nameless: [Tile]) {
        let places = LiveGrid.places(frames, nameless: without, beyond: outside).sorted { $0.key < $1.key }
        return (places.compactMap { index, place in tiles[index].listed.map { ($0, place.words) } },
                places.compactMap { index, place in
                    guard without.contains(index), let key = tiles[index].key else { return nil }
                    return Tile(key: key, role: tiles[index].role, words: place.words, frame: frames[index])
                })
    }
}

/// Small buttons that say no name (the cross of a pop-up, a heart, three dots): apps and pages leave them unnamed, but what
/// the developer called them is often there ("modal__close", "btn-close", "closeButton").
enum LiveIcons {
    static let mark = " (icon)", noName = "(no name)"
    static let real: Set<String> = ["AXButton", "AXLink", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXSwitch"]
    static let roles = real.union(["AXImage", "AXGroup"])
    /// More unnamed ones than this are a pattern (a board, a map): listing them would only crowd the others out.
    static let mostUnnamed = 12, mostNamed = 24

    /// What they are → the words developers use for it. The first that fits counts: "menu-item-delete" deletes.
    private static let kinds: [(name: String, words: Set<String>)] = [
        ("close", ["close", "dismiss", "cross"]), ("delete", ["delete", "trash", "remove", "bin"]), ("send", ["send"]),
        ("search", ["search", "magnifier", "magnify"]), ("edit", ["edit", "pencil"]), ("share", ["share"]), ("download", ["download"]),
        ("upload", ["upload"]), ("attach", ["attach", "attachment", "paperclip"]), ("copy", ["copy"]), ("cart", ["cart", "basket"]),
        ("favorite", ["favorite", "favourite", "wishlist", "heart", "bookmark"]), ("settings", ["settings", "gear", "cog"]),
        ("refresh", ["refresh", "reload"]), ("microphone", ["mic", "microphone"]), ("sound", ["mute", "unmute", "volume", "sound"]),
        ("play", ["play"]), ("pause", ["pause"]), ("full screen", ["fullscreen"]), ("notifications", ["notification", "notifications", "bell"]),
        ("profile", ["profile", "avatar", "account"]), ("filter", ["filter", "filters"]), ("calendar", ["calendar", "datepicker"]),
        ("help", ["help", "info", "tooltip"]), ("back", ["back", "prev", "previous"]), ("next", ["next", "forward"]),
        ("plus", ["plus", "increment", "increase"]), ("minus", ["minus", "decrement", "decrease"]), ("more", ["more", "kebab", "ellipsis", "overflow"]),
        ("menu", ["menu", "hamburger", "burger"])
    ]

    static func canBe(_ frame: CGRect, role: String) -> Bool {
        guard frame.width >= 8, frame.height >= 8 else { return false }
        if real.contains(role) { return frame.width <= 260 && frame.height <= 120 }
        return frame.width <= 72 && frame.height <= 72 && (0.4...2.5).contains(frame.width / frame.height)
    }

    /// From its class names and identifiers: whole words only, so "disclosure" is not a close button.
    static func name(from names: [String]) -> String? {
        let words = Set(names.flatMap(words))
        return kinds.first { !$0.words.isDisjoint(with: words) }?.name
    }

    static func isUnnamed(_ title: String) -> Bool { title == noName || title.hasSuffix(mark) }

    /// For the notch.
    static func shown(_ title: String) -> String {
        title == noName ? "a button" : title.hasSuffix(mark) ? String(title.dropLast(mark.count)) : title
    }

    /// "commonModal__close" → common, modal, close.
    private static func words(_ name: String) -> [String] {
        var words: [String] = [], word = "", wasLower = false
        for character in name {
            guard character.isLetter else { words.append(word); word = ""; wasLower = false; continue }
            if character.isUppercase, wasLower { words.append(word); word = "" }
            wasLower = character.isLowercase
            word.append(contentsOf: character.lowercased())
        }
        return (words + [word]).filter { !$0.isEmpty }
    }
}

/// The small nameless things met while a window or page is read.
struct LiveIconList<Key> {
    struct Icon { let key: Key, role: String, frame: CGRect, parts: [Key] }

    /// Asking about more would take too long.
    static var most: Int { 60 }

    private(set) var all: [Icon] = []
    var count: Int { all.count }

    /// After everything inside it was read, with nothing named found there. `since`: how many there were before. A picture in
    /// a box in a button is one icon, known by what all of them are called; the real button is the one to click.
    mutating func add(_ key: Key, role: String, frame: CGRect, since: Int) {
        let inside = all.count - since
        guard inside <= 1 else { return }
        guard inside == 1 else { return all.append(Icon(key: key, role: role, frame: frame, parts: [key])) }
        let inner = all.removeLast()
        let keeps = LiveIcons.real.contains(inner.role) && !LiveIcons.real.contains(role)
        all.append(Icon(key: keeps ? inner.key : key, role: keeps ? inner.role : role, frame: keeps ? inner.frame : frame, parts: [key] + inner.parts))
    }

    /// Those worth listing, with what to call them. What comes last on a page lies on top (a pop-up), so it is asked first.
    /// `tiles`: already listed by their place. `name`: what a thing says of itself; `called`: its names in the code;
    /// `takesClicks`: asked only of what isn't a button by its kind.
    func listed(besides tiles: [CGRect], name: (Key) -> String, called: (Key) -> [String], takesClicks: (Key) -> Bool) -> [(icon: Icon, title: String)] {
        var named: [(Icon, String)] = [], unnamed: [(Icon, String)] = []
        let icons = all.reversed().filter { icon in !tiles.contains { $0.contains(CGPoint(x: icon.frame.midX, y: icon.frame.midY)) } }
        for icon in icons.prefix(Self.most) where named.count < LiveIcons.mostNamed {
            let isReal = LiveIcons.real.contains(icon.role)
            // A real button was asked for its name already.
            let own = isReal ? nil : icon.parts.lazy.map(name).first { !$0.isEmpty }
            let hint = own == nil ? LiveIcons.name(from: icon.parts.flatMap(called)) : nil
            // Pages can take a click far above the thing clicked, and don't say so; a cross is one all the same.
            guard isReal || hint == "close" || icon.parts.contains(where: takesClicks) else { continue }
            if let title = own ?? hint.map({ $0 + LiveIcons.mark }) { named.append((icon, title)) } else { unnamed.append((icon, LiveIcons.noName)) }
        }
        return named + (unnamed.count > LiveIcons.mostUnnamed ? [] : unnamed)
    }
}

/// Where the listed controls are on the window's picture, x,y from 0 to 1000: `c12 button "Delete" @512,300`. It tells two of the
/// same name apart, and ties the list to the picture.
enum LiveSpots {
    /// The parts of a result that list controls.
    private static let lists = ["controls", "screen", "appeared", "changed"]
    static let most = 80

    /// Each control's id → its middle, from global points (top-left origin). Those outside the window have none.
    /// `unit`: how the worker counts on the picture.
    static func make(_ middles: [(id: String, middle: CGPoint?)], in window: CGRect, unit: LivePictureUnit = .thousandths) -> [String: String] {
        guard window.width > 0, window.height > 0 else { return [:] }
        let whole = unit.whole(window.size)
        var spots: [String: String] = [:]
        for (id, middle) in middles {
            guard let middle else { continue }
            let x = (middle.x - window.minX) / window.width * whole.width, y = (middle.y - window.minY) / window.height * whole.height
            guard (0...whole.width).contains(x), (0...whole.height).contains(y) else { continue }
            spots[id] = "\(Int(x.rounded())),\(Int(y.rounded()))"
        }
        return spots
    }

    /// The part of a page that is seen. Safari gives a page's whole length, and what clips it in `outer` (its scroll area, the
    /// window): without them the list would stay the top of the page however far one scrolls.
    static func seen(of page: CGRect, within outer: [CGRect?]) -> CGRect {
        let seen = outer.compactMap { $0 }.filter { $0.width > 0 && $0.height > 0 }.reduce(page) { $0.intersection($1) }
        return seen.isNull || seen.width < 1 || seen.height < 1 ? page : seen
    }

    static func add(_ spots: [String: String], to response: inout [String: Any]) {
        guard !spots.isEmpty else { return }
        for key in lists {
            guard let list = response[key] as? String else { continue }
            response[key] = list.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                spots[String(line.prefix { $0 != " " })].map { line + " @" + $0 } ?? String(line)
            }.joined(separator: "\n")
        }
    }

    static func hasList(_ response: [String: Any]) -> Bool { response["controls"] != nil || response["screen"] != nil }

    /// For a picture that comes without a list: the controls it knows may have moved since they were listed. nil: none are known.
    static func line(_ spots: [String: String]) -> String? {
        guard !spots.isEmpty else { return nil }
        let sorted = spots.sorted { $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count < $1.key.count }
        return "On it now: " + sorted.prefix(most).map { "\($0.key) @\($0.value)" }.joined(separator: ", ")
    }
}

/// Web addresses as people say them.
enum LiveSpokenAddress {
    private static let marks = ["dot": ".", "डॉट": ".", "डाट": ".", "punto": ".", "ponto": ".", "punkt": ".",
                                "slash": "/", "स्लैश": "/", "dash": "-", "hyphen": "-", "minus": "-"]
    private static let numbers = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
                                  "seven": "7", "eight": "8", "nine": "9", "ten": "10"]

    /// "cloud bet nine dot com" → "cloudbetnine.com". nil: no address is spelled out in it.
    static func written(_ raw: String) -> String? {
        let words = raw.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1, words.contains(where: { marks[$0] == "." }) else { return nil }
        let text = words.map { marks[$0] ?? $0 }.joined()
        let host = text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
              (parts.last?.count ?? 0) >= 2 else { return nil }
        return text
    }

    /// How else a host may be spelled, for one that doesn't exist: speech gives "nine" where the address has "9", or the
    /// other way round, or a dash.
    static func spellings(_ host: String) -> [String] {
        var parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 1 else { return [] }
        let place = parts.first == "www" && parts.count > 2 ? 1 : 0
        let name = parts[place]
        var names: [String] = []
        for (word, digit) in numbers.sorted(by: { $0.key < $1.key }) {
            if name.hasSuffix(word), name.count > word.count { names.append(String(name.dropLast(word.count)) + digit) }
            if name.hasPrefix(word), name.count > word.count { names.append(digit + String(name.dropFirst(word.count))) }
            if name.hasSuffix(digit), name.count > digit.count { names.append(String(name.dropLast(digit.count)) + word) }
            if name.hasPrefix(digit), name.count > digit.count { names.append(word + String(name.dropFirst(digit.count))) }
        }
        if name.contains("-") { names.append(name.replacingOccurrences(of: "-", with: "")) }
        var seen = Set([name])
        return names.filter { $0.count >= 3 && seen.insert($0).inserted }.prefix(4).map { other in
            parts[place] = other
            return parts.joined(separator: ".")
        }
    }

    /// The same page at another host.
    static func moved(_ url: URL, to host: String) -> URL? {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.host = host
        return parts?.url
    }
}
#endif

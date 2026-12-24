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

    /// A click by its place in a grid that is only seen in the picture: {"grid":{"x":…,"y":…,"to_x":…,"to_y":…,"rows":5,
    /// "columns":5},"row":4,"column":4}. The model gives the grid's edges and counts; Bibbles works out the middle of the tile,
    /// which a model gets wrong (24 Dec). Any other step comes back as it is.
    static func spot(_ step: [String: Any]) throws -> [String: Any] {
        func number(_ value: Any?) -> Double? {
            let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return number.flatMap { $0.isFinite ? $0 : nil }
        }
        let grid = step["grid"] as? [String: Any] ?? step
        guard step["grid"] != nil || (step["row"] != nil && step["rows"] != nil) else { return step }
        guard let x = number(grid["x"]), let y = number(grid["y"]), let toX = number(grid["to_x"]), let toY = number(grid["to_y"]),
              let rows = number(grid["rows"]).map({ Int($0) }), let columns = number(grid["columns"]).map({ Int($0) }),
              let row = number(step["row"] ?? grid["row"]).map({ Int($0) }), let column = number(step["column"] ?? grid["column"]).map({ Int($0) }),
              toX > x, toY > y, (1...200).contains(rows), (1...200).contains(columns) else {
            throw LiveStepProblem("For a grid give x, y, to_x, to_y (its outer edges, 0-1000 on the picture), rows, columns, row and column.")
        }
        guard (1...rows).contains(row), (1...columns).contains(column) else {
            throw LiveStepProblem("There is no row \(row), column \(column): this grid has \(rows) rows and \(columns) columns. "
                                  + "Nothing was clicked: tell the user, and ask which one they mean.")
        }
        var spot = step
        // A label would have Bibbles look for a control of that name instead.
        for key in ["grid", "rows", "columns", "row", "column", "to_x", "to_y", "label"] { spot[key] = nil }
        spot["x"] = x + (toX - x) * (Double(column) - 0.5) / Double(columns)
        spot["y"] = y + (toY - y) * (Double(row) - 0.5) / Double(rows)
        return spot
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

#if BIBBLES_DEVELOPER
import Foundation

/// Something Bibbles points out on the window for the user: a move on a board, the button to press, where a thing is. The worker
/// says which place it means as it does for a click (an id, a tile of a grid, x and y), and Bibbles works out where that is: an
/// arrow from tile to tile starts and ends exactly in them.
///
/// Kept free of AppKit so it can be tested on its own; `LiveDrawingOverlay.point` draws it.
struct LivePointer: Equatable {
    /// Where on the screen (global points, top-left origin). `isControl`: a button or text with words on it, which an arrow stops short
    /// of. A size of zero is a point.
    struct Place: Equatable {
        var frame: CGRect
        var isControl = false
        var middle: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
        var isPoint: Bool { frame.width < 1 && frame.height < 1 }
    }

    /// Where the arrow comes from; nil: no arrow, only the place itself is marked.
    var from: Place?
    var to: Place
    var isRound = false
    var label: String?
    var color: UInt32?

    static let shapes: Set<String> = ["arrow", "highlight", "callout", "rect", "rectangle", "circle", "ellipse", "oval"]
    private static let rounds: Set<String> = ["circle", "ellipse", "oval"]
    static let most = 12

    /// Whether a shape of draw's points something out; the others (a line, a path, a scene) are drawn as they are.
    static func isOne(_ item: [String: Any]) -> Bool {
        guard let shape = (item["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) else { return item["id"] != nil }
        guard shapes.contains(shape) else { return false }
        // A filled circle or box is part of a drawing.
        return item["fill"] == nil || shape == "arrow" || shape == "highlight" || shape == "callout"
    }

    /// Whether draw's shapes give places on the window's picture: neither only ids nor a scene of its own.
    static func useThePicture(_ raw: Any?) -> Bool {
        let items = (raw as? [String: Any]).map { [$0] } ?? LiveAgentSteps.list(raw) ?? []
        return items.contains { item in
            item["id"] == nil && (item["shape"] as? String)?.lowercased() != "scene" && !(item["to"] is String && (item["from"] == nil || item["from"] is String))
        }
    }

    /// The shapes with their places on the screen. Their numbers count from 0 to 1000 across `window`; `frame` gives a control's place
    /// by its id. Throws, in words for the worker, when a place isn't there: nothing is ever drawn at a guess.
    static func make(_ items: [[String: Any]], window: CGRect, frame: (String) throws -> CGRect) throws -> [LivePointer] {
        guard items.count <= most else { throw LiveStepProblem("Point out at most \(most) things at a time.") }
        guard window.width > 0, window.height > 0 else { throw LiveStepProblem("There is no window to draw on.") }
        var last: [String: Any]?
        func place(_ value: Any?, of item: [String: Any]) throws -> Place? {
            if let id = value as? String { return Place(frame: try frame(id), isControl: true) }
            if let point = LiveDrawing.pair(value), (value as? [String: Any])?["row"] == nil, (value as? [String: Any])?["w"] == nil, (value as? [String: Any])?["to_x"] == nil {
                return Place(frame: try onScreen(CGRect(origin: point, size: .zero)))
            }
            guard let object = value as? [String: Any] else { return nil }
            if let id = object["id"] as? String { return Place(frame: try frame(id), isControl: true) }
            if let row = object["row"], let column = object["column"] {
                // Given at one end of an arrow, or with the shape before, the grid is the same one.
                let ends = ["from", "to"].compactMap { (item[$0] as? [String: Any])?["grid"] as? [String: Any] }
                guard let grid = object["grid"] as? [String: Any] ?? item["grid"] as? [String: Any] ?? ends.first ?? last else {
                    throw LiveStepProblem("Give the grid too: its x, y, to_x, to_y, rows and columns.")
                }
                last = grid
                return Place(frame: try onScreen(LiveGrid.cell(grid, row: row, column: column, nothing: "drawn")))
            }
            guard let x = LiveDrawing.number(object["x"]) ?? LiveDrawing.number(object["cx"]), let y = LiveDrawing.number(object["y"]) ?? LiveDrawing.number(object["cy"]) else { return nil }
            if rounds.contains((object["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? "") {
                // The middle and the radius, which counts across the window.
                func radius(_ halves: [String], _ wholes: [String]) -> Double? {
                    for key in halves { if let half = LiveDrawing.number(object[key]) { return half } }
                    for key in wholes { if let whole = LiveDrawing.number(object[key]) { return whole / 2 } }
                    return nil
                }
                let across: Double = radius(["rx", "r", "radius"], ["w", "size"]) ?? 30
                let high: Double = radius(["ry"], ["h"]) ?? across
                let down = high * Double(window.width / window.height)
                return Place(frame: try onScreen(CGRect(x: x - across, y: y - down, width: 2 * across, height: 2 * down)))
            }
            let w = LiveDrawing.number(object["w"]) ?? LiveDrawing.number(object["to_x"]).map { $0 - x } ?? 0
            let h = LiveDrawing.number(object["h"]) ?? LiveDrawing.number(object["to_y"]).map { $0 - y } ?? 0
            guard w >= 0, h >= 0 else { throw LiveStepProblem("Give x and y of the top left corner, then w and h.") }
            return Place(frame: try onScreen(CGRect(x: x, y: y, width: w, height: h)))
        }
        func onScreen(_ box: CGRect) throws -> CGRect {
            let whole = CGRect(x: -10, y: -10, width: 1_020, height: 1_020)
            guard whole.contains(CGPoint(x: box.midX, y: box.midY)) else {
                throw LiveStepProblem("That place is outside the window's picture. Nothing was drawn: read it on the picture once more.")
            }
            return CGRect(x: window.minX + box.minX / 1_000 * window.width, y: window.minY + box.minY / 1_000 * window.height,
                          width: box.width / 1_000 * window.width, height: box.height / 1_000 * window.height)
        }
        return try items.map { item in
            let shape = (item["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? "highlight"
            let label = (item["label"] as? String ?? item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var pointer: LivePointer
            if shape == "arrow" {
                guard let to = try place(item["to"], of: item) ?? place(item, of: item) else {
                    throw LiveStepProblem("Give the arrow's \"to\", and \"from\" when it begins at something: {\"row\":\"4\",\"column\":\"e\"} with the grid, an id, or [x,y].")
                }
                var from = try place(item["from"], of: item)
                if let start = from, hypot(start.middle.x - to.middle.x, start.middle.y - to.middle.y) < 8 { from = nil }
                pointer = LivePointer(from: from ?? start(to, in: window), to: to)
            } else {
                guard var to = try place(item, of: item) else {
                    throw LiveStepProblem("Say what to mark: an id, a row and a column with their grid, or x, y, w and h.")
                }
                var isRound = rounds.contains(shape)
                // Only a point: a ring round it.
                if to.isPoint { to.frame = to.frame.insetBy(dx: -24, dy: -24); isRound = true }
                pointer = LivePointer(from: nil, to: to, isRound: isRound)
            }
            pointer.label = label.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
            pointer.color = item["color"] is String ? LiveDrawing.color(item["color"]) : nil
            return pointer
        }
    }

    /// Where an arrow that only points at something begins: beside it, on the side with the most room.
    static func start(_ to: Place, in window: CGRect) -> Place {
        let middle = to.middle
        let ways = [(-1.0, 0.0), (1, 0), (0, 1), (0, -1)].map { x, y -> (point: CGPoint, room: Double) in
            let far = 110 + Double(x == 0 ? to.frame.height : to.frame.width) / 2
            let room = x < 0 ? middle.x - window.minX : x > 0 ? window.maxX - middle.x : y > 0 ? window.maxY - middle.y : middle.y - window.minY
            return (CGPoint(x: Double(middle.x) + x * far, y: Double(middle.y) + y * far), Double(room) - far)
        }
        guard let best = ways.first(where: { $0.room > 40 }) ?? ways.max(by: { $0.room < $1.room }) else { return to }
        return Place(frame: CGRect(x: min(max(best.point.x, window.minX + 6), window.maxX - 6),
                                   y: min(max(best.point.y, window.minY + 6), window.maxY - 6), width: 0, height: 0))
    }

    // MARK: The arrow's shape

    struct Arrow: Equatable {
        let from: CGPoint, to: CGPoint
        /// The shaft at the head.
        let width: Double

        var length: Double { Double(hypot(to.x - from.x, to.y - from.y)) }

        /// Its outline when it has gone `grown` of its way (0 to 1): always seven points in the same order, so that one turns smoothly
        /// into the next and the head leads. Thin where it begins, as a brush draws.
        func outline(grown: Double = 1) -> [CGPoint] {
            let grown = min(1, max(0, grown)), whole = max(length, 1)
            let x = Double(to.x - from.x) / whole, y = Double(to.y - from.y) / whole
            let gone = whole * grown
            let size = min(1, 0.35 + grown)
            let head = min(width * 2.6 * size, gone * 0.6), half = head * 0.62
            let neck = gone - head, shaft = min(width / 2 * size, half * 0.6), tail = shaft * 0.45
            func at(_ along: Double, _ side: Double) -> CGPoint { CGPoint(x: Double(from.x) + x * along - y * side, y: Double(from.y) + y * along + x * side) }
            return [at(0, -tail), at(neck, -shaft), at(neck, -half), at(gone, 0), at(neck, half), at(neck, shaft), at(0, tail)]
        }
    }

    /// The arrow between the two places: between tiles from beside the middle of the first one to the middle of the other, to a button up to
    /// its edge, so that its words stay readable. nil: no arrow, or no room for one.
    var arrow: Arrow? {
        guard let from else { return nil }
        let a = from.middle, b = to.middle, far = Double(hypot(b.x - a.x, b.y - a.y))
        guard far > 8 else { return nil }
        let x = Double(b.x - a.x) / far, y = Double(b.y - a.y) / far
        /// How far it is from a place's middle to its edge, this way.
        func edge(_ frame: CGRect) -> Double {
            min(abs(x) > 0.0001 ? Double(frame.width) / 2 / abs(x) : .infinity, abs(y) > 0.0001 ? Double(frame.height) / 2 / abs(y) : .infinity)
        }
        func side(_ place: Place) -> Double? { place.isPoint ? nil : Double(min(place.frame.width, place.frame.height)) }
        // A chess arrow's shaft is about 15 % of a square, and it begins 20 % away from its middle.
        let tile = [from, to].compactMap { $0.isControl ? nil : side($0) }.min()
        let width = min(20, max(7, tile.map { $0 * 0.17 } ?? 10))
        var begin = from.isControl ? edge(from.frame) + 4 : (side(from) ?? 0) * 0.2
        var end = to.isControl ? edge(to.frame) + 5 : (side(to) ?? 0) * 0.06
        if far - begin - end < width * 3 { begin = 0; end = to.isControl ? min(end, far * 0.5) : 0 }
        guard far - begin - end > 6 else { return nil }
        return Arrow(from: CGPoint(x: Double(a.x) + x * begin, y: Double(a.y) + y * begin), to: CGPoint(x: Double(b.x) - x * end, y: Double(b.y) - y * end),
                     width: width)
    }

    /// The places an arrow runs over, which no label may cover.
    var covered: [CGRect] {
        var boxes = [to.frame] + (from.map { $0.isPoint ? [] : [$0.frame] } ?? [])
        if let arrow {
            for step in 0...12 {
                let share = Double(step) / 12
                boxes.append(CGRect(x: Double(arrow.from.x) + Double(arrow.to.x - arrow.from.x) * share - arrow.width, y: Double(arrow.from.y) + Double(arrow.to.y - arrow.from.y) * share - arrow.width,
                                    width: arrow.width * 2, height: arrow.width * 2))
            }
        }
        return boxes
    }

    // MARK: When what happens

    /// In seconds from the start of one: the first tile lights up, the arrow flies, and the other tile answers as it lands. Short enough
    /// that nobody waits for it.
    enum Time {
        static let mark = 0.22, arrowAfter = 0.12, arrow = 0.5, landsAfter = 0.52, label = 0.25, ripple = 0.8, gone = 0.2
        /// Between two things that are pointed out.
        static let next = 0.45
        /// A light runs along the arrow this many times, then it stands still.
        static let glints = 3, glintEvery = 2.2
        /// Material's emphasized curve: off at once, and in softly.
        static let curve: (Float, Float, Float, Float) = (0.2, 0, 0, 1)
    }
}
#endif

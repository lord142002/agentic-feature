#if BIBBLES_DEVELOPER
import Foundation

/// How the cascade's worker gives places on the window's picture. The tools count from 0 to 1000 across the window. Claude reads
/// places as pixels of the picture it sees, and does badly when it is asked for anything else (Anthropic's guide on coordinates;
/// 25 Dec: for e2-e4 on a chess board it gave the exact pixels, they were taken for thousandths, and g4 and g5 were clicked). So
/// Haiku, and Terra, are told pixels, and they are worked out here.
///
/// Kept free of AppKit so it can be tested on its own.
enum LivePictureUnit: Equatable {
    case thousandths, pixels

    static let longest = 1_280.0
    /// Claude makes a picture with more patches of 28 pixels than this smaller, and its pixels would no longer be these.
    static let mostPatches = 1_568.0

    /// The size of a window's picture: always the same for a window of that size, so the places in a list fit the picture that comes
    /// after it.
    static func size(of window: CGSize) -> CGSize {
        guard window.width >= 1, window.height >= 1, window.width.isFinite, window.height.isFinite else { return CGSize(width: 1, height: 1) }
        func scaled(_ scale: Double) -> CGSize {
            CGSize(width: max(1, (Double(window.width) * scale).rounded()), height: max(1, (Double(window.height) * scale).rounded()))
        }
        func patches(_ size: CGSize) -> Double { (Double(size.width) / 28).rounded(.up) * (Double(size.height) / 28).rounded(.up) }
        // A small window is shown twice as large at most, as a Retina screen has it.
        var scale = min(2, longest / Double(max(window.width, window.height)))
        while patches(scaled(scale)) > mostPatches { scale *= 0.99 }
        return scaled(scale)
    }

    /// How many units the window is wide and high.
    func whole(_ window: CGSize) -> CGSize { self == .pixels ? Self.size(of: window) : CGSize(width: 1_000, height: 1_000) }

    // MARK: What the worker gives → 0 to 1000

    /// The places of do_steps, or of a screenshot's part.
    func steps(_ steps: [[String: Any]], window: CGSize) throws -> [[String: Any]] {
        guard self == .pixels else { return steps }
        let size = Self.size(of: window)
        return try steps.map { try place($0, in: size) }
    }

    /// One place, and the places in it.
    private func place(_ object: [String: Any], in size: CGSize) throws -> [String: Any] {
        var object = object
        for (keys, length, side) in [(["x", "to_x"], Double(size.width), "wide"), (["y", "to_y"], Double(size.height), "high")] {
            for key in keys {
                guard let value = LiveGrid.number(object[key]) else { continue }
                guard value >= -0.02 * length, value <= 1.02 * length else {
                    throw LiveStepProblem("\(key) \(Int(value)) is outside the picture, which is \(Int(length)) pixels \(side). Nothing was done: "
                                          + "read the place on the picture once more.")
                }
                object[key] = value * 1_000 / length
            }
        }
        for key in ["to", "from", "grid"] {
            if let inner = object[key] as? [String: Any] { object[key] = try place(inner, in: size) }
        }
        for key in ["notes", "points"] {
            if let list = object[key] as? [[String: Any]] { object[key] = try list.map { try place($0, in: size) } }
        }
        return object
    }

    private static let round: Set<String> = ["circle", "dot", "arc", "ellipse", "oval", "polygon", "triangle", "square", "pentagon", "hexagon", "octagon", "star"]

    /// The shapes of a drawing over the window. A scene has a canvas of its own.
    func shapes(_ shapes: [[String: Any]], window: CGSize) -> [[String: Any]] {
        guard self == .pixels else { return shapes }
        let size = Self.size(of: window), across = 1_000 / Double(size.width), down = 1_000 / Double(size.height)
        func times(_ value: Any?, _ factor: Double) -> Any? { LiveGrid.number(value).map { $0 * factor } ?? value }
        func point(_ value: Any?) -> Any? {
            if let pair = value as? [Any], pair.count == 2 { return [times(pair[0], across) ?? pair[0], times(pair[1], down) ?? pair[1]] }
            guard var place = value as? [String: Any] else { return value }
            for key in ["x", "to_x", "w"] where place[key] != nil { place[key] = times(place[key], across) }
            for key in ["y", "to_y", "h"] where place[key] != nil { place[key] = times(place[key], down) }
            if place["grid"] != nil { place["grid"] = point(place["grid"]) }
            return place
        }
        return shapes.map { shape -> [String: Any] in
            let kind = (shape["shape"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            guard kind != "scene" else { return shape }
            var shape = shape
            let isRound = Self.round.contains(kind)
            // Radii count across the window, so that a circle stays round.
            for key in ["x", "cx", "to_x", "w", "width_units", "r", "radius", "rx", "ry"] + (isRound ? ["size", "h"] : []) where shape[key] != nil {
                shape[key] = times(shape[key], across)
            }
            for key in ["y", "cy", "to_y"] + (isRound ? [] : ["h", "height"]) where shape[key] != nil { shape[key] = times(shape[key], down) }
            for key in ["from", "to", "grid", "step"] where shape[key] != nil { shape[key] = point(shape[key]) }
            if let points = shape["points"] as? [Any] { shape["points"] = points.map { point($0) ?? $0 } }
            if let commands = shape["commands"] as? [[Any]] {
                shape["commands"] = commands.map { command in
                    command.enumerated().map { index, value in index == 0 ? value : times(value, index % 2 == 1 ? across : down) ?? value }
                }
            }
            if let item = shape["item"] as? [String: Any] { shape["item"] = self.shapes([item], window: window)[0] }
            return shape
        }
    }

    // MARK: How it is told

    /// Every phrase about places in the tools and the instructions, and what it is for pixels.
    static let phrases: [(thousandths: String, pixels: String)] = [
        ("x and y run from 0 to 1000 on it. The faint pink lines on it, numbered every 100 along",
         "x and y are its pixels, counted from its top left corner; its size comes with it. The faint pink lines on it, numbered every 100 pixels along"),
        ("\"x\":250,\"y\":200,\"to_x\":750,\"to_y\":900", "\"x\":320,\"y\":160,\"to_x\":880,\"to_y\":720"),
        ("x,y from 0 to 1000 on the window picture you see", "x,y in pixels of the window picture you see"),
        ("(0–1000 on the picture)", "(pixels of the window picture)"),
        ("in 0–1000 picture coordinates", "in pixels of the window picture"),
        ("0-1000 across the window picture you see", "in pixels across the window picture you see"),
        ("0-1000 down the window picture", "in pixels down the window picture"),
        ("the right edge, 0-1000.", "the right edge, in pixels."),
        ("the bottom edge, 0-1000.", "the bottom edge, in pixels.")
    ]
    /// The same in what a tool answers.
    private static let answers: [(thousandths: String, pixels: String)] = [
        ("0-1000 on the picture", "in pixels of the picture"), ("from 0 to 1000 on the window picture", "in pixels of the window picture"),
        ("are [x,y] from 0 to 1000", "are [x,y] in pixels of the window picture"), (", 0 to 1000.", ", in pixels of the window picture.")
    ]

    func worded(_ text: String) -> String {
        guard self == .pixels else { return text }
        return Self.phrases.reduce(text) { $0.replacingOccurrences(of: $1.thousandths, with: $1.pixels) }
    }

    func answered(_ text: String) -> String {
        guard self == .pixels else { return text }
        return Self.answers.reduce(text) { $0.replacingOccurrences(of: $1.thousandths, with: $1.pixels) }
    }

    /// The same tools, with every description in them in this unit.
    func worded(_ tools: [[String: Any]]) -> [[String: Any]] {
        guard self == .pixels else { return tools }
        func told(_ value: Any) -> Any {
            if let text = value as? String { return worded(text) }
            if let list = value as? [Any] { return list.map(told) }
            if let object = value as? [String: Any] { return object.mapValues(told) }
            return value
        }
        return tools.map { $0.mapValues(told) }
    }

    /// The size of the picture that comes with a message; nil: nothing to say about it.
    func sizeLine(_ jpeg: Data?) -> String? {
        guard self == .pixels, let jpeg, let size = Self.size(ofJPEG: jpeg) else { return nil }
        return "The picture is the window in front, \(size.width)x\(size.height) pixels."
    }

    /// What a JPEG says about its own size.
    static func size(ofJPEG data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data.prefix(200_000))
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var at = 2
        while at + 8 < bytes.count, bytes[at] == 0xFF {
            let kind = bytes[at + 1]
            if kind == 0xFF { at += 1; continue }
            // The start of a frame, of any kind (C4, C8 and CC are other tables).
            if (0xC0...0xCF).contains(kind), ![0xC4, 0xC8, 0xCC].contains(kind) {
                return (Int(bytes[at + 7]) << 8 | Int(bytes[at + 8]), Int(bytes[at + 5]) << 8 | Int(bytes[at + 6]))
            }
            at += 2 + (Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]))
        }
        return nil
    }
}

/// The window's last picture, on which the worker gives its places. A window that was resized since, or a page the user scrolled, has
/// everything somewhere else: then nothing is clicked or drawn at the old places, and the worker gets a new picture first.
struct LiveShownPicture: Equatable {
    let pid: Int32
    let size: CGSize
    let at: Date

    private static let begins = "Nothing was done: "

    /// Why its places aren't right any more; nil: they are.
    /// `touched`: the user's last click, scroll or key. `scrolled`: Bibbles' own last scroll, which matters where no list says the
    /// new places.
    func problem(window: CGSize, touched: Date, scrolled: Date?) -> String? {
        let why: String
        if abs(window.width - size.width) > 2 || abs(window.height - size.height) > 2 { why = "the window has another size" }
        else if touched > at { why = "the user clicked, typed or scrolled" }
        else if let scrolled, scrolled > at { why = "the page was scrolled" }
        else { return nil }
        return Self.begins + why + " since the last picture, so places on it are wrong now. Use the picture that follows."
    }

    private static let scrollKeys: Set<String> = ["page", "pageup", "pagedown", "page_up", "page_down", "home", "end", "space"]

    /// Whether a step of do_steps, or press_keys, moves what is in the window.
    static func scrolls(_ step: [String: Any]) -> Bool {
        if (step["action"] as? String)?.lowercased().contains("scroll") == true { return true }
        let keys = (step["keys"] ?? step["key"]) as? String ?? ""
        return !scrollKeys.isDisjoint(with: keys.lowercased().split { !$0.isLetter && $0 != "_" }.map(String.init))
    }

    /// Whether a result says so: the new picture comes with it.
    static func isOld(_ response: [String: Any]) -> Bool { (response["error"] as? String)?.hasPrefix(begins) == true }
}

/// Which tab a website opens in (the cascade). A browser's own way is a new tab for every address, also when the user has just opened
/// an empty one for it (25 Dec: "open it in this tab" left that tab empty and opened another).
enum LiveTab {
    enum Wish: Equatable { case this, new, any }

    static func wish(_ raw: Any?) -> Wish {
        let words = (raw as? String ?? "").lowercased()
        if words.contains("new") { return .new }
        return ["this", "same", "current", "front", "here"].contains(where: words.contains) ? .this : .any
    }

    /// Whether the tab in front is empty: its address field is, and what it shows is no page of the web (a start page, or nothing).
    /// `address`: what the field says; nil when there is none to read, and then the tab isn't taken for an empty one.
    static func isEmpty(address: String?, placeholder: String?, page: String?) -> Bool {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard address.isEmpty || address == placeholder?.trimmingCharacters(in: .whitespacesAndNewlines) || isStart(address) else { return false }
        guard let page, !page.isEmpty else { return true }
        return isStart(page)
    }

    /// A browser's own page for a new tab.
    private static func isStart(_ address: String) -> Bool {
        let address = address.lowercased()
        guard address.hasPrefix("http") || address.hasPrefix("file:") else {
            return ["about:", "chrome:", "edge:", "brave:", "opera:", "vivaldi:", "arc:", "favorites:", "bookmarks:", "topsites:", "safari-resource:",
                    "chrome-extension:", "moz-extension:", "safari-web-extension:"].contains(where: address.hasPrefix)
        }
        return address.contains("/newtab") || address.contains("//ntp.")
    }

    /// Whether the address field shows this address, as browsers shorten one ("https://", "www." and the last "/" may be missing).
    static func shows(_ shown: String, _ address: String) -> Bool { plain(shown) == plain(address) }

    private static func plain(_ address: String) -> String {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for start in ["https://", "http://", "www."] where text.hasPrefix(start) { text.removeFirst(start.count) }
        if text.hasSuffix("/") { text.removeLast() }
        return text.removingPercentEncoding ?? text
    }
}

/// Whether what is captured is the window, all of it and nothing else: only then a place on the picture is that place on the screen.
enum LiveFeedShape {
    /// The content of a frame has the window's own shape. A strip joined on above makes it taller, whatever unit it is told in.
    /// Not told at all: taken as right.
    static func fits(content: CGRect?, window: CGSize) -> Bool {
        guard let content, content.width > 0, content.height > 0, window.width > 0, window.height > 0 else { return true }
        let ratio = (content.width / content.height) / (window.width / window.height)
        return abs(ratio - 1) <= 0.03
    }

    static func isInside(_ window: CGRect, display: CGRect) -> Bool {
        display.insetBy(dx: -1, dy: -1).contains(window)
    }

    /// Full screen, also below a camera housing.
    static func fills(_ window: CGRect, display: CGRect) -> Bool {
        isInside(window, display: display) && window.width >= display.width - 1 && window.height >= display.height * 0.85
    }

    /// The bar with tabs or tools that an app in full screen keeps as a window of its own, over the top of the real one.
    static func isStrip(_ other: CGRect, of window: CGRect) -> Bool {
        window.insetBy(dx: -1, dy: -1).contains(other) && other.width >= window.width * 0.9 && other.height > 0
            && other.height <= window.height * 0.25 && other.minY <= window.minY + 40
    }
}

/// What a click by x and y landed on, against what it was meant for.
struct LiveLanding: Equatable {
    /// The name of what is there, and the label the step gave ("" for none).
    let name: String, meant: String
    /// What a text box without a name is called.
    static let box = "a text box"

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// It is what was meant: its name holds the label, or is a good part of it ("Buy" for "Buy now", not "Cart" for "Add to cart").
    static func isSame(_ name: String, _ meant: String) -> Bool {
        let there = words(name), wanted = words(meant)
        return holds(name, meant) || (there.count * 2 >= wanted.count && holds(meant, name))
    }

    static func holds(_ name: String, _ part: String) -> Bool {
        let whole = words(name).joined(separator: " "), part = words(part).joined(separator: " ")
        return !part.isEmpty && " \(whole) ".contains(" \(part) ")
    }

    /// Something else was hit: less than half of the words that were meant are there.
    var isElsewhere: Bool {
        let wanted = Set(Self.words(meant)), there = Set(Self.words(name))
        guard name != Self.box, !wanted.isEmpty, !there.isEmpty, !Self.isSame(name, meant) else { return false }
        return wanted.intersection(there).count * 2 < wanted.count
    }

    /// What the worker reads about clicks that weren't surely on what was meant. Nothing for the others.
    static func tell(_ landings: [LiveLanding], in response: inout [String: Any]) {
        let open = landings.filter { !isSame($0.name, $0.meant) }
        guard !open.isEmpty else { return }
        response["landed_on"] = open.map { "“\($0.name)”" }.joined(separator: ", ")
        let missed = open.filter(\.isElsewhere)
        guard !missed.isEmpty else { return }
        response["missed"] = "The click for " + missed.map { "“\($0.meant)”" }.joined(separator: ", ")
            + " landed on something else, as landed_on says. Look at the picture: unless it did what was asked, put it right now, by id."
    }

    /// A button that buys, sends or deletes, hit by a click that was meant for something else or didn't say for what. nil: click.
    static func refusal(name: String, meant: String, isFinal: (String) -> Bool) -> String? {
        guard !name.isEmpty, name.count <= 40, isFinal(name), !isSame(name, meant) else { return nil }
        return "At that spot is “\(name)”" + (meant.isEmpty ? "" : ", not “\(meant)”") + ". Nothing was clicked. If the user asked for exactly that button, "
            + "click it by its id; if not, click what they asked for by its id."
    }
}

/// Which of a long page's items are listed: buttons before plain text, but always some of the text.
enum LivePageCut {
    static let texts = 40

    static func kept(_ isText: [Bool], limit: Int) -> [Int] {
        guard isText.count > limit else { return Array(isText.indices) }
        let words = isText.indices.filter { isText[$0] }, others = isText.indices.filter { !isText[$0] }
        let room = max(limit - others.count, min(words.count, texts, limit))
        return (words.prefix(room) + others.prefix(limit - min(room, words.count))).sorted()
    }
}
#endif

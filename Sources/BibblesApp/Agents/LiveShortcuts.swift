#if BIBBLES_DEVELOPER
import Foundation

/// A command of the front app's menus that has a keyboard shortcut.
struct LiveShortcut: Equatable {
    /// The menu it is in, and its name: ["File", "New Tab"].
    let path: [String]
    /// As press_keys takes them: "cmd+t".
    let keys: String

    var title: String { path.last ?? "" }
}

/// The shortcuts an app itself shows in its menus. Pressing one takes a moment and can't miss, where a click first has to
/// find its button; and every app has its own, so MiniMax gets the real ones instead of guessing.
enum LiveShortcuts {
    /// The modifiers macOS gives with a menu item: command is meant unless the last says not.
    static let shift = 1, option = 2, control = 4, noCommand = 8

    /// Keys a menu shows as a picture (Menus.h numbers).
    static let glyphs: [Int: String] = [2: "tab", 4: "return", 9: "space", 11: "return", 23: "delete", 27: "escape", 98: "pageup",
                                        100: "left", 101: "right", 104: "up", 106: "down", 107: "pagedown"]
    /// Characters typed with shift.
    static let shifted: [String: String] = ["+": "=", "?": "/", "{": "[", "}": "]", ":": ";", "<": ",", ">": ".", "_": "-", "\"": "'",
                                            "|": "\\", "~": "`"]
    /// The same in every app: MiniMax knows them.
    static let usual: Set<String> = ["cmd+z", "shift+cmd+z", "cmd+x", "cmd+c", "cmd+v", "cmd+a", "cmd+h", "option+cmd+h", "cmd+m"]

    static let most = 70, mostCharacters = 2_400

    /// The shortcut in press_keys' words; nil: none, or one Bibbles can't or doesn't press.
    static func keys(character: String?, glyph: Int?, modifiers: Int?) -> String? {
        let modifiers = modifiers ?? 0
        // A bit past these is the globe key: not one Bibbles presses.
        guard (0..<16).contains(modifiers) else { return nil }
        var key = (character ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var withShift = modifiers & shift != 0
        if let plain = shifted[key] {
            key = plain
            withShift = true
        }
        if key.count != 1 || ScreenKeys.codes[key] == nil {
            guard let glyph, let named = glyphs[glyph] else { return nil }
            key = named
        }
        var parts: [String] = []
        if modifiers & control != 0 { parts.append("ctrl") }
        if modifiers & option != 0 { parts.append("option") }
        if withShift { parts.append("shift") }
        if modifiers & noCommand == 0 { parts.append("cmd") }
        let keys = (parts + [key]).joined(separator: "+")
        return ScreenKeys.parse(keys) == nil ? nil : keys
    }

    /// One short line for MiniMax: "New Tab cmd+t; Close Tab cmd+w".
    static func text(_ list: [LiveShortcut]) -> String {
        var seen = usual
        var parts: [String] = [], length = 0
        for item in list where parts.count < most && seen.insert(item.keys).inserted {
            let part = item.title.prefix(36) + " " + item.keys
            guard length + part.count + 2 <= mostCharacters else { break }
            parts.append(String(part))
            length += part.count + 2
        }
        return parts.joined(separator: "; ")
    }

    /// The command these keys run, however they are written ("shift+cmd+d", "⌘⇧D").
    static func command(_ keys: String, in list: [LiveShortcut]) -> LiveShortcut? {
        guard let wanted = ScreenKeys.parse(keys) else { return nil }
        return list.first { item in ScreenKeys.parse(item.keys).map { $0.code == wanted.code && $0.flags == wanted.flags } ?? false }
    }
}
#endif

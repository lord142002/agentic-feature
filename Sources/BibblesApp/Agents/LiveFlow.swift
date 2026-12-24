#if BIBBLES_DEVELOPER
import Foundation

// Live mode's bookkeeping, kept free of AppKit so it can be tested on its own.

/// One spoken task, from the user's first words to the model's final reply:
/// model turns, actions, time to the first action, time per step.
struct LiveTaskMetrics {
    private(set) var spokeAt: Date?
    private(set) var firstActionAt: Date?
    private(set) var modelTurns = 0
    private(set) var actions = 0
    private(set) var reads = 0
    private(set) var stepMilliseconds: [Int] = []

    var isEmpty: Bool { spokeAt == nil && modelTurns == 0 && actions == 0 && reads == 0 }

    /// The user's voice: the first time in a task starts its clock.
    mutating func heard(at time: Date) {
        if spokeAt == nil { spokeAt = time }
    }

    /// One model response (a tool-call round or the final reply).
    mutating func modelTurn() { modelTurns += 1 }

    /// A tool ran. get_screen is a read, not an action; a batch counts each of its steps.
    mutating func tool(_ name: String, started: Date, milliseconds: Int, steps: Int = 1) {
        if name == "get_screen" {
            reads += 1
        } else {
            actions += max(1, steps)
            if firstActionAt == nil { firstActionAt = started }
        }
        stepMilliseconds.append(max(0, milliseconds))
    }

    /// "3 turns · 2 actions · 1.5 turns/action · first action 1840 ms · steps 420/380 ms · total 5200 ms".
    func summary(now: Date) -> String {
        var parts = ["\(modelTurns) turns", "\(actions) actions"]
        if reads > 0 { parts.append("\(reads) reads") }
        if actions > 0 {
            parts.append(String(format: "%.1f turns/action", Double(modelTurns) / Double(actions)))
        }
        if let spokeAt, let firstActionAt {
            parts.append("first action \(Self.ms(firstActionAt.timeIntervalSince(spokeAt))) ms")
        }
        if !stepMilliseconds.isEmpty {
            parts.append("steps " + stepMilliseconds.prefix(12).map(String.init).joined(separator: "/") + " ms")
        }
        if let spokeAt { parts.append("total \(Self.ms(now.timeIntervalSince(spokeAt))) ms") }
        return parts.joined(separator: " · ")
    }

    /// For the diagnostics log: numbers only.
    func fields(now: Date) -> [String: Any] {
        var fields: [String: Any] = ["turns": modelTurns, "actions": actions, "reads": reads,
                                     "steps": stepMilliseconds.map(String.init).joined(separator: "/")]
        if let spokeAt {
            fields["totalMs"] = Self.ms(now.timeIntervalSince(spokeAt))
            if let firstActionAt { fields["firstActionMs"] = Self.ms(firstActionAt.timeIntervalSince(spokeAt)) }
        }
        return fields
    }

    private static func ms(_ seconds: TimeInterval) -> Int { max(0, Int((seconds * 1000).rounded())) }
}

/// Ids for the front app's controls ("c7") that stay the same while the element exists.
/// A new element always gets a fresh id, so an id the model saw earlier never clicks
/// something else: it either finds the same element or nothing.
struct LiveControlIDs<Key: Hashable> {
    private var ids: [Key: String] = [:]
    private var keys: [String: Key] = [:]
    private var next = 1

    /// The id of each key in `current`, in order. Keys no longer present lose their id for good.
    mutating func assign(_ current: [Key]) -> [String] {
        var kept: [Key: String] = [:]
        var result: [String] = []
        for key in current {
            let id: String
            if let known = kept[key] ?? ids[key] {
                id = known
            } else {
                id = "c\(next)"
                next += 1
            }
            kept[key] = id
            result.append(id)
        }
        ids = kept
        keys = Dictionary(kept.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        return result
    }

    func key(for id: String) -> Key? { keys[id] }

    /// Another app: nothing carries over. The counter keeps going, so old ids stay unknown.
    mutating func reset() {
        ids.removeAll()
        keys.removeAll()
    }
}

/// get_screen's short lines: `c3 button "Reply"`.
enum LiveScreenLines {
    static func kind(of role: String) -> String {
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton": return "button"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "textbox"
        case "AXCheckBox", "AXSwitch": return "toggle"
        case "AXRadioButton", "AXTab": return "tab"
        case "AXLink": return "link"
        case "AXMenuItem", "AXMenuBarItem": return "menu"
        case "AXCell": return "cell"
        case "AXRow": return "row"
        case "AXStaticText": return "text"
        default: return role.replacingOccurrences(of: "AX", with: "").lowercased()
        }
    }

    static func line(id: String, role: String, title: String, isOn: Bool?) -> String {
        var line = "\(id) \(kind(of: role))"
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { line += " \"\(String(title.prefix(60)))\"" }
        if let isOn { line += isOn ? " on" : " off" }
        return line
    }

    /// Whether a control is worth listing, and the key that hides repeats (toolbar copies).
    static func listingKey(role: String, title: String, isText: Bool) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || isText else { return nil }
        return "\(kind(of: role))|\(title)"
    }
}

/// What an action's result says about the screen: the app, window, focus, open popups and controls.
struct LiveScreenState: Equatable {
    var app: String
    var window: String?
    var focused: String?
    var popups: [String] = []
    /// get_screen lines; each starts with its id.
    var lines: [String] = []
    /// A web page is in front: its whole visible list goes in a result when it is new.
    var isPage = false
}

/// The compact "what changed" every action returns, so the model rarely needs get_screen.
enum LiveScreenDelta {
    static let limit = 20
    /// A whole new page: everything on it, up to this many lines.
    static let pageLimit = 130

    static func id(of line: String) -> String { String(line.prefix { $0 != " " }) }

    /// `pageLines`: how many new lines of the same web page (after a scroll) go in a result.
    static func make(before: LiveScreenState?, after: LiveScreenState, pageLines: Int = limit) -> [String: Any] {
        var delta: [String: Any] = [:]
        if let focused = after.focused { delta["focused"] = focused }
        if !after.popups.isEmpty { delta["popups"] = after.popups.joined(separator: "; ") }
        guard let before, before.app == after.app else {
            // Another app: the whole (short) screen, since every old id is gone.
            delta["app"] = after.app
            if let window = after.window { delta["window"] = window }
            delta["screen"] = capped(after.lines, limit: after.isPage ? pageLimit : limit)
            return delta
        }
        if after.window != before.window { delta["window"] = after.window ?? "none" }
        let opened = after.popups.filter { !before.popups.contains($0) }
        let closed = before.popups.filter { !after.popups.contains($0) }
        if !opened.isEmpty { delta["new_popups"] = opened.joined(separator: "; ") }
        if !closed.isEmpty { delta["closed_popups"] = closed.joined(separator: "; ") }
        let old = Dictionary(before.lines.map { (id(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        let now = Set(after.lines.map(id(of:)))
        let appeared = after.lines.filter { old[id(of: $0)] == nil }
        let changed = after.lines.filter { line in old[id(of: line)].map { $0 != line } ?? false }
        let gone = before.lines.map(id(of:)).filter { !now.contains($0) }
        if after.window != before.window || after.isPage, appeared.count * 2 > after.lines.count, after.lines.count > limit {
            // A new web page (or a new window): the whole list, since nearly every old id is gone.
            delta["screen"] = capped(after.lines, limit: after.isPage ? pageLimit : limit)
            return delta
        }
        if !appeared.isEmpty { delta["appeared"] = capped(appeared, limit: after.isPage ? pageLines : limit) }
        if !changed.isEmpty { delta["changed"] = capped(changed, limit: max(1, limit - appeared.count)) }
        if !gone.isEmpty { delta["gone"] = gone.prefix(30).joined(separator: ",") + (gone.count > 30 ? ",…" : "") }
        if appeared.isEmpty, changed.isEmpty, gone.isEmpty, opened.isEmpty, closed.isEmpty, after.window == before.window,
           after.focused == before.focused {
            delta["changes"] = "none visible"
        }
        return delta
    }

    private static func capped(_ lines: [String], limit: Int = limit) -> String {
        var text = lines.prefix(limit).joined(separator: "\n")
        if lines.count > limit { text += "\n(+\(lines.count - limit) more: call get_screen for all)" }
        return text
    }
}

/// When the screen has settled after an action: Accessibility quiet for `quiet`, at most `maxWait` in all.
enum LiveSettle {
    static func isSettled(now: Date, started: Date, lastChange: Date,
                          quiet: TimeInterval = 0.15, maxWait: TimeInterval = 1) -> Bool {
        if now.timeIntervalSince(started) >= maxWait { return true }
        return now.timeIntervalSince(max(started, lastChange)) >= quiet
    }
}

/// When a page that was just opened can be read (MiniMax's steps). Many pages never get quiet (a video, moving ads):
/// waiting for that took up to 10 s, and the list was there long before.
enum LivePageReady {
    /// How long a step waits on a page that was already changing by itself, unless its window's title changes.
    static let restless = 1.2

    /// `counts`: what was read on the page each time so far, oldest first. `quiet`: seconds since the last change.
    /// `enough`: seconds since there was something to read.
    /// `waited`: seconds since it was asked for. A page with next to nothing on it (a game, a sign-in, "checking your browser")
    /// is as ready as it gets once it stands still.
    static func isReady(counts: [Int], quiet: Double, enough: Double, waited: Double = 0) -> Bool {
        guard let last = counts.last, last >= 8 else {
            return waited >= 3 && quiet > 0.8 && (counts.last ?? 0) > 0 && counts.dropLast().last == counts.last
        }
        if quiet > 0.4 || enough >= 2 { return true }
        // As much on it as the time before: it has filled in.
        guard let before = counts.dropLast().last, before >= 8 else { return false }
        return enough >= 0.4 && abs(last - before) * 10 <= last
    }
}

/// One step of an act batch: a click, type_text, press_keys or scroll with its arguments.
struct LiveStep: Equatable {
    let tool: String
    let args: [String: String]
}

/// act(steps): several predictable actions in one model turn. Steps run in order through the
/// same checks as single actions; the batch stops at the first failure, before any step that
/// needs the user's confirmation, and at any never-press control.
enum LiveBatch {
    static let maxSteps = 8
    static let tools: Set<String> = ["click", "type_text", "press_keys", "scroll"]

    enum Parsed: Equatable {
        case steps([LiveStep])
        case invalid(String)
    }

    /// The field each step's tool takes.
    static let fields: [String: String] = ["click": "id", "type_text": "text", "press_keys": "keys", "scroll": "direction"]
    /// Where a step names its tool.
    static let toolKeys = ["tool", "name", "action", "type"]

    /// The model's steps: a list of objects (or that list as JSON text), each naming its tool and giving that
    /// tool's field. What models often add around it (other fields left null or "", a description, a label) is
    /// left out; another action's field with a value is refused, since that step would do something else.
    static func parse(_ raw: Any?) -> Parsed {
        var value = raw
        if let text = raw as? String {
            value = (try? JSONSerialization.jsonObject(with: Data(text.utf8)))
        }
        guard let list = value as? [Any], !list.isEmpty else { return .invalid("Give steps: a list of actions.") }
        guard list.count <= maxSteps else { return .invalid("At most \(maxSteps) steps in one act.") }
        var steps: [LiveStep] = []
        for (index, item) in list.enumerated() {
            guard let object = item as? [String: Any],
                  let tool = toolKeys.compactMap({ object[$0] as? String }).first(where: { tools.contains($0) }) else {
                return .invalid("Step \(index + 1): give \"tool\": click, type_text, press_keys or scroll.")
            }
            let checked = check(tool, object.filter { !toolKeys.contains($0.key) })
            guard let args = checked.args else { return .invalid("Step \(index + 1) (\(tool)): " + checked.problem) }
            steps.append(LiveStep(tool: tool, args: args))
        }
        return .steps(steps)
    }

    static func validated(_ tool: String, _ args: [String: Any]) -> [String: String]? { check(tool, args).args }

    /// A step's field, or what is wrong with it, said so the model can fix it at once.
    static func check(_ tool: String, _ args: [String: Any]) -> (args: [String: String]?, problem: String) {
        guard let key = fields[tool] else { return (nil, "not a tool here.") }
        func blank(_ value: Any) -> Bool {
            value is NSNull || ((value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false)
        }
        if let other = args.first(where: { $0.key != key && fields.values.contains($0.key) && !blank($0.value) }) {
            return (nil, "it takes only \"\(key)\"; \"\(other.key)\" goes in its own action.")
        }
        guard let value = args[key] as? String, !value.isEmpty else { return (nil, "give \"\(key)\".") }
        switch tool {
        case "click":
            guard value.utf8.count <= 64, value.first == "c", value.dropFirst().allSatisfy(\.isASCII),
                  !value.dropFirst().isEmpty, value.dropFirst().allSatisfy(\.isNumber) else {
                return (nil, "\"id\" must be a control id from the list, like c12.")
            }
        case "type_text":
            // The most for an app is checked when it types (code and document pages take more).
            guard value.utf8.count <= 80_000, value.count <= 20_000,
                  !value.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else {
                return (nil, "the text is too long or has control characters.")
            }
        case "press_keys":
            guard value.utf8.count <= 80, ScreenKeys.parse(value) != nil else {
                return (nil, "\"keys\" must be one key or shortcut, like return or cmd+l.")
            }
        case "scroll":
            guard ["up", "down"].contains(value.lowercased()) else { return (nil, "\"direction\" must be up or down.") }
        default:
            return (nil, "not a tool here.")
        }
        return ([key: value], "")
    }

    /// The field names a refused act gave (names only, never values), for the log: the ones its schema has,
    /// the rest counted as "other".
    static func fieldNames(_ raw: Any?) -> String {
        var value = raw
        if let text = raw as? String { value = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) }
        guard let list = value as? [Any] else { return raw == nil ? "none" : "notList" }
        let known = Set(toolKeys + Array(fields.values) + ["description", "label", "reason", "note"])
        var names = Set<String>()
        for case let object as [String: Any] in list {
            for key in object.keys { names.insert(known.contains(key) ? key : "other") }
        }
        return names.sorted().joined(separator: ",")
    }

    enum Gate: Equatable {
        case go
        case needsConfirmation(String)
        case neverPress(String)
    }

    /// Runs the steps; `gate` is asked just before each step, on the screen as it is then.
    @MainActor
    static func run(_ steps: [LiveStep], isStopped: () -> Bool, gate: (LiveStep) -> Gate,
                    perform: (LiveStep) async -> [String: Any]) async -> [String: Any] {
        var results: [[String: Any]] = []
        func stop(at index: Int, _ reason: String) -> [String: Any] {
            ["steps": results, "stopped_at": index + 1, "reason": reason]
        }
        for (index, step) in steps.enumerated() {
            if isStopped() { return stop(at: index, "Stopped by the user.") }
            switch gate(step) {
            case .go: break
            case .needsConfirmation(let what):
                return stop(at: index, "Step \(index + 1) needs the user's confirmation (\(what)). "
                            + "Call it on its own; the user will be asked.")
            case .neverPress(let what):
                return stop(at: index, "Bibbles never presses “\(what)”. Tell the user to do it themselves.")
            }
            var result = await perform(step)
            result["step"] = index + 1
            result["tool"] = step.tool
            results.append(result)
            if let error = result["error"] as? String { return stop(at: index, "Step \(index + 1) failed: \(error)") }
        }
        return ["steps": results, "ok": "All \(steps.count) steps done."]
    }
}

/// Steps only the user may take: passwords, one-time codes, CAPTCHAs.
enum LiveHandoff {
    static func reason(role: String, subrole: String?, label: String) -> String? {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            return "needs_user: this is a password box. Ask the user to type it themselves."
        }
        let label = label.lowercased()
        if ["captcha", "i'm not a robot", "i am not a robot"].contains(where: label.contains) {
            return "needs_user: this is a CAPTCHA. Ask the user to solve it."
        }
        if ["verification code", "one-time code", "otp", "security code", "2fa", "authentication code"].contains(where: label.contains) {
            return "needs_user: this box wants a code. Ask the user to enter it."
        }
        return nil
    }
}

/// The user moving the mouse or typing pauses Live's actions until they have been idle a moment.
/// Live's own clicks and keys don't count (they happen while it acts).
struct LiveUserActivity {
    /// Input this recent pauses the next action...
    static let pauseWithin: TimeInterval = 0.8
    /// ...until there has been none for this long.
    static let resumeAfter: TimeInterval = 1.0
    /// Then Live gives up and asks.
    static let longestPause: TimeInterval = 20

    private(set) var lastInput = Date.distantPast
    private var actingUntil = Date.distantPast
    private var acting = false
    var isActing: Bool { acting }

    mutating func input(at time: Date) {
        if !acting && time > actingUntil { lastInput = time }
    }

    mutating func physicalInput(at time: Date) { lastInput = max(lastInput, time) }

    mutating func beginActing() { acting = true }

    /// Events Live posted can still arrive just after its step.
    mutating func endActing(at time: Date) {
        acting = false
        actingUntil = time.addingTimeInterval(0.3)
    }

    func mustPause(now: Date) -> Bool { now.timeIntervalSince(lastInput) < Self.pauseWithin }
    func mayResume(now: Date) -> Bool { now.timeIntervalSince(lastInput) >= Self.resumeAfter }
}

/// The user's hand on the mouse while Live's cascade works. A hand resting on a trackpad moves the pointer by a point now and
/// then, and that says nothing (25 Dec: three clicks in a row were given up for it). A real movement makes the next click
/// wait until it is over; only a click, a scroll or a key of the user's stops the steps.
struct LiveMouseHand {
    /// This far (points) within this long is a real movement.
    static let least = 12.0, within = 0.5
    /// The most one event counts: the first one after Bibbles put the pointer back counts that whole way too.
    static let mostAtOnce = 8.0
    /// It is over after this long without one.
    static let rests = 0.35

    /// What the worker is told. Neither counts as a step that failed.
    static let tookOver = "The user clicked, scrolled or typed on the Mac while this ran, so not all of it was done. Look at the screen, then "
        + "do what is left."
    static let inUse = "Nothing was clicked: the user is using the Mac. Ask whether to go on."

    private var moves: [(time: Double, far: Double)] = []
    private var lastReal = -Double.infinity

    mutating func moved(_ far: Double, at time: Double) {
        moves.removeAll { time - $0.time > Self.within }
        moves.append((time, min(far, Self.mostAtOnce)))
        if moves.reduce(0, { $0 + $1.far }) >= Self.least { lastReal = time }
    }

    func isMoving(at time: Double) -> Bool { time - lastReal < Self.rests }
}

/// When to send the model a screen frame: when the picture changed, and (for Qwen) a keep-alive
/// frame on a still screen so each spoken turn has a picture. Qwen refuses frames before audio.
struct LiveFramePacer {
    enum Decision: Equatable {
        case skip
        case send(changed: Bool)
    }

    let keepAlive: TimeInterval?
    let needsAudioFirst: Bool
    private(set) var lastSent = Date.distantPast
    private var lastSignature: String?

    static let gemini = LiveFramePacer(keepAlive: nil, needsAudioFirst: false)
    static let qwen = LiveFramePacer(keepAlive: 5, needsAudioFirst: true)

    init(keepAlive: TimeInterval?, needsAudioFirst: Bool) {
        self.keepAlive = keepAlive
        self.needsAudioFirst = needsAudioFirst
    }

    mutating func decide(signature: String, now: Date, audioStarted: Bool) -> Decision {
        if needsAudioFirst && !audioStarted { return .skip }
        let changed = signature != lastSignature
        let due = keepAlive.map { now.timeIntervalSince(lastSent) >= $0 } ?? false
        guard changed || due else { return .skip }
        lastSent = now
        lastSignature = signature
        return .send(changed: changed)
    }

    /// Another window: its first frame always goes.
    mutating func reset() {
        lastSignature = nil
    }
}

/// Typing opened a suggestion menu and the model now presses Return: Escape closes the menu
/// first so Return does what the model meant, not pick a suggestion. Not in browsers, where
/// Escape in the address bar throws away what was typed, and where the list is the result.
enum LiveAutocomplete {
    static let browsers = ["safari", "chrome", "arc", "brave", "firefox", "edge", "opera", "vivaldi", "orion", "zen"]

    static func dismissFirst(keys: String, menuOpenedByTyping: Bool, menuStillOpen: Bool, app: String) -> Bool {
        guard ["return", "enter"].contains(keys), menuOpenedByTyping, menuStillOpen else { return false }
        let app = app.lowercased()
        return !browsers.contains { app.contains($0) }
    }
}

/// The app a request clearly names while the user is still speaking ("open Notion", "…in Notion…"),
/// so it can be opened before the turn ends. Only ever opens or focuses an app; nothing else is early.
enum LiveEarlyApp {
    static let triggers = ["open ", "launch ", "start ", "switch to ", "go to ", "in ", "on ", "using "]
    static let negations = ["don't", "dont", "do not", "not ", "never", "close", "quit", "stop", "without", "instead of"]

    static func named(in transcript: String, apps: [String]) -> String? {
        let spoken = " " + normalized(transcript) + " "
        var best: (app: String, at: String.Index)?
        for app in apps {
            let name = normalized(app)
            guard name.count >= 3 else { continue }
            for trigger in triggers {
                guard let range = spoken.range(of: " " + trigger + name + " ") ?? spoken.range(of: " " + trigger + "the " + name + " ") else { continue }
                if best == nil || name.count > normalized(best!.app).count { best = (app, range.lowerBound) }
            }
        }
        guard let best else { return nil }
        let before = String(spoken[..<best.at])
        if negations.contains(where: before.contains) { return nil }
        return best.app
    }

    private static func normalized(_ text: String) -> String {
        let kept = text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}

/// Stops a task that is going round in circles: 3 actions in a row that changed nothing (or failed),
/// or 12 actions in one spoken task. Further actions are refused until the next task.
struct LiveLoopGuard {
    static let quietLimit = 3
    /// Matches `LiveSecurity.Budget.intentLimit`: 12 stopped real tasks halfway (21 Dec).
    static let actionLimit = 40

    private(set) var stopped: String?
    private var unchanged = 0
    private var actions = 0

    /// After an action (a batch counts its steps). Returns why the task stops, if it does. `saysNothing`: it went
    /// through, and that nothing shows is no sign of trouble (a copy, a save): it counts neither way.
    mutating func record(changedScreen: Bool, failed: Bool, steps: Int = 1, saysNothing: Bool = false) -> String? {
        actions += max(1, steps)
        if failed || !saysNothing { unchanged = changedScreen && !failed ? 0 : unchanged + 1 }
        if stopped == nil, unchanged >= Self.quietLimit {
            stopped = "Stopped: \(Self.quietLimit) steps in a row changed nothing. Tell the user you couldn't do it, and ask how to go on."
        } else if stopped == nil, actions >= Self.actionLimit {
            stopped = "Stopped after \(Self.actionLimit) steps. Tell the user how far you got, and ask how to go on."
        }
        return stopped
    }

    mutating func reset() { self = LiveLoopGuard() }
}

/// System Settings pages Live opens directly with a system link, in one step.
enum LiveSettingsPage {
    /// (names people say, the page's settings extension).
    static let pages: [(names: [String], id: String)] = [
        (["wi-fi", "wifi", "wireless"], "com.apple.wifi-settings-extension"),
        (["bluetooth"], "com.apple.BluetoothSettings"),
        (["network"], "com.apple.Network-Settings.extension"),
        (["vpn"], "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension"),
        (["battery", "energy"], "com.apple.Battery-Settings.extension"),
        (["general"], "com.apple.systempreferences.GeneralSettings"),
        (["about", "about this mac"], "com.apple.SystemProfiler.AboutExtension"),
        (["software update", "updates", "update"], "com.apple.Software-Update-Settings.extension"),
        (["storage"], "com.apple.settings.Storage"),
        (["sound", "volume"], "com.apple.Sound-Settings.extension"),
        (["displays", "display", "brightness"], "com.apple.Displays-Settings.extension"),
        (["appearance", "dark mode", "light mode"], "com.apple.Appearance-Settings.extension"),
        (["desktop & dock", "desktop and dock", "dock"], "com.apple.Desktop-Settings.extension"),
        (["notifications"], "com.apple.Notifications-Settings.extension"),
        (["focus", "do not disturb"], "com.apple.Focus-Settings.extension"),
        (["accessibility"], "com.apple.Accessibility-Settings.extension"),
        (["privacy & security", "privacy and security", "privacy", "security"], "com.apple.settings.PrivacySecurity.extension"),
        (["keyboard"], "com.apple.Keyboard-Settings.extension"),
        (["trackpad"], "com.apple.Trackpad-Settings.extension"),
        (["mouse"], "com.apple.Mouse-Settings.extension"),
        (["wallpaper"], "com.apple.Wallpaper-Settings.extension"),
        (["control centre", "control center", "menu bar"], "com.apple.ControlCenter-Settings.extension"),
        (["siri", "apple intelligence & siri", "apple intelligence"], "com.apple.Siri-Settings.extension"),
        (["spotlight"], "com.apple.Spotlight-Settings.extension"),
        (["users & groups", "users and groups", "users"], "com.apple.Users-Groups-Settings.extension"),
        (["passwords"], "com.apple.Passwords-Settings.extension"),
        (["internet accounts"], "com.apple.Internet-Accounts-Settings.extension"),
        (["date & time", "date and time", "time"], "com.apple.Date-Time-Settings.extension"),
        (["language & region", "language and region", "language"], "com.apple.Localization-Settings.extension"),
        (["login items", "login items & extensions"], "com.apple.LoginItems-Settings.extension"),
        (["sharing"], "com.apple.Sharing-Settings.extension"),
        (["time machine"], "com.apple.Time-Machine-Settings.extension"),
        (["lock screen"], "com.apple.Lock-Screen-Settings.extension"),
        (["screen time"], "com.apple.Screen-Time-Settings.extension"),
        (["printers & scanners", "printers", "printer"], "com.apple.Print-Scan-Settings.extension"),
    ]

    static func url(for page: String) -> URL? {
        let wanted = page.lowercased().replacingOccurrences(of: "settings", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters.subtracting(CharacterSet(charactersIn: "&-"))))
        guard let match = pages.first(where: { $0.names.contains(wanted) }) else { return nil }
        return URL(string: "x-apple.systempreferences:" + match.id)
    }
}

/// arrange_windows: where each app goes, in the Apps & windows agent's positions.
enum LiveArrange {
    static let positions = ["left", "right", "top", "bottom", "full", "center", "left_third", "middle_third", "right_third",
                            "left_two_thirds", "right_two_thirds", "top_left", "top_right", "bottom_left", "bottom_right"]
    static let maxApps = 6

    /// "left half", "Right side", "top-left", "centre", "fullscreen" → a position name.
    static func position(_ spoken: String) -> String? {
        var text = spoken.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "centre", with: "center")
        for filler in ["of the screen", "of screen", "half", "side", "corner", "quarter", "the "] {
            text = text.replacingOccurrences(of: filler, with: " ")
        }
        let key = text.split(separator: " ").joined(separator: "_")
        let aliases = ["fullscreen": "full", "full_screen": "full", "maximize": "full", "maximized": "full", "whole": "full",
                       "middle": "center", "left_2/3": "left_two_thirds", "right_2/3": "right_two_thirds"]
        let name = aliases[key] ?? key
        return positions.contains(name) ? name : nil
    }

    enum Parsed: Equatable {
        case placements([(app: String, position: String)])
        case invalid(String)

        static func == (a: Parsed, b: Parsed) -> Bool {
            switch (a, b) {
            case (.invalid(let x), .invalid(let y)): return x == y
            case (.placements(let x), .placements(let y)):
                return x.map { $0.app + "|" + $0.position } == y.map { $0.app + "|" + $0.position }
            default: return false
            }
        }
    }

    static func parse(_ raw: Any?) -> Parsed {
        var value = raw
        if let text = raw as? String { value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
        guard let list = value as? [Any], !list.isEmpty else { return .invalid("Give windows: a list of {app, position}.") }
        guard list.count <= maxApps else { return .invalid("At most \(maxApps) apps at once.") }
        var placements: [(app: String, position: String)] = []
        for item in list {
            guard let object = item as? [String: Any],
                  let app = (object["app"] as? String)?.trimmingCharacters(in: .whitespaces), !app.isEmpty else {
                return .invalid("Each window needs an app.")
            }
            let spoken = object["position"] as? String ?? "full"
            guard let position = position(spoken) else {
                return .invalid("“\(spoken)” isn't a position. Use one of: " + positions.joined(separator: ", ") + ".")
            }
            placements.append((app, position))
        }
        return .placements(placements)
    }
}

/// move_files: which files (in Desktop, Downloads or Documents) go to which folder.
/// The Files agent's scanner, matcher and path checks do the rest.
/// How much of the session Gemini keeps: past this many tokens it drops the oldest turns (old page
/// lists, old frames) down to the target, so each turn costs about the same however long the session is.
enum LiveContext {
    static let triggerTokens = 32_000
    static let targetTokens = 16_000
    static var geminiCompression: [String: Any] {
        ["triggerTokens": triggerTokens, "slidingWindow": ["targetTokens": targetTokens]]
    }

    /// A note's text: the title on the first line, then the body. nil when there is nothing to write.
    static func note(title: String?, text: String?) -> String? {
        let title = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !title.isEmpty else { return nil }
        let joined = title.isEmpty ? body : body.isEmpty ? title : title + "\n" + body
        return String(joined.prefix(8000))
    }
}

/// The agent's quick Mac tools (music, volume, reminders…) offered to Live as they are. open_app and
/// open_website are Live's own. Their schemas are the agent's, rewritten for Gemini or Qwen.
enum LiveMacTools {
    static let names: Set<String> = ["music", "lock_screen", "open_folder", "find_files", "create_folder", "rename_item",
                                     "create_reminder", "create_calendar_event", "set_volume", "set_brightness",
                                     "set_dark_mode", "set_timer"]

    /// One agent tool ({name, description, input_schema}) as a Live declaration. Gemini spells types in
    /// capitals; Qwen (OpenAI style) adds "type": "function".
    static func declaration(_ tool: [String: Any], gemini: Bool) -> [String: Any]? {
        guard let name = tool["name"] as? String, names.contains(name),
              let schema = tool["input_schema"] as? [String: Any] else { return nil }
        var properties: [String: Any] = [:]
        for (key, value) in schema["properties"] as? [String: Any] ?? [:] {
            guard let property = value as? [String: Any] else { continue }
            let type = property["type"] as? String ?? "string"
            properties[key] = ["type": gemini ? type.uppercased() : type, "description": property["description"] as? String ?? ""]
        }
        let parameters: [String: Any] = ["type": gemini ? "OBJECT" : "object", "properties": properties,
                                         "required": schema["required"] as? [String] ?? []]
        var declaration: [String: Any] = ["name": name, "description": tool["description"] as? String ?? "",
                                          "parameters": parameters]
        if gemini { declaration["behavior"] = "BLOCKING" } else { declaration["type"] = "function" }
        return declaration
    }
}

/// Live's do_steps: steps in the agent's own step language (play, save_screenshot, drag, menu…), run by
/// the agent's validator and executor. Live names a spot by an id from its list, or by x,y from 0 to 1000
/// on the picture of the window it sees; the agent's steps use 0 to 1000 on the whole display.
enum LiveAgentSteps {
    static let maxSteps = 12

    /// The steps with every spot in display coordinates. `window` and `display` are global rects with a
    /// top-left origin; `resolve` gives an id's centre in the same space.
    static func toDisplay(_ steps: [[String: Any]], window: CGRect, display: CGRect,
                          resolve: (String) -> CGPoint?) -> Result<[[String: Any]], LiveStepProblem> {
        guard display.width > 0, display.height > 0 else { return .failure(LiveStepProblem("No screen to work on.")) }
        func onDisplay(_ point: CGPoint) -> (Double, Double) {
            (Double((point.x - display.minX) / display.width * 1000), Double((point.y - display.minY) / display.height * 1000))
        }
        func fromWindow(_ x: Double, _ y: Double) -> (Double, Double) {
            onDisplay(CGPoint(x: window.minX + CGFloat(x / 1000) * window.width, y: window.minY + CGFloat(y / 1000) * window.height))
        }
        func number(_ value: Any?) -> Double? {
            if let value = value as? NSNumber { return value.doubleValue }
            if let value = value as? String { return Double(value) }
            return nil
        }
        func convert(_ object: [String: Any]) throws -> [String: Any] {
            var object = object
            if object["element"] != nil { throw LiveStepProblem("Use an id from the list (for example c12), not element.") }
            for (idKey, xKey, yKey) in [("id", "x", "y"), ("to_id", "to_x", "to_y")] {
                if let id = object[idKey] as? String {
                    guard let point = resolve(id) else { throw LiveStepProblem("\(id) is gone: call get_screen for the current ids.") }
                    (object[xKey], object[yKey]) = onDisplay(point)
                    object[idKey] = nil
                } else if let x = number(object[xKey]), let y = number(object[yKey]) {
                    (object[xKey], object[yKey]) = fromWindow(x, y)
                }
            }
            if let to = object["to"] as? [String: Any] { object["to"] = try convert(to) }
            for key in ["notes", "points"] {
                if let list = object[key] as? [[String: Any]] { object[key] = try list.map(convert) }
            }
            return object
        }
        guard !steps.isEmpty else { return .failure(LiveStepProblem("Give the steps.")) }
        guard steps.count <= maxSteps else { return .failure(LiveStepProblem("At most \(maxSteps) steps at a time.")) }
        do { return .success(try steps.map(convert)) } catch let problem as LiveStepProblem { return .failure(problem) } catch {
            return .failure(LiveStepProblem("The steps couldn't be read."))
        }
    }

    private static func json(_ value: Any) -> Any? {
        guard let text = value as? String else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    /// do_steps' argument: a JSON array (as text, since the schema can't list every step's fields) or an array.
    static func list(_ raw: Any?) -> [[String: Any]]? {
        if let array = raw as? [[String: Any]] { return array }
        var value = raw
        if let text = raw as? String { value = json(text) }
        // {"steps":[…]} around the list: the argument's own name, said twice.
        if let one = value as? [String: Any], one["action"] == nil, let inner = one["steps"] { value = inner as? String == nil ? inner : json(inner) }
        if let one = value as? [String: Any] { return [one] }
        guard let items = value as? [Any], !items.isEmpty else { return value as? [[String: Any]] }
        // Each step as text of its own.
        let steps = items.compactMap { $0 as? [String: Any] ?? json($0) as? [String: Any] }
        return steps.count == items.count ? steps : nil
    }
}

struct LiveStepProblem: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Drawing on the screen (a sketch, arrows and circles, lines on a chart, a diagram to explain something),
/// for Live and the agent: strokes as points from 0 to 1000 on the picture the model sees, or ready-made
/// shapes (circle, polygon, star, arrow, text…) that Bibbles turns into exact points itself, so the model
/// never has to list 70 points for one round circle.
enum LiveDrawing {
    struct Stroke: Equatable {
        var points: [CGPoint]
        var color: UInt32
        var width: Double
        var closed: Bool
        var label: String?
        /// Filled shapes (a planet, a dot): the inside colour.
        var fill: UInt32? = nil
        /// A text item: written at the first point, no line.
        var text: String? = nil
        var textSize: Double = 16
        /// A soft glow around it in its colour (a sun, a highlight).
        var glow = false
        /// A dashed line (an orbit, a guide).
        var dashed = false
        /// Free points drawn as a smooth curve instead of straight pieces.
        var smooth = false
        var highlight = false
        var instant = false
        var boxedText = false
        var flatFill = false
        var pathVerbs: [LiveVectorPath.Verb]? = nil
        var evenOdd = false
        var opacity: Double = 1
        var fillOpacity: Double = 1
        var noStroke = false
        var textAlignment = "center"
        var bold = true
    }

    static let maxStrokes = 160
    static let maxRenderedStrokes = 600
    static let maxPoints = 400
    /// Points in a round shape (circle, ellipse, arc): smooth at any size.
    static let roundPoints = 72
    static let defaultColor: UInt32 = 0x7C5CFF
    static let colorNames: [String: UInt32] = [
        "red": 0xFF3B30, "green": 0x34C759, "blue": 0x0A84FF, "yellow": 0xFFD60A, "orange": 0xFF9F0A,
        "purple": 0xAF52DE, "violet": 0x7C5CFF, "pink": 0xFF2D55, "black": 0x111111, "white": 0xFFFFFF,
        "teal": 0x30B0C7, "cyan": 0x32ADE6, "brown": 0xA2845E, "gray": 0x8E8E93, "grey": 0x8E8E93,
        "gold": 0xFFC83D, "navy": 0x1F3A93, "beige": 0xE8D5A9, "lightblue": 0x9AD0FF, "darkorange": 0xD9661F,
    ]

    static func color(_ raw: Any?) -> UInt32 {
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return defaultColor }
        if let named = colorNames[text.replacingOccurrences(of: " ", with: "")] { return named }
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return defaultColor }
        return value
    }

    static let shapeNames = ["circle", "ellipse", "oval", "polygon", "triangle", "square", "pentagon", "hexagon", "octagon",
                             "star", "rect", "rectangle", "line", "arrow", "arc", "text", "label", "dot", "highlight", "callout", "underline", "path", "text_box", "scene", "grid", "repeat"]

    /// draw's argument: a JSON array of strokes {points:[[x,y],…], color, width, closed, label} or shapes
    /// {shape:"circle", x, y, r, fill, label…}. `aspect` is the picture's width / height: sizes (r, rx, ry)
    /// are in x units, so a circle stays round on a wide screen.
    static func parse(_ raw: Any?, aspect: Double = 1) -> Result<[Stroke], LiveStepProblem> {
        if let text = raw as? String, text.utf8.count > 80_000 {
            return .failure(LiveStepProblem("Drawing is too large; simplify it with reusable grid, repeat and path primitives."))
        }
        let list = (raw as? [String: Any]).map { [$0] } ?? LiveAgentSteps.list(raw)
        guard let list, !list.isEmpty else {
            return .failure(LiveStepProblem("Give a JSON array of shapes, or a scene with viewBox and items."))
        }
        return parseItems(list, aspect: aspect, allowScene: true)
    }

    static func parseItems(_ list: [[String: Any]], aspect: Double, allowScene: Bool) -> Result<[Stroke], LiveStepProblem> {
        guard !list.isEmpty, list.count <= maxStrokes else {
            return .failure(LiveStepProblem("Give 1–\(maxStrokes) drawing items at a time."))
        }
        let aspect = aspect.isFinite && aspect > 0 ? aspect : 1
        var strokes: [Stroke] = []
        for (index, object) in list.enumerated() {
            let kind = (object["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
            let expanded: Result<[Stroke], LiveStepProblem>?
            switch kind {
            case "scene":
                guard allowScene else { return .failure(LiveStepProblem("Scenes cannot be nested.")) }
                expanded = LiveDrawingScene.make(object, aspect: aspect)
            case "grid": expanded = LiveDrawingGrid.make(object)
            case "repeat": expanded = LiveDrawingRepeat.make(object, aspect: aspect)
            default: expanded = nil
            }
            if let expanded {
                switch expanded {
                case .failure(let problem): return .failure(problem)
                case .success(let pieces):
                    guard strokes.count + pieces.count <= maxRenderedStrokes else {
                        return .failure(LiveStepProblem("At most \(maxRenderedStrokes) rendered pieces per drawing."))
                    }
                    strokes += pieces
                }
                continue
            }
            let points: [CGPoint]
            var closed = object["closed"] as? Bool ?? false
            var text: String?
            var pathVerbs: [LiveVectorPath.Verb]?
            if kind == "path" {
                switch LiveVectorPath.parse(object["commands"]) {
                case .failure(let problem): return .failure(problem)
                case .success(let path):
                    points = path.points
                    closed = path.closed
                    pathVerbs = path.verbs
                }
            } else if let shape = (object["shape"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces), !shape.isEmpty {
                switch shapePoints(shape, object, aspect: aspect) {
                case .failure(let problem): return .failure(LiveStepProblem("Shape \(index + 1): " + problem.message))
                case .success(let made):
                    points = made.points
                    closed = made.closed
                    text = made.text
                }
            } else {
                let rawPoints = object["points"] as? [Any] ?? []
                var read: [CGPoint] = []
                guard rawPoints.count <= maxPoints else {
                    return .failure(LiveStepProblem("Too many free points. Use path commands for curves."))
                }
                for raw in rawPoints {
                    var x: Double?, y: Double?
                    if let pair = raw as? [Any], pair.count == 2 { (x, y) = (number(pair[0]), number(pair[1])) }
                    if let point = raw as? [String: Any] { (x, y) = (number(point["x"]), number(point["y"])) }
                    guard let x, let y, x.isFinite, y.isFinite, (-50...1050).contains(x), (-50...1050).contains(y) else {
                        return .failure(LiveStepProblem("Stroke \(index + 1): points are [x,y] from 0 to 1000."))
                    }
                    read.append(CGPoint(x: min(max(x, 0), 1000), y: min(max(y, 0), 1000)))
                }
                guard read.count >= 2 else { return .failure(LiveStepProblem("Stroke \(index + 1) needs at least 2 points.")) }
                points = read
            }
            let label = (object["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let color = color((object["color"] as? String) ?? (object["fill"] as? String))
            var fill: UInt32?
            if let flag = object["fill"] as? Bool { fill = flag ? color : nil }
            else if object["fill"] is String { fill = Self.color(object["fill"]) }
            strokes.append(Stroke(points: points, color: color,
                                  width: min(max(number(object["width"]) ?? 3, 0.5), 12),
                                  closed: closed,
                                  label: text == nil ? label.flatMap { $0.isEmpty ? nil : String($0.prefix(40)) } : nil,
                                  fill: text == nil && closed ? fill : nil,
                                  text: text,
                                  textSize: kind == "text_box" ? min(max(number(object["size"]) ?? 100, 1), 100)
                                    : min(max(number(object["size"]) ?? 16, 10), 48),
                                  glow: object["glow"] as? Bool ?? false,
                                  dashed: (object["dashed"] as? Bool ?? false) || (object["dash"] as? Bool ?? false),
                                  // Hand-drawn outlines look drawn, not jagged; a 2-4 point line stays straight.
                                  smooth: object["shape"] == nil && (object["smooth"] as? Bool ?? (points.count >= 5)),
                                  highlight: kind == "highlight",
                                  instant: object["instant"] as? Bool ?? (kind == "path" || kind == "text_box"),
                                  boxedText: kind == "text_box",
                                  flatFill: object["flat"] as? Bool ?? (kind == "path" || object["instant"] as? Bool == true),
                                  pathVerbs: pathVerbs,
                                  evenOdd: object["even_odd"] as? Bool ?? false,
                                  opacity: min(max(number(object["opacity"]) ?? 1, 0), 1),
                                  fillOpacity: min(max(number(object["fill_opacity"]) ?? 1, 0), 1),
                                  noStroke: (object["stroke"] as? Bool) == false,
                                  textAlignment: (object["align"] as? String ?? "center").lowercased(),
                                  bold: object["bold"] as? Bool ?? true))
        }
        guard strokes.count <= maxRenderedStrokes else { return .failure(LiveStepProblem("Too many rendered pieces per drawing.")) }
        return .success(strokes)
    }

    static func number(_ value: Any?) -> Double? {
        let result: Double?
        if let value = value as? NSNumber { result = value.doubleValue }
        else if let value = value as? String { result = Double(value.trimmingCharacters(in: .whitespaces)) }
        else { result = nil }
        guard let result, result.isFinite else { return nil }
        return result
    }

    static func pair(_ value: Any?) -> CGPoint? {
        if let list = value as? [Any], list.count == 2, let x = number(list[0]), let y = number(list[1]) { return CGPoint(x: x, y: y) }
        if let point = value as? [String: Any], let x = number(point["x"]), let y = number(point["y"]) { return CGPoint(x: x, y: y) }
        return nil
    }

    /// A ready-made shape as points from 0 to 1000. x,y is the centre (the top-left corner for rect when w,h are
    /// given); r, rx, ry, w are in x units and grow by `aspect` on y so round things stay round.
    static func shapePoints(_ shape: String, _ object: [String: Any], aspect: Double)
        -> Result<(points: [CGPoint], closed: Bool, text: String?), LiveStepProblem> {
        let aspect = aspect.isFinite && aspect > 0 ? aspect : 1
        let x = number(object["x"]) ?? number(object["cx"])
        let y = number(object["y"]) ?? number(object["cy"])
        let rotation = (number(object["rotation"]) ?? 0) * .pi / 180
        func clamp(_ point: CGPoint) -> CGPoint { CGPoint(x: min(max(point.x, 0), 1000), y: min(max(point.y, 0), 1000)) }
        func round(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, from start: Double = 0, to end: Double = 2 * .pi,
                   count: Int = roundPoints) -> [CGPoint] {
            (0...count).map { step in
                let angle = start + (end - start) * Double(step) / Double(count)
                return clamp(CGPoint(x: cx + rx * cos(angle), y: cy + ry * aspect * sin(angle)))
            }
        }
        func regular(_ sides: Int, _ cx: Double, _ cy: Double, _ r: Double, inner: Double? = nil) -> [CGPoint] {
            let corners = inner == nil ? sides : sides * 2
            return (0..<corners).map { index in
                let angle = -Double.pi / 2 + rotation + 2 * .pi * Double(index) / Double(corners)
                let radius = inner != nil && index % 2 == 1 ? r * inner! : r
                return clamp(CGPoint(x: cx + radius * cos(angle), y: cy + radius * aspect * sin(angle)))
            }
        }
        let size = number(object["r"]) ?? number(object["radius"]) ?? number(object["size"]).map { $0 / 2 }
        switch shape {
        case "circle", "dot":
            guard let x, let y else { return .failure(LiveStepProblem("give x and y (the centre), 0 to 1000.")) }
            let r = shape == "dot" ? (size ?? 6) : (size ?? 40)
            guard r > 0, r <= 600 else { return .failure(LiveStepProblem("r is the radius, from 1 to 600.")) }
            return .success((Array(round(x, y, r, r).dropLast()), true, nil))
        case "ellipse", "oval":
            guard let x, let y else { return .failure(LiveStepProblem("give x and y (the centre), 0 to 1000.")) }
            let rx = number(object["rx"]) ?? number(object["w"]).map { $0 / 2 } ?? size ?? 80
            let ry = number(object["ry"]) ?? number(object["h"]).map { $0 / 2 } ?? (size ?? 40)
            guard rx > 0, ry > 0, rx <= 800, ry <= 800 else { return .failure(LiveStepProblem("rx and ry are from 1 to 800.")) }
            return .success((Array(round(x, y, rx, ry).dropLast()), true, nil))
        case "arc":
            guard let x, let y, let r = size else { return .failure(LiveStepProblem("give x, y (the centre) and r.")) }
            let start = (number(object["start"]) ?? 0) * .pi / 180
            let end = (number(object["end"]) ?? 180) * .pi / 180
            return .success((round(x, y, r, r, from: start, to: end), false, nil))
        case "polygon", "triangle", "square", "pentagon", "hexagon", "octagon", "star":
            guard let x, let y else { return .failure(LiveStepProblem("give x and y (the centre), 0 to 1000.")) }
            let named = ["triangle": 3, "square": 4, "pentagon": 5, "hexagon": 6, "octagon": 8, "star": 5]
            let requestedSides = number(object["sides"]) ?? number(object["points_count"]) ?? Double(named[shape] ?? 5)
            guard (3...24).contains(requestedSides), requestedSides.rounded() == requestedSides else {
                return .failure(LiveStepProblem("sides is an integer from 3 to 24."))
            }
            let sides = Int(requestedSides)
            let r = size ?? 60
            guard r > 0, r <= 600 else { return .failure(LiveStepProblem("r is from 1 to 600.")) }
            return .success((regular(sides, x, y, r, inner: shape == "star" ? (number(object["inner"]) ?? 0.45) : nil), true, nil))
        case "rect", "rectangle", "highlight", "callout", "underline":
            let w = number(object["w"]) ?? number(object["width_units"]) ?? 200
            let h = number(object["h"]) ?? number(object["height"]) ?? 120
            guard let x, let y, w > 0, h > 0 else { return .failure(LiveStepProblem("give x, y (top-left corner), w and h.")) }
            let corners = [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)]
            if shape == "underline" { return .success(([clamp(corners[3]), clamp(corners[2])], false, nil)) }
            return .success((corners.map(clamp), true, nil))
        case "line", "arrow":
            guard let from = pair(object["from"]), let to = pair(object["to"]) else {
                return .failure(LiveStepProblem("give from [x,y] and to [x,y].")) }
            guard shape == "arrow" else { return .success(([clamp(from), clamp(to)], false, nil)) }
            let angle = atan2((to.y - from.y) / aspect, to.x - from.x)
            let head = min(28, max(10, hypot(to.x - from.x, (to.y - from.y) / aspect) * 0.18))
            let left = CGPoint(x: to.x - head * cos(angle - 0.45), y: to.y - head * aspect * sin(angle - 0.45))
            let right = CGPoint(x: to.x - head * cos(angle + 0.45), y: to.y - head * aspect * sin(angle + 0.45))
            return .success(([from, to, left, to, right].map(clamp), false, nil))
        case "text_box":
            guard let x, let y, let w = number(object["w"]), let h = number(object["h"]),
                  x >= 0, y >= 0, w > 0, h > 0, x + w <= 1000.00001, y + h <= 1000.00001,
                  let text = object["text"] as? String, !text.isEmpty, text.count <= 500 else {
                return .failure(LiveStepProblem("Text box needs text and x,y,w,h within the canvas (up to 500 characters)."))
            }
            return .success(([CGPoint(x: x, y: y), CGPoint(x: x + w, y: y + h)], false, text))
        case "text", "label":
            guard let x, let y else { return .failure(LiveStepProblem("give x and y for the text.")) }
            let words = ((object["text"] as? String) ?? (object["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return .failure(LiveStepProblem("give the text to write.")) }
            let point = clamp(CGPoint(x: x, y: y))
            return .success(([point, point], false, String(words.prefix(120))))
        default:
            return .failure(LiveStepProblem("shapes are " + shapeNames.joined(separator: ", ") + ", or give points."))
        }
    }

    /// A stroke's points on screen (global, top-left origin), from 0-1000 on the window picture.
    static func onScreen(_ stroke: Stroke, window: CGRect) -> [CGPoint] {
        stroke.points.map { CGPoint(x: window.minX + $0.x / 1000 * window.width, y: window.minY + $0.y / 1000 * window.height) }
    }
}

/// show_desktop: leave full screen only, or leave it and show the desktop (apps hidden, nothing closed).
enum LiveDesktop: String, Equatable, CaseIterable {
    case desktop, restore
    case exitFullScreen = "exit_full_screen"
    case missionControl = "mission_control"
    case apps
    case nextSpace = "next_space"
    case previousSpace = "previous_space"
    case previousApp = "previous_app"

    /// The mode by its name, else by its words; the desktop when nothing else fits.
    static func mode(_ raw: Any?) -> LiveDesktop {
        let text = ((raw as? String) ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let name = text.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        if let exact = LiveDesktop(rawValue: name) { return exact }
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("full") { return .exitFullScreen }
        if has("mission", "expos", "all windows", "every window") { return .missionControl }
        if has("space") {
            return has("prev", "left", "last", "back", "pichh") ? .previousSpace : .nextSpace
        }
        if has("previous app", "last app", "previous_app", "last_app", "other app", "switch back", "pichhla app", "pichla app") {
            return .previousApp
        }
        if has("launchpad", "app list", "apps list", "all apps", "app_list") || text == "apps" || text == "app" { return .apps }
        if has("restore", "unhide", "bring back", "bring them back", "show the apps", "show apps", "undo", "wapas la") { return .restore }
        if has("exit") { return .exitFullScreen }
        return .desktop
    }
}

/// The screenshot tool's sums, kept apart so they can be tested.
enum LiveShot {
    /// x, y, to_x, to_y from 0 to 1000 on the window picture → a share of the window (0-1), edges in either order.
    static func box(_ args: [String: Any]) -> CGRect? {
        func number(_ key: String) -> Double? {
            if let value = args[key] as? NSNumber { return value.doubleValue }
            return (args[key] as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard let x = number("x"), let y = number("y"), let toX = number("to_x"), let toY = number("to_y"),
              [x, y, toX, toY].allSatisfy({ $0.isFinite }) else { return nil }
        func clamp(_ value: Double) -> Double { min(max(value, 0), 1000) / 1000 }
        let left = clamp(min(x, toX)), right = clamp(max(x, toX)), top = clamp(min(y, toY)), bottom = clamp(max(y, toY))
        guard right - left >= 0.01, bottom - top >= 0.01 else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// A region of the screen (global points) as a share of its display (0-1, top-left), cut to the display;
    /// nil when less than 1% of it is left on either side.
    static func normalized(_ region: CGRect, in display: CGRect) -> CGRect? {
        guard display.width > 0, display.height > 0 else { return nil }
        let part = region.intersection(display)
        guard !part.isNull, part.width >= display.width * 0.01, part.height >= display.height * 0.01 else { return nil }
        return CGRect(x: (part.minX - display.minX) / display.width, y: (part.minY - display.minY) / display.height,
                      width: part.width / display.width, height: part.height / display.height)
    }

    /// "~/Desktop/Astronaut.png" for a file in the home folder, else the full path.
    static func homePath(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.path
        let base = home.hasSuffix("/") ? String(home.dropLast()) : home
        return path.hasPrefix(base + "/") ? "~" + path.dropFirst(base.count) : path
    }

    /// An optional yes/no field: true, "true", "yes", "1".
    static func yes(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        guard let text = (value as? String)?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
        return ["true", "yes", "1", "y", "haan", "ha"].contains(text)
    }
}

/// The Mac's displays as Live's coordinates see them. macOS sends the same "screen parameters changed" notice for
/// any change: the Dock shrinking a point when an app opens (its icon is added), the Dock or the menu bar hiding or
/// showing, an app going full screen, as well as a display added, removed, rearranged or set to another size. Only
/// the last kind moves Live's coordinates.
struct LiveDisplayLayout: Equatable {
    struct Screen: Equatable {
        var id: UInt32
        /// The whole display, in AppKit points.
        var frame: CGRect
        /// Without the Dock and the menu bar.
        var visible: CGRect
        var scale: Double
    }

    enum Change: String, Equatable {
        /// Nothing Live can see.
        case none
        /// Only the Dock or the menu bar: the displays are where they were.
        case visibleArea
        /// A display came, went, moved, or changed its size or scale.
        case displays
    }

    var screens: [Screen]

    func change(to now: LiveDisplayLayout) -> Change {
        guard screens.count == now.screens.count,
              zip(screens, now.screens).allSatisfy({ $0.id == $1.id && $0.frame == $1.frame && $0.scale == $1.scale }) else {
            return .displays
        }
        return zip(screens, now.screens).allSatisfy { $0.visible == $1.visible } ? .none : .visibleArea
    }
}

/// Today's date for the Live model, which doesn't know it: "on 11 Jan" means the next 11 January.
enum LiveToday {
    static func line(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, d MMMM yyyy"
        let day = formatter.string(from: date)
        formatter.dateFormat = "HH:mm 'UTC'xxx"
        return "Today is \(day). A date without a year is the next one from today. "
            + "The time when this session started: \(formatter.string(from: date))."
    }
}

struct LiveFileMove: Equatable {
    var from: String
    var kinds: [String] = []
    var extensions: [String] = []
    var nameContains: String?
    var nameStarts: String?
    var to: String

    static let sources = ["desktop", "downloads", "documents"]

    enum Parsed: Equatable {
        case request(LiveFileMove)
        case invalid(String)
    }

    static func parse(_ args: [String: Any]) -> Parsed {
        func text(_ key: String) -> String? {
            let value = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        func list(_ key: String) -> [String] {
            (text(key) ?? "").lowercased().split(whereSeparator: { $0 == "," || $0 == " " })
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }
        }
        let from = (text("from") ?? "desktop").lowercased()
        guard sources.contains(from) else { return .invalid("from must be Desktop, Downloads or Documents.") }
        guard let to = text("to") else { return .invalid("Say which folder the files go to.") }
        let move = LiveFileMove(from: from, kinds: list("kind"), extensions: list("ext"),
                                nameContains: text("name_contains"), nameStarts: text("name_starts"), to: to)
        guard !move.kinds.isEmpty || !move.extensions.isEmpty || move.nameContains != nil || move.nameStarts != nil else {
            return .invalid("Say which files: a kind (image, pdf…), an extension, or part of the name.")
        }
        return .request(move)
    }

    /// The confirmation: how many files, where, and the first names.
    static func question(count: Int, folder: String, newFolder: Bool, names: [String]) -> (title: String, detail: String) {
        let title = "Move \(count) file\(count == 1 ? "" : "s") to “\(folder)”\(newFolder ? " (a new folder)" : "")?"
        var lines = names.prefix(12).map { "• " + $0 }
        if names.count > 12 { lines.append("…and \(names.count - 12) more") }
        lines.append("")
        lines.append("Say “undo” within 30 minutes to put them back.")
        return (title, lines.joined(separator: "\n"))
    }
}
/// Live's tool calls, run in the order the model made them. Calls that act on the screen (or read
/// it) run one at a time, in arrival order: a click never overlaps another. Calls that don't touch
/// the screen (files, reminders, volume…) have a lane of their own, so they don't wait behind a click.
/// A cancelled call that hasn't started never runs; a running one is stopped at its next safe point.
/// Tool argument deltas are data, never executable until a final event arrives.
struct LiveToolFragments {
    private struct Fragment { var text = ""; var bytes = 0 }
    private var values: [String: Fragment] = [:]
    static let maxBytes = 100_000
    static let maxCalls = 16

    mutating func append(id: String, delta: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128,
              values[id] != nil || values.count < Self.maxCalls else { return false }
        var fragment = values.removeValue(forKey: id) ?? Fragment()
        let bytes = delta.utf8.count
        guard bytes <= Self.maxBytes - fragment.bytes else { return false }
        fragment.text.append(delta)
        fragment.bytes += bytes
        values[id] = fragment
        return true
    }

    mutating func complete(id: String, alias: String?, final: Any?) -> Any? {
        let direct = values.removeValue(forKey: id)
        let alternate = alias.flatMap { values.removeValue(forKey: $0) }
        if let final = final as? String, !final.isEmpty { return final }
        if let final = final as? [String: Any] { return final }
        return direct?.text ?? alternate?.text
    }
}

struct LiveCallQueue: Equatable {
    enum Lane: Hashable { case screen, offScreen }
    enum Cancelled: Equatable {
        /// It was waiting: it never runs.
        case dropped
        /// It is running: stop it at the next safe point.
        case running(Lane)
        /// Finished or never seen.
        case unknown
    }

    /// Tools that never touch the screen or the app in front.
    static let offScreenTools: Set<String> = ["move_files", "undo_files", "create_reminder", "create_calendar_event",
                                              "set_volume", "set_brightness", "set_dark_mode", "find_files", "create_folder",
                                              "rename_item", "clear_drawing", "set_timer", "screen_recording", "find_app_action"]

    static func lane(_ tool: String) -> Lane { offScreenTools.contains(tool) ? .offScreen : .screen }

    private var waiting: [Lane: [String]] = [:]
    private(set) var running: [Lane: String] = [:]

    /// A call arrived: true when it may start now; otherwise `finished` names it when its turn comes.
    mutating func arrive(_ id: String, lane: Lane) -> Bool {
        if running[lane] == nil, waiting[lane, default: []].isEmpty {
            running[lane] = id
            return true
        }
        waiting[lane, default: []].append(id)
        return false
    }

    /// The running call of a lane ended: the next one that starts now, if any.
    mutating func finished(_ id: String, lane: Lane) -> String? {
        guard running[lane] == id else { return nil }
        running[lane] = nil
        guard var queue = waiting[lane], !queue.isEmpty else { return nil }
        let next = queue.removeFirst()
        waiting[lane] = queue
        running[lane] = next
        return next
    }

    mutating func cancel(_ id: String) -> Cancelled {
        for lane in [Lane.screen, .offScreen] {
            if running[lane] == id { return .running(lane) }
            if let index = waiting[lane]?.firstIndex(of: id) {
                waiting[lane]?.remove(at: index)
                return .dropped
            }
        }
        return .unknown
    }

    /// Live stopped: every waiting call is dropped (returned, so each can be told).
    mutating func dropAll() -> [String] {
        let all = (waiting[.screen] ?? []) + (waiting[.offScreen] ?? [])
        waiting.removeAll()
        return all
    }

    var screenBusy: Bool { running[.screen] != nil || !(waiting[.screen] ?? []).isEmpty }

    /// Nothing runs or waits in either lane.
    var isIdle: Bool { running.isEmpty && waiting.values.allSatisfy(\.isEmpty) }
}

/// Qwen's tool results: each is sent once the response that asked for it is done (the server takes no
/// new item while a response runs), in the order the calls were made; the next response is asked for
/// once every call of the turn has its result.
struct LiveQwenResults: Equatable {
    struct Output: Equatable {
        let id: String
        let output: String
    }

    private var order: [String] = []
    private var ready: [String: String] = [:]
    private(set) var responseActive = false

    /// A call was dispatched (arguments complete).
    mutating func called(_ id: String) {
        if !order.contains(id) { order.append(id) }
    }

    mutating func responseStarted() { responseActive = true }

    /// A call's result is in: what may be sent now, in call order.
    mutating func result(_ id: String, output: String) -> [Output] {
        guard order.contains(id) else { return [] }
        ready[id] = output
        return responseActive ? [] : flush()
    }

    /// response.done: the results held back go out now.
    mutating func responseDone() -> [Output] {
        responseActive = false
        return flush()
    }

    /// A cancelled call: no result is sent for it, and the calls after it aren't held behind it.
    mutating func drop(_ id: String) -> [Output] {
        order.removeAll { $0 == id }
        ready.removeValue(forKey: id)
        return responseActive ? [] : flush()
    }

    /// Calls still without a result.
    var pending: Int { order.count }

    private mutating func flush() -> [Output] {
        var out: [Output] = []
        while let first = order.first, let output = ready.removeValue(forKey: first) {
            out.append(Output(id: first, output: output))
            order.removeFirst()
        }
        return out
    }
}
#endif

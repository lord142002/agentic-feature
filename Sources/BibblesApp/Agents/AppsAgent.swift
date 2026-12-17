#if BIBBLES_DEVELOPER
import AppKit
import ApplicationServices
import Foundation

// The Apps & windows agent (developer builds only, "AI Agents (Apps & windows)"):
// "open Slack and Chrome side by side", "quit everything except Xcode",
// "set up my coding workspace". The same pipeline as the Files agent:
// one AI call makes the plan → local checks → preview → Start → run (Stop) → Done · Undo.
// It never force-quits: a quit app may still ask to save. It never quits or hides
// Bibbles, and never quits Finder.

// MARK: - Plan

enum AppsAction: String, CaseIterable, Equatable {
    case open, quit, hide, show, minimize, arrange
}

/// Where `arrange` puts an app's main window, on the screen the pointer is on.
enum AppsPosition: String, CaseIterable, Equatable {
    case left, right, top, bottom, full, center
    case leftThird = "left_third"
    case middleThird = "middle_third"
    case rightThird = "right_third"
    case leftTwoThirds = "left_two_thirds"
    case rightTwoThirds = "right_two_thirds"
    case topLeft = "top_left"
    case topRight = "top_right"
    case bottomLeft = "bottom_left"
    case bottomRight = "bottom_right"

    var phrase: String {
        switch self {
        case .left: return "on the left half"
        case .right: return "on the right half"
        case .top: return "on the top half"
        case .bottom: return "on the bottom half"
        case .full: return "full size"
        case .center: return "in the centre"
        case .leftThird: return "in the left third"
        case .middleThird: return "in the middle third"
        case .rightThird: return "in the right third"
        case .leftTwoThirds: return "on the left two thirds"
        case .rightTwoThirds: return "on the right two thirds"
        case .topLeft: return "in the top-left quarter"
        case .topRight: return "in the top-right quarter"
        case .bottomLeft: return "in the bottom-left quarter"
        case .bottomRight: return "in the bottom-right quarter"
        }
    }
}

struct AppsStep: Equatable {
    var action: AppsAction
    var app: String
    var position: AppsPosition?
}

struct AppsPlan: Equatable {
    var summary: String
    var steps: [AppsStep]
}

struct AppsParseResult: Equatable {
    var plan: AppsPlan?
    var dropped: [AgentDroppedStep] = []
    var error: String?

    var isValid: Bool { plan != nil && error == nil }
}

enum AppsPlanParser {
    static let maxSteps = 12

    static var schema: [String: Any] {
        let step: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["action", "app"],
            "properties": [
                "action": ["type": "string", "enum": AppsAction.allCases.map(\.rawValue)],
                "app": ["type": "string"],
                "position": ["type": "string", "enum": AppsPosition.allCases.map(\.rawValue)]
            ]
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["summary", "steps"],
            "properties": [
                "summary": ["type": "string"],
                "steps": ["type": "array", "maxItems": maxSteps, "items": step]
            ]
        ]
    }

    static func parse(_ raw: String) -> AppsParseResult {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The continuation of a `{` prefill.
        if !text.hasPrefix("{"), !text.hasPrefix("```"), text.hasPrefix("\"") { text = "{" + text }
        let json = ClaudeAPI.jsonObjectText(text)
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return AppsParseResult(error: "not JSON")
        }
        guard let rawSteps = object["steps"] as? [Any] else { return AppsParseResult(error: "no steps") }
        guard rawSteps.count <= maxSteps else { return AppsParseResult(error: "more than \(maxSteps) steps") }
        var steps: [AppsStep] = []
        var dropped: [AgentDroppedStep] = []
        for (index, value) in rawSteps.enumerated() {
            guard let item = value as? [String: Any] else {
                dropped.append(AgentDroppedStep(index: index, reason: "not a step"))
                continue
            }
            guard let actionText = item["action"] as? String,
                  let action = AppsAction(rawValue: actionText.lowercased()) else {
                dropped.append(AgentDroppedStep(index: index, reason: "unknown action"))
                continue
            }
            let app = (item["app"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !app.isEmpty, app.count <= 80 else {
                dropped.append(AgentDroppedStep(index: index, reason: "no app named"))
                continue
            }
            var position: AppsPosition?
            if let positionText = item["position"] as? String, !positionText.isEmpty {
                guard let parsed = AppsPosition(rawValue: positionText.lowercased()) else {
                    dropped.append(AgentDroppedStep(index: index, reason: "unknown position \"\(positionText)\""))
                    continue
                }
                position = parsed
            }
            if action == .arrange, position == nil { position = .full }
            steps.append(AppsStep(action: action, app: app, position: action == .arrange ? position : nil))
        }
        let summary = (object["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AppsParseResult(plan: AppsPlan(summary: String(summary.prefix(300)), steps: steps), dropped: dropped)
    }
}

// MARK: - Prompt

enum AppsAgentPrompt {
    static func system(replyLanguage: String) -> String {
        """
        You plan app and window actions on a Mac for Bibbles. Reply with JSON only:
        {"summary":"<one short sentence>","steps":[{"action":"<action>","app":"<app name>","position":"<position>"}]}
        Actions:
        - open: launch the app (or bring it to the front).
        - quit: quit the app normally (it may ask to save).
        - hide: hide the app (Command-H).
        - show: unhide the app and bring it to the front.
        - minimize: minimize all of the app's windows to the Dock.
        - arrange: move and resize the app's front window. Needs "position". Opens the app first if it isn't running.
        Positions: \(AppsPosition.allCases.map(\.rawValue).joined(separator: ", ")).
        Rules:
        - Use app names exactly as listed under Running apps or Installed apps. Never invent an app.
        - "side by side" with two apps: left and right. Three apps: left_third, middle_third, right_third. Four apps: the quarters.
        - "X on the left, Y on the right" needs no separate open steps: arrange opens them.
        - "quit everything except X" or "close all apps": one quit step per running app except X, Finder and Bibbles.
        - "focus on X" or "hide the rest": show X, then hide every other running app except Finder and Bibbles.
        - Never quit or hide Bibbles. Never quit Finder.
        - At most \(AppsPlanParser.maxSteps) steps. If the request is not about apps or windows, reply with no steps.
        - summary: what will happen, in one short sentence. \(replyLanguage)
        """
    }

    static func user(request: String, running: [String], installed: [String], frontmost: String?) -> String {
        var lines = ["Request: \(request)"]
        if let frontmost { lines.append("Front app: \(frontmost)") }
        lines.append("Running apps: " + (running.isEmpty ? "none" : running.joined(separator: ", ")))
        lines.append("Installed apps: " + installed.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }
}

// MARK: - Apps on this Mac

/// One app the agent can act on: running now, or installed.
struct AppsTarget: Equatable {
    let name: String
    let bundleID: String?
    let url: URL?
    let isRunning: Bool
    let isHidden: Bool
    var processID: pid_t? = nil
}

/// What is running and installed right now (names only go to the planner).
struct AppsSnapshot: Equatable {
    var running: [AppsTarget]
    var installed: [AppsTarget]
    var frontmost: String?

    static let protectedBundleIDs: Set<String> = ["com.apple.finder", "com.apple.loginwindow", "com.apple.dock",
                                                  "com.apple.systemuiserver", "com.apple.controlcenter"]

    /// Regular apps with a Dock icon, never Bibbles itself.
    @MainActor
    static func current(liveNames: Set<String>? = nil) -> AppsSnapshot {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
            .filter { $0.bundleIdentifier == nil || $0.bundleIdentifier != ownBundle }
            .compactMap { app -> AppsTarget? in
                guard let name = app.localizedName, !name.isEmpty else { return nil }
                return AppsTarget(name: name, bundleID: app.bundleIdentifier, url: app.bundleURL,
                                  isRunning: true, isHidden: app.isHidden, processID: app.processIdentifier)
            }
        var seen = Set(running.map { AppLauncher.normalized($0.name) })
        var installed: [AppsTarget] = []
        var urls = AppLauncher.installedApps()
        // Launch Services also sees system apps omitted by directory enumeration.
        if let liveNames {
            for (name, id) in ["safari": "com.apple.Safari", "notes": "com.apple.Notes",
                               "finder": "com.apple.finder", "googlechrome": "com.google.Chrome",
                               "visualstudiocode": "com.microsoft.VSCode"] where liveNames.contains(name) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { urls.append(url) }
            }
        }
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            let key = AppLauncher.normalized(name)
            guard !key.isEmpty, !key.hasPrefix("bibbles") else { continue }
            if let liveNames {
                guard liveNames.contains(key) else { continue }
                // Safari can be running from the system Cryptex behind /Applications/Safari.app.
                let canonical = url.resolvingSymlinksInPath().path
                guard !running.contains(where: { $0.url?.resolvingSymlinksInPath().path == canonical }),
                      !installed.contains(where: { $0.url?.resolvingSymlinksInPath().path == canonical }) else { continue }
            } else if seen.contains(key) { continue }
            seen.insert(key)
            installed.append(AppsTarget(name: name, bundleID: Bundle(url: url)?.bundleIdentifier, url: url,
                                        isRunning: false, isHidden: false))
        }
        installed.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let front = NSWorkspace.shared.frontmostApplication
        let frontmost = front?.processIdentifier == ownPID ? nil : front?.localizedName
        return AppsSnapshot(running: running, installed: installed, frontmost: frontmost)
    }

    /// Best match for a planned name: running apps first, then installed ones.
    func target(named name: String) -> AppsTarget? {
        let wanted = AppLauncher.normalized(name)
        guard !wanted.isEmpty else { return nil }
        for list in [running, installed] {
            let named = list.map { ($0, AppLauncher.normalized($0.name)) }
            if let exact = named.first(where: { $0.1 == wanted }) { return exact.0 }
        }
        for list in [running, installed] {
            let named = list.map { ($0, AppLauncher.normalized($0.name)) }
            if let prefix = named.filter({ $0.1.hasPrefix(wanted) }).min(by: { $0.1.count < $1.1.count }) { return prefix.0 }
        }
        return nil
    }
}

// MARK: - Preview

struct AppsOperation: Identifiable, Equatable {
    let id = UUID()
    let action: AppsAction
    let target: AppsTarget
    let position: AppsPosition?

    var description: String {
        let name = target.name
        switch action {
        case .open: return target.isRunning ? "Bring \(name) to the front" : "Open \(name)"
        case .quit: return "Quit \(name)"
        case .hide: return "Hide \(name)"
        case .show: return target.isRunning ? "Show \(name)" : "Open \(name)"
        case .minimize: return "Minimize \(name)'s windows"
        case .arrange:
            let place = (position ?? .full).phrase
            return target.isRunning ? "Put \(name) \(place)" : "Open \(name) and put it \(place)"
        }
    }

    var symbol: String {
        switch action {
        case .open, .show: return "arrow.up.forward.app"
        case .quit: return "xmark.app"
        case .hide: return "eye.slash"
        case .minimize: return "arrow.down.right.and.arrow.up.left"
        case .arrange: return "rectangle.split.2x1"
        }
    }

    var needsAccessibility: Bool { action == .minimize || action == .arrange }
}

struct AppsPreview: Equatable {
    var operations: [AppsOperation] = []
    var dropped: [AgentDroppedStep] = []
    var isEmpty: Bool { operations.isEmpty }
}

/// Planned steps → checked operations. Unsafe or impossible steps are dropped with a reason.
enum AppsPlanApplier {
    static func apply(_ plan: AppsPlan, to snapshot: AppsSnapshot, dropped: [AgentDroppedStep] = []) -> AppsPreview {
        var preview = AppsPreview(dropped: dropped)
        var arranged = Set<String>()
        for (index, step) in plan.steps.enumerated() {
            func drop(_ reason: String) { preview.dropped.append(AgentDroppedStep(index: index, reason: reason)) }
            let key = AppLauncher.normalized(step.app)
            if key.hasPrefix("bibbles") { drop("Bibbles never acts on itself"); continue }
            guard let target = snapshot.target(named: step.app) else { drop("\"\(step.app)\" isn't installed"); continue }
            let protected = target.bundleID.map { AppsSnapshot.protectedBundleIDs.contains($0) } ?? false
            switch step.action {
            case .quit:
                if protected { drop("\(target.name) always stays open"); continue }
                if !target.isRunning { drop("\(target.name) isn't open"); continue }
            case .hide, .minimize:
                if !target.isRunning { drop("\(target.name) isn't open"); continue }
                if step.action == .hide, target.bundleID == "com.apple.dock" { drop("can't hide the Dock"); continue }
            case .open, .show:
                if !target.isRunning, target.url == nil { drop("can't find where \(target.name) is installed"); continue }
            case .arrange:
                if !target.isRunning, target.url == nil { drop("can't find where \(target.name) is installed"); continue }
                // One place per app: the last arrange wins would be confusing, so keep the first.
                if arranged.contains(key) { drop("\(target.name) is already placed"); continue }
                arranged.insert(key)
            }
            preview.operations.append(AppsOperation(action: step.action, target: target, position: step.position))
        }
        return preview
    }
}

// MARK: - Window geometry

enum WindowLayout {
    /// The window frame for a position, in AppKit coordinates (origin bottom-left).
    static func frame(for position: AppsPosition, in visible: CGRect) -> CGRect {
        let x = visible.minX, y = visible.minY, w = visible.width, h = visible.height
        let rect: CGRect
        switch position {
        case .full: rect = visible
        case .left: rect = CGRect(x: x, y: y, width: w / 2, height: h)
        case .right: rect = CGRect(x: x + w / 2, y: y, width: w / 2, height: h)
        case .top: rect = CGRect(x: x, y: y + h / 2, width: w, height: h / 2)
        case .bottom: rect = CGRect(x: x, y: y, width: w, height: h / 2)
        case .center: rect = CGRect(x: x + w * 0.15, y: y + h * 0.1, width: w * 0.7, height: h * 0.8)
        case .leftThird: rect = CGRect(x: x, y: y, width: w / 3, height: h)
        case .middleThird: rect = CGRect(x: x + w / 3, y: y, width: w / 3, height: h)
        case .rightThird: rect = CGRect(x: x + w * 2 / 3, y: y, width: w / 3, height: h)
        case .leftTwoThirds: rect = CGRect(x: x, y: y, width: w * 2 / 3, height: h)
        case .rightTwoThirds: rect = CGRect(x: x + w / 3, y: y, width: w * 2 / 3, height: h)
        case .topLeft: rect = CGRect(x: x, y: y + h / 2, width: w / 2, height: h / 2)
        case .topRight: rect = CGRect(x: x + w / 2, y: y + h / 2, width: w / 2, height: h / 2)
        case .bottomLeft: rect = CGRect(x: x, y: y, width: w / 2, height: h / 2)
        case .bottomRight: rect = CGRect(x: x + w / 2, y: y, width: w / 2, height: h / 2)
        }
        return rect.integral
    }

    /// AppKit frame → Accessibility frame (origin top-left of the main display, y down).
    static func accessibilityFrame(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// Reading and moving other apps' windows through Accessibility.
@MainActor
enum AppWindows {
    static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }

    /// The window to place: the focused one, the main one, else the first.
    static func frontWindow(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value,
               CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        return windows(of: pid).first
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// Size, position, then size again: some apps clamp the size to the
    /// display the window was on before it moved.
    @discardableResult
    static func setFrame(_ window: AXUIElement, _ frame: CGRect) -> Bool {
        var size = frame.size
        var point = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size), let pointValue = AXValueCreate(.cgPoint, &point) else { return false }
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pointValue) == .success
        let sized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue) == .success
        return moved || sized
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    @discardableResult
    static func setFullScreen(_ window: AXUIElement, _ fullScreen: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString,
                                     (fullScreen ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
    }

    /// Within a few points (apps round sizes to their own steps).
    nonisolated static func isClose(_ a: CGRect, to b: CGRect, tolerance: CGFloat = 24) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
            abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    @discardableResult
    static func setMinimized(_ window: AXUIElement, _ minimized: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString,
                                     (minimized ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef) == .success
    }

    /// The display under the pointer (where "left half" means something to the user).
    static var targetScreen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
}

// MARK: - Execute and undo

/// How to put one thing back. Kept in memory only, for 30 minutes.
enum AppsUndoStep {
    case quitLaunchedApp(NSRunningApplication)
    case relaunch(URL)
    case unhide(bundleID: String)
    case hide(bundleID: String)
    case restoreFrame(window: AXUIElement, frame: CGRect)
    case unminimize(AXUIElement)
    case minimize(AXUIElement)
}

struct AppsResult {
    var done = 0
    var total = 0
    var stopped = false
    var problems: [String] = []
    var undoSteps: [AppsUndoStep] = []
    var finished = Date()
    var milliseconds = 0

    static let undoWindow: TimeInterval = 30 * 60
    func undoAvailable(now: Date = Date()) -> Bool {
        !undoSteps.isEmpty && now.timeIntervalSince(finished) < Self.undoWindow
    }
}

@MainActor
final class AppsExecutor {
    private(set) var stopRequested = false
    /// How long to wait for a launched app's first window, or for a quit.
    static let waitLimit: TimeInterval = 6

    func stop() { stopRequested = true }

    func run(_ operations: [AppsOperation], progress: (Int, Int) -> Void) async -> AppsResult {
        let started = Date()
        var result = AppsResult(total: operations.count)
        var arranged: [NSRunningApplication] = []
        for operation in operations {
            if stopRequested || Task.isCancelled { result.stopped = true; break }
            do {
                if let app = try await perform(operation, into: &result), operation.action == .arrange {
                    arranged.append(app)
                }
                result.done += 1
            } catch is CancellationError {
                result.stopped = true
                break
            } catch {
                result.problems.append("\(operation.target.name): \(error.localizedDescription)")
            }
            progress(result.done, operations.count)
        }
        // Arranged windows end up in front, in the order they were placed.
        for app in arranged where !stopRequested && !Task.isCancelled && !app.isTerminated { _ = app.activate(options: []) }
        result.finished = Date()
        result.milliseconds = Int(result.finished.timeIntervalSince(started) * 1000)
        return result
    }

    private func perform(_ operation: AppsOperation, into result: inout AppsResult) async throws -> NSRunningApplication? {
        let target = operation.target
        switch operation.action {
        case .open:
            let app = try await launchOrFind(target, into: &result)
            try checkStop()
            if app.isHidden { _ = app.unhide() }
            _ = app.activate(options: [])
            return app
        case .show:
            let app = try await launchOrFind(target, into: &result)
            try checkStop()
            if app.isHidden {
                _ = app.unhide()
                if let id = app.bundleIdentifier { result.undoSteps.append(.hide(bundleID: id)) }
            }
            _ = app.activate(options: [])
            return app
        case .quit:
            guard let app = running(target) else { return nil }
            let url = app.bundleURL
            guard app.terminate() else { throw AppsAgentError("didn't accept Quit") }
            if await waitUntil({ app.isTerminated }) {
                if let url { result.undoSteps.append(.relaunch(url)) }
            } else {
                throw AppsAgentError("is asking something first (maybe to save). Answer it in the app")
            }
            return nil
        case .hide:
            guard let app = running(target), !app.isHidden else { return nil }
            _ = app.hide()
            if let id = app.bundleIdentifier { result.undoSteps.append(.unhide(bundleID: id)) }
            return nil
        case .minimize:
            guard AXIsProcessTrusted() else { throw AppsAgentError.accessibility }
            guard let app = running(target) else { return nil }
            for window in AppWindows.windows(of: app.processIdentifier) where !AppWindows.isMinimized(window) {
                if AppWindows.setMinimized(window, true) { result.undoSteps.append(.unminimize(window)) }
            }
            return nil
        case .arrange:
            guard AXIsProcessTrusted() else { throw AppsAgentError.accessibility }
            let app = try await launchOrFind(target, into: &result)
            try checkStop()
            if app.isHidden { _ = app.unhide() }
            _ = app.activate(options: [])
            var window = await waitForWindow(of: app)
            try checkStop()
            if window == nil, let url = app.bundleURL ?? target.url {
                // Running with no window open (Safari, Brave after closing the
                // last window): opening the app again asks it for a new window.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                window = await waitForWindow(of: app)
            }
            try checkStop()
            guard let window else { throw AppsAgentError("has no window to place") }
            if AppWindows.isMinimized(window) {
                AppWindows.setMinimized(window, false)
                result.undoSteps.append(.minimize(window))
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            try checkStop()
            if AppWindows.isFullScreen(window) {
                // A full-screen window lives in its own Space and ignores moves.
                AppWindows.setFullScreen(window, false)
                _ = await waitUntil({ !AppWindows.isFullScreen(window) })
                try? await Task.sleep(nanoseconds: 900_000_000)  // the exit animation
            }
            try checkStop()
            guard let screen = AppWindows.targetScreen else { throw AppsAgentError("no display found") }
            if let old = AppWindows.frame(of: window) { result.undoSteps.append(.restoreFrame(window: window, frame: old)) }
            let frame = WindowLayout.frame(for: operation.position ?? .full, in: screen.visibleFrame)
            let wanted = WindowLayout.accessibilityFrame(frame, primaryHeight: AppWindows.primaryHeight)
            // A window that is still opening can put itself back where it was,
            // so place it, look, and place it again until it stays.
            var placed = false
            for _ in 0..<4 {
                try checkStop()
                AppWindows.setFrame(window, wanted)
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let now = AppWindows.frame(of: window), AppWindows.isClose(now, to: wanted) { placed = true; break }
            }
            if !placed {
                // Some apps keep a minimum width: being at the right place is enough.
                guard let now = AppWindows.frame(of: window),
                      abs(now.minX - wanted.minX) < 40, abs(now.minY - wanted.minY) < 40 else {
                    throw AppsAgentError("didn't let Bibbles move its window")
                }
            }
            return app
        }
    }

    /// The app's window, waiting a moment for a freshly launched one.
    private func waitForWindow(of app: NSRunningApplication) async -> AXUIElement? {
        if let window = AppWindows.frontWindow(of: app.processIdentifier) { return window }
        _ = await waitUntil({ AppWindows.frontWindow(of: app.processIdentifier) != nil })
        return AppWindows.frontWindow(of: app.processIdentifier)
    }

    private func running(_ target: AppsTarget) -> NSRunningApplication? {
        if let pid = target.processID {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.bundleIdentifier == target.bundleID, app.bundleURL == target.url else { return nil }
            return app
        }
        if let id = target.bundleID {
            return NSRunningApplication.runningApplications(withBundleIdentifier: id).first { !$0.isTerminated }
        }
        return NSWorkspace.shared.runningApplications.first { $0.localizedName == target.name && !$0.isTerminated }
    }

    /// The running app, or launches it (and remembers to quit it on Undo).
    private func launchOrFind(_ target: AppsTarget, into result: inout AppsResult) async throws -> NSRunningApplication {
        if let app = running(target) { return app }
        guard target.processID == nil else { throw AppsAgentError("the selected app instance has closed") }
        guard let url = target.url else { throw AppsAgentError("isn't installed") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app: NSRunningApplication
        do {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } catch {
            throw AppsAgentError("didn't open (\(error.localizedDescription))")
        }
        result.undoSteps.append(.quitLaunchedApp(app))
        _ = await waitUntil({ app.isFinishedLaunching })
        return app
    }

    private func checkStop() throws {
        if stopRequested || Task.isCancelled { throw CancellationError() }
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(Self.waitLimit)
        while Date() < deadline {
            if stopRequested || Task.isCancelled { return false }
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return condition()
    }

    /// Puts things back, newest first.
    static func undo(_ steps: [AppsUndoStep]) async {
        for step in steps.reversed() {
            switch step {
            case .quitLaunchedApp(let app):
                if !app.isTerminated { _ = app.terminate() }
            case .relaunch(let url):
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            case .unhide(let id):
                NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { _ = $0.unhide() }
            case .hide(let id):
                NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { _ = $0.hide() }
            case .restoreFrame(let window, let frame):
                AppWindows.setFrame(window, frame)
            case .unminimize(let window):
                AppWindows.setMinimized(window, false)
            case .minimize(let window):
                AppWindows.setMinimized(window, true)
            }
        }
    }
}

struct AppsAgentError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let accessibility = AppsAgentError(
        "needs Accessibility access to move windows: System Settings → Privacy & Security → Accessibility → turn on Bibbles")
}

// MARK: - Recognising a request (robot task box)

enum AppsAgentDetector {
    static let phrases = ["side by side", "split screen", "split view", "left half", "right half", "top half", "bottom half",
                          "left side", "right side", "left third", "right third", "two thirds", "half the screen",
                          "half of the screen", "arrange", "tile the", "tile my", "workspace", "window", "maximize", "maximise",
                          "minimize", "minimise", "quit all", "quit everything", "close all apps", "close all my apps",
                          "close everything", "hide all", "hide everything", "hide the rest", "hide other",
                          "nebeneinander", "lado a lado", "côte à côte", "cote a cote", "saath mein", "aadha", "adha"]

    static func isRequest(_ text: String) -> Bool {
        let folded = " " + ToolGateText.fold(text) + " "
        return phrases.contains { folded.contains(ToolGateText.fold($0)) }
    }
}

// MARK: - Session

/// One Apps agent run: plan (the one AI call) → check → preview → Start → run (Stop) → Done · Undo.
/// Nothing happens to apps or windows before the user presses Start.
@MainActor
final class AppsAgentSession: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case planning
        case preview
        case running(done: Int, total: Int)
        case stopping
        case done
        case undoing
        case undone
        case failed(String)
    }

    static let label = "Apps & windows"

    let id = UUID()
    let request: AgentRequest
    let layer: String
    private let fromLive: Bool

    @Published private(set) var phase: Phase = .planning
    @Published private(set) var preview = AppsPreview()
    @Published private(set) var planSummary = ""
    @Published private(set) var resultSummary = ""
    @Published private(set) var canUndo = false
    /// "Haiku 5.5 · small task": the model that planned it, shown when it's done (testing).
    @Published private(set) var modelNote: String?

    private var result: AppsResult?
    private var executor: AppsExecutor?
    private var work: Task<Void, Never>?
    private var log = AgentLogEntry()

    var onFinished: ((String) -> Void)?
    var onUndone: ((String) -> Void)?

    init(text: String, layer: String = "keyword", fromLive: Bool = false) {
        self.fromLive = fromLive
        request = AgentRequest(text: text)
        self.layer = layer
    }

    var progressText: String {
        if case let .running(done, total) = phase { return "Step \(min(done + 1, total)) of \(total)…" }
        return ""
    }

    /// The preview needs Accessibility for window steps: say so before Start.
    var accessibilityWarning: String? {
        guard preview.operations.contains(where: \.needsAccessibility), !AXIsProcessTrusted() else { return nil }
        return "Moving and minimizing windows needs Accessibility access: System Settings → Privacy & Security → Accessibility → Bibbles."
    }

    func start(localPlan: LiveAppPlan? = nil) {
        work?.cancel()
        phase = .planning
        log = AgentLogEntry(route: "agent_apps", layer: layer)
        if fromLive, let localPlan {
            planSummary = localPlan.summary
            preview = localPlan.preview
            log.stepsPlanned = preview.operations.count
            log.stepsValid = preview.operations.count
            log.plannerModel = "local-apps"
            modelNote = "On this Mac"
            phase = .preview
            confirm()
            return
        }
        let text = request.text
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard LocalMode.isOn else { throw AgentError.needsLocalMode }
                let snapshot = AppsSnapshot.current()
                self.log.filesScanned = snapshot.running.count
                let planStarted = Date()
                // Jev sizes the task; the size picks the planner (medium thinking).
                let sizing = AgentSize.isOn ? await AgentSizer.size(for: text) : nil
                try Task.checkCancellation()
                let models = sizing?.size.models ?? [ModelCatalog.selected(.agentPlanner), ModelCatalog.selected(.agentBackup)]
                let user = AppsAgentPrompt.user(request: text, running: snapshot.running.map(\.name),
                                                installed: snapshot.installed.prefix(400).map(\.name),
                                                frontmost: snapshot.frontmost)
                let (reply, parsed) = try await AgentPlanner.planned(
                    system: AppsAgentPrompt.system(replyLanguage: ToolGate.replyLanguageRule), user: user,
                    models: models, schema: AppsPlanParser.schema, schemaName: "apps_plan",
                    maxTokens: 900, timeLimit: 8, effort: sizing?.size.thinking,
                    session: .shared) { raw -> AppsParseResult? in
                        let parsed = AppsPlanParser.parse(raw)
                        return parsed.isValid ? parsed : nil
                    }
                try Task.checkCancellation()
                self.log.planMilliseconds = Int(Date().timeIntervalSince(planStarted) * 1000)
                self.log.plannerModel = reply.model.id + (reply.usedBackup ? " (backup)" : "")
                self.log.estimatedCost = reply.estimatedCost
                self.modelNote = sizing.map { AgentSizing.note(model: reply.model, size: $0.size, backup: reply.usedBackup) }
                    ?? reply.model.name
                guard let plan = parsed.plan else { throw AgentError.planFailed("invalid plan") }
                let preview = AppsPlanApplier.apply(plan, to: snapshot, dropped: parsed.dropped)
                self.log.stepsPlanned = plan.steps.count + parsed.dropped.count
                self.log.stepsDropped = preview.dropped.count
                self.log.stepsValid = preview.operations.count
                self.planSummary = plan.summary
                self.preview = preview
                if preview.isEmpty, plan.steps.isEmpty, parsed.dropped.isEmpty {
                    throw AgentError.planFailed("that isn't something to do with apps or windows")
                }
                self.phase = .preview
                // Opening, hiding and arranging run straight away; quitting apps always waits for Start.
                if (self.fromLive || !AgentSettings.askBeforeStart), !preview.isEmpty, !preview.operations.contains(where: { $0.action == .quit }) {
                    self.confirm()
                }
            } catch is CancellationError {
                return
            } catch {
                self.phase = .failed(error.localizedDescription)
                AgentLog.shared.record(self.log)
            }
        }
    }

    /// Start: the only way anything happens.
    func confirm() {
        guard phase == .preview, !preview.isEmpty else { return }
        let executor = AppsExecutor()
        self.executor = executor
        let operations = preview.operations
        phase = .running(done: 0, total: operations.count)
        work = Task { [weak self] in
            let result = await executor.run(operations) { done, total in
                self?.progressChanged(done, total)
            }
            self?.finish(result)
        }
    }

    private func progressChanged(_ done: Int, _ total: Int) {
        guard case .running = phase else { return }
        phase = .running(done: done, total: total)
    }

    /// Stop: the current step finishes, then it halts.
    func stop() {
        guard case .running = phase else { return }
        executor?.stop()
        phase = .stopping
    }

    private func finish(_ result: AppsResult) {
        self.result = result
        var summary: String
        if result.stopped {
            summary = "Stopped after \(result.done) of \(result.total) steps."
        } else if result.problems.isEmpty {
            summary = planSummary.isEmpty ? "Done: \(result.done) step\(result.done == 1 ? "" : "s")." : planSummary
        } else {
            summary = "Did \(result.done) of \(result.total) steps."
        }
        if !result.problems.isEmpty { summary += " " + result.problems.prefix(3).joined(separator: ". ") + "." }
        resultSummary = summary
        canUndo = result.undoAvailable()
        phase = .done
        log.executeMilliseconds = result.milliseconds
        log.stopped = result.stopped
        AgentLog.shared.record(log)
        onFinished?(summary)
    }

    // MARK: Voice

    func handle(_ command: AgentVoiceCommand) -> Bool {
        switch (command, phase) {
        case (.proceed, .preview):
            guard !preview.isEmpty else { return false }
            confirm()
            return true
        case (.stop, .running):
            stop()
            return true
        case (.stop, .planning), (.stop, .preview):
            cancel()
            phase = .failed("Stopped. Nothing was changed.")
            return true
        default:
            return false
        }
    }

    // MARK: Undo

    var undoAvailable: Bool { canUndo && (result?.undoAvailable() ?? false) }

    func undo() {
        guard undoAvailable, let steps = result?.undoSteps else { canUndo = false; return }
        phase = .undoing
        canUndo = false
        let entryDate = log.date
        work = Task { [weak self] in
            await AppsExecutor.undo(steps)
            guard let self else { return }
            self.phase = .undone
            AgentLog.shared.markUndone(at: entryDate)
            self.onUndone?("Put your apps and windows back.")
        }
    }

    /// Cancel before Start: nothing has changed.
    func cancel() {
        work?.cancel()
        executor?.stop()
    }
}
#endif

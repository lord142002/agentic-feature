import AppKit
import ApplicationServices

enum WindowGuideRequest: Equatable {
    case inspect
    case find(String)
    case findNumber(Int)

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".?!"))
        if ["/window", "inspect this window", "what controls are in this window"].contains(phrase) {
            self = .inspect
            return
        }
        if phrase.range(of: #"^(?:/find\s+#|find control number\s+)[0-9]+$"#, options: .regularExpression) != nil {
            let number = phrase.split(whereSeparator: { $0 == "#" || $0.isWhitespace }).last.flatMap { Int($0) }
            self = .findNumber(number ?? 0)
            return
        }
        let pattern = #"^(?:/find(?=\s|$)|find the control named\s+)"#
        guard let prefix = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        var label = text[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("/") { label = label.trimmingCharacters(in: CharacterSet(charactersIn: ".?!")) }
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        self = .find(label)
    }
}

enum WindowGuideError: LocalizedError, Equatable {
    case permission, noWindow, windowChanged, missingLabel, incomplete, noMatch, ambiguous, obscured, expiredList, invalidNumber

    var errorDescription: String? {
        switch self {
        case .permission: return "Enable Bibbles in Privacy & Security → Accessibility to inspect the window."
        case .noWindow: return "Focus the app window you want to inspect, then open Bibbles again."
        case .windowChanged: return "The original window changed. Focus the window you want and ask again."
        case .missingLabel: return "Use /find followed by the exact name of a control in the window."
        case .incomplete: return "Bibbles couldn’t find that name among the controls it checked. Bring the control into view and try its exact label, or ask where it is on screen."
        case .noMatch: return "No control with that exact Accessibility name was found in the window."
        case .ambiguous: return "More than one control has that name. Use screen guidance to point to the area you mean."
        case .obscured: return "The control is clipped, covered, or outside a display. Bring it fully into view and ask again."
        case .expiredList: return "Open Window again to refresh the numbered controls for this window."
        case .invalidNumber: return "Use a number shown in the latest Window list."
        }
    }
}

struct WindowGuideObservation {
    let controls: [ScreenControlAnchor]
    let complete: Bool
    var listedControls: ArraySlice<ScreenControlAnchor> { controls.prefix(7) }

    /// A partial observation can guide the user to a verified control.
    /// Callers report its limited scope and use this only to draw a highlight.
    func matchingControl(named name: String) throws -> ScreenControlAnchor {
        let matches = controls.filter { $0.label.caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count <= 1 else { throw WindowGuideError.ambiguous }
        guard let match = matches.first else { throw complete ? WindowGuideError.noMatch : WindowGuideError.incomplete }
        return match
    }

    func summary(appName: String) -> String {
        guard !controls.isEmpty else {
            return complete ? "No named controls were exposed in the \(appName) window."
                : "Bibbles couldn’t read named controls in the \(appName) window."
        }
        let sample = listedControls.enumerated().map { "[\($0.offset + 1)] \($0.element.label)" }.joined(separator: " · ")
        let more = controls.count > 7 || !complete ? " This is a partial list." : ""
        return "Named controls in \(appName): \(sample).\(more) Use /find # and the number to highlight one."
    }
}

struct NumberedWindowControls {
    let controls: ArraySlice<ScreenControlAnchor>
    let expiresAt: TimeInterval

    func control(number: Int, now: TimeInterval) throws -> ScreenControlAnchor {
        guard now < expiresAt else { throw WindowGuideError.expiredList }
        guard number > 0, number <= controls.count else { throw WindowGuideError.invalidNumber }
        return controls[controls.startIndex + number - 1]
    }
}

/// Read-only scope captured from an external app immediately before Bibbles takes focus.
struct WindowGuideTarget {
    let pid: pid_t
    let appName: String
    private let app: AXUIElement
    private let window: AXUIElement

    @MainActor
    static func capture() throws -> Self {
        guard AXIsProcessTrusted() else { throw WindowGuideError.permission }
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
            throw WindowGuideError.noWindow
        }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = try focusedWindow(in: app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == front.processIdentifier else {
            throw WindowGuideError.noWindow
        }
        return Self(pid: front.processIdentifier, appName: front.localizedName ?? "the current app", app: app, window: window)
    }

    private static func focusedWindow(in app: AXUIElement) throws -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
        if status == .apiDisabled { throw WindowGuideError.permission }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    func verifyWindow() throws {
        guard AXIsProcessTrusted() else { throw WindowGuideError.permission }
        guard let current = try Self.focusedWindow(in: app), CFEqual(current, window) else {
            throw WindowGuideError.windowChanged
        }
    }

    func matchesWindow(_ candidate: AXUIElement) -> Bool {
        CFEqual(window, candidate)
    }

    func matches(_ other: Self) -> Bool {
        pid == other.pid && CFEqual(window, other.window)
    }

    @MainActor
    func unsavedTextEdit() throws -> NSRunningApplication {
        let error = DesktopAgentError.observationFailed("Focus a blank, unsaved TextEdit document and try again.")
        guard let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated,
              application.bundleIdentifier == "com.apple.TextEdit" else { throw error }
        try verifyWindow()
        guard matchesUnsavedWindow(window) else { throw error }
        return application
    }

    func matchesUnsavedWindow(_ candidate: AXUIElement) -> Bool {
        guard CFEqual(window, candidate) else { return false }
        AXUIElementSetMessagingTimeout(candidate, 0.10)
        var document: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(candidate, kAXDocumentAttribute as CFString, &document)
        return Self.documentIsUnsaved(status: status, document: document as? String)
    }

    static func documentIsUnsaved(status: AXError, document: String?) -> Bool {
        (status == .noValue && document == nil) || (status == .success && document == "")
    }

    func observe(matching name: String? = nil) async throws -> WindowGuideObservation {
        let scan = Task.detached(priority: .userInitiated) { try scanWindow(matching: name) }
        return try await withTaskCancellationHandler(operation: { try await scan.value }, onCancel: { scan.cancel() })
    }

    private func scanWindow(matching name: String?) throws -> WindowGuideObservation {
        try verifyWindow()
        let budget = name == nil ? 180 : 850
        let deadline = ProcessInfo.processInfo.systemUptime + (name == nil ? 0.5 : 2.0)
        var pending = [window]
        var visited = Set<AXUIElement>()
        var controls: [ScreenControlAnchor] = []
        var complete = true
        var index = 0
        while index < pending.count {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { complete = false; break }
            let element = pending[index]
            index += 1
            guard visited.insert(element).inserted else { continue }
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { complete = false; continue }
            AXUIElementSetMessagingTimeout(element, 0.10)
            if let anchor = ScreenControlAnchor.namedControl(element, pid: pid, window: window, matching: name) {
                controls.append(anchor)
                if name != nil, controls.count == 2 { break }
            }
            var count: CFIndex = 0
            var attribute = kAXChildrenAttribute as CFString
            if name != nil,
               AXUIElementGetAttributeValueCount(element, kAXVisibleChildrenAttribute as CFString, &count) == .success,
               count > 0 {
                attribute = kAXVisibleChildrenAttribute as CFString
            }
            let status = AXUIElementGetAttributeValueCount(element, attribute, &count)
            if status == .apiDisabled { throw WindowGuideError.permission }
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, count >= 0 else { complete = false; continue }
            let room = min(count, budget - pending.count)
            if room < count { complete = false }
            guard room > 0 else { continue }
            var value: CFArray?
            guard AXUIElementCopyAttributeValues(element, attribute, 0, room, &value) == .success,
                  let children = value as? [AXUIElement], children.count == room else { complete = false; continue }
            pending.append(contentsOf: children)
        }
        try verifyWindow()
        return WindowGuideObservation(controls: controls, complete: complete)
    }
}

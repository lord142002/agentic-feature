import AppKit

struct ScreenTaskGuideRequest: Equatable {
    let goal: String

    static func isContinuation(_ text: String) -> Bool {
        let phrase = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["continue on screen", "show me the next step on screen", "guide me from here"].contains(phrase)
    }

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let actionGoal = DesktopAgentRequest.goal(in: text) {
            guard DesktopWorkflow(goal: actionGoal) == nil else { return nil }
            goal = actionGoal
            return
        }
        let phrase = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        guard phrase != "guide me from here" else { return nil }
        let prefix = #"^(?:/guide\b|(?:please\s+)?(?:guide me(?:\s+through)?|walk me through)\b)[\s.,:–—-]*"#
        guard let range = text.range(of: prefix, options: [.regularExpression, .caseInsensitive]) else { return nil }
        goal = String(text[range.upperBound...])
    }
}

/// A selected-window answer always has a refreshable view, even if the model found no target.
struct ScreenTaskGuidePresentation {
    let lesson: VisualExplanation
    let targets: [NormalizedRect?]

    init(answer: GroundedAnswer) {
        let steps = Array(answer.guideSteps.prefix(6))
        if steps.isEmpty {
            let explanation = answer.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            lesson = VisualExplanation(title: "Screen Guide", steps: [
                VisualExplanationStep(title: "Current screen",
                    explanation: explanation.isEmpty ? "Bibbles couldn’t find a next step on this screen." : String(explanation.prefix(800)),
                    strokes: [], labels: [])
            ])
            targets = [nil]
        } else {
            lesson = VisualExplanation(title: "Screen Guide", steps: steps.map { step in
                VisualExplanationStep(title: step.title, explanation: step.explanation.isEmpty ? step.title : step.explanation,
                                      strokes: [], labels: [])
            })
            targets = steps.map { answer.confidence >= 0.6 && !answer.refusesScreenAccess ? $0.target : nil }
        }
    }

    func continuationContext(goal: String, viewedStep: Int) -> String {
        let titles = lesson.steps.map(\.title).joined(separator: "\n")
        let viewed = lesson.steps.indices.contains(viewedStep) ? lesson.steps[viewedStep] : nil
        let viewedText = viewed.map { $0.title + "\n" + String($0.explanation.prefix(400)) } ?? ""
        return "Goal: " + goal + "\nEarlier guidance shown to the user:\n" + titles
            + "\nLast step viewed: " + viewedText
            + "\nViewing a step does not confirm it was done. Use the current window to determine progress."
    }
}

enum ScreenTaskGuideError: LocalizedError {
    case missingGoal, noWindow, changedWindow

    var errorDescription: String? {
        switch self {
        case .missingGoal: return "Describe the task you want help with. For example, “Guide me through exporting this document.”"
        case .noWindow: return "Open the app or website you want help with, then start Screen Guide again."
        case .changedWindow: return "The selected window changed. Focus the window you want help with, then start Screen Guide again."
        }
    }
}

/// The front document window before Bibbles takes focus. Only this window is captured.
struct ScreenTaskWindow: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let appName: String

    struct Surface {
        let id: CGWindowID
        let pid: pid_t
        let layer: Int
        let bounds: CGRect
    }

    @MainActor static func capture() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let window = selectedSurface(pid: app.processIdentifier, in: surfaces(),
                                           focusedFrame: focusedFrame(pid: app.processIdentifier)) else { return nil }
        return Self(pid: app.processIdentifier, id: window.id, appName: app.localizedName ?? "Current app")
    }

    /// Resolve Accessibility and WindowServer identity in one pass during a Live observation.
    @MainActor static func focusedBinding() -> (window: Self, accessibility: AXUIElement, bounds: CGRect)? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let accessibility = focusedWindow(pid: app.processIdentifier),
              let frame = ScreenControlAnchor.frame(of: accessibility),
              let surface = selectedSurface(pid: app.processIdentifier, in: surfaces(), focusedFrame: frame),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return nil }
        return (Self(pid: app.processIdentifier, id: surface.id, appName: app.localizedName ?? "Current app"),
                accessibility, surface.bounds)
    }

    /// A closed window may be replaced within the same process. A still
    /// existing window can be hidden, minimized or covered by a different task.
    @MainActor func replacementAfterClosing() -> Self? {
        guard let candidate = Self.capture(), candidate.pid == pid, candidate.id != id,
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              !windows.contains(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id })
        else { return nil }
        return candidate
    }

    func bounds() -> CGRect? {
        frontSurface(in: Self.surfaces(), focusedFrame: Self.focusedFrame(pid: pid))?.bounds
    }

    @MainActor func matches(_ descriptor: CaptureDescriptor, visibleTarget: CGRect? = nil) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard front == pid || front == getpid(), let top = NSScreen.screens.first?.frame.maxY else { return false }
        let surfaces = Self.surfaces()
        let focusedFrame = Self.focusedFrame(pid: pid)
        guard let window = frontSurface(in: surfaces, focusedFrame: focusedFrame),
              Self.flipped(window.bounds, primaryTop: top) == descriptor.cropRectInQuartzPoints else { return false }
        guard let visibleTarget else { return true }
        let target = Self.flipped(visibleTarget, primaryTop: top)
        return isVisible(target, in: surfaces, overlayPID: getpid(), focusedFrame: focusedFrame) { surface in
            self.isDockBackdrop(surface, at: CGPoint(x: target.midX, y: target.midY), primaryTop: top)
        }
    }

    /// Window-server surfaces are in front-to-back order and use top-left coordinates.
    func isVisible(_ target: CGRect, in surfaces: [Surface], overlayPID: pid_t, focusedFrame: CGRect? = nil,
                   isNonBlocking: (Surface) -> Bool = { _ in false }) -> Bool {
        guard AnnotationGeometry.isValid(target), let window = frontSurface(in: surfaces, focusedFrame: focusedFrame),
              window.bounds.contains(target) else { return false }
        return !surfaces.prefix(while: { $0.id != id }).contains { surface in
            surface.pid != overlayPID && AnnotationGeometry.isValid(surface.bounds.intersection(target))
                && !isNonBlocking(surface)
        }
    }

    /// Dock owns an invisible, display-sized surface in some full-screen Spaces.
    /// Ignore that surface only when Accessibility hits the selected window.
    @MainActor func isDockBackdrop(_ surface: Surface, at point: CGPoint, primaryTop: CGFloat) -> Bool {
        guard surface.layer == CGWindowLevelForKey(.dockWindow),
              NSRunningApplication(processIdentifier: surface.pid)?.bundleIdentifier == "com.apple.dock",
              NSScreen.screens.contains(where: { Self.flipped($0.frame, primaryTop: primaryTop) == surface.bounds }),
              let hit = ScreenControlAnchor.hitTest(point) else { return false }
        var owner: pid_t = 0
        guard AXUIElementGetPid(hit, &owner) == .success, owner == pid,
              let focused = Self.focusedWindow(pid: pid),
              let hitWindow = FormFieldScanner.element(hit, kAXWindowAttribute),
              CFEqual(focused, hitWindow) else { return false }
        return true
    }

    private func frontSurface(in surfaces: [Surface], focusedFrame: CGRect?) -> Surface? {
        guard let window = Self.selectedSurface(pid: pid, in: surfaces, focusedFrame: focusedFrame),
              window.id == id else { return nil }
        return window
    }

    /// Full-screen browsers can expose layer-zero toolbars and other auxiliary
    /// surfaces before the document. Match the focused AX window when available.
    static func selectedSurface(pid: pid_t, in surfaces: [Surface], focusedFrame: CGRect?) -> Surface? {
        let documents = surfaces.filter { $0.pid == pid && $0.layer == 0 }
        guard let focusedFrame else { return documents.first }
        let exact = documents.filter { $0.bounds == focusedFrame }
        if exact.count == 1 { return exact.first }
        guard exact.isEmpty else { return nil }
        let matches = documents.filter { surface in
            let frame = surface.bounds
            return abs(frame.minX - focusedFrame.minX) <= 1 && abs(frame.minY - focusedFrame.minY) <= 1
                && abs(frame.maxX - focusedFrame.maxX) <= 1 && abs(frame.maxY - focusedFrame.maxY) <= 1
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func focusedFrame(pid: pid_t) -> CGRect? {
        focusedWindow(pid: pid).flatMap(ScreenControlAnchor.frame(of:))
    }

    private static func focusedWindow(pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        return FormFieldScanner.element(app, kAXFocusedWindowAttribute)
    }

    static func flipped(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    @MainActor func focus() async throws {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard (foreground == pid || foreground == getpid()), bounds() != nil,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            throw ScreenTaskGuideError.changedWindow
        }
        if foreground != pid {
            app.activate(options: [])
            for _ in 0..<10 {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if front == pid { break }
                if front != getpid() { throw ScreenTaskGuideError.changedWindow }
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        try Task.checkCancellation()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, bounds() != nil else {
            throw ScreenTaskGuideError.changedWindow
        }
    }

    private static func surfaces() -> [Surface] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let id = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  AnnotationGeometry.isValid(bounds) else { return nil }
            return Surface(id: id, pid: pid, layer: layer, bounds: bounds)
        }
    }
}

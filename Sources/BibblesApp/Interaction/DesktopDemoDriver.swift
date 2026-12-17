import AppKit
import ApplicationServices

/// Binds an approved demo or scratch editor window to a short-lived AX session.
@MainActor
final class DesktopDemoDriver {
    private struct Target {
        let kind: DesktopDemoControl
        let element: AXUIElement
        let frame: CGRect
        let state: String
        var selectionMatches: Bool? = nil
        var webArea: AXUIElement? = nil
    }

    private let target: NSRunningApplication
    private let application: AXUIElement
    private let window: AXUIElement
    private let windowFrame: CGRect
    private let scratchDocument: URL?
    private let selectedTextEdit: WindowGuideTarget?
    private let workflow: DesktopWorkflow
    private let markerWindowNumber: () -> Int?
    private let showAction: (DesktopDemoControl, CGRect) -> Void
    private var observationID: UUID?
    private var references: [UUID: Target] = [:]

    init(target: NSRunningApplication, scratchDocument: URL? = nil, selectedTextEdit: WindowGuideTarget? = nil,
         workflow: DesktopWorkflow = .demo, markerWindowNumber: @escaping () -> Int?,
         showAction: @escaping (DesktopDemoControl, CGRect) -> Void) throws {
        guard AXIsProcessTrusted() else { throw FocusedTextInsertionError.accessibilityPermissionRequired }
        let pid = target.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        let trustedApp: Bool
        switch workflow {
        case .demo: trustedApp = target.bundleURL?.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath()
        case .textEdit:
            trustedApp = target.bundleIdentifier == "com.apple.TextEdit" && (scratchDocument != nil || selectedTextEdit?.pid == pid)
        case .chrome: trustedApp = target.bundleIdentifier == "com.google.Chrome" && scratchDocument != nil
        }
        guard pid != ProcessInfo.processInfo.processIdentifier, trustedApp,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw DesktopAgentError.unavailable }
        if workflow == .chrome {
            let manual = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            let enhanced = AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            if manual == .apiDisabled || enhanced == .apiDisabled {
                throw FocusedTextInsertionError.accessibilityPermissionRequired
            }
            Diagnostics.log("chromePractice", ["reason": "accessibility", "manual": manual.rawValue, "enhanced": enhanced.rawValue])
        }
        guard let window = try Self.focusedWindow(in: application),
              Self.matchesWindow(window, scratchDocument: scratchDocument, workflow: workflow, selectedTextEdit: selectedTextEdit),
              let frame = ScreenControlAnchor.frame(of: window) else { throw DesktopAgentError.unavailable }
        self.target = target
        self.application = application
        self.window = window
        windowFrame = frame
        self.scratchDocument = scratchDocument
        self.selectedTextEdit = selectedTextEdit
        self.workflow = workflow
        self.showAction = showAction
        self.markerWindowNumber = markerWindowNumber
    }

    var driver: DesktopAgent.Driver { .init(observe: observe, perform: perform) }

    private func requireWindow() throws {
        guard AXIsProcessTrusted() else { throw FocusedTextInsertionError.accessibilityPermissionRequired }
        guard !target.isTerminated,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
              let current = try Self.focusedWindow(in: application),
              CFEqual(current, window),
              Self.matchesWindow(current, scratchDocument: scratchDocument, workflow: workflow, selectedTextEdit: selectedTextEdit),
              ScreenControlAnchor.frame(of: current) == windowFrame
        else { throw DesktopAgentError.observationFailed("The authorized window lost focus or moved.") }
    }

    private static func focusedWindow(in application: AXUIElement) throws -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value)
        if status == .apiDisabled { throw FocusedTextInsertionError.accessibilityPermissionRequired }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func matchesWindow(_ window: AXUIElement, scratchDocument: URL?, workflow: DesktopWorkflow,
                                      selectedTextEdit: WindowGuideTarget?) -> Bool {
        if workflow == .chrome { return true }
        if let selectedTextEdit { return workflow == .textEdit && selectedTextEdit.matchesUnsavedWindow(window) }
        guard let scratchDocument else {
            return FormFieldScanner.string(window, kAXTitleAttribute) == DesktopDemoWindow.title
        }
        guard let value = FormFieldScanner.string(window, kAXDocumentAttribute) else { return false }
        let url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value)
        return url?.isFileURL == true
            && url?.resolvingSymlinksInPath() == scratchDocument.resolvingSymlinksInPath()
    }

    private func observe() throws -> DesktopAgentObservation {
        let target = try scan()
        let id = UUID()
        observationID = id
        references.removeAll()
        let ref = UUID()
        references[ref] = target
        let isNext = target.kind == .next
        let control = DesktopAgentObservation.Control(ref: ref, operation: target.kind,
            role: isNext ? "button" : "text field", label: isNext ? "Next" : workflow == .chrome ? "Practice field"
                : workflow == .textEdit ? "TextEdit document" : "Demo field", state: target.state)
        return .init(id: id, controls: [control], page: isNext ? 1 : 2, fieldMatches: target.state == "matches",
                     selectionMatches: target.selectionMatches)
    }

    private func perform(_ control: DesktopAgentObservation.Control, _ observation: DesktopAgentObservation,
                         _ value: String?) throws -> DesktopAgent.Receipt {
        guard observation.id == observationID, let bound = references[control.ref],
              bound.kind == control.operation else { throw DesktopAgentError.targetChanged }
        observationID = nil
        references.removeAll()
        let current = try scan()
        guard current.kind == bound.kind, CFEqual(current.element, bound.element),
              current.frame == bound.frame, current.state == bound.state, current.selectionMatches == bound.selectionMatches else { throw DesktopAgentError.targetChanged }
        if let area = bound.webArea {
            guard let observedArea = current.webArea, CFEqual(area, observedArea) else {
                throw DesktopAgentError.targetChanged
            }
        }
        try Task.checkCancellation()
        try requireWindow()
        let status: AXError
        switch bound.kind {
        case .next:
            guard value == nil else { throw DesktopAgentError.invalidStep }
            status = AXUIElementPerformAction(current.element, kAXPressAction as CFString)
            showAction(.next, current.frame)
        case .demoField:
            guard current.state == "empty", value == DesktopAgentRequest.demoText, let value else {
                throw DesktopAgentError.invalidStep
            }
            if workflow == .textEdit, !FormFieldFiller.canSetValue(of: current.element) {
                status = FormFieldFiller.setSelectedText(value, on: current.element)
            } else {
                status = FormFieldFiller.setValue(value, on: current.element)
            }
            showAction(.demoField, current.frame)
        case .selectText:
            guard workflow == .textEdit, value == nil, current.state == "matches", current.selectionMatches == false else {
                throw DesktopAgentError.invalidStep
            }
            var range = CFRange(location: 0, length: (DesktopAgentRequest.demoText as NSString).length)
            guard let encoded = AXValueCreate(.cfRange, &range) else { throw DesktopAgentError.invalidStep }
            status = AXUIElementSetAttributeValue(current.element, kAXSelectedTextRangeAttribute as CFString, encoded)
            showAction(.selectText, current.frame)
        }
        Diagnostics.log("desktopDemoAction", ["control": bound.kind.rawValue, "axStatus": status.rawValue])
        return status == .success ? .acknowledged : .uncertain
    }

    private func scan() throws -> Target {
        try requireWindow()
        if workflow == .chrome { return try scanChrome() }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var pending = [window]
        var visited = 0
        var found: [Target] = []
        while let item = pending.popLast() {
            visited += 1
            guard visited <= 60, ProcessInfo.processInfo.systemUptime < deadline else {
                throw DesktopAgentError.targetChanged
            }
            if workflow == .textEdit {
                if FormFieldScanner.string(item, kAXRoleAttribute) == kAXTextAreaRole {
                    found.append(try inspect(item, kind: .demoField))
                    continue
                }
            } else if let id = FormFieldScanner.string(item, kAXIdentifierAttribute),
                      let kind = DesktopDemoControl(rawValue: id), kind != .selectText {
                found.append(try inspect(item, kind: kind))
                continue
            }
            var count: CFIndex = 0
            let result = AXUIElementGetAttributeValueCount(item, kAXChildrenAttribute as CFString, &count)
            if result == .attributeUnsupported || result == .noValue { continue }
            guard result == .success, count >= 0, pending.count + count + visited <= 60 else {
                throw DesktopAgentError.observationFailed("macOS couldn’t count the window’s controls (AX \(result.rawValue)).")
            }
            guard count > 0 else { continue }
            var entries: CFArray?
            guard AXUIElementCopyAttributeValues(item, kAXChildrenAttribute as CFString, 0, count, &entries) == .success,
                  let children = entries as? [AXUIElement], children.count == count else {
                throw DesktopAgentError.observationFailed("macOS couldn’t read the window’s controls.")
            }
            pending.append(contentsOf: children)
        }
        guard found.count == 1, let target = found.first else {
            throw DesktopAgentError.observationFailed("Expected one demo control and found \(found.count).")
        }
        return target
    }

    private func scanChrome() throws -> Target {
        guard let scratchDocument else { throw DesktopAgentError.targetChanged }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var pending = [window]
        var visited = 0
        var webAreas: [AXUIElement] = []
        var roles: [String: Int] = [:]
        while let node = pending.popLast() {
            visited += 1
            guard visited <= 1200, ProcessInfo.processInfo.systemUptime < deadline else {
                Diagnostics.log("chromePractice", ["reason": "treeLimit", "visited": visited])
                throw DesktopAgentError.targetChanged
            }
            let currentRole = FormFieldScanner.string(node, kAXRoleAttribute) ?? "unknown"
            roles[currentRole, default: 0] += 1
            if currentRole == "AXWebArea" {
                webAreas.append(node)
                continue
            }
            let role = FormFieldScanner.string(node, kAXRoleAttribute)
            if ["AXToolbar", "AXMenuBar", "AXMenu"].contains(role ?? "") { continue }
            pending.append(contentsOf: try children(of: node, limit: 1200 - visited - pending.count))
        }
        // The visible page belongs to the unique file created for this job.
        let matching = webAreas.filter { area in
            guard let raw = FormFieldScanner.value(area, kAXURLAttribute as String) else { return false }
            let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:))
            return url?.isFileURL == true && url?.resolvingSymlinksInPath() == scratchDocument.resolvingSymlinksInPath()
        }
        guard webAreas.count == 1, matching.count == 1, let area = matching.first else {
            Diagnostics.log("chromePractice", ["reason": "webArea", "found": webAreas.count,
                                               "matching": matching.count, "roles": roles])
            throw DesktopAgentError.targetChanged
        }

        pending = [area]
        var controls: [Target] = []
        visited = 0
        while let node = pending.popLast() {
            visited += 1
            guard visited <= 200, ProcessInfo.processInfo.systemUptime < deadline else { throw DesktopAgentError.targetChanged }
            let role = FormFieldScanner.string(node, kAXRoleAttribute)
            let label = FormFieldScanner.string(node, kAXTitleAttribute)
                ?? FormFieldScanner.string(node, kAXDescriptionAttribute)
            if role == kAXButtonRole && label == "Next" {
                controls.append(try inspect(node, kind: .next))
                continue
            }
            if role == kAXTextFieldRole && label == "Practice field" {
                controls.append(try inspect(node, kind: .demoField))
                continue
            }
            pending.append(contentsOf: try children(of: node, limit: 200 - visited - pending.count))
        }
        guard controls.count == 1, var control = controls.first else {
            Diagnostics.log("chromePractice", ["reason": "controls", "found": controls.count, "visited": visited])
            throw DesktopAgentError.targetChanged
        }
        control.webArea = area
        return control
    }

    private func children(of element: AXUIElement, limit: Int) throws -> [AXUIElement] {
        guard limit >= 0 else { throw DesktopAgentError.targetChanged }
        var count: CFIndex = 0
        let result = AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count)
        if result == .attributeUnsupported || result == .noValue { return [] }
        guard result == .success, count <= limit, count >= 0 else { throw DesktopAgentError.targetChanged }
        guard count > 0 else { return [] }
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, count, &values) == .success,
              let children = values as? [AXUIElement], children.count == count else { throw DesktopAgentError.targetChanged }
        return children
    }

    private func inspect(_ element: AXUIElement, kind: DesktopDemoControl) throws -> Target {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == target.processIdentifier,
              belongsToWindow(element) else {
            throw DesktopAgentError.observationFailed("The demo control isn’t attached to the authorized window.")
        }
        guard (FormFieldScanner.value(element, kAXEnabledAttribute) as? Bool) != false else {
            throw DesktopAgentError.observationFailed("The demo control is disabled.")
        }
        guard let frame = ScreenControlAnchor.frame(of: element),
              windowFrame.insetBy(dx: -1, dy: -1).contains(frame) else {
            throw DesktopAgentError.observationFailed("macOS reported invalid bounds for the demo control.")
        }
        try verifyVisibility(in: frame)
        let role = FormFieldScanner.string(element, kAXRoleAttribute)
        switch kind {
        case .next:
            guard role == kAXButtonRole else {
                throw DesktopAgentError.observationFailed("The demo’s Next control isn’t exposed as an Accessibility button.")
            }
            return Target(kind: kind, element: element, frame: frame, state: "enabled")
        case .demoField:
            guard role == (workflow == .textEdit ? kAXTextAreaRole : kAXTextFieldRole),
                  FormFieldScanner.string(element, kAXSubroleAttribute) != "AXSecureTextField",
                  let value = FormFieldScanner.string(element, kAXValueAttribute) else {
                throw DesktopAgentError.observationFailed("The demo field doesn’t expose an Accessibility value.")
            }
            let state = value.isEmpty ? "empty" : value == DesktopAgentRequest.demoText ? "matches" : "occupied"
            if workflow == .textEdit {
                let selected = FormFieldScanner.string(element, kAXSelectedTextAttribute) == DesktopAgentRequest.demoText
                return Target(kind: state == "matches" ? .selectText : kind, element: element, frame: frame,
                              state: state, selectionMatches: selected)
            }
            return Target(kind: kind, element: element, frame: frame, state: state)
        case .selectText:
            throw DesktopAgentError.invalidStep
        }
    }

    private func verifyVisibility(in frame: CGRect) throws {
        guard NSScreen.screens.contains(where: { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(number.uint32Value).contains(frame)
        }) else {
            Diagnostics.log("desktopDemoVisibility", ["reason": "display", "frame": frame])
            throw DesktopAgentError.observationFailed("The demo control falls outside the active display bounds.")
        }
        try verifyDemoWindowOrder(at: frame)
    }

    private func verifyDemoWindowOrder(at frame: CGRect) throws {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return }
        let marker = markerWindowNumber()
        let surfaces = windows.compactMap { candidate -> (pid: pid_t, layer: Int, bounds: CGRect)? in
            if let marker, (candidate[kCGWindowNumber as String] as? NSNumber)?.intValue == marker { return nil }
            guard ((candidate[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let raw = candidate[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  let pid = (candidate[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (candidate[kCGWindowLayer as String] as? NSNumber)?.intValue else { return nil }
            return (pid, layer, bounds)
        }
        guard let index = surfaces.firstIndex(where: { $0.pid == target.processIdentifier && $0.layer == 0 && $0.bounds.contains(frame) }) else {
            Diagnostics.log("desktopDemoVisibility", ["reason": "windowGeometryDisagrees"])
            if scratchDocument != nil { throw DesktopAgentError.targetChanged }
            return
        }

        if let covering = surfaces[..<index].first(where: { surface in
            guard surface.bounds.intersects(frame) else { return false }
            // Dock advertises a transparent layer for an entire display. The
            // actual Dock and menu windows have smaller window bounds.
            if surface.layer == 20,
               NSRunningApplication(processIdentifier: surface.pid)?.bundleIdentifier == "com.apple.dock",
               NSScreen.screens.contains(where: { screen in
                   guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                   return CGDisplayBounds(id.uint32Value) == surface.bounds
               }) { return false }
            return true
        }) {
            let owner = NSRunningApplication(processIdentifier: covering.pid)?.localizedName ?? "A window"
            Diagnostics.log("desktopDemoVisibility", ["reason": "overlap", "layer": covering.layer, "owner": owner])
            throw DesktopAgentError.observationFailed("\(owner) is covering the demo control.")
        }
    }

    private func belongsToWindow(_ element: AXUIElement) -> Bool {
        if let owner = FormFieldScanner.element(element, kAXWindowAttribute) { return CFEqual(owner, window) }
        var node = FormFieldScanner.element(element, kAXParentAttribute)
        for _ in 0..<12 {
            guard let current = node else { return false }
            if CFEqual(current, window) { return true }
            node = FormFieldScanner.element(current, kAXParentAttribute)
        }
        return false
    }
}

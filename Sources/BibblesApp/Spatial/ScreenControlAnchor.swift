#if BIBBLES_DEVELOPER
import AppKit
import ApplicationServices

/// A read-only Accessibility anchor for a single screen highlight. All AX
/// queries run on the guide task's utility executor.
struct ScreenControlAnchor {
    let element: AXUIElement
    let pid: pid_t
    let label: String
    let role: String
    var window: AXUIElement? = nil
    private static let controlRoles = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXLink", "AXTextField", "AXTab"]

    static func matches(_ observed: CGRect, _ proposed: CGRect) -> Bool {
        guard AnnotationGeometry.isValid(observed), AnnotationGeometry.isValid(proposed) else { return false }
        let overlap = observed.intersection(proposed)
        guard !overlap.isNull else { return false }
        let intersection = overlap.width * overlap.height
        return intersection / (observed.width * observed.height + proposed.width * proposed.height - intersection) >= 0.55
    }

    static func resolve(proposal: CGRect, pid: pid_t, primaryTop: CGFloat) -> Self? {
        let point = CGPoint(x: proposal.midX, y: primaryTop - proposal.midY)
        guard let window = focusedWindow(pid: pid), let hit = hitTest(point) else { return nil }
        var node: AXUIElement? = hit
        for _ in 0..<5 {
            guard let item = node else { return nil }
            var owner: pid_t = 0
            guard AXUIElementGetPid(item, &owner) == .success, owner == pid else { return nil }
            if let role = FormFieldScanner.string(item, kAXRoleAttribute), controlRoles.contains(role),
               let name = label(of: item) {
                let anchor = Self(element: item, pid: pid, label: name, role: role, window: window)
                guard let frame = anchor.visibleFrame(primaryTop: primaryTop), matches(frame, proposal) else { return nil }
                return anchor
            }
            node = FormFieldScanner.element(item, kAXParentAttribute)
        }
        return nil
    }

    static func namedControl(_ element: AXUIElement, pid: pid_t, window: AXUIElement, matching name: String? = nil) -> Self? {
        guard let role = FormFieldScanner.string(element, kAXRoleAttribute), controlRoles.contains(role),
              let label = label(of: element), name == nil || name?.caseInsensitiveCompare(label) == .orderedSame,
              FormFieldScanner.string(element, kAXSubroleAttribute) != "AXSecureTextField",
              label.count <= 80, label.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        if let containingWindow = FormFieldScanner.element(element, kAXWindowAttribute), !CFEqual(containingWindow, window) {
            return nil
        }
        return Self(element: element, pid: pid, label: label, role: role, window: window)
    }

    enum TrackingSample: Equatable {
        case visible(CGRect), hidden, invalid
    }

    func trackingSample(primaryTop: CGFloat) -> TrackingSample {
        guard let window, let focused = Self.focusedWindow(pid: pid), CFEqual(focused, window) else { return .invalid }
        let rect = visibleFrame(primaryTop: primaryTop)
        guard let current = Self.focusedWindow(pid: pid), CFEqual(current, window) else { return .invalid }
        if let rect { return .visible(rect) }
        return stillMatchesIdentity ? .hidden : .invalid
    }

    private var stillMatchesIdentity: Bool {
        Self.label(of: element) == label && FormFieldScanner.string(element, kAXRoleAttribute) == role
    }

    private static func focusedWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        return FormFieldScanner.element(app, kAXFocusedWindowAttribute)
    }

    func visibleFrame(primaryTop: CGFloat) -> CGRect? {
        guard stillMatchesIdentity,
              let frame = Self.frame(of: element),
              let hit = Self.hitTest(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        var node: AXUIElement? = hit
        var hitAnchor = false
        for _ in 0..<6 {
            guard let item = node else { break }
            if CFEqual(item, element) { hitAnchor = true; break }
            if window != nil { AXUIElementSetMessagingTimeout(item, 0.10) }
            node = FormFieldScanner.element(item, kAXParentAttribute)
        }
        guard hitAnchor else { return nil }
        // Every containing scroll area must contain the entire mark.
        node = FormFieldScanner.element(element, kAXParentAttribute)
        for _ in 0..<32 {
            guard let item = node else { return nil }
            if window != nil { AXUIElementSetMessagingTimeout(item, 0.10) }
            guard let role = FormFieldScanner.string(item, kAXRoleAttribute) else { return nil }
            if ["AXScrollArea", "AXWindow"].contains(role) {
                guard let bounds = Self.frame(of: item), bounds.contains(frame) else { return nil }
                if role == "AXWindow" {
                    if let window, !CFEqual(window, item) { return nil }
                    return CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
                }
            }
            node = FormFieldScanner.element(item, kAXParentAttribute)
        }
        return nil
    }

    private static func label(of element: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let name = FormFieldScanner.string(element, attribute), !name.isEmpty { return name }
        }
        return nil
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = FormFieldScanner.value(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              let dimensions = FormFieldScanner.value(element, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(origin, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(dimensions, to: AXValue.self), .cgSize, &size) else { return nil }
        let rect = CGRect(origin: point, size: size)
        return AnnotationGeometry.isValid(rect) ? rect : nil
    }

    static func hitTest(_ point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var result: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &result) == .success else { return nil }
        return result
    }
}
#endif

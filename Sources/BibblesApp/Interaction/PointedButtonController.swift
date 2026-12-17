import AppKit
import ApplicationServices
import SwiftUI

/// A foreground request with an explicit button name. Drawings and model output
/// have no access to the press executor.
enum PointedButtonRequest {
    // Native writes such as sending a message need an executor that can bind
    // approval to the payload and destination. This executor owns navigation.
    static func supportsPress(_ name: String) -> Bool {
        ["back", "go back", "forward", "go forward", "previous page", "next page",
         "zoom in", "zoom out", "actual size"].contains(name.lowercased())
    }

    static func name(in text: String) -> String? {
        let pattern = #"^\s*(?:please\s+)?click\s+(?:the\s+)?(.{1,80}?)\s+button[.!]?\s*$"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let name = String(text[match])
            .replacingOccurrences(of: #"^\s*(?:please\s+)?click\s+(?:the\s+)?"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+button[.!]?\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"“”")))
        return name.isEmpty ? nil : name
    }
}

struct PendingButtonPress<Target: Equatable> {
    let target: Target
    let deadline: TimeInterval
    private(set) var consumed = false

    mutating func authorize(current: Target?, uptime: TimeInterval) -> Bool {
        guard !consumed else { return false }
        consumed = true
        return uptime < deadline && current == target
    }
}

@MainActor
final class PointedButtonController {
    private struct Button: Equatable {
        let pid: pid_t
        let window: AXUIElement
        let element: AXUIElement
        let name: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && lhs.name == rhs.name && CFEqual(lhs.window, rhs.window) && CFEqual(lhs.element, rhs.element)
        }
    }

    private var panel: NSPanel?
    private var expiry: Task<Void, Never>?
    var isVisible: Bool { panel != nil }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func description(at point: CGPoint) -> String? {
        guard let control = observe(at: point),
              let app = NSRunningApplication(processIdentifier: control.pid) else { return nil }
        return "Your pointer is on the “\(control.name)” button in \(app.localizedName ?? "the current app")."
    }

    func preview(name: String, point: CGPoint, onPress: @escaping (CGPoint) -> Void, onResult: @escaping (String) -> Void) {
        dismiss()
        guard AXIsProcessTrusted() else {
            onResult("Enable Accessibility for Bibbles to press a button.")
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let target = observe(at: point), name.caseInsensitiveCompare(target.name) == .orderedSame,
              let app = NSRunningApplication(processIdentifier: target.pid) else {
            onResult("Point at the button and ask again using its visible name.")
            return
        }
        let appName = app.localizedName ?? "the current app"
        guard PointedButtonRequest.supportsPress(target.name) else {
            onResult("Your pointer is on “\(target.name)” in \(appName). Review the control and click it to proceed.")
            return
        }
        var pending = PendingButtonPress(target: target, deadline: ProcessInfo.processInfo.systemUptime + 15)
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
            Text("Press “\(target.name)” in \(appName)?").font(.headline)
            HStack {
                SwiftUI.Button("Cancel") { [weak self, weak panel] in
                    guard let self, let panel, self.panel === panel else { return }
                    self.dismiss()
                    onResult("Button press canceled.")
                }
                SwiftUI.Button("Press button") { [weak self, weak panel] in
                    guard let self, let panel, self.panel === panel else { return }
                    self.dismiss()
                    guard pending.authorize(current: self.observe(at: point), uptime: ProcessInfo.processInfo.systemUptime) else {
                        onResult("The button or window changed. Point at it and ask again.")
                        return
                    }
                    onPress(point)
                    let status = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
                    onResult(status == .success ? "\(appName) accepted the press on “\(target.name)”." :
                                "The app did not confirm the press. Check the button before trying again.")
                }
            }
        }.padding(14).frame(width: 290))
        panel.contentView = view
        let size = view.fittingSize
        let bounds = screen.visibleFrame
        let y = point.y - size.height - 14 >= bounds.minY ? point.y - size.height - 14 : point.y + 14
        panel.setFrame(CGRect(x: min(max(point.x - size.width / 2, bounds.minX), bounds.maxX - size.width),
                              y: min(max(bounds.minY, y), bounds.maxY - size.height),
                              width: size.width, height: size.height), display: true)
        self.panel = panel
        panel.orderFrontRegardless()
        expiry = Task { [weak self, weak panel] in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            guard let self, let panel, self.panel === panel else { return }
            self.dismiss()
            onResult("Button confirmation expired.")
        }
    }

    private func observe(at point: CGPoint) -> Button? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let primary = NSScreen.screens.first else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(primary.frame.maxY - point.y), &hit) == .success,
              let focusedWindow = FormFieldScanner.element(app, kAXFocusedWindowAttribute) else { return nil }
        for _ in 0..<5 {
            guard let node = hit else { break }
            var pid: pid_t = 0
            guard AXUIElementGetPid(node, &pid) == .success, pid == front.processIdentifier else { return nil }
            if FormFieldScanner.string(node, kAXRoleAttribute) == "AXButton" {
                guard let window = FormFieldScanner.element(node, kAXWindowAttribute), CFEqual(window, focusedWindow),
                      FormFieldScanner.value(node, kAXEnabledAttribute) as? Bool == true,
                      let name = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap({ FormFieldScanner.string(node, $0) })
                        .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }),
                      name.count <= 80 else { return nil }
                return Button(pid: pid, window: window, element: node, name: name)
            }
            hit = FormFieldScanner.element(node, kAXParentAttribute)
        }
        return nil
    }
}

import AppKit

@MainActor
final class DesktopDemoWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let argument = "--bibbles-desktop-demo-window"
    static let title = "Bibbles Demo"
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 220),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = Self.title
        window.delegate = self
        if let screen = NSScreen.screens.first {
            let visible = screen.visibleFrame
            window.setFrameOrigin(CGPoint(x: visible.midX - window.frame.width / 2,
                                          y: visible.midY - window.frame.height / 2))
        } else {
            window.center()
        }
        self.window = window

        let button = DesktopDemoNextButton(frame: .zero)
        button.title = "Next"
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(showEntry)
        button.setAccessibilityRole(.button)
        button.setAccessibilityIdentifier(DesktopDemoControl.next.rawValue)
        show(page: 1, instruction: "Open the next page to reach the demo field.", control: button)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showEntry() {
        let field = DesktopDemoTextField(frame: .zero)
        field.isEditable = true
        field.isEnabled = true
        field.setAccessibilityRole(.textField)
        field.placeholderString = "Demo field"
        field.setAccessibilityLabel("Demo field")
        field.setAccessibilityIdentifier(DesktopDemoControl.demoField.rawValue)
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        show(page: 2, instruction: "This field is for dummy text. Closing the window clears it.", control: field)
        window?.makeFirstResponder(nil)
    }

    private func show(page: Int, instruction: String, control: NSView) {
        let heading = NSTextField(labelWithString: "Page \(page)")
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        let stack = NSStackView(views: [heading, NSTextField(labelWithString: instruction), control])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        let content = NSView()
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        window?.contentView = content
        if let window {
            window.setAccessibilityChildren([heading, control] + [window.standardWindowButton(.closeButton)].compactMap { $0 })
            control.setAccessibilityParent(window)
            NSAccessibility.post(element: window, notification: .layoutChanged)
        }
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}

/// Explicitly expose the fixture's next-page action to external AX clients.
private final class DesktopDemoNextButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action else { return false }
        return sendAction(action, to: target)
    }
}

/// Keep the exposed value and the visible dummy field in sync.
private final class DesktopDemoTextField: NSTextField {
    override func accessibilityValue() -> String? {
        stringValue
    }

    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard let value = accessibilityValue as? String,
              value == DesktopAgentRequest.demoText, stringValue.isEmpty else { return }
        stringValue = value
        NSAccessibility.post(element: self, notification: .valueChanged)
    }
}

#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import Combine

/// A compact entry point to the latest agent task.
@MainActor
final class AgentRobotController {
    static let shared = AgentRobotController()
    static let enabledKey = "bibbles.dev.agents.showFloatingIndicator"

    private var panel: NSPanel?
    private var button: NSButton?
    var onOpen: (() -> Void)?
    private var observation: AnyCancellable?
    private var state: State = .idle

    private enum State { case idle, working, attention, result }

    private init() {}

    func follow(_ session: ScreenAgentSession) {
        observation = session.$phase.combineLatest(session.$pendingConfirmation).sink { [weak self, weak session] phase, confirmation in
            guard let session else { return }
            let state: State
            if confirmation != nil { state = .attention }
            else {
                switch phase {
                case .preview, .needsYou, .failed: state = .attention
                case .looking, .planning, .running, .stopping, .undoing: state = .working
                case .done: state = session.resultNeedsAttention ? .attention : .result
                case .undone: state = .result
                }
            }
            self?.update(state)
        }
    }

    func follow(_ session: FilesAgentSession) {
        observation = session.$phase.sink { [weak self] phase in
            let state: State
            switch phase {
            case .preview, .failed: state = .attention
            case .scanning, .planning, .running, .stopping, .undoing: state = .working
            case .done, .undone: state = .result
            }
            self?.update(state)
        }
    }

    func refresh() { update(state) }

    func clear() {
        observation = nil
        update(.idle)
    }

    @objc private func openTask() { onOpen?() }

    private func update(_ next: State) {
        state = next
        let enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        guard enabled, LocalMode.isOn, AgentSettings.anyEnabled,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            panel?.orderOut(nil)
            return
        }
        let size: CGFloat = 30
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let background = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
            background.wantsLayer = true
            background.layer?.backgroundColor = NSColor(srgbRed: 0.13, green: 0.10, blue: 0.20, alpha: 0.97).cgColor
            background.layer?.borderColor = BibblesCursor.accent.withAlphaComponent(0.5).cgColor
            background.layer?.borderWidth = 1
            background.layer?.cornerRadius = size / 2
            background.layer?.masksToBounds = true
            let button = NSButton(frame: background.bounds)
            button.target = self
            button.action = #selector(openTask)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Open Bibbles agent task")
            background.addSubview(button)
            panel.contentView = background
            self.panel = panel
            self.button = button
        }
        button?.image = Self.robotIcon(attention: next == .attention)
        switch next {
        case .idle: button?.toolTip = "Open Bibbles Agent"
        case .working: button?.toolTip = "Bibbles is working"
        case .attention: button?.toolTip = "Open task for details"
        case .result: button?.toolTip = "Open task result"
        }
        panel?.ignoresMouseEvents = next == .working
        let frame = screen.visibleFrame
        panel?.setFrameOrigin(NSPoint(x: frame.minX + 12, y: frame.minY + 12))
        if panel?.isVisible == false { panel?.orderFrontRegardless() }
    }

    private static func robotIcon(attention: Bool) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            BibblesCursor.accent.setStroke()
            let face = NSBezierPath(roundedRect: NSRect(x: 2.5, y: 4.5, width: 14, height: 10.5), xRadius: 3, yRadius: 3)
            face.lineWidth = 1.35
            face.stroke()
            let antenna = NSBezierPath()
            antenna.move(to: NSPoint(x: 9.5, y: 15))
            antenna.line(to: NSPoint(x: 9.5, y: 17.5))
            antenna.lineWidth = 1.35
            antenna.stroke()
            BibblesCursor.accent.setFill()
            for x in [6.0, 11.0] { NSBezierPath(ovalIn: NSRect(x: x, y: 8.5, width: 2.1, height: 2.1)).fill() }
            if attention {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: NSRect(x: 14, y: 13, width: 5, height: 5)).fill()
            }
            return true
        }
    }

}
#endif

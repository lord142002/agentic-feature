#if BIBBLES_DEVELOPER
import AppKit

/// Bibbles' own red pointer: shows where the Screen agent clicks, scrolls and
/// drags, while the user's real pointer stays where it is (ScreenAX puts it
/// back after every agent action). Never clickable, and left out of Bibbles'
/// screenshots like every Bibbles window. Developer builds only.
@MainActor
final class AgentPointerController {
    static let shared = AgentPointerController()
    static let size = NSSize(width: 28, height: 28)
    /// Stays this long after the last action, then fades.
    static let linger: TimeInterval = 2.5

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    private init() {}

    /// `point`: global coordinates, top-left origin (the same as the mouse events).
    func move(to point: CGPoint) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        // The tip sits 2 pt off the target, so a hit-test at the target never finds the pointer.
        let frame = NSRect(x: point.x + 2, y: primaryHeight - point.y - 2 - Self.size.height,
                           width: Self.size.width, height: Self.size.height)
        hideWork?.cancel()
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        fadeOut()
    }

    private func fadeOut() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            guard let panel, panel.alphaValue < 0.05 else { return }
            panel.orderOut(nil)
        })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSImageView(frame: NSRect(origin: .zero, size: Self.size))
        let configuration = NSImage.SymbolConfiguration(pointSize: 22, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        view.image = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: "Bibbles pointer")?
            .withSymbolConfiguration(configuration)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignTopLeft
        // A light glow so it shows on dark and light pages.
        let glow = NSShadow()
        glow.shadowColor = NSColor.white.withAlphaComponent(0.9)
        glow.shadowBlurRadius = 2
        view.shadow = glow
        panel.contentView = view
        return panel
    }
}
#endif

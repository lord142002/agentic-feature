#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// Bibbles' own pointer: shows where the Screen agent clicks, scrolls and drags, while the user's
/// real pointer stays where it is (ScreenAX puts it back after every agent action). A rounded tip
/// in Bibbles' violet-to-pink that flies to each target (quick, slowing as it lands), and three
/// dots circling while Bibbles looks at the screen and decides. Never clickable, and left out of
/// Bibbles' screenshots like every Bibbles window. Developer builds only.
@MainActor
final class AgentPointerController {
    static let shared = AgentPointerController()
    static let size = NSSize(width: 30, height: 30)
    /// Stays this long after the last action, then fades (outside a task's looks).
    static let linger: TimeInterval = 2.5

    private var panel: NSPanel?
    private var view: AgentPointerView?
    private var hideWork: DispatchWorkItem?
    /// Where the tip is (global, top-left origin), once it has been somewhere.
    private var tip: CGPoint?

    private init() {}

    /// How long the flight from one spot to another takes: a short hop is quick, across the screen
    /// at most about a third of a second.
    nonisolated static func flightDuration(from: CGPoint?, to: CGPoint) -> TimeInterval {
        guard let from else { return 0 }
        let distance = hypot(to.x - from.x, to.y - from.y)
        if distance < 40 { return distance < 1 ? 0 : 0.06 }
        return min(0.34, 0.14 + Double(distance) / 3_500)
    }

    /// `point`: global coordinates, top-left origin (the same as the mouse events).
    /// Returns how long the flight there takes.
    @discardableResult
    func move(to point: CGPoint) -> TimeInterval {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        view?.setThinking(false)
        let frame = Self.frame(tip: point)
        hideWork?.cancel()
        var duration: TimeInterval = 0
        if panel.isVisible {
            duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.flightDuration(from: tip, to: point)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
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
        tip = point
        scheduleFade()
        return duration
    }

    /// Flies to `point` and returns once it has landed, so the click comes as the pointer arrives.
    func fly(to point: CGPoint) async {
        let duration = move(to: point)
        guard duration > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
    }

    /// Bibbles is looking and deciding: three dots circle where the pointer is (or by the user's
    /// own pointer at the start of a task). Stays until the next move or `hide()`.
    func think() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hideWork?.cancel()
        view?.setThinking(true)
        if !panel.isVisible {
            // Beside the user's pointer, where they are looking.
            let mouse = ScreenAX.userPointer ?? CGPoint(x: NSScreen.main?.frame.midX ?? 400, y: 300)
            let start = CGPoint(x: mouse.x + 14, y: mouse.y + 14)
            panel.setFrame(Self.frame(tip: start), display: true)
            tip = start
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
        } else {
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        hideWork?.cancel()
        fadeOut()
    }

    /// The tip sits 2 pt off the target, so a hit-test at the target never finds the pointer.
    private static func frame(tip point: CGPoint) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: point.x + 2, y: primaryHeight - point.y - 2 - size.height, width: size.width, height: size.height)
    }

    private func scheduleFade() {
        let work = DispatchWorkItem { [weak self] in
            // A task still looking keeps its dots showing.
            guard let self, self.view?.isThinking != true else { return }
            self.fadeOut()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger, execute: work)
    }

    private func fadeOut() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.alphaValue < 0.05 else { return }
                panel.orderOut(nil)
                self.view?.setThinking(false)
                self.tip = nil
            }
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
        let view = AgentPointerView(frame: NSRect(origin: .zero, size: Self.size))
        view.setAccessibilityLabel("Bibbles pointer")
        panel.contentView = view
        self.view = view
        return panel
    }
}

/// The pointer itself: a rounded tip pointing up-left (its point is the view's top-left corner),
/// filled violet to pink with a white edge, or three circling dots while Bibbles thinks.
@MainActor
final class AgentPointerView: NSView {
    static let violet = NSColor(srgbRed: 0.631, green: 0.549, blue: 1.0, alpha: 1)
    static let pink = NSColor(srgbRed: 0.98, green: 0.58, blue: 0.86, alpha: 1)
    static let blue = NSColor(srgbRed: 0.42, green: 0.62, blue: 1.0, alpha: 1)

    private let arrow = CALayer()
    private let dots = CALayer()
    private(set) var isThinking = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        build()
    }

    required init?(coder: NSCoder) { nil }

    /// A triangle with rounded corners through three points.
    static func roundedTriangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        path.addArc(tangent1End: b, tangent2End: c, radius: radius)
        path.addArc(tangent1End: c, tangent2End: a, radius: radius)
        path.addArc(tangent1End: a, tangent2End: b, radius: radius)
        path.closeSubpath()
        return path
    }

    private func build() {
        guard let root = layer else { return }
        let size = bounds.size
        // Layer space starts at the bottom left: the tip is the top-left corner.
        let path = Self.roundedTriangle(CGPoint(x: 2, y: size.height - 2),
                                        CGPoint(x: size.width - 5, y: size.height * 0.44),
                                        CGPoint(x: size.width * 0.44, y: 5), radius: 3.5)
        arrow.frame = bounds
        let fill = CAGradientLayer()
        fill.frame = bounds
        fill.colors = [Self.blue.cgColor, Self.violet.cgColor, Self.pink.cgColor]
        fill.startPoint = CGPoint(x: 0, y: 1)
        fill.endPoint = CGPoint(x: 1, y: 0)
        let mask = CAShapeLayer()
        mask.path = path
        fill.mask = mask
        let edge = CAShapeLayer()
        edge.path = path
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        edge.lineWidth = 1.6
        edge.lineJoin = .round
        // A soft glow, so it shows on dark and light pages.
        edge.shadowColor = Self.violet.cgColor
        edge.shadowOpacity = 0.9
        edge.shadowRadius = 4
        edge.shadowOffset = .zero
        arrow.addSublayer(fill)
        arrow.addSublayer(edge)
        root.addSublayer(arrow)

        dots.frame = bounds
        let colors = [Self.blue, Self.violet, Self.pink]
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        for (index, color) in colors.enumerated() {
            let angle = CGFloat(index) * 2 * .pi / 3 + .pi / 2
            let dot = CAShapeLayer()
            let radius: CGFloat = 3.2
            let spot = CGPoint(x: centre.x + 7 * cos(angle), y: centre.y + 7 * sin(angle))
            dot.path = CGPath(ellipseIn: CGRect(x: spot.x - radius, y: spot.y - radius, width: 2 * radius, height: 2 * radius),
                              transform: nil)
            dot.fillColor = color.cgColor
            dot.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
            dot.lineWidth = 0.8
            dot.shadowColor = color.cgColor
            dot.shadowOpacity = 0.8
            dot.shadowRadius = 3
            dot.shadowOffset = .zero
            dots.addSublayer(dot)
        }
        dots.opacity = 0
        root.addSublayer(dots)
    }

    func setThinking(_ thinking: Bool) {
        guard thinking != isThinking else { return }
        isThinking = thinking
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        arrow.opacity = thinking ? 0 : 1
        dots.opacity = thinking ? 1 : 0
        CATransaction.commit()
        if thinking, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 1.1
            spin.repeatCount = .infinity
            dots.add(spin, forKey: "spin")
        } else {
            dots.removeAnimation(forKey: "spin")
        }
    }
}
#endif

#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// Bibbles' own pointer: shows where the Screen agent clicks, scrolls and drags, while the user's
/// real pointer stays where it is (ScreenAX puts it back after every agent action). A glowing
/// violet triangle with round corners that flies to each target (quick, slowing as it lands) and
/// gives a small tap as it clicks. While Bibbles looks at the screen and decides, violet rings
/// pulse out round it. Never clickable, and left out of Bibbles' screenshots like every Bibbles
/// window. Developer builds only.
@MainActor
final class AgentPointerController {
    static let shared = AgentPointerController()
    /// The pointer's window: its tip at the top-left corner, room for the glow below and to the right.
    static let size = NSSize(width: 44, height: 44)
    /// The rings' window, centred on the pointer (shown only while Bibbles thinks).
    static let haloSize: CGFloat = 120
    /// Stays this long after the last action, then fades (outside a task's looks).
    static let linger: TimeInterval = 2.5

    private var panel: NSPanel?
    private var view: AgentPointerView?
    private var halo: NSPanel?
    private var haloView: AgentPointerHaloView?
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
        setThinking(false)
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

    /// The click itself: a quick press of the pointer where it is.
    func tap() {
        view?.tap()
    }

    /// Bibbles is looking and deciding: rings pulse out round the pointer where it is (or by the
    /// user's own pointer at the start of a task). Stays until the next move or `hide()`.
    func think() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hideWork?.cancel()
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
        setThinking(true)
    }

    func hide() {
        hideWork?.cancel()
        fadeOut()
    }

    /// The window's top-left corner sits 2 pt below and right of the target, so a hit-test at the
    /// target never finds the pointer.
    private static func frame(tip point: CGPoint) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: point.x + 2, y: primaryHeight - point.y - 2 - size.height, width: size.width, height: size.height)
    }

    /// The rings' window, centred on the middle of the pointer. Only shown while Bibbles thinks
    /// (no clicks or hit-tests then), so covering the spot under the pointer does no harm.
    private static func haloFrame(tip point: CGPoint) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let middle = CGPoint(x: point.x + 2 + AgentPointerView.middle.x, y: point.y + 2 + AgentPointerView.middle.y)
        return NSRect(x: middle.x - haloSize / 2, y: primaryHeight - middle.y - haloSize / 2, width: haloSize, height: haloSize)
    }

    private func setThinking(_ thinking: Bool) {
        view?.setThinking(thinking)
        if thinking {
            guard let tip else { return }
            let halo = self.halo ?? makeHalo()
            self.halo = halo
            halo.setFrame(Self.haloFrame(tip: tip), display: true)
            if !halo.isVisible {
                halo.alphaValue = 0
                halo.orderFrontRegardless()
            }
            haloView?.start()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                halo.animator().alphaValue = 1
            }
        } else if let halo, halo.isVisible {
            // Gone quickly: the pointer is about to fly to a target.
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                halo.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, let halo = self.halo, halo.alphaValue < 0.05 else { return }
                    halo.orderOut(nil)
                    self.haloView?.stop()
                }
            })
        }
    }

    private func scheduleFade() {
        let work = DispatchWorkItem { [weak self] in
            // A task still looking keeps its rings showing.
            guard let self, self.view?.isThinking != true else { return }
            self.fadeOut()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger, execute: work)
    }

    private func fadeOut() {
        setThinking(false)
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.alphaValue < 0.05 else { return }
                panel.orderOut(nil)
                self.tip = nil
            }
        })
    }

    private static func window(size: NSSize, level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    private func makePanel() -> NSPanel {
        let panel = Self.window(size: Self.size, level: .screenSaver)
        let view = AgentPointerView(frame: NSRect(origin: .zero, size: Self.size))
        view.setAccessibilityLabel("Bibbles pointer")
        panel.contentView = view
        self.view = view
        return panel
    }

    private func makeHalo() -> NSPanel {
        let side = Self.haloSize
        // Just under the pointer.
        let panel = Self.window(size: NSSize(width: side, height: side),
                                level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1))
        let view = AgentPointerHaloView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        panel.contentView = view
        haloView = view
        return panel
    }
}

/// The pointer itself: a triangle with round corners pointing up-left (its tip at the view's
/// top-left corner), filled light lilac to violet, with a violet glow that shows on dark and light
/// pages alike.
@MainActor
final class AgentPointerView: NSView {
    static let violet = NSColor(srgbRed: 0.631, green: 0.549, blue: 1.0, alpha: 1)
    static let lilac = NSColor(srgbRed: 0.88, green: 0.85, blue: 1.0, alpha: 1)
    static let deep = NSColor(srgbRed: 0.50, green: 0.38, blue: 1.0, alpha: 1)
    static let rim = NSColor(srgbRed: 0.40, green: 0.28, blue: 0.90, alpha: 0.85)

    /// The three corners, from the view's top-left (tip, right, bottom): the same shape as the
    /// pointer in Bibbles' design.
    static let corners: [CGPoint] = [CGPoint(x: 1.5, y: 1.5), CGPoint(x: 26, y: 13.5), CGPoint(x: 10, y: 27)]
    /// The middle of the triangle, from the view's top-left (where the thinking rings are centred).
    static var middle: CGPoint {
        CGPoint(x: corners.map(\.x).reduce(0, +) / 3, y: corners.map(\.y).reduce(0, +) / 3)
    }

    private let arrow = CALayer()
    private let glow = CAShapeLayer()
    private(set) var isThinking = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        build()
    }

    required init?(coder: NSCoder) { nil }

    /// A triangle with round corners through three points, each corner with its own radius.
    static func roundedTriangle(_ points: [CGPoint], radii: [CGFloat]) -> CGPath {
        let path = CGMutablePath()
        let a = points[0], b = points[1], c = points[2]
        path.move(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        path.addArc(tangent1End: b, tangent2End: c, radius: radii[1])
        path.addArc(tangent1End: c, tangent2End: a, radius: radii[2])
        path.addArc(tangent1End: a, tangent2End: b, radius: radii[0])
        path.closeSubpath()
        return path
    }

    private func build() {
        guard let root = layer else { return }
        let height = bounds.height
        // Layer space starts at the bottom left.
        let points = Self.corners.map { CGPoint(x: $0.x, y: height - $0.y) }
        // A sharper tip, softer far corners.
        let path = Self.roundedTriangle(points, radii: [2.5, 4.5, 4.5])

        // The arrow grows and shrinks round its tip (the tap), so the tip stays on the target.
        let tipPoint = points[0]
        arrow.bounds = bounds
        arrow.anchorPoint = CGPoint(x: tipPoint.x / bounds.width, y: tipPoint.y / bounds.height)
        arrow.position = tipPoint

        glow.path = path
        glow.fillColor = Self.violet.cgColor
        glow.shadowColor = Self.violet.cgColor
        glow.shadowOpacity = 0.95
        glow.shadowRadius = 7
        glow.shadowOffset = CGSize(width: 0.5, height: -1.5)

        let fill = CAGradientLayer()
        fill.frame = bounds
        fill.colors = [Self.lilac.cgColor, Self.violet.cgColor, Self.deep.cgColor]
        fill.locations = [0.1, 0.55, 1]
        fill.startPoint = CGPoint(x: 0, y: 1)
        fill.endPoint = CGPoint(x: 0.75, y: 0.25)
        let mask = CAShapeLayer()
        mask.path = path
        fill.mask = mask

        // A thin darker rim, so the light fill still shows on a white page.
        let rim = CAShapeLayer()
        rim.path = path
        rim.fillColor = nil
        rim.strokeColor = Self.rim.cgColor
        rim.lineWidth = 0.9
        rim.lineJoin = .round

        arrow.addSublayer(glow)
        arrow.addSublayer(fill)
        arrow.addSublayer(rim)
        root.addSublayer(arrow)
    }

    /// While Bibbles thinks, the glow breathes (the rings pulse in their own window).
    func setThinking(_ thinking: Bool) {
        guard thinking != isThinking else { return }
        isThinking = thinking
        if thinking, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let breathe = CABasicAnimation(keyPath: "shadowRadius")
            breathe.fromValue = 5
            breathe.toValue = 11
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(breathe, forKey: "breathe")
        } else {
            glow.removeAnimation(forKey: "breathe")
        }
    }

    /// A quick press as it clicks.
    func tap() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.8, 1.08, 1]
        press.keyTimes = [0, 0.3, 0.7, 1]
        press.duration = 0.28
        arrow.add(press, forKey: "tap")
    }
}

/// Violet rings pulsing out from the pointer while Bibbles looks at the screen and decides.
@MainActor
final class AgentPointerHaloView: NSView {
    private let rings: [CAShapeLayer] = (0..<3).map { _ in CAShapeLayer() }
    private let aura = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let root = layer else { return }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        // A soft violet light behind the pointer.
        aura.type = .radial
        aura.frame = CGRect(x: middle.x - 34, y: middle.y - 34, width: 68, height: 68)
        aura.colors = [AgentPointerView.violet.withAlphaComponent(0.28).cgColor, AgentPointerView.violet.withAlphaComponent(0).cgColor]
        aura.startPoint = CGPoint(x: 0.5, y: 0.5)
        aura.endPoint = CGPoint(x: 1, y: 1)
        root.addSublayer(aura)
        for ring in rings {
            ring.frame = bounds
            ring.fillColor = nil
            ring.strokeColor = AgentPointerView.violet.cgColor
            ring.lineWidth = 1.5
            ring.path = Self.circle(radius: 12, around: middle)
            ring.opacity = 0
            root.addSublayer(ring)
        }
    }

    required init?(coder: NSCoder) { nil }

    private static func circle(radius: CGFloat, around middle: CGPoint) -> CGPath {
        CGPath(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
    }

    func start() {
        guard rings.first?.animation(forKey: "pulse") == nil else { return }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            // Still rings instead of moving ones.
            for (index, ring) in rings.enumerated() {
                ring.path = Self.circle(radius: 20 + CGFloat(index) * 12, around: middle)
                ring.opacity = 0.4 - Float(index) * 0.1
            }
            return
        }
        let now = CACurrentMediaTime()
        for (index, ring) in rings.enumerated() {
            let grow = CABasicAnimation(keyPath: "path")
            grow.fromValue = Self.circle(radius: 12, around: middle)
            grow.toValue = Self.circle(radius: 54, around: middle)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.6
            fade.toValue = 0
            let pulse = CAAnimationGroup()
            pulse.animations = [grow, fade]
            pulse.duration = 1.8
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulse.repeatCount = .infinity
            pulse.beginTime = now + Double(index) * 0.6
            pulse.fillMode = .backwards
            ring.add(pulse, forKey: "pulse")
        }
    }

    func stop() {
        rings.forEach { $0.removeAnimation(forKey: "pulse") }
    }
}
#endif

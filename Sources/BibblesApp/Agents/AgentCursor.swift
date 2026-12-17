#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import QuartzCore

/// Bibbles' own lavender pointer while an agent works: it glides to each thing the
/// agent uses and pulses when it clicks. The user's pointer is put back where
/// they left it after each mouse action (see `ScreenExecutor.run`).
@MainActor
final class AgentCursor {
    static let shared = AgentCursor()

    /// Where the arrow's tip sits inside the small window (from the top left).
    static let tip = CGPoint(x: 204, y: 48)
    static let size = CGSize(width: 408, height: 108)

    private var panel: NSPanel?
    private var view: AgentCursorView?
    /// Top-left screen coordinates, like the agent's clicks.
    private(set) var location: CGPoint?

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if location == nil, let mouse = CGEvent(source: nil)?.location { place(at: mouse) }
        panel.orderFrontRegardless()
    }

    func hide() {
        view?.reset()
        panel?.orderOut(nil)
        location = nil
    }

    func glide(to point: CGPoint, card: String? = nil, instant: Bool = false) async {
        guard isVisible else { return }
        let start = location ?? point
        let distance = hypot(point.x - start.x, point.y - start.y)
        let reduced = instant || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view?.reset()
        if !reduced && distance > 2 {
            let frames = max(4, min(10, Int(distance / 75)))
            for frame in 1...frames {
                guard !Task.isCancelled, isVisible else { return }
                let t = CGFloat(frame) / CGFloat(frames)
                let progress = CursorMotion.progress(t)
                let next = CGPoint(x: start.x + (point.x - start.x) * progress,
                                   y: start.y + (point.y - start.y) * progress)
                view?.tilt = CursorMotion.tilt(dx: next.x - (location ?? start).x, reduced: false)
                place(at: next)
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
        guard !Task.isCancelled, isVisible else { return }
        view?.tilt = 0
        place(at: point)
        if let card {
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let tip = CGPoint(x: point.x, y: top - point.y)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(tip) }) {
                view?.showPill(card, left: screen.frame.maxX - tip.x < 200,
                               above: tip.y - screen.frame.minY < 60, reduced: reduced)
            }
        }
    }

    func place(at point: CGPoint) {
        location = point
        guard let panel else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        panel.setFrameOrigin(NSPoint(x: point.x - Self.tip.x, y: primaryHeight - point.y - (Self.size.height - Self.tip.y)))
    }

    func pulse() {
        guard isVisible else { return }
        view?.pulse()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Clicks go straight through to the app underneath.
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = AgentCursorView(frame: NSRect(origin: .zero, size: Self.size))
        panel.contentView = view
        self.view = view
        return panel
    }
}

enum CursorMotion {
    static func compatible(_ planned: String, _ actual: String) -> Bool {
        planned.isEmpty || (!actual.isEmpty && ScreenAX.normalized(planned) == ScreenAX.normalized(actual))
    }

    // Magnetic capture is local to a unique named target. Never break a tie by tree order.
    static func snapIndex(_ point: CGPoint, frames: [CGRect]) -> Int? {
        let candidates = frames.indices.filter { index in
            let frame = frames[index]
            guard !frame.isNull, !frame.isInfinite, frame.width > 1, frame.height > 1 else { return false }
            let dx = max(0, abs(point.x - frame.midX) - frame.width / 2)
            let dy = max(0, abs(point.y - frame.midY) - frame.height / 2)
            return hypot(dx, dy) <= min(12, min(frame.width, frame.height) / 3)
        }
        let direct = candidates.filter { frames[$0].contains(point) }
        if direct.count == 1 { return direct[0] }
        return candidates.count == 1 ? candidates[0] : nil
    }

    static func progress(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
    static func tilt(dx: CGFloat, reduced: Bool) -> CGFloat {
        reduced ? 0 : min(0.105, max(-0.105, dx * 0.002))
    }

    static func cardLabel(role: String, frame: CGRect, title: String) -> String? {
        guard ["AXButton", "AXLink", "AXGroup", "AXRow", "AXCell", "AXRadioButton"].contains(role),
              frame.width >= 112, frame.height >= 56 else { return nil }
        let clean = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return clean.isEmpty ? nil : String(clean.prefix(48))
    }
}

final class AgentCursorView: NSView {
    private let ring = CAShapeLayer()
    private let pill = CALayer()
    private let caption = CATextLayer()
    var tilt: CGFloat = 0 { didSet { needsDisplay = true } }

    func reset() {
        tilt = 0
        pill.removeAllAnimations()
        ring.removeAllAnimations()
        pill.isHidden = true
        caption.string = nil
    }

    func showPill(_ title: String, left: Bool, above: Bool, reduced: Bool) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = min(172, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 24)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pill.anchorPoint = CGPoint(x: left ? 1 : 0, y: 0.5)
        pill.position = CGPoint(x: AgentCursor.tip.x + (left ? -12 : 16), y: AgentCursor.tip.y + (above ? -18 : 25))
        pill.bounds = CGRect(x: 0, y: 0, width: width, height: 22)
        pill.cornerRadius = 11
        pill.backgroundColor = NSColor(srgbRed: 0.108, green: 0.087, blue: 0.166, alpha: 0.97).cgColor
        pill.borderWidth = 1
        pill.borderColor = BibblesCursor.accent.cgColor
        pill.masksToBounds = true
        caption.frame = CGRect(x: 12, y: 3, width: width - 24, height: 16)
        caption.font = font
        caption.fontSize = 12
        caption.contentsScale = window?.backingScaleFactor ?? 2
        caption.truncationMode = .end
        caption.foregroundColor = NSColor.white.cgColor
        caption.string = title
        pill.isHidden = false
        if !reduced {
            let morph = CABasicAnimation(keyPath: "bounds.size.width")
            morph.fromValue = 26
            morph.toValue = width
            morph.duration = 0.13
            morph.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pill.add(morph, forKey: "expand")
        }
        CATransaction.commit()
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pill.isHidden = true
        pill.addSublayer(caption)
        layer?.addSublayer(pill)
        let radius: CGFloat = 9
        ring.path = CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil)
        ring.fillColor = BibblesCursor.accent.withAlphaComponent(0.25).cgColor
        ring.strokeColor = BibblesCursor.accent.cgColor
        ring.lineWidth = 2
        ring.opacity = 0
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // Flipped view: (tip.x, tip.y) is the arrow's tip from the top left.
        ring.position = AgentCursor.tip
    }

    override func draw(_ dirtyRect: NSRect) {
        let tip = AgentCursor.tip
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (0, 25), (6, 19.5), (10.5, 29), (14.5, 27.2), (10, 18), (18, 18)]
        let shape = offsets.map { CGPoint(x: tip.x + $0.0 * 0.68, y: tip.y + $0.1 * 0.68) }
        let arrow = NSBezierPath()
        arrow.move(to: shape[0])
        shape.dropFirst().forEach { arrow.line(to: $0) }
        arrow.close()
        var rotation = AffineTransform()
        rotation.translate(x: tip.x, y: tip.y)
        rotation.rotate(byRadians: tilt)
        rotation.translate(x: -tip.x, y: -tip.y)
        arrow.transform(using: rotation)
        arrow.lineJoinStyle = .round
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        BibblesCursor.accent.setFill()
        arrow.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.7).setStroke()
        arrow.lineWidth = 2.4
        arrow.stroke()
        NSColor.white.setStroke()
        arrow.lineWidth = 1.15
        arrow.stroke()
    }

    func pulse() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.4
        grow.toValue = 1.4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(group, forKey: "pulse")
    }
}
#endif

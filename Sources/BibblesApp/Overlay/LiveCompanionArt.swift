#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit

/// Small native drawing surface, sized to the badge and reticle only.
final class CompanionArt: NSView {
    private let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private let ink = NSColor(srgbRed: 0.106, green: 0.078, blue: 0.165, alpha: 0.98)
    var phase = LiveCompanion.Phase.idle
    var layoutInfo: LiveCompanionLayout?
    var voice: Double = 0
    var elapsed: Double = 0
    var reduced = false
    var text = "" {
        didSet {
            textWidth = text.isEmpty ? 18 : min(310, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 41)
        }
    }
    private(set) var textWidth: CGFloat = 18

    private var tint: NSColor {
        switch phase {
        case .paused: return NSColor(srgbRed: 1, green: 0.73, blue: 0.32, alpha: 1)
        case .failed: return NSColor(srgbRed: 1, green: 0.45, blue: 0.51, alpha: 1)
        default: return BibblesCursor.accent
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let layoutInfo else { return }
        let shake = phase == .failed ? LiveCompanionLayout.shake(at: elapsed, reduced: reduced) : 0
        let box = layoutInfo.badge.offsetBy(dx: shake, dy: 0)
        let center = CGPoint(x: text.isEmpty ? box.midX : box.minX + 14, y: box.midY)
        if phase.hasTarget { drawTarget(layoutInfo.hotspot) }
        if phase == .listening {
            for index in 0...1 {
                let level = reduced ? 0.4 : voice
                let radius = index == 0 ? 11 + 4 * level : 14 + 7 * level
                let ring = circle(center, radius)
                tint.withAlphaComponent((index == 0 ? 0.52 : 0.20) + 0.22 * voice).setStroke()
                ring.lineWidth = index == 0 ? 1.6 : 1.1
                ring.stroke()
            }
        }
        let shell = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.34)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        ink.setFill()
        shell.fill()
        NSGraphicsContext.restoreGraphicsState()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        tint.withAlphaComponent(contrast ? 1 : 0.78).setStroke()
        shell.lineWidth = contrast ? 1.8 : 1
        shell.stroke()
        drawIcon(center)
        if !text.isEmpty {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let line = CGRect(x: box.minX + 28, y: box.midY - 8, width: max(0, box.width - 38), height: 16)
            (text as NSString).draw(in: line, withAttributes: [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: style])
        }
        if phase == .thinking, !reduced {
            NSGraphicsContext.saveGraphicsState()
            shell.addClip()
            let progress = elapsed.truncatingRemainder(dividingBy: 1.4) / 1.4
            let x = box.minX - 38 + (box.width + 76) * progress
            let light = NSGradient(colors: [.clear, tint.withAlphaComponent(0.22), .clear])
            light?.draw(from: CGPoint(x: x - 20, y: box.midY + 6), to: CGPoint(x: x + 20, y: box.midY - 6), options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func circle(_ p: CGPoint, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
    }

    private func drawTarget(_ p: CGPoint) {
        let path = circle(p, phase == .preview ? 12 : 10)
        if phase == .preview {
            for axis in [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)] {
                for side: CGFloat in [-1, 1] {
                    path.move(to: CGPoint(x: p.x + 7 * side * axis.x, y: p.y + 7 * side * axis.y))
                    path.line(to: CGPoint(x: p.x + 18 * side * axis.x, y: p.y + 18 * side * axis.y))
                }
            }
            tint.setFill()
            circle(p, 2).fill()
        }
        path.lineCapStyle = .round
        ink.withAlphaComponent(0.7).setStroke()
        path.lineWidth = 3.5
        path.stroke()
        tint.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawIcon(_ c: CGPoint) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x, y: c.y + y) }
        let path = NSBezierPath()
        path.lineWidth = 2.2
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        tint.setFill()
        tint.setStroke()
        switch phase {
        case .idle:
            for x: CGFloat in [-3, 3] { circle(point(x, 2), 1.5).fill() }
            path.move(to: point(-3, -2))
            path.curve(to: point(3, -2), controlPoint1: point(-1.5, -4.5), controlPoint2: point(1.5, -4.5))
            path.lineWidth = 1.5
        case .paused:
            for x: CGFloat in [-2.6, 2.6] {
                path.move(to: point(x, -4))
                path.line(to: point(x, 4))
            }
            path.lineWidth = 2.8
        case .listening:
            for x: CGFloat in [-4, 0, 4] {
                let h = (x == 0 ? 3.2 : 1.5) + (reduced ? 0 : 2.5 * voice)
                path.move(to: point(x, -h))
                path.line(to: point(x, h))
            }
        case .thinking:
            for x: CGFloat in [-5, 0, 5] { circle(point(x, 0), 1.5).fill() }
        case .working, .preview:
            circle(c, 4.8).stroke()
            circle(c, 1.5).fill()
        case .failed:
            path.move(to: point(0, 5))
            path.line(to: point(0, -0.8))
            circle(point(0, -4.5), 1.35).fill()
        case .done:
            path.move(to: point(-5, 0))
            path.line(to: point(-1.5, -3.5))
            path.line(to: point(5, 4))
        }
        path.stroke()
    }
}
#endif

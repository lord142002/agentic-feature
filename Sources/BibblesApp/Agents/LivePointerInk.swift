#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// How a `LivePointer` looks: bright on any page (a white rim and a soft glow round everything), exact (its places come from
/// `LivePointer`), and alive for a moment: the first place lights up, the arrow flies, and the other place answers as it lands.
@MainActor
enum LivePointerInk {
    private static let violet = NSColor(srgbRed: 0.42, green: 0.30, blue: 1, alpha: 1), pink = NSColor(srgbRed: 1, green: 0.30, blue: 0.72, alpha: 1)
    private static let night = NSColor(srgbRed: 0.13, green: 0.08, blue: 0.30, alpha: 0.96)

    /// `labels`: where words are already, on this display. `at`: when it begins. `moves`: false when the user asked macOS for less motion.
    static func layers(_ pointer: LivePointer, local: (CGPoint) -> CGPoint, in bounds: CGRect, avoiding labels: inout [CGRect], scale: CGFloat,
                       at start: CFTimeInterval, moves: Bool) -> [CALayer] {
        let own = pointer.color.map(color)
        let tail = own.map { $0.blended(withFraction: 0.35, of: .white) ?? $0 } ?? violet, head = own ?? pink
        func box(_ frame: CGRect) -> CGRect {
            let a = local(CGPoint(x: frame.minX, y: frame.maxY)), b = local(CGPoint(x: frame.maxX, y: frame.minY))
            return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        }
        var layers: [CALayer] = []
        let arrow = pointer.arrow
        if let from = pointer.from, !from.isPoint {
            layers.append(mark(box(from.frame), round: false, control: from.isControl, color: tail, strong: false, scale: scale, at: start, moves: moves))
        }
        let lands = arrow == nil ? start : start + LivePointer.Time.landsAfter
        if pointer.to.isPoint {
            if moves { layers += ripples(box(pointer.to.frame.insetBy(dx: -5, dy: -5)), round: true, control: false, color: head, scale: scale, at: lands) }
        } else {
            let place = box(pointer.to.frame)
            if moves { layers += ripples(place, round: pointer.isRound, control: pointer.to.isControl, color: head, scale: scale, at: lands) }
            layers.append(mark(place, round: pointer.isRound, control: pointer.to.isControl, color: head, strong: true, scale: scale, at: lands, moves: moves))
        }
        if let arrow { layers.append(drawn(arrow, local: local, tail: tail, head: head, scale: scale, at: start + LivePointer.Time.arrowAfter, moves: moves)) }
        if let words = pointer.label {
            let covered = pointer.covered.map(box)
            layers.append(label(words, beside: box(pointer.to.frame), in: bounds, avoiding: labels + covered, scale: scale, at: lands + 0.1, moves: moves))
            labels.append(layers[layers.count - 1].frame)
        }
        return layers
    }

    /// A place that is lit: softly filled, with a bright rim.
    private static func mark(_ box: CGRect, round: Bool, control: Bool, color: NSColor, strong: Bool, scale: CGFloat, at start: CFTimeInterval,
                             moves: Bool) -> CALayer {
        let box = control ? box.insetBy(dx: -4, dy: -4) : box.insetBy(dx: 1.5, dy: 1.5)
        let whole = CALayer()
        whole.frame = box
        let path = outline(CGRect(origin: .zero, size: box.size), round: round, control: control)
        let rim = CAShapeLayer(), line = CAShapeLayer()
        rim.path = path
        rim.fillColor = nil
        rim.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        rim.lineWidth = strong ? 6 : 5
        rim.shadowColor = color.cgColor
        rim.shadowOpacity = strong ? 0.9 : 0.6
        rim.shadowRadius = strong ? 9 : 6
        rim.shadowOffset = .zero
        line.path = path
        // The words of a button stay readable under it.
        line.fillColor = color.withAlphaComponent(control ? 0.10 : strong ? 0.30 : 0.22).cgColor
        line.strokeColor = color.cgColor
        line.lineWidth = strong ? 3 : 2.5
        for layer in [rim, line] {
            layer.contentsScale = scale
            whole.addSublayer(layer)
        }
        appear(whole, at: start, for: LivePointer.Time.mark)
        if moves {
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = strong ? 0.72 : 0.86
            pop.toValue = 1
            pop.stiffness = 260
            pop.damping = 15
            pop.duration = pop.settlingDuration
            pop.beginTime = start
            pop.fillMode = .backwards
            whole.add(pop, forKey: "pop")
        }
        return whole
    }

    private static func outline(_ box: CGRect, round: Bool, control: Bool) -> CGPath {
        if round { return CGPath(ellipseIn: box, transform: nil) }
        let corner = min(control ? 9 : 12, min(box.width, box.height) * (control ? 0.3 : 0.14))
        return CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    /// Two rings that run outwards from where it lands, once.
    private static func ripples(_ box: CGRect, round: Bool, control: Bool, color: NSColor, scale: CGFloat, at start: CFTimeInterval) -> [CALayer] {
        // The same distance on every side, also round a wide button.
        let far = min(34, max(16, min(box.width, box.height) * 0.4))
        return [0.0, 0.18].map { later in
            let ring = CAShapeLayer()
            ring.path = outline(box.insetBy(dx: -far, dy: -far), round: round, control: control)
            ring.fillColor = nil
            ring.strokeColor = color.cgColor
            ring.lineWidth = 3
            ring.contentsScale = scale
            ring.opacity = 0
            let grow = CABasicAnimation(keyPath: "path"), fade = CABasicAnimation(keyPath: "opacity")
            grow.fromValue = outline(box, round: round, control: control)
            fade.fromValue = 0.85
            fade.toValue = 0
            for (motion, key) in [(grow, "grow"), (fade, "fade")] {
                motion.duration = LivePointer.Time.ripple
                motion.beginTime = start + later
                motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ring.add(motion, forKey: key)
            }
            return ring
        }
    }

    private static func drawn(_ arrow: LivePointer.Arrow, local: (CGPoint) -> CGPoint, tail: NSColor, head: NSColor, scale: CGFloat, at start: CFTimeInterval,
                              moves: Bool) -> CALayer {
        let points = arrow.outline().map(local)
        let edges = points.reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -30, dy: -30)
        let whole = CALayer()
        whole.frame = edges
        func shape(_ grown: Double) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: arrow.outline(grown: grown).map(local).map { CGPoint(x: $0.x - edges.minX, y: $0.y - edges.minY) })
            path.closeSubpath()
            return path
        }
        let full = shape(1)
        func fly(_ layer: CAShapeLayer) {
            guard moves else { return }
            let motion = CABasicAnimation(keyPath: "path")
            motion.fromValue = shape(0)
            motion.duration = LivePointer.Time.arrow
            motion.beginTime = start
            motion.fillMode = .backwards
            let curve = LivePointer.Time.curve
            motion.timingFunction = CAMediaTimingFunction(controlPoints: curve.0, curve.1, curve.2, curve.3)
            layer.add(motion, forKey: "fly")
        }
        // Rounded by a line of its own colour round it.
        func solid(_ color: NSColor, _ width: CGFloat) -> CAShapeLayer {
            let layer = CAShapeLayer()
            layer.path = full
            layer.fillColor = color.cgColor
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            layer.lineJoin = .round
            layer.contentsScale = scale
            fly(layer)
            return layer
        }
        let rim = solid(.white, 7)
        rim.shadowColor = head.cgColor
        rim.shadowOpacity = 0.85
        rim.shadowRadius = 9
        rim.shadowOffset = .zero
        whole.addSublayer(rim)
        let from = local(arrow.from), to = local(arrow.to)
        /// The arrow's own direction, in shares of the layer as gradients count.
        func along(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - edges.minX) / edges.width, y: (point.y - edges.minY) / edges.height) }
        func gradient(_ colors: [NSColor], _ places: [NSNumber]) -> CAGradientLayer {
            let layer = CAGradientLayer()
            layer.frame = CGRect(origin: .zero, size: edges.size)
            layer.startPoint = along(from)
            layer.endPoint = along(to)
            layer.colors = colors.map(\.cgColor)
            layer.locations = places
            layer.contentsScale = scale
            layer.mask = solid(.black, 2.5)
            return layer
        }
        whole.addSublayer(gradient([tail, head], [0, 0.85]))
        if moves {
            let clear = NSColor.white.withAlphaComponent(0)
            let glint = gradient([clear, NSColor.white.withAlphaComponent(0.75), clear], [-0.4, -0.2, 0])
            let run = CABasicAnimation(keyPath: "locations")
            run.fromValue = [-0.4, -0.2, 0] as [NSNumber]
            run.toValue = [1, 1.2, 1.4] as [NSNumber]
            run.duration = 0.9
            run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            let again = CAAnimationGroup()
            again.animations = [run]
            again.duration = LivePointer.Time.glintEvery
            again.repeatCount = Float(LivePointer.Time.glints)
            again.beginTime = start + LivePointer.Time.arrow + 0.35
            glint.add(again, forKey: "glint")
            whole.addSublayer(glint)
        }
        appear(whole, at: start, for: 0.12)
        return whole
    }

    /// White words on the night colour: read at a glance on a light page and on a dark one.
    private static func label(_ words: String, beside box: CGRect, in bounds: CGRect, avoiding taken: [CGRect], scale: CGFloat, at start: CFTimeInterval,
                              moves: Bool) -> CALayer {
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let size = (words as NSString).size(withAttributes: [.font: font])
        let height = size.height.rounded(.up) + 10, width = min(size.width.rounded(.up) + 24, bounds.width - 8)
        let pill = CALayer()
        pill.frame = LiveDrawing.labelFrame(around: box, size: CGSize(width: width, height: height), in: bounds, avoiding: taken)
        pill.backgroundColor = night.cgColor
        pill.cornerRadius = height / 2
        pill.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        pill.borderWidth = 1.5
        pill.shadowColor = violet.cgColor
        pill.shadowOpacity = 0.7
        pill.shadowRadius = 8
        pill.shadowOffset = .zero
        let text = CATextLayer()
        text.string = words
        text.font = font
        text.fontSize = font.pointSize
        text.foregroundColor = NSColor.white.cgColor
        text.alignmentMode = .center
        text.truncationMode = .end
        text.contentsScale = scale
        text.frame = CGRect(x: 10, y: 5, width: width - 20, height: height - 10)
        pill.addSublayer(text)
        appear(pill, at: start, for: LivePointer.Time.label)
        if moves {
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -8
            rise.toValue = 0
            rise.duration = LivePointer.Time.label
            rise.beginTime = start
            rise.fillMode = .backwards
            rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pill.add(rise, forKey: "rise")
        }
        return pill
    }

    private static func appear(_ layer: CALayer, at start: CFTimeInterval, for seconds: Double) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = seconds
        fade.beginTime = start
        fade.fillMode = .backwards
        layer.add(fade, forKey: "appear")
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
#endif

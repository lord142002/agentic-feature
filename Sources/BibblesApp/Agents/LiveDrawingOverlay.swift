#if BIBBLES_DEVELOPER
import AppKit
import QuartzCore

/// Live's drawings on the screen: a clear, click-through layer above the apps (one per display), with
/// each draw call kept as a group so the last one can be taken away. Nothing here is ever clicked or sent.
@MainActor
final class LiveDrawingOverlay {
    /// One layer for Live and the agent, so "clear the drawing" takes away either's.
    static let shared = LiveDrawingOverlay()

    /// The pause between one shape and the next, so a diagram is drawn piece by piece while it is
    /// explained, like a teacher at a board (shorter when there are many pieces, about 6 s in all).
    nonisolated static func stagger(count: Int) -> Double {
        guard count > 1 else { return 0 }
        return min(0.4, max(0.06, 6.0 / Double(count)))
    }

    private struct Canvas {
        let panel: NSPanel
        let root: CALayer
        let frame: CGRect
    }

    private var canvases: [String: Canvas] = [:]
    private var groups: [[CALayer]] = []
    private var dismissTask: Task<Void, Never>?
    /// Drawings fade away after this long unless more are added.
    private static let lifetime: UInt64 = 10 * 60 * 1_000_000_000

    var isEmpty: Bool { groups.isEmpty }
    /// Esc takes the drawing away (Bibbles' own key presses don't).
    private var escapeMonitors: [Any] = []

    private func watchEscape(_ on: Bool) {
        escapeMonitors.forEach(NSEvent.removeMonitor)
        escapeMonitors = []
        guard on else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ScreenAX.postedMarker else { return }
            Task { @MainActor in self?.clear() }
        }) { escapeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 { Task { @MainActor in self?.clear() } }
            return event
        }) { escapeMonitors.append(local) }
    }

    /// Draws the strokes (points global, top-left origin). Returns how many were drawn.
    @discardableResult
    func draw(_ strokes: [(points: [CGPoint], stroke: LiveDrawing.Stroke)]) -> Int {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let stagger = Self.stagger(count: strokes.count)
        var group: [CALayer] = []
        var drawn = 0
        for (index, item) in strokes.enumerated() {
            guard let first = item.points.first else { continue }
            let extent = item.points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            // Clip the same global path on every intersected display, including negative origins.
            let region = CGRect(x: extent.minX, y: primaryHeight - extent.maxY,
                                width: extent.width, height: extent.height).insetBy(dx: -1, dy: -1)
            let screens = NSScreen.screens.filter { $0.frame.intersects(region) }
            guard let owner = screens.max(by: {
                let a = $0.frame.intersection(region)
                let b = $1.frame.intersection(region)
                return a.width * a.height < b.width * b.height
            }) else { continue }
            let countBefore = group.count
            for screen in screens {
                guard let canvas = canvas(on: screen) else { continue }
                let local = item.points.map { CGPoint(x: $0.x - canvas.frame.minX, y: primaryHeight - $0.y - canvas.frame.minY) }
                let color = Self.color(item.stroke.color)
                let start = CACurrentMediaTime() + Double(index) * stagger
                if let words = item.stroke.text, let spot = local.first {
                    guard screen == owner else { continue }
                    // A text item: words at the spot (centred on it), readable on light and dark pages.
                    let font = NSFont.systemFont(ofSize: CGFloat(item.stroke.textSize), weight: .semibold)
                    let lines = words.components(separatedBy: "\n")
                    let width = (lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 16
                    let height = CGFloat(lines.count) * font.boundingRectForFont.height + 8
                    let text = CATextLayer()
                    text.string = words
                    text.font = font
                    text.fontSize = font.pointSize
                    text.foregroundColor = Self.readable(color).cgColor
                    text.backgroundColor = NSColor.white.withAlphaComponent(0.93).cgColor
                    text.cornerRadius = 10
                    text.borderColor = color.withAlphaComponent(0.5).cgColor
                    text.borderWidth = 1
                    text.shadowColor = NSColor(srgbRed: 0.35, green: 0.25, blue: 0.85, alpha: 1).cgColor
                    text.shadowOpacity = 0.3
                    text.shadowRadius = 6
                    text.shadowOffset = .zero
                    text.alignmentMode = .center
                    text.contentsScale = screen.backingScaleFactor
                    var origin = CGPoint(x: spot.x - width / 2, y: spot.y - height / 2)
                    origin.x = min(max(origin.x, 4), canvas.frame.width - width - 4)
                    origin.y = min(max(origin.y, 4), canvas.frame.height - height - 4)
                    text.frame = CGRect(x: origin.x, y: origin.y, width: width, height: height)
                    if animate { Self.fadeIn(text, at: start) }
                    canvas.root.addSublayer(text)
                    group.append(text)
                    continue
                }
                let path = item.stroke.smooth ? Self.smoothPath(local, closed: item.stroke.closed) : {
                    let path = CGMutablePath()
                    path.addLines(between: local)
                    if item.stroke.closed { path.closeSubpath() }
                    return path
                }()
                if let fill = item.stroke.fill, !item.stroke.highlight {
                    // Under the outline: a glow (when asked) and a shaded, round-looking fill.
                    for layer in Self.filled(path, color: Self.color(fill), glow: item.stroke.glow, scale: screen.backingScaleFactor) {
                        if animate { Self.fadeIn(layer, at: start) }
                        canvas.root.addSublayer(layer)
                        group.append(layer)
                    }
                }
                let shape = CAShapeLayer()
                shape.path = path
                shape.strokeColor = color.cgColor
                shape.fillColor = item.stroke.highlight ? color.withAlphaComponent(0.23).cgColor : NSColor.clear.cgColor
                if item.stroke.dashed { shape.lineDashPattern = [7, 6] }
                shape.lineWidth = CGFloat(item.stroke.width)
                shape.lineCap = .round
                shape.lineJoin = .round
                shape.contentsScale = screen.backingScaleFactor
                if item.stroke.glow && item.stroke.fill == nil {
                    // A glowing line: its own colour as the halo.
                    shape.shadowColor = color.cgColor
                    shape.shadowOpacity = 0.9
                    shape.shadowRadius = 8
                } else {
                    // A soft shadow keeps light lines visible on light and dark pages.
                    shape.shadowColor = NSColor.black.cgColor
                    shape.shadowOpacity = 0.35
                    shape.shadowRadius = 2
                }
                shape.shadowOffset = .zero
                canvas.root.addSublayer(shape)
                group.append(shape)
                if animate {
                    let drawIn = CABasicAnimation(keyPath: "strokeEnd")
                    drawIn.fromValue = 0
                    drawIn.toValue = 1
                    drawIn.duration = 0.35
                    drawIn.beginTime = start
                    drawIn.fillMode = .backwards
                    shape.add(drawIn, forKey: "drawIn")
                }
                if let label = item.stroke.label, screen == owner {
                    let text = CATextLayer()
                    text.string = label
                    text.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
                    text.fontSize = 13
                    text.foregroundColor = Self.readable(color).cgColor
                    text.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
                    text.cornerRadius = 9.5
                    text.borderColor = color.withAlphaComponent(0.55).cgColor
                    text.borderWidth = 1
                    text.shadowColor = NSColor(srgbRed: 0.35, green: 0.25, blue: 0.85, alpha: 1).cgColor
                    text.shadowOpacity = 0.25
                    text.shadowRadius = 4
                    text.shadowOffset = .zero
                    text.alignmentMode = .center
                    text.contentsScale = screen.backingScaleFactor
                    let width = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width + 12
                    let occupied = (canvas.root.sublayers ?? []).compactMap { ($0 as? CATextLayer)?.frame }
                    let box = path.boundingBoxOfPath
                    text.frame = LiveDrawing.labelFrame(around: box, size: CGSize(width: min(width, canvas.frame.width - 8), height: 20),
                                                        in: canvas.root.bounds, avoiding: occupied)
                    text.truncationMode = .end
                    let leader = CAShapeLayer()
                    let connector = CGMutablePath()
                    let center = CGPoint(x: text.frame.midX, y: text.frame.midY)
                    connector.move(to: CGPoint(x: min(max(center.x, box.minX), box.maxX),
                                               y: min(max(center.y, box.minY), box.maxY)))
                    connector.addLine(to: center)
                    leader.path = connector
                    leader.strokeColor = color.cgColor
                    leader.lineWidth = 1.5
                    if animate { Self.fadeIn(leader, at: start + 0.3) }
                    canvas.root.addSublayer(leader)
                    group.append(leader)
                    if animate { Self.fadeIn(text, at: start + 0.3) }
                    canvas.root.addSublayer(text)
                    group.append(text)
                }
            }
            if group.count > countBefore { drawn += 1 }
        }
        guard !group.isEmpty else { return 0 }
        groups.append(group)
        if escapeMonitors.isEmpty { watchEscape(true) }
        if groups.count > 20 { groups.removeFirst().forEach { $0.removeFromSuperlayer() } }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        return drawn
    }

    /// Takes away the last drawing. false when there is none.
    @discardableResult
    func undo() -> Bool {
        guard let last = groups.popLast() else { return false }
        last.forEach { $0.removeFromSuperlayer() }
        if groups.isEmpty { clear() }
        return true
    }

    func clear() {
        watchEscape(false)
        dismissTask?.cancel()
        dismissTask = nil
        groups = []
        for canvas in canvases.values { canvas.panel.orderOut(nil) }
        canvases = [:]
    }

    private func canvas(on screen: NSScreen) -> Canvas? {
        let key = NSStringFromRect(screen.frame)
        if let existing = canvases[key] { return existing }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.contentsScale = screen.backingScaleFactor
        panel.contentView = view
        panel.orderFrontRegardless()
        guard let root = view.layer else { return nil }
        let canvas = Canvas(panel: panel, root: root, frame: screen.frame)
        canvases[key] = canvas
        return canvas
    }

    /// A smooth curve through the points (midpoint quadratic curves), for hand-drawn outlines.
    static func smoothPath(_ points: [CGPoint], closed: Bool) -> CGMutablePath {
        let path = CGMutablePath()
        guard points.count > 2 else { path.addLines(between: points); return path }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        if closed {
            path.move(to: mid(points[points.count - 1], points[0]))
            for index in 0..<points.count {
                path.addQuadCurve(to: mid(points[index], points[(index + 1) % points.count]), control: points[index])
            }
            path.closeSubpath()
        } else {
            path.move(to: points[0])
            for index in 1..<(points.count - 1) {
                path.addQuadCurve(to: mid(points[index], points[index + 1]), control: points[index])
            }
            path.addLine(to: points[points.count - 1])
        }
        return path
    }

    /// A filled shape that looks round and lit: a radial gradient (light top-left, the colour, a darker
    /// edge) clipped to the shape, with a halo of its colour underneath when it glows (a sun).
    private static func filled(_ path: CGPath, color: NSColor, glow: Bool, scale: CGFloat) -> [CALayer] {
        let bounds = path.boundingBoxOfPath
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        var layers: [CALayer] = []
        if glow {
            let halo = CAShapeLayer()
            halo.path = path
            halo.fillColor = color.withAlphaComponent(0.85).cgColor
            halo.shadowColor = color.cgColor
            halo.shadowOpacity = 1
            halo.shadowRadius = min(40, max(10, bounds.width * 0.35))
            halo.shadowOffset = .zero
            halo.shadowPath = path
            halo.contentsScale = scale
            layers.append(halo)
        }
        let shade = CAGradientLayer()
        shade.type = .radial
        shade.frame = bounds
        shade.colors = [lighter(color, by: 0.55).cgColor, color.cgColor, darker(color, by: 0.35).cgColor]
        shade.locations = [0, 0.55, 1]
        shade.startPoint = CGPoint(x: 0.35, y: 0.65)   // layer y goes up: the light is top-left
        shade.endPoint = CGPoint(x: 1.05, y: -0.05)
        shade.contentsScale = scale
        let mask = CAShapeLayer()
        var toLocal = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
        mask.path = path.copy(using: &toLocal)
        shade.mask = mask
        if !glow {
            // A soft drop shadow so it sits on any page.
            let shadow = CAShapeLayer()
            shadow.path = path
            shadow.fillColor = color.cgColor
            shadow.shadowColor = NSColor.black.cgColor
            shadow.shadowOpacity = 0.35
            shadow.shadowRadius = 4
            shadow.shadowOffset = CGSize(width: 0, height: -2)
            shadow.shadowPath = path
            shadow.contentsScale = scale
            layers.append(shadow)
        }
        layers.append(shade)
        return layers
    }

    private static func lighter(_ color: NSColor, by amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: .white) ?? color
    }

    private static func darker(_ color: NSColor, by amount: CGFloat) -> NSColor {
        color.blended(withFraction: amount, of: .black) ?? color
    }

    /// Label text: the colour itself unless it is too light to read on white (yellow, white), then darker.
    private static func readable(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let light = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return light > 0.7 ? darker(color, by: 0.55) : color
    }

    /// Hidden until `time`, then fades in (opacity, or a fill colour from `from`).
    private static func fadeIn(_ layer: CALayer, at time: CFTimeInterval, keyPath: String = "opacity", from: Any? = nil) {
        let fade = CABasicAnimation(keyPath: keyPath)
        fade.fromValue = from ?? 0
        fade.duration = 0.3
        fade.beginTime = time
        fade.fillMode = .backwards
        layer.add(fade, forKey: "fadeIn-" + keyPath)
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
#endif
